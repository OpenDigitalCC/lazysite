---
title: "Dimension 1 - Correctness and groundedness - toward 0.18.0 stable"
subtitle: "The engine at main 7c5923f24, and the shop and many-small-sites projects as filed"
brand: plain
standard-margins: true
---

- Audited artefact: `main` at `7c5923f24` in the detached worktree
  `tmp/wt-review-0180`; the plan `docs/plans/2026-11-30-the-path-to-0.18-stable.md`
  (branch `claude/n914-plan-0180`); the filings SM1480, SM1158, SM1512-SM1516, SM1530,
  SM1350, SM1361, SM1477, SM1353, SM1358 and SM1525.
- Date: 2026-11-30
- Regime: Commercial
- Prior verdict: PASS (0.10.9, 2026-08-14); daemon review `0.13.1-daemon`: REFUSE at
  `53df9a44`, cleared before the cut.

# Verdict

**PASS for the engine now.** The shipped code that this dimension can reach is correct
where it was read: all four daemon findings and the SM296 finding are fixed, bar one low
item (F1.9). Sixteen payment and daemon test files passed in this review (384 tests).

**The two projects, as filed, would not pass.** The filings contradict each other on
four points that decide what a customer is charged and what an owner sees (F1.1 to F1.4).
They are paper defects, found before any code exists. Each is cheap to settle now and
costly after S5 to S7 are built.

