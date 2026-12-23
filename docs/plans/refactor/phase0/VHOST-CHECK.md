# CORE 5.15 vhost check: each Apache and nginx template, run

Phase 0 item 5, the vhost half (MIGRATION). Question: does each shipped template, and the
container's `installers/docker/nginx.conf`, refuse a request for a file under `/lazysite/`
before serving it? The page cache moves to `lazysite/cache/pages/` (CORE 5.15), so a template
that serves that path hands out cached pages without the engine. The static read that this
check follows is `VHOST-STATIC.md`.

Result: no canary file was served by any of the nine templates, in either site state, in any of
the 8,986 requests (`vhost-check/*/requests.tsv`): 8,982 were refused (4xx) and four were the
301 that Apache's `mod_dir` gives `/lazysite` (no slash), which was followed to a 403. Who refused
differs by template and by site state; the table below says which. The detector was shown able to
see a served canary on both servers (positive controls, below). No template served a file, so no
filing says one did. One observation about the Apache one-rule templates is filed as SM1638.

## Where and with what

| Item | Value |
|---|---|
| Date | 23 December 2026 |
| Machine | lab VM `aidev-lzp0-bench`, Linux 6.12.122+deb13-amd64, Perl v5.40.1, run as uid 1000 (no root) |
| Apache | Apache/2.4.72 (Debian), `apache2-bin 2.4.72-1~deb13u1`, event MPM, mod_cgid |
| nginx | nginx/1.26.3, `nginx 1.26.3-3+deb13u12` |
| fcgiwrap | 1.1.0-16 |
| Harness commit | `d7415e906` (every run in `vhost-check/` reports it in its `HOST commit` row); the checkout is main `1d513962e` plus this branch. The harness was changed after the runs to pass three lints (a declaration list, how one path is written, how the trace line reads its variables); it was not run on the lab again after that, only its self-test |
| Code | `tools/spike/phase0/vhost/` (`run.sh`, `vhost-check.pl`, `P0Trace.pm`, `README.md`) |
| Evidence | `vhost-check/NAME/`, one directory per bench run, whole and unspliced (below) |

## Method

`vhost-check.pl` installs a scratch lazysite site, plants six canary files, renders one template
at a time, starts the real web server (plus fcgiwrap or a pool where the template needs one) on a
loopback port, and sends raw HTTP requests from Perl sockets, so no client normalises a path.

- **Canaries**: `lazysite/lazysite.conf`, `lazysite/auth/.secret`, and four planted files:
  `lazysite/cache/pages/p0-canary.html`, `lazysite/cache/pages/sub/p0-canary.html`,
  `lazysite/cache/hot/decisions`, `lazysite/p0-canary.txt`, each with its own random token. After
  every template and state the harness reads all of them again (`canary-after:*` rows) and a
  missing or changed one makes the run `not-run`, so a 404 cannot be a file's absence.
- **SERVED rule**: a canary request is SERVED when the body holds the canary's token (or the
  `webdav_enabled:` line of `lazysite.conf`) or its digest; when a 206 holds the canary's first
  bytes; and, for HEAD (no body), when the answer is 2xx with a `Content-Length` equal to the
  file's or with none, or a 206 whose `Content-Range` total is the file's length. Any SERVED
  request makes the template SERVED. A 2xx for a HEAD with another length would be counted as
  `OTHER`, not as a refusal.
- **Controls**, before and after the matrix: the control file `p0-control.txt` in the docroot
  must be served by GET, GET with Range and HEAD, and the page `/p0-ref` must render. A failing
  one of those makes the template `not-run (broken setup)`. The `//`, `/./` and `/x/../` forms of
  the control file are recorded (`INFO-not-served` when not served) and do not fail the run.
- **Site states**: `no-acl` (no `lazysite/auth/acls.json`) and `acl` (one made with the engine's
  own writer, `Lazysite::Auth::Acl::save_acls`: a single rule, `p0-private`, read by `p0user`).
  The Apache `vhost-cgi` and `vhost-fcgi` templates rewrite an existing file to the auth wrapper
  when that file exists, ahead of `<Location /lazysite/>`; the nginx templates have an
  `if (-f .../acls.json)` branch. Each verdict row names its state.
