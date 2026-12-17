---
id: SM1548
title: "SM1548: every suite run records each test file's result and time"
subtitle: "A small history of pass, fail, skip and seconds per file, so that pruning, tiering and flake-hunting rest on evidence."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-07
raised-by: "the release manager, 7 December 2026 (chat), after the test-suite review: 'go 1, 2 and 3'"
area: tests
status-note: "SHIPPED (0.17.14): Accepted in chat on 7 December 2026. The first of three test-suite changes (SM1548, SM1549, SM1550) toward the target in SM1551."
---

# What was seen

The test-suite review of 7 December 2026 (`tmp/test-suite-review-2026-12-07.md`) found that the suite has 2,059 files and 35,000 tests, and costs about 3–3.5 CPU-hours a run. Only 14 files appear in any failure record, and 4 of those caught a real product fault. That evidence is thin. No per-file history and no per-file time is kept. Failures on branches before landing are never recorded, and only the last 14 nightly logs exist.

# What is asked

1. Every whole-suite run records one row per test file:
   - which run (`nightly`, `branch`, `gate` or `local`, and where);
   - the commit;
   - the file;
   - the result (`pass`, `fail`, `skip` or `timeout`);
   - the number of tests;
   - the seconds it took.

   This covers the build machine's runs (build-run, nightly-remote), `tools/suite.sh`, the release gate and the handoff. Use `prove --timer` or a TAP archive; nothing new runs.
2. The rows are kept on ai-dev in one append-only store under `tmp/test-history/` (a TSV or SQLite file), fetched back from the build machine with the run's log. They are kept for at least 180 days.
3. **`tools/test-history.pl`** answers:
   - files that never failed in N days;
   - files that failed, how often, and on which commits;
   - the slowest files;
   - files whose failures came and went on the same commit (flakes).

# Not in scope

- Deciding what to delete. That is SM1549.
