---
id: SM1668
title: "SM1668: six things the check of the 0.17.22 register entries found in the code"
subtitle: "Writes and locks that would follow a planted link, two settings read from the environment in production code, a log line that carries a visitor's query string, and a guard that compares a path as text."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (0.17.22): CANDIDATE - found 24 December 2026 from the check of the 0.17.22 register entries. Points 1, 2, 5 and 6 are built (26 December 2026, held branch), each with a test seen red first. Points 3 (two environment reads) and 4 (restore_asides) and the archive rename are left for a later branch."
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

# Built on 26 December 2026

Points 1, 2, 5 and 6 are built, one commit each with its own test, each seen red against the code before the change and green after. The status stays `candidate`: points 3 and 4 and the archive rename are open.

1. Closed. `Lazysite::Odoo::Decl::_write_through_tmp` (new, `extensions/odoo/lib/Lazysite/Odoo/Decl.pm`) creates `FILE.tmp.PID` with `sysopen` and `O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW` at mode 0660 (mode set on the handle, so the umask does not narrow it), then renames. A name already there, a planted link or the leftover of a dead process with the same pid, makes the create fail with EEXIST; it is removed once (`unlink` never follows a link, so a link's target is untouched) and the create is made again, because a leftover of a dead process is garbage and the pid cannot be told apart from a planter's guess. A second refusal dies and the caller treats it as a store that cannot be written, as before (`remember_refusal` answers 0, `store` answers 0 with its WARN); no new failure a caller can see. `store`, the same three lines in the same module, uses the helper too. Test: t/unit/odoo/1668.
2. Closed. `_lock_open` in `extensions/stats.pl` opens the lock with `O_NOFOLLOW` on both opens, the read-write create and the read-only fallback. A link at the name makes both fail; the caller then does what it does when the lock cannot be had at all (SM1665): the call goes on without a lock, says so once on STDERR and answers. Test: t/unit/extensions/1668 (a link to a path that does not exist leaves the target uncreated).
5. Closed. `_trailing_slash_redirect` in `lazysite-processor/pipeline.pm` logs the percent-encoded path and nothing of the query string; the `Location` header is as before. No module is added to the render path. Test: t/integration/1668.
6. Closed. `_normal_config_file` (new, `lib/Lazysite/Manager/Extensions.pm`) collapses repeated slashes, drops `.` segments and the leading slash, and refuses a `..` segment, with no filesystem call. The save's choice of the site's own conf, `_remove_stray_extension_conf` and `_extension_conf_path` all use it. One finding beyond the filing: `./lazysite/lazysite.conf` was resolved under the docroot and not under the settings folder, and now resolves as the plain spelling does. Test: t/unit/manager/1668.

Other temporary-file writes in `extensions/odoo/lib/Lazysite/Odoo/` that follow the same pattern and are left, because each is a plain `open` then `rename` in code beyond the filing's scope and not the same three lines: `Daemon.pm` (two writes, near lines 368 and 459), `Odoo.pm` (near lines 549, 2140, 3974 and 4135, the last three with `secure_write_perms` by name). They want the same helper in a later change.

From the check of this build by a second agent, read from the code (26 December 2026):

- Point 1: a link in place of the declaration folder itself (`decl` under the store) is still followed by `make_path`, as it was before; only the temporary name is held.
- Point 2: someone who can plant a link at the lock name now switches the lock off, where before the link's target was created. Calls then run without a lock and may redo each other's work; each says so on STDERR.
- Point 6: a settings-file name of `.` or `/` is now refused, where before it resolved to the docroot itself. No descriptor in the tree uses either.
