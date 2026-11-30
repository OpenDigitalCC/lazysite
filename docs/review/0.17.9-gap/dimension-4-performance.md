---
title: "Dimension 4 - Performance - toward 0.18.0 stable"
subtitle: "The engine at main 7c5923f24 (0.17.8), and the shop and many-small-sites projects as filed"
brand: plain
standard-margins: true
---

- Audited artefact: `main` at `7c5923f24` (VERSION 0.17.8), clean detached worktree `tmp/wt-review-0180`; plan `docs/plans/2026-11-30-the-path-to-0.18-stable.md` on `claude/n914-plan-0180`
- Date: 2026-11-30
- Regime: Commercial
- Prior verdict: WARN (2026-08-14 at 0.10.9, whole engine); WARN (2026-09-05, daemon, pre-0.13.1)

# Verdict

**WARN** for the engine now. The measurement discipline the 0.10.9 review asked for is largely in place. Two things hold the verdict at WARN. No deployed service was measured, so a wall-time claim stays unproved (not checked, by the brief). The one wall-time baseline is two months old.

**Projected for 0.18.0 if the plan is carried out as written: WARN.** It becomes PASS only if SM1516 and the scale run produce numbers. Both are filed as candidates, with nothing built. The shop's budgets in SM1514 and SM1515 have no measured figure at all today. A release that ships the shop with those budgets unmeasured would be REFUSE for the shop path. The plan's gate 2 is what prevents that, provided it is kept.

# Findings

## F4.1 - The wall-time baseline is now stamped and tight, but old (WARN)

`dist/config/bench-baseline.json`: `captured_at` 2026-09-30T12:38:48Z, `host` ai-dev, `loadavg` [0.88, 2.2, 3.05], `tolerance` 1.25. The file was last changed in commit `806a14634` on 27 November, but `captured_at` is the capture date. The baseline is 61 days old and predates 0.15.x to 0.17.8: the pool, oomd, the payments extension and the scheduler jobs. The 1.25 tolerance only means something against a recent figure.

Timings are reported and never fail the gate (`tools/bench.pl:8`, baseline `_doc`, SM342). Work counters fail. That is a deliberate rule and I do not fault it. The consequence is that no wall-time regression can stop a release.

## F4.2 - The counters gate covers the pool for one surface only (WARN)

`dist/config/bench-counters-baseline.json` (captured 2026-11-28T14:36:37Z, host ai-dev) holds seven surfaces: `control-api/cgi`, `manager-page/cgi`, `manager/cgi`, `odoo/cgi`, `page-signed-in/cgi`, `page/cgi`, `page/pool`. Only `page/pool` is pooled. The shop will run on the pool. The relayed paths (signed-in page, manager, Odoo endpoint) and the payments CGI have no pooled counter. SM1512 names these paths as the ones that degrade first. The Odoo surface is also the one n876 could not run on the pool (SM1513, "no handler type 'odoo'", cause not investigated).

## F4.3 - No timed op for the registries or the payments path (WARN, carried from F4.2 of 0.10.9)

`grep registr tools/bench.pl tools/bench-surfaces.pl` finds nothing relevant. The registry work (SM293 step 3) is on the request path and still has no op. `bench.pl` has six timed ops (render hit and miss, stats export, password and token verification) plus counters. Nothing times `lazysite-pay.pl`, `Payments::Record`, or the data layer the shop will lean on.

## F4.4 - Host noise is now recorded, and drift is reported (PASS)

The 0.10.9 finding (F4.3 there) was that load and drift could not be told apart. The baseline now records `loadavg` and host. `bench.pl:6` warns on a host mismatch. A re-capture that would raise an op beyond tolerance refuses without `--accept-regression` (`bench.pl:346-384`). The tolerance went from 2 to 1.25 (SM327, `bench.pl:43-58`). This closes the three remedies named last time, apart from the age in F4.1.

