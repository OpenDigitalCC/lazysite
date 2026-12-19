---
id: SM1592
title: "SM1592: a pool conf laid before a container's site serves does not make lazysite check refuse the site"
subtitle: "In BOOM Lab's container, a pool conf (DOCROOT= only) present at container start made lazysite 0.17.14's check fail both sites with 'pool engine: the site's own engine is missing'; with the conf laid only once the sites serve, they run."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (0.17.18) - the check was wrong for a container site. report_pool_engine now finds the shared engine (SHARED-ENGINE in the tree the check runs from, as the launcher reads it) and fails only if its processor or lib is missing; a Hestia or tarball site is refused as before (ruling 203). Test: t/tools/999."
raised: 2026-12-18
raised-by: "odoo, from the SM1576 measurement rig on aidev-odoodev-1 (note of 18 December 2026, 01:05 UTC)"
area: install
---

# What happens

odoo's rig gives each site a pool conf in `LAZYSITE_POOLS_DIR` that holds only `DOCROOT=`, so that lazysited starts the Odoo endpoint's warm-fork parent (`OdooEndpoint.pm` `wanted` uses `Lazysite::Paths::pool_conf_for`). With that conf present when the container started, lazysite 0.17.14's install check refused both sites: "pool engine: the site's own engine is missing". odoo says `lazysite-sites restart NAME` would be refused on the same grounds while the conf is in place. Laying the conf only once a site serves avoids it.

`report_pool_engine` in `tools/lazysite-check.pl` (ruling 203) looks for the site's own engine beside the docroot: `cgi-bin/lazysite-processor.pl`, `cgi-bin/lazysite-processor/` and `lib/Lazysite`, or the `CGIBIN=` the conf names. When a pool conf exists and those are missing, it reports FAIL. A site in lazysite's container runs the shared engine (SM1361). Whether that engine is laid beside each docroot is Unconfirmed. So is whether the container's own pool confs name `CGIBIN=`.

The container image has no `/etc/lazysite/pools` (odoo), so a site there has a warm-fork parent only if a pool conf is laid by hand. No supported way to give one exists.

# What is asked

1. **Find which side is right.** Read the container's layout. Either the check is wrong for the shared engine, or the conf odoo lays lacks a key the container's sites need (`CGIBIN=`).
2. **Fix that side.**
   - If the check is wrong, it should find the engine a container site actually runs.
   - If the conf lacks a key, the docs should say what a pool conf in the container must hold. If it is wanted, the container should lay one for each site, so the warm-fork parent runs without a hand-made file.
3. **A test** that reproduces the refusal and shows it gone.

# Not asked

- No change to ruling 203 for a Hestia or tarball site: a pool runs the site's own engine and refuses otherwise.

# Order

Any time. It helps SM1576's rows on the container.
