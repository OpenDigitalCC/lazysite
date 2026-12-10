---
title: "The shop uses boom 0.62"
subtitle: "Abandoned baskets, an oversold order flagged, a guest matched to a customer and a pay link: where lazysite calls each, what changes, and what needs a ruling first"
brand: plain
---

# Purpose and scope

This is a plan. It changes no code and runs no test.

boom 0.62 shipped on 10 December 2026 with shop 1.10.0 and pay 1.3.0. They add four operations, each a ruling of SM1480 that the basket plan listed as "planned, not shipped" (`docs/plans/2026-12-10-the-basket-before-and-after-a-contact.md`, section 11).

- `shop.abandoned`: decision 7, abandoned baskets after 30 days.
- `shop.confirm` with `paid`: decision 8, stock checked again at paid, an oversold order confirmed and flagged, never refunded.
- `shop.guest_match`: decision 9, a guest matched to a customer only after the email is confirmed.
- `pay.link`: decision 5, the pay link for a customer who phones.

Ruling 370 holds throughout: core stays small, features are extensions, and core gains only a generic hook. Everything below is in the Odoo extension or the payments extension. No item adds a line to core (t/lint/321 counts the lines of core that name an extension).

# How to read the references

- Lazysite paths are on `main` at commit `3778d7c95`, in the worktree `tmp/wt-oom062`. A line number is from that tree.
- boom paths are the working tree of `/srv/projects/odoo/boom`, read only: the READMEs of `packs/shop` and `packs/pay`, their `CHANGES`, `docs/specs/shop-62.md` and the pack modules.
- "Not found" means I searched and the thing is not there.
- "Unconfirmed" means I could not prove it from the code or the READMEs. Nothing was run.
- Names of settings, files and cases that do not exist yet are proposals and are marked new.

# 1. What the filings and rulings say

SM1480 decisions 5, 7, 8 and 9 (`docs/feature-requests/SM1480-a-site-sells-from-odoo-the-basket-is-a-quotation.md:33-44`)
: 5, staff open the quotation in Odoo and send a lazysite pay link; staff never take card details. 7, a quotation with no payment and no change for 30 days is cancelled "by a job in Odoo's own scheduler", never deleted. 8, stock is checked when a payment starts and again when Stripe says it is paid; an order oversold in between is still confirmed, flagged for staff and never refunded automatically. 9, a guest is matched to an existing Odoo customer only after the email is confirmed.

SM1480 status note (`SM1480...md:11`)
: "Not built: decision 7 (Odoo shop.abandoned job, not shipped)". Decision 5's pay page is built; the link itself is not made by anything.

Ruling 371, question 5 (`basket plan, section 15`)
: A guest who signs in after giving a contact keeps the guest quotation under its token. No merge. "Revisit when OOM ships the guest-to-customer move." That move has now shipped, as `shop.guest_match`. Question 4 below is that revisit.

Ruling 371, question 12 (`basket plan, section 15`)
: A contact is held only while a create is in flight or has failed, wiped on success, mode 0600.

SM1546 (`docs/feature-requests/SM1546-an-odoo-binding-carries-a-secret-and-returns-one-to-its-requester.md`)
: A secret an operation returns goes to the immediate apply's requester and to no file. This is how the guest token comes back today (`Basket/Move.pm`, step 3) and how `pay.link`'s `url` will.

# 2. What exists today

## Found

