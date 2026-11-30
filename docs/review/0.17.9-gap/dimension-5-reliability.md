---
title: "Dimension 5 - Reliability and resilience - lazysite toward 0.18.0 stable"
subtitle: "The engine at main 7c5923f24, and the shop and many-small-sites projects as filed"
brand: plain
standard-margins: true
---

- Audited artefact: main at `7c5923f24`, clean detached worktree `/srv/projects/lazysite/tmp/wt-review-0180`; the plan `docs/plans/2026-11-30-the-path-to-0.18-stable.md` on `claude/n914-plan-0180`
- Date: 2026-11-30
- Regime: Commercial
- Prior verdict: WARN (2026-08-14, 0.10.9, whole engine); REFUSE at `53df9a44`, cleared on the fix branch before 0.13.1 (2026-09-05, daemon only)

# Verdict

**WARN** for the engine now.

The mechanisms the earlier reviews asked for are in place and tested: the daemon lock, the restart ceiling, the bounded relay, the container's per-site isolation and backoff. Four things hold the verdict at WARN:

- the restore rehearsal for the current stable cycle is missing, and the check that used to block on it is now advisory (F5.1);
- a pool that hangs on TERM is filed and not fixed (F5.2);
- the reliability declaration says nothing about the pool, the daemon, the container or payments (F5.3);
- the daemon and the pool have still not been shown on a real host in any record (F5.4).

No deployed service was measured. F5.2, F5.4 and F5.5 need a host to settle.

**Projected for 0.18.0: WARN**, if the plan is carried out as written and the items in the projection table are given owners. The shop as filed has one defect that would be a REFUSE if it shipped (F5.6, the lost payment event). It is cheap to fix before S6 is built and has no owner today.

# Findings

## F5.1 - The restore rehearsal for the 0.17 stable cycle is missing, and nothing now blocks on it (WARN)

- Newest rehearsal in `docs/RELIABILITY.md` is 2026-11-11 (rows at lines 164-165, against the shipped 0.16.11 and 0.16.12 tarballs). The last stable cut is 0.17.2 on 2026-11-17 (`CHANGELOG.md:515`).
- The declaration requires one per stable release cycle. Command and output, run in the worktree:

```
perl tools/lazysite-compliance.pl --check --channel stable
  WARN restore rehearsal: newest is 2026-11-11, older than the last stable cut (2026-11-17)
       - the declaration requires one per stable release cycle (blocking at certified)
  5 ok, 3 warning(s), 0 masked, 0 blocking
```

- In August this check blocked a stable promotion. `tools/lazysite-compliance.pl:339-345` (ADR 0010) now blocks it only at the certified channel. Gate 3 of the plan (`--check --channel stable`) therefore passes with the rehearsal missing. The mechanism the 0.10.9 review credited as "enforced" has been loosened.
- Both November rehearsals ran the provision layout (`install.pl --restore-full`). Neither ran the container's restore path (F5.5).

## F5.2 - A pool's manager can hang on TERM; the unit has no bound on it (WARN, filed as SM1530)

- `docs/feature-requests/SM1530-a-pool-manager-can-hang-on-term.md`: a real pool's `perl-fcgi-pm` ran 2 h 34 min after TERM in `t/tools/790`. Cause unconfirmed. Seen once.
- `installers/systemd/lazysite@.service` and `debian/lazysite@.service` set `Restart=always`, `RestartSec=2` (lines 54-55 and 46-47). `grep -n 'TimeoutStopSec\|KillMode\|StartLimit'` finds nothing in either. A stuck stop therefore waits systemd's default 90 s, with the site answering nothing.
- The `lazysited@` unit does carry `StartLimitIntervalSec=300`, `StartLimitBurst=5`, `RestartPreventExitStatus=4` (`installers/systemd/lazysited@.service:76-92`). The pool unit has none of that. It is the same hot-loop shape the daemon review closed for `lazysited` (D1, F5.2 there).
- The test now bounds its own wait (`t/tools/790:510-529`, TERM, poll, then KILL). The pool is not fixed. The candidate has no owner or trigger beyond its place in 0.17.10.

## F5.3 - The reliability declaration does not cover the pool, the daemon, the container or payments (WARN)

- `grep -c -i 'pool\|daemon\|container\|lazysited' docs/RELIABILITY.md` returns 0.
- The SLO table is page-serve 99.9% and manager/DAV 99.5%. There is no target for the payment start, the webhook or the hand-off, and no RPO for payment records, which sit under `lazysite/payments/` and are in the 24 h full backup window (`extensions/payments/lib/Lazysite/Payments/Record.pm:4-7`; `Backups.pm:709-719` excludes only `backups`, `cache`, `lazysite-assets`).
- For a container host the declared single-host posture ("one web server, one filesystem") is not the deployment. One container holds every site (`installers/docker/README.md`; ruling 208).

