---
id: SM1158
title: "SM1158: a site takes a card payment, and Odoo is told what was paid"
subtitle: "The plan for L6: a payments extension with a provider seam, Stripe first, through Stripe's hosted Checkout. The site starts the payment for an Odoo quotation, receives Stripe's signed webhook once, and hands the facts to Odoo through a named OOM operation. Odoo stays private and does the accounting."
brand: plain
standard-margins: true
status: partial
raised: 2026-10-17
raised-by: "release manager, 2026-10-17 (L6, via the OOM agent)"
area: payments
status-note: "PARTIAL. S0-S4 shipped in 0.17.3, S5-S7 in 0.17.11; n962 runs pay.settle with the order's token kept. Branches claude/the-payments-path-is-timed-and-watched (hand-off on demand, Payments page) and claude/the-shop-uses-boom-0-62 (stock check at paid, staff pay link). To come: the shop18 run (ruling 348, below) and the edge proof with test keys, written in docs/MANUAL-CHECKS.md (SM1635), not run."
---

# The request

L6, filed 2026-10-17 by the OOM agent at the owner's request for the expected
e-commerce project (`lazysite/inbox/2026-10-17-L6-taking-a-payment-stripe-first.md`):

> An e-commerce shop will be a lazysite site, with Odoo behind it through the
> Odoo extension and OOM.
> - **Payments:** Stripe first, others later.
> - **Perl has payment-provider modules**, so taking the payment may be
>   lazysite's part.
> - **All accounting and reconciliation stay in Odoo.** The owner will specify
>   the account postings.
>
> A way for a site to take a payment and hand the facts to Odoo:
> 1. **Start the payment** with the provider (for Stripe, a Checkout Session or a
>    Payment Intent) for an order the site knows (an Odoo quotation, by
>    reference).
> 2. **Receive the provider's webhook**, verified by its signature, idempotent (a
>    webhook delivered twice is applied once), and recorded.
> 3. **Hand the result to Odoo** through a named OOM operation: the order
>    reference, amount, currency, the provider's payment id and fees. The posting
>    itself is the owner's to define, made in Odoo by OOM.

It asked five questions: where the payment code lives, how the secrets are
stored, where card data goes, which Perl modules, and Odoo's own
`payment_stripe` as the alternative. OOM's side is
`/srv/projects/odoo/oom/inbox/2026-10-17-ecommerce-project-expected.md`: a basket
is an Odoo quotation, confirmation reserves stock, the invoice is posted and the
payment registered and reconciled in Odoo, every operation through OOM.

# What exists today (2026-10-17)

Read from the code on `main` at b9611fe5a.

1. **A paywall that trusts a header, and no payment.** A page whose front
   matter says `payment: required` is served `402` with an x402
   `X-Payment-Response` unless the caller is in a bypass group or the request
   carries `X-Payment-Verified: 1` (`lazysite-processor/gates.pm:34`
   `peek_payment`, `:46` `check_payment`, `:91` `serve_402`). The header is
   believed only from a trusted proxy: `apply_trust_gate` strips
   `HTTP_X_PAYMENT_*` and the custom `payment_header_*` names otherwise
   (`lazysite-processor.pl:578-662`). Proof of payment is delegated upstream
   (`starter/docs/payment.md:17-19`, `:131-152`). Nothing in lazysite talks to a
   payment provider, keeps a payment record or knows an order.
2. **A demo, and only a demo.** `plugins/payment-demo.pl` simulates an x402
   payment with an HMAC-signed cookie, `lazysite_payment_demo`, for one hour
   (`:2-5`, `:76-77`, `:109-127`). It is `unlisted` (`:45-48`) and says it is
   not for production.
3. **`Lazysite::Egress` is the outbound policy, not the transport.** It answers
   "may this caller cause this callee to be invoked" (`lib/Lazysite/Egress.pm:87`
   `may_invoke`, the three modes at `:57`) and "has this happened too often"
   (`:158` `within_caps`, an uncountable axis refuses). Its header says the
   transport and the credentials are elsewhere (`:33-42`). The transport an
   operator-chosen destination uses is the connector's `LWP::UserAgent` with
   `max_redirect => 0` and a `max_size` cap
   (`lib/Lazysite/Manager/Connectors.pm:765-770`, the reasons at `:720-764`);
   `Lazysite::Fetch` is the SSRF-guarded one for content-chosen URLs
   (`lib/Lazysite/Fetch.pm:45-48`). `libwww-perl` is a Recommends of the
   engine package, not a Depends (`debian/control:28-34`).
4. **How an extension secret is stored.** The Odoo connection user's key:
   one file per account under `lazysite/odoo/keys/`, written through a 077 umask
   to a temporary file and renamed into place, so it is 0600 from the moment it
   exists, in a 0700 directory (`lib/Lazysite/Odoo/Secret.pm:57-82`); one line,
   printable, at most 512 characters (`:59-65`); never returned or logged;
   `has_key` answers 1, 0 or undef when the file exists and cannot be read
   (`:38-52`). The connector secrets are one 0600 JSON beside the store, set on
   their own and never listed, `has_secret` three-state
   (`lib/Lazysite/Manager/Connectors.pm:263-280`, `:328-346`).
   `Lazysite::Odoo::Secret`'s paths are Odoo's (`:27`); nothing generic exists.
5. **The Odoo extension (SM747), built.** One function sends,
   `Lazysite::Odoo::call` (`lib/Lazysite/Odoo.pm:733`), after the gate (`:454`),
   with one fixed-field line per call in `lazysite/odoo/calls.jsonl`
   (`record_call`, `:318`). A binding is a handler of type `odoo`: `operation`,
   `params`, `fixed`, `visitor_param`, `modes`, `apply`
   (`confirm`|`immediate`), per-visitor and per-binding caps
   (`lib/Lazysite/Handlers.pm:282-326`). A public write applies unattended only
   when the binding says `apply: immediate` (SM747 Q1). The visitor key is 256
   server-minted bits in an `HttpOnly; SameSite=Strict` cookie, signed; the CSRF
   token is an HMAC of it (`lib/Lazysite/Odoo/Visitor.pm:88-129`). The page
   endpoint `lazysite-odoo.pl` checks the visitor token or the session token on
   every POST (`:237-261`) and caps a body at 64 KB (`:176-178`); the extension
   declares it in `owns.endpoints` (`plugins/odoo.pl:83-95`). The scheduled
   mode exists, and a form runs a binding as `public` (`Handlers::_to_odoo`).
6. **Forms and outcome codes (SM1124).** A no-JS form post is answered `303`
   back to the same-site page it came from, carrying a code, never a sentence
   (`plugins/form-handler.pl:1541-1559` `_redirect_back`; the tables
   `%OUTCOME_SAID` `:114`, `%REFUSAL_SAID` `:133`). The processor holds the same
   wording (`lazysite-processor/forms.pm:608` `_form_outcome_banner`, `%REFUSED`
   `:659`), and t/lint/156 keeps the two in agreement. The form handler
   redirects only to the site's own page; it has no outcome that sends a
   visitor to another host.
