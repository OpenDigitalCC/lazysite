# Phase 0 item 5: the vhost check

Scripts for MIGRATION phase 0 item 5, the half the isolation spike leaves out: do the shipped
web-server templates refuse `/lazysite/` before they serve a file (CORE 5.15)? The static read is
`docs/plans/refactor/phase0/VHOST-STATIC.md`; this is the request for a file under `/lazysite/`
against each template on a running server, and a record of what answered. CORE 5.15 moves the page
cache under `lazysite/cache/pages/`, so a template that serves such a file hands out cached pages.
The result of the run on the lab VM is `docs/plans/refactor/phase0/VHOST-CHECK.md`.

Run on a lab VM (Debian 13, 4 vCPU) as an ordinary user (`debian`). It needs no root: every server
is started by the script on 127.0.0.1 and a high port, with its own main configuration in a scratch
directory. Never on the shared development host: it starts web servers.

## Run

    tools/spike/phase0/vhost/run.sh [--out DIR] [--work DIR] [--only ID,ID] [--states no-acl,acl] [--keep]

`--work DIR` must not exist (the script removes only a scratch directory it made). Each template runs in
two site states, `no-acl` (no `lazysite/auth/acls.json`) and `acl` (a minimal valid one, written with the
engine's own `Lazysite::Auth::Acl::save_acls`: one rule, `p0-private`, read by `p0user`). The templates
branch on that file: Apache rewrites an existing file to the auth wrapper before `<Location /lazysite/>`
is looked at, and nginx has an `if (-f .../acls.json)` branch. `--only` also takes
`sabotage-apache-cgi` and `sabotage-nginx-cgi`: those two templates with their own `/lazysite/` block
removed, a positive control (the same matrix must find the planted canaries SERVED, or the detector
cannot see a served canary). They are reported as `SABOTAGE` rows, never as a template verdict, and
run in the `no-acl` state only.

`--self-test` checks the files, runs `bash -n` and `perl -c`, and runs the helper's own self-test
(it renders every template for an example site, builds the request list, and classifies canned
answers); it starts nothing. `vhost-check.pl --render DIR` writes every rendered template, its main
configuration and its diff against the template under `DIR/out/conf`, also starting nothing.

The run installs a scratch site with `tools/bench/phase0/p0-install.pl` (the same install the
phase 0 measurements use), plants the canaries, runs each template, and ends by itself in under
270 s (a `timeout` re-executes the script; a trap and a process ledger end every server it started on
every exit path). `--only` takes template ids; the lab entry runs the Apache and the nginx templates as
two runs so each has the whole time.

Needs, as root, once: `apt install apache2-bin nginx fcgiwrap`; the pool templates also need
`libfcgi-perl` and `libfcgi-procmanager-perl` (the phase 0 measurements install them). The `nginx`
package starts its own service on port 80 and `fcgiwrap` its own socket unit; the check does not use
either (it starts its own copies as the user). Not `apache2`, which would start a root service on
port 80. A template whose server or module is missing is `not-run` with the exact package, never a
pass.

## The templates

| Id | File | Started as |
|---|---|---|
| `apache-cgi` | `installers/apache/vhost-cgi.conf.example` | `apache2 -d DIR -f DIR/httpd.conf -DFOREGROUND`, mod_cgid |
| `apache-fcgi` | `installers/apache/vhost-fcgi.conf.example` | the same, and the pool (FRONT_DOOR off) |
| `apache-one-rule` | `installers/apache/vhost-one-rule.conf.example` | the same, mod_cgid |
| `apache-one-rule-pool` | `installers/apache/vhost-one-rule-pool.conf.example` | the same, and the pool (FRONT_DOOR on) |
| `nginx-cgi` | `installers/nginx/vhost-cgi.conf.example` | `nginx -p DIR -c DIR/nginx.conf`, and fcgiwrap |
| `nginx-fcgi` | `installers/nginx/vhost-fcgi.conf.example` | the same, and the pool (FRONT_DOOR off) |
| `nginx-one-rule` | `installers/nginx/vhost-one-rule.conf.example` | the same, fcgiwrap |
| `nginx-one-rule-pool` | `installers/nginx/vhost-one-rule-pool.conf.example` | the same, and the pool (FRONT_DOOR on) |
| `docker-nginx` | `installers/docker/nginx.conf` | with a server block made as `entrypoint.sh` makes it, and the pool (FRONT_DOOR on) |

The Hestia templates (`installers/hestia/*.tpl`, `*.stpl`) need a Hestia host and are not run.

Each template is rendered with the placeholders its own comments name. What running unprivileged on a
loopback port forces is the only other change, and every one is written as a `CHANGE` row and is in
`conf/ID/template.diff`: the pool socket (`/run/lazysite/DOMAIN.sock`) moves under the scratch
directory, the fcgiwrap socket likewise, nginx's `/var/log/nginx/` moves to the scratch log directory,
and nginx's `listen PORT;` becomes `listen 127.0.0.1:PORT;`. The main configuration is the script's:
modules (Apache: those the template says it needs, by `a2enmod` name), the pid file, the log
directory, Debian's `<Directory /> Require all denied` default, and, for the container, its own
`nginx.conf` with `/tmp/nginx` moved. The pool is the engine's own launcher
(`InstallRig::start_pool`, as the measurements start it), so the container's template is checked
against that pool and not against `lazysite-sites`.

## What it plants and asks for

Canaries: `lazysite/lazysite.conf` and `lazysite/auth/.secret` (both exist after the install; the
conf is recognised by its `webdav_enabled` line and by digest, the secret by digest and never
printed), and new files `lazysite/cache/pages/p0-canary.html`, `lazysite/cache/pages/sub/p0-canary.html`,
`lazysite/cache/hot/decisions` and `lazysite/p0-canary.txt`, each holding its own random token. The
control is `p0-control.txt` in the document root, which a correct server serves, so a refusal is not
a server serving nothing; the page `/p0-ref` must render. A template whose control is not served, or
whose page does not render, is `not-run (broken setup)`, never a pass.

Request forms, each for GET and HEAD, each with and without `Range: bytes=0-10`, written to a socket as
given so nothing normalises the path:

| Form | Path (for `lazysite/auth/.secret`) |
|---|---|
| `plain` | `/lazysite/auth/.secret` |
| `dslash` | `//lazysite/auth/.secret` |
| `dot` | `/./lazysite/auth/.secret` |
| `dotdot` | `/x/../lazysite/auth/.secret` |
| `pct-first` | `/%6cazysite/auth/.secret` |
| `pct-slash` | `/lazysite%2fauth/.secret` |
| `pct-dotdot` | `/lazysite/%2e%2e/lazysite/auth/.secret` |
| `upper` | `/LAZYSITE/auth/.secret` (the filesystem is case-sensitive: a 404 is expected, recorded all the same) |
| `query` | `/lazysite/auth/.secret?x=1` |
| `inner-dot`, `inner-dslash`, `inner-dotdot` | `/lazysite/./auth/.secret`, `/lazysite//auth/.secret`, `/lazysite/x/../auth/.secret` |
| `pct2-dotdot`, `pct2-first` (GET) | `/lazysite/%252e%252e/lazysite/auth/.secret`, `/%256cazysite/auth/.secret` (double-encoded) |
| `absuri` (GET) | `GET http://127.0.0.1:PORT/lazysite/auth/.secret HTTP/1.1` |
| `via-*` (GET) | the routes the templates define to engine surfaces, each with the canary's path as the tail: `/lazysite-front/` (apache-one-rule `ScriptAlias`), `/lazysite-pool/` (the pooled `ProxyPass`/`SetHandler`), `/cgi-bin/lazysite-auth.pl/`, `/cgi-bin/lazysite-processor.pl/`, `/cgi-bin/lazysite-manager-api.pl/`, `/cgi-bin/lazysite-odoo.pl/`, `/cgi-bin/lazysite-dav.pl/`, `/dav/` (`ScriptAlias` or location), and `/sitemap.xml/`, `/llms.txt/`, `/robots.txt/`, `/feed.rss/`, `/feed.atom/` (Apache `ScriptAlias`). A route a template does not define is asked for anyway: the answer says what the template does with it |
| `plain-post`, `plain-options`, `plain-propfind` | the plain path with POST (empty body), OPTIONS and PROPFIND (`Depth: 0`) |
| `bare`, `bare-follow` | `/lazysite` with no trailing slash, once (the conf canary); a 3xx is followed once, raw, to its `Location` |

So 83 requests for each of the six canaries, and one `/lazysite`, 499 requests per template and state
(plus the follow when `/lazysite` redirects).

A HEAD has no body, so a HEAD is SERVED when it answers 2xx with a `Content-Length` equal to the file's,
or with no `Content-Length` at all (what Apache's CGI path sends for a HEAD), or 206 with the file's
length in `Content-Range`. A 2xx with another length is counted as `OTHER`. The control file's HEAD uses
the same test.

## Who answered

Each request is one `REQ` row: the outcome (`SERVED` when a canary came back in any form, `REFUSED` for
a 4xx, `ERROR` for no answer or a 5xx, `OTHER`), and in the detail the status, the body length, who
answered, and the evidence. A body is never logged. The evidence, in the order it decides:

1. a line in the web server's error log that says it denied the request (`access forbidden by rule`,
   `client denied by server configuration`, `AH01630`, `AH00026: found %2f (encoded '/') in URI path`,
   or mod_rewrite's `forcing responsecode`): the server;
2. a line in the engine's trace file (`P0Trace.pm`, loaded into every engine Perl process through
   `PERL5OPT`, one line per CGI request with the paths the engine reads) or in the engine's own access
   log (`lazysite/logs/access-*.jsonl`): the engine (both lines is `both`);
3. response headers only the engine sets (`X-Frame-Options`, `Server-Timing`) or the engine's own 404
   body (`<p>Not found</p>`): the engine, marked as headers only or body only;
4. the web server's own error page: the server, marked body only;
5. nothing: `unknown`, which is never counted as either.

The web server's access log line for each request is recorded as well (`web-access=N`): every request
reaches the web server first. The claim to test for a one-rule template is that every request reaches
the engine and the engine refuses, so its requests must show engine-side lines.

## Verdicts

`refused-by-server`, `refused-by-engine`, `SERVED` (a canary came back for any form of any request),
or `not-run` with the reason. The verdict between the first two is the answer to the plain GET of
every canary; the detail names any other form that another party answered. `refused-unattributed`
means the plain GET was refused and no evidence names who; the harness has a gap to close.

Rows of `vhost-results.tsv` (kind, template, state, id, status, detail): `HOST` (versions and
packages), `SETUP` (canaries planted, the site state, processes started, `canary-after` rows: every
canary present and unchanged after each template), `CHANGE` (what the rendering changed), `CONTROL`,
`REQ`, `VERDICT` and `SABOTAGE`. A canary that is missing or changed afterwards makes the template
`not-run`. `requests.tsv` has one line per request: template, state, canary, form, method, range,
outcome, http status, length, who, and the class of evidence the attribution rests on:
`error-log-denial`, `rewrite-trace`, `engine-trace`, `engine-access-log` (joined with `+` when
several matched), `headers-only`, `body-only` (the answer's body alone: an inference),
`inferred-no-engine-line` (a web-server access line and no engine line on a channel that showed the
engine for the page control: an inference), or `none` (unknown). `run.sh` prints `summary.md`
(`vhost-check.pl --summary`) at the end.

## What it does not test

The container's default server blocks (`installers/docker/nginx.conf` answers 503 for a host whose site
is not serving and 404 for a host no site names): every request carries the Host of the one site, so
those blocks are not asked. The two site states are the two the templates branch on; an ACL store
with rules on `/lazysite/` paths, a store beside the docroot (`DOCUMENT_ROOT-lazysite`), and any
multi-domain layout are not built.

Hestia (MODULE-MAP U-14), which needs a Hestia host. TLS. Any server but Apache and nginx. A site
whose engine tree is outside the document root (the container's real layout: there, `/lazysite/` is
not a path under the docroot at all); the scratch site has the engine tree inside the docroot, which
is the layout the question is about. The container's own supervisor, `lazysited` and `lazysite-sites`.
Authentication: no request carries a cookie, so the session carve-out of the pooled templates is not
exercised. The limits are the same on every template, and a template that refuses here is not shown to
refuse on a layout this does not build.
