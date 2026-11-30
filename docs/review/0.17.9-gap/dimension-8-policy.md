---
title: "Dimension 8 - Policy compliance - toward 0.18.0 stable"
subtitle: "lazysite at main 7c5923f24 (0.17.8 edge), and the shop and many-small-sites projects as filed"
brand: plain
standard-margins: true
---

- Audited artefact: `main` at `7c5923f24`, clean detached worktree `/srv/projects/lazysite/tmp/wt-review-0180`; the plan `docs/plans/2026-11-30-the-path-to-0.18-stable.md` on `claude/n914-plan-0180`
- Date: 2026-11-30
- Regime: Commercial (CRA Article 13 and 14 manufacturer duties, OpenChain, ADR 0007 pentest gate)
- Prior verdict: REFUSE (0.10.9, 2026-08-14); WARN, scoped to the daemon (0.13.1, 2026-09-05)

# Verdict

**REFUSE** for the engine now. It is the same REFUSE as at 0.10.9 in kind, with a different cause.

What has improved:

- The Declaration of Conformity no longer blocks a stable cut. ADR 0010 (2026-08-20) moved it to a certified channel. `lazysite-compliance.pl --check --channel stable` at 0.17.8 gives 5 ok, 3 warnings, 0 blocking.
- The registers are walked and current. The SBOM gate and the significant-change register work.

What stays REFUSE:

- CRA Article 14 reporting has had no rehearsal and no named triage owner since it became live on 2026-09-11. That is 80 days. Rows are OPEN at `docs/compliance/OBLIGATIONS.md:77-78`.
- The ADR 0007 pentest waiver expires on **2026-12-31**, 31 days from this review. ADR 0007 says that after expiry an absent report is a refusal condition, and that the waiver is not renewable without a fresh ADR. The row is OPEN (`OBLIGATIONS.md:79`). The compliance gate's 30-day lead time has not fired yet: its output reads "ok no dated obligation inside 30 days".

Neither item is code. Both need a person.

# Findings

## F8.1 - CRA Article 14: no named triage owner, no rehearsal, 80 days past the date (REFUSE)

Evidence:

- `docs/compliance/OBLIGATIONS.md:77` "CRA Article 14 reporting path rehearsed before the clock is live | 2026-09-11 | OPEN".
- `OBLIGATIONS.md:78` "Named security triage owner and deputy | 2026-09-11 | OPEN".
- `docs/DECLARATION-OF-CONFORMITY.md:113-116` names Stuart J Mackintosh, "Responsible person, Open Digital CC", signature "(unsigned draft)". This is a person, which the 0.10.9 declaration lacked. It is not a triage owner and deputy, and it is not a rehearsal.
- The compliance gate does not flag it. Its output at stable and certified lists neither row, because the check is a lead-time warning on a future date and the date has passed.

This is the prior finding F8.2, now past its date rather than 28 days ahead of it. Not checked: whether any rehearsal was done off the record. The register says OPEN, and the register is the record.

## F8.2 - The pentest waiver expires in 31 days and the plan does not mention it (REFUSE on 2026-12-31)

Evidence:

