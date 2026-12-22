---
id: SM1629
title: "SM1629: the container lays a pool conf for each site"
subtitle: "The container starts each site's pool with environment only, so the warm-fork parent of an extension endpoint, which starts only where a pool conf exists, never starts there. The owner ruled on 22 December 2026 that the container lays the conf."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - the entrypoint lays /srv/sites/.pools/NAME/NAME.conf (CONTAINER=1, DOCROOT=, FRONT_DOOR=1, CGIBIN=, SOCKET=, WORKERS=; site group, 0640, in a 0750 directory) before a site's runtime and pool start, and gives each process for the site that directory as LAZYSITE_POOLS_DIR; the check reads CONTAINER=1. Test: t/tools/1642."
raised: 2026-12-22
raised-by: "the lazysite dev agent, from SM1592; owner ruling 22 December 2026"
area: install
---

# What happens

The container starts each site's pool in `installers/docker/entrypoint.sh` (the pool start in `site_supervisor`) with environment only: `DOCROOT`, `FRONT_DOOR=1`, `CGIBIN="$ENGINE"`, `WORKERS`, through `lazysite-spawn pool`. No pool conf file is written.

A warm-fork parent of an extension endpoint starts only where the site has a pool conf. `Lazysite::Paths::pool_conf_for($docroot)` (`lib/Lazysite/Paths.pm:329`) scans `$LAZYSITE_POOLS_DIR` or `/etc/lazysite/pools` for a `.conf` whose `DOCROOT=` matches, and the Odoo endpoint's `wanted` (`extensions/odoo/lib/Lazysite/Daemon/Service/OdooEndpoint.pm`) returns 0 without one (ruling SM1226: the parent runs only where a front end hands the endpoint to it). `pool_front_door_for` reads `FRONT_DOOR=` from the same conf.

So in the container the one-rule front door would route the endpoint to its parent, but the parent never starts. The image has no `/etc/lazysite/pools`, and odoo had to lay a conf by hand (SM1592).

# What is asked

1. The container lays a pool conf for each site, `NAME.conf`, before it starts the site's runtime and pool. It holds `DOCROOT=`, `FRONT_DOOR=1` and `CGIBIN=` with the values the pool is started with, computed once and used for the conf and for the pool's environment, and `CONTAINER=1`, `SOCKET=` and `WORKERS=`. `CONTAINER=1` says to `lazysite check` that the pool is the container's: the pool status line reads `SOCKET=` and says "not visible to this user" for a socket the site's user cannot reach, the limits line takes the container branch (LAZYSITE_CPU_QUOTA, LAZYSITE_MEMORY_MAX, LAZYSITE_RELAY_NICE), and the store-owners check does not ask `USER=`. A conf without the key is read as before (Hestia, tarball: ruling 203).
2. The place is `/srv/sites/.pools` (mode 0711): the volume, because `/run/lazysite` is root's and the web server's group's (2770), which a site's user is not in. Each site has a directory `NAME` (root, the site's group, 0750) holding `NAME.conf` (0640, the same group), so no site lists the others or reads another's conf. The place is fixed: an operator's `LAZYSITE_POOLS_DIR` is not read and a hand-laid conf is not read (`LAZYSITE_CONTAINER_POOLS` moves it, for tests).
3. Each process started for a site (the runtime, its `--wanted` probe, the pool, commands run as the site, the install-time health check, `lazysite-sites check NAME`) is given `LAZYSITE_POOLS_DIR` and `LAZYSITE_CHECK_POOLS` naming that site's directory. FCGI request workers do not read it; no request-time reader exists.
4. A removed site's conf and directory are removed with it (both removal loops of the reconcile); at start the container removes what it laid before (directories named as sites, with their conf and temp files) and nothing else. A failed write is logged once per site supervisor.
5. The container README says all this; the docs that said to lay a conf by hand are corrected.

# Not asked

No change to ruling 203 for Hestia or tarball sites. No change to `lazysite-pool.pl`'s own reading of its environment. Nothing extension-named in core (ruling 370): the conf is generic, and the Odoo endpoint benefits without core naming it.
