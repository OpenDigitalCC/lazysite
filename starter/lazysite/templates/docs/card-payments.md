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
4. Make three things in Odoo, once (the next section). OOM, which carries the calls to
   Odoo, makes none of them.
   Then give the Odoo extension a **service credential**: `odoo_service_login` and
   `odoo_service_key_file`, a second Odoo login and the path of its key file. The hand-off
   runs `pay.settle` as that login alone, for no person, and `pay.payable` acts for a
   signed-in customer through it. Without it OOM refuses them `no-service-credential`, and
   `lazysite check` says the hand-off cannot run. See [The Odoo extension](/docs/odoo).
   **The hand-off needs boom 0.51 and the pay pack 1.1.0.** An older boom has no
   `pay.settle`.
5. Make three Odoo bindings (handlers of type `odoo`) for the operations `pay.payable`,
   `pay.choices` and `pay.settle`, and name them in the settings (below).
6. Choose the postings, with the three numbers below.
7. Set the site's address (`site_url`), so Stripe can send the visitor back.
8. **Remove Odoo's own Stripe webhook from the Stripe account**, if Odoo's Stripe provider
   has one there (see the next section), so that Stripe sends its events to the site
   only.

## Odoo's own Stripe webhook comes out

The site is the only door to a private Odoo, and the site's signed webhook
(`lazysite-pay.pl?webhook=stripe`, step 2) is the one place Stripe's events are received.
The operator therefore removes from the Stripe account, in the dashboard under Developers,
Webhooks, any endpoint that points at Odoo, such as the one Odoo's Stripe provider asks for,
so that Stripe sends events to the site only. There are two reasons:

- Odoo is not reachable from the internet, so Stripe could not deliver to it. Every delivery
  would fail and be retried, and Stripe's dashboard would show a failing endpoint.
- The payment is recorded in Odoo once, by the site's hand-off, as a transaction under Odoo's
  Stripe provider (what lands in Odoo, below). Were Odoo also to receive Stripe's events, two
  parties would be recording one payment.

Odoo's Stripe provider stays, with its keys, in test or enabled state: the hand-off records
the payment under it, and Odoo's own refund uses it. Only its webhook endpoint at Stripe is
removed. The site's keys are its own, a restricted key and the signing secret of the site's
endpoint (step 2 and 3), apart from the keys in Odoo's provider.

## What the operator makes in Odoo

The card payment is recorded in Odoo 18.0 community, and only there. The payments are
Odoo's own, so Odoo has to be set up for them. The operator makes these in Odoo, once:

1. **A group that may read the payment providers.** Odoo gives `payment.provider` to
   Settings alone, and recording a payment reads the provider. In Odoo, under Settings,
   Technical, make a group named `OOM: read payment providers`. Then, under Technical,
   Security, Access Rights, make an access row named for it: model `payment.provider`,
   that group, Read ticked, and Write, Create and Delete not. Add the service login of the
   Odoo connection (`odoo_service_login`, below) to the group. Its other groups stay as they
   are (Sales User, Contact Creation and Billing); it is never an administrator.
2. **The Stripe payment provider**, in test or enabled state (not disabled), with its
   keys, and its journal (a bank journal). Odoo makes the inbound payment method line
   that names the provider when the journal is set.
3. **Odoo's post-processing cron**, "Payment: Post-process transactions", active. Odoo
   switches it on itself while some provider is not disabled; check it. The cron makes
   and posts the payment on the provider's journal and confirms the order, usually
   within ten minutes.

Then the settings below name the provider, its journal and its method line, and the
site records the payment. If any of the three is missing, the site says which setting
or which part of Odoo to fix (see "What lands in Odoo").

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
: The binding that runs `pay.settle` (boom 0.51, pay pack 1.1.0). Give it `apply: immediate`
  and the `scheduled` mode. It maps and fixes nothing: the extension gives the operation
  every parameter itself, the order's access token among them, and a binding that tries to
  set one is refused when it is saved. A binding for any other operation, `pay.record`
  included, is refused at the hand-off as a configuration fault naming this setting, and
  nothing is sent to it.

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

