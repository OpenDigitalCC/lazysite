---
id: SM1480
title: "SM1480: a site sells from Odoo - the basket is a quotation"
subtitle: "A visitor fills a basket that is an Odoo 18 quotation, pays on the site through Stripe, and the quotation becomes a sale order; a customer who phones can be sent a link to pay for the same basket."
brand: plain
standard-margins: true
status: partial
raised: 2026-11-27
raised-by: "the release manager (rulings 286 and 287)"
area: integrations
status-note: "PARTIAL: on main for the release after 0.17.13 - decisions 2, 4 and 5 (the basket, the quotation, ?basket=1, the browser and no-script paths) and ruling 372 (order id, shop.abandoned, stock check at paid, staff pay link, guest match). The hand-off records a paid basket through boom 0.63's shop.confirm_paid (service_only_allow written); shop.confirm stays for 0.62. Payment side: SM1158."
---

# What is asked

A lazysite site sells the products of a private Odoo 18. Odoo is never reachable from the internet;
lazysite is the only door, for the visitor and for Stripe. Odoo stays the record of products, prices,
stock, customers, orders, payments and refunds.

# Decisions (rulings 286 and 287)

1. **Stripe is lazysite's.** The visitor pays on the site; Stripe's callbacks reach lazysite's signed
   webhook (SM1158, lazysite-pay.pl). Lazysite holds its own restricted Stripe key and webhook secret,
   apart from the keys in Odoo's Stripe provider.
2. **Odoo's Stripe webhook is removed** from the Stripe account, so Stripe sends events to lazysite only.
3. **The payment is a Stripe transaction under Odoo's Stripe provider**: lazysite's hand-off (SM1158 S6,
   operation A2) records a `payment.transaction` on the Stripe provider with the Stripe payment id as
   its provider reference, so that Odoo's own refund can work from the back office. That Odoo 18
   refunds such a transaction with no webhook of its own is to be proved on a test database first.
4. **The basket is the Odoo quotation.** Lazysite holds the lines until the visitor gives an email or a
   phone number; the quotation is then created and the basket is its lines from then on. A paid
   quotation is advanced to a sale order.
5. **A customer who phones**: staff open the quotation in Odoo and send a lazysite pay link for it; the
   customer pays on the site while on the phone. Staff never take card details (no MOTO).
6. **Odoo wins.** The site reads the quotation before every view and before payment. A payment started
   on one version of the quotation is refused if the quotation changed after the start, so a customer
   is never charged an old total.
7. **Abandoned baskets**: a quotation with no payment and no change for 30 days is cancelled by a job in
   Odoo's own scheduler, never deleted.
8. **Stock** is checked when a payment starts and again when Stripe says it is paid. An order oversold
   in between is still confirmed and is flagged for staff; it is never refunded automatically.
9. **Customers**: guest checkout with an email, and optional sign-in through the Odoo sign-in (SM1369),
   whose basket lasts between visits. A guest is matched to an existing Odoo customer only after the
   email is confirmed.
10. **Odoo computes** prices, tax and delivery, from the pricelist, fiscal position and delivery methods
    of one Odoo website (or company) per lazysite site; the site shows Odoo's answers and never trusts
    an amount from the browser. A fixed set of delivery methods first.
11. **Refunds** are started in Odoo, through its Stripe provider (an outbound call, which a private Odoo
    can make); the site shows the refund's state.
12. **Capture** is immediate: no authorise-now, capture-later.

# How it fits what is built

- SM1158 S0-S4 (0.17.3): the secrets, the Stripe client, the record, the signed webhook, the start
  route, the unverified-call ceiling and the one-payer start lock.
- SM1158 S5 (start from an Odoo quotation, A1), S6 (the hand-off, A2) and S7 (the Payments page) are the
  payment side of this filing; A1 answers the quotation's amount and version, A2 records the
  transaction under the Stripe provider.
- New here: the basket (product read, lines held before a contact, quotation create and edit through
  OOM), the pay link for a quotation, the version check, the stock checks and flag, the 30-day job in
  Odoo, guest email confirmation.

# Constraints

- Odoo 18 only. Development and tests write to a test Odoo database only, never a live one.
- Odoo-side work (A1, A2, the scheduler job) lands in OOM; lazysite calls it through the Odoo binding.
- Off by default, in the payments extension's family, as SM1158 is.

# Ruling 332 (2026-11-30): the version, and where the basket lives

Ruling 332 adopts the gap review's recommendations (`docs/review/0.17.9-gap/`). Two change this filing.

**Decision 6 has a mechanism (review item 1; dimension 1, F1.1).**

- SM1158's A1 returns a version of the quotation. The payment start and A2 check it.
- A changed quotation is refused at the start and at the hand-off. An open attempt is reused only for
  the same version. A customer is never charged an old total.

**Decision 4 is restated (review item 3; dimension 1, F1.3).**

- The basket is the Odoo quotation.
- Before an email or a phone number is given, lazysite holds the lines.
- After that, the session holds only the visitor's key and a cached copy of the quotation. Any change
  to the quotation invalidates the cached copy (ruling 327: an order is cached until it is altered).