7. **CSRF.** The manager API's gate is `Lazysite::Manager::Csrf::csrf_refusal`
   (`lib/Lazysite/Manager/Csrf.pm:32`), a session-bound token on every POST;
   public endpoints use the visitor-bound token of fact 5.
8. **No inbound webhook receiver exists.** Nothing in `lib/`, `plugins/` or the
   CGIs accepts a signed call from a third party; connectors and the Odoo
   extension only call out. The daemon runs engine jobs that retry outside a
   request, for example the notification outbox
   (`lib/Lazysite/Daemon/Jobs.pm:230` `notify_outbox`).
9. **OOM has no payment operation (tree 0.28, read 2026-10-17).** The Documents
   pack has `sale.confirm`, `sale.cancel`, `account.post`, `account.draft`,
   `account.cancel` (`Odoo/Ops/Documents/`); there is no behaviour file for any
   payment model (`behaviours/`), so `core.wizard` cannot reach
   `account.payment.register` yet, as OOM's own note says.
10. **Perl modules on this host** (`perl -MModule -e1`, and the trixie package
    lists in `/var/lib/apt/lists/`, read without network):

    | Module | Here |
    |---|---|
    | Net::Stripe, Business::Stripe, WebService::Stripe, Stripe | not installed; **no Debian trixie package** (main lists 4,270 `lib*-perl` packages, none for Stripe; the only Stripe client packaged is `python3-stripe`) |
    | Business::OnlinePayment | not installed |
    | Digest::SHA | 6.04 (core) |
    | HTTP::Tiny | 0.088 (core) |
    | LWP::UserAgent, LWP::Protocol::https | 6.78, 6.14 (`libwww-perl`, already a Recommends) |
    | IO::Socket::SSL | 2.089 (already a Recommends) |
    | JSON::PP | 4.16 (core) |

# Rulings

The release manager, 2026-10-17: "all rulings accepted". The Proposed column is
the ruling.

| Ref | L6's question | Proposed (ruled) |
|---|---|---|
| R1 | Where the payment code lives | **A payments extension**, `plugins/payments.pl`, a contract extension born off like the Odoo one, with **a provider seam**: one module per provider behind one interface. Stripe is the first and only provider in this filing. |
| R2 | Secrets | **Stored as the extension secrets are**: each in its own 0600 file, written alone through a 077 umask and renamed into place, in a 0700 directory, never listed, returned or logged, `has_secret` answering 1, 0 or null (fact 4). |
| R3 | Customer card data | **Stripe Checkout, hosted.** The visitor is sent to Stripe's page and back. No card number, expiry or security code ever reaches the site, in a request, a log or a record. Stripe Elements (fields on the site's own page) is not used. |
| R4 | Which Perl modules | **A small direct client**, over core and already-recommended modules: `Digest::SHA` for the webhook HMAC, `JSON::PP`, and the connector's `LWP::UserAgent` shape for the calls out, gated by `Lazysite::Egress`. No CPAN Stripe client: none is packaged for Debian (fact 10), and the site needs four calls and one signature check. |
| R5 | Odoo's own `payment_stripe` | **Lazysite takes the payment and hands the facts to Odoo through a named OOM operation**, so Odoo stays private. The trade-off is below. |

## R4 in detail: what "over `Lazysite::Egress`" means here

`Lazysite::Egress` decides *who may cause* a call and *whether a cap is
reached*; it sends nothing (fact 3). So the client is three parts:

- **the gate**: every call out asks `Egress::may_invoke` with the mode the
  caller *is* (`public` for a visitor starting a payment, `scheduled` for the
  hand-off job) and `Egress::within_caps` with counts from the payments record;
- **the transport**: an `LWP::UserAgent` built as the connector's is, with
  `max_redirect => 0`, a `max_size` cap and a timeout, to one destination the
  provider module declares (`https://api.stripe.com`), never configurable from a
  page or request; a test injects a transport instead (the test plan);
- **the signature check**, which needs no network: Stripe's `Stripe-Signature`
  header carries a timestamp `t` and one or more `v1` signatures; each `v1` is
  HMAC-SHA256, hex, of `"<t>.<raw body>"` under the endpoint's signing secret.
  The check compares with `Lazysite::Util::const_eq` against every `v1` (more
  than one is present while a secret is being rolled) and refuses a `t` outside
  a tolerance, default 300 seconds either way, configurable 60 to 600.

*The Stripe particulars in this filing (header format, endpoints, event names,
key prefixes, the 300-second tolerance Stripe's own libraries default to, the
retry on a non-2xx answer) are from Stripe's published API and were not
re-checked here, because this host has no network. S2 checks each against
Stripe's documentation before code is written, and the fake Stripe's fixtures
are taken from it.*

**No API version pin** *(design choice)*: the client reads only the fields
it needs and refuses, by name, an answer missing one, so a change to the account's
default version shows as a named refusal and never as a wrong amount.

## R5 in detail: the trade-off against Odoo's `payment_stripe`

| | Lazysite takes the payment (ruled) | Odoo's `payment_stripe` |
|---|---|---|
| Odoo on the public network | No. Odoo is reached only by OOM from the site's host | Yes: Stripe's webhook must reach Odoo's route |
| Who receives and verifies the webhook | Lazysite (S4) | Odoo |
| Where the attempt's record lives | Lazysite's payments record; Odoo gets the outcome | Odoo's `payment.transaction` |
| What lazysite must build and keep | The client, the webhook endpoint, idempotency, the record, the hand-off retry (S1-S7) | A start call through OOM and a return page |
| Odoo's own payment flow (transaction states, provider settings in Odoo) | Not used; what Odoo records is what A2 posts, to the owner's postings | Used as Odoo ships it |
| A second provider later | A second provider module behind the seam | Odoo's module for that provider, if one exists |

The cost of R5 is that lazysite owns code Odoo already has. The gain is the
plan's condition that Odoo stays private, and one place (the site) where a
visitor's payment, its CSRF, its caps and its audit are handled the way every
other public write is.

# The design

The choices below that the rulings do not settle are marked *(design choice)*.

## The shape

```
visitor ──POST start──▶ lazysite-pay.pl ──A1 (read)──▶ OOM ──▶ Odoo
                          │  amount from Odoo, never from the request
                          ├──create Checkout Session──▶ Stripe
visitor ◀──303 to Stripe's hosted page
visitor ──pays on Stripe──▶ Stripe
Stripe ──POST webhook (signed)──▶ lazysite-pay.pl ── verify, record once, 200
daemon job payments-handoff ──retrieve payment + fees──▶ Stripe
                            ──A2 (write, idempotent)──▶ OOM ──▶ Odoo posts
visitor ◀── return page shows the state from the record
```

## The extension and its configuration (S1)

`plugins/payments.pl`: a contract extension, born off, declaring
`owns.endpoints => ['lazysite-pay.pl']`, its config keys, and no `storage`
(as the Odoo extension, for the same reason: the store holds secrets and money
records that a site package must not carry). Config in `lazysite/payments.conf`
*(design choice)*:

