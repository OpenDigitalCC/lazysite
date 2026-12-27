---
id: SM1663
title: "SM1663: a purchase is finished over tools, with a test mode that charges nothing"
subtitle: "The payments extension gains tools for price and terms, starting a payment, its status and its confirmation, so a person's AI completes a purchase without a web page. The amount still never comes from the request."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - filed from the owner's ruling on SM1639 of 23 December 2026 (checkout as tools in the payments extension, with a no-charge test mode). All four points are ruled. Specified on 27 December 2026 with the simulated provider only; three points for the owner. Touches money: an independent review of the specification comes before any build."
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

# The design question, read at the source (27 December 2026)

Stripe's own pages were read on 27 December 2026 through a page fetch: `https://docs.stripe.com/agentic-commerce`, its shared payment token pages, `.../agentic-commerce/protocol` and the payments handler page beneath it. They were served in French; what follows is from a translation and carries no quotation.

- The buyer's AI holds the person's payment method and issues, through Stripe, a **shared payment token** for one seller. The token is limited to a currency, a highest amount and an expiry (one hour when none is given), and is used once.
- The seller charges it by creating a payment at Stripe that names the token and confirms in the same call. The seller needs a Stripe account and profile.
- A test helper at Stripe makes a token against a test card.
- The API version shown carries `.preview`, and the terms are named a preview. The pages list the United States, Canada and 31 European countries, and name no AI platform.
- Not on the pages read: what the seller answers before the buyer commits, idempotency rules, and the seller side of the other protocol Stripe names.

So the second route of the three above exists at one provider, as a preview. Meta's page (SM1662) says nothing of how a payment method is passed. **This item builds the purchase over tools with the simulated provider only**, and shapes the start so that a payment token is one more argument later. Charging a real token is a separate item, filed when the owner wants it and a platform is known to send one.

# Specification (27 December 2026)

From the rulings of 25 and 27 December, SM1662's specification and a read of main at db75a9223 by a search agent on 27 December 2026. Each code fact is re-read where it is changed. **Nothing here is built until an independent reviewer has read it and the owner has seen the report.**

## How payment works today, where this touches it

