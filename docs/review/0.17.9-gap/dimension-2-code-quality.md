---
title: "Dimension 2 - Code quality - lazysite toward 0.18.0"
subtitle: "The engine at main 7c5923f24, and the shop and many-small-sites projects as filed"
brand: plain
standard-margins: true
---

- Audited artefact: `main` at `7c5923f24`, clean detached worktree `tmp/wt-review-0180`; plan `docs/plans/2026-11-30-the-path-to-0.18-stable.md` on `claude/n914-plan-0180`
- Date: 2026-11-30
- Regime: Commercial
- Prior verdict: PASS (2026-08-14, 0.10.9); the daemon-only review of 2026-09-05 (0.13.1-daemon) was PASS with two WARN items

# Verdict

**WARN**, engine now.

The gated core is clean and the lint suite has grown from 45 to 227 files. Two things stop a PASS. The
extension libraries, which hold the shop's payment code and the Odoo daemon services, sit outside every
quality gate and already carry perlcritic violations. And the two duplication findings from the daemon
review are still open, now with more copies.

Projected for 0.18.0 if the plan is carried out as written: **WARN**, and **REFUSE** only if the shop
ships its new code inside `extensions/*/lib` with the gate glob unchanged. Details are in the last section.

# Findings

## F2.1 - The gated core is clean at severity 3 (PASS)

Command, run in the worktree at `7c5923f24` (script `tmp/review-0180/d2-critic.sh`):

```
perlcritic --profile .perlcriticrc --severity 3 --quiet lazysite-*.pl lazysite-processor/*.pm lib tools extensions
```

Output: five violations, all under `extensions/*/lib/` (F2.2). None under `lib/`, `tools/`,
`lazysite-*.pl`, `lazysite-processor/` or `extensions/*.pl`. This agrees with the release gate: the 0.17.8
gate passed, and the n908 full suite passed on 29 November 2026 (1942 files, 33,988 tests), which
includes `t/lint/02-perlcritic.t`, `t/lint/05-perlcritic-security.t` and `t/lint/04-compile.t`.
The security-theme run over `extensions/payments` and `lazysite-pay.pl` at severity 1 printed nothing
(`tmp/review-0180/d2-ext.sh`).

Not measured: the default-profile violation count (the run was stopped as too slow on the loaded host),
and the whole-tree perltidy count. The tidy gate is changed-code-only by design.

## F2.2 - The extension libraries are outside every quality gate (WARN, medium)

The three lint files that sweep production code use one glob
(`t/lint/02-perlcritic.t:20`, `t/lint/04-compile.t:14`, `t/lint/05-perlcritic-security.t:19`):

```
*.pl  tools/*.pl  extensions/*.pl  lib/Lazysite/*.pm  lib/Lazysite/*/*.pm  lazysite-processor/*.pm
```

`tools/tidy-check.pl:38` has the same shape. `extensions/*/lib/**` matches none of it. That tree is
26 modules and 9,461 lines (`find extensions -name '*.pm'`). It holds `extensions/payments/lib` (the
Stripe client, the payment record, config, keys: the shop's money path) and `extensions/odoo/lib` (the
oomd and Odoo-endpoint daemon services, the Odoo binding).

Running the project profile over it gives five violations:

```
extensions/odoo/lib/Lazysite/Daemon/Service/Oomd.pm: Private subroutine/method used at line 73 (Lazysite::Odoo::_extension_enabled)
extensions/odoo/lib/Lazysite/Daemon/Service/Oomd.pm: Return value of "open" ignored at lines 128, 130
extensions/odoo/lib/Lazysite/Daemon/Service/OdooEndpoint.pm: Return value of "open" ignored at line 116
extensions/payments/lib/Lazysite/Payments/Record.pm: "$flags" is declared but not used at line 333
```

The `open` calls are `open STDOUT, '>&', $w` and `open STDERR, '>', $err` in a forked child. They are
low risk but they are exactly what the policy exists for. A whole-file perltidy diff shows 10 of the 26
extension modules untidy (all four payments modules except Provider and Keys); the tidy gate would not
catch them even for new lines, because it does not look at this path.

Only some lint files read these modules by name (`t/lint/670`, `t/lint/321`, `t/lint/335`). None checks
style, criticism or compile. This is a gate gap, not yet a defect in the shipped behaviour.

Fix: add `extensions/*/lib/Lazysite/**/*.pm` (use a recursive find) to the four globs; fix the five
violations. Cost: small.

