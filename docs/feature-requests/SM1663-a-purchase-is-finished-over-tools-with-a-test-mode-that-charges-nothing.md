---
id: SM1663
title: "SM1663: a purchase is finished over tools, with a test mode that charges nothing"
subtitle: "The payments extension gains tools for price and terms, starting a payment, its status and its confirmation, so a person's AI completes a purchase without a web page. The amount still never comes from the request."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - filed from the owner's ruling on SM1639 of 23 December 2026. Specified on 27 December 2026, simulated provider only. An independent reviewer read it three times; the third read (28 December) found no blocker and five smaller faults, corrected in the text. The owner accepted the six points and ruled that the build starts after that read. Five steps, each verified; none is on main yet."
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

# Specification, third version (27 December 2026)

From the rulings of 25 and 27 December, SM1662's specification and a read of main at db75a9223. The first version was read by an independent reviewer on 27 December 2026, who found it not ready to build: five blockers and twenty-one further findings. The report is kept whole for the owner at `tmp/review-s1663-spec-20261227.md` in the project. The second version answered each finding; the reviewer read it the same day and found the five blockers answered, with two new blockers and nine smaller faults in the text, kept whole at `tmp/review-s1663-spec-second-read-20261227.md`. This third version makes every change that second report requires; with them in the text the reviewer would let it be built. The section "What the review changed" says where. **Nothing is built until the owner has seen both reports.**

## How payment works today, where this touches it

- `lazysite-pay.pl` answers a start, a status and a webhook. The start reads what is paid for from one of three places: the fixed order in configuration; on a site with `payments_order_binding`, an order and its token from the request (a pay link); or the visitor's basket as a quotation, found by the Odoo extension's own cookie. No amount is read from the request. It answers an address on the provider's hosted page.
- The payer is `account:<name>` (a session whose token verifies) or `visitor:<id>` from a signed cookie; the record accepts no other form. The start limits count accepted starts for that payer and for the site in the last hour, read before the start lock is taken.
- The key sent to the provider is the attempt's id. An attempt that is open for the same order, payer, mode and provider is reused when its amount, currency, stored address and, where it has one, version still hold.
- The status route is not bound to the payer: whoever holds the attempt's id reads `code` and `refund`, and nothing else.
- An attempt moves to paid only through `Record::apply_event`. Every move to paid there sets a pending hand-off and tells the Odoo basket store the order is paid, which ends the visitor's basket.
- The hand-off runs only for an attempt that has an `order_version`, which a fixed-order attempt has not.
- The webhook, the sweep and the hand-off use the provider named in the configuration, not the one recorded on the attempt.
- The sweep reads only attempts that are open with a session, older than an hour.
- There is a provider seam (`Lazysite::Payments::Provider`, ten required methods), and Stripe is the one module behind it.
- No setting says whether a visitor with no account may pay: on the web a guest always may. By the ruling of 27 December the tools follow that.

## The simulated provider

A second module behind the seam, `Lazysite::Payments::Simulated`, id `simulated`.

- **Chosen by `payments_provider: simulated`. Refused with `payments_mode: live`** at the start, by every tool and by the settings form. The configuration still loads with that pair, so the webhook, the sweep and the hand-off of earlier attempts keep running.
- **It answers on the tools only.** A web start on a site whose provider is `simulated` is refused with `payments-config`. No web visitor can complete a simulated purchase.
- **It has no webhook.** `?webhook=simulated` answers not-found before any body is read. Its `verify_webhook` refuses every delivery, its `key_ok` refuses every value and its `retrieve_payment`, which the seam requires, always refuses; it has no `retrieve_session` and no `handoff_fields`.
- It makes no network call and holds no secret. The seam gains two optional methods: one by which a provider says it needs no secret (asked by the start, by `lazysite check` and by the status line, which otherwise report missing secrets), and one by which it says its attempts are never handed off, asked once, by the start.
- A start makes the attempt and applies one event of the simulator's own through `Record::apply_event`, under the attempt's lock. The event's id is fixed for the attempt (`sim_<attempt>`), so applying it twice changes nothing, and it carries the attempt's amount and currency. The attempt does not pass through open. The check for a second payment of one order is not made for a simulated attempt.
- The outcome is the setting `payments_simulated_outcome`: `paid` (the default), `failed` or `processing`. `processing` stays in processing and never resolves; it exists to test a caller that must wait.
- **No hand-off and no basket event.** The start, which holds the provider, writes `handoff: none` on the attempt when it is made. `apply_event` reads that mark and loads no module: for an attempt with the mark it sets no hand-off record and sends no basket event; an attempt without it behaves as today. Such an attempt is not due, not late, raises no notice and no `lazysite check` failure, and is shown in the manager's list as simulated.
- **Retention.** A simulated attempt, its key file and its marker are pruned after `payments_simulated_keep_days`, 7 by default. A replay after that makes a new attempt, which for the simulator is accepted.
- Every answer about a simulated attempt carries `test: true` and the sentence that no charge was made.

