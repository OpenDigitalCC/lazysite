---
id: SM1534
title: "SM1534: on a pooled Hestia site every dynamic request goes through the pool"
subtitle: "The vhost sent only page renders to the pool, so a form post, a manager save and an agent write ran as www-data and left store files the site user cannot read; every dynamic request now goes to the pool, which writes as the site user."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-30
raised-by: "the sites agent's results on edge at 0.17.9 (inbox, 2026-11-30, P3 and P4); ruling 341"
area: permissions
status-note: "SHIPPED (0.17.11): BUILT on n930 (0.17.11, PENDING). Ruling 341 built; ruling 345 built: pooled form mail defaults to SMTP at 127.0.0.1:25, a request over the relay cap waits up to 5 s before the 503, new pools get WORKERS=3. RELEASE CONDITION for 0.17.11: the HPS lab proof of the real lazysite-dav.pl and the form mail."
---

# What was seen

The sites agent walked 0.17.9 on edge, a pooled Hestia site. The updater had moved the pool to the
site user (rulings 310 and 311). Two of its results failed the same way:

P3
: One anonymous form submission created `submissions/zz87-form.jsonl` and its lock as
  `www-data:www-data`, mode 0660. Every older file in the directory was `ispadmin:www-data`.

P4
: `lazysite check` named seven store paths owned by `www-data` and "cannot be read by the site user":
  `auth/oauth.json`, `auth/groups-healed`, `auth/user-settings.json`, `forms/spam-keywords.json`,
  `forms/zz87-form.conf`, and the submissions file and its lock. All were written after the pool moved.

The cause is the vhost, not the pool. The Hestia `lazysite-fcgi` template sent only page renders
(`/lazysite-pool`) and `/cgi-bin/lazysite-odoo.pl` to the pool. `/cgi-bin/form-handler.pl`, the manager
API, the MCP endpoint, WebDAV and every request that reached the auth wrapper (a session cookie, a
source-type URL, a protected static file) still ran as ordinary CGIs under Apache, as `www-data`. The
modes were right (0660); the owner was not the site user, and the check (ruling 313) names each such file
after every write.

# Ruling 341

On a pooled Hestia site every dynamic request goes through the pool's front door, so every store write
is made by the site user. The front door already routes every request and relays the CGI surfaces
(`FRONT_DOOR=1`, `lazysite-processor/front-door.pm`, and the one-rule examples
`installers/apache/vhost-one-rule-pool.conf.example` and `installers/nginx/vhost-one-rule-pool.conf.example`).

# What is asked

R1
: The Hestia `lazysite-fcgi.tpl` and `.stpl` send every dynamic request to the pool: pages, the auth
  wrapper's requests (a cookie, a source-type URL, a protected file), `/cgi-bin/*`, the manager API, MCP,
  and `/dav`. Apache keeps static files, `/lazysite/` denied, Hestia's own `/vstats/` and `/error/`
  Aliases, and the bad-URL guard ahead of everything (the front door runs it first).

R2
: Each surface is checked under the front door, and a surface that cannot run there is reported, not worked
  round: the trust source (SM794), the sentinel and identity clearing, HTTPS detection, upload sizes,
  long requests within `RELAY_TIMEOUT`, and the WebDAV methods. The pool must be told the right
  `SCRIPT_NAME`, `PATH_INFO` and `REQUEST_URI` for each surface (SM1532: the Odoo session cookie is scoped
  to `SCRIPT_NAME`).

R3
: A manager or MCP request must not take the worker that serves pages (SM1512). At least its relay cap:
  a cap on concurrent relayed requests, answered 503 with `Retry-After` when reached, never queued.

R4
: The template revision moves, so the updater reports `rebuild` and the deploy rebuilds the vhost as it
  does today. `t/tools/790`'s real-Apache subtest is extended: a form post, a manager API call and a
  signed-in page each reach the pool, and a store file written through them is the pool user's. It fails
  against the template before this change.