- The service credential. `odoo_service_login` and `odoo_service_key_file` give OOM `act_as_conf` in process and `act_as` through `oomd` (`extensions/odoo/lib/Lazysite/Odoo.pm:305-319`, `:487-513`; SM1538). It must differ from `odoo_login`, the connection login (`Odoo.pm:316-317`). The connection login is the visitor login, a portal user (`starter/lazysite/templates/docs/odoo.md:158-161`: "a shop whose connection login is a portal user").
- Two kinds of credential on a binding: `connection` and `session`, and no third (`extensions/odoo/lib/Lazysite/Odoo/Binding.pm:408-421`).
- A scheduled binding may have an Odoo login of its own, with its key held 0600 (`Odoo.pm:1557-1570`, `:3916-3960`; `starter/lazysite/templates/docs/odoo.md:958-975`; SM1161). The actor is `scheduled:<binding>`.
- The schedule. The `schedule-run` job (every 300 seconds, `lib/Lazysite/Daemon/Service/Scheduler.pm:113-117`) calls handlers named in `lazysite/forms/schedule.conf`, with fixed fields, and "cannot add a job" (`Scheduler.pm:112-118`). A schedule entry runs an Odoo binding as `scheduled` (`odoo.md:674`), and a scheduled binding applies at once (`odoo.md:340-341`).
- A `payments-handoff` job in that table (`Scheduler.pm:156-160`) that runs `Lazysite::Payments::Handoff::run` every 5 minutes. It calls `pay.settle` only (`extensions/payments/lib/Lazysite/Payments/Handoff.pm:3-60`, `:340`), through `payments_handoff_binding`, and then asks again until Odoo has posted the payment (`Handoff.pm:350-356`).
- The engine feeds `shop.confirm` its `order` and `access_token` already (`Binding.pm:111`, `:122`, `:135`; t/unit/odoo/403). `paid`, `assign_to` and `notify` are not in any table and are not used anywhere. Nothing in lazysite calls `shop.confirm` today: a search of `extensions/`, `lazysite-*.pl` and `lib/` for `shop.confirm` finds those three table lines only.
- The basket record keeps the order's **name**, not its id (`Basket/Move.pm:50`, `@$x{qw(state order token as)} = ('quotation', $name, $token, 'guest')`). `shop.guest_basket` answers both: `returned => { order => $id, name => ..., partner => $pid }` (`/srv/projects/odoo/boom/packs/shop/lib/Odoo/Pack/Shop/GuestBasket.pm:129`). Lazysite reads `name` and the token and drops the id.
- The payments attempt keeps `order_ref` (the name), `order_version` and the access token (`extensions/payments/lib/Lazysite/Payments/Record.pm:115-137`). The token is deleted once Odoo has posted the payment (`Handoff.pm:350-356`).
- A paid event moves the basket record to `ended` through the `by-order` pointer (`Record.pm:465`; `Basket/Copy.pm:94`, `:101`, and the refusal codes in `Basket.pm`'s `%GONE_CODE`: `cancelled`, `not-a-basket`, `not-found`, `expired`, `not-a-quotation`). So an order Odoo cancelled is seen by the visitor's next read and the record ends, with no new code.
- The pay page `starter/pay.md:13-40` takes `order` and `access_token` from the query and posts them to `lazysite-pay.pl?start=1`. `card-payments.md:299-326` says staff send "Odoo's customer-portal link", which carries both values. Nothing makes the link; staff assemble it.
- Mail. `Lazysite::Mail` holds address rules and the sender (`lib/Lazysite/Mail.pm`: `one_address`, `encode_header`, `resolve_sender`, `site_sender`). The notify outbox job sends mail (`Scheduler.pm:140-144`). The form handler sends mail.
- Test seams. `$Lazysite::Odoo::Basket::CALLER` with `t/lib/FakeOomShop.pm` (roles `create`, `member_create`, `set`, `member_set`, `read`, `member_read`, `payable`, `price`, `bands`; knobs `fail`, `fail_role`, `lose_answer`, `hook`, `staff_edit`, `cancel`, `calls_for`). `$Lazysite::Payments::Oom::CALLER` with `t/lib/FakeOomPay.pm` (roles `payable`, `choices`, `record`; knobs `fail`, `hold_until`, `lose_answer`, `service`, `pay_settle`, `post_process`, `add_order`). For a call that goes through `Lazysite::Odoo::call` itself: `OdooTest::shop_ready`, `bind` and a fixture operation class under `t/lib/LazysiteTest/OdooOps/` (t/unit/odoo/262 and 403).

## Not found

- Any caller of `shop.abandoned`, `shop.guest_match`, `pay.link` or `shop.confirm` with `paid`. A search of the whole tree, outside `docs/` and `CHANGELOG.md`, finds the sentence in `odoo.md:1196-1198` ("Odoo's `shop.abandoned` job ... is not shipped yet") and the comment in `Basket/Move.pm:29-31`.
- A way to run a binding as the service login on a request. A `connection` binding runs as the portal connection login.
- Any email confirmation for a guest. `SM674` (open self-registration) records that "the engine has no verified-email concept today" (`docs/feature-requests/SM674-...md:20-24`) and is a candidate. `SM1535` checks that an address can be delivered to, not that its holder has it (`Lazysite::EmailCheck`). `shop.signup` (OOM) mails a link through Odoo, and the link opens Odoo's own page, not the shop's (`packs/shop/README.md`, "shop.signup"). The Odoo sign-in (`extensions/odoo/lib/Lazysite/Odoo/SiteSignin.pm`) proves a person holds an Odoo login, not that a guest's typed address is theirs. There is no "account extension" in `extensions/`.
- An `access_token` for an `as: account` basket, and a person's session in the hand-off job. The hand-off is scheduled and has no person.
- A setting that names who is assigned an oversold activity, a pay page path, or any binding for these four. New.

# 3. Findings that shape every item

These come from reading the packs against the lazysite code. Each decides what can be built.

1. **Three of the four run as the service login only, and lazysite cannot call that today.** `shop.abandoned`, `shop.guest_match` and `pay.link` call `service_only`, which reads the request login's `share` flag and refuses a portal or public login (`packs/shop/lib/Odoo/Pack/Shop/Common.pm:598-603`). Lazysite's connection login is a portal user. A `connection` binding is therefore `refused/service-only`. Only a scheduled binding with a login of its own (SM1161) can run as another login. See question 2.
2. **`shop.confirm` acts for a person, so the hand-off job cannot call it as it stands.** `acts_for` is 1 (`Confirm.pm:33`) and "an operation that acts for a person refuses a request that runs as the service login itself" (shop README, "Who each call runs as"). The scheduled hand-off has no person. For a guest the visitor login with the order's token is a person (the access token path, `Common.pm:628-641`); for a signed-in customer there is none.
3. **`shop.confirm` refuses an order that is not a draft.** `Common->target` and `guest_order` refuse any state but `draft` with `not-a-basket` (`Common.pm:773`, `:639`). Odoo's own post-processing cron confirms an order that holds a posted payment, within about ten minutes of `pay.settle` (pay README, "pay.record"; `Handoff.pm:50-58`). So `shop.confirm` with `paid` works only if it runs after `pay.settle` and before the cron.
4. **Both `shop.confirm` and `shop.guest_match` take the order's integer id.** `order => { type => 'int' }` (`Confirm.pm:36`, `GuestMatch.pm:44`). Lazysite holds the name. `pay.payable` takes the name. The id is in the answer of `shop.guest_basket` and lazysite drops it (`Move.pm`, step 3). Unconfirmed: whether the shop operations the basket already calls (`shop.basket`, `shop.line`) are fed the name where the pack wants an id (`Copy.pm:59`, `:226` pass `$rec->{order}` as the engine `order`). The fixture `FakeOomShop` accepts a name. This is not in the scope of this plan, but step A0 below settles it first, because every item after it needs the id.

# 4. `shop.abandoned` (decision 7)

## Where lazysite calls it, or would

Nowhere today (section 2, not found). It would be called by the schedule, not by a request: no visitor is involved, and the README says "the site's scheduler runs it; the pack never runs a job of its own" (shop README, "shop.abandoned"). The sentence in `odoo.md:1196-1198` says it is not shipped and is to be replaced.

Decision 7 says "a job in Odoo's own scheduler". That cannot be literal. `shop.abandoned` is an OOM operation, and OOM is a Perl client that calls Odoo; Odoo's `ir.cron` runs Odoo's own code. Question 1.

## What changes

All in the Odoo extension and its docs. Nothing in core, because `schedule-run` already calls a handler from `schedule.conf` and `Scheduler.pm` is not touched.

1. A0, shared by items B, C and D: carry the order's integer id in the basket record (below, section 6).
2. A1. Documentation and a check, no code path. A binding recipe in `starter/lazysite/templates/docs/odoo.md`: operation `shop.abandoned`, modes `scheduled`, `apply: immediate`, fixed fields `days=30` and `limit=200` and `website`, run by a `schedule.conf` entry once a day, as the service login through a scheduled login of its own (`odoo-secret-set` with `scheduled`, `login`, `secret`). Provable alone: a binding saves and runs with only fixed fields.
3. A2. `lazysite check` (`extensions/odoo/lib/Lazysite/Odoo/Check.pm`, beside the line at `:193`): a WARN when the basket has a create binding and no schedule entry runs `shop.abandoned`, naming the setting. A WARN when the binding that runs it has no scheduled login of its own (it would be refused `service-only`).
4. A3. The result's reading. The answer is a list of `cancelled` and `skipped` entries (shop README). The schedule's call record keeps the counts; the extension writes one log line, `shop.abandoned cancelled N, skipped M`, with no partner name (the plan line carries the partner's display name, so the line must not copy it).
5. A4. A guard, in the same job's log only: a WARN naming the number of paid attempts whose hand-off is not done and whose attempt is more than 25 days old. `shop.abandoned` leaves out an order with a `payment.transaction` in Odoo, and a paid attempt that is still `flagged` has none (`Handoff.pm:25-45` keeps flagged attempts however old). Such an order would be cancelled with money taken. The WARN gives the operator five days. Lazysite does not stop the job (see "will not do"). Provable alone against a store of attempts with a fixed clock.
6. A5. The docs sentence at `odoo.md:1196-1198` and `Basket/Move.pm:29-31` say it is shipped and name the schedule entry. CHANGELOG entry. SM1480's status note.

## Tests (cases, new numbers at the build)

Stub: a fixture operation class `LazysiteTest::OdooOps::ShopAbandoned`, as `PaySettle.pm` is for t/unit/odoo/262. It registers `shop.abandoned` with the parameters `website`, `days`, `limit` and answers the shape of the README (`cancelled` 1 or 0, `skipped`, `state`, `was`). Knobs: refuse `service-only` when the login is the connection login; skip an order that "changed". The vendored OOM is 0.44 and has no shop pack, which is why a fixture is used (basket plan, section 13).

- a binding for shop.abandoned saves with only fixed fields and runs in `scheduled` mode
- the same binding as `public` or `authenticated` is refused at save
- run as the connection login the answer is `refused/service-only` and the call record says so; run on its own scheduled login it applies
- the answer's counts reach the log line, and the line holds no partner name
- `days` and `limit` outside the README's bounds are refused `usage` and reach no call
- a quotation Odoo cancelled ends the visitor's record on the next read (the record goes to `ended`, as `Copy.pm:94` does for `not-found`)
- a lazysite check WARN when no schedule entry runs it, and when the binding has no login of its own
- the A4 WARN counts a flagged paid attempt older than 25 days and not a done one

## What lazysite will not do

- Run a job of its own for this. It adds no line to `Scheduler.pm`.
- Delete an order, or decide which orders are abandoned. `days` and `limit` are passed; Odoo's rule (no payment, untouched) is Odoo's.
- Cancel or hold a quotation in the site's own store because Odoo cancelled it. The record ends when it next reads.
- Refuse to run when A4 warns. A person decides.

## Needs a ruling

Questions 1 and 2.

# 5. `shop.confirm` with `paid` (decision 8)

## Where lazysite calls it, or would

At the hand-off, straight after `pay.settle` answers `recorded`, in `Lazysite::Payments::Handoff::hand_off` (`Handoff.pm:335`, the `if ( $r->{ok} )` branch at `:337`). The stock check at the payment's start already exists as `Basket::Pay::check` (`extensions/odoo/lib/Lazysite/Odoo/Basket/Pay.pm:42-60`, called from `lazysite-pay.pl` at the start). That is the first half of decision 8 and is built. The second half, "again when Stripe says it is paid", is this item. The webhook records the event and calls no one (`Handoff.pm:3-5`), so the call belongs to the job, not to the webhook.

## What changes

1. A0 (section 6). The integer order id is kept in the basket record and in the attempt, beside `order_ref`. Provable alone.
2. B1. `Binding.pm`: the engine parameters for `shop.confirm` gain `paid`, `assign_to` and `notify`, fed by lazysite's settings (not a request), with a test beside t/unit/odoo/403. `access_token` stays on the secret list.
3. B2. A role `confirm` in `Lazysite::Payments::Oom` (`extensions/payments/lib/Lazysite/Payments/Oom.pm`, beside `record`), reading the custom entry's `returned`: `outcome` (`confirmed`, `oversold`, or `short`, which cannot happen with `paid`), `flagged`, `flag_note`, `notified`. It maps the refusals as `classify` does (`Oom.pm:103`): `not-a-basket` and `no-person` are named kinds, not `retry`. Provable alone with `FakeOomPay`.
4. B3. New settings in `extensions/payments.pl` and `Payments/Config.pm` (the `@ODOO_KEYS` list at `:62`, validated at `:133`): `payments_confirm_binding` (new), `payments_oversold_assign_to` (new, a login, blank by default) and `payments_confirm_notify` (new, off). `Payments/Check.pm` says when the confirm binding is missing and a hand-off would run without it.
5. B4. The hand-off step: after `pay.settle` is `recorded` and while the order is still a draft, call the confirm binding once per attempt, with `paid` on. The answer goes into the attempt's hand-off record: `confirm` is `done`, `oversold` or `not-draft`, `flagged` 0 or 1. An `oversold` answer is logged at WARN by order and attempt and shown on the Payments page (`extensions/payments/manager/attempts.md`, the hand-off column) with the shortage. Nothing refunds, voids or cancels. A refusal `not-a-basket` is recorded `not-draft` and logged at WARN: Odoo's cron got there first and the stock was not re-checked at paid.
6. B5. The hand-off's retry rules. A `retry` of `pay.settle` after a lost answer must not call confirm twice: once the attempt records a confirm result, the step is skipped (the same idempotence as `pay.settle` on the PaymentIntent). Provable alone.
7. B6. Docs (`card-payments.md`, the hand-off section), CHANGELOG, SM1480 and SM1158 status notes.

B4 cannot be built as written until question 3 is answered: as it stands the job cannot run `shop.confirm` for a signed-in customer's basket, and for a guest it can only if the visitor login is the scheduled login and the token is still held.

## Tests

Stub: `FakeOomPay` gains a role `confirm`, installed at `$Lazysite::Payments::Oom::CALLER`, called as `( $role, \%input, \%engine, \%ctx )` like `record`. It answers the README's shape. Knobs, new: `confirm_short(variant => n)` (the order is short, so `paid` answers `oversold` and cancels nothing), `confirm_state('sale')` (the cron got there first, so `refused/not-a-basket`), `confirm_flag_refused` (`flagged` 0 and `flag_note`), `confirm_needs_person` (`refused/no-person`), and `lose_answer` for the confirm role. The existing `FakeOomPay::add_order` and `post_process` give the draft-then-posted sequence.

- a paid attempt with enough stock answers `confirmed`, records `confirm: done`, and logs nothing at WARN
- a paid attempt short of stock answers `oversold`, the order is not cancelled, the attempt keeps the shortage, a WARN is logged by order and attempt, and no refund call is made
- the engine feeds `order`, `access_token`, `paid` and the settings, and a request that names any of them is refused by name
- `assign_to` is sent only when the setting is set; an `assign_to` Odoo refuses (`usage`) is flagged `config` with the setting named, and is not retried at the 5-minute schedule
- the cron first: `not-a-basket` is recorded `not-draft` and WARNed, the hand-off is still `done`, and the payment is not retried
- `refused/no-person` is a `config` flag naming the setting, once per attempt
- a lost answer to `shop.confirm` is retried, and `pay.settle` is not called a second time once it is `recorded`
- `flagged` 0 shows on the Payments page with Odoo's words, the order stays confirmed and the attempt is not failed
- the token is in no log line, call record, attempt field after the post, or Payments page row (a scan, as t/unit/payments/101 does)
- sabotage target: let the step cancel on `oversold`; the no-cancel case goes red

## What lazysite will not do

- Refund, void, cancel or capture on this path. Decision 8: never refunded automatically. The pack never does either.
- Decide stock. Odoo's reservation is the answer; lazysite shows `oversold` and the lines.
- Hold up the hand-off for the call. `pay.settle`'s result is the hand-off's; `shop.confirm` is a second step whose failure is flagged and does not undo the first.
- Mail the customer about the shortage. Odoo's activity tells staff.

## Needs a ruling

Question 3. Question 5 (the settings) is smaller.

# 6. A0: the order's id, shared by items B, C and D

This is one build step, listed once.

1. Keep `$ret->{order}` (the id) beside the name in the basket record at `Basket/Move.pm:50` (a new field `order_id`; `Store.pm`'s record shape, `:151`), and in the attempt that the payment start makes from the record (`lazysite-pay.pl:331-350`, `Record.pm:115-137`; a new field `order_id`). For a signed-in basket the id is read from `shop.basket`'s report, which carries `order` (shop README, "shop.basket"), as `Copy.pm:111` already reads `name`.
2. Prove the question in section 3.4 first: add a case to t/unit/odoo/403 that a guest order's engine parameters carry the integer id where the pack's parameter is an integer. If the fixture and the pack disagree, fix the engine feed in the same step, and say so in the commit.
3. A record or attempt made before this step has no id. The steps that need one skip it and name the case in the log (`no-order-id`), as the hand-off flags `no-access-token` (`Handoff.pm:305-308`).

Tests: the record keeps the id and no other record field changes; an old record reads without it; the id is never in an answer to the browser.

# 7. `shop.guest_match` (decision 9)

## Where lazysite calls it, or would

On a request, in the basket route (`extensions/odoo/lib/Lazysite/Odoo/Basket/Route.pm`), after a guest has confirmed the email address they gave in the contact form, for the order the record holds. It is not called by the hand-off or the schedule. It is the `matched`, `none` or `ambiguous` answer the page tells the guest.

Nothing confirms an email address today (section 2, not found), so the call has no trigger. Questions 2, 4 and 6.

## What changes

1. A0 (section 6).
2. C1. The confirmation, new module `Lazysite::Odoo::Basket::Confirm` (a new module of the Odoo extension) (new; the Odoo extension, not core): a code mailed to the address the guest gave, kept in the record with a time limit and a count of tries, checked in constant time. It never touches Odoo. This is proposed in question 4; it is built only if that is ruled. Provable alone with a fixed clock and a captured mail.
3. C2. The record gains `email_confirmed` (a time) and `matched` (a flag), set by the confirmation and by a `matched` answer. The contact's email is no longer wiped at create (ruling 371 q12 wipes it on success): the confirmation needs it, so the record keeps the address only, mode 0600, until the code is checked or the 30 days run out. This amends question 12 and is part of question 4.
4. C3. `Binding.pm`: engine parameters for `shop.guest_match`: `order` (the id) and `access_token` (a secret), with `website`. Exclusive to the engine, as pay.settle's are. Provable alone, beside t/unit/odoo/403.
5. C4. The route action `match` (new, `?basket=1`, POST): only for a record with `as: guest`, `email_confirmed` set and `matched` unset. It calls the binding named by a new setting `basket_binding_match`, as the service login (question 2). The answer to the browser is one of three fixed sentences and never the customer's id, name or email (the pack's own rule: "a guest must not learn who holds an address"). `matched` sets the record's `matched`; the quotation stays under its token (the pack keeps the token working: `guest_order` compares the token and not the partner).
6. C5. The cached copy is dropped on `matched` (an event of the existing list, `basket plan section 5`, event 1) and the next read rebuilds it. The order's partner is now the customer; Odoo works the pricelist out again, so a total can change (question 4 handles when).
7. C6. Sign-in. A guest who signs in after the match is on an order whose partner is the customer; no merge is built (ruling 371 q5 stands unless question 4 revisits it).
8. C7. Docs, check lines for the new setting, CHANGELOG, status notes.

## Tests

Stub: `FakeOomShop` gains a role `match`, at `$Lazysite::Odoo::Basket::CALLER`. It models a table of customers by email, trimmed and compared without case. It answers `matched` with a partner id, `none`, or `ambiguous`; refuses `service-only` when the ctx login is the connection login; refuses `not-a-guest` for an order already matched; refuses `not-yours` for a wrong token, and `not-a-basket` for another state. A guest partner with `website` set, no parent and no user is not counted (the README's rule). New knobs: `customers(email => n)`, `match_login('service'|'connection')`.

- the code is mailed once, held with a time limit, and a wrong code three times ends the attempt
- a right code sets `email_confirmed`; a code for another visitor's record does nothing
- `match` before the code is confirmed is refused by the route and reaches no call (a probe in the stub)
- one customer with that email answers `matched`; the record's `matched` is set and the copy dropped
- none answers `none`; two answer `ambiguous`; each writes nothing in the stub
- the answer to the browser holds no id, name or email in any of the three cases (a scan)
- a returning guest whose earlier orders left guest partners is `matched` to the one real customer
- `service-only` when the binding runs as the connection login, and the route says the match is unavailable
- a second `match` after `matched` is `not-a-guest` and is treated as already done
- the contact's email is wiped when the code is checked or the record ends, and is in no log line
- an order that Odoo cancelled ends the record and the match is not called
- the stub's order id is the integer and never the name

## What lazysite will not do

- Confirm an email address by trusting what the browser says. The pack takes the site's word (README: "OOM takes that on the site's word and does not check it"), so the site's proof must be real.
- Say who holds an address, to the guest or in a log.
- Match anything but a guest's order, or match a signed-in customer's basket.
- Merge a guest's order into the signed-in person's own basket. Ruling 371 q5.
- Archive or delete the guest's partner. The pack keeps it as a delivery address.

## Needs a ruling

Questions 2, 4 and 6. Without them the item is "call the operation, with no trigger".

# 8. `pay.link` (decision 5)

## Where lazysite calls it, or would

On an operator action, in the payments extension. Today staff assemble the link from Odoo's portal link (`card-payments.md:299-326`). `pay.link` makes the lazysite pay page's address, with the order's token (made if the order has none), for staff to send. The page it opens is built: `starter/pay.md:13-40` posts `order` and `access_token` to the start route, and `lazysite-pay.pl:296-350` reads the order and amount from Odoo's `pay.payable`.

The caller is staff, not a visitor: the README says "staff tooling, or the site's operator page, never a visitor". In the payments extension that is a manager action behind `manage_payments` (`extensions/payments.pl:153-170`, the gate and `cookie_cap` pattern of `payments-handoff-run`).

## What changes

1. D0. Question 2 (the service login).
2. D1. A setting `payments_link_binding` (new) and `payments_pay_page` (new, a path, default `/pay`, the shape the README requires: starts with `/`, no query, fragment, space or control character, at most 512). `Payments/Config.pm` validates both; `Payments/Check.pm` names a missing binding. Provable alone.
3. D2. A role `link` in `Payments::Oom` (`Oom.pm`, beside `choices`): sends `order` (the name, as `pay.payable` takes it), `path` and `website`, and reads the custom entry's `returned`: `order`, `url`, `access_token`. A refusal is a named kind: `cancelled`, `already-paid`, `not-a-quotation`, `expired`, `nothing-to-pay`, `not-found`, `no-domain`, `service-only`. Provable alone with `FakeOomPay`.
4. D3. The manager action `payments-link` (new; `gate => ['manage_payments']`, `mutates => 1`, params `order`, optional `website`). It returns the `url` once, in the answer to that request, as SM1546 returns a secret. The link is for the staff member to send, so the answer carries it and nothing else does. The Payments page gets a form for it (`extensions/payments/manager/`; a new page or a block of `attempts.md`, to be settled at build).
5. D4. Secrets. The action's audit line, the call record, the log and the manager's response log hold the order's name and the outcome, never the `url` or the token. Provable by a scan, as t/unit/payments/101 does for the token.
6. D5. Docs: `card-payments.md` section "A customer who phones" says staff make the link in the manager, and the operator sets the Odoo website's `domain` to the site's host (the link is `https://<the website's domain><path>?...`; `refused/no-domain` otherwise). CHANGELOG, SM1480 status note.

Unconfirmed: whether the link's host (the Odoo website's `domain`) is the lazysite site's host on a real deployment. The pack reads it from Odoo's `website.domain` and refuses a website without one. The operator sets it; the plan cannot.

## Tests

Stub: `FakeOomPay` gains a role `link`. It answers `url` as the README builds it (`https://<domain><path>?order=<name>&access_token=<token>`, the values percent-encoded), makes a token for an order that holds none and answers the same token again for one that holds it, and refuses with the payable reasons in the README's order. Knobs, new: `website_domain(undef)` (`no-domain`), `link_login('service'|'connection')` (`service-only`).

- a payable order answers a url whose order and token are percent-encoded and whose path is the setting's
- an order with no token is given one; a second call answers the same token
- each payable refusal reaches the action as its named kind; `not-found` for an unknown order
- `no-domain` names the website
- `service-only` when the binding runs as the connection login
- a path with a query, a space, no leading `/`, or over 512 characters is refused at the setting, not at a call
- the manager action is refused without `manage_payments`, and as a visitor
- the `url` and the token are in the answer to the one request and in no log line, call record, audit line, attempt, journal or file (a scan of each)
- the link opened as the pay page starts a payment for that order (an existing start-route test with the link's own values: `t/unit/payments/103`)
- a link for an order already paid is refused `already-paid`, so staff never send a link that cannot be paid

## What lazysite will not do

- Take card details. Decision 5.
- Hold, store or re-show a link. It is made on request and shown once. The order's token is Odoo's and is on the order.
- Make the amount. The page carries none; `pay.payable` reads it (`starter/pay.md:19-22`).
- Offer it to a visitor or to a signed-in customer. Staff only.
- Email the link. Staff send it by the means they choose; sending mail from the site is a separate ruling.

## Needs a ruling

Question 2. Question 7 is smaller.

# 9. Build order

Each step is one commit by the lazysite developer agent under the project's release contract, and each passes its own tests alone. The OOM floor for every step that calls a new operation is boom 0.62 (shop 1.10.0, pay 1.3.0); the extension's `owns.deps` line says `libodoo-oom-perl >= 0.03` (`extensions/odoo.pl:242`) and moves to 0.62 in the first step that calls one. Unconfirmed: whether the extension's `Check.pm` reports the pack versions; the plan assumes it does not and adds a line.

1. A0. The order's id (section 6). Proves section 3.4.
2. A1 and A2, then A3 to A5. `shop.abandoned` on the schedule. Needs questions 1 and 2 for the scheduled login. Independent of the others.
3. B1 to B3. The engine parameters, the `confirm` role and the settings, with `FakeOomPay`. No behaviour change in the hand-off.
4. B4 and B5. The hand-off step. Needs question 3.
5. D1 and D2. The `link` role and settings, no action yet. Needs question 2 for the credential.
6. D3 to D5. The manager action and docs.
7. C1 to C3. The email confirmation, if question 4 is ruled for a mailed code.
8. C4 to C7. The match action and docs.
9. The guide, CHANGELOG and status notes of SM1480, SM1158 and the basket plan's section 11 ("planned, not shipped" becomes shipped).

The order puts the id first because three items need it, then the item with the smallest need of a ruling. Item B and item D wait on the same credential question as C.

# 10. Questions for the owner

Written as the basket plan's section 15 is. Each is not settled by a filing, a ruling or the basket plan. Each has a recommended answer.

1. Who runs `shop.abandoned`, and when?
   Decision 7 says "a job in Odoo's own scheduler". That cannot be literal: Odoo's `ir.cron` runs Odoo's own code, and `shop.abandoned` is an OOM operation called from outside. boom says the site's scheduler runs it (shop README).
   - (a) A `schedule.conf` entry that runs an Odoo binding (`schedule-run`, existing), once a day, with `days` 30 and `limit` 200 fixed. No code in core.
   - (b) A new daemon job in `Scheduler.pm`, as `payments-handoff` is. It adds a line to core that names the Odoo extension, which t/lint/321 counts and ruling 370 forbids.
   - (c) An Odoo server action that calls lazysite. Odoo does not call out to lazysite today and the pack does not do it.
   Recommended: (a). Read decision 7 as "a daily scheduled call, from the site's schedule, to Odoo's job", and amend its wording in SM1480.

2. How does lazysite run an operation that is service-login only?
   `shop.abandoned`, `shop.guest_match` and `pay.link` refuse a portal login. The connection login is a portal user, `connection` is the only request credential a binding can have besides `session`, and SM1538 refuses a service login equal to the connection login.
   - (a) A third binding credential, `service` (new, in the Odoo extension's `Binding.pm`, as `session` is), that runs the call as `odoo_service_login` with its key file. One place, one check, for all three.
   - (b) Use a scheduled binding's own login (SM1161) for `shop.abandoned` only, and leave the other two unbuilt. This works with no code and does not help a request or a manager action.
   - (c) Ask boom for a way to give a service-only operation the service credential when the request login is a portal user, as `pay.settle` does (`service_only` in the pay pack uses `act_as_conf`).
   Recommended: (a), and (b) for `shop.abandoned` until it exists, since (b) needs no code. Unconfirmed: how OOM takes a login for a call in process and through `oomd`; the build checks it first. If (a) is not possible, (c).

3. How does `shop.confirm` with `paid` run in the hand-off?
   Findings 2 and 3: it acts for a person and the hand-off has none; it refuses a non-draft order and Odoo's cron confirms within about ten minutes of `pay.settle`.
   - (a) Ask boom for `paid` to be callable by the service login and to accept an order that is already `sale`: read its moves, flag it if short, and not call `action_confirm` again. Lazysite calls it after `pay.settle` in the hand-off for guests and customers alike.
   - (b) Call it only for a guest, as the visitor login with the token, straight after `pay.settle`; a customer's basket is not checked at paid; a cron that wins is `not-draft`, WARNed. Builds now; leaves the signed-in customers, who are most of a returning shop's orders, uncovered.
   - (c) Call it from the visitor's return page request, where a person is present. It does not run if the visitor closes the tab.
   Recommended: (a) as the ask, and build (b) behind the same `confirm` role as the interim, so the ask changes only the credential. Unconfirmed: whether Odoo's cron can confirm the order between `pay.settle` and the call, as the pack's code suggests (`Handoff.pm:50-58` says "usually within ten minutes").

4. How is a guest's email confirmed, and when is `shop.guest_match` offered?
   Nothing confirms an email today (section 2).
   - (a) A code mailed by lazysite to the address given in the contact form, entered on the site; offered after the order is paid, on the return page, never before, because Odoo works the pricelist out again for the customer and a match before payment can move the total and make the start refuse `changed`.
   - (b) The same code, offered before payment, with the payment start's existing `changed` refusal as the safety.
   - (c) The Odoo sign-in: a person who signs in as the customer proves the account, so a guest order whose email equals the person's is matched. Needs the identity to carry the person's email (unconfirmed: `Identity.pm` was not read for it) and revisits ruling 371 q5.
   - (d) Not built. The guest stays a guest; decision 9 waits.
   Recommended: (a). It leaves (c) as a later ruling, because ruling 371 q5 stands. The contact's email is kept in the record, mode 0600, until the code is checked or the record ends (an amendment to ruling 371 q12, which wipes it at create). Proposed bounds, all new: six digits, fifteen minutes, three tries, one mail per address in ten minutes (the bound OOM's `shop.signup` uses).

5. What does an oversold flag name, and does the customer get Odoo's mail?
   `shop.confirm` takes `assign_to` (a login) and `notify`.
   - (a) Two payments settings: `payments_oversold_assign_to`, blank by default (Odoo then uses the salesperson, then the team leader, then the service login), and `payments_confirm_notify`, off.
   - (b) Fixed behaviour with no setting.
   Recommended: (a). `notify` needs an outgoing mail server in Odoo, which the lab instances lack (shop README, "shop.signup"); off by default avoids a `notified` 0 on every order.

6. Where does the guest-match action live, and who may call it?
   - (a) In the basket route (`Route.pm`) as one more action of `?basket=1`, a POST, behind the same CSRF kit and caps as the other writes, for a visitor with a record.
   - (b) A separate endpoint.
   Recommended: (a). The route already carries the kit guard, the visitor key and the caps, and a second endpoint repeats them (ruling 370: one small change, not a new surface).

7. Where does staff make a pay link?
   - (a) A `payments-link` manager action and a form on the Payments page, gated by `manage_payments`.
   - (b) A new capability, `manage_pay_links`, so a person can make links without seeing keys and attempts.
   - (c) Leave it: staff keep assembling the link by hand.
   Recommended: (a). `manage_payments` is held by the operator group only (`extensions/payments.pl:153-160`); a narrower capability is a later ruling if sales staff who are not operators are to make links.

# 11. Risks, plainly

- Three items depend on question 2, and two on questions 3 and 4. Without rulings the buildable part is A0, A1 to A5 on a scheduled login, B1 to B3, D1 and D2.
- The hand-off's call to `shop.confirm` is only reliable if it runs before Odoo's cron. The window is short and the cron's timing is Odoo's. The recorded `not-draft` result makes the loss visible, not absent.
- A flagged paid attempt left over 30 days can have its order cancelled by `shop.abandoned` with money taken (A4). The cancel is reversible in Odoo (`action_draft`, the pack's revert), and the WARN gives notice. Unconfirmed: whether a flagged attempt stays open that long in practice; `Handoff.pm` keeps it however old.
- Matching before payment can change the total (Odoo works the pricelist and fiscal position out again). Question 4's recommended answer avoids it.
- The order id may be passed as a name today (section 3.4). If it is, that is an existing defect in the basket and A0 fixes it, in a commit of its own.
- Everything here is tested against stubs. No test touches a real Odoo. The live proof is boom's (`packs/shop/t/22-shop-62.t` offline and the live files) and the lab run is SM1516's.

# 12. Ruling 372 (2026-12-10): the shop uses boom 0.62

Ruling 372 answers the seven questions of `docs/plans/2026-12-10-the-shop-uses-boom-0-62.md` (section 10). The plan is the specification for decisions 5, 7, 8 and 9 on boom 0.62.

1. Lazysite runs `shop.abandoned`, because lazysite created the quotations: a daily `schedule.conf` entry running an Odoo binding, `days` 30, `limit` 200. Decision 7's "a job in Odoo's own scheduler" reads as "a daily call from the site's schedule to Odoo's job".
2. A service-only operation runs through a third binding credential, `service`, in the Odoo extension. Until it exists, `shop.abandoned` uses a scheduled binding with a login of its own (SM1161). If OOM cannot take the login that way, boom is asked instead.
3. boom is asked for `shop.confirm` with `paid` to be callable by the service login and to accept an order already confirmed (read its moves, flag it if short, never confirm again). Until it ships, a guest-only interim runs in the hand-off behind the same `confirm` role.
4. A guest's email is confirmed by a code lazysite mails (six digits, fifteen minutes, three tries, one mail per address in ten minutes), entered on the site, and the match is offered after payment only, on the return page. The contact's email is kept in the record, mode 0600, until the code is checked or the record ends; this amends ruling 371 q12.
5. Two payments settings: `payments_oversold_assign_to`, blank by default, and `payments_confirm_notify`, off by default.
6. The match action lives in the basket route, as one more POST action behind its CSRF kit and caps.
7. A pay link is made by the `payments-link` manager action, gated by `manage_payments`; the url is shown once and never logged.
