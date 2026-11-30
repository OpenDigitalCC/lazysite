---
title: "Dimension 3 - Test coverage - lazysite toward 0.18.0"
subtitle: "Gap review of main 7c5923f24 and the plan's two projects"
brand: plain
standard-margins: true
---

- Audited artefact: `main` at `7c5923f24`, clean detached worktree `tmp/wt-review-0180`; plan `docs/plans/2026-11-30-the-path-to-0.18-stable.md` on `claude/n914-plan-0180`
- Date: 2026-11-30
- Regime: Commercial
- Prior verdict: PASS (0.10.9, 2026-08-14); WARN, improved on branch (daemon, 2026-09-05)

# Verdict

**WARN** for the engine now.

The suite is large and passes. The 0.17.8 gate passed. The n908 tip passed on 29 November: 1942 files, 33,988 tests. The coverage gate is the weak part. It is not run for edge or stable, its last real measurement is five weeks old, and its gated file list leaves out most of what the two projects add.

**Projected for 0.18.0 if the plan is carried out as written: WARN.** The plan has a performance gate (SM1516, the scale run) but no coverage or acceptance-test gate for the new shop code. Gate 4 (an eight-dimension review) is "proposed, not yet ruled". Items and owners are in the last section.

# Findings

## F3.1 - Coverage does not run for edge or stable (WARN)

`tools/release.sh:1328-1335` (ruling 256, 15 November): coverage runs only for `--certified`, or with `LAZYSITE_COVER_FORCE=1`. The receipts say so:

```
tmp/release-gate/0.17.8/coverage.txt: coverage: not run (channel edge; certified only, ruling 256)
tmp/release-gate/0.17.2/coverage.txt: coverage: not run (channel stable; certified only, ruling 256)
```

The 0.18.0 promotion is a stable cut, so by the current rule it is gated with no coverage run. The 75% statement and 62% branch floors in `dist/config/coverage-floor` therefore do not hold the release the plan is aiming at. `release.sh` gives the reason: the stage held 0.17.0 for three days and "has found no engine fault". That is a fair cost argument. It is also the reason the floors are advice now.

## F3.2 - The last coverage measurement is old and measured nothing new (WARN)

`dist/config/coverage-last.json` was captured 2026-10-22 (`"measured": 0, "reused": 5`). `git rev-list --count 3ada57d..HEAD` gives 810 commits since the commit that last changed it. The groups `data`, `daemon`, `odoo` and `lib` read `nothing-gated` in that file. The digests in it are of five-week-old inputs.

## F3.3 - Every coverage group is still `pre-rebaseline` (WARN)

All ten sections in `dist/config/coverage-floor-groups` carry `status=pre-rebaseline`. In that state a file under its floor is reported as MOVEMENT and the gate goes on (`tools/coverage.sh`, the `PRE_REBASELINE` branch near line 420). A file not measured by its group is also only MOVEMENT. The floor is not fail-closed in the way F3.2 of the 0.10.9 review recorded. The file says re-baselining is "the LAST step" of a trustworthy instrumented run. It has not happened.

## F3.4 - The gated file list omits the code both projects add (WARN, the material one)

`tools/coverage.sh` gates `lazysite-dav`, `-processor`, `-manager-api`, `-auth`, `-mcp`, `-oauth`, two tools, `lazysite-processor/*.pm` and `lib/Lazysite/Manager/*.pm`. `tools/coverage-groups.pl` has a `payments` group (line 59) but `coverage-floor-groups` has no `[payments]` section, and `coverage.sh` does not list the files. Not gated by file:

- `lazysite-pay.pl` and `extensions/payments/lib/Lazysite/Payments/*.pm` (Actions, Config, Keys, Provider, Record, Stripe): the shop's money path.
- `lazysite-pool.pl` and `lib/Lazysite/WarmFork*`: SM1512, SM1514, SM1515 and SM1530 live here.
- `lib/Lazysite/Daemon/*.pm`: the supervisor, the scheduler, oomd's service. SM1477 and the soak depend on it.
- `extensions/odoo/lib/`: the basket and payable-order binding.