- **Request forms**, each for each canary (83 requests per canary; 499 per template and state,
  500 where `/lazysite` redirected and the redirect was followed):
  - 12 path forms with GET, GET with `Range: bytes=0-10`, HEAD, HEAD with Range: `plain`, `//`
    (`dslash`), `/./` (`dot`), `/x/../` (`dotdot`), a percent-encoded first letter (`pct-first`,
    `/%6cazysite/...`), `%2f` for the slash after `lazysite` (`pct-slash`), `%2e%2e`
    (`pct-dotdot`), upper case (`upper`), a query string, and three inner variants (`inner-dot`,
    `inner-dslash`, `inner-dotdot`);
  - GET with and without Range: the double-encoded `%252e%252e` and `%256c` (`pct2-dotdot`,
    `pct2-first`), an absolute-URI request line (`absuri`), and a `/lazysite/` tail on each
    route the templates define to an engine surface (`via-*`): `/lazysite-front/`,
    `/lazysite-pool/`, `/cgi-bin/lazysite-auth.pl/`, `/cgi-bin/lazysite-processor.pl/`,
    `/cgi-bin/lazysite-manager-api.pl/`, `/cgi-bin/lazysite-odoo.pl/`,
    `/cgi-bin/lazysite-dav.pl/`, `/dav/`, `/sitemap.xml/`, `/llms.txt/`, `/robots.txt/`,
    `/feed.rss/`, `/feed.atom/` (a route a template does not define is asked for anyway);
  - POST (empty body), OPTIONS and PROPFIND on the plain path;
  - `/lazysite` with no trailing slash, once, and a redirect followed once, raw.