R5
: Ruling 313's warning for a store path owned by www-data stays as it is. With every write the site user's,
  it names only a real fault.

R6
: The docs say what changed: `docs/OPERATOR.md`'s pool section, `installers/hestia/INSTALL-RUNBOOK.md`, the
  0.17.11 upgrade note (a vhost rebuild, then `lazysite check --fix` once, as root, to hand the existing
  www-data files to the site user), and a pending `docs/SECURITY.md` entry for what moves into the pool.

# What was built (n930)

R1
: Both templates (revision `2026-11-30`) lose `ScriptAlias /cgi-bin/`, `ScriptAlias /dav` and the rewrite
  that fronted the manager API with the wrapper; `/cgi-bin/` and `/dav` become proxy locations to the
  pool's socket, with the Odoo location kept. The rules that named `/cgi-bin/lazysite-auth.pl` (the
  source-type hand-off, the ACL rules, the session-cookie rule) name it still, and it is now the pool: the
  front door decides from the request's own URL, which a rewrite does not change, so a cookie request is
  rendered in the worker with its identity as a value (SM1181). `+ExecCGI` is gone from the docroot: Apache
  runs no CGI. `ProxyTimeout 150` is above the relay's 120 seconds. The pool conf gains `FRONT_DOOR=1`: a
  conf the deploy writes, or `lazysite-hestia-domain add --fcgi` writes, carries it, and a conf from an
  older deploy gets it (or has a `0` or `false` changed) before the pool is restarted and so before the
  vhost is rebuilt; a front door answers pages as the old pool did, so the old vhost is served meanwhile.

R2
: Checked, in a real Apache with a real pool (t/tools/790, t/integration/833); under R2 below.

R3
: The cap is built (below). The full lane (CPU, memory and `Nice=` limits in the unit, the config cache,
  the always-on flag) stays with SM1512.

R4
: t/tools/790 as above, in a group of its own (an unprivileged test cannot change user, so the pool runs in
  a second group of the test user's and Apache's CGI in the first, and a file's group says who wrote it).

R5, R6
: As asked.

## R2: what was found under the front door

Trust source (SM794) and identity
: Unchanged by construction: the front door is the one the one-rule pool already runs, with its tests
  (t/integration/291, 295, 297, 312). Apache still unsets `X-Remote-User`, `-Groups`, `-Name`, `-Email`,
  `X-Payment-Verified` and `-Payer`. In the pool the worker decides who a cookie is and holds it as a value;
  the sentinel parameter is never believed; the relayed manager API's child clears every identity variable
  and writes the contract from the value. A client-sent `X-Remote-User` reaches nothing (t/tools/790).

HTTPS
: The engine reads `HTTPS` and nothing else; `X-Forwarded-For` is read only for the address, from a listed
  proxy. `X-Forwarded-Proto` is not mapped, and should not be: a header a client can send must not decide
  whether a cookie is `Secure`. On Hestia Apache terminates its own TLS for nginx (the SSL vhost listens on
  8443), mod_ssl sets `HTTPS=on`, and `mod_proxy_fcgi` passes it: t/tools/790 sees `HTTPS=on` over TLS
  from the `.stpl`.

Upload sizes
: The relay refuses a body over its cap (64 MB, following `manager_upload_max_mb` up, or
  `front_max_body_mb`) with 413 before it reads it, and reads a chunked body to one byte past the cap and
  no further. The template adds no `LimitRequestBody`, so it adds no second ceiling to be raised.

Long requests
: A relay runs for at most `RELAY_TIMEOUT` (120 s) and answers 504; `ProxyTimeout 150` stops Apache giving
  up first.

SCRIPT_NAME, PATH_INFO and REQUEST_URI
: Behind the proxy the worker was given the rewritten URL (`/lazysite-pool`) or the request path. The front
  door now sets, for the surface it chose, `SCRIPT_NAME=/cgi-bin/<name>` and no `PATH_INFO`, or
  `SCRIPT_NAME=/dav` and the rest of the path percent-decoded as a web server decodes it. `REQUEST_URI`
  stays the client's. WebDAV builds every href from `SCRIPT_NAME` and reads the resource from `PATH_INFO`;
  before this it was handed neither under the one-rule pool.

WebDAV methods
: DAV is a CGI surface (`ScriptAlias /dav` to `lazysite-dav.pl`, its own Basic auth), and moves with the
  rest. `PROPFIND` reaches the pool through `mod_proxy_fcgi`, the `Authorization` header arrives by the
  template's `SetEnvIf`, and the surface gets `/dav` and the decoded path (t/tools/790 over TLS,
  t/integration/833). Not run: the real `lazysite-dav.pl` end to end under the pool; a stand-in that
  prints what it was handed was used.

