---
title: "Dimension 7 - Documentation - lazysite toward 0.18.0"
subtitle: "The engine at main 7c5923f24 (0.17.8), and the shop and many-small-sites projects as filed"
brand: plain
standard-margins: true
---

- Audited artefact: main `7c5923f24` (VERSION 0.17.8), clean detached worktree `tmp/wt-review-0180`; the plan `docs/plans/2026-11-30-the-path-to-0.18-stable.md` on `claude/n914-plan-0180`; the filings under `docs/feature-requests/`
- Date: 2026-11-30
- Regime: Commercial
- Prior verdict: WARN (0.10.9, 2026-08-14); WARN (the daemon, pre-0.13.1, 2026-09-05)

# Verdict

**WARN, engine now.** Projected **WARN at 0.18.0** if the plan is carried out as written.

The documents a mechanism defends are current. The compliance report for the stable channel reads 5 ok, 3 warnings, 0 blocking (`bash tmp/review-0180/d7-compliance.sh`, run 2026-11-30). `docs/FEATURES.md:2143` runs to **0.17.8**. The daemon's documentation gaps from the 0.13.1 review are closed.

The gaps are in what the shop and the many-small-sites projects add. The payments extension shipped in 0.17.3 and has no operator page, no sysop page and no manager-guide entry. The plan and the filings schedule one documentation deliverable (SM1158 S7), and it is the last slice. Nothing in the plan owns documentation. The projection to PASS depends on items that are all "unscheduled".

No deployed service was measured. Where a finding needs one, it says so.

# Findings

## F7.1 - The payments extension has no operator or sysop documentation (WARN)

The extension ships in 0.17.3, off by default. Its description is in `docs/FEATURES.md:1029-1067` and its security entries are in `docs/SECURITY.md`. Nothing else describes it.

A count of "payments" and "stripe" across the documents that tell a person what to do gives zero:

- `docs/OPERATOR.md`: 0
- `docs/USER.md`: 0
- `docs/DEVELOPER.md`: 0
- `docs/IMPLEMENTOR.md`: 0
- `docs/manager-ui-guide/*`: 0 in every chapter
- `starter/lazysite/templates/docs/*`: no Stripe page (`grep -rli stripe starter` returns nothing)

What an operator must do and cannot learn from the product's own documents:

- Route the signed webhook door `lazysite-pay.pl` through the web server. `docs/reference/webserver-wiring.md` names no pay endpoint. Only `installers/hestia/install-hestia.sh` mentions it.
- Set the four secrets. The only description is the control-API table (`docs/reference/control-api-actions.md:223-225`) and FEATURES.
- Register the Stripe webhook and choose its events. This is planned for S7 only (`SM1158:479-481`).

SM1525 confirms there is no manager screen for the payments actions and "no UI ruling" (`SM1525:35`).

## F7.2 - The one "payment" page in the docs is about x402, not cards (WARN)

`starter/lazysite/templates/docs/payment.md` is "Payment: the full guide" and describes the x402 on-chain protocol. The docs index lists it as "Payment - The x402 payment flow" (`starter/lazysite/templates/docs/index.md:97-98`). The shop's S7 page is named `starter/docs/payments.md` (`SM1158:479`, `:506`).

Two defects:

- The path is wrong. The shipped docs live under `starter/lazysite/templates/docs/`. A build that follows the filing creates a file nobody serves.
- The names are one letter apart and the subjects differ. A sysop who wants card payments will open `/docs/payment` and find a crypto protocol.

The filing needs a decided name and a rename or cross-link of the x402 page before S7.

## F7.3 - Sizing for many sites is in a filing, not in a manual (WARN)

The only measurements of what a site costs are in `SM1361` (the scale run) and `SM1477`: 42.8 MB, 5 processes and 251 inodes an idle site; 5.2 s a site to restart; 827 s with later sites answering 503 at 160 sites.

The documents an operator reads do not carry them. `installers/docker/README.md` and `docs/IMPLEMENTOR.md:73-105` describe the container and say "Sites are added and removed without a restart". Neither says how many sites a host holds, nor that a restart takes minutes with sites refused in turn. A grep for "160 sites", "43 MB", "capacity" and "how many sites" over the README, IMPLEMENTOR, OPERATOR and RELIABILITY finds no capacity statement. `docs/RELIABILITY.md` has no per-site figure.

SM1477 then changes the start model (a site starts on its first request). The README's "A site is provisioned at its first start" and the 503 text in IMPLEMENTOR would both be wrong the day it ships, and no filing lists them.

## F7.4 - Eleven filings in the plan, one documentation deliverable (WARN)