## F5.4 - The daemon and the pool have no recorded run on a real host (WARN, carried from the daemon review F5.8)

- The daemon review's check is `grep -qiE 'lazysited@|daemon.*(provisioned|first instance)' docs/RELIABILITY.md`. Run against this tree, it matches only the line-164 rehearsal text ("Provisioned a site"), which is the engine's provision command and not a daemon instance. No daemon record exists. Counted as open.
- The pool is the default on Hestia from 0.17.4 and the unit's stop, restart and crash paths have not been run on a host in any file this review read. Not checked on a host.

## F5.5 - Container hosting: restore, backup location and restart are weaker than the single-site story (WARN)

- Restart: a container start reinstalls each site in turn. Measured at 827 s for 160 sites, with later sites answering 503 (`SM1361`, scale run n858; `SM1477`). Linear to 3.6 hours at 2500 (extrapolated, not measured). Any shop in that container is down for its turn.
- Backups: each site's backups sit in `NAME/html-lazysite/backups` on the same volume (`installers/docker/README.md:71`). This is SM602 again, multiplied by the number of sites, and the README documents no copy off the volume. `SM1361` also records that the manager's full backup does not carry accounts on the container layout, which is why `lazysite-site-move.pl` exists.
- Restore: `lazysite-sites restore` and `site-move import` appear in no rehearsal row in `RELIABILITY.md`. Only `install.pl --restore-full` is rehearsed.
- Good, and cited: one site's failure is isolated. A refused or crashed site answers 503 and the container stays healthy (`entrypoint.sh:40-41, 376-424`; README lines 318-347). Five crashes in ten minutes stop the loop.

## F5.6 - A payment event can be lost between its marker and its apply (REFUSE-class if shipped as designed; code exists at S3)

- `Record.pm:314-325` creates the event marker with `O_CREAT|O_EXCL`, then, at `:340-358`, updates the attempt under its lock. If that update fails, the function returns `{ ok => 0, reason => 'unavailable' }` (`:359`) and the webhook answers 503 so Stripe resends. The marker is already on disk.
- Stripe's resend hits `EEXIST` at `:323` and gets `outcome => 'duplicate'`, answered 200 and applied nothing. A crash between the marker and the update has the same result.
- The header comment (`:23-25`) and SM1158 line 424 say "the hand-off job's retrieve reconciles it, S6". SM1158 line 433 limits that retrieve to attempts whose hand-off is `pending` or `failed`. The attempt here stays `open`, with no hand-off state. Nothing in the filed S6 sweeps `open` attempts.
- Result as filed: Stripe took the money, Odoo is never told, the attempt stays `open`. T22, the test for this shape, is "not built" (SM1158 line 424).
- Not measured: whether the window is reachable in practice. A lock timeout, a full disk or a kill during the update reaches it by construction.

## F5.7 - The payment hand-off has no stated behaviour for a day-long Odoo outage beyond a notice (WARN)

- SM1158 S6 retries with back-off for 3 days and notifies the operator after the first day. After the third day the attempt is left `failed` with no stated end (lines 433-445). A 3-day Odoo or oomd outage over a weekend is plausible for a private Odoo.
- The webhook correctly never calls Odoo (line 386). Whether a customer who paid sees a page that says so while the hand-off is `pending` is not stated in SM1158, SM1480 or SM1515.

## F5.8 - The stock and price race after payment is decided but not bounded (INFO)

- SM1480 decision 8 confirms an oversold order and flags it. It does not say what the customer is told, or how long staff have. A reliability gap only in the sense that no budget exists. Decision and owner: the owner (O2 in SM1158).

# Prior findings re-checked