## F4.5 - The pooled front door is measured and its limits are known (PASS, noted)

SM1512 cites n876: pooled anonymous page 9.5 ms (loaded host), signed-in page 86 ms pooled against 454 ms on CGI, manager 1,202 ms pooled against 1,561 ms on CGI. These are figures from a host at load average 14-33 on 8 cores. They are not re-measured here. The filings label them as measured under load, which is the right label.

## F4.6 - A pool has no lane and no resource limits (WARN, shop-relevant)

`lazysite-processor.pl:731` starts `FCGI::ProcManager` with `n_processes => $workers` only. `lazysite-processor.pl:195` sets `RELAY_TIMEOUT` to 120 s. `debian/lazysite@.service` and `installers/systemd/lazysited@.service` carry no `CPUQuota`, `MemoryMax`, `Nice`, `TimeoutStopSec` or `KillMode` (grep returned no match). With the default two workers, one manager request can take half the shop's capacity. This is SM1512 as filed. It is a correct finding and it is a candidate.

## F4.7 - The cost of a resident site is high, and the plan's mitigation is a candidate (WARN, many-sites)

SM1361's own run: 42.8 MB, 5 processes, 251 inodes and 3.4 MB of disk per idle site, linear to 160 sites (6.87 GB, 809 processes). The 2,500-site figures are extrapolated, not measured: about 107 GB and 12,500 processes (`SM1477:23`). The daemon costs a further two processes per site (about 10.6 MB PSS, `docs/OPERATOR.md:436`), and the reviews of 2026-09-05 put the pool at more per site again. The plan's target is "hundreds to a few thousand" sites. At the plan's own words, thousands of always-on instances do not fit. SM1477 is the only answer and nothing is built.

## F4.8 - A cold site waits for a reinstall (WARN, many-sites and shop)

A container restart reinstalls each site in turn at about 5.2 s each: 827 s for 160 sites, with later sites answering 503 (`SM1477:21`, SM1361 scale table). Extrapolated to 2,500 sites: 3.6 hours. SM1512 R4 requires an always-on shop, which makes this a shop concern too. That flag is a ruling on SM1477, not yet made.

## F4.9 - Stripe call: a synchronous call built per request, timeout 20 s (WARN, shop)

`extensions/payments/lib/Lazysite/Payments/Stripe.pm:52` sets `$TIMEOUT = 20`. Line 268-270 loads `LWP::UserAgent`, `LWP::Protocol::https` and `HTTP::Request` at call time and builds a new agent per call. No call was measured (SM1515: "no egress was allowed"). The checkout start is the one step a shopper waits through twice (start, then the return page). SM1515 asks for a warm transport and a short timeout. Nothing is built.

## F4.10 - The payment endpoint is a plain CGI (WARN, shop)

`lazysite-pay.pl` (435 lines) is a separate script that uses only `JSON::PP` and `Time::HiRes` at the top. Its webhook and its `?status=` poll (SM1158:352) therefore run as a CGI start per hit. No filing states a budget for the webhook, or for the return-page poll rate. A webhook is not interactive, so the cost is low. The poll is interactive and runs while the visitor watches `processing`. The poll interval and the number of polls are not specified (SM1158:352 says only "polls"). Not measured.

## F4.11 - Payment record: pruning is by age only and runs on a webhook (WARN, low)

`Record.pm:426` states "no total-size bound: pruned by age only". `lazysite-pay.pl:422` calls `prune_due` at the end of a successful webhook, which self-limits to once a day by a stamp file (`Record.pm:584-593`). The once-a-day prune scan runs inside the request that carries a Stripe delivery, and Stripe times webhooks out. A shop with a large `attempts/` directory pays the scan on one unlucky delivery. Not measured. A scheduler job would remove it from the request.

## F4.12 - Pool stop can hold for the systemd default (WARN, shop and many-sites)

