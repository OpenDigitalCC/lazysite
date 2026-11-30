---
title: "Card payments: the operator's guide"
subtitle: A shop takes a card payment through Stripe's hosted page, and Odoo records what was paid.
register:
  - sitemap.xml
---

## Overview

The payments extension lets a site take a card payment for an Odoo quotation. It is
separate from the x402 payment gate described in [Payment](/docs/payment): that gate
protects a page with an on-chain payment, and this extension takes a card payment for
an order.

The visitor presses Pay on the shop. The site asks Odoo whether the order is payable
and for how much, creates a Stripe Checkout Session for that amount, and sends the
visitor to Stripe's page. The card is entered on Stripe's page, so the site never sees a
card number. Stripe tells the site, with a signed notice, what happened. The site then
tells Odoo, which records the payment and does the accounting.

Four rules shape it:

- The amount, the currency and the order come from Odoo. A request cannot change them.
- The extension is off until a sysop enables it on the Extensions page.
- Odoo is reached only through the Odoo extension's bindings, so Odoo stays private.
- A refund is started in Odoo. The site records that Stripe says it happened.

## Setting up

1. Enable the Odoo extension and the payments extension on the Extensions page, and give
   the Odoo extension its connection and key (see [The Odoo extension](/docs/odoo)).
2. In the Stripe dashboard, in test mode, make a restricted API key and a webhook
   endpoint. The key needs permission to create and expire Checkout Sessions and to
   read Checkout Sessions, PaymentIntents, Charges and Balance Transactions.
   The webhook endpoint is `https://<your site>/cgi-bin/lazysite-pay.pl?webhook=stripe`,
   sent these events: `checkout.session.completed`,
   `checkout.session.async_payment_succeeded`, `checkout.session.async_payment_failed`,
   `checkout.session.expired` and `charge.refunded`.
3. Set the key and the webhook signing secret for test mode with the control API
   actions `payments-secret-set` (`mode` test, `kind` secret or webhook). A secret is
   never shown again; `payments-status` says only whether each of the four is set.
   A key must belong to its slot: a test key in the live slot, or a live key in the
   test slot, is refused.
4. Make three Odoo bindings (handlers of type `odoo`) for the operations `pay.payable`,
   `pay.choices` and `pay.record`, and name them in the settings (below).
5. Choose the postings, with the three numbers below.
6. Set the site's address (`site_url`), so Stripe can send the visitor back.

## The configuration

The settings are on the Extensions page, in `lazysite/payments.conf`. Each key below
has no default. A site that has not set the postings starts no payment, and the
refusal names the first setting missing.

`payments_order_binding`
: The binding that runs `pay.payable`. It maps the request's `order` and `access_token`
  fields to the operation's parameters of the same names. For a basket, it gives the
  visitor's key to the operation with `visitor_param`. The binding's modes include
  `public`, because the visitor who starts a payment is not signed in. Set this, or the
  fixed order below.

`payments_handoff_binding`
: The binding that runs `pay.record`. Give it `apply: immediate` and the `scheduled`
  mode. It maps and fixes nothing: the extension gives the operation every parameter
  itself, and a binding that tries to set one is refused when it is saved.

`payments_choices_binding`
: The binding that runs `pay.choices`, used by the settings to offer the three numbers.

`payments_provider_id`
: The Odoo payment provider the payment is recorded under.

`payments_journal_id`
: The Odoo journal the payment posts to.

`payments_payment_method_line_id`
: The Odoo payment method line the payment uses.

`payments_mode`
: `test` or `live`. Switching it changes which pair of Stripe secrets is read. An
  attempt keeps the mode it was made in. Live is refused on a site served over plain
  `http://`.

`payments_return_page`
: The page on the site the visitor returns to from Stripe, `/payment` by default. It
  shows the state of the attempt from the site's own record.