A search of SM1480, SM1512 to SM1516, SM1530, SM1477, SM1353, SM1358, SM1525 and SM1350 for documentation, guide, OPERATOR, FEATURES, `starter/`, ADR or README finds one deliverable: SM1158 S7 (`SM1158:479`, `:506`). The one in SM1353 is the interface contract, not a user document.

Consequences:

- SM1512 adds a relay cap, a 503 with `Retry-After`, and `CPUQuota`, `MemoryMax` and `Nice=` in the pool unit (`SM1512` R1, R2). These are operator settings. `docs/OPERATOR.md:274-351` is where the pool is documented, and nothing says it changes.
- SM1530 changes how a pool stops. OPERATOR.md:300-304 tells an operator to `systemctl restart lazysite@<domain>`.
- SM1513 adds a cache with a purge and a refresh job. Operators and shop owners need to know the staleness they accept.
- SM1525 adds screens. The manager guide is menu-complete by lint (`t/lint/32-manager-guide-covers-the-nav.t:1-12`), so a new menu item fails the lint until a chapter exists. That part is defended. The tutorial the guide says is owed for each item (`docs/manager-ui-guide/00-how-to-use-this-guide.md`, "if an item is in this guide, a tutorial is owed") is not.

## F7.5 - The simple manager has no documentation plan, and its guide lint reads one nav (WARN, projection)

SM1353 lets several manager interfaces exist, chosen by group. The audience is "owners who are not technical" (`SM1350:8-20`).

- The manager guide is for a reviewer, an agent and a tutorial writer (`00-how-to-use-this-guide.md`). `docs/USER.md:3-5` is for "an operator or author". No document is written for a shop or café owner.
- `t/lint/32-manager-guide-covers-the-nav.t:25-31` reads the nav out of one file, `starter/lazysite/manager/layout.tt`. A second interface has its own nav and would not be covered. The filing asks for a lint against the API (`SM1353:22`), not against the guide.
- SM1358 (the installed app, offline queue, conflict choice, a kept-signed-in tablet) has user-visible behaviour an owner must be told: what "waiting" means, what a conflict screen asks. It has no documentation line.

## F7.6 - The evidence behind the performance filings is an untracked file (WARN)

SM1512, SM1513, SM1514, SM1515 and SM1516 cite `tmp/n876-performance.md` for their measurements. SM1525 cites `tmp/ui-audit-2026-11-29.md`. `git ls-files tmp` on the worktree returns nothing: neither is in the repository.

`docs/PATH-TO-STABLE.md:93-100` says a specification belongs in "a committed file: the relevant filing". A measurement the budgets rest on is the same case. SM1516 will be accepted or failed against budgets whose "today" column comes from a file a clean checkout does not have. The numbers are quoted in each filing, so nothing is lost today. The source and the method are.

## F7.7 - Decisions taken are not written back to the filings (WARN, low)

- The plan says the basket is an Odoo **18.2** quotation (ruling 323). `SM1480:16` and `:65` say "Odoo 18". No product document names the supported Odoo series: a search of FEATURES, OPERATOR, `host-dependencies.md` and `starter/.../odoo.md` for "Odoo 15" to "Odoo 19" finds nothing. The plan also records that OOM's log shows a shop pack for Odoo 16.
- The plan's SM1513 table (10 min, 120 s, 60 s) differs from the filing's (5-15 min, 60-300 s, 30-60 s; `SM1513:30-40`). The filing says the ruling "is written into SM1480" (`SM1513:48`). SM1480 holds no table. Until it does, two tables exist and neither is the rule.

## F7.8 - The developer guide and the man pages lag the new components (WARN, low)

- `docs/DEVELOPER.md` "architecture in one screen" (`:31`, `:45-57`) lists the runtime, and has no entry for `lazysite-pay.pl`, `extensions/payments`, the provider seam, `tools/lazysite-site-create.pl` or `tools/lazysite-site-move.pl` (a search of DEVELOPER.md for payments, stripe and site-create finds none).
- `tools/gen-manpages.pl:20-27` renders seven pages. `lazysite-sites`, `lazysite-pool`, `lazysited`, `lazysite-site` and `lazysite-pay` have none, and `lazysite-sites` is the operator's command for the whole many-sites project. Its reference is `installers/docker/README.md:43-60`. That is good and is a README, not a man page, and it is only in the tarball's installer folder.

## F7.9 - No ADR since 0010 (WARN, carried and widened)

The newest ADR is 0010 (20 August 2026, `git log -1 -- docs/adr/0010-...`). Since then the project decided, in filings and rulings but not in ADRs:

- the daemon (SM666: five decisions);
- the pool as the default on Hestia (n881);
- the shared read-only engine (rulings 200-210, 218, 220);
- the payments provider seam (R1-R5);
- the basket-is-a-quotation shape (rulings 286, 287).

