---
title: "The basket before and after a contact"
subtitle: "One store, one JSON call, one cached copy: how lazysite holds a basket until a visitor gives a contact, and what it holds once the basket is an Odoo quotation"
brand: plain
---

# Purpose and scope

This is a design plan, ruled by the owner on 10 December 2026 (ruling 371, section 15). It changes no code and runs no test.

It covers three queue items, because they share one store.

- SM1480 decision 4 with ruling 336: lazysite holds a basket's lines, and the contact once given, for at most 7 days before a quotation exists. When the visitor gives an email or a phone number, the quotation is created and from then the basket is the quotation.
- Rulings 327 and 332 (in SM1513, SM1514, SM1480): after that, the session holds only the visitor's key and a cached copy of the quotation. Any change invalidates the copy. At payment the quotation, its price and its stock are read live.
- SM1514: add, change, remove and read the basket through one small JSON call that returns the basket and its totals. The page updates in place. A form works without script.

It also holds a check, not a design: whether OOM's data cache meets ruling 327's table (section 12).

# How to read the references

- Lazysite paths are on branch `main` at commit `ec9ab1880` (2026-12-09), read with `git show main:PATH`. A line number is from that blob.
- OOM and boom paths are the working tree of `/srv/projects/odoo/boom`, read only.
- "Not found" means I searched and the thing is not there. I have not guessed.
- Names of settings and files that do not exist yet are proposals and are marked as new.

# 1. What the filings and rulings say

SM1480 decision 4 (`docs/feature-requests/SM1480-a-site-sells-from-odoo-the-basket-is-a-quotation.md:30`)
: Lazysite holds the lines until the visitor gives an email or a phone number. The quotation is then created and is the basket from then on.

SM1480 ruling 332 (`SM1480...md:79-90`)
: Before a contact, lazysite holds the lines. After it, the session holds the visitor's key and a cached copy of the quotation. Any change invalidates the copy. A view is served from the copy. At payment the quotation, price and stock are read live (SM1513 R3).

SM1480 ruling 336 (`SM1480...md:89-90`)
: A session holds a basket's lines and contact for at most 7 days before a quotation is created. The filing says it is a requirement and is not built.

SM1513 ruling 327 (`docs/feature-requests/SM1513-...md:88-102`)
: Product data 60 minutes, price on a list or product page 10 minutes, stock status 5 minutes, price and stock at payment start real time, an order cached until altered. Every time is a site-configurable default. The manager's cache page invalidates by category.

SM1513 ruling 332 (`SM1513...md:104-111`)
: The old row "basket contents: live, held in the site's own session store" is replaced by the two states above.

SM1514 (`docs/feature-requests/SM1514-the-basket-as-a-small-json-call.md:33-50`, `:70-77`)
: One JSON endpoint: add, change quantity, remove, read. Each call returns the basket and its totals and nothing else. The page script updates in place. A visitor without script gets an ordinary form post. The call runs on a path that does not compile per request, and reports its phases in `Server-Timing`. A change to a price or to stock is said in the answer. The budget is 100 ms at the worker, p95 of 200 sequential requests (`SM1514...md:22`).

SM1158 (`docs/feature-requests/SM1158-a-site-takes-a-card-payment.md:489`, `:579-595`)
: A1 (`pay.payable`) returns the amount, the currency and a version of the quotation. The payment start and A2 check the version. An open attempt is reused only for the same version.

Status of all of this: every one of the three filings is a candidate and "nothing built" (`SM1480...md:11`, `SM1513...md:11`, `SM1514...md:11`).

# 2. What exists today

## Found

- A visitor key. 256 random bits minted by the server, in the cookie `lzs_odoo_visitor`, signed with `lazysite/odoo/visitor.secret`, HttpOnly, SameSite=Strict, `Path=/`, 30 days (`extensions/odoo/lib/Lazysite/Odoo/Visitor.pm:23-25`, `:36-41`; `lib/Lazysite/Endpoint.pm:20-28`, `:330-334`). The key is minted only by `GET ?csrf=1` (`lazysite-odoo.pl:415-424`).
- A visitor token bound to the key, and the kit check that every POST passes before extension code runs (`Visitor.pm:45-53`; `lib/Lazysite/Endpoint.pm:221-231`; `lazysite-odoo.pl:527`).
- A file-per-record store with locks, atomic writes and an age prune: the payments record (`extensions/payments/lib/Lazysite/Payments/Record.pm:3-12`, `:173-210`, `:255-290`, `:638-675`).
- A pattern for an hourly detached prune that stays out of the request: n987 (`extensions/odoo/lib/Lazysite/Odoo.pm:3545-3600`; `lazysite-odoo.pl:161-232`).
- The Odoo endpoint, warm-forked behind a pool (`extensions/odoo.pl:447-451`, `:469-474`; `lib/Lazysite/WarmFork.pm:3-44`; `extensions/odoo/lib/Lazysite/Daemon/Service/OdooEndpoint.pm:3-20`, `:68-80`).
- Engine-fed operation parameters for exactly one operation, `pay.settle`, with a secret list (`extensions/odoo/lib/Lazysite/Odoo/Binding.pm:99-114`; `Odoo.pm:1527`, `:1938`).
- The payment start reads the order, amount, currency and version from `pay.payable` and refuses a changed version (`lazysite-pay.pl:296-350`; `extensions/payments/lib/Lazysite/Payments/Oom.pm:140-170`).
- A test seam for OOM answers: `$Lazysite::Payments::Oom::CALLER` (`Oom.pm:38-41`, `:113-115`) and `t/lib/FakeOomPay.pm`.
- A browser helper with token fetch, one retry on a stale token, `batch`, `write` and a `lazysite-odoo:signed-in` event (`extensions/odoo/assets/lazysite-odoo.js:151-230`; `starter/lazysite/templates/docs/odoo.md:1052-1090`).
- Forms can run a public Odoo binding, but a binding with a `visitor_param` is refused for a form, and a page binding (`odoo:ID`) never runs a binding with a `visitor_param` (`starter/lazysite/templates/docs/odoo.md:654-675`).
- A per-viewer page source that renders for the viewer's cookie and is never cached for another viewer: `odoo-identity` (`extensions/odoo.pl:397-402`; `extensions/odoo/lib/Lazysite/Odoo/Hooks.pm:66-82`).

## Not found

- Any store of a basket's lines in lazysite. The Odoo extension keeps the visitor key and nothing else of a basket. `starter/lazysite/templates/docs/odoo.md:1146-1159` says of a guest's order token "the page that receives it keeps it for as long as it needs it; lazysite keeps nothing".
- Any "session store" for visitors. `lazysite/auth` is for accounts (`lib/Lazysite/Auth/Session.pm:41`, `:794`). The data extension says state "such as sessions or baskets is an application and is out" of its scope (`extensions/data.pl:15`, `:64`).
- A visitor-key parameter on any shipped shop or pay operation. `pay.payable` takes `order`, `access_token`, `website` only (`/srv/projects/odoo/boom/packs/pay/lib/Odoo/Pack/Pay/Payable.pm:29-34`). The shop pack finds a customer's basket by the signed-in person, and a guest's by order plus `access_token` (`/srv/projects/odoo/boom/packs/shop/README.md`, "The access token on the basket operations").
- Any basket endpoint, any `?basket=` route, any basket settings (a search of `lazysite-odoo.pl`, `extensions/odoo.pl`, `extensions/odoo/lib` for "basket" finds comments only).
- Any stock read at payment start. `lazysite-pay.pl:296-350` calls `pay.payable` only.
- Whether `lazysite/odoo` is classified in `lib/Lazysite/Stores.pm`. The directory list there has no `odoo` or `payments` entry (`Stores.pm:50-265`). The build checks the store lint (t/lint/121 is named at `Stores.pm:3-18`) before step 1.