## The attempt's own provider

Today's code follows the configured provider. With a second provider that becomes a fault, so, as part of this item:

- The webhook route answers for the provider named in the address, whether or not it is the one configured now, so a paid notice for an attempt made before a change is still taken. The name is matched against a fixed list the extension declares of providers that have a webhook, before any module is loaded; any other name answers not-found. A delivery is accepted by its signature alone, as today.
- The sweep and the hand-off choose the module from each attempt's `provider`, and skip with a logged line an attempt whose module cannot do the step. The hand-off of an earlier provider's attempt uses the site's present postings; that is intended.
- No start is refused because another provider's attempts are unfinished: with the two changes above nothing is stranded, and such a refusal would hold for ever on any site that once took a fixed-order payment. `lazysite check` warns, with the count, while the configured provider is `simulated` and attempts of another provider are open or in processing.

## The tools

Four `PUBLIC` rows of the payments extension (SM1662 C1), offered only when the extension is on and the site's `mcp_public` switch is on. On the control API all four are refused with a named refusal: they are tools only.

```datatable
columns: Tool | Class | Arguments | Answer
widths: 3.6cm | 1.9cm | 3.4cm | X
bold: 1
---
`payments_quote` | read | none | seller, order reference, total and currency, recurring charges (always none), refund policy, `version`, `test`
`payments_start` | sensitive write | `version`, `key` | `attempt`, `state`, total and currency, `test`
`payments_status` | read | `attempt`, `key` | `state`, `refund`, `test`
`payments_confirmation` | read | `attempt`, `key` | for a paid attempt only: order reference, amount and currency, when it was paid, the reference, `test`
```

