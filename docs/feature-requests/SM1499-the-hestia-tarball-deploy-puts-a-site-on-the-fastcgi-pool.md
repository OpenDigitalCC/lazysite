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
status-note: "SHIPPED (0.17.4): on n881. Default on for a lazysite-app site (ruling 292), --pool on|off per domain in the registry entry, launcher and unit installed by the deploy, pool checked before the template changes."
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