| Key | Meaning | Default |
|---|---|---|
| `payments_provider` | the one provider in use | `stripe` |
| `payments_mode` | `test` or `live` | `test` |
| `payments_return_page` | the site page Stripe sends the visitor back to | `/payment` |
| `payments_signature_tolerance` | seconds, 60-600 | 300 |
| `payments_rate_per_visitor_hour` | payment starts per visitor key per hour | 10 |
| `payments_rate_per_hour` | payment starts per site per hour | 200 |
| `payments_order_binding` | the Odoo binding (type `odoo`) that answers A1 | none |
| `payments_handoff_binding` | the Odoo binding that runs A2 | none |
| `payments_keep_days` | how long attempt records are kept | 400 |

Configuring it, and setting its secrets, needs a new capability,
`manage_payments` *(design choice: where the money goes and who holds the keys
is authority of its own; the Odoo extension uses `manage_connectors` and planned
`manage_odoo` for the same reason)*. Operator-only by default.

## Secrets, and test against live (S0, S1)

Four secrets for Stripe, each its own file under `lazysite/payments/keys/`:
`stripe-test-secret.key`, `stripe-test-webhook.key`, `stripe-live-secret.key`,
`stripe-live-webhook.key`. **S0 moves the file mechanics of
`Lazysite::Odoo::Secret` into one shared module** (`Lazysite::SecretFile`:
`has`, `set`, `clear` over a directory and a name), used by the Odoo extension
unchanged in behaviour and by this one, so there is one copy of the 0600
discipline *(design choice: the pre-stable rule against debt; the second copy is
the alternative refused)*.

- `payments-status` (the configuration without any secret, `has_secret` per
  file three-state, the mode, the last webhook seen per mode),
  `payments-secret-set` (`mode`, `kind` = `secret`|`webhook`, `secret`),
  `payments-secret-clear`. POST-only, `manage_payments`, control API only. No
  MCP twin, as for the Odoo key: setting a credential is an operator act.
- **The key's prefix must match its slot** *(design choice)*: a `test` secret
  key must start `sk_test_` or `rk_test_`, a `live` one `sk_live_` or
  `rk_live_`, a webhook secret `whsec_`. A key in the wrong slot is refused by
  name at set time, and again at use, so a live key never runs in test mode
  and the reverse. A restricted key (`rk_`) is recommended in the docs, with the
  permissions the four calls need.
- **Switching `payments_mode`** changes which pair is read, and nothing else;
  attempts carry the mode they were made in, and a webhook is checked against
  the secret of the attempt's mode.
- A `live` mode on a site served over plain `http://` is refused, and the
  health check names it.

## The record (S3)

One record per **attempt** (a visitor pressing Pay once for one order), in
`lazysite/payments/attempts/<id>.json`, written under a lock *(design choice: a
file per attempt, as the Odoo plans are; the data extension's tables are the
alternative, refused because a payment record is engine state and not site
content)*.

| Field | Holds |
|---|---|
| `id` | 128 random bits, hex; the attempt's name everywhere, and Stripe's `client_reference_id`, `metadata.lazysite_payment` and `Idempotency-Key` on the create call |
| `provider`, `mode` | `stripe`, `test`\|`live` |
| `order_ref` | the Odoo order reference, as A1 answered it |
| `amount`, `currency` | integer minor units and the ISO code, **from A1, never from the request** |
| `actor` | `visitor:<hash>` or `account:<name>`, as the Odoo call record writes it |
| `session_id`, `payment_id` | the Checkout Session and the PaymentIntent ids |
| `url`, `refusal` | *(added by S3)* the address of the session's hosted page, kept so a second start for the same payer and order is sent to the same page; and, on a `refused` attempt, the kind of the refusal |
| `state` | `started` → `open` → `paid` \| `processing` \| `failed` \| `expired`; `refused` when the start was refused before Stripe was called |
| `events` | each applied event: id, type, `created`, received-at |
| `fees` | from the job's retrieve: `fee`, `fee_currency`, `net`, the balance transaction id |
| `handoff` | `pending` \| `done` \| `failed`, attempts, the last refusal kind, what A2 answered |
| `flags` | `amount-mismatch`, `second-payment` (below) |

It holds **no card data** (none reaches the site) and no customer name, email
or address *(design choice: the customer's details are Odoo's partner, and
Stripe's own record is Stripe's)*.

**Idempotency is keyed on the provider's event id.** Applying an event begins
with an exclusive create (`O_CREAT|O_EXCL`) of
`lazysite/payments/events/stripe/<event id>`. The file system makes that atomic,
so two deliveries of one event, even at the same instant in two processes,
apply once: the second finds the marker, records `duplicate`, and answers 200.
The hand-off is idempotent a second time on Odoo's side, keyed on the provider
payment id (A2), so a retried hand-off cannot post twice either.

One fixed-field line per event and per call out in
`lazysite/payments/calls.jsonl` (`at id attempt actor ip provider mode kind
event_type phase outcome ms`, the sink refusing any other key, as
`Lazysite::Odoo::record_call` does), and one `payment` line per state change in
the shared audit trail. Never a secret, a signature, or the body of an event.

## Starting a payment for an Odoo quotation (S4, S5)

The page endpoint, `lazysite-pay.pl` *(design choice: its own endpoint, as
`lazysite-odoo.pl` is, so the webhook's unauthenticated door is not a branch of
an endpoint with a session-authenticated one)*:

`POST ?start=1 {order}` with the visitor token (or the session token for a
signed-in account), as the Odoo endpoint's POSTs are:

1. CSRF: the visitor-bound or session-bound token, refused as `csrf`.
2. Caps: per visitor key and per site, `Egress::within_caps`, `429` (`rate`).
3. **The order and the amount come from Odoo.** The endpoint runs the
   `payments_order_binding` (an `odoo` binding, A1) through
   `Lazysite::Odoo::call`. Which order a visitor may pay is the binding's: for a
   basket, the binding's `visitor_param` gives the visitor's own quotation and
   `order` is not needed; for an order reached by link (a quotation sent by
   email), the reference travels with the access token Odoo's portal gives
   that order, and A1 answers only when both match. A visitor can therefore
   pay only an order Odoo says is theirs. Anything else is `not-found`.
4. The answer must say the order is payable, with an amount above zero and a
   currency; otherwise `refused` with a code (below).
5. **One open attempt per order** *(design choice)*: an open attempt for the
   same order and amount is reused (the visitor is sent to the same Stripe
   page); for a changed amount the old session is expired at Stripe first.
6. The attempt is written (`started`), the Checkout Session is created
   (`mode=payment`, one line for the order total, `client_reference_id` and
   `metadata.lazysite_payment` = the attempt id, `success_url` and `cancel_url`
   = the return page with `?payment=<attempt id>`, `Idempotency-Key` = the
   attempt id), and the attempt becomes `open` with the session id.
