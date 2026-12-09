---
id: SM1557
title: "SM1557: faults found per CPU-hour, each month"
subtitle: "SM1551 part 4: a monthly figure from the test history and the issue record, per tier, so the target can be measured."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "the release manager, 9 December 2026 (chat): break SM1551 into sub-tasks"
area: tests
parent: SM1551
---

# Why

SM1551's measure of success is faults found per CPU-hour. Without the figure, retiring unit tests (SM1558) and adding tiers (SM1554–SM1556) cannot be judged.

# What is asked

1. **CPU-hours.** Per tier (unit, integration, smoke, soak, deb) and per month, from the test history (SM1548): the sum of each file's recorded time.
2. **Faults found.** A failure counts as a fault found when the issue record names the test file as the one that caught a real product fault. A failure fixed in the test itself, or caused by the host, does not count. The issue record needs one field for this, "caught by", filled in when a fault is closed.
3. **The report.** A tool prints a table for one month: tier, CPU-hours, faults found, faults per CPU-hour. It also lists the test files that caught each fault. It runs on ai-dev; it only reads files.
4. **The baseline.** The first report covers November and December 2026, from the four faults named in SM1551 and the history recorded since SM1548.