## F2.3 - Duplicated helpers have multiplied since the daemon review (WARN, medium; carried)

Atomic JSON write (temp file, checked close, rename). The daemon review (F2.3) asked for
`Lazysite::Util::write_json_atomic`. Its own `verify` is
`grep -q 'sub write_json_atomic' lib/Lazysite/Util.pm`; it fails. Private copies now at:

- `lib/Lazysite/Auth/Settings.pm:857` (`_write_json_atomic`)
- `extensions/stats.pl:1683` (`_write_json_atomic`)
- `lib/Lazysite/Manager/Sessions.pm:125` (`_write_revoked`)
- `lib/Lazysite/Daemon/Service/Scheduler.pm:332` (`_write_runs`)

`key: value` configuration readers. The daemon review counted four. A search for `sub .*conf` finds at
least eight independent readers: `Daemon/Supervisor.pm:1141` (`conf_value`), `Notify.pm:1017`
(`_conf_value`), `Lang.pm:43` (`_parse_conf`), `Util.pm:177` (`conf_text_value`),
`lazysite-auth.pl:1735` (`read_conf_key`), `lazysite-dav.pl:2529` (`read_conf`), `extensions/stats.pl:924`
(`read_conf`), `extensions/odoo/lib/Lazysite/Odoo.pm:143` (`read_conf`), and
`tools/lazysite-users.pl:3541` (`read_conf_value`). Some are justified (the processor render path is
module-free, `t/lint/215`). The rest are not.

HTTP client construction. `LWP::UserAgent->new` appears at eight sites: `WebPush.pm:117`,
`Manager/Connectors.pm:826`, `Fetch.pm:45`, `Manager/Layouts.pm:82,141,764` (three copies in one file),
`Ext/OIDC.pm:286` and `Payments/Stripe.pm:270`. Each sets its own timeout, agent string, redirect limit
and size cap. The shop adds a ninth if SM1515 is built as filed (F2.8).

Fix: file one SM for `write_json_atomic` plus a shared `Lazysite::Util` conf reader, and one for a shared
bounded HTTP client. The shop's SM1515 is the natural first user of the second.

## F2.4 - `lazysited.pl` still parses its arguments by hand (WARN, low; carried)

`tools/lazysited.pl:38-42`: an index loop over `@ARGV`. `grep -c Getopt tools/lazysited.pl` prints 0.
Unchanged from the daemon review (F2.4).

## F2.5 - Very long subroutines (WARN, low, noted)

A line count of top-level subs (`tmp/review-0180/d2-subs.pl`): 2,582 subs, 106 over 100 lines, 23 over
200 lines. The largest:

```
842  lazysite-processor.pl:1172 main
572  lib/Lazysite/Manager/Files.pm:3027 action_acl_set
399  lazysite-data.pl:108 main
344  lib/Lazysite/Manager/Backups.pm:594 action_backup_create
327  lib/Lazysite/Manager/Config.pm:279 action_config_set
```

The profile disables `ProhibitExcessComplexity`, with a documented reason for the two dispatchers
(`.perlcriticrc`, `docs/architecture/code-quality.md`). It does not give a reason for `action_acl_set`,
`action_backup_create` or `package_create`. The processor's `main` at 842 lines is the render path the
shop's cached pages ride on, and every SM1512-SM1515 change touches near it. No finding is charged; this
is the place a hot-path edit is most likely to go wrong.

## F2.6 - The lint suite is the main quality control, and it grew in the right direction (PASS)

`ls t/lint/*.t | wc -l` prints 227 (45 at 0.10.9). The parity family is intact: `t/lint/15`, `17`, `18`,
`19`, `22`, `23`, `30`, `35`, `42` each drive two copies and compare. `t/lint/215` keeps the processor's
21 parts module-free (15,124 lines in `lazysite-processor/`, plus 2,409 in the script). `t/lint/670` fences
every Stripe wire name inside the provider module. Evidence that the gate runs them: n908 full suite, 29
November 2026.

## F2.7 - The architecture note has gone stale (WARN, low)

`docs/architecture/code-quality.md` says "`lib/Lazysite/**` ... (19 modules)". `find lib -name '*.pm' | wc
-l` prints 109. It also lists `extensions/payment-demo.pl` but not the payments, odoo, oidc, data, daemon
or pandoc extensions. The profile table is current. The standing item from the 0.10.9 review, "each new
module-free copy needs its own parity lint", is not restated.

## F2.8 - Payments code reads as the house writes it, with one structural cost (PASS, noted)

