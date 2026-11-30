---
id: SM1516
title: "SM1516: the lab load test for the ecommerce path"
subtitle: "A load test on an HPS lab VM, with a stub for Stripe, an Odoo test host and simulated competition, that proves the ecommerce path's budgets and the order in which it degrades."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-28
raised-by: "the release manager (ruling 288), from the n876 performance survey, proposed filing 10"
area: performance
status-note: "CANDIDATE, filed 2026-11-28. Nothing built; the plan was not run. The shared dev host is never used for any step. Once SM1513, SM1514 and SM1515 exist; depends on SM1496, SM1477 and SM1499. Ruling 332 (2026-11-30): its budgets fail the run, it gains four failure cases, and the small-sites scale run is 1000 sites on the HPS lab."
---

# What was seen

n876 (`tmp/n876-performance.md`, 27 November 2026) could not hold a wall-time budget on the shared dev
host. It ran at load average 14-33 on 8 cores, which inflated the CGI figures about 3-5 times against the
repository's quiet-host figures (an estimate), and the pooled 9.5 ms request had a p90 of 61 ms from the
same noise. No load test was run there, and the n876 plan says the wall figures are to be re-taken on a lab
VM before they are quoted.

This filing is that test. It is the proof for the budgets below and for the order in which the path
degrades, which n876 proposes and did not measure.

# The budgets it proves

Measured at the worker on the lab VM, p95 of 200 sequential requests per case, with the stated competition
running. The figures in "today" are n876's, measured on the loaded dev host unless marked.

| Case | Budget | Today (dev host, loaded) | How measured |
|---|---|---|---|
| Cached public page, pooled, TTFB at the front end | 30 ms | 9.5 ms in the worker (measured); CGI 323 ms (measured) | bench-surfaces, then the lab client through nginx |
| Same, repeat view | 0 ms (304 or the browser's cache) | 323 ms (measured, before SM1498) | lab client with `If-None-Match` |
| Signed-in page | 30 ms after SM297; 100 ms before | 86 ms pooled, 454 ms CGI (measured) | bench-surfaces `page-signed-in` |
| Basket update (JSON) | 100 ms | no such endpoint | the endpoint's Server-Timing |
| Checkout start, our share (live read plus session record) | 250 ms | not measured | Server-Timing `call` plus `render` |
| Checkout start, Stripe's share | reported; budget 1,500 ms p95 (estimate) | not measured | Server-Timing `call;desc="stripe"` |
| First request to an idle always-on site | as the hot path | not measured | lab |

# What is asked

R1
: The server VM: 4 vCPU, 8 GiB, as SM1361's scale test, Debian 13, the release tarball installed as the
  Docker image does it (nginx, a pool per site with the front door, `lazysited`). Built from the
  `hps-workloads` skill.

R2
: A second small VM (1-2 vCPU) is the load generator, so the generator's own CPU does not compete with the
  server. An Odoo test host (the `odoo-test` flavour) with `oomd` serves the Odoo-backed scenarios. A local
  stub answers Stripe's session call with a configurable delay: no real service is called and nothing
  writes to a real Odoo.

R3
: The competition is simulated: `stress-ng` holding about 50-70 per cent of the server VM's CPU, and a
  memory hog bringing free memory down to the site's budget; a neighbouring site with a manager user
  paging continuously; `lazysite-sites` with 20 and then 160 idle sites present (SM1477), so the
  container's start state is realistic.

R4
: The load is closed-loop virtual shoppers at 1, 2, 4, 8 and 16 concurrent, each doing: list, product, add
  to basket three times, view basket, start checkout. Also the anonymous-only mix and the signed-in mix.
  Each step reports TTFB p50, p95 and p99, the error rate and the `Server-Timing` phases.

R5
: What it proves is reported: each budget above; the order in which things degrade as the stress rises (n876
  proposes: operator pages, then signed-in pages, then Odoo-backed pages, then the anonymous hot path
  last); the worker count and memory per worker at which the hot path holds its budget; resident memory
  per worker before and after the first manager request (SM1169's preload, not measured in n876); the cold
  start after a restart.

R6
: Stop conditions: the run aborts if the VM's load passes a set ceiling. The dev host is never used for any
  step.

# What it depends on

- SM1513, SM1514 and SM1515: the read cache, the basket call and the checkout start; the test runs once
  they exist. Before then it can run the anonymous and signed-in mixes only.
- SM1496 (the performance gate checks counters): the counters it holds (processes per pooled request,
  modules loaded after the first, failed `stat` per page) are the gate that holds on a contended host,
  where timings do not. The lab run reports timings and does not fail on them (SM342).
- SM1512 (the lane) is what the degradation order tests.
- SM1477 for the idle and always-on cases, and SM1499 (the pool on Hestia, shipped in 0.17.5-0.17.6).
- The `odoo-oomd` bench surface skipped in n876 ("no handler type 'odoo'", cause not investigated) is to
  be understood before the Odoo-backed scenarios are trusted.

Filed by the lazysite developer agent.

# Ruling 332 (2026-11-30): budgets that fail, and failure cases

Ruling 332 adopts the gap review's recommendations (`docs/review/0.17.9-gap/`; dimension 3, F3.8;
dimension 4; dimension 5, G-S4).

**Budgets fail.** A timing budget in this filing fails the run when it is exceeded. The run reports as
before, and a budget exceeded is a failed run. A budget is a number written in this filing before the
run is built; a gate with no stated number cannot fail.

**Failure cases.** The run adds four, each with its pass condition written before the run is built:

- a worker killed;
- a restart under load;
- Odoo down;
- a webhook replayed.

The Stripe stub (R2) can fail as well as delay.

**The small-sites scale run.** The plan's gate 2 includes a scale run on the HPS lab. Its size is 1000
sites. Its budgets come from SM1361's figures (the idle cost of a site, the restart time of a container,
the first request to a site), and are written into SM1361 before the run is built. It carries the same
failure cases where they apply: a worker killed, a restart of the container under load.
