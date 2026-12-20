---
id: SM1603
title: "SM1603: lazysite-sites check reports 24 failures on a healthy container site, expecting www-data where each site has its own uid and group"
subtitle: "In the container every site runs as its own uid and group (SM1361 R1). `lazysite-sites check NAME` compares each store's group with `www-data` and reports 24 failures, rc 1, on a site that serves and restores correctly."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-19
raised-by: "the lazysite testing agent, gate 1 (the restore rehearsal) on 0.17.17, lab machine lazysite-dev-1, 19 December 2026"
area: install
status-note: "SHIPPED (next release) - lazysite-spawn group NAME says the site's gid; the entrypoint passes it to install.pl and lazysite-sites check passes it to the check as --group: 0 failures on a healthy site. Test: tools/1011."
---

# What happens

Gate 1 route 3: `lazysite-sites check g3` on a healthy, serving site returned rc 1 with 24 failures, each "group is 20000, expected www-data". The container gives the site uid and group 20000.

# What is asked

1. The check takes the expected group from how the site is run: in the container, the site's own group (from `uids.conf`, or what the launcher reads); elsewhere the serving group as now. One place decides it, shared with the installer (SM1599).
2. A test in the container tier: `lazysite-sites check` on a freshly added site reports 0 failures.

# Order

A fix; small. A check that fails on every healthy container site teaches the operator to ignore it.

Logs and scripts: `/srv/projects/lazysite/testing/tmp/gate1/`; the reports are archived in the dev inbox, 2026-12-19-from-testing-gate-1-route-*.md.
