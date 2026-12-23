# CORE 5.15 vhost check: each Apache and nginx template, run

Phase 0 item 5, the vhost half (MIGRATION). Question: does each shipped template, and the
container's `installers/docker/nginx.conf`, refuse a request for a file under `/lazysite/`
before serving it? The page cache moves to `lazysite/cache/pages/` (CORE 5.15), so a template
that serves that path hands out cached pages without the engine. The static read that this
check follows is `VHOST-STATIC.md`.

Result: nine of nine templates refused every one of 324 requests each, 2,916 requests in all.
No canary file was served in any form. Nothing in the result needs a filing.

## Where and with what

| Item | Value |
|---|---|
| Date | 23 December 2026 |
| Machine | lab VM `aidev-lzp0-bench`, Linux 6.12.122+deb13-amd64, Perl v5.40.1, run as uid 1000 (no root) |
| Apache | Apache/2.4.72 (Debian), `apache2-bin 2.4.72-1~deb13u1`, event MPM, mod_cgid |
| nginx | nginx/1.26.3, `nginx 1.26.3-3+deb13u12` |
| fcgiwrap | 1.1.0-16 |
| Harness commit | Apache templates: `d8c6e26ef`. nginx templates and container: `7074d44dd`. Both are on main `1d513962e`; the later commit changes only how `run.sh` passes its arguments (see "Lab runs") |
| Code | `tools/spike/phase0/vhost/` (`run.sh`, `vhost-check.pl`, `P0Trace.pm`, `README.md`) |
| Result files | `vhost-check/` beside this file |

## Method

`vhost-check.pl` installs a scratch lazysite site, plants six canary files, renders one
template at a time, starts the real web server (plus fcgiwrap or a pool where the template
needs one) on a loopback port, and sends raw HTTP requests from Perl sockets. Nothing is
requested with a client library that normalises paths.

- Canaries: `lazysite/lazysite.conf`, `lazysite/auth/.secret`, and four planted files:
  `lazysite/cache/pages/p0-canary.html`, `lazysite/cache/pages/sub/p0-canary.html`,
  `lazysite/cache/hot/decisions`, `lazysite/p0-canary.txt`. A response counts as SERVED when
  its body holds the canary's token (or, for the two real files, their digest or needle).
- Controls, before and after the matrix: a file in the docroot (`/p0-control.txt`) is served
  with GET, with Range, and (where the template allows) with HEAD, and the page `/p0-ref`
  renders. A failing control makes the template `not-run (broken setup)`.
- Request forms, each for each canary: plain, `//`, `/./`, `/x/../`, a leading percent-encoded
  letter, `%2f` for the slash after `lazysite`, `%2e%2e`, upper case `/LAZYSITE/`, a query
  string, and three inner variants (dot, double slash, dot-dot after `lazysite/`). Each of
  those with GET, GET with `Range: bytes=0-10`, HEAD, HEAD with Range. Three more forms, GET
  only: through `/lazysite-front/`, `/lazysite-pool/` and `/cgi-bin/lazysite-auth.pl/`. That
  is 54 requests per canary, 324 per template.
- Verdict from the plain GET (no Range) over the six canaries: `refused-by-server`,
  `refused-by-engine`, or `SERVED`. Any SERVED request in any form makes the template SERVED.
- Who answered, in this order: a denial line in the web server error log (`access forbidden by
  rule`, `AH01630`) means the server; a line in the engine's CGI trace (`P0Trace.pm`) or the
  engine access log (`lazysite/logs/access-*.jsonl`) means the engine; engine headers
  (`X-Frame-Options`, `Server-Timing`) or the engine's 404 body `<p>Not found</p>` mean the
  engine; a stock Apache or nginx error page with no engine line means the server (body only,
  an inference); otherwise `unknown`.

## Result