The decision register `docs/decision-register.md` exists. This review has not checked how much of the above it holds. The daemon ADR was recommended on 2026-09-05 and is still absent. ADR 0001 is unchanged since its commit `90a2466e8`; its title still reads "one recorded local copy".

## F7.10 - PATH-TO-STABLE.md carries a stale measurement the plan sends the reader to (WARN, low)

`docs/PATH-TO-STABLE.md:28-30` says the stable check reports "4 ok, 3 warnings, 3 blocking", measured 2026-08-15. Today it reports 5 ok, 3 warnings, 0 blocking. The plan's gate 3 sends the reader to this document ("see PATH-TO-STABLE.md"). The document should say the figure is dated, or drop it.

## F7.11 - What holds (PASS)

- `docs/FEATURES.md` is current to 0.17.8 and `lazysite-compliance.pl` gates it.
- The obligations register and technical file are reviewed at 0.17.8 (compliance report). `docs/compliance/TECHNICAL-FILE.md:31-32` is patch-walked to 0.17.8.
- The significant-change register carries SM1158, SM1361 and the pool (`docs/SECURITY.md:5778`, `:7109`, and the register's SM1158 entries).
- The shared-container CLI is documented command by command: `installers/docker/README.md:43-60` (the verbs), `:76-111` (create from a brief), `:115-147` (export, move, import).
- The daemon is documented for the operator, developer and security audiences (see the re-check below).
- The manager guide, the access model and the capability map are defended by lints (`t/lint/32`, `t/lint/36`) and generators.

# Prior findings re-checked

```datatable
columns: Prior finding | Status | Evidence
widths: 4.4cm | 2.6cm | X
bold: 1
tone: medium
text: 2,3
---
0.10.9 F7.1 FEATURES.md timeline | Fixed, holds | `FEATURES.md:2143` is **0.17.8**; compliance report "FEATURES.md current"
0.10.9 F7.2 POLICY.md cites the 2026-07-01 review | Fixed in substance; residue | `POLICY.md:34` now names the 0.10.9 review, which is still the last full review (`TECHNICAL-FILE.md:76`). `:64` still points at `2026-07-01-eight-dimension/90-prelaunch-operational-holds.md` for the ownership model; the file exists. The row does not mention the 0.13.1 daemon review
0.10.9 F7.3 ADR 0001 describes an arrangement it no longer has | Open | The ADR's last commit is `90a2466e8` (July 2026). Text unchanged; not re-measured against the render path's current copies
0.10.9 F7.4 llms.txt subdirectory | Closed in the repo; deployed not checked | The guard lint exists as `t/lint/46-registry-defaults-hold-recursively.t`. Needs a deployed `llms.txt` to confirm
0.10.9 F7.5, F7.6 compliance set; mechanical defences | Hold | Compliance report 5 ok; `t/lint/41`, `44`, `36` exist
Daemon F7.1 OPERATOR.md has no daemon unit | Fixed | `OPERATOR.md:370-427` ("The persistent runtime (lazysited)": unit, conf, `--status`, `daemon_job_user`)
Daemon F7.2 SECURITY.md has no entry | Fixed | `SECURITY.md:64`, `:1025-1050` (the closed job set, `daemon_job_user`, the review)
Daemon F7.3 performance.md sentence false | Fixed | `architecture/performance.md:24-27` now says the request path has no daemon and names the two optional processes
Daemon F7.4 DEVELOPER.md does not know the runtime | Fixed | `DEVELOPER.md:31`, `:45-57` (closed set, `needs`, body contract, the record)
Daemon F7.5 no ADR for the runtime | Open | `docs/adr/` ends at 0010 (see F7.9)
Daemon rec 5, a sysop page | Partly met | "daemon" appears in ten starter docs (for example `data-tables.md`, `odoo.md`); no page of its own. Not judged further
```

# Gaps for the shop

SM1480, SM1158, SM1512 to SM1516, SM1530. Items that would fail this dimension if the shop shipped as filed:

- **A payments operator guide.** Webhook routing, the four secrets, the restricted key, test mode before live, the two Odoo bindings, what a refused paid order looks like. Only S7 plans it, last (`SM1158:506`), and S5 to S7 wait on OOM's A1 and A2. If A1 and A2 slip, S7 slips, and 0.17.11 ships a shop with no guide. F7.1.
- **A name for the page.** `payments.md` beside the x402 `payment.md`, at a wrong path. F7.2.
- **A shop owner's guide.** The Payments page (S7) is a manager screen. SM1525 keeps payments off MCP and has no manager ruling. The guide lint will demand a chapter for the page; no tutorial is planned. F7.4.
- **The catalogue freshness rule in words the owner can read.** SM1513's cache means a price changed in Odoo may show old for 60 to 300 s. A shop owner needs one sentence saying so. Not in any filing.
- **The supported Odoo series.** The plan and SM1480 disagree (18.2 and 18). No product document names a series. F7.7.
- **Operational documents for the unit changes.** SM1512's limits and SM1530's stop behaviour change `docs/OPERATOR.md:274-351`. F7.4.
- **The compliance records.** S5 to S7 add an outward door (the webhook) and a processing of payment data. The register, the STRIDE rows and the technical file have to be walked at each cut; the plan names no owner for that. The compliance report will block the stable cut on a stale register, so this one is mechanically caught late, not missed.
- **The load test's method.** SM1516 needs its source (`tmp/n876-performance.md`) committed. F7.6.

# Gaps for many small sites

SM1350, SM1361 (rest), SM1477, SM1353, SM1358 and SM1525:

- **Sizing.** What a host holds and how long a restart takes is in a filing only. F7.3. With SM1477 built, the start text changes.
- **The owner's documentation.** None exists, none is filed. The simple manager (SM1353) and the app (SM1358) are used by people the project's own documents do not address. F7.5.
- **The guide lint on a second interface.** F7.5.
- **The service team's documentation.** SM1350 says one team works across every site. The operations, covering how it signs in across instances (SM1351), upgrades one site at a time, and moves a site, is documented per command in the README, with no "run a fleet of small sites" document. This review has not checked whether the shipped identity-provider page (`behind-an-identity-provider.md`) covers the service team's case. Not checked.
- **A market's app is outside the engine.** SM1350's principle puts market-specific layouts and wizards in an app. The practice documents (`docs/practice/app-practice.md`) are the place for it. Not checked against the filing.
- **SM1361 paging and the shared catalogue.** The README describes a catalogue mount and a copy on use (`README.md:106-111`). When the shared catalogue ships, that text changes. No filing lists it.
- **The evidence file for SM1525** (`tmp/ui-audit-2026-11-29.md`) is untracked. F7.6.

# Projection for 0.18.0

If the plan is carried out as written, the projected verdict is **WARN**. The mechanical set will hold. The compliance check and the FEATURES gate will stay green because each release already carries them. The WARN items are what the plan adds and does not document.

```datatable
columns: Item the projection depends on | Owner | Trigger
widths: 7cm | 3.4cm | X
bold: 1
tone: medium
text: 2,3
---
Payments operator guide, correctly named and placed (F7.1, F7.2) | Unscheduled | Would need to land with SM1158 S5; the filing has it in S7 (0.17.11)
Page name decided; the x402 page renamed or cross-linked (F7.2) | Unscheduled | Before S7
Sizing figures in IMPLEMENTOR and the Docker README (F7.3) | Unscheduled | At SM1477 (0.17.11); the README text changes there
Documentation line in each filing (F7.4) | Unscheduled | Before each filing is built
Owner's guide for the simple manager and app (F7.5) | Unscheduled | With SM1353 and SM1358 (0.17.12)
Guide lint reads every interface's nav (F7.5) | Unscheduled | With SM1353
n876 and the UI audit committed as evidence (F7.6) | Unscheduled | Before SM1516 is built
SM1480 updated to 18.2; SM1513's ruled table written into SM1480; supported Odoo series named in a product document (F7.7) | Release manager (SM1513's table is theirs, plan "Blocks from outside") | SM1513 ruling; needed by 0.17.12
DEVELOPER.md entries; man pages for the operator commands (F7.8) | Unscheduled | -
Daemon ADR; a shop and a shared-engine ADR; ADR 0001 rewritten (F7.9) | Unscheduled | Recommended since 2026-09-05
PATH-TO-STABLE.md figure dated or dropped (F7.10) | Unscheduled | Before gate 3 is run
```

PASS is reachable at 0.18.0. It needs the first six rows scheduled into the release table, with the payments guide moved out of the last slice and into the one that opens the shop to a customer. The plan's gate 4, an eight-dimension review of the candidate, is proposed and not ruled. This dimension's PASS depends on it being ruled, because it is the only step in the plan that would read the documents as a user would. A projection that counts the review as done before it is ruled repeats the 2026-08-14 miss.

REFUSE is not projected. A missing payments guide is a WARN here because the extension is off by default and the engine's own gates stay green. It would be a REFUSE if 0.18.0 shipped as "a stable a shop can be delivered on" with S5 to S7 live and no operator page: that is the plan's own stated target (ruling 322).

# Not checked

- Any deployed service, including a live `llms.txt` and the deployed docs site.
- The decision register's content (`docs/decision-register.md`) against F7.9.
- Whether ADR 0001's description matches the render path's current copies.
- The content of the other seven dimension reviews of this round.
- Whether `docs/INDEX.md` lists every file in the tree (the generator exists: `tools/gen-doc-index.pl`).
