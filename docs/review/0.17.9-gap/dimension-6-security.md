---
title: "Dimension 6 - Security - toward 0.18.0 stable"
subtitle: "The engine at main 7c5923f24, and the shop and many-small-sites projects as filed"
brand: plain
standard-margins: true
---

- Audited artefact: `main` at `7c5923f24` (VERSION 0.17.8), clean detached worktree `/srv/projects/lazysite/tmp/wt-review-0180`. Target plan: `docs/plans/2026-11-30-the-path-to-0.18-stable.md` on `claude/n914-plan-0180`.
- Date: 2026-11-30
- Regime: Commercial
- Prior verdict: WARN (0.10.9, 2026-08-14); PASS (daemon service, pre-0.13.1, 2026-09-05)

# Verdict

**WARN** for the engine now. **Projected for 0.18.0: REFUSE, unless the pentest waiver is dealt with.** The projection is not about code. It is about one dated record.

- ADR 0007's waiver expires on **2026-12-31**, 31 days from this review (`docs/adr/0007-pentest-deferral.md:56`). "After expiry an absent report is a release refusal" and a release after that date "may not" ship under the waiver (`:89`). `docs/compliance/OBLIGATIONS.md:79` lists the engagement as OPEN and says the date is not shortened. The plan has no mention of the pentest. Its release sequence runs to 0.18.0 after that date.
- The engine's own controls are in good order. The significant-change register is current to 29 November, and the payments door is built with care.

# Findings

## F6.1 - The pentest waiver expires before 0.18.0 and the plan does not schedule it (REFUSE as projected; severity high)

Evidence:

- `docs/adr/0007-pentest-deferral.md:54-60`: expiry is "before general-availability marketing begins, or by 2026-12-31, whichever comes first". Not renewable by default; renewal needs a fresh ADR.
- `docs/compliance/OBLIGATIONS.md:79`: ruling 249 (12 Nov) kept the date. The scope already names the OIDC grant mapping and the passkey paths. `docs/SECURITY.md` (the SM1158 entry, residual risk) asks that the webhook door and the start route be added.
- The plan's gates (1-4) do not include a third-party report. Gate 3 is `lazysite-compliance.pl --check --channel stable`; line 232 of that tool checks the ADR 0007 condition, so a stable check after 2026-12-31 should fail. I did not run it (see F6.9).
- No engagement, tester or date is recorded anywhere I read. Owner: the operator (named in the waiver). Trigger: none. Unscheduled.

Effect: 0.18.0 stable cannot be certified under the waiver. Either an engagement completes, or a fresh ADR renews the waiver, before the cut. The shop makes it worse: the first payment door (a public, unauthenticated, signature-only endpoint) is exactly the surface a tester should see before it takes live money.

## F6.2 - Every site in the shared container runs as one Unix user (WARN, rises to high for many small sites)

Evidence: `docs/architecture/security.md:1601`: "Every process runs as www-data (ruling 210), so the separation between sites is the engine's confinement of a request to its docroot." `docs/SECURITY.md:5823`: "One site's engine process can read another site's state there". `installers/docker/entrypoint.sh:57`: `SITE_USER=${LAZYSITE_USER:-www-data}`.

The residual risk was accepted for a container "of one operator's" sites with "the image's code". SM1350 is hundreds to thousands of sites kept by non-technical owners, each holding accounts, a form store and, for a shop, Stripe keys and a webhook secret in files "the web user can read" (SM1158 entry, residual risk). One confinement defect in any site's request path reads every site's account store and secrets. No operating-system boundary backs it. SM1477 (start on first request) adds a supervisor that starts a worker per site. Its "must keep true" list says a worker never reads another site's files, but gives no mechanism and no test that fails on a shared uid.

## F6.3 - The shop's public write door has no site-wide start cap and a cookie-discarding client defeats the per-visitor cap (WARN)

Evidence: `docs/feature-requests/SM1158-a-site-takes-a-card-payment.md` ("What S3 and S4 built"): "A site-wide start cap is not built". `docs/SECURITY.md` SM1158 entry, residual risk: the per-visitor cap "is per visitor cookie, which any client mints at will", and "the address-based limiter in front of the endpoint is the control". Also: a flood of forged webhooks grows `calls.jsonl`, "pruned by age only (400 days)"; "a rate limit at the web server is the control; none is built in".