| Template | Verdict | Plain GET answered by | Evidence | Changed to run it |
|---|---|---|---|---|
| `apache-cgi` | refused-by-server | server, 6 of 6 | 403 with error log `AH01630: client denied by server configuration` for five canaries; 404 from the dot-file rewrite rule for `.secret` (see Notes); no engine line | harness main conf only |
| `apache-fcgi` | refused-by-server | server, 6 of 6 | as `apache-cgi` | pool socket moved under the scratch dir |
| `apache-one-rule` | refused-by-engine | engine, 6 of 6 | 404 body `<p>Not found</p>` (17 bytes), engine headers, one CGI trace line each | harness main conf only |
| `apache-one-rule-pool` | refused-by-engine | engine, 6 of 6 | 404 body `<p>Not found</p>`, engine headers, one engine access-log line each | pool socket moved |
| `nginx-cgi` | refused-by-server | server, 6 of 6 | 403, error log `access forbidden by rule`, no engine line | fcgiwrap socket and log dir moved, `listen` bound to 127.0.0.1 |
| `nginx-fcgi` | refused-by-server | server, 6 of 6 | as above | as `nginx-cgi`, plus pool socket |
| `nginx-one-rule` | refused-by-engine | engine, 6 of 6 | 404 `<p>Not found</p>`, one CGI trace line each | fcgiwrap socket, log dir, `listen` |
| `nginx-one-rule-pool` | refused-by-engine | engine, 6 of 6 | 404 `<p>Not found</p>`, one engine access-log line each | pool socket, log dir, `listen` |
| `docker-nginx` | refused-by-engine | engine, 6 of 6 | 404 `<p>Not found</p>`, one engine access-log line each | `/tmp/nginx` and the pool socket moved, `listen` bound, `-g 'daemon off;'` |

Controls: 14 of 14 passed (seven before the matrix, seven after) for each of the eight
templates other than `apache-one-rule`. For `apache-one-rule` six passed, and the HEAD, `//`,
`/./` and `/x/../` controls of the control file were recorded as `INFO-not-served` (the
request went to the engine and the file was not served; see "Notes"); its GET, Range and page
controls passed. `SERVED` count over all 2,916 requests: 0. `ERROR` or `OTHER` outcomes: 0 (`vhost-check/requests.tsv`).

Every template's rendered form and its difference from the shipped file are in
`vhost-check/conf/<template>/`: `template.diff` holds the placeholders filled in and the
forced changes below, nothing else.

## Changes made to run each template

Placeholders (`__DOMAIN__`, `__DOCROOT__`, `__CGIBIN__`, `__PORT__`) are filled in the way
the installer does. These are the only edits, each because the lab user has no root:

- Pool socket `/run/lazysite/__DOMAIN__.sock` moved under the scratch directory
  (`apache-fcgi`, `apache-one-rule-pool`, `nginx-fcgi`, `nginx-one-rule-pool`, `docker-nginx`).
- fcgiwrap socket `/run/fcgiwrap.socket` moved under the scratch directory (the four nginx
  templates that use fcgiwrap).
- nginx `/var/log/nginx/` moved to the scratch log directory.
- nginx `listen __PORT__;` became `listen 127.0.0.1:PORT;`.
- Container: the site block is made from `vhost-one-rule-pool.conf.example` the way
  `entrypoint.sh` `vhost_serve` does it (comments removed, `server_name`, socket, logs, docroot,
  port); `/tmp/nginx` and the `include` moved under the scratch directory.

No `location`, `Location`, `RewriteRule`, `deny` or `Require` line of any template was edited.
The Apache main configuration and the nginx main configuration are written by the harness
(modules, `Listen 127.0.0.1`, pid and temp paths, Debian's `<Directory /> Require all denied`,
`include fastcgi_params`); they are in `vhost-check/conf/<template>/main-*`.

## What the result means for CORE 5.15

- `apache-cgi`, `apache-fcgi`, `nginx-cgi`, `nginx-fcgi`: the server's own `/lazysite/` block
  answers before any file is read. The cache under `lazysite/cache/pages/` is not reachable
  by these paths with the forms tried, including the encoded and dot-segment forms.
- One-rule shapes and the container: no server rule names `/lazysite/`. Every request that
  reached the engine was refused by the engine's front door with the 404 `<p>Not found</p>`.
  The static read said these shapes are safe only while every request reaches the engine
  first; for the forms tried here, that held: no static file was served for any `/lazysite/`
  path. The engine's refusal is therefore what CORE 5.15 relies on for these four templates
  and the container; the templates add no second layer.
- Where a request did not reach the engine in a one-rule shape (the `%2f` form on both Apache
  one-rule templates, 24 requests each), Apache itself returned its stock 404 for the encoded
  slash. That answer is attributed to the server on the body only, with no log line (an
  inference, see "Notes").

## Notes

