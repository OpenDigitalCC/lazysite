# lazysite - Policy and compliance posture

The project's regulatory posture and the artefacts the chosen regime requires.
Vulnerability handling and the security model are in
[SECURITY.md](../SECURITY.md) and `docs/architecture/security.md`.

## Regime: Commercial

lazysite is offered commercially (operator-deployed, and exposed to external AI
publishing partners). This selects the **Commercial** posture of the
eight-dimension framework: the EU **Cyber Resilience Act (Reg. (EU) 2024/2847)**
Article 13 manufacturer duties apply, alongside OpenChain process policies and
the documentation/quality floors below. (The heavier *Commercial-regulated*
overlay - ISO 27001 Statement of Applicability + sector rules - is **not**
selected. A STRIDE/ASVS threat model is a plain Commercial requirement for a
user-facing service, not part of that overlay: see `docs/SECURITY.md`.)

## Licensing and supply chain

- **Licence:** MIT (see `LICENSE`, `COPYRIGHT`).
- **Dependencies:** core Perl plus optional Template Toolkit, Archive::Zip,
  DB_File - enumerated with SPDX licences in `dist/config/sbom-deps.json`. A
  **strict SBOM gate** (`tools/manifest-to-sbom.pl --strict`) fails any release
  whose code imports a module not declared there, so the SBOM cannot drift from
  the code.
- **SBOM:** generated per release (CycloneDX) and shipped in the tarball.

## CRA Article 13 obligations (status)

| Obligation | Status |
|---|---|
| SBOM, kept current | **in place** (strict gate) |
| Coordinated vulnerability disclosure | **in place** (SECURITY.md) |
| Quality + documentation floors (8-dimension) | **partial** - the mechanical gates run per release (coverage floors, perf gate, SBOM, lint); the eight-dimension reviews run per release line and their findings are tracked to closure; the most recent is `docs/review/2026-08-14-eight-dimension-0.10.9/` (0.10.9: 3 PASS, 4 WARN, 1 REFUSE), and `docs/review/README.md` carries the full record |
| Declaration of Conformity | **drafted** - `docs/DECLARATION-OF-CONFORMITY.md`, unsigned and stamped to the 0.17.0 stable; the release manager signs it at the certified cut |
| Annex VII technical file | **started** - `docs/compliance/TECHNICAL-FILE.md`, an index over existing evidence, walked to 0.17.0 |
| Support-period commitment | **declared** - five years from the first stable release (0.7.0); see "Support period" below |
| Signed releases (Sigstore/cosign) | **pending** |
| CE marking | **due 11 Dec 2027** - obligation noted; not yet applied |
| OpenChain 5230 (component policy) + 18974 (security assurance) written policies | **pending** |

The "pending" rows are tracked work (review item 7 / WP-5). This document is the
posture of record; it does **not** claim conformity that is not yet in place.

## Support period

lazysite commits to a support period of **five years from the first stable
release (0.7.0)**, satisfying the CRA Art. 13 requirement at the framework's
default. Security fixes are delivered on the **stable** release channel for
the duration of that period (development continues on the edge channel; see
ADR 0005 for the channel mechanism). This commitment is recorded here, in
`SECURITY.md`, and in the Declaration of Conformity
(`docs/DECLARATION-OF-CONFORMITY.md`); the period's start date is fixed when
the 0.7.0 stable release is cut.

## Operational resilience

The project's declared reliability posture - SLOs, error budget, RTO/RPO
targets, the mapping of each target to its failure-mode evidence, and the
restore-rehearsal record - is in [RELIABILITY.md](RELIABILITY.md). The
targets there are the project's reference declaration for a single-host
deployment; each operator may override them for their own deployment (the
per-implementation ownership model recorded in
`docs/review/2026-07-01-eight-dimension/90-prelaunch-operational-holds.md`; the current posture is the most recent review, indexed in `docs/review/README.md`).

## Data protection