I did not measure these. Whether they are well covered is "not checked". The finding is that no floor would notice if they were not.

## F3.5 - Four files hold floors below the general floors (carried, WARN)

`coverage-floor` still sets `lazysite-processor/oembed.pm` at 34% statements and 0% branches, `front-door.pm` at 50% branches, `Manager/Connectors.pm` at 31/14, and `Manager/Config.pm` at 60 branches. Three CGIs hold a branch override of 60 (`manager-api`, `auth`, `mcp`). The file's own note says the overrides should go once the subprocess-merge variance is solved. This was the retirement recommendation in 0.10.9 F3.2. It is unactioned.

## F3.6 - The suite is strong where the shop's first half already is (PASS)

SM1158 S0-S4 are built and tested. `t/unit/payments/` has 14 files (76-89). They include the signed delivery, the state machine, double delivery at once (86), and the bounded signed body (88). `t/integration/808` and `809` run the start-of-payment path. This is the shape the SM1158 test plan asks for. The plan's T1-T23 table is concrete and each guard is to be broken on purpose and seen red.

## F3.7 - A pool-stop test has no bound on `waitpid` at this commit (WARN, small)

`t/integration/15-fcgi-runtime.t:116-117` does `kill 'TERM', $pid; waitpid $pid, 0;` with no alarm. SM1530 records that this exact shape hung for hours. The fix (`b78f05cb9`) is on `claude/n908-0179`, not on `7c5923f24`. Other files that start a pool and wait (`t/tools/393`, `395`, `396`, `732`, `790`, `t/integration/458`, `823`) were not read for the same pattern: "not checked". A hung test is a hung gate.

## F3.8 - The scale and load proofs are not part of the suite (note)

SM1516 and the SM1361 scale run use HPS lab VMs. They report timings and do not fail on them (SM1516 "What it depends on", SM342). That is right for timings. It means the budgets (30 ms hot page, 100 ms basket, 250 ms checkout start) have no regression check once the lab run is over. The only standing check is the counters gate (`dist/config/bench-counters-baseline.json`, captured 2026-11-28), which holds execs, failed stats and modules exactly and CPU within 40%. It has no surface for the basket call or the checkout start, because neither exists.

# Prior findings re-checked

```datatable
columns: Prior | Finding | Now
widths: 2.4cm | 6cm | X
bold: 1
tone: medium
text: 3
---
0.10.9 F3.1 | A clean checkout passes its suite | FIXED, holds. The gate stages a clone and runs it; 0.17.8 suite passed. Not re-run here.
0.10.9 F3.2 | Floors enforced and met | CHANGED. Floors are declared and every group is pre-rebaseline (F3.3). Not run for edge or stable (F3.1). Retirement of the three branch overrides: OPEN (F3.5).
0.10.9 F3.3 | Gate ran `prove` without `-l` | FIXED. `tools/suite-local.sh` and `suite-lab.sh` run `prove -lr` on the staged tree; the lab runner refuses a pass without "Result: PASS".
0.10.9 F3.4 | Intermittent failure was a stale manifest | FIXED in 0.10.9. `t/lib/FlakeLog.pm` not re-checked.
0.10.9 F3.5 | `lang_status` unbenchmarked | OPEN. `grep lang_status tools dist/config` finds no bench entry. Only `t/unit/lib/40-lang.t` mentions it.
Daemon F3.1 | Coverage by file | NOT RE-MEASURED. Group `daemon` reads nothing-gated (F3.2). Unmeasured, not zero.
Daemon F3.2 | Supervisor process management untested | FIXED. `t/unit/daemon/06`, `07` exist (the findings.json `verify` line is `test -f` on 06). `28`, `38`, `88` added since. The 91.3% figure was on the branch and is not re-measured.
Daemon rec 2 | A `Scheduler::run` test with a TERM after one tick | NOT CHECKED. No test name in `t/unit/daemon` says so.
Daemon rec 3 | Measure `lazysited.pl` in-process | NOT CHECKED. Still reached only as a subprocess unless changed.
Daemon rec 4 | Bring `Sessions.pm` up | NOT CHECKED.
```

# Gaps for the shop

