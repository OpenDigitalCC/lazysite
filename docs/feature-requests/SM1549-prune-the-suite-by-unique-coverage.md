---
id: SM1549
title: "SM1549: prune the suite by what each file alone covers"
subtitle: "Per-file coverage on the build machine finds test files that cover nothing no other file covers; those are merged, moved to a monthly run, or deleted."
brand: plain
standard-margins: true
status: partial
raised: 2026-12-07
raised-by: "the release manager, 7 December 2026 (chat), after the test-suite review: 'go 1, 2 and 3'"
area: tests
status-note: "Built 8 December 2026: per-file coverage run, unique-coverage ranking, suite-prune.pl list, monthly tier (empty). The candidate list awaits the first build-machine run; nothing is removed before the release manager rules."
---

# What is asked

1. **A per-file coverage run on the build machine, never on ai-dev.** It records which lines and branches each test file covers, using Devel::Cover per file. `tools/coverage.sh` already measures coverage in parts.
2. **A report that ranks test files by unique coverage:** the lines and branches that no other file reaches. It is joined with SM1548's history (failures and seconds), so each file shows what it alone guards, whether it ever failed, and what it costs.
3. **Candidates.** A file is a candidate when it has no unique coverage and no recorded failure in 60 days. Each candidate gets one of:
   - **merge** into a table-driven file;
   - **monthly** (a tier run once a month on the build machine);
   - **delete**.

   Lints, which pin facts rather than cover code, are judged separately: does the fact still matter?
4. **The list goes to the release manager before anything is removed.** Removals land in batches by area, each with a build-machine full suite.
5. **A growth rule, recorded in `CLAUDE.md`:** a fix extends an existing file or table, and a new file is for a new feature. A prose-pinning lint or an exact-list pin is retired when its area is next touched.

# Risk

A test with no unique line coverage can still guard an ordering or a concurrency path, as four of the real faults found were. Timing, load and integration files are therefore never deleted on coverage alone.
