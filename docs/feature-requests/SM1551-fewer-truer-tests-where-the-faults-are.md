---
id: SM1551
title: "SM1551: the target - fewer, truer tests where the faults are"
subtitle: "Load, soak and production-shape smoke tests on HPS machines take over from thousands of unit assertions; SM1548-SM1550 make the room."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-07
raised-by: "the release manager, 7 December 2026 (chat): '5 looks like the right target'"
area: tests
status-note: "Accepted as the target in chat on 7 December 2026. SM1548 (history), SM1550 (selection) and SM1549 (pruning) come first; this is built as they free the cost."
---

# Why

- **Where the real faults came from.** The four real product faults that the suite caught (review of 7 December 2026) were all timing or concurrency faults found under load:
  - a status-versus-503 ordering fault;
  - a finished backup refused;
  - the WebDAV TERM hang;
  - a stale-registry race.
- **What the suite missed.** The two faults in n981 were found in the field, because the production shape differed from what the tests ran: a script run as a program, and the docker image as shipped. Thousands of unit assertions missed both.

# What is asked

1. **A load and soak tier on an HPS machine.** It drives a real install (pool, front door, nginx) with concurrent requests, TERMs, restarts and timeouts for a bounded time, and checks for lost or wrong answers and leaked processes. It runs nightly on the build machine or a lab VM, never on ai-dev.
2. **Production-shape smoke tests:**
   - every shipped CGI and tool is run as a program, as it is deployed (the n981 class);
   - the docker image is started as shipped (SM1547);
   - a deb install is done on a clean VM.

   Each one fetches a page, a static file and an API answer.
3. **As SM1549 frees cost,** unit tests that only re-prove what these tiers prove at the real boundary are retired, area by area, with the release manager's list.
4. **A measure of success:** faults found per CPU-hour. SM1548's history and the issue record give it, reported each month.