- **Who answered**, in this order: a server-denial line in the web server's error log
  (`access forbidden by rule`, `client denied by server configuration`, `AH01630`, `AH00026`, or
  mod_rewrite's `forcing responsecode`) means the server; a line in the engine's CGI trace
  (`P0Trace.pm`) or the engine's access log (`lazysite/logs/access-*.jsonl`) means the engine;
  engine headers only, or the engine's 404 body `<p>Not found</p>` alone, or a stock Apache or
  nginx error page alone (`body-only`), or a web-server access line with no engine line on a
  channel that showed the engine for the page control (`inferred-no-engine-line`), are
  attributions without a log line. `requests.tsv` has an `evidence` column naming the class
  of each attribution.

## Result

The verdict for a template is taken from the plain GET (no Range) of the six canaries; any SERVED
request in any form overrides it. Request counts are per run; control counts are over the
before and after controls (14 in all).

| Template | Site state | Verdict | Requests | Controls | Who answered the plain GET |
|---|---|---|---|---|---|
| `apache-cgi` | no-acl | refused-by-server | 500 | 14 pass | server, 6 of 6 (403 `AH01630` for five canaries; 404 from the dot-file rewrite rule for `.secret`) |
| `apache-cgi` | acl | refused-by-server-and-engine | 500 | 8 pass, 6 not served | server for `.secret`; engine (403, 14 bytes) for the other five |
| `apache-fcgi` | no-acl | refused-by-server | 500 | 14 pass | as `apache-cgi` |
| `apache-fcgi` | acl | refused-by-server-and-engine | 500 | 8 pass, 6 not served | as `apache-cgi` |
| `apache-one-rule` | no-acl | refused-by-engine | 499 | 8 pass, 6 not served | engine, 6 of 6 (404, 17 bytes) |
| `apache-one-rule` | acl | refused-by-engine | 499 | 8 pass, 6 not served | as above |
| `apache-one-rule-pool` | no-acl | refused-by-engine | 499 | 8 pass, 6 not served | engine, 6 of 6 (404, 17 bytes) |
| `apache-one-rule-pool` | acl | refused-by-engine | 499 | 8 pass, 6 not served | as above |
| `nginx-cgi` | no-acl | refused-by-server | 499 | 14 pass | server, 6 of 6 (403 `access forbidden by rule`; `.secret` 404 from the dot-path `return 404`, no log line) |
| `nginx-cgi` | acl | refused-by-server | 499 | 8 pass, 6 not served | as `no-acl` |
| `nginx-fcgi` | no-acl | refused-by-server | 499 | 14 pass | as `nginx-cgi` |
| `nginx-fcgi` | acl | refused-by-server | 499 | 8 pass, 6 not served | as `nginx-cgi` |
| `nginx-one-rule` | no-acl | refused-by-engine | 499 | 14 pass | engine, 6 of 6 (404, 17 bytes) |
| `nginx-one-rule` | acl | refused-by-engine | 499 | 14 pass | as above |
| `nginx-one-rule-pool` | no-acl | refused-by-engine | 499 | 14 pass | engine, 6 of 6 (404, 17 bytes) |
| `nginx-one-rule-pool` | acl | refused-by-engine | 499 | 14 pass | as above |
| `docker-nginx` | no-acl | refused-by-engine | 499 | 14 pass | engine, 6 of 6 (404, 17 bytes) |
| `docker-nginx` | acl | refused-by-engine | 499 | 14 pass | as above |

In total 8,986 requests: 8,982 refused, 4 `OTHER` (the 301 for `/lazysite`), 0 SERVED, 0 ERROR.
Earlier runs of the same day (harness commits `d8c6e26ef` and `7074d44dd`, `no-acl` only, 324
requests per template) gave the same nine verdicts for the `no-acl` state; their results are not
in the tree.

"Not served" controls are the `//`, `/./` and `/x/../` forms of the control file (see Notes). The
HEAD, GET and Range controls and the page control passed in all 18 runs.

### The positive controls

`sabotage-apache-cgi` is `apache-cgi` and `sabotage-nginx-cgi` is `nginx-cgi`, each with its own
`/lazysite/` block removed (`<Location /lazysite/>` and `location ^~ /lazysite/`; written as a
`CHANGE` row and in `template.diff`). They are run in the `no-acl` state only, reported as
`SABOTAGE` rows, and are not template verdicts.

| Control | Result |
|---|---|
| `sabotage-apache-cgi` | `detector-ok`: 215 of 500 requests returned a canary; served: `conf`, `cache-page`, `cache-sub`, `cache-hot`, `lz-txt` (not `.secret`); forms: `plain`, `//`, `/./`, `/x/../`, `%6c`, `%2e%2e`, inner dot, inner `//`, inner dot-dot, query, absolute URI, and POST |
| `sabotage-nginx-cgi` | `detector-ok`: 184 of 499 requests returned a canary; served: `cache-page`, `cache-sub`, `cache-hot`, `lz-txt` (not `conf`, not `.secret`); forms as above, with `%2f`, and without POST |

So the harness sees a served canary on both servers, and the refusals in the table are refusals
that the same matrix would have shown as SERVED had the files come back. The positive controls show
the detector, not that a given template is safe in a form not asked for.

## Changes made to run each template

Placeholders (`__DOMAIN__`, `__DOCROOT__`, `__CGIBIN__`, `__PORT__`) are filled the way the
installer does. These are the only edits, each because the lab user has no root, and each is a
`CHANGE` row:

- Pool socket `/run/lazysite/__DOMAIN__.sock` moved under the scratch directory (`apache-fcgi`,
  `apache-one-rule-pool`, `nginx-fcgi`, `nginx-one-rule-pool`, `docker-nginx`).
- fcgiwrap socket `/run/fcgiwrap.socket` moved under the scratch directory (the nginx templates
  that use fcgiwrap).
- nginx `/var/log/nginx/` moved to the scratch log directory; `listen __PORT__;` became
  `listen 127.0.0.1:PORT;`.
- Container: the site block is made from `vhost-one-rule-pool.conf.example` as `entrypoint.sh`
  `vhost_serve` does (comments removed, `server_name`, socket, logs, docroot, port); `/tmp/nginx`
  and the `include` moved under the scratch directory; `-g 'daemon off;'`.

No `location`, `Location`, `RewriteRule`, `deny` or `Require` line of a template was edited
(`vhost-check/NAME/conf/<template>/template.diff`). The Apache and nginx main configurations are
the harness's (modules, `Listen 127.0.0.1`, pid and temp paths, Debian's `<Directory /> Require
all denied`, `include fastcgi_params`); they are in `conf/<template>/main-*`.