7. The answer is `303` to the session's URL for a no-JS post, or
   `{ ok: 1, url }` for the browser helper. **The URL is the one Stripe
   returned, and its host must be one the provider module declares**
   (`checkout.stripe.com`); anything else is refused, so the endpoint can never
   be made to redirect a visitor to a host of the request's choosing.

**A binding or a form.** Both, over the same start call:

- the browser helper gains `data-ls-pay` (a button; the order ref from
  `data-ls-pay-order` when there is one), in the helper the Odoo extension
  already loads (`/assets/lazysite-odoo.js`);
- a native `:::form` posts to the endpoint's start route without JavaScript.
  The form handler's `_redirect_back` stays same-site only; the start route is
  the one place a visitor is sent off-site, and only to the provider's
  declared host (step 7).

**The return page shows the record, never the query.** `?payment=<attempt id>`
names the attempt (128 bits, unguessable); the page shows its state as a
**code**, with the wording owned by the page, in the SM1124 shape: `paid`,
`processing`, `cancelled`, `expired`, `failed`, `refused`, `unknown`. Stripe
sending the visitor to `success_url` proves nothing: until the webhook has
arrived the page says `processing` and the helper polls `GET ?status=<id>`.
A crafted `?outcome=` or any other text in the query is never printed.

## The webhook endpoint (S4)

`POST lazysite-pay.pl?webhook=stripe`: **public, with no session and no
CSRF token, authenticated by the signature alone.**

1. The raw body is read whole, byte for byte, before anything parses it, up to
   256 KB *(design choice)*; larger is `413`.
2. The provider module verifies `Stripe-Signature` against the webhook secret of
   each mode that has one (R4 detail). Missing, malformed, wrong or outside the
   tolerance: `400`, one line in the call record naming which, no audit line,
   nothing else written.
3. JSON decode; the event's `livemode` must match the mode whose secret
   verified it, else `400` and named.
4. The exclusive create of the event marker. Already there: `200`,
   `duplicate`, nothing applied.
5. The event's object must name an attempt this site made
   (`metadata.lazysite_payment` / `client_reference_id`) in that mode; an
   event for anything else is recorded `unknown-attempt` and answered `200`, so
   Stripe stops retrying a delivery that will never apply.
6. The events applied: `checkout.session.completed` with `payment_status=paid`
   → `paid`; with `unpaid` (a delayed method) → `processing`;
   `checkout.session.async_payment_succeeded` → `paid`;
   `checkout.session.async_payment_failed` → `failed`;
   `checkout.session.expired` → `expired`. Any other type is recorded `ignored`
   with its type and answered `200`; refunds and disputes arrive this way and
   are seen in the record (below).
7. A `paid` attempt whose session amount or currency differs from the attempt's
   is flagged `amount-mismatch`; a second attempt paid for an order that already
   has a paid attempt is flagged `second-payment`. Both are handed to Odoo as
   what happened (money was taken), with the flag, and shown to the operator.
8. `paid` sets the hand-off `pending`. The webhook answers `200` without calling
   Odoo: Stripe gets a fast answer, and Odoo being down cannot make Stripe
   resend.

Every write is under the attempt's lock, and the marker is created before the
attempt is changed, so a crash between the two leaves an event recorded and the
attempt unchanged; the hand-off job's retrieve (below) reconciles it.

Two starts by one payer take turns (ruling 281): a start holds an exclusive flock,
one of 64 files chosen by the payer's hash, from before the open-attempt scan until
its attempt is opened or refused, so the second finds the first's attempt and reuses
it; the wait is 10 seconds, after which the start is refused (`unavailable`, `busy`),
never run unlocked. A call whose signature is missing or bad writes a record line of
at most 64 bytes of printable ASCII per field. A site-wide start cap is not built.

### What S3 and S4 built, and what they decided (n870d)

- **The fixed order.** Until S5 the start route pays for one order whose reference, amount and
  currency are `payments_order_reference`, `payments_order_amount` and `payments_order_currency` in
  `payments.conf` (all three or none; none is a configuration fault, 503). A request may name that
  reference or none; any other is `not-found` (T14). The amount and the currency are never read
  from a request (T11).
