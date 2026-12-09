---
id: SM1555
title: "SM1555: a load and soak tier on the build machine"
subtitle: "SM1551 part 2: drive a real install for a bounded time with concurrent requests, TERMs, restarts and timeouts, and count lost or wrong answers and leaked processes."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "the release manager, 9 December 2026 (chat): break SM1551 into sub-tasks"
area: tests
parent: SM1551
---

# Why

The four real product faults the suite caught were timing or concurrency faults found under load (SM1551). They were found by chance, in tests written for other things.

# What is asked

1. **A soak driver.** It runs against a real install: the pool, the front door and nginx. For a fixed time (default 20 minutes), it sends concurrent requests over the page, static, API, form and WebDAV surfaces. Meanwhile, at random intervals, it TERMs workers, restarts the pool and lets requests time out.
2. **What it checks:**
   - every request gets an answer;
   - every answer is the right one for its URL (status and a body marker);
   - no answer is a 5xx except during a restart window it caused;
   - at the end, no process of the install is left over and no worker exceeds its memory limit.
3. **Where and when.** It runs nightly on the build machine, after the suite, as its own tier word to build-run. It never runs on ai-dev; the driver refuses to start there.
4. **Report.** One summary line (requests, wrong, lost, leaked, 5xx outside windows), and the first few failures in full. The result is recorded in the test history (SM1548) as one row.
