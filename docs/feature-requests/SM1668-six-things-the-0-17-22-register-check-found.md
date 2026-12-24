---
id: SM1668
title: "SM1668: six things the check of the 0.17.22 register entries found in the code"
subtitle: "Writes and locks that would follow a planted link, two settings read from the environment in production code, a log line that carries a visitor's query string, and a guard that compares a path as text."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - found on 24 December 2026 while the register entries for 0.17.22 were drafted and checked against the code. Each is named in its register entry as residual risk. None was exploited or reproduced by a run; each is read from the code. To be fixed one by one."
raised: 2026-12-24
raised-by: "the lazysite dev agent, from the check of the 0.17.22 register entries, 24 December 2026"
area: security
---

# Where these come from

The gate of 0.17.22 asked for entries in the significant-change register. An agent drafted them from the code and a second checked them against the code. Six points came out that are about the code and not about the entries. Each is in the register as residual risk; this filing is the work item.

Each needs someone who can already create a file in a directory of the site's own (the site user, or the web process). None gives a visitor that. The risk is what a later, more privileged run then does at the planted name.

# The six

1. **The Odoo declaration hold is written through a name a link could hold.** `remember_refusal` in `extensions/odoo/lib/Lazysite/Odoo/Decl.pm` opens `FILE.tmp.PID` for writing with no exclusive create and no no-follow, then sets its mode and renames it. A caller with no account reaches this write by calling a public binding that the stored declaration refuses (SM1658), at most once a minute for each binding, when the daemon is on. A link planted at the temporary name would be written through, as the web process.
2. **The statistics lock is opened with no no-follow.** `_lock_open` in `extensions/stats.pl` creates `cache/stats-export.lock` with `O_RDWR|O_CREAT`. The daemon refuses to run as root and the manager runs as the web user, but nothing stops an operator running `stats.pl` by hand as root, and a link at that name would then have its target created.
3. **A test pause is read from the environment in the statistics extension's production code** (`LAZYSITE_STATS_TEST_PAUSE`, SM1643), and **the robots extension reads its lock wait from the environment** (`LAZYSITE_ROBOTS_LOCK_WAIT`, 0 to 30, SM1645). A web request cannot set either. Each should be a test seam that production code does not read, or be declared as a setting.
4. **The installer's put-back of a page left aside renames by path in host cache directories.** `restore_asides` in `install.pl` (SM1630) lists a host cache directory with a test that follows a link and renames with no link guard, and it now runs on more runs than before. SM1632 gave the installer's other renames a held directory; this one was outside it.
5. **The 301 for a trailing slash logs the visitor's query string.** The INFO line written for the redirect (SM1649, `lazysite-processor/pipeline.pm`) carries the target with its query string, for every such request from anyone.
6. **The guard on an extension's settings file compares the path as text.** `lib/Lazysite/Manager/Extensions.pm` refuses `lazysite/lazysite.conf` by a string compare (SM1641); `lazysite//lazysite.conf` and `lazysite/./lazysite.conf` pass it. Only an extension's own descriptor supplies the name, so this needs a hostile extension.

Also seen, in SM1632's own branch: the backup archive's rename re-opens its directory by path and does not use the handle it held earlier, so a directory swapped for another real directory between the two opens is not held against.

# What is asked

- 1 and 2: open by a handle that refuses a link, as the robots extension's lock and the installer's SM1609 writes do.
- 3: remove the two environment reads from production code, or declare them.
- 4: bring `restore_asides` under the held-directory writes of SM1621 and SM1632.
- 5: log the path without the query string.
- 6: compare the resolved path.
- A test for each, seen red.

# Not checked

- None of the six was reproduced by a run.
- The mode and ownership of `lazysite/odoo/decl/` and `cache/` on an installed site, which decide who could plant a link.
- Whether other temporary-file writes in the extensions follow the same pattern as point 1.

# Related

- SM1658, SM1643, SM1645, SM1630, SM1632, SM1649, SM1641, SM1609, SM1621.
