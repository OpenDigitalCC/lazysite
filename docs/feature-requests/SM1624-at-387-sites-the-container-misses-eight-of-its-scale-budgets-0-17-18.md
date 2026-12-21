---
id: SM1624
title: "SM1624: at 387 sites the container misses eight of its scale budgets (0.17.18)"
subtitle: "The gate 2 scale run on 0.17.18 at 387 sites holds four of the budgets filed on 19 December, misses eight and cannot judge one. The control that the container meets its scale budgets at this count does not yet hold."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-21
raised-by: "the lazysite testing agent, gate 2 part A scale run, lab machine lazysite-dev-1, 21 December 2026"
area: container
---

# What ran

Build 0.17.18 (7d828a6), the shipped `compose.yaml`, image built on the machine, `LAZYSITE_WORKERS=1`, `LAZYSITE_MAX_STARTS=4`. Machine lazysite-dev-1, 4 vCPU, 8 GiB. 387 sites (`s0001` to `s0387`), made on 20 December and stopped there on a ruling; every phase ran on those 387. Window 07:02:08 to 09:03:53 UTC on 21 December, kept free of other lab work. `vmstat` each minute: steal 0 to 2%; I/O wait 3% or less except 11 and 19% in the two minutes of the phase 2 restart. All figures below are the testing agent's, from its note of 21 December 2026.

# Against the budgets

| Measure | Budget | Measured | Result |
| --- | --- | --- | --- |
| `add`, each site | 8.6 s; last within 25% of the 10th | 10th 8.84 s, 100th 16.63 s, 250th 35.68 s, 386th 121.83 s | Fail |
| Disk a site | 4.3 MB | 3.66 MB as made; 6.24 MB at the end of the run | Fail |
| Inodes a site | 314 | 251 as made; 259 at the end | Pass |
| Container memory, all idle | 300 MB at 1000 | 34 MB just after a restart, 387 idle | Not judged |
| Memory a running site | 50 MB, 5 processes | 48.3 MB, 5 processes (7,268 MB and 754 processes, 150 running) | Pass |
| Container start | health within 60 s | 0.6 to 0.8 s after the container is up, four starts | Pass |
| First request, first start | 8 s p95; no 503 | p95 15.7 s, p50 12.0 s; 200 of 200 answered 200 | Fail |
| First request, after idle stop | 2 s p95; no 503 | p95 14.0 s, p50 1.8 s; 198 answered 200, two 502 | Fail |
| Warm request, 150 running | 20 ms p95; within 1.5 times p95 at 10 sites | p95 189 to 607 ms by five-minute stretch; at 10 sites p95 was 35.2 ms | Fail |
| Errors, phase 4 | no 5xx | 54 of 502 and 26 of 503 | Fail |
| Errors, phase 5 | no 5xx | three 502 | Fail |
| A worker killed | 200 within 5 s; others 200 | first request after the kill 200 in 2.06 s; all 52 of its requests and all 126 others in the window 200 | Pass |
| A restart under load | health in 60 s; each site 200 at its next request | health 39.3 s after the restart began; 139 of 150 sites got 404 at their next request | Fail |

# The figures behind each failing line

Add
: The last three adds took 119.83, 122.78 and 121.83 s, which is the limit of `poke` in `lazysite-sites` (1200 waits of 0.1 s). Add times were made on 20 December and are clean of other lab load only to about the 130th add. Growth with the count is SM1611.

Disk
: The sites volume was 1,451,024 kB at 387 sites as made and 2,470,876 kB at the end of the run, with the same 387 sites. It grew in every phase.

Cold starts, first since the container's
: 200 sites, four at a time, 533 s in all. 54 answered in 2 to 8 s and 146 in over 8 s; the slowest took 17.2 s. The machine had 1% idle CPU through the phase.

Cold starts, after an idle stop
: The same 200, all shown idle before the phase, 183 s in all. 106 answered in under 2 s, 67 in 2 to 8 s, 25 in over 8 s; the slowest took 23.0 s. Two answered 502 within 4 ms. Free memory on the machine fell to 137 MB in the phase.

Steady
: The driver asked for 50 requests a second over 150 sites with 8 workers and achieved 12 to 29 a second, 26,635 requests in 30 minutes. The machine had 0 to 1% idle CPU from minute 8 of the ramp to the end of the phase, and free memory was 135 to 200 MB with 150 sites running. Minutes 0 to 5: p50 74 ms, p95 189 ms, all 200. Minutes 5 to 10: p95 274 ms, four 503. Minutes 10 to 15 (the kill): p95 477 ms, thirteen 503. Minutes 15 to 20: p95 607 ms, all 200. Minutes 20 to 25 (the restart): 2,653 of 200, 1,236 of 404, 54 of 502, 112 refused connections, 122 with no response. Minutes 25 to 30: 1,151 of 200 and nine 503, each after about 60 s.

