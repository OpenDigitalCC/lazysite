---
id: SM1635
title: "SM1635: the card-payment proof is a written manual check"
subtitle: "SM1158 still owes two proofs that no test in the suite can give: the shop18 run (ruling 348) and the edge proof with Stripe test keys. Neither had a procedure. docs/MANUAL-CHECKS.md now has a Card payments section with one pass for each, step by step, and the state each step must leave behind."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - docs/MANUAL-CHECKS.md gains the Card payments (SM1158) section: why the suite cannot reach it, the shop18 run and the edge proof, each with what to hold, numbered steps and the expected record state. The runs are NOT done: each still needs the inputs below, and SM1158 stays partial until each has a row in the manual-check register."
raised: 2026-12-23
raised-by: "lazysite developer agent, from the shop completion scoping of 20 December 2026"
area: payments
---

# What was seen

SM1158 (card payments) is `partial`. Its status note says what is to come: the shop18 run (ruling
348, remade on 19 December 2026 at the end of SM1158) and the edge proof with test keys. Both are a
person's run, not a test in the suite, and `docs/MANUAL-CHECKS.md` had no payments section. Nothing
written said what the operator does, in what order, or what each step must leave behind (the
attempt's state, the hand-off's status word, the call-record and audit lines, what Odoo holds).

# What is written

A new top-level section in `docs/MANUAL-CHECKS.md`, `# Card payments (SM1158)`, in the file's own
shape: `## Why it is out of reach`, then two passes.

The shop18 run (ruling 348)
: lazysite's payment path (SM1158 S5 to S7) against OOM's Odoo 18.0 test shop through a real
  oomd, with Stripe not called: a payment is presented to the hand-off as Stripe would report it.
  It holds what the run needs (the login, the service credential, boom 0.63 or later with the
  pay and shop packs, the bindings, the postings, `service_only_allow` in the oomd config, how
  the `payments-*` actions are called and where each record and log is), and its steps are
  readiness, the quotation, the start, the payment presented, `pay.settle`,
  `shop.confirm_paid` (confirmed, oversold, and `already` only where Odoo's own cron confirmed
  first), a repeat (`duplicate` and `recorded`), the sweep of an attempt left open, each
  documented refusal, the abandoned-basket and guest-match cases, and a last check that Stripe
  was not called. Every hand-off run, post-poll and sweep is driven from the driver's own
  process, so the daemon's `payments-handoff` job, which would call `api.stripe.com` with the
  made-up key, is out of the way (the daemon's `daemon_job_user` is left unset), the lab
  machine has no route to Stripe, and `payments-handoff-run` is not used.

The edge proof with Stripe test keys
: A real Stripe Checkout in test mode with a test card and a real signed webhook, on an edge
  site. Its steps are the keys and readiness, the door's refusals, the start (session, amounts,
  metadata), the payment, a replayed delivery, the hand-off recorded, a worker killed mid-event
  (the state checked before the lock is released) and then the resend or the sweep, refund
  events recorded on the attempt, a start against a stale version, a delayed and a declined
  card, a second paid session for one order, an event naming no attempt, Odoo down during the
  hand-off, a rolled webhook secret, Odoo's refund of the recorded transaction
  (SM1480 decision 3, the pointer OOM could not prove without Stripe), and a tick-list of the
  Stripe particulars the code takes from knowledge, to be checked against Stripe's own
  documentation.

Each pass ends with how to record it: one row in `docs/manual-check-register.md` after the run,
partial passes recorded as partial, and a finding made into a filing. No row is added by this
filing, because the register records passes that happened.

# What is not done

The two runs themselves. Nobody on the build side holds Stripe keys or an Odoo login, and none is
asked for.

The shop18 run needs
: the release manager's Odoo login for `shop18` (or its successor), a lab machine or the odoo
  project's rig that can reach it, boom 0.63 or later with the pay pack 1.1.0 and the shop pack
  1.11.0 on that instance, a lab machine with no route to Stripe, the daemon's
  `daemon_job_user` left unset for the run (so its payments job cannot see the attempts), and a
  driver, written by whoever runs it, that plays Stripe through the test hook
  `$Lazysite::Payments::Stripe::TRANSPORT` and `t/lib/FakeStripe.pm`. The driver runs from
  inside an unpacked release tarball, at most three levels below its `lazysite-processor.pl`
  (`TestHelper::repo_root()` looks no further); the tarball carries `t/lib`, the Debian
  packages do not. It gives the
  stand-in each attempt's amount and currency, and drives every start, notice, hand-off,
  post-poll and sweep itself.

The edge proof needs
: Stripe test-mode keys from the owner, set by an operator with `payments-secret-set`; an edge
  site on a public https address with payments on in `test` mode, `site_url`, the three postings
  and the service credential; egress to Stripe's API and Stripe's reach to the site's webhook
  address; an Odoo 18 host the site can reach, with Odoo's own Stripe provider holding test keys
  for the last step; and the shop18 run done first.

SM1158 moves to `shipped` only when both rows are in the register. SM1158's status note now
points at this procedure.