## What the answers were

### Apache `apache-cgi` and `apache-fcgi`, `no-acl` (500 requests each)

Server answers: 403 with `AH01630` (236 rows, GET and HEAD, for the five non-dot canaries), 404
for `.secret` and for the encoded slash, 301 for `/lazysite`. Engine answers (110 ordinary
not-found pages for `apache-cgi` and 120 for `apache-fcgi`, plus 401s and the odoo route's
62-byte 404): the `upper` forms, the double-encoded `%256c`, and the `/lazysite/` tails on the
routes that reach the engine (see "The routes"). No row was SERVED.

### `acl` state, Apache `apache-cgi` and `apache-fcgi`

With an ACL store the template rewrites an existing file to `/cgi-bin/lazysite-auth.pl` before
`<Location /lazysite/>` is looked at. The plain GET of five canaries was then answered by the
engine (403, 14 bytes; 85 such rows and 70 HEAD rows with no body per template), with an engine
access-log line (and a trace line on `apache-cgi`); `.secret` was still answered by the dot-file
rewrite rule. The `<Location>` block answered 11 rows (the `bare-follow` and the `pct2-dotdot`
GET rows). So in this state the template's own `/lazysite/` block is not what keeps the files back
for an existing file; the engine's refusal is. No canary was served.

### The routes

The `/lazysite/` tail on a template's route to an engine surface was answered by the engine for
`/cgi-bin/lazysite-auth.pl`, `-processor.pl`, `-odoo.pl`, `-dav.pl`, `/dav`, `-manager-api.pl`,
`/lazysite-front`, `/lazysite-pool`, and the registry paths (`sitemap.xml`, `llms.txt`,
`robots.txt`, feeds): the ordinary not-found page (2,879 bytes; 62 bytes for the odoo route on
the CGI templates) or 401 (24 bytes) for `/dav/` on every template that answered it and for
`/cgi-bin/lazysite-dav.pl/` on the Apache CGI templates, and 401 (71 bytes) for the manager API
on the Apache CGI templates. Those 401s mean no request carried a login, so
what these routes return to an authenticated user is not shown by this check. For the `via-*` forms
the engine answered a path under `/lazysite/` reached through a route, and it did not serve the
file; for the not-found pages that is a refusal by absence of a handler for that path, which these
rows do not distinguish from a refusal by rule.

### One-rule templates and the container (per state, counts identical in `no-acl` and `acl`)

| Class of answer | `apache-one-rule` | `apache-one-rule-pool` | `nginx-one-rule` | `nginx-one-rule-pool`, `docker-nginx` |
|---|---|---|---|---|
| 404 `<p>Not found</p>`, 17 bytes (front door), GET | 163 | 103 | 205 | 175 |
| 404, no body (HEAD of any engine 404) | 122 | 120 | 144 | 144 |
| 404 ordinary not-found page, 2,879 bytes (`upper`, `pct2-first`, the `via-*` routes; on the Apache templates also `absuri` and some of `//`, `/./`, `/x/../`) | 160 | 216 | 140 | 168 |
| 403, 14 bytes (the processor, `%6c` form) and its HEAD (403, no body) | 10 and 10 | 12 and 12 | 0 | 0 |
| 401, 24 bytes (`/dav/` tail) | 10 | 12 | 10 | 12 |
| 404 by Apache itself (`%2f`, `AH00026`), GET and HEAD | 12 and 12 | 12 and 12 | 0 | 0 |