`payments_provider_timeout`
: How long a call to Stripe may take before it is given up, in seconds (1 to 60, 20 by
  default). A payment start that gets no answer in that time tells the visitor to try again,
  so a shorter time answers a failed call sooner. A site that says `server_timing: on` in
  `lazysite.conf` has the start's phases in the `Server-Timing` header of its answer, with
  Stripe's share as its own phase, `provider;desc="stripe"`, beside the site's own, so the
  two can be read apart.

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

As soon as a signed notice records a payment as paid, the site starts that attempt's
hand-off to Odoo in a process of its own, so the answer to Stripe never waits on Odoo. The
daemon's `payments-handoff` job, every five minutes, is the catch-up for any hand-off that
failed or was missed, and tries each failed one again on the schedule below. The hand-off reads the
payment from Stripe (the amount, the fees, the charge) and calls `pay.settle` with the
order and the version of the quotation it was started on, the payment's Stripe id, the
postings and the provider you chose, and the order's access token. Odoo records a payment
transaction under its Stripe provider, so Odoo's own refund works from the back office.

`pay.settle` runs as the Odoo service credential alone, planned and applied in one call, and
needs boom 0.51 and the pay pack 1.1.0.

**The order's access token is kept with the attempt.** When a visitor starts a payment for an
Odoo order, the order's access token (the one Odoo has just accepted for that order) is stored
in the attempt's record, in `lazysite/payments/attempts/`, with the same file modes as the
record. It grants payment of that one order and nothing else. It is never in a log line, a
command line, a message or a page; the hand-off sends it in the request to Odoo, and drops it
from the record as soon as it is no longer needed (when Odoo has posted the payment, or when
the hand-off is held for a person or given up). An attempt with no stored token is not sent to
`pay.settle`: it is held with the reason `no-access-token`, and a person records the payment in
Odoo by hand. That is every attempt made before this release, and any start that came without
a token (a basket the visitor's own key found, with no order token, on a boom older than
0.54). A basket payment's token comes from boom 0.54 and later: `pay.payable` returns the
found order's token, and the start keeps it. A token the request names is the one kept.
Such an attempt is named in the log as flagged for a person.

- A retry with the same Stripe payment answers the payment's current state, whatever the
  token: that is how Odoo's posting is followed. An apply that Odoo may have made and whose
  answer never came is retried as the same call, on the schedule below: it never makes a
  second transaction.
- A quotation that changed after the payment started is refused by Odoo (`changed`).
  So are a different payment already recorded for the same Stripe payment
  (`conflict`) and an amount that is not the order's (`amount-mismatch`). These are
  never retried. The attempt is flagged for a person with the reason, and the money
  Stripe took waits for someone to decide what to do with it. The same goes for an order
  Odoo no longer holds for the stored token (`not-found`: the order is gone or its token was
  changed) and for an order that cannot take a payment (`cancelled`, `already-paid`,
  `expired`, `nothing-to-pay`, `not-a-quotation`).
- `usage` is a bug on our side: Odoo refused a parameter the hand-off sent. The attempt is
  held for a person, and the log carries an ERROR that names it.
