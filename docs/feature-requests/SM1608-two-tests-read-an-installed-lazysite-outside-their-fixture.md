---
id: SM1608
title: "SM1608: two tests read an installed lazysite outside their fixture"
subtitle: "t/unit/daemon/05 and t/unit/tools/72 pass on a clean machine and fail on one that carries a lazysite package and site trees."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-20
raised-by: "the lazysite testing agent, lab machine lazysite-dev-1, 19 December 2026"
area: tests
status-note: "SHIPPED (next release) - the code is right and the tests leaked: the extension lookup ends at the packaged directory and the CLI advice names `lazysite` when one is on PATH. daemon/05 points Extensions::PACKAGED at an empty directory and tools/72 sets LAZYSITE_CLI; both hold with a package stand-in."
---

# What happens

On a machine carrying the `lazysite-common` 0.17.17 package, nginx with two lazysite vhosts and site trees under `/srv/www` (v0.17.17), two tests failed; on the same machine returned to clean, with no lazysite package (v0.17.18), both passed:

- `t/unit/daemon/05-the-real-jobs-do-real-work.t`, subtest "no extension": with the fixture site's `extensions/stats.pl` removed and `$0` pointed at a path that does not exist, the scheduler still found and ran a `stats.pl`, so "no extension: error" got `ok`. The testing agent's reading is that the lookup reached the installed package under `/usr/share/lazysite`.
- `t/unit/tools/72-there-is-one-documented-way-to-repair-a-site.t`, the stdout check: fix-perms' stdout contained "lazysite repair".

The host and the release both differed between the two runs; they have not been separated.

# What is asked

1. Find what each test reads outside its fixture (the scheduler's extension lookup order; what fix-perms runs or loads when a package is installed) and confine the test to its fixture, or the code to its docroot where the lookup is wrong.
2. A way to prove it: run both with an engine tree present at the package path, without root (an environment override the code already honours, or a fixture that stands in for it).

# Order

A test fix; small. The gate's build image carries no lazysite package, so the gate is not affected; a developer or lab machine with one installed is.
