---
id: SM1558
title: "SM1558: retire the unit tests that the real boundary proves"
subtitle: "SM1551 part 5: area by area, from the per-file coverage ranking and the release manager's list, remove tests that only re-prove what SM1554-SM1556 prove."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-09
raised-by: "the release manager, 9 December 2026 (chat): break SM1551 into sub-tasks"
area: tests
parent: SM1551
status-note: "SHIPPED (0.17.14): Amendment built 2026-12-10 (release manager, chat): per-file coverage keeps a keyed store, takes a tier and a time budget, measures only what changed, and ranks from current sets. The removals still wait for the basket (ruling 371) and a full ranking."
---

# Why

The new tiers cost CPU-hours. That cost is met by removing tests whose every line is also proved at the real boundary, so the suite gets truer without getting slower.

# What is asked

1. **The candidates.** For one area at a time, a candidate is a test file:
   - whose unique coverage is nil, by SM1549's per-file ranking (`tools/coverage-remote.sh`); and
   - whose subject is exercised by SM1554, SM1555 or SM1556.
2. **The list.** The release manager receives each area's candidate list, one line per file with its time and the tier that covers it, and marks which go.
3. **The change.** One commit per area removes the marked files with SM1549's `tools/suite-prune.pl`, and records in the commit the CPU time it saves.
4. **The rule.** A test that ever caught a real fault (SM1557's "caught by") is never a candidate.
5. **Order.** It starts once SM1554 has landed and a coverage ranking has run, with the area that has the most candidates.

# Amendment, 10 December 2026: the ranking is filled a bit at a time

The release manager ruled on 10 December 2026 (chat) that the coverage ranking this filing needs is built as below. A single whole-suite run is not used.

## What the first run showed

The first per-file run on `aidev-ctr-1` (run 20261209T225131Z, `main` at ec9ab1880, 4 jobs) reached its 36,000-second limit after 823 of about 2,100 test files. The files it timed:

- integration: 289 files, 80,410 s, about 280 s each;
- tools: 292 files, 51,002 s, about 175 s each;
- lint: 234 files, 3,551 s;
- unit: 1,209 files, not reached.

Most of the time goes to the tests that start many perl processes (the CGIs). Every one of those processes is instrumented and writes the cover database. The run also collected five criteria, of which the ranking reads two (lines and branches). At that rate, a whole-suite run at 4 jobs takes about 26 hours. A run that long rarely finishes.

## What is built instead

1. **A store, not a run.** Each test file's set is saved as soon as that file finishes. It is keyed by a hash of the test file and of every source file the set touches. A run is given a time budget, stops cleanly when the budget is spent, and the next run continues where it stopped. A run that is stopped or times out loses nothing it measured.
2. **Increments.** Once the store is full, a run measures again only the files whose test changed, or whose covered sources changed.
3. **Less instrumentation.** Only the line and branch criteria are collected, and `lib/`, the extensions and the CGIs are selected rather than other paths ignored. The speed-up is measured on about 20 files before it is adopted.
4. **Tiers on their own budgets.**
   - Unit is measured first and kept current nightly.
   - Tools and integration have a weekly budget.
   - Lint is not measured: it covers no product code, and is judged another way.
5. **A ranking from what is stored.** It is produced at any time and says how many files are not yet measured. Each directory's ranking can be used once that directory is complete, since this filing's candidates are same-directory siblings.

## Where it changes

- `tools/coverage-per-file.sh` and `tools/coverage-unique.pl`, with their tests.
- `cover-run` in `tools/build-host/bin` (SM1560). That needs a new scripts archive installed on `aidev-ctr-1` by hps-tenant.

## Order

Built after the basket (SM1480, ruling 371). The partial ranking of the first run is kept as `tmp/build-node/kept-logs/cover-20261209T225131Z-partial.txt` on ai-dev, and is not committed. It is a first look only:

- 184 of the 823 files cover lines, but none that no other file also covers;
- 64 of those lie wholly inside a sibling file in the same directory;
- 279 cover no product line;
- 15 did not pass under cover.