- `lazysite-pay.pl` answers a start, a status and a webhook. The start reads what is paid for from configuration (the fixed order) or from Odoo (the visitor's basket as a quotation), never an amount from the request, and answers an address on the provider's hosted page.
- The payer is `account:<name>` or `visitor:<id>`, the second from a signed cookie. The start limits count accepted starts for that payer and for the site in the last hour.
- The key sent to the provider is the attempt's id. An open attempt for the same order, payer, mode and provider is reused when amount, currency and version match.
- The status route is not bound to the payer: whoever holds the attempt's id reads `code` and `refund`, and nothing else.
- An attempt moves to paid only through `Record::apply_event`, from a signed webhook or from the sweep's own read of the provider.
- On paid, a hand-off settles the payment in Odoo and confirms the order.
- There is a provider seam (`Lazysite::Payments::Provider`, ten required methods), and Stripe is the one module behind it. The start needs a secret for the mode from the provider's slot.
- No setting says whether a visitor with no account may pay: on the web a guest always may. By the ruling of 27 December the tools follow that: a guest may.
- Lazysite sends the payer no receipt. Odoo sends its own confirmation where the site has switched that on.

## The simulated provider

A second module behind the seam, `Lazysite::Payments::Simulated`, id `simulated`.

- **It is chosen by `payments_provider: simulated` and is refused with `payments_mode: live`**, when the configuration is loaded and again at the start. A site cannot take a real order through it by setting one key.
- It makes no network call and holds no secret. The seam gains one optional method by which a provider says it needs no secret; the start asks it and otherwise behaves as today.
- A start creates the attempt as today and then decides its outcome by the setting `payments_simulated_outcome`: `paid` (the default), `failed`, or `pending` (the attempt stays in processing until the sweep's next read, then paid). The outcome is applied through `Record::apply_event` with an event of the simulator's own, as the sweep already does, so the state machine, the event markers and the audit lines are the real ones.
- **It makes no hand-off to Odoo.** No payment is recorded and no order is confirmed in Odoo for a simulated attempt; its hand-off state is `simulated` and the sweep leaves it. The visitor's basket is not ended. See the first point for the owner.
- Every answer about a simulated attempt carries `test: true` and the sentence that no charge was made, over the tools and on the web status route.
- It has no hosted page. On the web a start with this provider answers the site's own return page for the attempt.

## The tools

Four `PUBLIC` rows of the payments extension (SM1662 C1), offered only when the extension is on and the site's `mcp_public` switch is on.

```datatable
columns: Tool | Class | Arguments | Answer
widths: 3.6cm | 1.9cm | 4cm | X
bold: 1
---
`payments_quote` | read | `order` (omitted for the fixed order), `basket_key` where the site sells from a basket | seller, order reference, lines where there is a basket, total and currency, recurring charges (always none), terms and refund policy, `version`, `test`
`payments_start` | sensitive write | `version`, `key`, the same `order` or `basket_key` | `attempt`, `attempt_key`, `state`, total and currency, `test`
`payments_status` | read | `attempt`, `attempt_key` | `state`, `refund`, `test`
`payments_confirmation` | read | `attempt`, `attempt_key` | for a paid attempt only: order reference, amount and currency, when it was paid, the provider's reference, `test`
```

**The amount.** No tool has an amount or a currency among its arguments, and the schema allows no other property, so a call that carries one is refused before the handler runs. The price is read by the server as the web start reads it.

**What was approved is what is charged.** `payments_start` must carry the `version` that `payments_quote` answered. The server reads the price again; a version that differs is refused with `changed` and no attempt is made. The fixed order gains a version, a digest of its reference, amount and currency.

**Idempotency.** `key` is the caller's, 16 to 64 characters of letters, digits, `-` and `_`. The first start with a key records it against the attempt, in a file made exclusively under the start lock. A later start with the same key from the same caller answers the same attempt and its present state, and starts nothing. The same key with a different order or version is refused with `key-reused`.

**Who may read an attempt.** `payments_start` answers `attempt_key`, 256 random bits, once. The attempt holds only its digest. `payments_status` and `payments_confirmation` need both the id and the key, compared in constant time; a wrong key and an unknown id answer the same not-found. The web status route is left as it is.

**The payer.** With no account the payer is `public:` and a digest of the caller's address, so the start limits (10 for a payer and 200 for the site in an hour) count as on the web. The door's own limit for a sensitive write (SM1662 C4) applies first. A verified account is `account:<name>` as on the web.

**Confirmed means settled.** `payments_confirmation` answers only for state paid, which only `apply_event` sets. For any other state it answers the state and no reference. `payments_start` never answers "confirmed": it answers the state, and for the simulator's `paid` outcome that is paid with `test: true`.

**Seller and terms.** Two new settings, `payments_seller_name` and `payments_refund_policy` (a sentence or an address on the site). With either unset, `payments_quote` and `payments_start` are refused over the tools with a named refusal, and the web is unchanged.

**Records.** The call log's line gains `channel` (`web` or `mcp`). The attempt gains `channel`, the key's digest and the idempotency key's digest. No argument of a start is written to the audit log. A payment token, when one is later accepted, is never written anywhere.

**One start for both doors.** The start's steps move from `lazysite-pay.pl` into a module of the extension that the endpoint and the tool both call. The endpoint's answers stay byte for byte the same, held by the tests that exist.

**The basket.** `basket_key` is issued by basket tools in the Odoo extension (add, change, contact, read), which are their own item on SM1514's path and not specified here. Until they exist the tools pay the fixed order only, and that is what the pilot (SM1664) uses first.

## Order of building, each with its own test seen red first

1. The simulated provider, on the web alone: the seam's optional method, the refusal in live mode, the three outcomes, no hand-off.
2. The start as a module, with the endpoint unchanged.
3. `payments_quote`, `payments_start` with the idempotency key and the attempt key, `payments_status`, `payments_confirmation`.

Step 3 needs SM1662's steps 1 and 2. Each step is its own branch, checked by a separate verifier from the code alone; the whole build is then read by the independent reviewer before release.

## What a test must show

- `payments_provider: simulated` with `payments_mode: live` is refused at load and at start.
- A simulated start makes no network call (the transport hook records none) and no Odoo call.
- An argument named `amount` is refused. A start with a stale `version` is refused and leaves no attempt.
- Two starts with one key give one attempt; two at the same moment give one attempt; the key with another version is refused.
- Status and confirmation with a wrong key, with no key, and with an unknown id answer alike.
- Confirmation answers nothing for started, open, processing, failed, expired and refused.
- The eleventh start in an hour from one address is refused.
- Every answer about a simulated attempt says it is a test.
- With seller or refund policy unset the two tools are refused.
- The web start, status and webhook answer as before, compared whole.

## Points for the owner

1. **A simulated purchase leaves Odoo untouched.** It records no payment and confirms no order, so the pilot ends at a confirmation marked as a test and the order stays a quotation. The other choice is to confirm the order in a test Odoo, which writes to it.
2. **Charging for real over tools is a later item.** It needs Stripe's shared payment token, which the pages show as a preview, and an AI platform that sends one. Nothing in this item charges anyone.
3. **Seller name and refund policy become required for the tools.** Meta's guidelines ask for both before a commitment; a site that has not set them cannot offer the two tools.

# Not checked

- The specification at `ucp.dev`, and Stripe's seller page for retail.
- Whether any AI platform sends a shared payment token today.
- Whether the basket tools of SM1514 are built.

# Related

- SM1639, SM1662 (the public tool set), SM1664 (the pilot), SM1158, SM1480, SM1513, SM1514, SM1515, SM1587, SM1590.