```datatable
columns: Prior | Finding | State now | Evidence
widths: 1.6cm | 4.2cm | 2.4cm | X
bold: 1
tone: medium
text: 2
---
0.10.9 F5.1 | Restore rehearsal lapsed | Open again | Rehearsed 2026-11-11, stable cut 2026-11-17; check now advisory (F5.1 here)
0.10.9 F5.2 | Monitor requirement moved to OPERATIONS-TEMPLATE | Fixed | `docs/compliance/OPERATIONS-TEMPLATE.md` exists; `docs/MONITORS.md` does not, as intended. Capacity test: the lab runs SM1516 and the scale run are filed, not built
0.10.9 F5.3 | Relay bounded | Still holds | `lazysite-processor.pl:195` `RELAY_TIMEOUT` 120 s; `WarmFork.pm:60` refers to it. Not re-exercised
0.10.9 F5.4 | Private-store failed move is tested | Not checked | Not re-run
0.13.1 F5.1 | Clean TERM, `stopped_at` Low | Open, Low | `grep -rn stopped_at lib/Lazysite/Daemon` finds nothing
0.13.1 F5.2 | One supervisor per docroot, orphan adoption | Fixed | `Supervisor.pm:1105 _acquire_lock`, `:794` orphan stop; `t/unit/daemon/07-one-supervisor-per-docroot-and-a-pid-is-not-proof.t`
0.13.1 F5.3 | Disabled means off after start | Fixed | `t/unit/daemon/01-disabled-means-no-process.t`
0.13.1 F5.4 | Pid is not proof | Fixed | `Supervisor.pm:281 _start_ticks`
0.13.1 F5.5 | Shutdown deadline | Fixed | `Supervisor.pm:1033 STOP_DEADLINE = 30`, KILL at `:1041`
0.13.1 F5.6 | Torn run record is loud | Fixed | `Scheduler.pm`: `_write_runs( $root, $runs ) if @done` at 467; `t/unit/daemon/88-a-damaged-service-state-starts-no-service.t`
0.13.1 F5.7 | No daemon-reload on upgrade | Fixed | `debian/lazysite-common.postinst` runs `systemctl --system daemon-reload`
0.13.1 F5.8 | Never run on a real host | Open | F5.4 here; no record in `RELIABILITY.md`
```

# Gaps for the shop

SM1480, SM1158 S5-S7, SM1512, SM1513, SM1514, SM1515, SM1516, SM1530. Each item below would fail this dimension if it shipped as filed.

- **G-S1 - Reconcile `open` attempts (SM1158 S6).** Add a sweep of attempts that are `open` or `started` past a set age, retrieved from Stripe, and write T22 first. Without it F5.6 ships. SM1158 does not list it. Owner: unscheduled. It belongs in the S6 filing before S6 is built (0.17.11).
- **G-S2 - The hand-off's end state (SM1158 S6).** After 3 days an attempt is left `failed`. Say what the operator does and what the customer sees (F5.7).
- **G-S3 - Payment records in the backup and the RPO.** `RELIABILITY.md` has no target for payment data. A 24 h RPO can drop a paid attempt. Stripe is the second record; say that restoring from backup must be followed by the hand-off retrieve, and rehearse it once with payments data in the tree. Not in SM1158, SM1480 or SM1516.
- **G-S4 - SM1516 proves speed and not failure.** Its R5 list is budgets and the order of degradation. No scenario kills a worker, restarts the pool under load, takes the Odoo test host down, delays or fails the Stripe stub (R2 says the stub can delay; nothing says it fails), or replays a webhook. Add them. Owner: the developer for the filing; trigger: before 0.18.0-rc.
- **G-S5 - SM1530 on the shop's critical path.** A shop restart or upgrade waits up to 90 s on a stuck stop. The plan puts SM1530 in 0.17.10, before the shop's restart-sensitive code. Dependent on F5.2's reproduction. The filing offers R1 to R3 and no owner other than "the developer".
- **G-S6 - The always-on flag (SM1512 R4 / SM1477 Q1).** A shop must never be a cold start (SM1512 states it). SM1477 is scheduled in 0.17.11 and the shop's SM1512 in 0.17.10. If the lane ships before the flag, a restart still cold-starts the shop. Order them together.
- **G-S7 - SM1513 cache failure modes.** The table gives times. It does not say what a page shows when oomd or Odoo is down: stale served, stale served for how long, or a failure page. A shop that is up and has no price is the case to name. Bound the stale time and make the refusal visible.
- **G-S8 - SM1515's short timeout.** The default is left to the release manager ("20 s is today's"). A request holding a worker for 20 s on a two-worker pool with one lane is the same hazard SM1512 describes. Rule the timeout together with the lane.
- **G-S9 - Stripe proved on edge with test keys (plan, 0.17.12).** The condition is stated in SM1158 and is not a failure-mode proof: it should include a webhook replay and a killed worker mid-event.

# Gaps for many small sites

SM1350, SM1361 (paging, shared catalogue), SM1477, SM1353, SM1358, SM1525.