`extensions/payments/lib/Lazysite/Payments/` is 1,362 lines in six modules, with a provider seam
(`Provider.pm`), the gate (`Lazysite::Egress::may_invoke`, `Stripe.pm:227`) and an injected transport.
`Stripe.pm:266-270` builds the `LWP::UserAgent` per call, as SM1515 says. Nothing here is a defect. It
is the cost SM1515 R1 would have to remove.

# Prior findings re-checked

```datatable
columns: Prior finding | Status | Evidence
widths: 5cm | 2.6cm | X
bold: 1
tone: medium
text: 3
---
0.10.9 F2.1 perlcritic severity 3 clean | Fixed, holds for the gated set | F2.1 above; five violations only in the ungated extension libs (F2.2)
0.10.9 F2.2 lint suite grew, derived-type lints | Holds | 227 files (was 45); F2.6
0.10.9 F2.3 render path grows; each copy needs a parity lint | Open, standing | `lazysite-processor.pl` 2,409 lines plus 21 parts; `t/lint/215`, `t/lint/42` hold; processor `main` 842 lines (F2.5)
0.10.9 F2.4 comments carry cause | Not checked in this review | No sample taken
0.13.1-daemon F2.1 mechanical gates clean on 8 daemon files | Holds for the files the gate covers | F2.1; the two daemon-service modules under `extensions/odoo/lib` are not in the gate and have 4 violations (F2.2)
0.13.1-daemon F2.2 idiom and structure | Not re-checked file by file | `Supervisor.pm` is now 1,155 lines; not read
0.13.1-daemon F2.3 shared atomic JSON writer and conf reader | Open, worse | `findings.json` verify `grep -q 'sub write_json_atomic' lib/Lazysite/Util.pm` fails; four writers, at least eight readers (F2.3)
0.13.1-daemon F2.4 `lazysited.pl` hand-parses arguments | Open | `tools/lazysited.pl:38-42` (F2.4)
```

# Gaps for the shop

SM1480, SM1158 S5-S7, SM1512, SM1513, SM1514, SM1515, SM1516, SM1530. Filings read under
`docs/feature-requests/`.

- **S1. Where the new code lives, and the gate that does not reach it.** SM1158 S5-S7 (the quotation
  start, the hand-off job, the Payments page) and SM1480's basket build on `extensions/payments/lib` and
  `extensions/odoo/lib`. Neither filing says the gate globs must grow first. If the shop ships as filed,
  its payment-start, webhook-hand-off and basket code is the least-checked Perl in the release (F2.2).
  Add a lint-glob change as a precondition of S5.
- **S2. The module-free render path versus SM1513 and SM1512 R3.** SM1513 puts the catalogue cache "in
  the worker first"; SM1512 R3 puts a parsed `lazysite.conf` keyed by mtime in the worker. The cached
  page path is the processor's, and `t/lint/215` keeps it module-free. Neither filing says whether the
  cache lives in a processor part (then it is another module-free copy of logic that SM1514 and the
  oomd side also need, with no parity lint named) or in `lib` (then it breaks 215 or is loaded only
  off the hot path). Name the home and the parity lint in the filings.
- **S3. A ninth HTTP client.** SM1515 R1 holds the Stripe transport per worker or in `lazysited`. The tree
  already has eight `LWP::UserAgent->new` copies (F2.3). Build a shared bounded client with the
  SM1515 change, and move the Stripe client onto it, rather than a ninth variant.
- **S4. A new JSON endpoint beside the manager API.** SM1514 R1 adds one JSON endpoint for the basket.
  The filing names the Odoo endpoint's warm fork as the path. It does not name the shared request
  contract, input validation or CSRF helper it will reuse. The tree has `Lazysite::Endpoint`;
  `lib/Lazysite/Endpoint.pm` already uses `Egress`. State that the endpoint is a client of it, not a
  fifth dispatcher.
- **S5. Test shape.** SM1158 has a test plan (T1-T23) and sabotage proofs; SM1480, SM1512, SM1514 and
  SM1515 do not give a failing-against-old-code test, only budgets. Each should carry one, as SM1477
  does ("a test that fails against the old code").
- **S6. A hang in the pool launcher.** SM1530 is a process manager that hangs on TERM, found by a test
  (`t/tools/790`). Code quality angle: the fix is in a vendored-style dependency (Debian
  `FCGI::ProcManager` 0.28) reached through `lazysite-processor.pl:731`. The filing should say whether
  the engine wraps the manager (a small owned shutdown path with a bound) or patches around it, and add
  a lint that no pool start in a test lacks a bounded wait.

