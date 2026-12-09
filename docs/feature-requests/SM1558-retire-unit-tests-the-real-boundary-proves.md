---
id: SM1558
title: "SM1558: retire the unit tests that the real boundary proves"
subtitle: "SM1551 part 5: area by area, from the per-file coverage ranking and the release manager's list, remove tests that only re-prove what SM1554-SM1556 prove."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "the release manager, 9 December 2026 (chat): break SM1551 into sub-tasks"
area: tests
parent: SM1551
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
