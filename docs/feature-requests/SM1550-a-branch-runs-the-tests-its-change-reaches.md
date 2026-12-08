---
id: SM1550
title: "SM1550: a branch's handoff runs the lints and the tests its change reaches; the full suite runs nightly on the build machine"
subtitle: "The handoff selects tests by the files a branch changed; the whole suite runs on the build machine each night and at the release gate."
brand: plain
standard-margins: true
status: partial
raised: 2026-12-07
raised-by: "the release manager, 7 December 2026 (chat), after the test-suite review: 'go 1, 2 and 3'"
area: tests
status-note: "Built, held for review: the handoff runs all of t/lint/ plus the tests its changed files reach; a selection that widens (lib/, t/lib/, runners, unknown paths), and --full, run the whole suite on the build machine, never here. Selection kept; test-history.pl map-faults reports misses. PARTIAL: the release gate and nightly full runs are SM1545's."
---

# What is asked

1. **`tools/handoff.sh` runs `t/lint/` plus the tests that the branch's changed files reach.**
   - It builds on `tools/precheck-select.sh` and `tools/precheck-areas.pl`, which already map changed paths to test areas.
   - A change to a shared library (`lib/`, `t/lib/`) or to a runner reaches everything that uses it.
   - When the map cannot decide, it runs more, never less.
2. **The selection is printed and kept with the handoff's record,** so that a reviewer sees what ran.
3. **The full suite still runs** on the build machine for each offered branch (build-run), every night on main (nightly-remote) and at the release gate (SM1545). A fault the selection missed is caught there within a day.
4. **SM1548's history checks the map.** A file that fails in a full run on a change the selection did not reach is a map fault, and it is reported as such.

# Not in scope

- The release gate itself (SM1545).