No deployed service was measured. Nothing in this dimension needed one, except
F1.5 (whether a stopped site's schedules still run), which needs a lab VM.

# Findings

## F1.1 - A paid quotation can be a different quotation from the one that was started (HIGH; would be REFUSE if built as filed)

SM1480 decision 6 says "a payment started on one version of the quotation is refused if
the quotation changed after the start, so a customer is never charged an old total". The
build does not carry that.

- SM1158's definition of A1 returns "the reference, the amount due in minor units, the
  currency, the state, and whether it can be paid now". There is no version
  (`SM1158:489`). SM1158 line 513 says A1 "answers its amount and version"; the table
  at 489 does not.
- The hand-off's parameter table to A2 has no quotation version either
  (`SM1158:427-465`).
- The start route reuses an open attempt when only amount and currency match
  (`lazysite-pay.pl:304`). A quotation edited to a different line set with the same total
  sends the visitor to the old Stripe page.

Remedy: add `version` to A1's output, store it on the attempt, compare it at reuse and at
hand-off, and give A2 the version so Odoo can refuse a stale payment. Owner: the release
manager (rule it into SM1158 and SM1480); build with S5. Trigger: before S5 starts.

## F1.2 - Refunds are both in scope and out of scope (HIGH)

SM1480 decisions 3 and 11: the payment is a `payment.transaction` under Odoo's Stripe
provider "so that Odoo's own refund can work", and "refunds are started in Odoo ... the
site shows the refund's state". SM1158 says refunds are **out of scope**: a refund is
made in Stripe's dashboard, `charge.refunded` is recorded `ignored`, and "Odoo is told by
hand" (`SM1158:466-473`). The parser enforces the second: any event other than the four
handled is `ignored` (`extensions/payments/lib/Lazysite/Payments/Stripe.pm:333-360`).

Both cannot ship. If A2 books a `payment.transaction` and the operator refunds in Stripe's
dashboard, Odoo and Stripe disagree with nothing to reconcile them. SM1480 also leaves
unproved that Odoo 18 refunds such a transaction without its own webhook (`SM1480:28`);
the plan does not schedule that proof. Owner: the release manager; trigger: before A2 is
specified to OOM (needed by 0.17.11).

## F1.3 - Where the basket lives is stated three ways (HIGH)

- SM1480 decision 4: the basket is the Odoo quotation once an email or phone is given;
  decision 6: "the site reads the quotation before every view and before payment".
- SM1513 and the plan's table: "Basket contents: Live, in the site's own session store".
- SM1514 R1: the basket is "held in the site's own session store", and the update budget
  is 100 ms at the worker (SM1516 table).

A basket that is read from Odoo on every view cannot also meet 100 ms and be held in a
session store. The same quotation also cannot be edited in two places. The filings do not
say what the session store holds after the quotation exists, which side wins on a
conflict (SM1480 says Odoo), or how the visitor key binds to the quotation (SM1158:313
uses `visitor_param`). Owner: the release manager, with SM1514's author. Trigger: before
SM1514 is built (0.17.12); SM1480's build in 0.17.11 comes first and would fix the shape
by default.

## F1.4 - SM1358 contradicts the app that already ships (MEDIUM)

The engine already generates a manifest and a service worker from `app_*` settings
(`lazysite-processor/app.pm:8-17`, `starter/lazysite/templates/docs/app.md`), with
offline pages. That worker never handles the manager, the login or the logout path
(`app.pm:142-148`, `_app_never`). SM1358 asks the engine to ship "a service worker" with
start URL `/manager/` that caches the manager's shell and a signed-in owner's rows, and
queues writes offline. The filing, dated 2026-11-06, does not mention `app.pm`. As filed
it needs a second worker, or it reverses the shipped rule that signed-in and manager
paths are never cached. Both are security-relevant choices the filing leaves open. The
plan lists SM1358 as a clean candidate. Owner: release manager; trigger: before 0.17.12.

## F1.5 - SM1477 is silent on the site's runtime (MEDIUM)

Each site holds a pool and a persistent runtime, `lazysited` (`installers/docker/README.md:5`).
SM1477 asks for a worker that starts on first request and stops when idle. It does not say
what happens to `lazysited`, which runs the schedules, the notification outbox and
the SM1356 schedules that SM1350 depends on. If the runtime stops with the worker, a
stopped site sends no notice and runs no job. If it stays, the saving is less than the
43 MB and 5 processes the filing counts (`SM1361`, scale run table). The filing's three
required tests do not cover it. Not measured: this needs a lab VM.

Ordering: SM1512 R4 and SM1516 need SM1477's always-on flag, but the plan schedules SM1512
in 0.17.10 and SM1477 in 0.17.11. Owner: release manager; trigger: before 0.17.10.

## F1.6 - The plan misstates what SM1158 has shipped (MEDIUM)

The plan's table says "SM1158 S5-S7: Payment start, the signed webhook, the hand-off to
Odoo - Not built". By the filing, S4 is `lazysite-pay.pl`: the webhook route, the start
route and the status route (`SM1158:503`), and it ships in 0.17.3. The file exists
(`lazysite-pay.pl`, 435 lines) and its webhook verifies the signature with a 300-second
tolerance, compares every `v1` in constant time and refuses a mode mismatch
(`Stripe.pm:289-318`, `lazysite-pay.pl:355-418`). S5 is the start from a quotation; S6 the
hand-off; S7 the Payments page. The plan understates what is built and so mis-sizes what
is left. The plan also says Odoo 18.2 (ruling 323); SM1480 and SM1158 say "Odoo 18"
(`SM1480:4, 16, 65`). Owner: the plan's author; trigger: before the plan is ruled.

## F1.7 - Gate 2 has no budget for the scale run, and the run cannot be at "target size" (MEDIUM)

The gate says SM1516 and the scale run each pass "their stated budgets". SM1516 states
budgets (its table). The scale run has none: neither SM1477 nor SM1361 states a
memory, first-request, restart or error budget. "Target size" is not defined: SM1350 says
500 to 2500 sites; the plan says "hundreds to a few thousand". The last run's own figures
show 2500 sites at one worker each is about 107 GB and 3.6 hours to restart
(`SM1361`, scale run, "What it means"); the lab VM in SM1516 is 8 GiB and reaches 160.
A pass at "target size" is therefore reachable only with SM1477 built and a stated
size. Owner: release manager; trigger: before the 0.18.0-rc.

## F1.8 - SM1353's rule for several groups is not decidable as written (LOW)

"If an account is in several groups that name different interfaces ... otherwise it is
the first in group order." The filing does not say what group order is. Not checked:
whether the engine defines one. The result must not depend on an unordered hash. Owner:
SM1353's builder; trigger: its first task list.

## F1.9 - Citation drift, and one prior finding still open (LOW)

- SM1515 cites `Payments/Stripe.pm` line 238 for `create_session`. The sub is at `:129`;
  line 238 is inside `_call`; the 20-second timeout is `:52`, the user agent `:270`.
  The claim (synchronous, per-call agent, 20 s) is true.
- SM1525's "oddity" (`page-copies` and `data-wizard` have no caller) is not checked here.
- SM1530's exposure is confirmed: neither `installers/systemd/lazysite@.service` nor
  `debian/lazysite@.service` has `TimeoutStopSec` or `KillMode` (grep, no match).
  `lazysite-processor.pl:731` builds the manager with `n_processes` only. The hang itself
  is not reproduced here.
- Daemon F1.4 (a fourth config parser) is still open: `Supervisor::conf_value` is at
  `lib/Lazysite/Daemon/Supervisor.pm:1141` and is used by `Scheduler.pm:171, 476`.
  Low, as before.

## F1.10 - What holds (PASS)

- `t/unit/payments` (14 files) and `t/integration/808` pass at this commit; so does
  `t/unit/daemon/06` (a dying service is counted and FAILED).
- The shipped payment path follows its own rules: one open attempt per order and payer,
  an expiry of the old session on a changed amount, a redirect only to the provider's
  declared host (`lazysite-pay.pl:300-312`; SM1158 step 7).
- Webhook parsing refuses a delivery that lacks a field by name and treats two
  disagreeing attempt ids as naming none (`Stripe.pm:333-376`).

# Prior findings re-checked

```datatable
columns: Prior finding | State at 7c5923f24 | Evidence
widths: 4.5cm | 3cm | X
bold: 1
tone: medium
text: 3
---
0.10.9 F1.1 SM296, croaking `make_path` | Fixed | `lib/Lazysite/Private.pm:32-33, 304-308`: `_mkpath` captures the error; `make_path` is not imported
0.10.9 F1.2 gate catches its own defects | Continues | The 0.17.8 gate passed; n908 full suite passed 29 November 2026 (1942 files, 33,988 tests)
0.10.9 F1.3 module-free copies pinned | Applies still | `t/lint/42-front-door-route-parity.t` present
0.10.9 SM299 `/.md` links | Not re-measured | Needs the deployed service; not checked
0.13.1 F1.1 crash loop uncounted (REFUSE) | Fixed | `service failed - not restarting` in `Supervisor.pm`; `t/unit/daemon/06` present and passes
0.13.1 F1.2 enabled gate read once | Fixed | `Supervisor.pm:855-857` "stopping: the daemon extension has been disabled" (the review's own `verify` grep used the old wording and fails; the behaviour is present)
0.13.1 F1.3 dead "account does not exist" branch | Fixed | `Scheduler.pm:193-197` uses `account_names()`
0.13.1 F1.4 fourth config parser | Open (low) | `Supervisor.pm:1141`
```

The `findings.json` verify string for 0.13.1 F1.2 is stale. It should be updated so the
next review's mechanical check does not report a fixed item as open.

# Gaps for the shop

- **A1 carries no quotation version** and A2 no version either (F1.1). The "never charged
  an old total" promise has no mechanism.
- **Refund scope contradicts** between SM1480 and SM1158 (F1.2).
- **Basket location and the 100 ms budget** cannot both hold (F1.3).
- **SM1158 O1 to O5 are open** (`SM1158:564-570`). O2 decides whether stock is held at
  quotation or checked at payment; SM1480 decision 8 assumes "after". O5 asks what
  happens to a paid order Odoo refuses, and SM1480 decision 8 answers "confirm and flag";
  the two should be one ruling.
- **No proof that Odoo 18 refunds a lazysite-recorded transaction** (`SM1480:28`), and
  A1, A2 and the Odoo 18.2 shop pack are not built by OOM, by the plan's own account.
- **The SM1513 times differ**: the filing proposes 60-300 s for price and 5-15 min for
  catalogue; the plan picks 120 s and 10 min. The filing is not updated, so a builder reads
  two answers.
- **SM1515 has no budget for the post-redirect work failing** after the customer has
  paid; it leaves the design point to S5-S7 (`SM1515`, "To find out first"). The retry
  and notice exist in SM1158 S6 (3 days, notice after one day); the customer-facing state
  is not named.
- **SM1516 cannot test degradation order** (R5) until SM1512 exists; SM1512's own order
  is a proposal.
- **SM1530** is a stop-time risk that any restart of a shop pool inherits (90 s default
  stop timeout, by the unit). Reproduction is not done.

# Gaps for many small sites

- **SM1358 vs the shipped app worker** (F1.4).
- **SM1477 vs the runtime** (F1.5), and its ordering against SM1512.
- **Gate 2's scale run** has no budget and an undefined size (F1.7).
- **SM1361 paging and the shared catalogue** are unbuilt. The catalogue question (a folder
  or a shared layer) is still open (`SM1361`, "Questions for the release manager", 1);
  the plan lists the work without that ruling. Paging has an open ruling too (question 3).
- **SM1353** has an undecided group-order rule (F1.8) and an "open list" for the simple
  manager's tasks; the plan records only "task list now set".
- **SM1525** is audit-only: R1 to R11 are unbuilt, and R2 (site backup download) needs a
  cookie manager path while SM263 keeps it off token clients; the filing's own lint
  oddity (`t/lint/23`) is unresolved.
- **The 160 to 2500 extrapolation** is still an extrapolation; per-site memory was linear
  to 160 only.

# Projection for 0.18.0

**Projected verdict: WARN, if the plan is carried out as written.** It becomes PASS only
if the items below are settled in the filings before the code that depends on them.
It is REFUSE-risk if S5 to S7 are built from the filings as they stand (F1.1, F1.2).

```datatable
columns: Item | Owner | Trigger
widths: 7cm | 4cm | X
bold: 1
tone: medium
text: 2, 3
---
F1.1 A1 and A2 carry a quotation version; reuse compares it | Release manager (ruling); developer agent (S5); OOM (A1, A2) | Before S5 starts; OOM's A1 and A2 are "needed by 0.17.11" in the plan
F1.2 One refund scope; the Odoo 18 refund proof | Release manager | Before A2 is specified; the proof has no owner or date in the plan: unscheduled
F1.3 One statement of where the basket lives | Release manager | Before SM1480's build (0.17.11)
F1.4 SM1358 reconciled with `app.pm` | Release manager | Before 0.17.12; the plan has no ruling: unscheduled
F1.5 SM1477 states the runtime's fate; the always-on flag moves before SM1512 | Release manager | Before 0.17.10; unscheduled
F1.6 The plan's SM1158 state corrected; "Odoo 18.2" carried into the filings | Plan author | Before the plan is ruled
F1.7 A stated size and budgets for the scale run | Release manager | Before 0.18.0-rc; unscheduled
O1 to O5 (SM1158) | The owner | Needed by A2, so 0.17.11 (the plan's own date)
OOM A1, A2 and the Odoo 18.2 pack | OOM | 0.17.11; the plan says the check is filed, no reply yet
Gate 4, the eight-dimension review of the candidate | Release manager | "Proposed, not yet ruled" in the plan: unscheduled
F1.9 daemon F1.4, `findings.json` verify string | Developer agent | Unscheduled; low
```

The engine's own correctness trend is good: the last two reviews' refusals were fixed with
tests before their cuts. The risk in this dimension is not in the shipped code. It is that
the shop is specified in two documents that disagree, and the plan treats the filings as
settled ("Design settled", `SM1480`).