- **G-M1 - Restart storm and the cold-start path (SM1477).** The filing requires that "the first request to a stopped site is answered, late". It names no bound on how late, no limit on how many sites start at once after a restart, and no behaviour when a start fails (the container's refused or crashed state is for sites started at boot, not for a lazy start). Owner: the developer; trigger: when SM1477 is built (0.17.11). Add a concurrency cap and a failed-start answer (503 with `Retry-After`).
- **G-M2 - Idle stop while a request is in flight (SM1477).** Not stated. A test that "an idle site's worker is gone after the idle time" does not cover a request landing as the worker stops.
- **G-M3 - Backups off the volume and a rehearsed container restore (F5.5).** SM1525 R2 adds a site-backup download to the manager. That is an owner-side copy and not a schedule. No filing makes the container's per-site backups leave the volume, or rehearses `lazysite-sites restore` and `site-move import` from the shipped artefact. For people who are not technical, a copy that depends on them remembering is not a plan. Owner: unscheduled. Trigger: before 0.18.0-rc.
- **G-M4 - The scale run is a capacity run, not a recovery run.** The plan's last row ("a scale run at the target size on an HPS lab VM") has no stated pass criteria. It should include a whole-container restart with a time bound for the first site and the last, and one site killed mid-run. Last run: 160 sites, 827 s (SM1361).
- **G-M5 - SM1358's service worker has no versioning or kill switch.** The filing caches the manager shell and the owner's rows on a phone, and clears them on sign-out. It does not say how a cached shell from the old engine is replaced after an upgrade, or how a broken worker is removed from a device the operator cannot reach. A broken shell on an owner's phone is a sealed failure for a non-technical owner. Owner: unscheduled; trigger: in the SM1358 build (0.17.12).
- **G-M6 - SM1353's interface selection has no fallback.** A group's `manager: <name>` naming an interface that is not installed or fails must fall back to `full` for an operator and to a stated page for an owner. Not in the filing (lines 12-22 of `SM1353`).
- **G-M7 - SM1361 paging is unbuilt.** Lists that grow (accounts, submissions, history) load whole today. At thousands of sites, an owner's own lists are small; the operator's are not. A WARN, not a block. Owner and trigger: 0.17.10 per the plan.
- **G-M8 - Hestia sites and the pool unit (F5.2).** The per-site pool on Hestia carries the unit with no stop bound and no start limit. The many-sites project is one container, but its sites that move to Hestia (`SM1361`, "move to a domain") land on that unit.
- **G-M9 - No monitor for many sites.** `lazysite-sites status` shows a per-site state (README line 347). Nothing alerts an operator that a site of the many is `crashed`. The container is healthy by design (README 346-347). `OPERATIONS-TEMPLATE.md` section 5 is the home for it; nothing in the plan fills it for a fleet. Owner: unscheduled.

# Projection for 0.18.0

Projected verdict: **WARN**, if the items below are done. **REFUSE** if F5.6 ships as filed.

```datatable
columns: Item | What | Owner | Trigger
widths: 1.8cm | X | 3.6cm | 4cm
bold: 1
tone: medium
text: 2
---
F5.1 | Rehearsal for the 0.17/0.18 cycle, on the shipped tarball; a second row for the container restore | Release manager (confirms), developer (runs) | Before the 0.18.0-rc is cut. Not forced by gate 3 (advisory on stable): add it by name to the plan's gate 1
F5.2 | SM1530: reproduce, then bound the stop; a start limit on `lazysite@.service` | Developer | 0.17.10, as the plan sets
F5.3 | Declare the pool, daemon, container and payment targets in `RELIABILITY.md` | Release manager | Unscheduled
F5.4 | One real daemon instance and the pool's TERM, `kill -9` and restart run by hand on edge, recorded | Developer, with the operator | Unscheduled. The plan's soak starts at 0.17.11 and could carry it; the plan does not say so
F5.5 | Backups off the volume for container sites; a rehearsed `restore` and `import` | Release manager (ruling), developer | Unscheduled
F5.6 / G-S1 | Reconcile `open` attempts; write T22 before S6 | Developer | Before S6 (0.17.11). Hinges on A1 and A2 from OOM, which are open and in OOM's inbox
G-S4 | Failure scenarios in SM1516 | Developer | 0.18.0-rc, as SM1516 is the acceptance proof
G-M1, G-M2 | SM1477's start cap, failed-start answer, idle-stop race | Developer | 0.17.11
G-M4 | Pass criteria for the scale run, including a whole-container restart | Release manager | Before 0.18.0-rc
G-M5, G-M6 | SM1358 worker versioning; SM1353 fallback | Developer | 0.17.12
```

The plan's own gates do not catch F5.1 (advisory) or F5.6 (not tested for). The soak (ruling 326) runs in parallel and does not block promotion, so a reliability finding from it arrives after the cut. If a finding of this dimension is to block 0.18.0, it has to be named as a gate. Proposed gate 4, the eight-dimension review of the release candidate, is the place for it. It is proposed and not ruled.

# Evidence not gathered

- No deployed service, pool, daemon or container was measured or started.
- The full suite and the 0.17.8 gate were not re-run. Cited from the brief: 1942 files, 33,988 tests at the n908 tip on 2026-11-29.
- F5.2, F5.4 and the 827 s restart are from filings and prior records, not re-measured.
- `t/tools/790` was read, not run.
