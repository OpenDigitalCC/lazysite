---
title: "lazysite - gap review toward 0.18.0 stable: overview"
subtitle: "Eight dimensions at main 7c5923f24 (0.17.8 edge, the 0.17.9 line), 30 November 2026, and the projection if the plan is carried out as the review read it"
brand: plain
standard-margins: true
---

- Audited artefact: `main` at `7c5923f24`, a clean detached worktree; the plan
  `docs/plans/2026-11-30-the-path-to-0.18-stable.md` and the filings it names
- Date: 2026-11-30 (ruling 329)
- Regime: Commercial
- Method: `docs/review/README.md`. One reviewer for each dimension, in parallel. No deployed service was
  measured. The release gate's own runs are cited: the 0.17.8 gate passed, and the full suite at the n908
  tip passed on 29 November 2026 (1942 files, 33,988 tests)
- Prior reviews: `2026-08-14-eight-dimension-0.10.9/` (the whole engine) and `0.13.1-daemon/` (the daemon)

# Verdicts

```datatable
columns: Dimension | Now | Projected for 0.18.0 | Prior
widths: 5cm | 2.2cm | 3cm | X
bold: 1
tone: medium
text: 4
---
1 Correctness | PASS | WARN | PASS (0.10.9)
2 Code quality | WARN | WARN | PASS (0.10.9)
3 Test coverage | WARN | WARN | PASS (0.10.9)
4 Performance | WARN | WARN | WARN (0.10.9)
5 Reliability | WARN | WARN | WARN (0.10.9)
6 Security | WARN | REFUSE | WARN (0.10.9)
7 Documentation | WARN | WARN | WARN (0.10.9)
8 Policy | REFUSE | REFUSE | REFUSE (0.10.9)
```

Now: 1 PASS, 6 WARN, 1 REFUSE. Projected: 6 WARN, 2 REFUSE (dimensions 6 and 8).

"Projected" is the verdict if the plan is carried out as written on 30 November. The follow-up rulings
(330 to 332) answer the items marked in the paragraphs below. The release candidate is re-checked against
this review (plan, gate 5).

# One paragraph for each dimension

**1 Correctness (`dimension-1-correctness.md`).** The shipped code is correct where it was read: the four
daemon findings and the SM296 finding are fixed, and 384 payment and daemon tests passed. The two projects
as filed contradict each other on four points that decide what a customer is charged: a paid quotation can
differ from the one that was started (no quotation version in A1 or A2), refunds are both in and out of
scope, the basket is stated as living in three places, and SM1358 contradicts the app worker that already
ships. Ruling 332 settles the first three.

**2 Code quality (`dimension-2-code-quality.md`).** The gated core is clean at severity 3 and the lint
suite grew from 45 to 227 files. The extension libraries (26 modules, 9,461 lines, holding the payment
record and the Odoo daemon services) sit outside every quality gate and carry five violations. The
duplicated helpers from the daemon review have multiplied: four atomic JSON writers, at least eight
configuration readers, eight HTTP client constructions. The extension-library gap is fixed in 0.17.10
(ruling 332, item 6); the duplication is open.

**3 Test coverage (`dimension-3-test-coverage.md`).** The suite is large and passes. Coverage does not run
for edge or stable (ruling 256), the last measurement is five weeks old, every group is
`pre-rebaseline`, and the gated file list omits `lazysite-pay.pl`, the payments library, the pool, the
daemon and the Odoo extension. SM1480, SM1513 to SM1515, SM1353 and SM1358 carry budgets and no tests.
`t/integration/15` waits on a pool with no bound. Coverage runs for the stable cut with floors for those
four areas (ruling 332, item 7); the wait is bounded in 0.17.10.

**4 Performance (`dimension-4-performance.md`).** The measurement discipline the 0.10.9 review asked for
is in place: stamped baselines, work counters that fail, a tight tolerance. The wall-time baseline is 61
days old and the counters cover one pooled surface. The shop's budgets (basket 100 ms, checkout start 250
ms) have no measured figure, and the 2,500-site figures are extrapolated from a run that reached 160. The
plan's scale-run gate has no size and no budget. The scale run is 1000 sites with budgets from SM1361's
figures (ruling 332, item 8).

**5 Reliability (`dimension-5-reliability.md`).** The daemon lock, the restart ceiling, the bounded relay
and the container's per-site isolation are in place and tested. There is no restore rehearsal for the 0.17
cycle and the check that used to block on one is now advisory; a pool can hang on TERM (SM1530); the
declaration says nothing about the pool, the daemon, the container or payments. One defect would be a
REFUSE if shipped: a paid event is lost between its marker and its apply (`Record.pm:314-359`). The
rehearsal, with a container restore, is ruling 331. The lost event is SM1531, fixed in 0.17.10.

**6 Security (`dimension-6-security.md`).** The engine's own controls are in good order: the
significant-change register is current to 29 November and the payments door is built with care. The ADR
0007 pentest waiver expires on 2026-12-31 and the plan did not mention it. Every site in the shared
container runs as one Unix user, which was accepted for one operator's sites and is a different risk for
thousands of owner-run sites. The webhook door has no site-wide start cap. ADR 0011 renews the waiver to
2027-12-31 with the scope widened (ruling 330); each site runs as its own Unix user (ruling 332, item 4).

**7 Documentation (`dimension-7-documentation.md`).** The documents a mechanism defends are current:
FEATURES.md runs to 0.17.8 and the compliance report reads 5 ok, 3 warnings, 0 blocking. The payments
extension has no operator, sysop or manager-guide page, and its one planned page (S7, the last slice) is
named beside the x402 `payment.md` at a path nobody serves. Sizing for many sites is in a filing only.
The simple manager and the app have no owner-facing documentation. The payments guide moves to 0.17.11
with S5, the sizing goes into the container README, and owner guides are written for SM1353 and SM1358
(ruling 332, item 10).

**8 Policy (`dimension-8-policy.md`).** The Declaration of Conformity no longer blocks a stable cut (ADR
0010), and the registers and the SBOM gate are current. Two items stay REFUSE and both need a person: CRA
Article 14 reporting has no named triage owner and no rehearsal, 80 days after 2026-09-11, and the pentest
waiver. `docs/POLICY.md`'s data-protection text covers the engine as it was, not payments, baskets or a
managed service. Article 14 is not ruled; a named owner and deputy are awaited from the release manager.
The pentest is ADR 0011. The data-protection text is drafted for approval, outside the tree.