- A setting that is wrong for every payment is not retried on the schedule below, because
  only a change of setting cures it. The attempt is flagged as a configuration fault, with the reason and the setting to fix
  in its hand-off record, and the log names the setting at ERROR each time a payment meets
  it. Odoo's codes and what they ask of the operator:

  `not-permitted`
  : The service login cannot read `payment.provider`. Make the group and its read-only
    access row, and add the service login to it (the first item above). When Odoo's message
    names `pay_settle`, the cause is the switch: `pay_settle = off` in the ops config of that
    Odoo instance, which turns `pay.settle` off. Set it on, and the next try records the
    payment.

  `no-provider`
  : `payments_provider_id` is not a Stripe provider of this Odoo. Choose the Stripe method
    line again with `payments-postings-set`.

  `provider-disabled`
  : The provider `payments_provider_id` names is disabled in Odoo. Enable it, in test or
    enabled state.

  `no-payment-method`
  : The provider has no card payment method. Give it its journal and an inbound payment
    method line in Odoo.

  `postings-mismatch`
  : `payments_journal_id` and `payments_payment_method_line_id` are not the provider's own.
    The message gives both values, such as `journal_id: given 7, the provider's journal is
    6`. Choose the Stripe method line again with `payments-postings-set`; the site never
    overrides what Odoo holds.

  `no-service-credential`
  : The Odoo connection has no service credential. Set `odoo_service_login` and
    `odoo_service_key_file` on the Odoo page. `pay.settle` runs as that credential alone.

  `not-applicable`
  : The Odoo is not 18.0 or lacks a module.

  `wrong-operation`
  : `payments_handoff_binding` names a binding for another operation than `pay.settle`
    (before this release it ran `pay.record`, which a scheduled hand-off could never
    complete, because it acts for a signed-in customer). Make a binding for `pay.settle`
    and name it.

  The money Stripe took is not left unrecorded. A payment flagged this way is tried
  again every hour, one call a try, for seven days, and each refusal logs the ERROR that
  names the setting. Fix the setting in Odoo or in the settings, and the next try
  records the payment and clears the flag. If a week goes by with the setting still
  wrong, the hand-off says `config_gave_up`, the log warns, and a person must record the
  payment in Odoo. Setting the three Odoo parts up before the first payment, in test
  mode, avoids it.
- A payment Odoo has recorded is `done` at once, but Odoo posts it later: its cron makes
  the payment on the journal and confirms the order, usually within ten minutes. The
  attempt's hand-off says `posted` 0 until then, which is "recorded, awaiting Odoo's
  posting". The job asks again, with the same call, after 15 minutes and then hourly, until
  `posted` is 1. If Odoo has not posted it after a day, the job stops asking, the hand-off
  says `post_gave_up`, and the log warns that Odoo's post-processing cron is not running.
  Nothing on the site waits for the posting.
- Any other failure is retried after 5 minutes, 15 minutes, an hour and then hourly, for
  three days. After that the attempt is flagged with `retries-exhausted`. A retry is
  safe: Odoo answers a payment it already holds as recorded and changes nothing.
- A payment taken more than a day ago that Odoo has not been told of is named in the
  log each run, and the manager's bell carries one notice for it, naming the order and the
  attempt. The Payments page below shows why.
