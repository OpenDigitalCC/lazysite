---
id: SM1499
title: "SM1499: the Hestia tarball deploy puts a site on the FastCGI pool"
subtitle: "On a tarball host the deploy and the updater put every lazysite-app site on the pool, check that it answers, and only then change the template; --pool off is the per-site opt-out."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-27
raised-by: "the release manager, walking 0.17.3 through a real Hestia host by hand (n881; rulings 291, 292)"
area: installers
status-note: "SHIPPED (0.17.4): on n881. Default on for a lazysite-app site (ruling 292), --pool on|off per domain, pool checked before the template changes. Follow-up 2 (0.17.6, PENDING, n886): the vhost routes pages to the pool, the deploy asks Apache for / first, the pool starts at WARN."
---

# What happened

Walking the release manager through a tarball upgrade of a real Hestia host (0.17.3), there was no
way to put a site on the FastCGI pool. The deploy applied `lazysite-app` and never offered
`lazysite-fcgi`; the updater only refreshed `lazysite-fcgi` where a site already had it; the pool
unit existed only as `debian/lazysite@.service`, whose ExecStart is a path a tarball host does not
have; `install.pl` does not lay the launcher into the site; nothing wrote the pool conf.

# What is built

R1
: **On by default (ruling 292, which replaced ruling 291's opt-in).** Every deploy and upgrade of a site
  on the `lazysite-app` template puts it on the pool and keeps it there. A site on any other template is
  left alone, and `--pool on` on one says it is ignored.

R2
: **The host half, from the release, as root.** The launcher is copied to
  `/usr/local/lib/lazysite/tools/lazysite-pool.pl` (root-owned; it runs as root until the socket is
  bound, so never from the site's writable `tools/`); `installers/systemd/lazysite@.service` is the deb
  unit with that ExecStart; the pool conf is written once (`DOCROOT`, `USER` = the CGI user,
  `GROUP=www-data`, `CGIBIN`; `WORKERS` left to the launcher's 2); the `lazysite-fcgi` Hestia templates
  and a new rebuild hook `lazysite-fcgi.sh` are installed when missing or older; `proxy` and
  `proxy_fcgi` are enabled in Apache (a vhost naming them without the modules stops Apache).

R3
: **Never a pool that is not serving.** The template changes only after the pool answers a FastCGI
  management request on its socket (a socket file alone proves nothing; the launcher leaves it behind).
  Otherwise the site stays on (or goes back to) `lazysite-app`, the pool is stopped, and one
  `WARN: pool: DOMAIN: why` line is the finding; the next deploy retries.

R4
: **The opt-out, in the registry entry.** `lazysite-hestia-deploy.sh USER DOMAIN --pool off` puts
  `lazysite-app` back, stops and disables the pool, removes its conf and records `pool=off`; every
  upgrade keeps it. `--pool on` clears it. `pool=on` is what the deploy writes when it switches a site
  on.

R5
: **The updater keeps a pooled site in its rollout.** It found sites by `--tpl lazysite-app` alone, so
  a pooled site would have been "excluded (not on lazysite-app)" from its own upgrades. A
  `lazysite-fcgi` site with `pool=` in its registry entry is in scope; the deb flow's hand-built fcgi
  sites have none and stay out. The quiet report carries one NOTE line for a pool switched on or off.

R6
: **A vhost rebuild keeps the template.** Hestia re-renders from the `TPL=` in the domain's
  `web.conf`; the new `lazysite-fcgi.sh` runs on the rebuild as `lazysite-app.sh` does, so the
  docroot permissions are put back. Not run against a real Hestia here: see the register entry.

# Decisions the release manager may overrule

- WORKERS stays at the launcher default (ruling 292).
- `--pool` lives on the per-site deploy; the updater has no pool option (it keeps whatever each site
  has, and switches a default-on site on as it deploys it).
- A pool that stops answering on a later deploy puts the site back on `lazysite-app` and clears
  `pool=on`, rather than leaving a site in front of a dead socket.

# Follow-up after the first host

The first real host (0.17.4 edge) left every site on lazysite-app: `pool_answers` sent one FastCGI
`GET_VALUES` management record and waited for `GET_VALUES_RESULT`, and the pool (the launcher
execing the site's processor under perl FCGI) never answers that record, so each probe timed out on
its 3-second alarm. The pool itself served. t/tools/790 had passed because its probe subtest ran
against a stand-in server that does answer `GET_VALUES`.

The probe now sends a real request: `HEAD /` with the params a front end sends (`REQUEST_METHOD`,
`REQUEST_URI`, `SCRIPT_NAME`, `SCRIPT_FILENAME`, `DOCUMENT_ROOT`, `SERVER_NAME`, `HTTP_HOST`,
`SERVER_PORT`, `SERVER_PROTOCOL`, `REMOTE_ADDR` 127.0.0.1) and the User-Agent
`lazysite-agent/deploy-probe`. It passes on STDOUT that starts with `Status:` or `Content-type:`
(not a 5xx) followed by END_REQUEST, within the 3-second alarm; anything else fails and the WARN line
names the status or the first bytes. The engine's visitor log records the request as path `/` with
that User-Agent, which the stats unit classes as bot traffic (SM1098). The wait loop keeps its meaning,
a 15-second deadline. t/tools/790 starts a real pool as `tools/bench-surfaces.pl` does and runs the
probe against it; a pool answering a real 503 (an engine root without SHARED-ENGINE), a dead path, a
stale file and a non-FastCGI listener fail. No new security surface: the probe is a local request to
the site's own socket, as any visitor's.

# Follow-up 2: the vhost never sent pages to the pool (0.17.5, edge.explore on Hestia, Apache 2.4.71)

With the probe fixed, the site went on `lazysite-fcgi`, and then no page was served. The evidence is the
host's own diagnostic run (two outputs, kept in `tmp/hestia-pool-diag.out` and
`tmp/hestia-pool-fix-test.out`):

- The vhost Hestia rendered was the template's: `FallbackResource /lazysite-pool` and a `<Location
  "/lazysite-pool">` whose handler is `proxy:unix:/run/lazysite/<domain>.sock|fcgi://localhost/`.
  Apache loaded `dir`, `proxy`, `proxy_fcgi` and `rewrite`.
- Through the vhost, `/` answered 403 (the error log: `AH01276: Cannot serve directory
  .../public_html/: No matching DirectoryIndex (index.htm,index.shtml) found`) and `/docs/authoring` and
  `/sitemap.xml` answered 404, all with Apache's stock pages (8447, 3515 and 8704 bytes in the access
  log). A static asset answered 200 from disk.
- Asked directly over its socket the pool answered 200 for all three, with the real pages (5926, 7435
  and 1419 bytes). So the pool was healthy and Apache never asked it.
- Three lines before the `FallbackResource` line made every path answer: `RewriteCond %{REQUEST_URI}
  !^/(?:cgi-bin|dav|lazysite|lazysite-pool)(?:/|$)`, `RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI} !-f`,
  `RewriteRule ^ /lazysite-pool [PT,L]`. After them `/`, `/docs/authoring` and `/sitemap.xml` answered
  200 (and the same through nginx), `/manager/` 302, `/lazysite/lazysite.conf` 403 and the static
  asset 200 from disk.

**Cause.** `FallbackResource` is not fired for a target that is a proxy `<Location>`. The CGI templates'
fallback target is a real script, which is why they work. Nothing in 0.17.5 could have seen it: the
probe talked to the socket, and the deploy said "pool switched on" for a site Apache never routed to
it. (Directory requests such as `/` meet mod_dir first and need the rewrite as well.)

**Built.**

R7
: **The templates.** `lazysite-fcgi.tpl`, `.stpl` and `installers/apache/vhost-fcgi.conf.example` carry
  the rewrite, after every rule that ends in `[L]` before it (the SM797 source-type rule, the SM223 ACL
  rules, the registry rule where there is one, the session-cookie rule), with `FallbackResource` kept as
  a backstop. One addition to the three lines: two `RewriteCond` for `index.htm` and `index.shtml` in the
  requested directory, so an overlaid static site's `DirectoryIndex` file is still mod_dir's, as it was
  before. `vhost-one-rule.conf.example` (FallbackResource to a ScriptAlias script) and
  `vhost-one-rule-pool.conf.example` (a `ProxyPass`) do not rely on FallbackResource to reach a proxy
  location and are unchanged. All ten Hestia templates carry `# lazysite-template-rev: 2026-11-28`
  (lint 135 wants one value).

R8
: **A site already on the pool gets the new vhost.** Hestia keeps a rendered vhost until a rebuild, and
  edge's was patched by hand. On every deploy of a site on `lazysite-fcgi` with `pool=` in its registry
  entry, the deploy compares the revision in the rendered `apache2.ssl.conf` and `apache2.conf` with the
  release's `lazysite-fcgi.stpl`; one that differs or has none is rebuilt with `v-change-web-domain-tpl
  USER DOMAIN lazysite-fcgi yes`, and the quiet report gets one line. (The updater's VHOST column reads
  the same revisions.)

R9
: **The deploy proves routing.** Before it says "pool switched on" (and on every later deploy of a pooled
  site), the deploy asks Apache for `/` with `curl -sk --max-time 10 -A lazysite-agent/deploy-probe
  --resolve DOMAIN:PORT:IP https://DOMAIN:PORT/`, the address and port read from the rendered vhost's
  `<VirtualHost IP:PORT>` line (the SSL file, else the plain one; `*` is 127.0.0.1). It passes on a 2xx
  or 3xx whose `<title>` is not a 4xx/5xx status, "Forbidden", "Not Found" or "Index of". A 403, a 404,
  any other status, an error page, no answer, or no rendered vhost to ask, puts `lazysite-app` back as
  `pool_fail` does, with `WARN: pool: DOMAIN: Apache answered 403 for https://DOMAIN:8443/, so its vhost
  does not send pages to the pool; ...`.

R10
: **The log noise.** Under the pool every engine INFO line went to the worker's stderr, which
  mod_proxy_fcgi writes into the site's error log as `[proxy_fcgi:error] AH01071: Got error '...
  [INFO] ...'` (five of them in the second output, one per request). Under lazysite-app nothing
  appears there. Measured with a real mod_cgid and a vhost with an `ErrorLog` of its own: a CGI
  script's stderr goes to the server-wide error log, not the vhost's. So the same lines exist under
  CGI, in another file. The pool now matches the vhost's log: `lazysite@.service` (the deb's and the
  tarball's) sets `Environment=LAZYSITE_LOG_LEVEL=WARN` before `EnvironmentFile=`, so `LAZYSITE_LOG_LEVEL`
  in a pool conf raises it; the processor captures the level at start (FCGI.pm replaces `%ENV` on every
  request) and puts it back at the start of each request when the request has none, and the site's
  `log_level` still beats it, as the request's own `LAZYSITE_LOG_LEVEL` does. The engine's own log
  files and its syslog forwarding (WARN and above by default) are unchanged. A pooled site takes the new
  unit on its next deploy (the deploy installs a changed unit, reloads systemd and restarts the pool).

R11
: **The doors send no-store.** A signed-in manager-API `whoami` at 200 and an anonymous one at 401 both carried
  no Cache-Control and no ETag. Every answer from the manager API and the control API (one script: `respond`
  and `_emit_json` in `Lazysite::Manager::Common` both print `door_headers()`) and from MCP
  (`_door_headers()` in `lazysite-mcp.pl`, which every response path prints) now carries `Cache-Control:
  no-store, private`, the header the manager pages send (`lazysite-processor/output.pm`). t/integration/819
  holds a signed-in answer, refusals and errors of each door to it.

Tests (t/tools/790). The deploy against a stubbed curl and Hestia: a pass, a 3xx, a stock 403, a 404, a
503, a 200 stock page, an unreachable Apache, no vhost, a plain-only vhost; a stale vhost rebuilt and a
current one left alone. A real pool: INFO is not on its stderr at WARN and a WARN is; the site's
`log_level` and a request's own level beat the pool's. The real `lazysite-fcgi.tpl` rendered as Hestia
renders it, under a real Apache with the real pool behind it: `/`, a page and a 404 page are
the pool's; the same file without the rewrite answers Apache's stock page; a static file, `/lazysite/`,
a source-type URL, a session-cookie request, `/cgi-bin/` and a directory with `index.shtml` are as
before.