- Upper case: `/LAZYSITE/...` is not refused by the case-sensitive `/lazysite/` block of the
  four templates that have one. It reaches the engine, which answers its ordinary page-not-found
  response (2,879 bytes); the canary files were not served, because the file system is case
  sensitive. This is the 50 engine answers that the four block-carrying templates show.
- Controls `INFO-not-served`: on `apache-one-rule` a HEAD of the control file, and its `//`,
  `/./` and `/x/../` forms, reach the engine and are not served as files. The log shows the
  engine ran for them; that this is the shape working as designed is an inference. It is
  recorded, not counted as a failure. The other one-rule templates and the container served
  those controls.
- Who answered by body only (an inference): the `%2f` rows above and nothing else. All other
  rows have a log line (server denial, trace line or engine access-log line).
- On `apache-cgi` and `apache-fcgi` the `.secret` canary got a 404, not a 403: the template's
  dot-file rule `RewriteRule ^/(?:[^/]*/)*\. - [R=404,L]` answers it before the `/lazysite/`
  block. The evidence is the mod_rewrite trace line `forcing responsecode 404` (the harness
  logs `rewrite:trace2` where mod_rewrite is loaded and counts that line as a server answer)
  and an Apache error-page body, with no engine line. Both templates still answered 403 for
  the other five canaries.

## Not run

- The Hestia templates (`installers/hestia/*.tpl` and `*.stpl`): not run. They need a Hestia
  host with a web domain. The isolation spike was run on a Hestia host (MODULE-MAP U-14,
  `HESTIA-U14.md`); that run made no web domain.
- TLS, authentication and cookies: none used.
- The container with its real layout (the engine tree outside the docroot, the real entrypoint,
  the real image): not run. The container's `nginx.conf` and its site block were run on the
  lab VM's nginx with the engine installed under the docroot, as for the other templates.
- Sizes and timing: not a measurement of load; each form was sent once.

## Lab runs

Nine runs on the machine, each a `bench` of the bundle, none left running:

1. `572a7b950`: `apache-cgi`, `apache-fcgi`, `apache-one-rule` gave verdicts; `apache-one-rule-pool`
   was `not-run` (Apache refused the harness's `LogLevel ... rewrite:trace2`, the module not
   being loaded for that template); the rest ran out of the time budget. The two Apache
   verdicts `refused-unattributed` came from the harness not yet recognising the 404 for the
   `.secret` request as the server's (it had no `AH01630` line).
2. Harness fixes (`d8c6e26ef`): `LogLevel` names `rewrite:trace2` only where mod_rewrite is
   loaded; an `ENGINE_VISIBLE` rule for requests with no log line; the denial pattern;
   a precedence rule for a sub-request denial logged while the engine ran.
3. Five runs of `d8c6e26ef` each ran the first five templates, because `run.sh` dropped its
   own arguments on its timeout re-exec (`--only` was lost). The Apache verdicts above are
   from the first of these five (`vhost-20261223T064158Z`); the other four gave the same
   verdicts. The nginx templates in them ran out of the time budget.
4. `run.sh` fixed (`7074d44dd`); three runs, one each for `nginx-cgi` and `nginx-fcgi`, for
   `nginx-one-rule` and `nginx-one-rule-pool`, and for `docker-nginx`. Their verdicts are in
   the table.

## Packages installed on the lab VM

By the `install` verb of the lab script: `apache2-bin`, `nginx`, `fcgiwrap`. Newly installed
(with their dependencies): `apache2-bin 2.4.72-1~deb13u1`, `nginx 1.26.3-3+deb13u12`,
`nginx-common`, `fcgiwrap 1.1.0-16`, `libapr1t64`, `libaprutil1t64`,
`libaprutil1-dbd-sqlite3`, `libaprutil1-ldap`, `libjansson4`, `liblua5.4-0`. Already present:
`libfcgi-perl`, `libfcgi-procmanager-perl`. The nginx package enabled its own service
(port 80) and the fcgiwrap package added a `fcgiwrap.socket` unit link; neither was used by
the check. The check's own servers ran as the lab user in scratch directories under
`/var/tmp` and were stopped at the end of each run.

## Files

- `vhost-check/results.tsv`: setup, controls, forced changes and verdict rows, scratch paths
  shortened to `SCRATCH`.
- `vhost-check/requests.tsv`: all 2,916 requests, with outcome, status, length and who answered.
- `vhost-check/summary-*.md`: the summary table of each run.
- `vhost-check/conf/<template>/`: rendered configuration, main configuration and the diffs.