- **One open attempt per order AND PAYER.** The filing says one per order; for a fixed order that
  every visitor pays, one session for everyone would send visitor B to visitor A's page, so an open
  attempt is reused only for the same actor (the visitor hash or the account), order, mode and
  provider, with the same amount and currency. A changed amount expires the old session at the
  provider first; if that fails the start is refused, so two are never open for one payer.
  The record gained `url` (the session's hosted page, kept for the reuse) and `refusal`.
- **The cancel flag.** `cancel_url` carries `cancelled=1`; the status route answers `cancelled`
  for an attempt in `started` or `open` only, and never changes the record.
- **Return URLs** are built from the pinned `site_url` (never the request's Host); without one a
  start is refused (`payments-config`).
- **The webhook's refusals** are `400 invalid` with `reason` naming the check (`missing-header`,
  `malformed-header`, `outside-tolerance`, `bad-signature`, `mode-mismatch`, `malformed-event`),
  `413` over 256 KB, `503` for a configuration fault, a secret in the wrong slot or a record that
  cannot be written (so the provider retries). An event for an attempt this site did not make, and
  any unhandled type, are `200` and recorded.
- **The call record** counts the start caps (`kind start`, `outcome accepted`), so a cap refusal is
  not counted against the cap that refused it, and a record that cannot be read refuses (T13).
- **Not built in S4:** T22 (the crash between marker and attempt; S6's retrieve reconciles it),
  the Odoo order (S5), the hand-off (S6), the operator page (S7). T14 is against the fixed order.

## The hand-off to Odoo (S6)

A daemon engine job, `payments-handoff`, like `notify-outbox`, every 5 minutes
and on demand after a webhook *(design choice: outside the request, so the
webhook stays fast and a failure retries)*:

1. For each attempt with the hand-off `pending` or `failed` and due: retrieve
   the PaymentIntent from Stripe with its latest charge and balance transaction,
   in mode `scheduled`. The facts handed to Odoo come from **Stripe's API**, not
   from the webhook body, so a webhook is a trigger and never the evidence.
2. Run the `payments_handoff_binding` (A2) through `Lazysite::Odoo::call`,
   mode `scheduled`, `apply: immediate`, which SM747's Q1 ruling permits for a
   scheduled binding under the engine's controls.
3. Done: `handoff: done` with what A2 answered. Refused: the kind recorded,
   retried with back-off (5 min, 15 min, 1 h, then hourly) for 3 days
   *(design choice)*; after the first day the operator gets a notice (the bell,
   `Lazysite::Notify`) naming the attempt and the order. OOM answering
   `applied` (the payment already recorded) is `done`.

**What lazysite passes to A2**, all as plain values, none from a visitor:

| Parameter | Value |
|---|---|
| `order_ref` | the order reference |
| `amount`, `currency` | minor units and ISO code, as Stripe charged |
| `provider` | `stripe` |
| `provider_payment_id` | the PaymentIntent id (A2's idempotency key) |
| `provider_charge_id`, `checkout_session_id` | the charge and the session ids |
| `fee`, `fee_currency`, `net` | from the balance transaction, which can be in the account's settlement currency |
| `balance_transaction_id` | for payout reconciliation in Odoo |
| `paid_at` | when Stripe says the charge succeeded |
| `livemode` | so a test payment can never post into live books unseen |
| `flags` | `amount-mismatch`, `second-payment`, if any |
| `lazysite_payment_id` | the attempt id |

## Refunds

**Out of scope.** A refund is made in Stripe's dashboard; its event
(`charge.refunded`) is recorded `ignored` with its type, so the operator sees it
on the payments page against the attempt, and Odoo is told by hand. A later
filing can add an A3 (record a refund) and apply the event; the lazysite side is
small (one more event and one more hand-off), but what Odoo posts is the
owner's, as for payments, so it waits on O1.

## The operator's surface (S7)

- A Payments page (and `payments-list` / `payments-calls` actions,
  `manage_payments`): attempts by state, hand-off failures, flags, the last
  webhook seen per mode. No secret, no event body.
- The health check: the extension on with no webhook secret for the mode; live
  mode over plain http; no webhook seen in the mode for 7 days while attempts
  are opening; hand-offs failed for more than a day.
- A docs page, `starter/docs/payments.md`: setting up the Stripe account's
  webhook endpoint (the URL, the four event types), the restricted key's
  permissions, test mode first, and the two Odoo bindings.

# The asks of OOM

To file to OOM's inbox with this plan *(the names are OOM's to choose)*:

| Ref | Ask | Needed by |
|---|---|---|
| A1 | **A read operation: is this order payable, and for how much.** In: an order reference with the order's portal access token, or the visitor key a basket binding passes. Out: the reference, the amount due in minor units, the currency, the state, and whether it can be paid now. It answers nothing for a reference and token that do not match. | S5 |
| A2 | **A write operation: record a provider payment against an order**, with the parameters in *The hand-off to Odoo*. Idempotent on (`provider`, `provider_payment_id`): a second call answers `applied` and posts nothing. What it posts (the payment, the fee, the clearing account, the reconciliation with the invoice) is the owner's postings (O1), which OOM builds. Its plan is applied unattended by a scheduled binding. | S6 |

Both depend on the survey OOM's note already plans (`payment`,
`payment_stripe` as models, reconciliation of a payout).

# Slices

| Ref | Slice | Size | Depends on |
|---|---|---|---|
| S0 | `Lazysite::SecretFile`: the 0600 file mechanics out of `Lazysite::Odoo::Secret`, which uses it with no change in behaviour (t/unit/odoo/06 unchanged and green) | S | - |
| S1 | The extension: `plugins/payments.pl`, its config, `manage_payments`, the four secrets with prefix checks, `payments-status` / `-secret-set` / `-secret-clear` | M | S0 |
| S2 | The provider seam and `Lazysite::Payments::Stripe`: create session, expire session, retrieve payment with fees, verify a webhook; the transport injected; the boundary lint (no Stripe name outside the provider module) | M | S1 |
| S3 | The record: attempts, the event markers, the state machine, the call record, the audit lines, pruning | M | S1 |
| S4 | `lazysite-pay.pl`: the webhook route, the start route (with a fixed order for now), the status route, the return-page codes | M | S2, S3 |
| S5 | Starting from an Odoo quotation: the order binding (A1), the amount from Odoo, one open attempt per order, `data-ls-pay`, the `:::form` path | M | S4, A1 |
| S6 | The hand-off: the `payments-handoff` job, the retrieve, A2 through `Lazysite::Odoo::call`, retries and the notice | M | S3, S2, A2 |
| S7 | The Payments page, the health checks, `starter/docs/payments.md`, the CHANGELOG entry | S | S4, S5, S6 |

Overall: L. S0 to S4 can be built and tested now with the fake Stripe; S5 and S6
wait on A1 and A2 for their real bindings and are testable against OOM's own
test double meanwhile.

SM1480 (rulings 286 and 287) is the shop these slices serve: the basket is the Odoo quotation, so
S5's order is the basket's quotation and A1 answers its amount and version. A2 records the payment as
a transaction under Odoo's Stripe provider, so that Odoo's own refund works. Both operations are
shaped by those rulings; read SM1480 before building S5 to S7.

# Test plan

No test reaches a network. **The fake Stripe** is a transport injected into
`Lazysite::Payments::Stripe` (as OOM's `Context` takes an injected transport for
the Odoo tests): it answers create, expire and retrieve from fixtures, records
every request it was sent (path, form fields, headers), and can be told to fail,
time out, redirect or answer a body missing a field. **Webhooks are generated in
the test**: the test builds an event JSON, takes a timestamp, computes
`hmac_sha256_hex("$t.$body", $whsec)` with `Digest::SHA`, and posts the body
with `Stripe-Signature: t=$t,v1=$sig` to the endpoint run as a CGI with the raw
body on STDIN.

| Ref | Case | Expect |
|---|---|---|
| T1 | A signed `checkout.session.completed`, paid | `200`; attempt `paid`; hand-off `pending`; one event marker; one audit line |
| T2 | The same event delivered twice, then twice at once from two forked processes | One application; the others `duplicate`, `200` |
| T3 | One byte of the body changed after signing | `400`; nothing written but the call-record line |
| T4 | Signed with another secret; no header; a malformed header | `400`, each named |
| T5 | `t` 301 s old, and 301 s in the future; tolerance set to 600 then passes | `400`, then `200` |
| T6 | Two `v1` values, only the second valid (a secret being rolled) | `200` |
| T7 | A test-mode event against a live attempt, and `livemode` disagreeing with the verifying secret | `400`, named |
| T8 | An event for a session this site did not make; an unhandled type; `charge.refunded` | `200`, recorded `unknown-attempt` / `ignored` with the type |
| T9 | `unpaid` then `async_payment_succeeded`; `async_payment_failed`; `expired` | `processing` → `paid`; `failed`; `expired` |
| T10 | A paid amount differing from the attempt; a second paid attempt for one order | Flags `amount-mismatch`, `second-payment`, handed to Odoo with them |
| T11 | Start: the request sends an `amount` | Ignored; the session's amount is A1's (the fake Stripe's recorded request shows it) |
| T12 | Start: no token, a stale token, another visitor's token | `403` (`csrf`); Stripe never called |
| T13 | Start: over each cap; a cap record that cannot be read | `429`; refused |
| T14 | Start: an order the A1 binding does not answer for this visitor | `404` (`not-found`); Stripe never called |
| T15 | Start twice for one order, same amount, then a changed amount | One session reused; then the old one expired and a new one made |
| T16 | Stripe answering a session URL on another host | Refused; no redirect |
| T17 | A secret key in the wrong slot (`sk_live_` in test, `sk_test_` in live, a non-`whsec_` webhook secret) | Refused at set and at use |
| T18 | Outcome 4's inspection, as SM747's: after a full run, each secret is in its file and in no other file under the site, no response, no log line and no record | Holds |
| T19 | Hand-off: A2 refused, then accepted; A2 answering `applied` | Retried with back-off, then `done`; `applied` is `done`; one post |
| T20 | Hand-off: the retrieve's fee in another currency | `fee_currency` passed as Stripe gave it |
| T21 | Return page: `?payment=` unknown, and a crafted `?outcome=` text | `unknown`; the text is never printed |
| T22 | A crash between the event marker and the attempt write (simulated) | The job's retrieve brings the attempt to `paid` |
| T23 | The boundary lint: no Stripe endpoint, field or event name outside `Lazysite::Payments::Stripe` and its tests | Passes; and fails when one is planted |

Each guard is broken on purpose once and its test seen red, with the backup
under `tmp/sab-bak/sm1158/`, as SM747's slices were. A proof against Stripe's
own test mode (a real Checkout with a test card, a real signed webhook) is an
edge test, run by the operator on edge with test keys, after S6.

# Questions still open

Only what cannot be decided without the owner.

| Ref | Question | Blocks |
|---|---|---|
| O1 | **The account postings**: what Odoo records for a paid order, the Stripe fee, the clearing account between the charge and the payout, and how a payout is reconciled against the invoices (the owner said they will specify these) | A2, S6's real binding, refunds |
| O2 | **When the quotation is confirmed against the payment.** Before (stock is reserved at once, and must be released when the attempt expires or fails) or after the webhook (stock can go between the payment and the confirmation, and a paid order then needs a refund) | A1's "payable", A2, S5 |
| O3 | **Currencies**: which the shop charges in, and whether the Stripe account settles in another (the fee and net then arrive in the settlement currency) | A2's postings |
| O4 | **What Stripe collects from the customer** on its hosted page (email, billing address), given the customer is already an Odoo partner: personal data held by Stripe as well as Odoo | S5's session fields |
| O5 | **A paid order Odoo refuses** at hand-off (the quotation changed, stock gone under O2's "after"): refunded by hand from Stripe's dashboard (the plan, refunds being out of scope), or does it need a refund path now | the refunds scope |

# Ruling 328 (2026-11-30): O1, the postings are dynamic

Account postings differ by site, so nothing about them is fixed in code. The payments extension's
config names the postings (journal and accounts) for the site. When a site names none, A2 uses what
the Odoo configuration already says, for example the payment journal's own accounts for the provider.
A2 takes the postings as data. Filed to OOM on 2026-11-30, with the A1/A2 status check.

# Ruling 332 (2026-11-30): the quotation version, and refunds

Ruling 332 adopts the gap review's recommendations (`docs/review/0.17.9-gap/`). Two change this filing.

**The quotation version (review item 1; dimension 1, F1.1).**

- A1 returns a version of the quotation, beside the reference, the amount due in minor units, the
  currency, the state and whether it can be paid now. A1's table in "The asks of OOM" reads accordingly.
- The attempt stores the version it was started on.
- The payment start (S5) checks it. A changed quotation is refused at the start, and the visitor is
  shown the quotation as it now is. An open attempt is reused only for the same version. Today the
  start route matches an open attempt on amount and currency alone (`lazysite-pay.pl:304`); S5 adds the
  version to that match.
- A2 takes the version among its parameters and checks it at the hand-off. A changed quotation is
  refused at the hand-off, so a customer is never charged an old total (SM1480 decision 6).

**Refunds (review item 2; dimension 1, F1.2).**

- "Refunds: Out of scope" no longer applies. Refunds are started in Odoo, through its Stripe provider
  (SM1480 decision 11).
- lazysite records Stripe's refund event, `charge.refunded`, against the attempt. The parser no longer
  answers it `ignored` (`extensions/payments/lib/Lazysite/Payments/Stripe.pm:333-360` handles four
  event types today). T8 changes: `charge.refunded` for an attempt this site made is recorded against
  that attempt; for any other attempt it is `unknown-attempt`.
- "Odoo is told by hand" is withdrawn. The refund's state is shown by the site (SM1480 decision 11).
- O5 no longer rests on refunds being out of scope. What O5 still asks is what happens to a paid order
  that Odoo refuses at the hand-off.

**Also from the review.**

- A paid event lost between its marker and its apply is filed as SM1531, fixed in 0.17.10. S6's sweep of
  attempts left `open` is specified there (R2), and T22 is its test.
- The payments operator guide is written with S5, in 0.17.11, not as S7's last item. Its path is
  `starter/lazysite/templates/docs/card-payments.md`. The x402 page `payment.md` keeps its name and
  gains a link to it.

# OOM pay-48 (2026-11-30): the other side of the wire, and what S5 to S7 built

OOM's spec `docs/specs/pay-48.md` (read-only to this project) defines the operations `pay.payable`
(A1), `pay.choices` (the settings list) and `pay.record` (A2). Where it differs from A1 and A2 as
this filing words them, **OOM's spec wins on the wire**. Every difference, and what was built:

| # | This filing said | pay-48 says | Built |
|---|---|---|---|
| 1 | A1 "answers nothing for a reference and token that do not match" | A wrong portal token is `refused/not-found`, the same answer as a missing order, so the token cannot probe which orders exist | The start answers 404 `not-found` for a wrong token, a missing order and an order that is not text, in the same words (t/integration/835) |
| 2 | A1 out: reference, amount in minor units, currency, state, whether payable now | A1 reports `payable` (bool), `refusal` (`not-found`, `cancelled`, `already-paid`, `expired`, `nothing-to-pay`, `not-a-quotation`), `amount` as a **decimal string**, `currency`, `partner_name`, `version` | `Lazysite::Payments::Oom::payable` reads those by name and refuses a missing field. The amount is converted to whole minor units once, in `Lazysite::Payments::Money`, in strings only; a currency of three decimals is refused |
| 3 | A2 parameters `order_ref`, `provider_payment_id`, `provider_charge_id`, `checkout_session_id`, `balance_transaction_id`, `amount` in minor units, `flags`, `lazysite_payment_id` | `provider`, `provider_id`, `order`, `version`, `amount` and `currency`, `payment_intent`, `charge`, `checkout_session`, `balance_transaction`, `fee`, `fee_currency`, `net`, `paid_at`, `livemode`, `postings`. No `flags`, no attempt id | The provider module's `handoff_fields` builds exactly those, so the provider's own words stay in its module (t/lint/670). The attempt's flags stay on the attempt and the operator sees them; they are not handed to Odoo |
| 4 | A2 answers `applied` for a payment already recorded | `recorded`, with its ids, changing nothing. A retry after a success answers `recorded`, never `already-paid` (OOM, 8bf607d) | A repeat is `done`; so is any answer that says `recorded` (t/unit/payments/93) |
| 5 | The postings come from the site's config; "when a site names none, A2 uses what the Odoo configuration already says" (ruling 328) | `pay.record` needs `provider_id` and `postings` (`journal_id`, `payment_method_line_id`) on **every** call, with **no default**; OOM holds none (the owner's ruling of 30 November 2026) | Config keys `payments_provider_id`, `payments_journal_id`, `payments_payment_method_line_id`, with no default. A site that has not set them starts no payment and the refusal names the first missing key (t/integration/835); an already-paid attempt waits for them, naming the key. Ruling 328's fallback is not built, because OOM has none to fall back to |
| 6 | The version was left to A1 and A2 | `v1:` and the hex SHA-256 of a canonical document; recomputed at plan and at apply | The extension treats the version as an opaque `v1:` plus 64 hex digits: it keeps it on the attempt, puts it in the session's metadata, matches an open attempt on it and sends it back. It never computes one |
| 7 | A2 refusals were not named | `changed` (with the new version), `conflict`, `amount-mismatch`; and, at apply, the S-1 reasons; `usage` for a malformed call, naming the field | `changed`, `conflict`, `amount-mismatch`, `usage` and the S-1 reasons are **never retried**: the attempt is flagged for a person with the reason. Anything else is retried (see the hand-off below). The refusal's code reaches lazysite as `code` on the Odoo extension's fault (`Lazysite::Odoo::fault`) |
| 8 | A settings list was not part of A1 and A2 | `pay.choices`: journals and their inbound method lines, and providers only when the service login can read them (ruling 338) | `payments-choices` and `payments-postings-set` (below) |

**What pay-48 left open, and OOM's answers (confirmed in OOM commit 8bf607d, 30 November 2026):**

- `pay.record`'s `amount`, `fee` and `net` are decimal strings (`amount` in `currency`; `fee` and `net` in
  `fee_currency`); `paid_at` is ISO 8601 in UTC (`2023-11-14T22:13:20Z`); `livemode` is a JSON boolean. Any other
  form is refused `refused/usage`, naming the field. `handoff_fields` sends exactly those (t/unit/payments/92, 93),
  and `usage` is never retried: the attempt is flagged for a person.
- `pay.payable` reports the order's name as `order` whenever an order was found, a basket included. The start uses
  it, and refuses (`no-order-reference`) a payable basket whose report has no name.
- `pay.choices` is read as `journals` `{id, name, type}`, `method_lines` `{id, name, journal_id, payment_provider_id}`
  (that name only; there is no `payment_method_lines`) and `providers` `{id, name, code, state, journal_id}`. When the
  service login cannot read providers, `providers` is `null` and `providers_reason` carries Odoo's refusal.
- Refusals arrive as `refused/<code>`; the retry policy is lazysite's. `pay.record` checks idempotency first, so a
  retry after a success answers `recorded`, never `already-paid`, and `recorded` is `done`. `usage` means a malformed
  call, which a retry will not change.
- The version is opaque (`v1:` plus hex) and compared for equality only.
- **The provider is not readable** for the service login (Sales User plus Billing): on Odoo 18.0 only
  `base.group_system` reads `payment.provider`, and OOM adds no group or access row, so `providers` is `null` until the
  owner decides otherwise. What the site has instead is each method line's `payment_provider_id`. So
  `payments-postings-set` takes the chosen **method line** and sets `payments_provider_id` from that line; a line with
  no provider is refused, naming it; and the journal must be the line's own `journal_id`, or the request is refused.
  A provider id in the request is not taken. The provider's name is not readable this way, and the settings show its id.
- An apply-time failure that is not a named refusal arrives from the Odoo extension as `apply-incomplete`; it is
  retried, which is safe because the operation is idempotent.
- **A service credential (SM1538, rulings 351, 352).** `pay.payable` and `pay.record` act for a person: OOM needs the
  signed-in customer's own credential and a service login, and refuses `no-service-credential` without one. The Odoo
  connection now carries it (`odoo_service_login` and `odoo_service_key_file`), and the `no-service-credential` fix names
  both. The scheduled hand-off runs with no signed-in customer, so `pay.record` from it stays `no-person` until OOM ships
  a no-person mode; the flagged attempt says to record the payment in Odoo by hand, and nothing in the hand-off changed.
- **`pay.settle` (n962, ruling 353; boom 0.51, pay pack 1.1.0).** The hand-off calls `pay.settle`, which takes
  `pay.record`'s parameters plus the order's `access_token` and runs as the service credential alone, planned and
  applied in one call; the answer is read as `custom[0].returned`. The token is the one `pay.payable` accepted at the
  start (`POST ?start=1`'s `access_token`), kept in the attempt's own file (`lazysite/payments/attempts/<id>.json`, mode
  0660) and dropped from it when the hand-off no longer needs it; it is never in a log line, a message, a reason, a
  call record, a plan record of the spent call (the Odoo extension nulls `access_token` there, as it does an anonymous
  binding's parameters) or a page. A reused open attempt that has none takes the reusing start's token. An attempt
  with no token (made under 0.17.11, or a basket start that had none) is not sent: `flagged`, reason `no-access-token`,
  to be recorded in Odoo by hand (ruling 353). `recorded`, `created` 1 or 0, is `done`; an apply that lists a change as
  unknown is retried as the same call (reason `unknown-change`) on the hand-off's schedule, so it ends after three days
  and never makes a second transaction; every refusal of the list is mapped (`Lazysite::Payments::Oom`, t/unit/payments/100):
  a person's (`conflict`, `not-found`, `changed`, `amount-mismatch`, `cancelled`, `already-paid`, `not-a-quotation`,
  `expired`, `nothing-to-pay`) is held with a sentence, a configuration fault (`no-service-credential`, both
  `not-permitted`s, `no-provider`, `provider-disabled`, `no-payment-method`, `postings-mismatch`, `not-applicable`)
  names its setting, and `usage` is a bug of ours logged at ERROR. A binding for another operation is refused
  (`wrong-operation`). `lazysite check` has one payments line: whether the service credential is set (it asks Odoo
  nothing). Tests: t/unit/payments/100, 93 to 99, t/unit/odoo/262 and 263, t/integration/835.

**What S5 to S7 built (n928):**

- *S5, the start.* With `payments_order_binding` set, the start asks A1 through that binding (the request's `order` and
  `access_token`, nothing else of it; a basket's own visitor key from the Odoo extension's cookie), refuses with
  the reason when the order is not payable (409 `not-payable`), takes the amount and currency from A1 and never from the
  request (T11), and creates the Checkout Session with `metadata[lazysite_order]` and `metadata[lazysite_version]`.
  The attempt records `order_version`. A request may carry the `version` it was shown; one that is not the version Odoo
  holds is refused 409 `changed`, naming the new one (ruling 332). An open attempt is reused only for the same order,
  payer, amount **and version**; an older version's session is ended at the provider first (T15). The fixed order stays
  for a site with no binding; a site with both has a configuration fault.
- *S6, the hand-off.* The daemon job `payments-handoff` (every five minutes; it needs `run_jobs` and nothing else, as
  `schedule-run`: the capability is the destination's) first sweeps the attempts left `open` past an hour by reading
  their sessions from the provider, through the same apply the webhook uses (SM1531's sweep; T22), then hands each paid
  attempt to Odoo: the facts are read from the provider, `pay.record` is called with every field, the attempt's
  `handoff` becomes `done`, `failed` (retried at 5 minutes, 15 minutes, an hour, then hourly, for three days from the
  payment) or `flagged` (a reason; `retries-exhausted` after the three days). A payment more than a day old that Odoo has
  not been told of is named in the log on every run. The job's body is `Lazysite::Payments::Handoff::run`, reached through
  the hook loader (`payments-handoff-run` is the same function, by hand). The job is in the scheduler's closed table until
  SM1487's `jobs` hook exists.
- *Parameters the engine gives.* `pay.record`'s parameters are the engine's: `Lazysite::Odoo::call` takes them as
  `engine_params` for the operations listed in `Lazysite::Odoo::Binding::ENGINE_PARAMS` and no other, a binding for
  it need not cover them, and a binding that sets one is refused (one source per parameter). This is how the json
  `postings` reaches the operation, which a binding can only receive as an operator's fixed value.
- *Settings (ruling 338).* The three numbers and the three binding ids are config keys with validators. The control
  API actions `payments-choices` (what Odoo offers, and the selection now) and `payments-postings-set` (the method
  line and its journal, only ids that were offered; the provider set from the line; the three written together) are
  gated `manage_payments`. The Extensions page shows the keys as text
  fields; no picking screen of its own was built.
- *Refund events (ruling 332).* `charge.refunded` is normalised as `refunded` and recorded on the attempt that holds the
  payment: `refund` { state `partial` or `full`, the total refunded, the event id }, through the same marker rules as
  SM1531. The attempt stays `paid`; the total only grows; the status route answers `refund` beside `code`. A refund for a
  payment no attempt holds is `unknown-attempt`. Nothing starts a refund. T8 changed as the ruling says; the older tests
  that used `charge.refunded` as their "unhandled type" use `charge.dispute.created` now.
- *S7, the guide.* `starter/lazysite/templates/docs/card-payments.md` (setup, keys, postings, test mode, what lands in
  Odoo, refunds start in Odoo, the privacy-notice sentence of `docs/POLICY.md`), listed in the docs index beside the x402
  `payment.md`, which links to it.
- *Not built here:* the manager's own page for attempts and the health checks (S7's Payments page); a notice after the
  first day beyond the log line; "on demand after a webhook" (the operator's `payments-handoff-run` is on demand).
  *(Built later, on `claude/the-payments-path-is-timed-and-watched`: the hand-off on demand, and the operator's view, below.)*

# The payments path is timed and watched (branch `claude/the-payments-path-is-timed-and-watched`)

What "Not built here" left, built:

- *The hand-off on demand.* The webhook, when it applies a paid event to an Odoo order's attempt on a site with its hand-off
  binding and postings set, starts that one attempt's hand-off in a process detached from the request
  (`Lazysite::Util::detach`) before it answers: the answer to the provider never waits on Odoo. The detached process
  runs `Lazysite::Payments::Handoff::run_attempt`, the job's own step for one attempt, under a per-attempt lock the job
  takes too (`Record::handoff_lock`). A failed try leaves `failed` with its `next`, which the job retries; the job stays
  the catch-up. Its stderr is /dev/null, so what it says is in the attempt's `handoff` and the call record.
- *The operator's view.* `payments-list` (attempts by state, the hand-off's states, flags, the late count, the failures,
  the last webhook per mode, a filtered and paged list; `state`, `handoff` (a state, `none` or `late`), `flag`, `order`,
  `limit`, `offset`) and `payments-calls` (the call record, newest first; `attempt`, `kind`, `outcome`, `limit`), both reads
  under `manage_payments` with no MCP twin, showing no token, actor or event. The job and the on-demand run write a
  `handoff` line to the call record for each try. The extension's own manager page, `/manager/payments-attempts`, shows them.
- *The notice.* A payment taken more than a day ago that Odoo has not been told of (`Record::handoff_late`, the one
  definition the log line, the notice, the list and the check share) is one bell notice, type `service-degraded`, naming the
  order and the attempt, once (`handoff.notified`), at most ten a run.
- *The health lines* (`lazysite check`): no webhook signing secret for the mode (FAIL); live mode on an `http://` site
  (FAIL); no webhook seen in the mode for seven days while payments are being started (WARN); a payment late as above
  (FAIL); attempt records that cannot be read (WARN). Each only when it finds something.
- *Not built:* a page that acts (the page only reads; the hand-off's retry is the job's and `payments-handoff-run`'s).

Tests: t/unit/payments/91 to 96, t/integration/835, t/unit/odoo/262 and 263, with the stand-in for OOM's operations in
`t/lib/FakeOomPay.pm` (it answers as pay-48 says and as OOM confirmed: each refusal, an idempotent `recorded`,
`changed` after a line change, and a missing posting or a money field in the wrong form refused as `usage`; its
`pay.choices` has the confirmed shapes, with `providers` null and a reason when not readable).

# Ruling 348, remade (2026-12-19)

The text of ruling 348 was not kept. On 19 December 2026 the owner asked for it to be remade from what the record holds. This section is that remake. Where it says more than the record, it says so.

What the record holds:

- OOM's note of 30 November 2026 (`inbox/archive/2026-11-30-oom-0.48-shop-18-and-pay-shipped.md`): OOM 0.48's payments and shop packs were proved live on `shop18`, OOM's own Odoo 18.0 shop (94 of 94 payment checks, 172 of 172 shop checks), with Stripe never called. lazysite "can run its side (SM1158 S5-S7) against `shop18.localhost`" with a login from the owner; OOM's secrets stay with OOM. Not proved live: that Odoo's refund transaction points back at OOM's (`source_transaction_id`), because Odoo makes it in the same step that calls Stripe.
- The n962 brief (December 2026): "A live run against `shop18.localhost`. Ruling 348 covers that, with a login from the release manager."
- SM1158's status note from n947 (1 December 2026): "To come: the shop18 end-to-end run (ruling 348) and the edge proof with test keys."

The ruling, as remade:

1. **The shop18 run.** lazysite's payment path (S5 to S7: the start from an Odoo quotation, the hand-off, the sweep and the postings) is run end to end against `shop18`, the Odoo 18.0 test shop that OOM keeps, through a real oomd. It is a test host: nothing in it is a real order.
2. **The login.** The release manager gives the run its Odoo login. lazysite never reads OOM's secrets.
3. **Stripe is not called in this run.** A payment is presented to the hand-off as Stripe would report it, the same way OOM proved its side. The call to Stripe is the separate edge proof with test keys (see the test plan above).
4. **What it proves.** Each step writes to Odoo what SM1158 and SM1480 say: the quotation becomes a sale order once it is paid, the payment is posted to the journal the postings name, a repeat is answered `already`, and every refusal answers as documented.
5. **Where it runs.** Not on the shared dev host. It runs from a lab machine, or from the odoo project's rig on lazysite's request, whichever can reach `shop18`.

Added by the remake (not in the record):

- From boom 0.63 the run uses the service login and `shop.confirm_paid` (ruling 372 item 3; the SM1480 build of December 2026), and the oomd config names the service operations in `service_only_allow`.
- The refund pointer that OOM could not prove without Stripe is proved in the edge proof with test keys, not here.
