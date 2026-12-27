---
id: SM1663
title: "SM1663: a purchase is finished over tools, with a test mode that charges nothing"
subtitle: "The payments extension gains tools for price and terms, starting a payment, its status and its confirmation, so a person's AI completes a purchase without a web page. The amount still never comes from the request."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - filed from the owner's ruling on SM1639 of 23 December 2026 (checkout as tools in the payments extension, with a no-charge test mode). Four points for the owner; how a payment method reaches the provider without a web page is open. Touches money: specified and reviewed before any build."
raised: 2026-12-24
raised-by: "the lazysite dev agent, from the owner's ruling on SM1639, 23 December 2026"
area: extensions
---

# Where this comes from

SM1639, ruled by the owner on 23 December 2026: checkout as tools in the payments extension, with a test mode that makes no charge. By the owner's summary there, an AI must be able to finish every task it starts, and sending the person away to a checkout page does not meet that.

# What exists, read from the code on main (1d513962e)

- One provider, Stripe (`extensions/payments.pl:57`).
- The public endpoint `lazysite-pay.pl`: a start, a status by attempt, and a webhook checked by its signature alone.
- The server decides the price. The amount and the currency are never in the request (`lazysite-pay.pl:15`, `:307`). The order is either one fixed in configuration or read from Odoo, where the visitor's basket is a quotation and price and stock are read again at the start of payment (SM1480, SM1513).
- `payments_mode` is `test` or `live` and chooses which pair of Stripe secrets is read. Test mode is Stripe's own: it still calls Stripe.
- `extensions/payment-demo.pl` is something else: a paywall simulator, marked `demo` and unlisted.
- The extension's actions all need `manage_payments`, and none has an MCP tool.
- Idempotency: the attempt id is the key sent to Stripe; a webhook event is taken once.
- Starts are limited to 10 for each visitor and 200 for the site in an hour.
- Records: one file for each attempt, one marker for each event, a call log, and audit lines, under `lazysite/payments/`.

# What is asked

1. **Tools in the payments extension, public by SM1662's gate:**
   - price and terms for what is to be paid (read);
   - start a payment (sensitive write);
   - the status of an attempt (read, for the caller that started it);
   - the confirmation: what was paid, the reference, and where the receipt is (read).
2. **The amount is still never in the request.** A tool names what is being paid for (the fixed order, or the caller's basket); the server reads the price as it does now. A tool call that carries an amount is refused.
3. **Idempotency from the caller.** A start carries a key from the caller; the same key answers the same attempt, so an AI that retries does not pay twice.
4. **The caller that started an attempt is the only one that can read it.** How a caller with no account is recognised across calls is part of the specification (a token issued by the start, held by the AI).
5. **A test mode that charges nothing and calls no provider.** A simulated provider in the extension that walks the same attempt records, events and confirmations. It is refused when `payments_mode` is `live`, every answer says it is a test, and a reviewer's test account can run a whole purchase with it.
6. **The basket over tools,** where the site sells from Odoo: add, change, read. SM1514 (the basket as a small JSON call) is the path.
7. **The same limits and records** as the web start: the start limits, the audit lines, the call log.

# The open design question

How the payer's payment method reaches the provider when there is no web page. Three routes are visible; none is chosen here:

- A link the person opens to enter a card. That is the web page the ruling rules out.
- A payment credential the AI platform passes after the person approves. What Meta or Stripe offer for this was not read.
- A payment method the person saved on the site earlier, used under their authorisation.

The specification starts by reading the providers' and platforms' own documents on this. Until then the pilot (SM1664) runs on the test mode of point 5.

# Points for the owner

1. Whether the no-charge simulated provider is enough for the pilot, or the pilot waits for Stripe test keys (an open item of the owner's).
2. Whether guest checkout over tools is allowed, or a purchase over tools needs a customer account on the site. The dev agent recommends following the site's own setting for the web.
3. Refunds and cancellations over tools: the dev agent recommends leaving them out of this item.
4. Who reviews it. It touches money; the dev agent recommends an independent review of the specification before the build and of the build before release.

Ruled by the owner on 25 December 2026, on point 1: the pilot's test mode is a simulated provider that calls no one, and the pilot does not wait for Stripe test keys ("Simulated provider"). Points 2 to 4 are open.

Ruled by the owner on 27 December 2026, on points 2 to 4. Point 2: a guest purchase over tools follows the site's own setting for the web ("Follow the web setting"). Point 3: refunds and cancellations over tools are left out of this item ("Leave them out"). Point 4: an independent reviewer reads the specification before the build and the build before release, and the owner sees both reports before anything lands ("Independent, twice"). No point is open; the design question above is.

# Not checked

- Stripe's or Meta's documents on payments started by an AI.
- Whether the basket tools of SM1514 are built.
- How the web pay page identifies a visitor for the start limit, and whether the same identity fits a caller that is an AI.

# Related

- SM1639, SM1662 (the public tool set), SM1664 (the pilot), SM1158, SM1480, SM1513, SM1514, SM1515, SM1587, SM1590.