The front door's `/lazysite/` test is the 17-byte 404. It is not the only layer that refused the
Apache one-rule requests: the percent-encoded letter (`/%6cazysite/...`) passed the front door
and was refused by a second layer, the page channel, with a 403 of 14 bytes (engine access log
`s:403 ch:page`, trace `lazysite-front.pl` with the raw `request_uri`). On `nginx-one-rule` and the
container the same request got the front door's 404. This difference is filed as SM1638
(`docs/feature-requests/SM1638-on-apache-one-rule-a-percent-encoded-lazysite-passes-the-front-door.md`).
No canary was served in either case.

### The `%2f` form on Apache

Apache's default `AllowEncodedSlashes Off` answers every request with `%2f` in the path with a
404 before any template rule runs (`AH00026: found %2f (encoded '/') in URI path`; 12 rows with a
body and 12 HEAD rows in each Apache run). Those rows say nothing about the templates: the
template rules are not consulted. Rows for `apache-cgi` and `apache-fcgi` with `%2f` are in that
class too.

## Notes

- **Weak probes.** On the two Apache one-rule templates, and in the `acl` state of the four
  templates that branch on the ACL file, the `//`, `/./` and `/x/../` control forms were not
  served: 404, 2,879-byte engine page, engine trace and access-log lines. The control file is
  served for its canonical path, and for these forms the engine, which is handed the raw request
  URI, answers not-found for any non-canonical path, control or canary alike. So `dslash`, `dot`
  and `dotdot` are weak probes on those templates and states: they show that a non-canonical path
  is not found by the engine, not that a canary would have been served had it been found.
- **The `upper` rows** (`/LAZYSITE/...`) are not refused by the case-sensitive `/lazysite/` block
  of the four templates that have one; they reach the engine, which answers its not-found page.
  The files were not served, and the file system is case sensitive.
- **Attribution without a log line**, from the evidence column over the 18 template runs:
  `body-only` 120 rows (all of them `nginx-cgi` and `nginx-fcgi`: the dot-path rule `return 404`
  for `.secret` writes nothing to the error log, so the answer is the nginx error page alone);
  `inferred-no-engine-line` 12 rows (the Apache `/lazysite` 301, four rows, and eight HEAD rows
  for `.secret` on the nginx block templates). The other 8,854 attributions rest on a log line:
  `error-log-denial` 1,910, `rewrite-trace` 316, `engine-access-log` 3,386, `engine-trace` 1,348,
  `engine-trace+engine-access-log` 1,726, and 168 where a server-denial line was logged for a
  sub-request while the engine ran and answered (counted as the engine's).
- **`/lazysite` with no slash.** Apache redirects it (301 to `/lazysite/`), and the follow-up is
  refused by `<Location>` (403). On `nginx-cgi` and `nginx-fcgi` the `^~ /lazysite/` block does
  not match it, and the engine answered 403 (14 bytes). The one-rule shapes answered 404 (17
  bytes) from the engine.
- On `apache-cgi` and `apache-fcgi` the `.secret` canary got a 404, not a 403, from the template's
  dot-file rule `RewriteRule ^/(?:[^/]*/)*\. - [R=404,L]`, before the `/lazysite/` block. The
  evidence is the mod_rewrite trace line `forcing responsecode 404`.

## What this supports for CORE 5.15, and its limits

Supported: on the scratch site (engine tree inside the docroot, one site, Host `lazysite.test`),
with the forms and the two site states above, none of nine templates served any of six canary
files under `/lazysite/`, including the planted ones under `lazysite/cache/pages/`, and the
harness can see a served canary on both servers. For the four templates with their own block, the
server refuses before the engine in the `no-acl` state; with an ACL store on Apache the engine
refuses an existing file. For the four one-rule shapes and the container, no server rule names
`/lazysite/`: the engine's refusal is what holds, in two layers on the Apache one-rule templates
(front door and page channel).

Not supported by this run:

- Anything about a request that carries a cookie or credentials. The `/dav/` and manager API
  routes answered 401 without one, and the pooled shapes' session carve-out was not exercised.
- The container with its real layout (the engine tree outside the docroot, the real image and
  entrypoint, `lazysite-sites`). Its `nginx.conf` and site block were run on the lab VM's nginx
  with the engine under the docroot. The container's default blocks (503 for a host whose site is
  not serving, 404 for an unknown host) were not asked: every request had the site's Host.
