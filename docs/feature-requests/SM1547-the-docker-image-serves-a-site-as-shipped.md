---
id: SM1547
title: "SM1547: the docker image serves a site as shipped, and a smoke test proves it"
subtitle: "The shipped compose hardening, entrypoint and pool start-up work together in a container; a test starts the image with one site and fetches a page and a static file."
brand: plain
standard-margins: true
status: partial
raised: 2026-12-06
raised-by: "BOOM Lab (odoo/boomlab, rig-1), 6 December 2026: inbox note 'lazysite 0.17.13 docker image: seven things needed to serve two sites'"
area: install
status-note: "Built: code fixes for items 1-7, no capability added, tools/docker-smoke.sh and its build-run step. Awaits the first docker smoke on the build machine (rootless Docker), which no agent can run on ai-dev."
---

# What was seen

BOOM Lab ran the production image (`installers/docker`, built from the 0.17.13 tarball) with the shipped compose hardening unchanged: two sites, nginx in front, the persistent FastCGI pool, on Debian 13 with rootful Docker. No site was served until the lab made these changes (its `rig/compose.yaml`, `rig/entrypoint.sh`, `rig/nginx-wrap.sh` and `rig/site-import.sh` are the reference case):

1. **No KILL capability.** The root supervisor cannot signal nginx, the waker or a pool, all of which run as other users under `cap_drop: ALL`. nginx is never reloaded, and every site answers 404.
2. **No DAC_READ_SEARCH.** The pool checks its docroot (mode 2770, owned by the site) before it drops to the site's uid, and exits with "DOCROOT is not a directory".
3. **On-demand start cannot work.** The waker runs as the web server's user with no capabilities and cannot signal the root supervisor. The first request to a stopped site waits out its budget and gets 503.
4. **/dev/stdout is root-only.** Docker's stdout and stderr pipes are mode 0600, owned by root, so nginx running as the web server's user cannot open its logs.
5. **`nginx -t` in the entrypoint fails** for the same reason, so every configuration is refused.
6. **The service key mode.** The health check rightly refuses a key that is not 0600, but the import does not set it and the refusal does not name the file.
7. **`lazysite-site-move.pl export` refuses a dev-server site** (no install state), so there is no route from a dev site to a site package.

# What is asked

- The image serves a site with the shipped compose file and entrypoint, with the fewest capabilities that work. Prefer a code fix to a capability: the pool checks its docroot after it drops to the site's uid (item 2), and the supervisor's signalling and the waker's request reach the supervisor in a way that needs no extra capability where one exists (items 1 and 3). Any capability that stays is named in the compose file with its reason.
- nginx's logs and its `-t` test work as the web server's user in a container (items 4 and 5).
- The import sets the service key to 0600, and the health check's refusal names the file (item 6).
- `lazysite-site-move.pl export` either works for a dev-server site or refuses with the route to take (item 7).
- **A smoke test** builds the image, starts it with one site, and fetches a page and a static file. It runs on the build machine, never on ai-dev, and is skipped where Docker is absent.

# Not in scope

- The Odoo connection's own HTTP client ignoring `SSL_CERT_FILE` (the lab used `odoo_ca_file`, which is the documented setting); filed separately if wanted.