**What they pay.** The fixed order only. On a site with `payments_order_binding` the quote and the start are refused with `no-basket-tools`, and no tool has an `order` or a basket argument, until basket tools exist (SM1514's path, their own item).

**The amount.** No tool has an amount or a currency among its arguments, and the door refuses an argument a tool does not declare before the handler runs.

**Shapes.** The door checks names only, so the handler checks every argument: a string, of the stated length and characters, and nothing else. A handler never dies with an argument in its message.

**The key.** `key` is the caller's own, made from at least 128 random bits: 32 to 64 characters of letters, digits, `-` and `_`. The tool's description says so; the server can check only its shape. It is the idempotency key and the only credential for the attempt. **No secret is issued in an answer.** The attempt holds the key's digest under the extension's own secret, each use of that secret with its own prefix, and a secret that cannot be read refuses the call and is never made anew; `payments_status` and `payments_confirmation` need the attempt's id and the key, compared in constant time. A wrong key, an unknown id, an attempt made on the web and an unreadable record all answer the same not-found. The key is not bound to an address: a retry from another address with the same key reaches the same attempt.

**The order of a start,** which is what makes a retry safe:

1. The shapes.
2. A lock chosen by the key's digest from the fixed 64 start locks, held to the end. No file is made for a key before the limits are passed.
3. The key's file, `lazysite/payments/idem/<digest>`, mode 0660, which holds the attempt's id, its `quote_version`, its amount and its currency. If it exists the call is a replay. The `version` sent is compared with the one in the file: a different one is `key-reused`. An equal one answers the attempt recorded there, in its present state, **whatever has changed since** (price, seller, limits, configuration), writes no accepted line and counts against none of the payment limits; the door's own limit (SM1662 C4) still counts the call. If the attempt is absent or still started (a crash), it is made or resumed with the id, amount and currency in the file, never a price read afresh, and the simulator's event applied again. `new_attempt` gains an id argument for this.
4. Only for a new key: the provider and mode checks, seller and refund policy set, the price read, `version` compared (a difference is `changed`), the limits counted and the accepted line written under one lock for the whole site (the call record's own), then the key file written with a new attempt id, the attempt made, the event applied.

**The version** is a digest of the provider, the mode, the seller, the refund policy, the order reference, the amount and the currency: what the person was shown. It is kept on the attempt as `quote_version`. It is never stored as `order_version`, so the hand-off rules for fixed-order attempts on a Stripe site do not change.

**The payer and the limits.** The payer is `public:` and 16 hex characters of a keyed digest (the extension's visitor secret) of the caller's address, an IPv6 address taken by its /64. The record's payer form is widened to accept it. Limits, all counted under the lock: 10 an hour for a payer; and a count for the tools of their own, `payments_tools_rate_per_hour`, 200 by default, so that tool callers cannot stop web checkouts and the reverse: the web's count leaves out lines whose channel is `mcp`, and the tools' count takes only those. Only a new attempt counts. A verified account that calls is treated as the same public payer: an account over tools is an agent's, not a customer's. Many people behind one address share the 10; see the points for the owner.

**The state answered** is the page's code (paid, processing, failed, expired, refused), not the raw state. On `failed` the answer says a new start needs a new key; on `processing` it says to ask again, no more than once in five seconds.

**Confirmed means settled.** `payments_confirmation` answers only for paid, which only `apply_event` sets, and otherwise the state with no reference. The reference is the attempt's id.

**Refusals.** `rate`, `busy` and `unavailable` say they may be retried (SM1662 C8); `changed`, `key-reused` (the key with another version), `payments-config`, `no-basket-tools`, the seller refusal and extension-off do not. With the extension or the `mcp_public` switch turned off in the middle of a purchase, the tools are gone and the attempt keeps its state; it is readable again when they return.

**Seller and terms.** Two new settings, `payments_seller_name` and `payments_refund_policy`. With either unset the quote and the start are refused over the tools.

**Records.** The call log's field set gains `channel`; a test shows the accepted line is written with it, since a line with an unknown field is dropped and the limit with it. The attempt gains `channel`, `quote_version` and the key's digest. The audit line's actor for the simulator's event is `simulated`. No argument of a start is written to the audit log or to an error line.

**The web route and tool attempts.** For an attempt whose channel is `mcp` the web status route answers exactly what it answers for an id that does not exist, byte for byte. Every other web answer is unchanged.

**One start for both doors.** The start's steps move into a module of the extension that takes the payer, the address, the scheme and the host as arguments and returns data. Reading the body, `post_guard`, every cookie, the redirect, the timing phases and the printing stay in the endpoint. Over the tools no cookie is read and no return address is built. Before the move, a first commit captures the endpoint's whole answers for the existing cases, since today's tests compare only the status and the kind; the move then holds them byte for byte.

## Core: one more generic change (recorded in SM1662 as C8)

The MCP door marks every refusal as not to be retried unless its kind is in a fixed list. A handler's refusal may say it is retryable, and the handler's value wins over the door's own. It names no extension.

## Order of building, each with its own test seen red first

1. The endpoint's whole answers captured.
2. The attempt's own provider: webhook, sweep, hand-off.
3. The simulated provider: the two optional seam methods, the refusals, the outcomes, no hand-off, no basket event, retention, `lazysite check`.
4. The start as a module.
5. The four tools. Needs SM1662's steps 1 and 2 and C8.

Each step is its own branch, checked by a separate verifier from the code alone; the whole build is read by the independent reviewer before release.

## What a test must show

- The simulator's module loads through the seam. `simulated` with `live` is refused at the start, by the tools and by the settings form, and leaves a Stripe webhook answering. A web start with `simulated` is refused. A POST to `?webhook=simulated` changes nothing, and `?webhook=` with the name of another module of the extension loads nothing.
- A simulated start makes no network call and no Odoo call, sets no hand-off, leaves a basket record alone, raises no late notice and no check failure, and is pruned after its days.
- With `simulated` configured and a Stripe attempt open, Stripe's signed paid notice for that attempt is still taken and gets its hand-off record; the sweep and the hand-off never ask the simulator about it. A site with a paid fixed-order Stripe attempt can start a simulated purchase. A paid event for an attempt whose module is absent keeps its hand-off.
- An argument named `amount` is refused; an argument of the wrong type is refused.
- A stale `version` is refused and leaves no attempt and no key file.
- One key twice gives one attempt; twice at one moment gives one; from a second address gives one, and status then works from that address; after a price change it still answers the first attempt; after a crash between the key file and the attempt it gives one paid attempt, at the price in the key file even when the price has changed.
- The key with another version is `key-reused`. A replay writes no accepted line.
- Status and confirmation with a wrong key, an unknown id and a web attempt's id answer alike; the web status answer for a tool attempt equals the answer for an absent id, byte for byte.
- Confirmation answers no reference for any state but paid.
- The eleventh new start in an hour from one address is refused; two with different keys at one moment at nine give one accepted; web starts are not counted against the tools' count, nor tool starts against the web's.
- On a site with an order binding the quote and the start are refused.
- The four are refused on the control API.
- On a Stripe site a fixed-order attempt's hand-off behaviour is unchanged.
- The web start, status and webhook answer as captured.

## What the review changed

By the report's finding numbers. 1 and 11: no secret is issued; the caller's key is the credential and is not bound to an address. 2 and 16: the order of a start, the replay first, the crash case. 3: the attempt's own provider. 4, 17 and 18: `processing` never resolves; no hand-off record and no basket event; check, notice, list and prune. 5: no webhook. 6 and 7: `quote_version`, and what it covers. 8: the payer's digest, the record's payer form, the call line, the tools' own count, counting under the lock. 9 and 21: fixed order only, as a point for the owner. 10: the web route refuses tool attempts. 12: C8. 13, 14 and 15: the module's edges, the captured answers, the web unchanged. 19: tools only. 20 and 24: shapes and error lines. 22 and 25: the corrected account of today's code, the state answered, the refusals. 23: tools only, not the web. 26: settled above.

By the second report's numbers. N1: a `retrieve_payment` that refuses. N2: the refusal removed, a warning kept. N3: the mark on the attempt. N4: the fixed list. N5: a point for the owner, and the tool's description. N6: the version compared on a replay; the key file's contents. N7: the pair refused at the start, not at the load. N8: one lock for the counts. N9: the absent id's answer. N10: the two counts kept apart. N11: the door's limit, the secret's prefixes, the present postings.

## Points for the owner

1. **A simulated purchase leaves Odoo untouched.** No payment is recorded, no order confirmed and no basket ended. The pilot ends at a confirmation marked as a test.
2. **The tools pay the fixed order only, for now.** A purchase from an Odoo basket over tools needs basket tools, which are their own item. The pilot on a shop site therefore either uses a fixed order or waits for them.
3. **Charging for real over tools is a later item.** It needs Stripe's shared payment token, shown as a preview, and an AI platform that sends one.
4. **Seller name and refund policy become required for the tools.**
5. **The payer is the caller's address.** A hosted assistant's users may share one, and then share ten starts an hour. The figure is the operator's to raise.
6. **The caller's key is the whole protection of an attempt.** With no sign-in there is nothing else to bind an attempt to. The key is held in the assistant's conversation, and its strength is the caller's: two callers that sent the same weak key would see one attempt. The server can require its length, not its randomness.

# Ruled on 28 December 2026, and the third read

Ruled by the owner: the six points for the owner of the third version are accepted ("Accept all six"); and the reviewer reads the third version, then the five steps are built, each verified, and the owner sees all three reports before anything lands ("Third read, then build").

The reviewer's third read, 28 December 2026, kept whole at `tmp/review-s1663-spec-third-read-20261228.md` in the project: all eleven points of the second report hold, no blocker, five smaller faults. It could not check the public door, its limit or C8 against code, since SM1662 was not on main when it read. The corrections below are part of the specification and the build follows them.

- **S1, the lock for the counts.** The text above puts the limits and the accepted line "under one lock for the whole site (the call record's own)". `record_call` takes its own exclusive lock on the call record through a second handle, so a start that held it would wait on itself, and the prune replaces the file, so the lock would not exclude. The counts and the accepted line are instead taken under a lock file of their own in the extension's storage, held from the count to the written line.
- **S2, `simulated` with `live`.** "Refused by every tool" yields to the replay rule: a replay of a key answers the attempt recorded, whatever the configuration now is. A new start, the quote, and a status or confirmation of an attempt that is not a replay's are refused.
- **S3, the key file names its provider.** The key file also holds the attempt's provider, and the prune after `payments_simulated_keep_days` removes only a key file whose provider is `simulated`.
- **S4, the secret.** A secret that does not exist yet is made once, as the extension makes its other secrets; a secret that exists and cannot be read refuses the call and is never replaced.
- **S5, when it was paid.** The confirmation's time is the paid event's own time, never the attempt's last change.

# Not checked

- The specification at `ucp.dev`, and Stripe's seller page for retail.
- Whether any AI platform sends a shared payment token today.
- Whether the basket tools of SM1514 are built.

# Related

- SM1639, SM1662 (the public tool set), SM1664 (the pilot), SM1158, SM1480, SM1513, SM1514, SM1515, SM1587, SM1590.