# 3. The one store

## Where the pre-contact lines live

Nothing holds them today, so this plan adds one store: a directory of small JSON files.

```text
lazysite/odoo/basket/<id>.json        one record per visitor key
lazysite/odoo/basket/<id>.lock        per-record lock (as Record.pm:255-290)
lazysite/odoo/basket/by-order/<name>  a pointer from an Odoo order name to <id>
lazysite/odoo/basket/prune.stamp      the hourly prune's stamp (as n987)
```

Why here:

- `lazysite/odoo/` is the Odoo extension's own store (`Odoo.pm:78`, `store_dir`). Its data cache already lives in `lazysite/odoo/cache`, made 0700 (`Odoo.pm:1273-1284`).
- A file per record with an exclusive lock and an atomic write is the payments record's design, and its reasons carry over: engine state, not site content, outside every site package (`Record.pm:3-12`).
- The data extension is not used, by its own scope note (`extensions/data.pl:15`, `:64`).
- The warm-fork parent holds code only and every request runs in a fresh child (`WarmFork.pm:11-32`). Memory cannot hold a basket between requests, so a file is the only option that works on every path.

## The key

`<id>` is `sha256_hex("odoo-basket|" . $visitor_key)`, 64 hex characters. It is derived, never the key (`Endpoint.pm:23-25`: a record names a hash of the key, never the key). The cookie is the only way to name a record, and the cookie is signed, so a value the server did not mint names nothing (`Visitor.pm:38-41`).

The payments attempt names the same visitor by `visitor:<16 hex>` (`lazysite-pay.pl:271`, `Record.pm:57`). The record stores that value too, as `visitor`, so a payment event can find a basket (section 6).

## The record

```json
{
  "v": 1,
  "id": "<64 hex>",
  "visitor": "<16 hex>",
  "state": "lines",
  "created": 1796900000,
  "updated": 1796900300,
  "expires": 1797504800,
  "rev": 4,
  "lines": [ { "variant": 12, "quantity": "2" } ],
  "contact": null,
  "as": "guest",
  "order": null,
  "token": null,
  "version": null,
  "copy": null
}
```

States:

- `lines`: no quotation. `lines` holds the basket. `expires` is set.
- `creating`: a quotation is being made. The write-ahead state (section 4). `contact` and `idem` are held.
- `quotation`: the basket is an Odoo quotation. `order` is its name. `token` is a guest's access token (a secret). `copy` is the cached copy. `lines` and `contact` are gone.
- `ended`: the quotation was paid or cancelled. `order` is kept for the return page. The next add starts a fresh record cycle.

Rules:

- A line is a variant id (integer) and a quantity (text, as OOM takes it: `shop.basket_from` and `shop.line` take `quantity` as text or number). At most 50 lines, as `shop.basket_from` takes at most 50 (`packs/shop/README.md`, "shop.basket_from"). A file is at most 16 KB.
- `token` is held as the payments record holds the order token: in the file alone, mode 0600, never in a log, a call record, an audit line, an answer or a page (`Record.pm:19-25`).
- `contact` is held only in `creating`, and is wiped on success. Odoo holds the partner from then on.

## The 7 days and how they are enforced

Rule: a record in `lines` or `creating` state is gone 7 days after its first line was added. The clock is `created`, set once. It is absolute, not sliding. Touching the basket does not extend it. A site setting (new) `basket_hold_days` may lower the 7 and never raise it (valid 1 to 7).

Enforcement has two layers, so the rule holds even if one fails.

1. At read. Every read and write of a record in `lines` or `creating` state first compares `expires` with the clock. A record past it is unlinked on the spot and treated as absent. This is a cheap check on a file already open. It needs no scheduler.
2. At prune. An hourly detached pass removes expired records that nobody read. It copies n987 exactly: one stat of `basket/prune.stamp`, a non-blocking flock, the stamp rewritten before the pass, a double fork so no warm-fork parent or CGI waits for it, bounded to 500 entries a pass (`Odoo.pm:3545-3600`; `lazysite-odoo.pl:161-232`). It runs after a request has passed the guard (`$GUARDED`, `lazysite-odoo.pl:104-110`). Its own log file, as n987's.

