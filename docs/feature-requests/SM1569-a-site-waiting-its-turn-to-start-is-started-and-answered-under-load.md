---
id: SM1569
title: "SM1569: a site waiting its turn to start is started and answered under load"
subtitle: "t/tools/810 (SM1477, the container's start-on-first-request) fails now and then on both build machines. In the build image, two of four sites queued behind LAZYSITE_MAX_STARTS were never started within 25 s, and a request to an idled site could not connect. The test also hides that last failure as an empty answer."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "lazysite (whole-suite runs of SM1555 and SM1560, 9 December 2026)"
area: container
---

# What happens

`t/tools/810` runs the real entrypoint, the real waker (`installers/docker/lazysite-waker`) and the real `lazysite-sites` against a stub engine. It has `LAZYSITE_MAX_STARTS=2`, `LAZYSITE_WAKE_BUDGET=10` and stub pools that listen after a set delay. Three runs on 9 December 2026:

- **Build image, `-j 4` (run 20261209T145510Z, SM1560 at ccb163d35):**
  - *Bounded concurrent starts.* First requests to four idle sites s1-s4, read for up to the budget plus 15 s. Two were answered and two were not ("all four are answered": got 2, expected 4); only two pools started ("each started once": got 2). The check that at most 2 start at once passed, so the two waiting sites were never started in time.
  - *Restart after idle.* alpha went idle, its socket was held again (both passed). Then the next request could not connect: `request('alpha')` returned nothing, and the test recorded an empty answer and one pool start where it wants two.
- **Build image, `-j 6` (run 20261209T114606Z):** 810 passed.
- **Old build machine, `-j 6` (run 20261209T092159Z, SM1555):** "delta is started" failed. delta's first request got the designed 503 "This site is starting" after the 10 s budget, while lint 02 ran beside it.

810 passes on the development host. The failures move between checks and between runs, under load from the rest of the suite.

# The test hides a failure

`request()` ends `or return;` when the connect fails. In `answer( request('alpha'), $BUDGET + 5 )` the empty list shifts the arguments, so `answer` gets the budget as its handle and no time. It returns '' at once, with the warnings "Use of uninitialized value $secs" and "close() on unopened filehandle". The connect error itself is never reported.

# What is asked

1. **Make the test say what failed.**
   - `request()` returns undef, or dies with the connect error (`$@`/`$!`), and the caller reports it.
   - The concurrent-start block reports, for a site that was not answered, its waker state and the files under `run/{wake,starting,idle}` at the end.
2. **Find whether the waker or the test is at fault.**
   - Reproduce under load on a build host (never on ai-dev): the suite's own neighbours, or 810 run several times at once with `-j`.
   - For the queued sites: does the waker start a waiting site when a slot frees, and within what time? Is the 25 s the test allows enough for two rounds of a pool that listens after its set delay, on a loaded host?
   - For the restart: what refuses or drops the connect on a held socket just after idle? Is it a window between the pool's exit and the waker holding the socket again, or the listen backlog?
3. **Fix the cause.**
   - If it is the waker: a queued site is started as soon as a slot frees, and a held socket accepts from the moment it is held. Each gets a test that does not depend on timing where it can.
   - If it is only the test's allowance: derive it from the stub's delays and the budget, and say so in the test.