The filing's config table lists `payments_rate_per_hour` (200). The register says the site cap can be used up and refuse real customers for the hour. For a shop, that is a one-script denial of checkout. Neither SM1512 nor SM1515 (the hot-path lane, the warm checkout start) names it. The "address-based limiter in front" is not built, and nothing in the container's front config (`installers/docker/front.conf.example`) sets one (not checked beyond that file).

## F6.4 - The hand-off trusts what A1 and A2 will do, and both are unbuilt (WARN)

Evidence: plan table (SM1158 S5-S7 "Not built"); `SM1158` design: "A visitor can therefore pay only an order Odoo says is theirs" rests on A1 answering only when the reference and the portal token match; the amount "from A1, never from the request". The OOM request "is still in OOM's inbox" (plan, blocks table).

The security of the shop's central rule (a visitor pays only their own order, for the amount Odoo says) is held entirely by a third-party operation that does not yet exist. Today S4 pays a fixed order from `payments.conf` (SM1158 "What S3 and S4 built"). What is tested against a fake is the lazysite half; the A1 contract's mismatch behaviour is not.

## F6.5 - SM1480 and SM1514 add public inputs with no security design written (WARN)

Evidence: `SM1480` decisions 4, 5, 8, 9; `SM1514` R1 (the basket as one JSON endpoint); `SM1480` constraint list.

Missing from the filings as read:

- No threat statement or register entry for the basket door. SM1158 earned one (`docs/SECURITY.md:7249`); the basket is a second new public write door (new-external-interface under ADR 0007).
- Decision 4 holds "an email or a phone number" in the site's session store before a quotation exists. No retention period, no erasure path and no privacy-notice line is stated. The call record keeps the visitor's address for 400 days (register, SM1158 residual risk). New-processing-of-restricted-data is not assessed.
- Decision 5, the pay link sent to a phone customer: how the link is signed, how long it lives, and whether it is single-use are not stated. This is the order-by-link path A1 must check by token.
- Decision 9: guest matching "only after the email is confirmed" is right. How a confirmation is rate-limited and how it avoids becoming a mail-sending relay to a typed address is not stated (a visitor-typed address is the area SM1459's entry covers, `docs/SECURITY.md:6940`; the new route is not named there).
- SM1514 does not say which CSRF token (visitor-bound or session-bound) the basket call checks, or its per-visitor caps.
- Decision 8: an oversold order "is still confirmed". That is a business ruling, not a control, but it lets an attacker reserve stock with paid orders. Not assessed.

## F6.6 - Stripe's particulars are unproved and the container may refuse live mode (WARN, not checked)

Evidence: `SM1158` R4 detail: header format, event names, tolerance and key prefixes "are from Stripe's published API and were not re-checked"; the plan makes the proof an exit condition ("Stripe proved on edge with test keys after S6"). Signature check is sound in code: `extensions/payments/lib/Lazysite/Payments/Stripe.pm:313` compares every `v1` with `const_eq`, `:305` bounds the tolerance, `:49` pins the redirect host.

Live mode is refused unless `$ENV{HTTPS}` is set (`extensions/payments/lib/Lazysite/Payments/Config.pm:149`). The container's front is nginx on plain HTTP behind the operator's TLS (SM1361, ruling 208). I found no code mapping `X-Forwarded-Proto` to `HTTPS` (`grep` over `lazysite-processor.pl`, `lib`, `installers`, `tools`: no hit; `installers/docker/front.conf.example:27` only sets the header). A shop in the container may therefore be refused in live mode (fails closed) or an operator will set `HTTPS` by hand. Not checked on a running container; needs a deployment. SM1516 does not list live-mode behind the front as a case.

## F6.7 - SM1353's simple manager and SM1358's service worker carry new trust surfaces with open questions (WARN)

Evidence: `SM1353`: "an interface hides tasks; it never widens access" is the right rule, with an open question whether an interface may be "an app's own code". If yes, that is code running in a signed-in origin. `SM1358`: a service worker "keeps that site's own switchable rows" and queues offline writes; "the device cache is cleared on sign-out and when the account loses access". Neither says how the cache is cleared for a device that is offline when access is revoked. A "dedicated device ... kept signed in" is a long-lived credential on a bar tablet; the filing says it is "listed and revocable". Lifetime, binding and theft behaviour are unstated. The offline queue replays writes later: the replay must be checked as the account at replay time, not at queue time. The filing does not say so. No register entries exist for either (neither is built).

## F6.8 - SM1361's remaining items and SM1525 widen operator surfaces (WARN, note)

- SM1361 shared catalogue (not built): layouts are code-adjacent. The filing says an instance "writes copies only where it changes one". With a shared uid (F6.2), a copy written by one site must not be a path another site's catalogue read follows. The ADR-0009 style check for layouts is not mentioned.
- SM1525 R2: `site-backup-download` in the cookie manager. The package "carries accounts and secrets" (`SM1525` deliberate absences; `lazysite-cli.pl` around line 164). R2 is ruled (312) with SM263 keeping it off token clients. The filing does not say what re-authentication or capability stands before a download, only "the capability its action already requires" (R11). A cookie session that can fetch every account hash and secret deserves a recent-authentication step. R1 (remaps) affects redirects: a remap that points a host at another is an open-redirect surface; "operator only" is the control.

## F6.9 - Not measured in this review

- `lazysite-compliance.pl --check --channel stable` was not run: the file is under `tools/` or elsewhere, not at the worktree root (my first call failed with "No such file"). I did not search further; the gate's own run is cited by the brief as passing at 0.17.8.
- The SBOM strict gate: I ran `perl tools/manifest-to-sbom.pl --strict` from the worktree; rc 0, 518 components. **It wrote an ignored file, `sbom.json`, into the worktree. I removed it** and `git status --short --ignored` is clean again. Reviewers should know the tool writes there.
- No deployed host was measured. SM283's proxy remedy on the deployed hosts (prior F6.4) needs a deployment: not checked.
- The per-entry confirmation state of all 103 register entries from November: I read the twelve newest (2026-11-28 and 29), all "confirmed by the release manager" with a ruling. Older entries not read one by one.

# Prior findings re-checked

0.10.9 review:

| Ref | Prior | Now | Evidence |
|---|---|---|---|
| F6.1 content served after a crashed protect call | closed | still closed | Not re-tested; regression test named then; suite passed 29 Nov (1942 files, 33,988 tests) |
| F6.2 significant-change register current | closed, gated | **closed** | Newest entries 2026-11-29 (`docs/SECURITY.md:8024`), each with a ruling number; 0.17.3 entries confirmed by ruling 277/279 (`:6772`, `:6872`). `findings.json` verify line `grep -q '^### 2026' docs/SECURITY.md` holds. Caveat: 39 headings still say `(PENDING)` though their bodies say confirmed (`grep -c "(PENDING)" docs/SECURITY.md` = 39); the label is stale, not the confirmation |
| F6.3 threat model current | closed | **closed** | `docs/architecture/security.md:1596-1610` carries the shared-engine boundary, ruling 210 included |
| F6.4 SM283 remedy not deployed (WARN, measured on host) | open | **open, not re-measured** | Remedy still a template assignment: `UPGRADE.md:1630-1650` ("is likewise not delivered"). Needs a deployed host to re-measure. The shared container does not use Hestia's proxy template, so the many-sites project does not depend on it; Hestia-hosted sites do |
| F6.5 SBOM gate runs from the tag | closed | **closed** | `perl tools/manifest-to-sbom.pl --strict`, rc 0, 518 components, from this worktree |
| F6.6 pentest waiver, expiry closer | WARN | **worse: expiry in 31 days, now F6.1** | ADR 0007:56 |

0.13.1 daemon review:

| Ref | Now | Evidence |
|---|---|---|
| F6.1 no root, no `system` | still holds | Not re-run; privilege drop and gate in `tools/lazysited.pl` unchanged in my read of the register (`docs/SECURITY.md:64`) |
| F6.2 no shell, no string-loaded code | still holds | Not re-audited; the new job (`payments-handoff`) is unbuilt |
| F6.3 nothing new leaves the host | **no longer applies for payments** | The payments extension adds an egress to Stripe (`extensions/payments/lib/Lazysite/Payments/Stripe.pm:49`) and a daemon job (S6) will add a second path. Both are gated by `Lazysite::Egress` in the design |
| F6.4 restart loop unbounded | **fixed** | Exponential backoff: `lib/Lazysite/Daemon/Supervisor.pm:810`, `:838`, `:930` |
| F6.5 `daemon_job_user` delegation | **recorded** | `docs/SECURITY.md:64`, `:1070`, `:4403` |
| F6.6 sandbox directives | still holds | Not re-read |

# Gaps for the shop

SM1480, SM1158 S5-S7, SM1512-SM1516, SM1530. Each item would fail this dimension if it shipped as filed.

1. No register entry or threat model for the basket door and the pay link (F6.5). Each new public write door needs one under ADR 0007 before the cut.
2. A1 and A2 do not exist (F6.4). The "pays only their own order, for Odoo's amount" guarantee is a contract with another team.
3. The checkout can be denied by one script (F6.3). No site-wide start cap built; no address limiter in front.
4. Personal data in the basket before a quotation: retention, erasure and the privacy notice are unwritten (F6.5).
5. The pentest must cover the payments door before live keys (F6.1). The scope text names it already; no engagement exists.
6. Stripe is "from knowledge" until proved with test keys (F6.6). Add live-mode-behind-the-front to SM1516's cases.
7. SM1516 is a performance test. It has no abuse cases: a forged-webhook flood, a cookie-discarding start loop, a basket spam. Add three.
8. SM1530 (a pool that does not stop) is a security matter for a shop too: a pool that cannot stop cannot be rotated to change a key. It is filed as reliability only. Note it.
9. Secrets are files the web user can read (register, SM1158). Acceptable on a dedicated host, not on a shared uid (F6.2).

# Gaps for many small sites

SM1350, SM1361, SM1477, SM1353, SM1358, SM1525.

1. One Unix user for every site (F6.2). The accepted residual risk was written for a container of one operator's sites. Thousands of owner-run sites make it a different risk. No isolation mechanism is filed. Unscheduled.
2. SM1477 has no isolation test (F6.2). Its "must keep true" line asserts separation without a mechanism.
3. SM1358's offline cache and queue have open revocation and replay questions (F6.7).
4. SM1353's "app's own code" question decides whether a new code-in-origin surface exists (F6.7).
5. SM1525 R2 puts a whole-site secrets package behind a cookie session without a stated re-authentication step (F6.8).
6. The shared layout catalogue (SM1361) has no stated check that a site copy cannot be read by another site (F6.8).
7. Scale run: SM1361's measurements record memory and inodes only. No fleet check of the security posture (store modes, `lazysite check` at 160 sites) was reported. Add `lazysite check` to the run.
8. The many-sites path has no external review of the OIDC grant mapping and passkeys until the engagement, which is unscheduled (F6.1).

# Projection for 0.18.0

**Projected REFUSE if the plan is carried out as written. WARN is reachable by the items below.** Each has an owner and a trigger, or is unscheduled.

| Item | Owner | Trigger | State |
|---|---|---|---|
| Third-party pentest report, or a fresh ADR renewing the waiver (F6.1) | The operator (named in ADR 0007) | Before 2026-12-31, and before 0.18.0-rc | **Unscheduled** |
| Pentest scope adds the payments door, the basket door and the shared-uid container | Release manager, with the operator | When the engagement is booked | Payments named in the register; basket and container **unscheduled** |
| Register entries for SM1158 S5-S7, SM1480, SM1514, SM1515 | Developer agent writing each; release manager confirming | At each build's walk (0.17.11, 0.17.12), as for every release | Scheduled by the existing practice, not by the plan |
| A site-wide start cap and an address limiter for the payments door (F6.3) | Developer agent; release manager to rule on the limiter's home | Before SM1158 S5 ships (0.17.11) | **Unscheduled** |
| A1 and A2 with a mismatch test (F6.4) | OOM agent | Plan: needed by 0.17.11 | Filed 2026-10-17, not started per the plan |
| Basket and pay-link security design; retention for pre-quotation contact data (F6.5) | Release manager rules; developer agent writes | Before SM1480 is built (0.17.11) | **Unscheduled** |
| Per-site Unix users, or a ruled acceptance of the shared uid for owner-run sites (F6.2) | Release manager | Before SM1477 is built (0.17.11) | **Unscheduled** |
| Stripe proved on edge with test keys; live mode behind the container's front (F6.6) | Developer agent | After S6, 0.17.12 (plan) | Scheduled for test keys; the front case **unscheduled** |
| SM1358 and SM1353 revocation, replay and code-in-origin rulings (F6.7) | Release manager | Before 0.17.12 | **Unscheduled** |
| Gate 4 (an eight-dimension review of the candidate) | Release manager | Plan: "proposed, not yet ruled" | Unruled |
| SM283 remedy on deployed Hestia hosts (prior F6.4) | Sites agent, via the sites inbox | Not stated | **Unscheduled** |

If the pentest is booked or renewed and the shared-uid question is ruled, the projection is WARN: the code controls that exist are consistent and the register is current. If the pentest is not, the stable channel's own check reads ADR 0007 and should refuse.