## R3: the relay cap

`RELAY_MAX=` in the pool conf: the most relayed requests that run at once. The default is `WORKERS` less
one, at least 1, so with the default two workers one is always free for pages. A request beyond the cap is
answered `503 Service Unavailable` with `Retry-After: 2` and is not queued. `0` is no cap; a value that is
not a whole number stops the launcher with the setting named. The count is kept across the workers by a slot
file each takes with `flock` for the length of a relay (`lazysite/cache/relay-slots/`), so a worker that
dies lets go with it. The Odoo endpoint is not counted: it is the shop's own path, answered by its
warm-fork parent. Where the slot directory cannot be made, the relay runs uncapped and says so in the log.
Pages, a signed-in page rendered in the worker, and the manager's own pages are not relays.

What this changes for a site: a form post, a manager API call, an MCP call and a DAV request now compete for
one slot on a two-worker pool. A site that takes several forms at once should raise `WORKERS` and, if it
wants more of them in flight, `RELAY_MAX`.

# Ruling 345 (release manager, 2026-11-30)

1. **Form mail under the pool.** The pool unit's `NoNewPrivileges=yes` blocks a setuid or setgid
   `sendmail` (Hestia's Exim), and the form handler now runs under it. The front door marks what it
   relays (`LAZYSITE_POOLED=1`); `extensions/form-smtp.pl`, finding no `method` from the handler or
   `smtp.conf`, sends by SMTP to `127.0.0.1:25` (`_default_method`). A site's explicit method, host and
   port win; outside a pool the default is still `sendmail`. `lazysite check` warns (WARN, not INFO: the check has no such level) of a
   pooled site whose `smtp.conf` says `method: sendmail`. t/integration/834 (a loopback SMTP stand-in
   on a high port, since port 25 cannot be bound without privilege: the site names the port and not
   the method).
2. **The cap waits.** A request over the relay cap polls the slots for up to `RELAY_WAIT` seconds
   (pool conf; default 5, at most 30; `0` answers at once) before the 503 with `Retry-After`.
   t/integration/833: a second request waits and is served when the first finishes; one past the wait
   is refused. **Caveat:** a waiting request holds its worker. With `WORKERS=3` and a cap of two, two
   relays and one waiter occupy all three workers for up to the wait, so a page can wait behind them;
   the lane for pages is kept only against relays that have started, not against the waiter.
3. **New pools default to `WORKERS=3`** (cap two), in `lazysite-hestia-deploy.sh` and
   `lazysite-hestia-domain add --fcgi`. An existing conf's `WORKERS=` is left alone (t/tools/790).
4. **Release condition for 0.17.11:** the HPS lab proof of the real `lazysite-dav.pl` under the pool
   and of the form mail (SMTP to the host's MTA, not `sendmail`) on a real Hestia host. Neither was
   run here.

# What is not known

- The real `lazysite-dav.pl` under the pool, and a form's email on a real host (a stand-in MTA and a
  stand-in DAV were used): the release condition above.
- A pool with `WORKERS=1` has no worker to keep free: the cap is 1, and a relay in progress holds the pool.

Filed by the lazysite developer agent.