# Gaps for many small sites

SM1350, SM1361 (rest), SM1477, SM1353, SM1358, SM1525.

- **M1. SM1477 changes the pool launcher, the most delicate Perl in the engine.** The filing is nine
  lines of asks. It does not say which module holds the idle timer and the start-on-first-request logic.
  `lazysite-pool.pl` is a tool script; the worker-memory rules are in `t/lint/269` (a pooled worker
  carries nothing between visitors) and `t/lint/272`. The filing should name them as constraints, and
  SM1512 R4 (always-on flag) should be folded into the same design, not filed as a second change to it.
- **M2. SM1353 is an interface contract with no lint named for the API surface.** "The API actions it
  uses, checked by a lint against the API" is the right idea. `t/lint/23` and `t/lint/22` do this for
  MCP and the control API today; the filing should say it extends them, not adds a third table. SM1525
  found about 75 functions with no manager caller by text search, and an oddity in `t/lint/23`'s own
  comment (`page-copies` and `data-wizard`). A search that builds names from pieces will miss callers;
  the lint, not the audit, should own this.
- **M3. SM1358 introduces JavaScript the engine does not yet have.** A service worker with an offline
  queue and conflict display is the first stateful client code. The filing says "no third-party code"
  but names no test tier, no lint (`manager-layout-check.js` is the only JS tool in `tools/`), and no
  size or complexity limit. The house rule is Perl and bash only (memory: no new languages), which
  makes this a ruling, not a build detail. Needs a decision before it is scheduled.
- **M4. SM1361 shared catalogue is a second copy of the layout and theme install path.** Layout code
  is already `Manager/Layouts.pm` (1,214 lines, three `LWP::UserAgent` builds). A "read-only catalogue
  folder" mode risks a fork of that path. The filing should require the catalogue reader to call the
  existing install and verify functions, with a parity lint, rather than a new copier.
- **M5. SM1525 adds screens for remaps and site backup download.** Both actions exist
  (`Manager/Backups.pm`, 1,344 lines; `extensions/remap.pl`). The risk is in `action_backup_create`
  (344 lines, F2.5). Adding a UI path to it should wait for, or come with, a split.
- **M6. Scale evidence is not a code-quality item, but the missing run blocks one.** "The last measured
  160 sites and extrapolated to 2500" (plan). The filing's own table is an extrapolation. Not
  assessed here.

# Projection for 0.18.0

Projected verdict if the plan is carried out as written: **WARN**.

```datatable
columns: Item the projection depends on | Owner | Trigger
widths: 7cm | 3.2cm | X
bold: 1
tone: medium
text: 3
---
Extension libraries added to the critic, compile, security-critic and tidy globs; the five violations fixed (F2.2) | Unscheduled | Needs an SM and an owner. Should land before SM1158 S5 starts, so the shop's code is gated from its first line
One `Util::write_json_atomic` and one shared conf reader (F2.3) | Unscheduled | Open since 2026-09-05; the plan does not name it. Natural trigger: SM1477 (new state files for idle sites) in 0.17.11
A shared bounded HTTP client (F2.3, S3) | Unscheduled | Natural trigger: SM1515 in 0.17.12
Home and parity lint for the worker cache (S2) | The release manager (SM1513 ruling) | The SM1513 ruling on 0.17.12; the filing must carry it
Test-against-old-code line in SM1480, SM1514, SM1515, SM1512 (S5) | The developer agent | When each is promoted from candidate to a task
SM1358 language and tier ruling (M3) | The release manager | Before SM1358 is built in 0.17.12
`action_backup_create`, `action_acl_set` splits (F2.5) | Unscheduled | Only if SM1525 touches them
`lazysited.pl` Getopt (F2.4) | Unscheduled | Low; next time its options change
Architecture note refreshed (F2.7) | Unscheduled | Low; at the 0.18.0-rc
```

The projection moves to **REFUSE** if the shop's payment hand-off and basket modules land in
`extensions/*/lib` and the gate glob is unchanged at 0.18.0-rc. They would be money-handling code that
no style, criticism or compile lint has reviewed. It moves to **PASS** if F2.2 is closed before SM1158
S5 and one of the two duplication filings in F2.3 lands with SM1477 or SM1515.

Not checked: the code of SM1480, SM1513-SM1515 (not built); comment quality (0.10.9 F2.4); whole-tree
perltidy and default-profile perlcritic counts; the file-by-file idiom review of the daemon.
