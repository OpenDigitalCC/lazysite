---
id: SM1515
title: "SM1515: the checkout start keeps Stripe warm and off the long path"
subtitle: "The call that starts a Stripe checkout cannot leave the request, but its preparation can be held warm, its timeout can be short, and the order write and the mail can follow the redirect. Stripe's share is reported on its own."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-28
raised-by: "the release manager (ruling 288), from the n876 performance survey, proposed filing 8"
area: performance
status-note: "SHIPPED (0.17.21): R1 on the one-rule pool only: lazysite-pay.pl is warm (preload of LWP, TLS, the provider module) with a payments-endpoint service, compile held, no connection shared (t/integration/851); split templates keep fcgiwrap. R2, R4 built earlier. R3 true by construction, R5 built, both pinned (t/integration/849). Not measured: Stripe (SM1516)."
---

# What was seen

The n876 survey (`tmp/n876-performance.md`, 27 November 2026) read the checkout start from the code.
`create_session` is a synchronous call in the request that starts checkout (`Payments/Stripe.pm` line
238). It builds an `LWP::UserAgent` per call, with a timeout of 20 s. The customer cannot be redirected
before Stripe answers, so the call cannot leave the request.

What can leave the request is around it:

- the preparation: the transport, TLS and the connection are built per call, not held;
- the timeout: a failed call waits up to 20 s before it can say "try again";
- the work after it: the Odoo order write and the notification mail.

Not measured: the cost of the call, and any part of it (loading LWP and TLS, the connection, Stripe's own
latency). No egress was allowed, so none of the figures below is a measurement; the budgets are n876's
proposals.

| Case | Budget | Today |
|---|---|---|
| Checkout start, our share (live read plus session record) | 250 ms | not measured |
| Checkout start, Stripe's share | reported; budget 1,500 ms p95 (estimate) | not measured |

The Odoo write after payment is an estimate of what the redirect waits for today, not a measurement.
Stripe's own latency is outside our control and is reported separately from ours.

# What is asked

R1
: The transport, TLS and the connection are prepared in the worker or the daemon, not built per call. Where
  they are held is a decision for the build (the worker, or `lazysited` with oomd), made with the same
  test as SM1513 R2: one copy per site, or none extra per request.

R2
: The timeout is short and configurable per site, so a failed call answers "try again" in seconds. The
  default is the release manager's to rule; 20 s is today's, and no replacement was measured.

R3
: The Odoo order write and the notification mail run after the redirect, started from the webhook or the
  scheduler, never in the request that sends the customer to Stripe (SM1513 R4).

R4
: The checkout start reports its phases in `Server-Timing`: our share (`call`, `render`) and Stripe's share
  (`provider;desc="stripe"`, as built), so the two budgets are read separately.

R5
: The checkout start reads price and stock live (SM1513 R3) before it calls Stripe, so a change is shown
  before the customer is sent to pay.

# To find out first

- The cost of the call: measure it on the lab VM against the Stripe stub with a configurable delay
  (SM1516), never against Stripe.
- A webhook that arrives before the redirect has been followed, and an order write that fails after the
  customer has paid: what the customer sees, and where the retry lives. Both are a design point of the
  payment side (SM1158 S5-S7), not new here.

# What it depends on

- SM1513 (shop reads): the live read at payment start, and the rule that the order write never blocks the
  redirect.
- SM1480 (the site sells from Odoo) and SM1158 S5-S7 (the payment side it shapes).
- SM1164 (oomd): the Odoo write after payment goes through the daemon.
- SM1499 (the pool on Hestia, shipped in 0.17.5-0.17.6).

Filed by the lazysite developer agent.