Phase 2 restart
: `docker compose restart` with 387 idle sites returned after 60.02 s; health answered 0.66 s later. The restart under load returned after 38.58 s.

After the restart under load
: Health answered at 07:53:20. In the 28 s after that, 1,212 requests to 139 sites answered 404 in 12 ms at the median (SM1623). Then the time from health to a site's first 200 was 214 s at the median and 528 s at the most; 12 of the 150 had answered 200 within 60 s, and 10 had not when the phase ended 8.5 minutes after health. `lazysite-sites status` showed no site refused, crashed or failed. 90 s after the restart 356 sites were idle.

Turnover
: 0.5 requests a second over all 387 hosts for an hour with two workers: 1,071 requests made of the 1,800 intended, because slow starts held the workers. 1,061 answered 200 (p50 2.0 s, p95 13.6 s; 380 took over 8 s), seven answered 404 in the first 25 s after the container was recreated, three answered 502.

Idle memory (not judged)
: With 387 sites idle the container's memory figure was 1,690 MB before the phase 2 restart and 34 MB after it; after the 200 cold starts had stopped for idleness it was 1,042 MB. The figure is the container's as Docker reports it; how much is file cache is unverified. The budget is stated at 1000 sites and the run stopped at 387.

# How to read these lines

The testing agent declared two faults of its own harness in this run:

- Phase 4 warm-up: it sent its one request to each of the 150 sites within two seconds of the container being recreated; 112 got the 404 of SM1623, so those sites were started by the steady load. The p99 of 24 s in minutes 0 to 5 is those starts. The next run waits for a site to answer 200 before the warm-up.
- Fixed rate: the driver did not hold its rate when answers were slow (12 to 29 a second against 50), because each worker waits for its answer. The next run uses more workers.

The warm-request and error lines of phases 4 and 5 are to be read with both.

The run predates the fix for SM1604 (`lazysited` logs no usable docroot in the container, which the testing agent saw as a restart loop in the log on 20 December). That fix is on an offered branch that has not landed. The CPU was at 0 to 1% idle through the steady phase and what used it was not measured, so the CPU-saturation lines (steady, warm request, cold starts, errors) are to be re-measured after SM1604 lands, and not read as a settled cost of 150 running sites.

# Not yet identified

1. The CPU by command with 150 sites running (a short run on the machine as it stands).
2. What grows on the sites volume, 1,451,024 kB to 2,470,876 kB, with the same 387 sites.
3. Whether the last three adds returned at `poke`'s 120 s limit before the site was ready.
4. How much of the container's memory figure is file cache.

# Acceptance

A re-run after SM1604 and SM1611 land meets the budgets filed on 19 December at 387 sites and then at 1000, or each missed budget has its own filing with a cause. The re-run uses the corrected harness (warm-up after the first 200, a driver that holds 50 requests a second).

# 21 December: causes found

The testing agent's follow-up measurements on the same 387 sites (note of 21 December 2026, 11:22 UTC) name a cause for items 1 and 2 of "Not yet identified".

CPU by command, item 1
: With 150 sites running, `lazysited.pl` was started and exited 6,779 times in a 300 s sample, each logging `lazysited: no usable docroot (--docroot DIR)`: 22.6 a second, about 9 a minute for each running site. The supervisor's reaped children account for 956 CPU-seconds, 0.14 s a run; the machine was busy 884 s and idle 107 s (the two counts overlap, and the sample has 238 s of steal). That loop is SM1604, fixed on an offered branch that has not landed. The CPU-saturation lines of the table are still to be re-measured after SM1604 lands.

The testing agent's caveat about the sample
: No requests were arriving. The steady load had ended about 70 s before the sample began, because the `lazysite-sites status` call made before it took about seven minutes on the loaded machine and the driver ran out of its 560 s. `perl-fcgi`, `nginx` and the driver are absent from the table for that reason. The table is the cost of 150 running sites with no visitor, which is the loop alone; it does not give the split between serving and the loop. The agent offers a third sample with the load held through it (25 minutes).

Disk growth, item 2
: The growth of 1,025,320 kB is 99% backups: each first start of a site after a container start writes a 1,140 kB pre-upgrade backup on a site already at that version, 890 backups at 387 sites. That is SM1625.

Items 3 and 4 are still not identified. Evidence: `/srv/projects/lazysite/testing/tmp/scale/result-0.17.18-extra2/scale/extra2/` (the CPU sample and the container log of its five minutes) and `/srv/projects/lazysite/testing/tmp/scale/result-0.17.18-extra/scale/extra/`.