- `docs/adr/0007-pentest-deferral.md`: expiry "by 2026-12-31, whichever comes first"; "After expiry an absent report is a release refusal"; "not renewable by default".
- `OBLIGATIONS.md:79`: OPEN. Ruling 249 (12 November 2026) kept the date.
- `docs/adr/0010-the-certified-channel.md`: "The dated obligations are UNMOVED ... they bind the project, not a channel." So a stable 0.18.0 cut after 2026-12-31 has no report.
- The plan names no pentest, no engagement date and no owner. Its gate 3 is the stable-channel check, which does not read this date after expiry as a block (ADR 0007's refusal is by policy, not by a coded check). Not checked: whether `lazysite-compliance.pl` turns the row into a FAIL after 2026-12-31. The tool's output today shows only the lead-time row.
- No tester is named in the repository. Not checked: any commissioning outside the repository.

The scope in row 79 names the OIDC grant mapping and the passkey paths. It does not name the payments webhook door and start route, although `docs/SECURITY.md:7339-7341` says they "should be named in the scope". This is a gap in the row (F8.4).

## F8.3 - Declaration of Conformity and sign-off (WARN, by design)

- The declaration is stamped 0.17.0 and unsigned. At the certified channel: "FAIL declaration of conformity: stamped '0.17.0', cutting 0.17.8" and "FAIL declaration of conformity: unsigned". At stable it is a WARN.
- Restore rehearsal: newest 2026-11-11, older than the last stable cut (2026-11-17). WARN at stable, FAIL at certified.
- Bench baseline captured 2026-09-30: WARN at stable ("re-capture at a stable cut"). `OBLIGATIONS.md:54` OPEN.
- ADR 0010 makes all three correct as WARNs for a stable cut. They are not a REFUSE. They matter because the plan says "a stable release that a shop selling ... can be delivered on". A shop taking card payments from the public is a customer-facing claim, and the declaration is the document that carries it. The plan does not say whether 0.18.0 is also the certified cut.

## F8.4 - The shop widens the ADR 0007 triggers and the existing assessment says so (WARN)

Evidence:

- `docs/SECURITY.md:7249-7345`: the SM1158 S0-S4 entry, confirmed by ruling 281. New external interface fires (ruling 280). New processing of restricted data "not fired on the design": the record holds an order reference, an amount, a currency and provider ids, with no customer name, email or address. The release manager was asked to confirm that reading.
- That reading ends with S5-S7 and SM1480. SM1480 decision 4 holds basket lines and then an email or phone number; decision 9 matches a guest to an Odoo customer by email. SM1158 O4 (`SM1158...md:569`) records that Stripe's hosted page collects email and billing address, so personal data is held by Stripe as well as Odoo.
- So the S5-S7 and SM1480 entry must reassess "new processing of restricted data". The plan does not schedule an entry per build. `OBLIGATIONS.md:48` makes an entry per triggering release a register duty and the gate checks it, so the gate will catch an absent entry. It will not check that the content is right.
- `docs/SECURITY.md:7332-7335`: the call record keeps the visitor's address for 400 days, and "the operator's privacy notice should say so". Not checked: whether any operator document or template carries that sentence.

## F8.5 - Data-protection policy text covers the engine as it was (WARN)

`docs/POLICY.md` "Data protection" reads: lazysite stores credentials, per-account settings and form submissions; "Operators are the data controllers". It does not mention payments, baskets, customer email or phone, Stripe as a processor, web-push endpoints, phone numbers (SM1363) or passkeys. The roles for a shop (site operator as controller; Stripe and the Odoo host as processors or controllers in their own right) are not written down. For many small sites the same text leaves open who the controller is when the service team runs a site for an owner. Evidence: `docs/POLICY.md`, section "Data protection" (four lines). `OBLIGATIONS.md:105` carries an accounting row for push and phone numbers but no processor statement.

## F8.6 - POLICY.md and the register are stale in places (WARN, low)

- `docs/POLICY.md` still cites `docs/review/2026-08-14-eight-dimension-0.10.9/` (3 PASS, 4 WARN, 1 REFUSE) as "the most recent". The 0.13.1 daemon review is newer. The same cell says this repeatedly by design, but it should move with each review. This review's directory will make it two behind.
- The Declaration of Conformity has been "restamped by the developer agent" per release (`TECHNICAL-FILE.md` row on the declaration). A 0.18.0 stable line will need a fresh restamp to be consistent.
- `TECHNICAL-FILE.md:50` says the risk assessment is "current to 0.17.2". The register has later entries. Not checked line by line.

## F8.7 - Supply chain and registers (PASS)

- `ok obligations register reviewed at 0.17.8`, `ok technical file reviewed at 0.17.8`, `ok significant-change register references 0.17.8`, `ok FEATURES.md current` (my run of `tools/lazysite-compliance.pl --check --channel stable` at `7c5923f24`).
- The strict SBOM gate runs in the release gate and the 0.17.8 gate passed (per the brief).
- The support period is the absolute date 2031-07-10 (`OBLIGATIONS.md:110`).
- The payments extension adds no CPAN client: signature check is `Digest::SHA` and LWP (`SECURITY.md:7249` block, "New dependency ... does not fire").

## F8.8 - Obligations still open and undated in any schedule (WARN)

| Obligation | State | Date |
|---|---|---|
| Signed releases (Sigstore/cosign), `OBLIGATIONS.md:52` | OPEN. Every unsigned release since 0.7.0 is unrecoverable | before 2027-12-11 |
| OpenChain 5230 and 18974 written policies, `:53` | OPEN | before 2027-12-11 |
| Vulnerability remediation register against ADR 0007 SLAs, `:81` | PARTIAL; "stays for the certified release" | certified cut |
| Annex VII technical file, `:51` | STARTED | before 2027-12-11 |
| CE marking, `:109` | OPEN | 2027-12-11 |

None is in the plan. Signing releases debt grows by one release at every cut and cannot be paid back.

# Prior findings re-checked

From 0.10.9 (`dimension-8-policy.md`):

| Prior | Now |
|---|---|
| F8.1 Declaration unsigned and stamped 0.8.0 (REFUSE) | Changed in kind. Stamped 0.17.0, still unsigned. ADR 0010 moves the block to the certified cut, so a stable cut passes with a WARN. Open for certified. |
| F8.2 Article 14 has no owner (REFUSE) | Open. Date 2026-09-11 has passed. `OBLIGATIONS.md:77-78` OPEN. The declaration now names a person (`DECLARATION-OF-CONFORMITY.md:113`), which is part of the remedy and not the whole. |
| F8.3 Obligations register and technical file current (PASS) | Still PASS at 0.17.8. |
| F8.4 SBOM gate from the tag (PASS) | Still PASS (0.17.8 gate passed, per the brief). |
| F8.5 Annex VII, cosign, OpenChain, vulnerability register | All open (F8.8). Annex VII still STARTED. |

From the 0.13.1 daemon review:

| Prior | Now |
|---|---|
| F8.1 Significant-change entry for the daemon absent (WARN) | Fixed. `docs/SECURITY.md:1021` "2026-09-05 - SM666/SM755 (0.13.0-0.13.1): a scheduled actor without a request". |
| F8.2 ADR 0009 conformance (PASS) | Not re-checked. No change expected. |
| F8.3 SBOM and manifest (PASS) | Holds, by the standing gate. |
| F8.4 No postinst reloads systemd (WARN) | Fixed. `debian/lazysite-common.postinst:20-21` runs `systemctl --system daemon-reload`, commit `1878a1763` "F8.4: lazysite-common tells systemd its unit files changed". Whether it works on a real package upgrade is not checked; it needs a host. |
| F8.5 Obligations anchors stale (note) | Fixed. Register stamped 0.17.8, 2026-11-29. |
| F8.6 Data protection, sessions sweep (PASS) | Holds. |

# Gaps for the shop

The projects: SM1480, SM1158 S5-S7, SM1512-SM1516, SM1530.

- **G-shop.1 Significant-change assessment for S5-S7 and SM1480 (WARN).** See F8.4. The earlier "no customer data" basis is gone once a basket holds an email or phone. None of the filings (`SM1480`, `SM1513`-`SM1516`) names a SECURITY.md entry, a STRIDE row or a trigger assessment as part of its definition of done. SM1158's own text does ("a third-party penetration test of the webhook door ... should be named", `SECURITY.md:7339`).
- **G-shop.2 Pentest scope.** The webhook door, the start route and the new basket and quotation routes are an unauthenticated public write path to a payment. The scope in `OBLIGATIONS.md:79` does not name them (F8.2). Owner: release manager. Trigger: before the 2026-12-31 expiry, and before the shop is offered to anyone.
- **G-shop.3 Personal data and roles.** `POLICY.md` data-protection text does not cover them (F8.5). SM1158 O4 is an open owner question on exactly this ("personal data held by Stripe as well as Odoo"). SM1480 decision 7 keeps abandoned quotations 30 days, then cancels, never deletes; Odoo holds the customer. There is no stated retention or erasure path for a customer who asks. The 400-day address retention in the payment call record needs the privacy-notice sentence (F8.4). Not checked: Odoo-side retention, which is OOM's.
- **G-shop.4 Stripe terms and card-data scope.** The design keeps card data off the site (hosted Checkout, R3). That is the right PCI position, but no document states it as the project's scope claim, or says what an operator's SAQ type would be. Not checked beyond SM1158 and SECURITY.md.
- **G-shop.5 Consumer-facing duties.** Refunds are manual (SM1158 "Refunds: Out of scope"; SM1480 decision 11), and O5 leaves a paid order Odoo refuses to a hand refund. Distance-selling terms, withdrawal and receipts are nowhere in the filings or the plan. These are an operator's duties, not the engine's, and the engine should say so in `OPERATOR.md`. Not checked: `OPERATOR.md` for this.
- **G-shop.6 Stripe particulars unproved.** `SECURITY.md:7340-7341`: paths, event names and the signature scheme "are from knowledge and are to be proved on edge with test keys after S6". The plan carries this ("Stripe proved on edge with test keys after S6"). It is scheduled for 0.17.12, with S6 waiting on OOM's A1 and A2, which are an external block per the plan.
- **G-shop.7 Test keys and live mode.** `livemode` is passed to A2 so a test payment cannot post into live books. The plan does not put a policy gate on switching a site to live keys. Owner: unscheduled.
- **G-shop.8 SM1530, SM1512-SM1516** are performance and reliability items. No policy finding beyond the usual register entry per release.

# Gaps for many small sites

The projects: SM1350, SM1361, SM1477, SM1353, SM1358, SM1525.

- **G-sites.1 Controller and processor roles for a managed service.** SM1350: "many clients want a managed service, so one service team works across every site", with one sending account shared by every site and a shared sign-in provider (SM1351). `POLICY.md` says operators are controllers (F8.5). A service team with sign-in across 500 to 2500 owners' sites is a processor for each owner. Nothing in the filings or POLICY.md says so or points to a data-processing template. Owner: unscheduled.
- **G-sites.2 SM1358 installable app, offline cache.** It caches the signed-in owner's rows, schedule and events on the device, queues changes offline, and ships a service worker. That is a new place where personal and business data rests on a device. The filing asks for clearing on sign-out and on loss of access, and says "no third-party code". It does not name a threat-model row, a trigger assessment or a statement for lost devices. A dedicated always-signed-in tablet (the "bar tablet") is a new authentication state under ADR 0007's "new authentication method". Not checked: whether a ruling on it exists. The plan lists SM1358 as a candidate for 0.17.12 with no assessment task.
- **G-sites.3 SM1477, start on first request.** A pool that starts a site's worker for the first request is a new execution model, the class `OBLIGATIONS.md:80` and the 0.13.1 daemon review (F8.1) treated as needing an entry. The filing's stated test is functional. It needs one entry in the register, and its "never reads another site's files" line is an isolation claim that the threat model (T-44 reference in SM1350) will rely on.
- **G-sites.4 SM1353 simple manager.** "An interface hides tasks; it never widens access." That is the right rule. A policy gate is that it ships with a lint that every action an interface uses is checked against the API (the filing says so). Not built, no entry. Low risk, WARN-level only if the interface contract is skipped.
- **G-sites.5 SM1525, site backup download.** A downloaded site package carries secrets and personal data (the register already lists the leaked-backup note, `SECURITY.md:7332`). A screen for download is a new way to take the data out. The ruling (312) exists; the filing lists the requirement without a control (who may download, whether the download is audited). Not checked: whether the control API action is already audited.
- **G-sites.6 SM1361 and SM1350 scale.** The plan's scale run is a performance proof (D4), not a policy one. Policy items for 500 to 2500 instances: one upgrade script across instances (SM1350 "many small upgrades"), and the security-release path (`--force-security`, SM1307, SM1315) working across them. The register records that path for 0.16.2. Not checked: whether any run proves a forced security release reaches every instance in a shared-engine container.
- **G-sites.7 Accessibility.** `docs/ACCESSIBILITY.md` covers the manager and the starter theme at WCAG 2.1 AA as a self-assessment. The simple manager and the installable app are new interfaces used by non-technical owners on phones. They are not covered by any filing. Not checked in depth.
- **G-sites.8 Support period and sites.** Many small owners will buy a site on the engine. The support commitment (to 2031-07-10) is declared and holds. A site taken on 0.18.0 inherits it.

# Projection for 0.18.0

If the plan is carried out as written, 0.18.0 stable is **REFUSE** on dimension 8. The plan names neither of the two items that decide it. The plan's gate 3 will pass, because the stable check gives WARN, not FAIL, for what is open. The risk is that a passing gate hides a lapsed waiver.

If the items below are done, the projection is **WARN**: stable passes the check, certified does not, and the long debts (cosign, OpenChain, remediation register) stay open with dates.

| Item the projection depends on | Owner | Trigger | State in the plan |
|---|---|---|---|
| Named triage owner and deputy, and a tabletop rehearsal of the 24 h, 72 h and 14 d cascade (`OBLIGATIONS.md:77-78`) | Release manager | Now; overdue since 2026-09-11 | Unscheduled |
| Pentest engagement commissioned and reported, or a fresh ADR with a fresh rationale before the waiver expires (`OBLIGATIONS.md:79`, ADR 0007) | Release manager (operator budget decision) | Before 2026-12-31 | Unscheduled |
| Pentest scope extended to the payments webhook door, start route and the S5-S7 and basket routes (`SECURITY.md:7339`) | Release manager | When the engagement is named; before shop traffic | Unscheduled |
| One register entry per build for S5-S7, SM1480, SM1358, SM1477 and SM1525, reassessing "new processing of restricted data" and "new authentication method" | Developer agent drafts; release manager confirms | At each of 0.17.10 to 0.17.12 (the gate checks the entry's presence) | Implicit in the release gate; no task in the plan |
| Data-protection text for payments, baskets, push and phone numbers, and roles for a managed service | Release manager | Before 0.17.11 (S5) | Unscheduled |
| Privacy-notice sentence for the 400-day call record address | Developer agent (docs) | With S5 | Unscheduled |
| Re-capture the bench baseline and a restore rehearsal for the cycle (WARNs at stable, FAIL at certified) | Release manager | At the 0.18.0 cut | Partly: SM1516 measures new figures; no capture task |
| Declaration of Conformity restamped for 0.18.0, or a statement that 0.18.0 is not the certified cut | Release manager | At the 0.18.0 cut | Unscheduled |
| SM1158 O1-O5 answers, including O4 (personal data held by Stripe) | Owner | Before 0.17.11 | In the plan ("The owner"), needed by 0.17.11 |
| Cosign signing, OpenChain policies, remediation register, Annex VII | Release manager | Before 2027-12-11 (signing: now, since every unsigned release adds debt) | Unscheduled |

Not measured in this review: any deployed service, any real package upgrade, any pentest status held outside the repository.