SM1480, SM1158 S5-S7, SM1512-SM1516, SM1530.

G1. **SM1480 has no test plan.** The filing (67 lines) names no test. Its only test line is "Development and tests write to a test Odoo database only" (line 65) and "to be proved on a test database first" (line 29). The basket-as-quotation, the confirm on payment and the refused paid order need the cases SM1158 gives its own slices: a visitor reaches only their own basket (the Odoo suite has this at `t/unit/odoo/10`), a price changed between basket and payment, a quotation confirmed twice. Without them SM1480 ships on SM1158's tests alone.

G2. **SM1158 S5-S7 are testable only against fakes until OOM answers.** The plan says A1 and A2 are not built. The test plan uses a fake Stripe and "OOM's own test double". A pass proves the lazysite side only. The plan puts a real Stripe test-mode proof on edge after S6 and does not make it a gate. The plan's gate list names SM1516 and the scale run, not the Stripe proof. Owner: operator (SM1158 line 557). Trigger: after S6.

G3. **SM1513, SM1514, SM1515 carry budgets and no tests.** Each states a budget (basket 100 ms; checkout start 250 ms ours, 1,500 ms Stripe's) and proposes times that are "none measured" (SM1513 line 71). None names a test that fails against the old code, which SM1477 and SM1530 both do. The rule "price and stock at payment are never cached" (SM1513 table) is the shop's central correctness claim. It needs a test that plants a stale cache and sees the payment start refuse. It is not filed.

G4. **SM1516 is the shop's only acceptance proof, and it is a lab run.** It reports and does not fail on timings. It depends on SM1513-SM1515, SM1512 and SM1477, so it cannot run the full mix before 0.17.12. The plan puts it at the 0.18.0-rc stage, after feature freeze. A failure there has no release left to land in except the rc itself. The "odoo-oomd" bench surface skipped in n876 is not understood (SM1516, last bullet); the Odoo-backed scenarios stand on it.

G5. **SM1530 and SM1512 need the unbounded-wait tests fixed first** (F3.7). SM1530 R3 asks for a test that times a real pool's stop over repeated runs. That is a timing test, and the suite's rule is that counters hold on a loaded host where timings do not. The filing does not say which counter or bound it will assert.

G6. **No coverage floor on the shop code** (F3.4), and coverage is not run for stable (F3.1).

# Gaps for many small sites

SM1350, SM1361, SM1477, SM1353, SM1358, SM1525.

G7. **SM1361 paging and the shared catalogue are "not built"; the shipped slices have tests** (`t/tools/391`, `393`, `210`, `730-732`, `t/unit/extensions/130`, `t/lint/392`). The real container walk "is a by-hand step (ruling 204)" (SM1361 line 63). A by-hand step is not repeatable evidence. `t/tools/393` runs one container for many sites, but the number of sites it holds is not stated. Not checked.

G8. **The scale run is a measure, not a test.** The 160-site run (n858, 2026-11-17) extrapolated to 2,500. SM1361 line 29 asks for 2,500 instances. The plan says "the last measured 160 sites and extrapolated". The gate says "the scale run passes its stated budgets" and the budgets are not stated in the plan or in SM1477. A gate with no stated number cannot fail.

G9. **SM1477 has one test sentence** (line 36): a stopped site answers its first request late and has a worker after; an idle worker is gone after the idle time. It has no case for the failure that matters at scale: a start that fails, a start under memory pressure, two first requests at once, a worker that does not stop. The `Questions for a ruling` (idle time, always-on) are open, so the cases cannot be written yet.

G10. **SM1353 and SM1358 have no test plan.** SM1353 says "Each interface is tested against the API, like the full manager" (line 25), which is the whole of it. SM1358 asks for a service worker with offline queueing "sent in the order made when there is signal" (line 20). The suite has JavaScript harnesses (`t/lib/app-offline-harness.js`, `app-worker-harness.js`, `app-offline-kit-harness.js`) that look aimed at this. Whether they cover the queue, a conflict on replay, and a signed-out device is "not checked". Real device behaviour (iOS install, push, storage eviction) has no test in the suite and needs a real phone.

G11. **SM1525 is a filing of absences.** It asks for manager screens for remaps and backup download. Remap code has `lib/Lazysite/Remap.pm`. A screen with no test is the usual way a manager action ships unreachable. The existing parity check (the manager API gate table is read from source, daemon F3.3) is the right shape. Whether it extends to screens is "not checked".

G12. **No suite-level test of a site's data isolation at the pool.** `t/integration/458` ("the pool runs the site's own engine") and `825` exist. The SM1477 requirement "a site's worker never serves another site's requests or reads its files" has no named test among these titles. Not checked at file level.

# Projection for 0.18.0

**Projected verdict: WARN**, moving to PASS only if the items below land. Without them it stays WARN or becomes REFUSE for the shop, because the shop would carry a payment path with no coverage floor and a basket with no tests.

```datatable
columns: Item | Owner | Trigger
widths: 7cm | 3.4cm | X
bold: 1
tone: medium
text: 3
---
Run coverage for the stable cut (`LAZYSITE_COVER_FORCE=1`, or revisit ruling 256 for the 0.18.0 promotion) | Release manager | Unscheduled. Not in the plan's gate list
Re-baseline the coverage groups and remove `pre-rebaseline` | Developer | Unscheduled
Gate `lazysite-pay.pl`, `extensions/payments/lib/`, `lazysite-pool.pl`, `lib/Lazysite/Daemon/` and the Odoo extension by file | Developer | Unscheduled. Before SM1158 S5 lands (0.17.11) is the natural point
A test plan for SM1480, with a stale-cache case for SM1513 | Developer | Unscheduled. Needed before SM1480 is built (0.17.11)
Test plans for SM1353, SM1358, SM1525 | Developer | Unscheduled. Before 0.17.12
State SM1516's and the scale run's budgets as pass or fail numbers, including the 2,500-site point or a ruling that 160 is enough | Release manager | Unscheduled. Needed by 0.18.0-rc
Bound every pool-stop wait in the suite; land `b78f05cb9` on main | Developer | n908 branch; merge point not stated in the plan
OOM A1, A2 and the Odoo 18.2 pack, for the real-binding tests | OOM | Plan: needed by 0.17.11; request unanswered since 2026-10-17
The Stripe test-mode proof on edge | Operator | After S6 (plan, SM1158 line 557); not in the gates
Gate 4, the eight-dimension review of the rc | Release manager | "Proposed, not yet ruled" in the plan
The soak | Release manager (ruling 326) | From 0.17.11; does not block promotion
```

Notes for the projection:

- The soak's findings go "into the release it finds it in". A soak that finds a defect with no test leaves a fix without a regression test unless the process says otherwise. The plan does not.
- The 0.18.0 gate set (plan, "The gates") is the suite, the load and scale runs, and the channel check. None measures coverage or checks that the new code has tests. The suite count will rise as the work lands, but a count is not coverage.
- Nothing here was measured on a deployed service. The load, scale, Stripe and Odoo proofs all need one.

# Evidence

- `tools/release.sh:1328-1335`; `tmp/release-gate/0.17.8/coverage.txt:1`; `tmp/release-gate/0.17.2/coverage.txt`
- `dist/config/coverage-last.json` (captured 2026-10-22); `git rev-list --count 3ada57d..HEAD` gives 810
- `dist/config/coverage-floor`, `dist/config/coverage-floor-groups`; `tools/coverage.sh` (gated list, `PRE_REBASELINE`); `tools/coverage-groups.pl:49-62`
- `t/unit/payments/` (14 files); `t/integration/808`, `809`; `t/unit/daemon/06`, `07`
- `t/integration/15-fcgi-runtime.t:116-117`; `docs/feature-requests/SM1530*.md` lines 17, 28
- `docs/feature-requests/SM1158*.md:517-558`, `SM1516*.md`, `SM1480*.md`, `SM1361*.md:63`, `SM1477*.md:36`, `SM1353*.md:25`, `SM1358*.md`
- Cited, not re-run: the 0.17.8 gate suite and the n908 full suite (1942 files, 33,988 tests). No test file was run for this review.