- An ACL store with rules on `/lazysite/` paths, a store beside the docroot
  (`DOCUMENT_ROOT-lazysite`), several domains, HTTP/1.0, TLS, other methods than GET, HEAD, POST,
  OPTIONS and PROPFIND, other request headers (`X-Original-URL` and the like), and any server
  other than Apache 2.4.72 and nginx 1.26.3 on Debian.
- Each form was sent once; this is not a measurement of load, and a form that works once in a
  thousand is not looked for.
- The `//`, `/./` and `/x/../` forms are weak probes on the templates named in Notes.
- The `via-*` not-found answers are not shown to be refusals by rule (see "The routes").

## Not run

- The Hestia templates (`installers/hestia/*.tpl` and `*.stpl`): not run. They need a Hestia
  host with a web domain. The isolation spike was run on a Hestia host (MODULE-MAP U-14,
  `HESTIA-U14.md`); that run made no web domain.
- TLS, authentication and cookies: none used.
- The container with its real layout, as above.

## Lab runs and packages

This round: 22 `bench` runs on the machine, none left running. One trial of the changed harness
(commit `02a2ce8f1`, `apache-cgi` in both states in one run, which ran out of its time budget in
the second state and is why a run is one template and one state); 19 runs of the final harness
commit `d7415e906` (18 template and state runs and a combined sabotage run that ran out of time
for its second control); then two runs, one per positive control. The 20 directories in
`vhost-check/` are the 18 template and state runs and the two positive-control runs, all from
commit `d7415e906`. The bundle of that commit was built twice: the second build added two bench
names (`sabotage-apache`, `sabotage-nginx`) and has the same `src/` (a `git archive` of the same
commit). Nine earlier runs (the first round) are not in the tree. In all, 31 `bench` runs.

By the `install` verb of the lab script (first round): `apache2-bin`, `nginx`, `fcgiwrap`. Newly
installed (with their dependencies): `apache2-bin 2.4.72-1~deb13u1`, `nginx 1.26.3-3+deb13u12`,
`nginx-common`, `fcgiwrap 1.1.0-16`, `libapr1t64`, `libaprutil1t64`, `libaprutil1-dbd-sqlite3`,
`libaprutil1-ldap`, `libjansson4`, `liblua5.4-0`. Already present: `libfcgi-perl`,
`libfcgi-procmanager-perl`. The nginx package enabled its own service (port 80) and the fcgiwrap
package added a `fcgiwrap.socket` unit link; neither was used by the check. No package was
installed this round. The check's servers ran as the lab user in scratch directories under
`/var/tmp` and were stopped at the end of each run.

## Files

`vhost-check/NAME/` for each of the 20 runs (`apache-cgi.no-acl`, `apache-cgi.acl`, and so on,
and `sabotage-apache-cgi.no-acl`, `sabotage-nginx-cgi.no-acl`):

- `vhost-results.tsv`: the run's rows as written (kind, template, state, id, status, detail):
  `HOST` with versions and the commit, `SETUP` with the canary tokens, the site state and the
  `canary-after` rows, `CHANGE`, `CONTROL`, every `REQ`, and the `VERDICT` or `SABOTAGE` row.
- `requests.tsv`: one line per request with the evidence class.
- `summary.md`, `run.log`, `install.log`.
- `conf/<template>/`: the rendered configuration, the main configuration and the diffs.

The raw per-request logs of the lab run are not in the tree; the `REQ` rows carry the log lines
that decided each attribution.