SM1530 reads from the unit that a stuck `perl-fcgi-pm` holds `systemctl stop` and `restart` to the 90 s default, then SIGKILL. It was seen in a test (2 h 34 min until killed by hand) and not on a host. The mechanism is unconfirmed. For a shop, a restart that waits 90 s per pool is an outage. For hundreds of sites, an upgrade that restarts every pool serially could take hours.

## F4.13 - Daemon cost figures are documented; the real-host figures are not (WARN, carried)

`docs/OPERATOR.md:436` now carries the cost at rest (about 10 MB PSS each, 300 instances about 3 GB). That closes the daemon review's recommendation 1. Recommendation 3 (real-host RSS and cold rollup under the unit) has no record in the tree. Not checked beyond that.

# Prior findings re-checked

```datatable
columns: Prior | Finding | Now | Evidence
widths: 2cm | 5cm | 2.4cm | X
bold: 1
tone: medium
text: 4
---
0.10.9 F4.1 | The baseline predates the work it gates | Part fixed | `captured_at` exists (`findings.json` D4 verify passes). It is 2026-09-30, 61 days old. See F4.1.
0.10.9 F4.2 | No registry-generation op | Open | No match in `tools/bench.pl`, `tools/bench-surfaces.pl`. See F4.3.
0.10.9 F4.3 | Drift cannot be told from load | Fixed | `loadavg` and `host` recorded; host-mismatch warning; tolerance 1.25; refusal to re-capture over a regression (`bench.pl:6,43-58,346-384`). The warn-band below the hard stop is not present, but the hard stop is itself tight.
0.10.9 F4.4 | Pooled front door measured properly | Holds | SM1512 cites n876 like-for-like figures.
0.13.1 F4.1 | Two processes per instance, state in README | Fixed (in OPERATOR.md) | `docs/OPERATOR.md:436`. The Hestia README was not checked.
0.13.1 F4.2 | Idle-path rename per tick | Fixed | `lib/Lazysite/Daemon/Service/Scheduler.pm:467` reads `_write_runs( $root, $runs ) if @done;`.
0.13.1 F4.2 | `caps_for` read twice per tick | Open, accepted | Lines 221 and 390 of the same file both call `caps_for`. The prior review accepted about 4 file reads a minute.
0.13.1 F4.3 | Stats rollup cold 4.4 s, warm 0.56 s | Not re-measured | The baseline `stats_export_ms` is 665.7. It is consistent with the warm figure. No fleet figure checked.
0.13.1 F4.4 | Real-host daemon figures | Open | No record found. See F4.13.
```

# Gaps for the shop

SM1480, SM1158 S5-S7, SM1512-SM1516 and SM1530. All are candidates or not built, so every item here is a gap against a stated budget, not a defect in shipped code.