`payments_signature_tolerance`, `payments_rate_per_visitor_hour`, `payments_rate_per_hour`, `payments_keep_days`
: How far a signed notice's time may differ from now (60 to 600 seconds, 300 by
  default), the caps on payment starts, and how long an attempt's record is kept
  (400 days by default).

A fixed order (`payments_order_reference`, `payments_order_amount`,
`payments_order_currency`) is for trying the whole route before an Odoo order exists.
It cannot be set together with `payments_order_binding`.

## Choosing the postings

What the books post to is the site's choice, and the extension chooses nothing for it.
The three numbers can be typed in, or offered by Odoo:

- The control API action `payments-choices` asks Odoo, through the choices binding, for
  its payment journals, their payment method lines and, when Odoo's service login may
  read them, its payment providers (otherwise `providers` is empty and the reason is given;
  the method lines still name their providers by id). It answers ids and names, and the
  selection now in force.
- The action `payments-postings-set` takes a payment method line and its journal. It accepts
  only ids that `payments-choices` offered, sets the provider from the method line (each
  line carries its provider's id, so the provider need not be readable), refuses a line with
  no provider and a journal that is not the line's own, and writes the three to
  `payments.conf` together.

The Odoo service login reads these lists and cannot change them.

## Test mode first

With `payments_mode` at `test`, the extension uses the test pair of Stripe secrets and
Stripe's test cards. Make an Odoo quotation, press Pay, pay with Stripe's test card
`4242 4242 4242 4242`, and watch the attempt: the return page moves from
`processing` to `paid` when the signed notice arrives. Switch to `live` only
after a full test payment has reached Odoo.

## What lands in Odoo

Within five minutes of a paid notice the daemon's `payments-handoff` job reads the
payment from Stripe (the amount, the fees, the charge) and calls `pay.record` with the
order and the version of the quotation it was started on, the payment's Stripe id, the
postings and the provider you chose. Odoo records a payment transaction under its Stripe
provider, so Odoo's own refund works from the back office.

- A quotation that changed after the payment started is refused by Odoo (`changed`).
  So are a different payment already recorded for the same Stripe payment
  (`conflict`) and an amount that is not the order's (`amount-mismatch`). These are
  never retried. The attempt is flagged for a person with the reason, and the money
  Stripe took waits for someone to decide what to do with it.
- Any other failure is retried after 5 minutes, 15 minutes, an hour and then hourly, for
  three days. After that the attempt is flagged with `retries-exhausted`. A retry is
  safe: Odoo answers a payment it already holds as recorded and changes nothing.
- A payment taken more than a day ago that Odoo has not been told of is named in the
  log each run.
- An attempt left open past an hour, whose notice never arrived, is read from Stripe by
  the same job and brought to what Stripe says.

The `payments-handoff-run` action runs the same hand-off once on demand.

## Refunds

A refund is started in Odoo, through its Stripe provider. When Stripe says the money has
gone back, the site records Stripe's `charge.refunded` event against the attempt: whether
the refund is partial or full, the total refunded and the event's id. The extension never
starts a refund. The attempt stays `paid`, and the return page's status shows the refund
as its own value.

## For the privacy notice

The operator places this in the shop's privacy notice, in the operator's own words:

> When you pay, you are sent to Stripe's page. Stripe takes your card details,
> email address and billing address; we never see your card number. We keep a
> record of each payment attempt (the order, the amount, the currency and the
> payment reference), and a log of each call to the payment system that includes
> your internet address, for 400 days. Our accounting system holds your name,
> contact details and order.

The 400 days is the default of `payments_keep_days`. A site that sets a shorter period
says the shorter period.

## Where to look

`payments-status`
: The configuration, which secrets are set, and when a signed notice last arrived in
  each mode.

The payments record
: `lazysite/payments/attempts/<id>.json`, one per attempt: its state, its order and the
  version, its hand-off, its flags and its refund. It holds no card data and no
  customer name, email or address.

The call record
: `lazysite/payments/calls.jsonl`, one line for each notice and each call out. It never
  holds a secret, a signature or the body of an event.