- An order is checked for stock once more as soon as Odoo holds the payment (boom 0.63, shop
  pack 1.11.0). Set `payments_confirm_binding` to an Odoo binding that runs `shop.confirm_paid`
  (scheduled mode, apply: immediate). It runs as the Odoo service credential
  (`odoo_service_login` and `odoo_service_key_file`) for no person, so it checks a guest's
  order and a signed-in customer's alike, and the Odoo extension writes the OOM setting
  `service_only_allow` that lets it run, for OOM 0.63 or later only (an older OOM refuses
  the key, so it is not written), and only when the Odoo service credential is set. The
  binding must have the scheduled mode and no other, and gives `order`, `access_token`,
  `assign_to` and `notify` no source of its own: they are the hand-off's, and a binding a
  request could reach would confirm an unpaid order as the service login, so such a binding
  is refused when it is saved, by `lazysite check`, and again before any call. The hand-off
  confirms the order: an order Odoo cannot
  fill is still confirmed, and Odoo gives staff a To Do activity (to `payments_oversold_assign_to`
  when set, with Odoo's confirmation mail only when `payments_confirm_notify` is on). An order
  Odoo's own cron confirmed first is not confirmed again: what Odoo reserved is read as it
  stands. Nothing is cancelled and nothing is refunded by the site. The Payments page shows
  the result on the attempt: `done`, `already` (the cron confirmed the order first, and the
  stock was read as it stands), or `oversold` (with what fell short, and a note when Odoo could
  not make the activity). A site still on boom 0.62 names a binding for `shop.confirm`
  (connection login) instead: it checks a guest's order only, a signed-in customer's basket is
  not checked, and an order the cron confirmed first is `not-draft` (the log warns).
- An attempt left open past an hour, whose notice never arrived, is read from Stripe by
  the same job and brought to what Stripe says.

The `payments-handoff-run` action runs the same hand-off once on demand.

## A customer who phones: the pay link

Staff open the quotation in Odoo and send the customer a link to pay for it. The customer
opens it and pays on the site, while on the phone. Staff never take card details.

The payments extension's own pay page is the page the link opens. The link is

    https://<your site>/pay?order=<the order's reference>&access_token=<the order's access token>

Odoo's customer-portal link for the quotation carries both values. The page shows a button
that starts the payment, and it sends the link's `order` and `access_token`, with the visitor's
token, to the same start route a basket uses (`/cgi-bin/lazysite-pay.pl?start=1`). The
start route asks Odoo, through `payments_order_binding`, whether that order and token are
payable and for how much; the answer is the amount, the currency and the quotation's version,
and the page carries none of them. A wrong token, a missing order and an order that is not
Odoo's to pay are all answered "not found", in the same words, so the link cannot be used to
probe which orders exist. The binding's modes need `public`, as for a basket.

The page comes with the payments extension, not with the site's content. While payments is
turned on, the page answers at the path `payments_pay_page` names (default `/pay`: letters,
digits, hyphens and underscores, such as `/pay` or `/shop/pay`). Change the setting and the page
moves with it; the old path is a 404. Turn payments off and the page is gone: there is no file
of the extension's left in the site to clean up.

To word the page your own way, press **Copy the pay page to this site** on the Payments page
(the `payments-pay-page-copy` action, held by `manage_payments`). It writes the page to
your own content at that path and does nothing when the site already has a page there. A page
of the site's own at the pay path always wins over the extension's. A copy is the site's: an
upgrade never updates it, and it keeps answering after payments is turned off, though its form
then posts to a start route that no longer answers, so remove it when payments is off for good.
A copy keeps the form's action, its three hidden fields and the script's two routes, which are
what the payments endpoint needs, and a figure on the page is never used.

Staff can make the link on the Payments page instead, under "Make a pay link": name the
quotation and the page shows the link once, to send to the customer. It is made by Odoo's
`pay.link` through `payments_link_binding` (a binding with credential: service and apply:
immediate), on the page `payments_pay_page` names (default `/pay`). The Odoo website's
`domain` must be this site's host, or Odoo refuses with `no-domain`; an order that is
cancelled, paid, expired or no longer a quotation is refused by name. The link and the
order's token are not logged, not kept in the call record and not in the audit line, which
carries the order's name and the outcome only.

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

The Payments page
: In the manager, at `/manager/payments-attempts` (linked from the Payments card on the
  Extensions page, for an account that holds `manage_payments`). It shows the attempts by
  state, the hand-offs that failed or are held and why, the flags, the last notice seen in
  each mode, a filtered list of attempts and the call record. It shows no secret, no order
  token and no body of a notice.

`payments-status`
: The configuration, which secrets are set, and when a signed notice last arrived in
  each mode.

`payments-list` and `payments-calls`
: What the page reads, for a script: the attempts by state with filters (`state`,
  `handoff`, `flag`, `order`, `limit`, `offset`), and the call record (`attempt`, `kind`,
  `outcome`, `limit`), where the hand-off's own calls are `kind` `handoff`. Both only read.

`lazysite check`
: Says in one line whether the hand-off can run, and adds a line only for a fault: no webhook
  signing secret for the mode, live mode on an `http://` site, no notice seen for seven days
  while payments are being started, or a payment taken more than a day ago that Odoo has
  not been told of.

The payments record
: `lazysite/payments/attempts/<id>.json`, one per attempt: its state, its order and the
  version, its hand-off, its flags and its refund. It holds no card data and no
  customer name, email or address.

The call record
: `lazysite/payments/calls.jsonl`, one line for each notice and each call out. It never
  holds a secret, a signature or the body of an event.
