---
id: SM1531
title: "SM1531: a paid event is lost between its marker and its apply"
subtitle: "The payment record writes an event's marker before it updates the attempt. If the update fails or the process dies between the two, Stripe's resend finds the marker, is answered as a duplicate, and the attempt stays open for ever. Stripe has the money; Odoo is never told."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-30
raised-by: "the gap review toward 0.18.0 (ruling 329), dimension 5, F5.6; adopted by ruling 332"
area: payments
status-note: "CANDIDATE, filed 2026-11-30 (ruling 332, item 5). Nothing built. Fix lands in 0.17.10, with the extension libraries entering the quality gates (ruling 332, item 6; dimension 2, F2.2). No live payment can reach the defect yet: S5-S7 are not built. The code is in edge from 0.17.3."
---

# What was seen

The gap review read `extensions/payments/lib/Lazysite/Payments/Record.pm` (dimension 5, F5.6) and
found a window in which a paid event is lost. In `apply_event`:

1. The event's marker is made with an exclusive create, `O_WRONLY | O_CREAT | O_EXCL`
   (`Record.pm:314-325`). This is the idempotency key: a second delivery of the same event id finds the
   marker and is answered `duplicate`.
2. Only then is the attempt updated under its lock (`Record.pm:340-358`).
3. If that update fails, the function returns `{ ok => 0, reason => 'unavailable' }`
   (`Record.pm:359`), and the webhook answers `503` so that Stripe resends. The marker is already on
   disk.
4. Stripe's resend reaches `EEXIST` at `Record.pm:323`, which returns `{ ok => 1, outcome =>
   'duplicate' }`. The webhook answers `200`, and nothing is applied.

A process that dies between step 1 and step 2 (a kill, an out-of-memory stop, a restart of the pool)
leaves the same state: a marker, and an attempt unchanged.

The attempt then stays `open`. Its hand-off state is never set to `pending`, because that is set only in
the update (`Record.pm:355`, `$r->{handoff} = { state => 'pending', attempts => 0 }`).

The header comment (`Record.pm:23-25`) and SM1158 (the S3 notes, "Not built in S4: T22") say that
"the hand-off job's retrieve reconciles it, S6". It does not. SM1158's S6 retrieves only attempts whose
hand-off is `pending` or `failed` (the hand-off section, step 1). An attempt left `open` has no hand-off
state, so nothing in S6 as filed ever looks at it.

Result as built: Stripe took the money, Odoo is never told, and the attempt stays `open`.

A reachable cause is any failure of the update after the marker: a lock timeout, a full disk, a
read-only store, a kill. Not measured: how often one occurs on a host.

# What it affects today

No live payment can reach it yet. The payment start from a quotation, the hand-off and the operator
page (S5-S7) are not built, and the extension is off by default. The code is in edge from 0.17.3
(the release that shipped S0-S4). It is the defect that would turn into lost money on the first live
payment, so it is fixed before S5-S7 are built.

# What is asked

R1
: The marker is written only after the attempt is updated, or an equivalent that a crash between the two
  cannot defeat. Two deliveries of one event, at the same instant in two processes, must still apply
  once (`t/unit/payments/86-two-deliveries-at-once-apply-once.t`, which holds today). The build chooses the
  mechanism; a failed update must leave the event applicable on its resend.

R2
: A sweep for attempts left `open` after a paid event. A job (or a step of S6's `payments-handoff`) finds
  attempts that are `open` or `started` past a set age, retrieves each PaymentIntent from Stripe, and
  applies a paid one through the same path as the webhook. The facts come from Stripe's API, as in S6.
  The age and the interval are configuration with a default. An attempt the sweep repairs is audited as
  such.

R3
: Test T22 (SM1158's test plan), written first and seen red against the code at `7c5923f24`: an event whose marker exists and
  whose attempt is still `open` is applied by its resend; and a process stopped between the marker and
  the update leaves the attempt applicable. The sabotage proof is to put the marker back before the
  update and see T22 fail.

R4
: The extension libraries enter the quality gates, in the same release (0.17.10; ruling 332, item 6;
  dimension 2, F2.2). Today the lint files that sweep production code use one glob that does not match
  `extensions/*/lib/**` (`t/lint/02-perlcritic.t:20`, `t/lint/04-compile.t:14`,
  `t/lint/05-perlcritic-security.t:19`, and `tools/tidy-check.pl:38`). That tree is 26 modules and 9,461
  lines, and holds the payment record, the Stripe client, the oomd service and the Odoo binding.
  Add `extensions/*/lib/Lazysite/**/*.pm` (a recursive find) to the four globs, and fix the five
  violations that the review found:
  - `extensions/odoo/lib/Lazysite/Daemon/Service/Oomd.pm`: a private method called at line 73
    (`Lazysite::Odoo::_extension_enabled`), and `open` return values ignored at lines 128 and 130;
  - `extensions/odoo/lib/Lazysite/Daemon/Service/OdooEndpoint.pm`: `open` return value ignored at line
    116;
  - `extensions/payments/lib/Lazysite/Payments/Record.pm`: `$flags` declared and not used at line 333.
  This is part of this filing's release note. It has no filing of its own.

# To find out first

- Whether the marker can move after the update without a second delivery applying twice in the
  instant between the two (the attempt's own lock, and `from eq to` giving `no-change`, may be enough).
  `t/unit/payments/86` decides.
- The age at which an `open` attempt is worth retrieving: an attempt younger than its Stripe session can
  still be completed by the visitor, and the session's lifetime is the figure to read from Stripe.

# What it depends on

- SM1158 S3 (the record, shipped 0.17.3). S6's retrieve is the natural home of R2, so R2 is specified
  with S6 and built with it; R1, R3 and R4 do not wait for S5-S7 or for OOM's A1 and A2.
- The release gate: R4 changes four lint globs, so the full suite runs on the change.

# What it is checked by

T22 (R3). `t/lint/02`, `04`, `05` and the tidy check, over the extension libraries (R4). The sweep (R2)
is tested against the fake Stripe of SM1158's test plan.

Filed by the lazysite developer agent.