lazysite stores account credentials (hashed), per-account settings (incl. TOTP
seeds - see the security model for the at-rest note), and form submissions.
Operators are the data controllers for their sites; lazysite is the software.
`docs/compliance/OBLIGATIONS.md` accounts for web-push endpoints and phone
numbers. The engine does not publish a privacy notice on an operator's behalf
(`docs/OPERATOR.md`, the SM1010 principle).
An address given on a form that checks addresses (`email_check`, SM1535) is looked
up in DNS and, for the mailbox check, its own mail server is asked whether it
accepts it; it goes nowhere else.

### Roles

**The shop.** For a site that sells through the payments extension, the site's
operator is the data controller. Two other parties handle the customer's data,
each in its own role.

- **Stripe** collects the customer's email and billing address on its hosted
  Checkout page, and the card data, which never reaches the site (SM1158, ruling
  R3 and open question O4). Stripe's data-processing terms govern what Stripe
  holds; the operator accepts them with the Stripe account.
- **The Odoo host** holds the quotation, the customer and the books (SM1480).
  Where the operator contracts the Odoo host, that host is a processor for the
  operator.

**A managed service team.** Where a service team keeps a site on an owner's
behalf (SM1350), the owner is the data controller for the site, and the service
team and the operator of the shared engine are processors for that owner. The
processing is: signing in across sites through one identity provider (SM1351),
sending the site's notification email from one sending account, backing up,
upgrading and moving the site. lazysite ships no data-processing agreement
template; the agreement is the operator's.

**lazysite.** The project ships software. It processes no site's data and
publishes no notice on an operator's behalf.

### A privacy-notice sentence for the shop

The operator places this in the shop's privacy notice, in the operator's own
words:

> When you pay, you are sent to Stripe's page. Stripe takes your card details,
> email address and billing address; we never see your card number. We keep a
> record of each payment attempt (the order, the amount, the currency and the
> payment reference), and a log of each call to the payment system that includes
> your internet address, for 400 days. Our accounting system holds your name,
> contact details and order.

The "400 days" is the default of `payments_keep_days`
(`extensions/payments/lib/Lazysite/Payments/Config.pm:41`). A site that sets a
shorter period says the shorter period; a site that sets the period changes the
sentence with it.

### A basket's contact: retention and erasure

The contact is an email address or a phone number given for a basket (SM1480
decision 4). Between its being given and the quotation being created, lazysite
holds it in the visitor's session. After that, Odoo holds it with the
quotation, and the session holds the visitor's key and a cached copy.

- The contact is erased from the session when the quotation is created. The
  cached copy of the quotation is part of the erasure; ending the session
  removes it.
- A session holds a basket's lines and contact for at most 7 days before a
  quotation is created. A session that ends without a quotation ends the contact
  with it. This limit is a requirement recorded on SM1480 (ruling 336) and is
  not built yet.
- An abandoned quotation is cancelled after 30 days and never deleted (SM1480
  decision 7). The contact remains in Odoo as the customer's record.
- A request for erasure from a customer is the operator's to answer. An erasure
  request for a customer reaches Odoo through the operator, who is the
  controller; lazysite has no tool to delete an Odoo customer. The operator
  erases from the session store by ending the session. A paid attempt is kept
  under the rule below.

### The payment call record and the visitor's address

- The payment call record keeps the visitor's address and the actor's hash, for
  400 days by default, shorter by setting `payments_keep_days`
  (`extensions/payments/lib/Lazysite/Payments/Record.pm`: `record_call` writes it, `prune` ages it out).
- The record keeps the address for security and fraud prevention on the payment
  doors. The address-based limiter in front of the endpoint is the control
  against a flood (`docs/SECURITY.md`, the SM1158 S0-S4 entry).
- An attempt whose hand-off to Odoo is not done is kept past the period as an
  accounting obligation, until the hand-off is done: money was taken for it and
  the books have not been told (`Record.pm` `prune`).
- The operator's privacy notice says so (the sentence above).