- Decision 6's "the site reads the quotation before every view" is read as: the cached copy serves a
  view until a change invalidates it. At payment the quotation, its price and its stock are read live
  (SM1513 R3).
- SM1513 and SM1514 change accordingly.
- Ruling 336 (2026-11-30): a session holds a basket's lines and contact for at most 7 days before a
  quotation is created. This is a requirement; it is not built yet.

# Built on `claude/the-payments-path-is-timed-and-watched`

- *Decision 2.* `card-payments.md` says the operator removes Odoo's own Stripe webhook from the Stripe account, and why
  (Odoo is private, so deliveries to it would fail; and the site's hand-off records the payment once).
- *Decision 5.* The starter page `starter/pay.md`, opened as `/pay?order=<reference>&access_token=<token>`, posts the link's
  order and token to the existing start route (`lazysite-pay.pl?start=1`). It carries no amount: the amount is A1's.
  The test is `t/unit/payments/103`.

# How old a public price may be (owner, 22 and 25 December 2026)

A price shown on a public catalogue or product page may be up to 60 seconds old. The basket, the order, the checkout and its price lines are always read live. The owner said this on 22 December 2026 ("public prices ok 60s as long as basket is current") and confirmed on 25 December 2026 that it stands in place of any longer figure ("Yes, 60 seconds"). The dev agent asked that question against a 10-minute figure it then could not find in this filing; no other figure in this filing is changed by it.

# Rulings 337 and 338 (2026-11-30)

- The Odoo is 18.0 Community, run on the cluster (ruling 337). OOM's shop pack is `series: [16]` today and is to be made for 18.0, where `website_sale_delivery` does not exist (its parts are in `website_sale` and `delivery`).
- The Odoo service login may READ `payment.provider`, `account.journal` and `account.payment.method.line`, so the payments settings screen can offer the postings to choose from through an OOM read (ruling 338, with ruling 328). It has no write access to them.

# Ruling 371 (2026-12-10): the basket before and after a contact

Ruling 371 accepts all 14 recommendations of `docs/plans/2026-12-10-the-basket-before-and-after-a-contact.md`
(section 15). The plan is the specification for decision 4, ruling 336 and SM1514.

1. The trigger is the checkout contact form (name, email, address, optional phone); an email or phone alone is held with the lines.
2. A `quotation` record lives 30 days idle.
3. The cached copy has a ceiling, `basket_cache_ceiling`, 900 seconds by default, 0 for none.
4. The 7 days are absolute from the first line, never sliding.
5. A guest who signs in later keeps the guest quotation under its token; no merge, the page is told.
6. A lost answer loses the guest token; OOM is asked for a caller-supplied `access_token`, and until then the visitor starts again.
7. The 100 ms budget covers lazysite's own share (every phase but `call`); `call` is reported apart.
8. The no-script page is a plain standalone page from the endpoint in v1.
9. A no-script first visit is a link to a confirm view that mints the key; no GET changes a basket.
10. Pre-contact prices come from batched `shop.product` reads, the version from `pay.payable`; OOM is asked for `shop.price_lines`.
11. The basket bindings allow 240 writes per visitor and 5000 per binding an hour, plus the store's own caps.
12. A contact is held only while a create is in flight or has failed, wiped on success, mode 0600.
13. A paid record goes to `ended`; its `order` is kept 24 hours for the return page.
14. The basket settings are in the Odoo extension's `odoo.conf`.

# Ruling 372 (2026-12-10): the shop uses boom 0.62

Ruling 372 answers the seven questions of `docs/plans/2026-12-10-the-shop-uses-boom-0-62.md` (section 10). The plan is the specification for decisions 5, 7, 8 and 9 on boom 0.62.

1. Lazysite runs `shop.abandoned`, because lazysite created the quotations: a daily `schedule.conf` entry running an Odoo binding, `days` 30, `limit` 200. Decision 7's "a job in Odoo's own scheduler" reads as "a daily call from the site's schedule to Odoo's job".
2. A service-only operation runs through a third binding credential, `service`, in the Odoo extension. Until it exists, `shop.abandoned` uses a scheduled binding with a login of its own (SM1161). If OOM cannot take the login that way, boom is asked instead.
3. boom is asked for `shop.confirm` with `paid` to be callable by the service login and to accept an order already confirmed (read its moves, flag it if short, never confirm again). Until it ships, a guest-only interim runs in the hand-off behind the same `confirm` role.
4. A guest's email is confirmed by a code lazysite mails (six digits, fifteen minutes, three tries, one mail per address in ten minutes), entered on the site, and the match is offered after payment only, on the return page. The contact's email is kept in the record, mode 0600, until the code is checked or the record ends; this amends ruling 371 q12.
5. Two payments settings: `payments_oversold_assign_to`, blank by default, and `payments_confirm_notify`, off by default.
6. The match action lives in the basket route, as one more POST action behind its CSRF kit and caps.
7. A pay link is made by the `payments-link` manager action, gated by `manage_payments`; the url is shown once and never logged.
