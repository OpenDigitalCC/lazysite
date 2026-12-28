# lazysite as a small core plus modules: proposal and specification

This directory holds a proposal to rebuild lazysite's engine as a small core
that owns requests, identity, storage and every security and performance
control, with every feature (core features included) as a module that declares
what it contributes in a static manifest. It is a study of lazysite 0.17.13,
read only; nothing here changes the lazysite tree.

Status: **spec draft 4; the twelve phase-0 decisions ruled 18 December 2026 as recommended; phase 1 follows phase 0 (owner, 20 December 2026); the next stable decision is at the end of refactor phase 5 and there is no feature freeze (owner, 21 December 2026); phase 0 is reported (`PHASE-0-REPORT.md`) and its rulings of 23 December 2026 (N1, N3 to N6) are carried into the spec by the edit pass of 24 December 2026, with N2 (the work-area form) not decided; the eleven phase-1 decisions ruled 28 December 2026 as recommended, phase 1 to start after SM1663; the later-phase decisions open.**
The owner's requirement it is written to: security and performance enforceable
for every module.

## Contents

| Path | What it is |
|---|---|
| `00-viability.md` | Verdict, cost, risks and the full decision table (D1 to D43, with amended, reversed and withdrawn marked) |
| `DECISIONS.md` | Every open owner decision, in the order it must be ruled, with recommendation, consequence and dependent sections |
| `spec/CORE.md` | The kernel: lifecycle, services, module workers, cache and hot path, size basis |
| `spec/MODULE-SPEC.md` | The module contract: manifest, points, context API, capabilities, security, performance, tests, lint |
| `spec/module-manifest.schema.json` | The manifest schema (normative with MODULE-SPEC 3) |
| `spec/MODULE-MAP.md` | The 51 target modules: class, tier, wave, points, capabilities |
| `spec/MIGRATION.md` | Ten shipping phases from today's engine, phase 0 measurements first |
| `spec/AUTHORING-GUIDE.md`, `spec/WORKED-EXAMPLE.md` | The procedure for an agent writing a module, and two worked modules (`spec/examples/`) |
| `assessment/01` to `05` | The evidence: architecture, extensions, runtime, module-system patterns, features and tests |
| `review/` | Reviews and revision logs, below |
| `tmp/` | Check scripts, probes, earlier drafts (`tmp/draft1/` to `tmp/draft3/`). Not imported into this repository; it stays with the original study. Every `tmp/...` path named in these files is in that study tree, not here |

## Reading orders

- **Owner:** `00-viability.md` sections 1, 5 and 6; `DECISIONS.md` section 1
  (what blocks phase 0); `spec/MODULE-SPEC.md` 10.1 (what each tier gives up);
  `spec/CORE.md` 3 (size); `spec/MIGRATION.md` phase 0.
- **Agent writing a module:** `spec/AUTHORING-GUIDE.md`, in order, reading the
  `MODULE-SPEC.md` sections each step names; `spec/MODULE-MAP.md` for the
  module's row; `spec/WORKED-EXAMPLE.md` after the first draft of the manifest.
  Where the spec has no answer, stop and record the gap (AUTHORING-GUIDE
  section 1 step 3).
- **Reviewer:** `review/08` and `review/09`, then
  `review/10-revision-log-draft4.md` for how each item was resolved; then
  `spec/MODULE-SPEC.md` 10 and 11 and `spec/CORE.md` 5.8 and 5.15 to 5.17,
  where the enforcement lives.

## Review history

| Round | Review | Outcome |
|---|---|---|
| 1 | `review/01` adversarial review of draft 1 | 4 critical, 13 major, 9 minor |
| 1 | `review/02`, `03` blind authors (`bad-url-blocker`, `notify-xmpp`) | 42 and 31 guesses logged |
| 1 | `review/04` revision log, draft 2 | 99 rows: 91 fixed, 3 owner decisions, 5 rejected |
| 2 | `review/05` blind author (`forms`, `mail-smtp`) | Blocking and material gaps for public forms |
| 2 | `review/06` verification of draft 2 | 9 of 17 closed, 8 partial; 3 new critical (isolation did not isolate) |
| 2 | `review/07` revision log, draft 3 | 74 rows: 64 fixed, 8 owner decisions, 2 rejected |
| 3 | `review/08` verification of draft 3 | Old items: 2 partial left; new: 1 critical, 10 major, 14 minor; the isolated tier judged the main risk by complexity |
| 3 | `review/09` blind author (`git-sync`) | 34 guesses, 5 blocking (program modules under-specified) |
| 3 | `review/10` revision log, draft 4 | See its summary: isolated tier cut to seven modules and one route; all items resolved or ruled |

## What phase 0 measured before anything is built

From `spec/MIGRATION.md` phase 0, the points the proposal depends on. Phase 0
ran on 21 to 23 December 2026 and `PHASE-0-REPORT.md` reports it; the spec edit
pass of 24 December 2026 carried its figures and the owner's rulings of 23
December into the spec. Not run: the Hestia vhost templates (items 1 and 4).
Open: the work-area form of CORE 5.8.2, until the cause of the
`StateDirectory=` failure is found.

1. The isolation spike on a lab host with root: the systemd units of CORE
   5.8.2 and every C-32 case, the call-child containment of V3-C1 included.
   123 of 123 cases pass, 4 not covered in the spike itself (the vhost
   templates, the Hestia host, `C32-net-privatenetwork@p0a`,
   `C32-read-other-work@p0b`). The same spike on a Hestia 1.10.11 host passed
   123 of 123 on its second run; the first run failed 10 cases, "the
   harness's, not the isolation's", because Hestia mounts `/proc` with
   `hidepid=invisible` (`phase0/HESTIA-U14.md`). In the second N1
   run one case failed because "its push was rejected because run 1 had
   already pushed to the same repository and the spike was not torn down
   between the runs. It does not bear on the crossing".
2. The crossing per isolated call on an idle host against the proposed 6 ms
   p95 ceiling, and the pre-forked fallback if over it. The 6 ms was not met;
   the owner ruled 13 ms p95 per crossing on lab hardware, with the pre-forked
   form used (23 December 2026).
3. The anonymous cache hit with every mechanism on (decision file, deny-set
   `stat`, gate flags) against 1.2 times today's pooled hit. The added work
   is 7.4 us p95; today's hit measured 13.15 ms mean CPU with a since-fixed
   defect (SM1622) in it, so the ratio is kept against the fixed engine and an
   absolute figure is added in phase 2.
4. Whether each vhost template refuses `/lazysite/` before serving a file, so
   the page cache's new location is never served directly. Run on Apache
   2.4.72 and nginx 1.26.3 for nine templates in two site states: no canary
   file served in 8,986 requests (`phase0/VHOST-CHECK.md`; no cookies or
   credentials, the container not in its real layout). The Hestia templates
   are not run.
5. Core's own dispatch cost, the tripwire's stack walk and the optree re-walk.
6. The history commit cost under `content.changed` (D20): 62.39 ms p95
   against 20 ms; ruled a job by the owner (23 December 2026).
7. The calibration of the proposed budgets and limits (D6, D25).