A record in `quotation` or `ended` state holds no lines and no contact. It is a pointer, a secret and a cache. It is pruned after 30 idle days (the cookie's own life, `Visitor.pm:25`). That figure is a proposal (question 2).

The cookie outlives the record. After day 7 the visitor still has a valid key and a fresh empty basket. Nothing is orphaned.

Test seam: every function takes `now`, as `Record::new_attempt` does (`Record.pm:128`).

## Personal data

The only personal data lazysite holds before a quotation exists is the `contact`, and only while a create is in flight or has failed. A failed create keeps it for retry up to the 7 days. It is wiped at success. The file is mode 0600 in a 0700 directory. Nothing else encrypts it. That is the same protection the payments record gives the order token (`Record.pm:19-25`). Recommended: accept that (question 12).

# 4. The moment lines become a quotation

## What OOM ships today

All from `/srv/projects/odoo/boom/packs/shop` (pack 1.9.0, `pack.yaml:1-6`) and `/srv/projects/odoo/boom/packs/pay` (pack 1.2.0, `CHANGES:1`).

- `shop.guest_basket`. Parameters `lines`, `email`, `name`, `street`, `city`, `zip`, `country` are all required; `street2` and `phone` are optional (OOM's Odoo/Pack/Shop/GuestBasket.pm lines 36-45 and 68-78, which this tree does not hold). It makes a new partner for each guest order. Its answer is the custom entry `order`, `name`, `access_token`. The token is in that entry only (`README.md`, "shop.guest_basket"). A repeat with the same idempotency key makes the same order and answers no token.
- `shop.basket_from`. For a signed-in person: `lines`, `website`. Makes the person's basket or raises quantities. Rows that cannot be ordered are held and named with a reason (`README.md`, "shop.basket_from").
- `shop.line`. Sets a variant's quantity. `0` removes. Refusals: `no-longer-available`, `out-of-stock`, `insufficient-stock`, `quantity`. A change of an existing basket is 7 requests to Odoo (`README.md`, "shop.line").
- `shop.basket`, `shop.delivery_methods`, `shop.delivery`, `shop.confirm` take an optional `access_token` with `order`, for the visitor login only. A token with no order is `usage`.
- `shop.address` and `shop.addresses` are for account holders only and take no token (`README.md`, "The access token on the basket operations").
- `pay.payable`: reads whether an order is payable, with `version` (`v1:` and a SHA-256), by `order` plus `access_token`, or the signed-in person's basket (`packs/pay/README.md`, "pay.payable").

## A gap between the ruling and what ships

Ruling 336 says an email or a phone number creates the quotation. `shop.guest_basket` as shipped needs a name, an email and a full delivery address together. And after creation a guest cannot set an address, because `shop.address` takes no token. So an email or a phone number alone cannot make a useful guest quotation with what ships.

Recommended answer (question 1): make the trigger "the visitor submits the checkout contact form", which carries name, email, delivery address and, optionally, phone. An email or phone given on its own is kept in the record's `contact` and the lines stay held. Ask OOM for a relaxed `shop.guest_basket` (email or phone, name and address optional) and a token-taking guest address operation. Then the trigger can move to the ruling's words with no change to the design below.

## The guest, step by step

Trigger: `POST ?basket=1 {"op":"contact", ...}` while the record is in `lines` state.

1. Lock the record. Check `expires`.
2. Validate the contact fields with the same limits `shop.guest_basket` states (length at most 128, no control characters or angle brackets, an email shape). The binding's own checks run again in OOM.
3. Set `state` to `creating` and write `contact` and an `idem` value (a random 128 bits). Write to disk first. This is the write-ahead step.
4. Call `shop.guest_basket` through the guest-create binding with `lines` from the record and the contact fields, and the `Idempotency-Key` set to `idem` (the header path: `lazysite-odoo.pl:571-584`, `:704-718`; the engine's `idem_key`, `Odoo.pm:1522`). Mode `public`, `apply: immediate`. This is the "anonymous write path" (`starter/lazysite/templates/docs/odoo.md:914-966`).
5. On success the answer's `result.changes[].returned` carries `order`, `name` and `access_token` in this one answer (`starter/lazysite/templates/docs/odoo.md:1149-1159`). Take them in the endpoint, in the same request.
6. Write the record: `state` `quotation`, `order`, `token`, `lines` and `contact` removed, `rev` incremented, and the `by-order/<name>` pointer. Then build the cached copy (section 5).
7. Answer the browser with the basket. The token is never in the answer.

If step 4 is refused (a held row, `usage`, a transport failure), the record returns to `lines` with the refusal kept for the answer. `contact` stays for a retry until day 7.

### A hazard in step 5 to 6

If the process dies after Odoo applied the change and before step 6 wrote the token, the token is lost. The retry carries the same `idem`, Odoo answers the same order and no token. The quotation is then an orphan in Odoo that lazysite cannot reach.

Mitigation inside lazysite: the write-ahead record keeps `idem`, the failure is logged by name, and the visitor is asked to start the contact again, which makes a second quotation. The first is cancelled by Odoo's planned abandoned job (`shop.abandoned`, not shipped).

Better, and an ask of OOM (question 6): let `shop.guest_basket` take a caller-supplied `access_token`. Lazysite mints it, stores it before the call, and a retry is exact. This also removes the need to carry a secret back in an answer. It needs `%ENGINE_PARAMS` for that operation (section 11).

## The signed-in person, step by step

A person signed in to Odoo has given a contact: the account. So a quotation exists from the first line, with no pre-contact state. Two cases.

Signed in before the first line (the cookie `lzs_odoo_session`, `Session.pm:43-44`, scoped to this endpoint's path, `Session.pm:189-198`; `lazysite-odoo.pl:1094-1096`):

- The first add runs `shop.line` through a session binding (`credential: session`, `starter/lazysite/templates/docs/odoo.md:880-909`). OOM makes the basket for that person if there is none (`packs/shop/README.md`, "shop.line"). The record goes straight to `quotation` with `as: account`, no `token`, and `order` read from the answer.

Signed in after lines were held, or after sign-in on a later day:

- The move is made by the first basket call that sees both a session and a record in `lines` state. It runs `shop.basket_from` with the record's lines through the session binding. Odoo's plan names rows it held, with reasons (`packs/shop/README.md`, "shop.basket_from"). Those become `notices` in the answer, once.
- On success the record goes to `quotation` with `as: account`. The cached copy is built from `shop.basket`.
- Why "first call after sign-in" and not inside `_signin` (`lazysite-odoo.pl:1103-1133`): the sign-in request names no binding, so the endpoint does not know which binding to run (the same reason `_address_refusal` is held on calls, `lazysite-odoo.pl:602-614`). The helper already fires `lazysite-odoo:signed-in` (`starter/lazysite/templates/docs/odoo.md:1078-1090`). The page script calls `basket.read()` on that event. A page without script moves the lines on its next basket view.

A person with an existing Odoo basket gets the held lines added to it, because `shop.basket_from` raises quantities of variants the basket holds and adds the rest (`packs/shop/README.md`, "shop.basket_from"). The lazysite record cannot tell, and does not need to.

## A guest who signs in later

The guest-to-customer move is planned in OOM, not shipped (the odoo agent, 10/12). Until it ships, a guest who signs in after giving a contact keeps the guest quotation under its token. The sign-in does not merge it. The person's own basket is a second quotation. The page is told (`notices` kind `guest-basket`) so it can offer "pay the guest basket" or "start over". Question 5.

# 5. What the session holds afterwards, and what invalidates it

## What is held

After the move, the record holds:

- the key (its filename `<id>`; the cookie is the visitor's side);
- `order` (the name, not a secret);
- `token` for a guest (a secret);
- `as` (`guest` or `account`);
- `copy`: the last answer's basket, its `rev`, `at` (the time it was read from Odoo), and `version`.

"Session" in ruling 332 is this record. The browser holds only the cookie.

## What the cached copy is

The copy is the exact `basket` object the JSON call answers (section 7), plus `at` and `version`. A view is served from it. A write replaces it from the answer to the write, or drops it so the next read rebuilds it.

Building a copy costs two live reads: `shop.basket` (lines, totals, bands) and `pay.payable` (`version`). `shop.basket` carries no version (`packs/shop/README.md`, "shop.basket"), and only `pay.payable` does (`packs/pay/README.md`). Ask OOM to put `version` in the `shop.basket` report (question 10). Until then the copy is built from the two reads, batched in one request (`lazysite-odoo.pl:786-815`).

## The events that invalidate it

The copy is dropped, and the next read rebuilds it, on any of these.

1. A write through the JSON call by this visitor: add, set, remove, contact, delivery or address.
2. A refusal that says the quotation is not the visitor's or not a basket any more: `not-yours`, `not-a-basket`, `no-basket`, or `pay.payable` answering `not-found`, `cancelled`, `expired`, `not-a-quotation`. The record moves to `ended`.
3. The payment start (`lazysite-pay.pl:298-350`). It reads live. If the version it reads differs from `copy.version`, the copy is replaced. If it refuses `changed`, the copy is dropped and the answer's version is returned so the page can show the quotation as it now is (`lazysite-pay.pl:344-350`).
4. A payment event for the order: `paid`, `processing`, `failed`, `expired`, a refund (`Record.pm:343`, `apply_event`; `Stripe.pm:333-360` for the event types). The payments code finds the record through `by-order/<order>` (the attempt names the order, `Record.pm:131`). A `paid` event moves the record to `ended`.
5. Sign-in or sign-out. The copy is read as a person or as a guest, so a change of who reads it drops it. Sign-out also drops a copy built for an account.
6. A ceiling on age (question 3). Ruling 327 says "until altered". Nothing signals an alteration made in Odoo by staff, or by Odoo's own jobs. `basket_cache_ceiling` (new, default 900 seconds, 0 means no ceiling) bounds it.
7. A record shape the code does not know (`v` is not 1): the copy is a miss, never an error.
8. The visitor key changes (cookie lost). Not an event of the record: the old record is unreachable and expires.

Not an event, on purpose: a price change in Odoo. A quotation line's price is fixed when Odoo makes it. The live read at payment catches the rest.

## What is live at payment

The payment start (`lazysite-pay.pl:296-350`) already reads `pay.payable` live. It does not read stock. Three changes, in section 8:

- order and token come from the record, not the request;
- a live `shop.basket` read (lines with `band`, `orderable`, `reason`, computed live: free stock is "read for each question and never kept", `packs/shop/README.md`, "What Odoo is asked") is compared with the version the page showed;
- a stock refusal is a refusal by name (`stock`) with the lines that fell short, never silently absorbed (SM1513 R3).

# 6. Who answers the JSON call, and the warm-fork rules

## The decision

The call is a new route on the existing endpoint: `GET` and `POST /cgi-bin/lazysite-odoo.pl?basket=1`. Not a new CGI. SM1514 left this open ("whether the endpoint rides the warm-fork or is its own pooled handler", `SM1514...md:51-54`). The reasons:

- The Odoo session cookie is scoped to the path of this endpoint (`Session.pm:189-198`, default `/cgi-bin/lazysite-odoo.pl`). Another script would never receive a signed-in person's cookie.
- The visitor cookie, its secret and the kit check are already this endpoint's (`Endpoint.pm:20-28`; `lazysite-odoo.pl:527`).
- It is already warm: `{ script => 'lazysite-odoo.pl', warm => 1, preload => [...] }` (`extensions/odoo.pl:447-451`). The parent compiles the endpoint and every `Lazysite::` module it names (`WarmFork.pm:80-109`), so new modules under `extensions/odoo/lib` are preloaded with no declaration.
- `FrontDoor::route` runs `lazysite-*.pl` as a named CGI surface with no auth wrapper (`lib/Lazysite/FrontDoor.pm:85-90`). Only the processor and manager API are wrapped. The endpoint checks its own caller (`lazysite-odoo.pl:53`). So SM1514's "a signed-in request is relayed through the pool (86 ms measured)" (`SM1514...md:25-27`) is about the wrapped surfaces. Whether the endpoint's own signed-in path pays that relay is not found. The lab measurement (SM1516) settles it.

## What the warm-fork rules require of the new code

From `WarmFork.pm:11-32` and the lint it names:

- The parent holds code only and reads no request. Each request is a fresh child that exits after answering. No cache or counter may live in memory between requests. The cached copy and every lock are files.
- Every file-scope variable of every module the parent loads must be a constant (t/lint/272, `WarmFork.pm:17-20`). New modules declare tunables with `our` only for test seams that default to undef, as `$CALLER` does in `Oom.pm:41`, and read site settings per request.
- File-scope state in `lazysite-odoo.pl` is set before the line that runs `main()` (n981, t/lint/675; `lazysite-odoo.pl:104-112`).
- A post-answer job must not hold the child's connection: use the n987 double fork (`lazysite-odoo.pl:161-232`).
- Without a pool, the same code runs as a plain CGI: slower by the process start, correct either way (`OdooEndpoint.pm:76-85`: no pool conf means no parent exists).

# 7. The JSON call

## URL, methods

```text
GET  /cgi-bin/lazysite-odoo.pl?basket=1          read
POST /cgi-bin/lazysite-odoo.pl?basket=1          change (JSON body)
```

`GET` mints a visitor key if there is none, as `?csrf=1` does (`lazysite-odoo.pl:415-424`), and returns `visitor_token` in its answer. So the page needs one call, not two, to start. `GET` changes no basket. It answers `Cache-Control: no-store` (`lazysite-odoo.pl:129-130`).

Any other method is `405 method` (declared at `extensions/odoo.pl:386`).

## POST body

Capped at 64 KB, read through `Endpoint::read_body` (`Endpoint.pm:67-84`). The kit's `post_guard` runs first (`Endpoint.pm:221-231`).

```json
{ "op": "add",     "variant": 12, "quantity": "1",  "rev": 4, "visitor_token": "..." }
{ "op": "set",     "variant": 12, "quantity": "3",  "rev": 4, "visitor_token": "..." }
{ "op": "remove",  "variant": 12,                   "rev": 4, "visitor_token": "..." }
{ "op": "contact", "email": "...", "name": "...", "phone": "...", "street": "...",
                   "street2": "", "city": "...", "zip": "...", "country": "GB",
                   "rev": 4, "visitor_token": "..." }
```

- `add` adds `quantity` to what the basket holds. `set` is the absolute quantity. `remove` is `set` with `0`. These are the SM1514 verbs add, change and remove. In `quotation` state `set` and `remove` map to `shop.line`; `add` is read, summed and sent as `shop.line` (OOM has no add-delta for a line).
- `quantity` is text, as OOM takes it. Rounding rules are OOM's (`refused/quantity`).
- `rev` is optional. When sent and not the record's `rev`, the answer is `409 changed` with the current basket. This stops two tabs overwriting each other.
- `Idempotency-Key` is optional on writes in `quotation` state and is passed to OOM (`lazysite-odoo.pl:571-584`).

## Answer

```json
{
  "ok": 1,
  "rev": 5,
  "cached": 1,
  "visitor_token": "...",
  "basket": {
    "state": "quotation",
    "order": "S00042",
    "as": "guest",
    "currency": "GBP",
    "lines": [
      { "variant": 12, "name": "Rice", "quantity": "3", "uom": "kg",
        "unit": "3.20", "subtotal": "9.60", "total": "11.52",
        "band": "available", "orderable": 1, "reason": "" }
    ],
    "units": "3",
    "totals": { "untaxed": "9.60", "tax": "1.92", "delivery": "0.00",
                "total": "11.52", "complete": 1 },
    "version": "v1:<64 hex>",
    "expires": null,
    "notices": [ { "kind": "price-changed", "variant": 12, "text": "..." } ],
    "can_pay": 1
  }
}
```

- Money is decimal text, as OOM gives it. No floats.
- `visitor_token` is present on `GET` only.
- `version` is present in `quotation` state only. The page sends it back as `version` when it starts a payment (`lazysite-pay.pl:346`).
- `expires` is an ISO time in `lines` state, so the page can say "held until". It is null otherwise.
- `totals.complete` is 0 before a quotation exists and prices are only estimates (section 9).
- `notices` kinds: `price-changed`, `stock`, `held` (rows `shop.basket_from` held), `no-longer-available`, `guest-basket`, `expired-hold`. Each has a `variant` where one applies and a short plain text. No Odoo wording is passed through.
- Never in an answer: the token, the session id, the visitor key, Odoo's error text.

## Errors

Shape: `{ "ok": 0, "kind": "...", "error": "...", [ "code": "...", "variant": N, "basket": {...} ] }`. The status comes from the kind by the one map (`lazysite-odoo.pl:271-279`; `lib/Lazysite/Manager/Common.pm:2182-2188`). New kinds are declared in the extension's `refusal_kinds` (`extensions/odoo.pl:380-390`).

| Kind | Status | When |
|---|---|---|
| `csrf` | 403 | no or stale token (`Endpoint.pm:206-218`) |
| `invalid` | 400 | not JSON, unknown `op`, a bad field |
| `too-large` | 413 | body over 64 KB |
| `method` | 405 | not GET or POST |
| `signin-required` | 401 | a session binding with no sign-in (existing kind) |
| `stock` (new) | 409 | `out-of-stock`, `insufficient-stock`, `no-longer-available`; `code` names which; the answer carries `basket` |
| `quantity` (new) | 422 | not a multiple of the unit's rounding |
| `changed` (new) | 409 | `rev` is stale |
| `busy` (new) | 409 | the record's lock was not got in 5 seconds |
| `expired` (new) | 410 | the 7 day hold ended during the call; the answer carries the empty basket |
| `rate` | 429 | a cap (below) |
| `full` (new) | 503 | the site's record cap is reached |
| `unavailable` | 503 | OOM or Odoo not reachable; the answer carries the last copy if there is one, marked `cached: 1, stale: 1` |

## CSRF

- A POST needs the visitor token bound to the visitor cookie, or the session token for a signed-in site account. The kit refuses it before any basket code runs (`Endpoint.pm:221-231`).
- The cookie is SameSite=Strict, so a cross-site POST arrives without it (`Endpoint.pm:330-334`).
- The token is the HMAC of the key (`Visitor.pm:45-53`). A stale token is retried once by the helper (`lazysite-odoo.js:205-225`).
- `GET` needs no token. It returns only what the cookie's holder owns, with `no-store`.

## Rate limit

Two layers.

1. Quotation writes are bindings, so the engine's caps apply: `rate_per_visitor_hour` and `rate_per_hour`, counted when admitted (`starter/lazysite/templates/docs/odoo.md:935-941`; `Odoo.pm:3099-3170`). The write defaults are 20 and 200 (`Binding.pm:247`). A visitor who changes a basket 20 times in an hour would be refused. The basket bindings must set higher figures. Recommended: 240 per visitor and 5000 per binding (question 11).
2. Store-only operations never reach Odoo, so they are not counted by that engine. They get their own caps through `Lazysite::Egress::within_caps`, as the payments start does (`lazysite-pay.pl:279-291`; `lib/Lazysite/Egress.pm:158`). New settings `basket_rate_per_visitor_hour` (default 600) and `basket_rate_per_hour` (default 20000), counted from a small rolling file, and refusing if the count cannot be read (the E-8 rule, `Endpoint.pm:37-41`).
3. A cap on live records, `basket_max_records` (default 50000), refuses a new record with `full`. A key costs nothing to mint (`lazysite-odoo.pl:416`), so the store needs its own ceiling.

## Server-Timing and the 100 ms budget

Phases are declared with `Lazysite::Timing::register_phases` before the stopwatch starts (`lazysite-odoo.pl:100-102`; `lib/Lazysite/Timing.pm:67`). New: `basket` (store read, validate, write) and `copy` (build or serve the copy). The existing `call` phase wraps every OOM call and says `oomd` or `in-process` in its `desc` (`lazysite-odoo.pl:299-308`).

Who sees it: the header is off for anonymous visitors unless the site sets `server_timing: on` or the caller is a verified operator (`Timing.pm:48-53`, `:187-200`). The access log's `tm` field is always written and is where the budget is read from (`lazysite-odoo.pl:236-262`; `Timing.pm:206`).

The 100 ms budget, honestly:

- Pre-contact operations (add, set, remove, read of a `lines` record) touch no Odoo. They are one flock, one small read, one atomic write. The budget is for these and is expected to hold. Measured: nothing yet (no endpoint exists, `SM1514...md:20-23`).
- A read served from the cached copy is the same cost. Expected to hold.
- A change to a quotation is `shop.line`: 7 requests to Odoo (`packs/shop/README.md`, "shop.line"). The 100 ms budget cannot be a claim for that. Recommended (question 7): the budget of 100 ms applies to lazysite's own share, which is every phase except `call`, and `call` is reported on its own, as Stripe's share is in SM1515 R4. A total budget for quotation writes is set after the SM1516 lab run.

# 8. The payment start, changed

Today `lazysite-pay.pl` takes `order` and `access_token` from the request (`:306-310`) and passes `visitor_key` to the binding (`:314-317`). With ruling 332 a guest's token is a secret lazysite holds. The start must not take it from the browser.

Changes (to be built after the store exists):

- The start reads the record by the visitor cookie (`lazysite-pay.pl:314` already reads the key). In `quotation` state with `as: guest` it passes `order` and `token` to `pay.payable` as engine parameters. For `as: account` it passes none and the session binding finds the person's basket, as today.
- It then reads `shop.basket` live (same engine parameters) and refuses `stock` if a line is not `orderable`.
- It compares the version with the page's `version` as now (`:344-350`), and updates the record's `copy` and `version`.
- The attempt keeps the token as now (`Record.pm:137`, `:146-154`). The token goes from the record to the attempt, never through the browser.

Cost: two live Odoo reads at the start (`shop.basket`, `pay.payable`), on a path SM1515 budgets at 250 ms for our share (`SM1515...md`, table). Not measured.

# 9. Prices before a quotation exists

The JSON answer must carry lines and totals before any quotation. Prices are Odoo's, never lazysite's (SM1480 decision 10, `SM1480...md:45`).

What ships:

- `shop.product` returns `price`, `price_subtotal`, `price_total` for a variant at a `quantity`, for a template, as the visitor login (`packs/shop/README.md`, "shop.product"). It is one call per template.
- `shop.availability` returns `name`, `band`, `orderable`, `reason` for up to 200 variants in one call. No price.
- A read-only "price these lines" operation: not found. `shop.basket_from` prices lines only inside a plan, which is a write plan.

Design: pre-contact lines are priced by `shop.product` reads, one per distinct template, batched in one request (at most 10 calls, `lazysite-odoo.pl:786-815`; `$MAX_BATCH`, `:106`), and by one `shop.availability` read for bands. Totals are the sum of the lines' `price_total`. `totals.complete` is 0 and the page says "tax and delivery are confirmed when you give your details". Delivery is never guessed.

Ask of OOM (question 10): a read operation `shop.price_lines` that takes `lines` and returns the lines and totals exactly as the basket would show them, with nothing written. The pack already prices "in memory" through `onchange` (`packs/shop/README.md`, "The price"). Until then the interim above works and costs more round trips.

The read cache (SM1513) will later serve these reads. It is not built (section 12). The first build serves them live.

# 10. The no-script fallback

SM1514 R2: "a visitor without script gets the same actions as an ordinary form post and a page."

What is not available: a form bound to an Odoo binding with a `visitor_param` is refused (`starter/lazysite/templates/docs/odoo.md:664-668`). A page binding refuses one too (`:654-660`). A cached static page cannot carry a per-visitor CSRF token. So the form cannot post to an Odoo binding, and a product page cannot hold a token.

Design: the same endpoint answers a form post and a plain page.

1. `Add` on a product or list page is a link, not a form: `GET /cgi-bin/lazysite-odoo.pl?basket=1&view=confirm&op=add&variant=12&quantity=1&next=/shop/rice`. It mints a visitor key if there is none and changes no basket. It answers a small HTML page: the product's name and band (from `shop.availability`), a `<form method="post">` with a hidden `visitor_token`, hidden `op`, `variant`, `quantity`, `next`, and a button.
2. The form posts `application/x-www-form-urlencoded` to `?basket=1`. The body is read through the kit, as `lazysite-pay.pl` reads a form post (`lazysite-pay.pl:211-220`, `:421-425`). The same code path as the JSON call runs.
3. The answer to a form post is `303 See Other` to `?basket=1&view=page`, or to `next` when it is a same-site path by `Lazysite::Util::sanitise_next` (`lazysite-odoo.pl:1018-1022`, `:1132-1139`). Errors are shown on the page, not as JSON.
4. `GET ?basket=1&view=page` is the basket as plain HTML: the lines, the totals, the notices, and a form per line (change quantity, remove) and a contact form, each with the hidden token.

The view is a small standalone page. It is not in the site's layout. That is a known limit. The follow-up is a per-viewer page source `odoo-basket`, declared like `odoo-identity` (`extensions/odoo.pl:397-402`), which would render the cached copy in the site's own layout and give the forms their token. Whether that source can read the query string is not found: its context holds `docroot`, `cookie` and `host` (`Hooks.pm:66-82`). So v1 does not rely on it (question 8).

The JS and the no-script path call the same functions. A test proves they give the same basket for the same sequence.

# 11. What is lazysite's and what is OOM's

## Lazysite's

- The pre-contact store and its 7 day rule (section 3).
- The move to a quotation: when, what to call, what to keep (section 4).
- The record of order name, token and cached copy, and what invalidates it (section 5).
- The JSON route, its caps, its CSRF check, its refusal kinds, its Server-Timing phases (section 7).
- The no-script views (section 10).
- The payment start's use of the record (section 8).
- The browser helper's `basket` API and in-place update (section 14, step 9).
- Engine parameters for the shop operations (below).
- New settings (below).

Engine parameters. `%ENGINE_PARAMS` lists names the engine, not a request, supplies, for `pay.settle` only (`Binding.pm:99-102`). Extend it with:

```text
shop.line, shop.basket, shop.delivery_methods, shop.delivery, shop.confirm : order access_token
pay.payable                                                                 : order access_token
```

and `%ENGINE_SECRET` (`Binding.pm:112-114`) with `access_token` for each, so the token is redacted from a spent plan (`Odoo.pm:1938`, `_redact_spent_plan`). A binding then cannot map or fix those names (one source per parameter, `Binding.pm:91-93`). The guest and account bindings are different bindings, because the credential differs (connection user against `credential: session`).

New settings, in the extension's `config_schema` (`extensions/odoo.pl:40-170`), with `lazysite check` lines in `Odoo/Check.pm`:

```text
basket_hold_days                 1 to 7, default 7
basket_cache_ceiling             seconds, default 900, 0 = none
basket_rate_per_visitor_hour     default 600
basket_rate_per_hour             default 20000
basket_max_records               default 50000
basket_binding_read              binding id: shop.basket (guest, with order+token)
basket_binding_set               binding id: shop.line (guest)
basket_binding_create            binding id: shop.guest_basket
basket_binding_member_read       binding id: shop.basket (session)
basket_binding_member_set        binding id: shop.line (session)
basket_binding_member_create     binding id: shop.basket_from (session)
basket_binding_price             binding id: shop.product (public)
basket_binding_bands             binding id: shop.availability (public)
basket_binding_payable           the payments setting payments_order_binding (existing)
```

A binding setting that is unset means that operation is off, and the route answers `unavailable` with a named reason. The route runs bindings through `Lazysite::Odoo::call`, the one function that sends (`Odoo.pm:1509`; as `Payments::Oom::_send` does, `Oom.pm:113-128`).

## OOM's

Shipped today (boom working tree):

```text
shop 1.9.0  catalogue categories product availability basket addresses
            delivery_methods orders order
            basket_from line address delivery confirm
            signup password guest_basket
pay  1.2.0  payable choices record settle
core        sale.cancel
```

Evidence: `packs/shop/pack.yaml:1-6`, `packs/shop/lib/Odoo/Pack/Shop/*.pm`, `packs/pay/lib/Odoo/Pack/Pay/*.pm`, `packs/shop/README.md`, `packs/pay/CHANGES:1-12`. (The README's directory block still says "version 1.7.0", `README.md:9`. The pack is 1.9.0.) `shop.confirm` takes `order`, `website`, `invite`, `notify` only (`README.md`, "shop.confirm"). `sale.cancel` is a core operation (`op_name` found in the tree).

Shipped in boom 0.62 (shop pack 1.10.0, pay pack 1.3.0) and used by lazysite (branch `claude/the-shop-uses-boom-0-62`, ruling 372, docs/plans/2026-12-10-the-shop-uses-boom-0-62.md). The four that were planned here:

- `shop.abandoned`: shipped and used. A daily `schedule.conf` entry runs a binding with `credential: service` (`days` 30, `limit` 200); decision 7.
- A paid mode for `shop.confirm`: shipped and used. The payment hand-off confirms a guest's order with `paid`, and an oversold order is confirmed and flagged, never refunded; decision 8.
- The guest-to-customer move, `shop.guest_match`: shipped and used. The basket route's `match` action calls it as the service login after the guest has typed a code mailed to their address and the order is paid; decision 9.
- `pay.link`: shipped and used. The `payments-link` manager action makes a link for a quotation; decision 5.

New asks this plan makes, none on the odoo agent's list. Each is optional for the first build:

- `shop.guest_basket` with email or phone and no address, and a guest address operation that takes the token (question 1).
- `shop.guest_basket` taking a caller-supplied `access_token` (question 6).
- `version` in the `shop.basket` report (question 10).
- A read-only `shop.price_lines` (question 10).

What lazysite will not do: compute a price, a tax, a delivery charge or a stock figure; decide a refusal's wording; or hold a quotation's lines after the quotation exists.

Version floors: the shop pack needs OOM 0.36 (`pack.yaml:3`). `pay.payable`'s secret field needs the 0.54 core (`packs/pay/CHANGES:5`). Lazysite's own vendored OOM is 0.44 (`t/vendor/oom/lib/Odoo/Ops.pm:12`). The unit tests below do not use the pack, for that reason and by instruction.

# 12. Check: does OOM's data cache meet ruling 327's table?

Short answer: no row of the table is met by the data cache. One property of the table, "real time at payment", is met by default, and for a different reason. The shipped pieces are real and useful, but they are not this table.

## What was checked

- n973 (`CHANGELOG.md:97`, commit `b4c8c7ff`): two odoo.conf keys, `odoo_data_cache` (0 or 1) and `odoo_data_cache_max_mb`, passed to OOM in both paths. Unset means OOM's own default (off, 200 MB).
- n988 (`CHANGELOG.md:81`, marked PENDING): three more keys, `odoo_cache_ttl_fields_unstamped`, `odoo_cache_ttl_stamp_denied`, `odoo_cache_stamp_conf`. These are lifetimes for field definitions. They are not data lifetimes.
- A binding's `max_age`: a `fixed: "max_age=60"` value (`starter/lazysite/templates/docs/odoo.md:129-139`; `extensions/odoo.pl:149-156`). Lazysite passes it through. It does not read or default it (`Binding.pm` has no `max_age` entry; found by search).
- OOM's cache: `t/vendor/oom/lib/Odoo/Cache/Data.pm:15-70` (lazysite's vendored copy), `docs/OPS.md:769-782`.
- Boom shop 1.9.0's "worker cache": `packs/shop/CHANGES:1-9`, `packs/shop/README.md`, "What is kept".

## What the data cache is

- Off unless `data_cache = 1`. Even then a read is live unless it names a `max_age`. OOM sets no default (`Data.pm:37-39`).
- `max_age` is a parameter of `core.read`, `core.get` and "any pack operation that declares it and passes it" (`docs/OPS.md:773`). The shop pack and the pay pack do neither. A search of `packs/shop` and `packs/pay` for `max_age`, `data_cache` and `Cache::Data` finds nothing.
- A kept answer is valid while a per-model signal (newest `write_date`, record count) is unchanged. Staleness is bounded by `max_age`.
- It is per login: the key holds url, db, login, model, domain, fields, order, limit, language, pricelist (`Data.pm:52-56`).
- Never cached, whatever `max_age` says: `stock.quant`, `stock.move`, `stock.move.line`, `stock.picking`, `sale.order`; the quantity fields of products; `sale.order.line` state and invoice fields (`Data.pm:87-101`; `docs/OPS.md:778`).

## What the shop worker cache is

Shop 1.9.0 keeps a few rows of the shop's settings in the worker's memory for 60 seconds: the website row (name, warehouse, pricelist, sales team), a pricelist's name and currency, a currency, a tax's `price_include`. Memory only. Per worker. Keyed by server and service login. "A product's price, its stock and its publishing are never kept" (`packs/shop/README.md`, "What is kept"). The 60 seconds is a constant, `$Odoo::Pack::Shop::Common::KEEP`, and "a pack has no config of its own". It is not site-configurable.

## Row by row

| Ruling 327 row | Met? | Evidence |
|---|---|---|
| Product data, 60 min | Not met | The shop operations do not pass `max_age`, so `shop.catalogue` and `shop.product` are always live (`packs/shop/README.md`, "Reads": "All reads answer live 1"). A `core.read` binding of `product.template` with `fixed: max_age=3600` and `odoo_data_cache=1` can be cached for that time, with a signal check. That is a different read: it lacks the shop's published and saleable filter, the band and the price. No 60 minute default exists in OOM (`Data.pm:37-39`) or in lazysite. |
| Price, 10 min | Not met | A shop price is Odoo's `onchange` of a new order, asked on every call: "The price itself is asked of Odoo on every call" (`packs/shop/README.md`, "What is kept"). `core.read` with a `pricelist` can cache a raw price per login and pricelist (`docs/OPS.md:778`), but it does not give tax, fiscal position or quantity breaks, which the shop price does. |
| Stock status, 5 min | Not met, and the data cache forbids it | Stock models and quantity fields are never cached (`Data.pm:87-101`). Bands read `free_qty` "for each question and never kept" (`packs/shop/README.md`, "What Odoo is asked"). A 5 minute status would need a cache above the band. None exists in OOM or lazysite (a search of `Odoo.pm` and `odoo.pl` finds only the data-cache keys and the extension-list cache `lib/Lazysite/Manager/Extensions.pm:265-320`). |
| Price and stock at payment, real time | Met by default, in part | `pay.payable` "caches nothing" (`packs/pay/README.md`, "Reads"). `sale.order` is on the never-cache list. `lazysite-pay.pl:316` reads `pay.payable` on every start. Stock at the start is not read: `lazysite-pay.pl:296-350` has no stock call. SM1513 R3 is therefore half built. |
| Order cached until altered | Not met, and cannot be | `sale.order` and its state fields are never cached (`Data.pm:92`, `:100`). The cached copy of ruling 332 is lazysite's own and is this plan (section 5). Not built. |
| Every time site-configurable | Partly | Site-configurable: on or off, a size cap, and `max_age` per binding (`extensions/odoo.pl:149-160`; `starter/lazysite/templates/docs/odoo.md:129-153`). Not present: named defaults per class (product, price, stock, order), a site table of them, a manager cache page, or invalidation by category. No purge action was found. The only purge code found is for plan blobs (`Odoo.pm:1900-1913`). The data cache directory can be deleted by hand (`docs/OPS.md:777`). |

## What is met

- The plumbing for a site to opt into OOM's data cache, safely per login: n973 (`b4c8c7ff`), tests `t/tools/910-...t`. n988 is pending.
- A 60 second cache of shop settings rows, in the pack.
- Real-time reads of the quotation, its price and its amount at payment start.

## What is not met

- Any of product 60 min, price 10 min, stock status 5 min, order until altered, as ruling 327 states them.
- Site-configurable class defaults and the manager cache page with invalidation by category.
- SM1513 R2 (a worker cache fed by the daemon) and R5 (the four statuses): not built.

What would meet it, as asks and not designs here: the shop operations accepting `max_age` for catalogue and product data; a cache of the band answer above the never-cached stock fields; a lazysite class table and cache page; and this plan's copy for the order row. SM1513 owns them. This plan serves its reads live until they exist.

# 13. Test plan

Rule: unit tests with stand-ins. No test touches a real Odoo, a network or a database (as the brief says, and `SM1480...md:63-65`). The vendored OOM is 0.44 and the shop pack is not in it, so the pack is not used.

## Stand-in

A new `t/lib/FakeOomShop.pm`, in the style of `t/lib/FakeOomPay.pm`. It installs a code reference at a new seam, `$Lazysite::Odoo::Basket::CALLER`, called as `( $role, \%input, \%engine, \%ctx )` like `$Lazysite::Payments::Oom::CALLER` (`Oom.pm:38-41`). It answers in the shape `Lazysite::Odoo::call` answers, and follows the pack README's rules:

- `shop.guest_basket`: requires name, email, street, city, zip, country, at least one line; answers `order`, `name`, `access_token` once; a repeat with the same `Idempotency-Key` answers the same order and no token.
- `shop.line`: sets a quantity; `0` removes; refuses `no-longer-available`, `out-of-stock`, `insufficient-stock`, `quantity`; with an `access_token` it must match the order or it refuses `not-yours`.
- `shop.basket`: lines with `band`, `orderable`, `reason`, totals.
- `shop.basket_from`: raises or adds; holds rows with reasons.
- `pay.payable`: as `FakeOomPay` (the version is a hash of amounts and lines, so a change moves it).
- Knobs: lose an answer after the write (the hazard in section 4), fail the transport, change the order behind lazysite's back (staff edit), cancel it.

## Cases

Store (`t/unit/odoo/`, new numbers):

1. Create, add, set, remove, read; line caps (50); quantity text; bad variant.
2. A record is mode 0600 in a 0700 directory; the token never appears in a log line, a call record, an audit line or an answer (a scan of each, as the payments tests do).
3. Expiry at read: a `lines` record read at `created + 7 days + 1 second` is absent and its file is gone. A `quotation` record is not expired by that rule. `basket_hold_days` above 7 is refused by `lazysite check`.
4. Absolute clock: adding a line on day 6 does not move `expires`.
5. Prune: the stamp rule, the non-blocking flock, the bound of 500, a corrupt file left alone and counted (as `Record::prune`, `Record.pm:638-675`).
6. Two processes (fork) add to one record under the lock; no lost update; the lock wait gives `busy`.
7. `rev`: a stale `rev` gives `changed` and the current basket.

Move:

8. Guest contact: record to `creating` before the call; `access_token` caught from the answer and stored; contact wiped; `by-order` pointer written; the answer has no token.
9. Each refusal returns the record to `lines` with the contact kept.
10. The lost-answer hazard: Odoo applied, the store write failed, the retry answers no token; the failure is logged by name and the record is recoverable by a fresh contact.
11. Member: first add makes the quotation through the session binding; sign-in after held lines runs `basket_from` once; held rows become `held` notices once; a second call does not repeat them.
12. A guest who signs in keeps the guest quotation and gets the `guest-basket` notice.

Copy and invalidation (one case per event in section 5, 1 to 8):

13. A write drops the copy; a read rebuilds it from `shop.basket` and `pay.payable`.
14. A staff edit behind lazysite's back is not seen before the ceiling and is seen after it.
15. A `paid` payment event for the order moves the record to `ended` through `by-order`.
16. `changed` at the payment start replaces the copy and returns the version.
17. Sign-out drops an account copy.

Route:

18. `GET` mints the key and returns the token; a second `GET` with the cookie mints none.
19. `POST` without the token is `403 csrf` and no basket code ran (a probe in the stand-in).
20. Each error kind and its status from section 7's table.
21. Caps: per visitor, per site, record cap; a count that cannot be read refuses.
22. The access log line carries `tm` with the new phases; the header is absent for an anonymous visitor and present with `server_timing: on`.
23. A form post and a JSON post of the same sequence give the same record and the same basket. A form post answers `303`; `next` that is not same-site is replaced by the default.
24. Payment start: order and token come from the record and not the request (a request carrying its own `order` and `access_token` is ignored for a guest); a `stock` refusal; a `changed` refusal; the attempt keeps the token (`Record.pm:137`).

Lint and gates:

25. t/lint/272: the new modules have only constant file-scope state. t/lint/351: the route reads its body through the kit and is guarded first. t/lint/675: file-scope state set before `main()`.
26. A JS harness test for the in-place update in the style of `t/lib/odoo-file-harness.js`: the count and the lines change from the answer, with no reload; the script falls back to the form when `fetch` is absent.
27. The `lazysite check` lines for the new settings.

Not run here, by instruction: any of the above. The lab run for the 100 ms and the failure cases is SM1516 (`SM1516...md:89-91`), on the HPS lab, never on the shared dev host.

# 14. Build order

Each step is one commit by the lazysite developer agent under the project's release contract. Each step passes its own tests alone. Steps 1 to 5 need no route and no OOM change.

1. The store: `Lazysite::Odoo::Basket::Store` (record shape, flock, atomic write, read-time expiry, the `now` seam) and cases 1 to 4, 6. First check the store lint classification.
2. The prune: stamp, flock, double fork, bounded pass. Case 5.
3. The lines model: add, set, remove, caps, validation, answer shaping, notices. Cases 1, 7.
4. Engine parameters for the shop operations and `pay.payable` in `Binding.pm`, with the secret redaction. Binding unit tests.
5. The stand-in `FakeOomShop` and the `CALLER` seam, then the move: guest create, member create, write-ahead, token capture. Cases 8 to 12.
6. The cached copy, the `by-order` pointer and the invalidation events. Cases 13 to 17, with a hook in the payments event path.
7. The route `?basket=1` in `lazysite-odoo.pl`: GET and POST, kit guard, caps, refusal kinds in `odoo.pl`, phases, settings and `check` lines. Cases 18 to 22, 25, 27.
8. The payment start reads the record, reads stock live and keeps the version. Case 24. This edits `lazysite-pay.pl:296-350`.
9. The browser helper: `LazysiteOdoo.basket` (read, add, set, remove, contact) and `data-ls-basket` regions that update in place, and the call on `lazysite-odoo:signed-in`. Case 26.
10. The no-script path: the confirm view, the form post, the `303`, the plain page. Case 23.
11. The guide: a basket section in `starter/lazysite/templates/docs/odoo.md`, and the CHANGELOG entry. Status notes of SM1480, SM1513, SM1514.

Then, owned elsewhere: the SM1516 lab run; SM1513's read cache; the page source `odoo-basket`.

The order is chosen so that the 7 day rule is proven before any route can create a record, and so that no step needs OOM to change. If OOM ships the asks in section 11, steps 5 and 7 change small and nothing else does.

Dependencies outside lazysite: Odoo's `shop.abandoned` (SM1480 decision 7). Until it ships, abandoned quotations stay in Odoo. That is not new, and is not in this plan's scope. Name it in the guide.

# 15. Rulings (ruling 371, 10 December 2026)

The owner accepted all 14 recommendations on 10 December 2026. That is ruling 371. Each question below is ruled, and its recommended answer is the decision the build follows.

1. The trigger.
   Ruled (ruling 371, 10 December 2026): the checkout contact form (name, email, address, optional phone) is the trigger for now. An email or phone alone is held in the record with the lines. OOM is asked for the relaxed operation and the token-taking address operation, and the trigger moves to the ruling's words when they ship.

2. How long a `quotation` record lives without activity.
   Ruled (ruling 371, 10 December 2026): 30 days idle, the cookie's own life and SM1480 decision 7's figure.

3. A ceiling on the cached copy's age.
   Ruled (ruling 371, 10 December 2026): yes. `basket_cache_ceiling`, default 900 seconds, 0 for none. The live read at payment is the real guard (R3).

4. The 7 days, absolute or sliding.
   Ruled (ruling 371, 10 December 2026): absolute, from the first line. Touching the basket does not extend it.

5. A guest who signs in after giving a contact.
   Ruled (ruling 371, 10 December 2026): no merge. The guest quotation stays under its token, the page is told, the visitor chooses. Revisit when OOM ships the guest-to-customer move.

6. A lost answer loses the guest token.
   Ruled (ruling 371, 10 December 2026): OOM is asked for a caller-supplied `access_token` on `shop.guest_basket`. Until then the failure is logged by name and the visitor starts again.

7. The 100 ms budget.
   Ruled (ruling 371, 10 December 2026): it covers lazysite's own share (every phase except `call`). `call` is reported on its own. A total for quotation writes is set after the SM1516 run, because `shop.line` is 7 Odoo requests.

8. The no-script page.
   Ruled (ruling 371, 10 December 2026): v1 is a plain standalone page from the endpoint. A layout-styled page source `odoo-basket` follows once it is shown to receive what it needs.

9. A no-script first visit has no cookie.
   Ruled (ruling 371, 10 December 2026): `Add` is a link to a confirm view that mints the key and shows a form with the token. A state-changing GET is never used.

10. Where pre-contact prices and the version come from.
    Ruled (ruling 371, 10 December 2026): interim, `shop.product` reads batched, plus `pay.payable` for the version. OOM is asked for `shop.price_lines` and a `version` in `shop.basket`.

11. Rate defaults.
    Ruled (ruling 371, 10 December 2026): 240 per visitor and 5000 per binding on the basket bindings, and the store caps in section 7.

12. Personal data at rest before a quotation exists.
    Ruled (ruling 371, 10 December 2026): a contact is held only while a create is in flight or has failed, wiped on success, mode 0600, no extra encryption (as the order token in the attempt, `Record.pm:19-25`). The privacy page of the guide says so.

13. After payment.
    Ruled (ruling 371, 10 December 2026): a paid record goes to `ended`. `order` is kept for the return page for 24 hours, then pruned. The next add starts a fresh cycle with a new quotation.

14. The settings' home.
    Ruled (ruling 371, 10 December 2026): the basket settings are in the Odoo extension's `odoo.conf`, not in the payments extension. The basket works without payments, and the payments start only reads the record.

# 16. Risks, plainly

- Everything past the store and the move depends on three OOM asks that are not shipped. The plan works with none of them, at the cost of a stricter trigger (question 1), a lossy retry (question 6) and more reads (question 10).
- The 100 ms budget is a claim about code that does not exist. No figure is measured. The lab run decides.
- A first build serves catalogue reads live. Until SM1513's cache exists, a busy shop pays for each page. That is SM1513's work, not this plan's.
- Staff edits in Odoo are not signalled. The ceiling bounds them. The payment start catches them.
- The store grows by one file a visitor who adds a line. The caps and the 7 day rule bound it. They are the controls that must be tested first.
