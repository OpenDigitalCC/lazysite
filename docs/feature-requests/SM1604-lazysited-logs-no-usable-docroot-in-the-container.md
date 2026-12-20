---
id: SM1604
title: "SM1604: the container's log repeats \"lazysited: no usable docroot\" with no site, and once more with a site serving"
subtitle: "The container log printed \"lazysited: no usable docroot (--docroot DIR)\" six times in its first minute with no site listed, and once more after a restore with the site serving."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-19
raised-by: "the lazysite testing agent, gate 1 (the restore rehearsal) on 0.17.17, lab machine lazysite-dev-1, 19 December 2026"
area: install
status-note: "SHIPPED (next release) - the runtime was started as root in the container's group, which cannot reach a site's 2770 folder (no DAC_OVERRIDE), so lazysited failed its docroot test and the supervisor retried every 5 s. lazysite-spawn daemon now starts it in the site's group. Test: tools/1014."
---

# What happens

Gate 1 route 3, the shipped 0.17.17 container: the log repeats "lazysited: no usable docroot (--docroot DIR)" six times in the first minute with no site, and once after the volume restore with the site serving.

# What is asked

1. Find which process starts `lazysited` without a docroot in the container, and why it repeats (a supervisor restarting it?).
2. With no site, nothing starts it (or it waits quietly); with sites, it is started per site with its docroot. No repeated error line on a healthy container.
3. A test in the container tier: a fresh container's first minute logs no `no usable docroot`.

# Order

Small; a fix (a repeated error line on a healthy container hides real ones).

Logs and scripts: `/srv/projects/lazysite/testing/tmp/gate1/`; the reports are archived in the dev inbox, 2026-12-19-from-testing-gate-1-route-*.md.