- **No measured budget exists for the shop's own steps.** SM1514 and SM1515 both say "no such endpoint" and "not measured". The budgets (basket 100 ms, checkout start 250 ms our share, 1,500 ms Stripe's share) are n876 proposals. SM1516 is the only proof and it is a candidate with the plan placing it at 0.18.0-rc.
- **The proposed times are not measured.** SM1513's cache times (10 min, 120 s, 60 s in the plan; 5-15 min, 60-300 s, 30-60 s in the filing) say "none was measured". The plan's table already differs from the filing's: the plan fixes 120 s for price and 60 s for stock. That is a ruling in the plan's text and SM1513 itself remains a candidate, so the filing and the plan disagree on what is decided.
- **The cache location is open.** SM1513 says worker or daemon. The plan chooses the worker. In a pool of two workers with `MAX_REQUESTS` 500 (`lazysite-processor.pl:734`), each worker holds its own copy and recycling empties it. Nothing states the hit rate this gives, or the Odoo load on a cold start of both workers together. SM1516 should measure the miss rate under recycling.
- **The live read at payment start is on the critical path.** SM1513 R3 and SM1515 R5 put an oomd read in front of the Stripe call. The oomd figure is 17 ms through the pool against a fake Odoo (SM1164 D5, quoted in SM1513). No figure exists against a real Odoo 18.2. SM1472 records 150-260 ms for `get_session_info` (reporter's figure). The 250 ms "our share" budget could fail on one real Odoo read.
- **Odoo is a single point on the shop's critical path.** If oomd or Odoo is slow, nothing in any filing says what the shopper sees (a timeout, a degraded page). SM1515 R2 sets a short timeout for Stripe only. This is a gap in the filings.
- **The relay path is the shopper's path.** A signed-in shopper is relayed, and relayed requests degrade like CGI (454 ms against 86 ms, SM1512). SM297, which would remove the relay, is not in the plan. SM1514 and SM1516 both budget for "before SM297" at 100 ms. A signed-in basket on the relay may not hold that on a contended host.
- **Pool lane (SM1512) and pool stop (SM1530) precede the shop in the sequence** (0.17.10), which is correct. SM1477's always-on flag is at 0.17.11, a release after SM1512 needs it (SM1512 R4 "amends SM1477").
- **The Odoo bench surface is not understood.** SM1516 says it must be understood before Odoo-backed scenarios are trusted. No release is assigned to that.
- **Payment pruning and polling** are in F4.10 and F4.11.

# Gaps for many small sites

SM1350, SM1361 (rest), SM1477, SM1353, SM1358 and SM1525.

- **The headline number is extrapolated.** "2500 sites: 107 GB, 12,500 processes, 3.6 hours to restart" is arithmetic from a run to 160 sites. The plan's own last row says so ("measured 160 sites and extrapolated to 2500"). The plan lists a scale run at target size as a gate, with no filing for it and no owner. It is "unscheduled" as a filing. SM1361's scale test item exists in text only.
- **SM1477 is the whole scaling answer, and it has two open rulings.** Idle time before a worker stops, and the always-on flag (`SM1477:` questions 1-2). It also does not state a first-request budget. SM1361 measured "about 30 ms for the first request a site answers" after install. A start-on-demand site pays a start plus a render. No figure exists.
- **Churn at the pool.** A pool that starts and stops workers by idle time will start a site under load whenever many sites wake together (for example a mailing that sends owners to their sites). Nothing in SM1477 bounds concurrent starts. This is a gap in the filing, not a measured fault.
- **The scheduler daemon is a second per-site resident process** (about 10.6 MB PSS, `docs/OPERATOR.md:436`). SM1477 describes stopping "a site's worker". It does not say whether `lazysited` is also started on demand. If not, the per-site floor stays about 10 MB PSS plus its inodes, and 300 sites cost 3 GB before any page is served. Not specified.
- **Shared catalogue and paging (SM1361 rest)** are not built. Without the shared catalogue, each site's disk and inodes carry a copy of its layouts (251 inodes and 3.4 MB per site, measured). That is small at 160 and about 8.5 GB and 630,000 inodes at 2,500 (arithmetic from the measured slope, not a measurement). Paging is unscoped for performance: no page size, no list the owner can reach that has more than a few rows is stated.
- **SM1353 (simple manager) and SM1358 (installable app)** have no performance statement. SM1358's service worker queues offline changes and replays them in order when signal returns. Nothing limits queue size or a replay burst. The manager shell is cached on the device, so its size matters to a phone on a poor connection. No budget for it is stated. The owners are on phones (SM1350), so this is the user-facing performance of the project.
- **SM1525 (backup download):** the filing gives the cookie manager `site-backup-download` (line 50). A site package is built and streamed from the manager. No size bound, timeout or concurrency rule is stated, and a package on a pool worker holds that worker. With a pool of two workers, one owner downloading a backup can hold half the site. SM1512's lane would cover this; the dependency is not written in either filing.
- **Schedules and stats at fleet size:** the hourly rollup is 0.5 s CPU a site (warm). For 2,500 sites that is about 21 CPU-minutes an hour, plus the cold ingest of 4-5 s each at first enable (about 3 hours serial). The 0.13.1 review put 300 sites at under 5% of a core. At 2,500 it is about 35% of a core, continuously. The arithmetic scales from the review's measured per-site figure and was not measured at that size.
- **Upgrade time for all sites** is named in SM1361 (line 29) as a scale-test item and the 160-site run did not report it as a figure. Not checked in the filing's table.

# Projection for 0.18.0

Projected verdict: **WARN**, rising to PASS only if every trigger below is met. Where an item has no owner and no trigger it is marked "unscheduled".

```datatable
columns: Item | Owner | Trigger | State
widths: 4cm | 3cm | 4.5cm | X
bold: 1
tone: medium
text: 4
---
Re-capture the wall-time baseline (F4.1) | Developer agent | At each cut (0.17.9 on) | Unscheduled. The plan names no re-capture. A re-capture over a regression needs `--accept-regression`.
Pooled counters for signed-in, manager and Odoo surfaces (F4.2) | Developer agent | Before SM1512 is claimed done | Unscheduled. SM1512's own check cites `--counters` and only `page/pool` exists.
Registry and payments ops (F4.3) | Developer agent | Before SM1513 | Unscheduled.
SM1512 lane and limits | Developer agent | 0.17.10 (plan) | Candidate. Needs ruling on n876 Q4 (release manager) and the relay cap default.
SM1530 pool stop | Developer agent | 0.17.10 (plan) | Candidate. R1 reproduces first. Cause unconfirmed.
SM1477 start on first request | Developer agent | 0.17.11 (plan) | Candidate. Two rulings open: idle time and always-on.
SM1361 paging and shared catalogue | Developer agent | 0.17.10 and 0.17.11 (plan) | Not built. No performance budget stated for paging.
SM1513 cache | Release manager rules the table; developer agent builds | Ruling needed by 0.17.12 (plan) | Candidate. The plan's times differ from the filing's.
SM1514 basket call, SM1515 checkout start | Developer agent | 0.17.12 (plan) | Candidate. No measured figure for either.
SM1158 S5-S7 | Developer agent; OOM for A1 and A2 | 0.17.11 (plan) | Blocked on OOM. The plan says the request is still in OOM's inbox.
SM1516 shop load test | Developer agent on an HPS lab VM | 0.18.0-rc (plan) | Candidate. The test is the proof of every shop budget above. Plan gate 2.
Small-sites scale run at target size | Unscheduled | 0.18.0-rc (plan) | No filing. "Unscheduled" as to owner and as to size: the plan says "target size" and states none. The run so far reached 160.
Real-host daemon figures (F4.13) | Operator | First provisioned fleet host | Unscheduled.
SM1358 and SM1353 performance budgets | Release manager | Before 0.17.12 | Unscheduled. Neither filing states one.
```

What the projection assumes. SM1516 and the scale run each pass "their stated budgets" (plan, gate 2). Two things make that weak as written. The shop budgets are n876 proposals, not rulings. The small-sites run has no stated budget and no stated target size. A gate that passes against a budget nobody has ruled is not a gate. The release manager should rule both before 0.18.0-rc, with an owner each.

If SM1477 slips, the many-sites target must be restated. 160 sites in 8 GiB is measured; "hundreds to a few thousand" is not reachable without it by the plan's own extrapolation.

If SM1512 and SM1530 land and SM1516 passes, the shop path is PASS. If the small-sites scale run is held to the 160-site level, the claim for many sites is WARN at 0.18.0 and the plan should say so.

Not checked: any deployed service; real Odoo latency; the Hestia README; `tools/bench-surfaces.sh` figures at this tip (the counters baseline from 2026-11-28 was read, not re-run); the 0.17.8 gate's bench receipt (the gate is cited as passed, by the brief).
