---
title: "The shop read cache"
subtitle: "SM1513: what ruling 327's table asks, what OOM's cache and the basket's copy already give, and a design that fills the rest in the Odoo extension"
brand: plain
---

# Purpose and scope

This is a design plan. It changes no code and runs no test. It answers the queue item SM1513 (the short-lived read cache), whose table the release manager ruled on 30 November 2026 (ruling 327).

It holds:

- a check of ruling 327's table, row by row, against OOM's cache and against lazysite today (section 3);
- the reads the shop makes and which of them the cache serves (section 2);
- a design that fills the gaps (section 4), what it shares with the basket's cached copy (section 5), build steps with test names (sections 6 and 7), what lazysite will not do (section 8) and questions for the owner (section 10).

# How to read the references

- Lazysite paths are in the worktree `tmp/wt-1513`, branch `claude/sm1513-a-plan-for-the-shop-read-cache`, taken from `main` at commit `3778d7c95`. Line numbers are from that tree. The basket's code is on that `main` (the SM1513 status note still says "built on claude/the-basket-before-and-after-a-contact (unreleased)"; that branch is merged).
- OOM paths are the working tree of `/srv/projects/odoo/boom` (package 0.62, `bba99bd`), read only.
- "Not found" means I searched and the thing is not there. "Unconfirmed" means I could not check it and say so.
- Names of settings, files and functions that do not exist yet are proposals and are marked new.
- No figure here is measured. Every time in section 4 is ruling 327's, or an existing figure of the code with its place named, or it is marked as a proposal for the owner.

# 1. What the filings and rulings say

SM1513 (`docs/feature-requests/SM1513-shop-reads-a-short-lived-read-cache-and-price-and-stock-live-at-payment.md`)
: R2 asks a read cache for catalogue data filled through oomd, a scheduler job that refreshes it and a purge. R3 reads price and stock live at the start of payment and shows a change before the customer pays (`:56-59`). R5 asks for a band, not a count (`:66-67`). Its status note says the table is ruled and the cache "not built" (`:11`).

Ruling 327 (`SM1513...md:88-102`; the same table in `docs/plans/2026-11-30-the-path-to-0.18-stable.md:36-54`)
: Product data 60 minutes. Price on a list or product page 10 minutes. Stock status 5 minutes, one of four statuses (available, low stock, not available, discontinued), "a status, never a count". Price and stock at payment start in real time. An order (the basket's quotation) cached until altered; an alteration invalidates it. Every time is a default the site can change in its own configuration. The manager's cache page invalidates by category (product data, prices, stock, orders) and all at once.

Ruling 332 (`SM1513...md:104-111`)
: The basket row is replaced by the quotation and its cached copy, which is the "order" row of ruling 327.

Where the cache lives (`2026-11-30-the-path-to-0.18-stable.md:47-49`)
: "in the worker first, so there is no extra hop ... Moving the cache into oomd ... is a later change". That sentence is in the path plan, not in the ruled table. Section 4.1 shows why a worker's memory cannot hold it on the shop's serving paths.

Ruling 370
: Core gains at most a generic hook; the rest is an app or an extension (as applied in `SM1568...md:34` and `SM1546...md:40`; ruling 370's own text is not in the tree I read, only its use). The read cache is an extension feature (section 4.1).

Ruling 371 (`docs/plans/2026-12-10-the-basket-before-and-after-a-contact.md` section 15)
: The basket's copy has a ceiling, `basket_cache_ceiling`, default 900 seconds. The live read at payment is the guard.

# 2. The reads the shop makes

What the shop reads from Odoo, which operation reads it, and whether the read cache may serve it. "Class" is the row of ruling 327.

| Read | Operation (OOM) | Where lazysite makes it today | Class | Cache may serve it? |
|---|---|---|---|---|
| A list of products: name, description, price, ribbon, band, categories | `shop.catalogue` (`packs/shop/README.md:114-118`) | A page binding `odoo:ID`, or the endpoint's `?binding=ID` (`starter/lazysite/templates/docs/odoo.md:654-663`) | product, price and stock in one answer | Yes, for the shortest class it holds (4.4) |
| The categories | `shop.categories` (`README.md:120`) | the same | product | Yes, 60 minutes |
| One product with its variants, bands, alternatives | `shop.product` (`README.md:136-141`) | the same | product, price, stock in one answer | Yes, for the shortest class it holds |
| The band of up to 200 variants | `shop.availability` (`README.md:143-145`) | `Route.pm:149` (a held line's band) | stock | Yes, 5 minutes, as a status |
| A held line's price at its quantity | `shop.product` | `extensions/odoo/lib/Lazysite/Odoo/Basket/Route.pm:142-147`, role `price` | price | Yes, 10 minutes (an estimate, `totals.complete` is 0) |
| The basket's quotation, its lines and bands | `shop.basket` | `Copy.pm:60`, `Pay.pm:49` | order | The copy is the basket's (Copy.pm); never the read cache |
| The quotation's version | `pay.payable` | `Copy.pm:62`, `lazysite-pay.pl` | order, and payment | Never the read cache |
| Add, change, remove a line | `shop.line` | `Copy.pm:228`, `Move.pm:215` | a write; Odoo checks stock itself (`README.md:176`) | Never |
| Price and stock at payment start | `pay.payable` and `shop.basket` read live | `lazysite-pay.pl:335-392`, `Basket/Pay.pm:42-57` | payment start | Never (ruling 327 row 4) |
| The order write after payment | the payments hand-off (SM1158 S6, not built) | not built | write | Never |

Three facts shape the design.

1. One OOM answer mixes classes. `shop.catalogue` rows carry `description`, `price`, `price_total`, `band`, `orderable` and `categories` together (`README.md:118`). `shop.product` variants carry `price`, `band` and `free_qty` (a count) together (`README.md:139`). Ruling 327 gives these different lifetimes, and OOM answers them in one read. Section 4.4 settles how.
2. A price is read for a quantity. `shop.product` takes `quantity` (`README.md:136`), and the basket's held-line read passes the line's quantity (`Route.pm:142`). The quantity is part of the key.
3. The basket's quotation is read for one visitor with that visitor's order and access token (`Copy.pm:59`). It is never one visitor's data served to another, and the read cache never holds it. The copy (`Copy.pm`) is the order row and is already built.

# 3. Ruling 327's table, row by row

## What was checked

- OOM's data cache, `t/vendor/oom/lib/Odoo/Cache/Data.pm` (whole file, 390 lines), `docs/OPS.md:769-782` ("Data cache"), its spec `docs/specs/cache-2.md:15-35`, and every user of `max_age` in `lib` and `packs`.
- The shop pack's own cache: `packs/shop/lib/Odoo/Pack/Shop/Common.pm:67` (`our $KEEP = 60`, lines 88-98) and `packs/shop/README.md:95-104`.
- Lazysite's hold on both: `extensions/odoo.pl:149-160` (the two settings), `Odoo.pm:1273-1300` (`data_cache_dir`, `_data_cache_conf`), `starter/lazysite/templates/docs/odoo.md:129-145` (the guide), and the basket's copy, `extensions/odoo/lib/Lazysite/Odoo/Basket/Copy.pm`.

## What OOM's cache is (facts the table depends on)

- Off unless the config says `data_cache = 1` (`t/vendor/oom/lib/Odoo/Ops/Config.pm:78`, `:278`). A read is live unless it names `max_age`; OOM sets no default (`Data.pm:37-39`, `:255`).
- `max_age` is a parameter of `core.read` and `core.get` (`t/vendor/oom/lib/Odoo/Ops/Core/Read.pm:74`, `Get.pm:55`) and of a pack operation that declares it and passes it (`t/vendor/oom/lib/Odoo/Ops/Pack.pm:102-103`). A search of `packs/` for `max_age`, `data_cache` and `Cache::Data` finds nothing: no shop or pay operation opts in. I repeated the search of the basket plan (section 12) and the result is the same, on package 0.62.
- Per model signal: the newest `write_date` and the record count, archived records counted, read by one `read_group` and kept in a file for `max_age` seconds. An answer is served only while the signal it was filled under is the signal now (`Data.pm:209-235`, `:268-278`). So OOM's cache has a real answer to "Odoo changed", bounded by `max_age`. The spec rules "No push" (`cache-2.md`, rulings), so a change is seen when the signal file is next read.
- Per login: the key holds url, db, login, model, domain, fields, order, limit, language, pricelist, archived flag and context (`Data.pm:52-56`, `:258-264`). Files 0600 in a directory 0700 (`Data.pm:187-207`). Size cap `max_mb`, default 200, oldest first, swept at most every 10 seconds (`Data.pm:158`, `:301-330`).
- Never cached, whatever `max_age` says: `stock.quant`, `stock.move`, `stock.move.line`, `stock.picking`, `sale.order`; the quantity fields of products; `sale.order.line` state and invoice fields (`Data.pm:87-101`).
- Every answer says `cached`, `age`, `checked` (`Data.pm:339-345`).
- The shop pack's own cache: a few rows of the shop's settings (website, warehouse, pricelist, currency, tax flag), in the worker's memory, for 60 seconds, a constant (`Common.pm:67`, `README.md:97`). "A product's price, its stock and its publishing are never kept" (`README.md:102`).

## The table

| Ruling 327 row | What it requires | What OOM's cache does | What lazysite has today | The gap |
|---|---|---|---|---|
| Product data (name, description, images, category): 60 minutes | A read-through cache, default 60 minutes, site-configurable | Can hold a `core.read` of `product.template` for a named `max_age` with a signal check, when the site sets `odoo_data_cache = 1` and the binding says `fixed: "max_age=3600"`. The shop operations (`shop.catalogue`, `shop.product`, `shop.categories`) do not pass `max_age`, so they are live. No 60 minute default exists | `odoo_data_cache` and `_max_mb` are passed to OOM, and a binding's `max_age` is passed through (`extensions/odoo.pl:149-160`, `Odoo.pm:1273-1300`). No default is read or set: `Binding.pm` has no `max_age` entry. No class, no default of 60 minutes, no site table | Not met. Either OOM's shop operations accept `max_age` (an OOM change), or lazysite caches above the call. The core read lacks the shop's published filter, price and band, so a `core.read` binding is a different read |
| Price on a list or product page: 10 minutes | Cached, default 10 minutes, site-configurable | `core.read` with `pricelist` can hold a raw price per login and pricelist (`OPS.md:778`). A shop price is Odoo's `onchange` of a new order, "asked of Odoo on every call" (`README.md:102`), carries tax, fiscal position and quantity | Nothing | Not met. The price a shop shows is not a field OOM's cache can hold. Above-the-call caching is the only way |
| Stock status: 5 minutes, one of four statuses, never a count | Cached, default 5 minutes, shown as a status | Forbids it: stock models and quantity fields are never cached (`Data.pm:87-101`). The band is read from `free_qty` "for each question and never kept" (`README.md:80`). The answer also carries a count (`free_qty`, `low_level`, `good_level`: `README.md:139`, `:145`), and OOM's four bands are `none`, `low`, `available`, `good` (`README.md:81`), not ruling 327's four statuses | Nothing. `Route.pm:149` reads the band live for each held-line view | Not met, and cannot be below the call. A cache above the band answer is needed, with the counts removed and the bands mapped to the four statuses (4.5) |
| Price and stock at payment start: real time | Never cached; read live and compared with the basket; a change is shown before payment | Met by default: `pay.payable` "caches nothing" (`packs/pay/README.md:32`), and `sale.order` is on the never list | Met, and now built. `Basket/Pay.pm:42-57` reads `shop.basket` live, refuses `stock` with the lines that fell short; `lazysite-pay.pl:335-392` calls it and refuses by name (`:380-381`), then settles the version (`:392`). The basket plan's section 12 said stock was not read at payment start; that was true on `ec9ab1880` and is no longer. The check is skipped when a site names no basket read binding (`Pay.pm:48`) | Met, with one condition. A site that names no `basket_binding_read` skips the stock check (`Pay.pm:41`, `:48`). Section 4.8 keeps the read cache out of this path and lets `lazysite check` say it |
| An order (the basket's quotation): cached until altered; an alteration invalidates it | A copy, dropped on any change | `sale.order` and its state fields are never cached (`Data.pm:92`, `:100`). Not possible there | Met by lazysite's own code. `Copy.pm` holds the copy in the visitor's record and drops it on a write, a refusal that ends the basket, the payment start, a payment event, sign-out and its age (`Copy.pm:3-26`, `:138-199`, `:203-232`). `basket_cache_ceiling` (default 900 seconds, 0 for none) bounds it (`extensions/odoo.pl:209`, `Copy.pm:35-37`, `:49-50`) | Met, with one difference from the table: the ruling says "until altered" and the build adds a ceiling (ruling 371 question 3). Not yet invalidated by category from a cache page (below) |
| Every time is a site-configurable default | Named defaults per class, in the site's config | On or off, a size cap, `max_age` per read | On or off, a size cap and a binding's `max_age`. The basket's ceiling is the one class-like time | Not met. No named default per class and no site table of them |
| The manager's cache page invalidates by category, and all at once | A page with product data, prices, stock, orders and all | No purge. The directory is deleted by hand (`OPS.md:777`) | No purge of OOM's files, no category. The only purge code found is for plan blobs (`Odoo.pm:1900-1913`). The core Cache page regenerates registries and clears the render cache (`SM1525...md:80`); whether it can host an extension's section is unconfirmed | Not met. Section 4.7 |

## Verdict on the queue's note

The note says OOM's cache meets none of ruling 327's table. Confirmed for the five rows as the ruling states them: no row is met by OOM's data cache. Two corrections of detail:

1. Row 4 (real time at payment) is met, but not by the cache. It is met because OOM caches nothing on that path, and lazysite now reads stock live there as well (`Basket/Pay.pm`, `lazysite-pay.pl:377-392`). The basket plan's "half built" is out of date.
2. Row 5 (the order) is met by lazysite's own copy, which the note does not count. OOM's cache cannot hold an order and says so (`Data.pm:92`).

What OOM's cache does give, and the design below keeps and does not rebuild: a signal that answers "Odoo changed" per model; files per login in a 0700 directory; a size cap with oldest-first removal; a never-cached list that is a floor for any lazysite cache (stock and order state are never stored by a cache that reads them from OOM's models); and an answer that says whether it was cached.

# 4. The design

## 4.1 Where it lives

An extension feature, in the Odoo extension's payload lib (ruling 370; the Odoo extension's modules already live there, `extensions/odoo/lib/Lazysite/Odoo/`). Core changes nothing.

- New: `extensions/odoo/lib/Lazysite/Odoo/ReadCache.pm` (lookup, fill, project, purge), `ReadCache/Store.pm` (files, generations, sweep) and `ReadCache/Class.pm` (the classes, their defaults and the status table).
- The one hook is inside `Lazysite::Odoo::call` (`Odoo.pm:1509`), after the binding's parameters are assembled (`Odoo.pm` `Binding::assemble`, in `call`) and before the caps are taken (`_take_cap`, `Odoo.pm:3126`, called from `call`). So the gate, the mode, the connection, the binding check and the parameter check have all run when the cache is asked. A hit is not counted against `rate_per_hour`; a miss is counted when it reaches Odoo, as today. (Unconfirmed: that a hit placed before `_take_cap` leaves no cap state behind. Step 3 proves it.)
- Why `call`, and not the page source or the endpoint: `call` is "the one function that sends" (`Odoo.pm:1504-1508`). A page binding (`Hooks.pm:source_binding`), the endpoint (`lazysite-odoo.pl:636`, `:865`), a form and the schedule all pass it. One place serves every caller and no caller can skip it.
- Why a file tier and no memory tier. The Odoo endpoint is warm-forked: the parent holds code only, every request runs in a fresh child that exits (`lib/Lazysite/WarmFork.pm:11-32`), and lint 272 forbids state in the parent. A CGI run is a fresh process too. So a worker's memory holds nothing between two requests on the endpoint, and the path plan's "in the worker first" cannot hold there. A pooled page worker does persist (SM1499), but a page render is itself cached by the processor (the page's `ttl:`), so the saving of a memory tier over a file read is small and unmeasured. A memory tier in oomd is OOM's code, and the OOM cache's ruling is files (`cache-2.md`). v1 is files. Whether a memory tier ever pays is for SM1516 to say (question 4).
- Storage: `lazysite/odoo/readcache/`, mode 0700, files 0600, written with `Lazysite::Util::write_private_atomic` (`lib/Lazysite/Util.pm:397`, used by the basket store, `Store.pm:337`). It is the extension's own store beside `lazysite/odoo/cache` (OOM's) and `lazysite/odoo/basket` (the basket's). Lint 121 (the store rule) is held by the unit test as the basket's is (`Store.pm:36-39`).

## 4.2 What may be cached: the class

A binding is cached only if its definition names a class. New binding field `cache`, a comma list of `product`, `price`, `stock` (`extensions/odoo/lib/Lazysite/Odoo/Binding.pm`, parsed with the binding; a new field is a change of that file and of `Hooks.pm:handler_parse`). A binding with no `cache` is live, exactly as today. So nothing is cached until an operator, who holds `manage_odoo`, marks a binding.

A binding is refused a class at save if any of these holds (the same rules that make a page binding public, `Hooks.pm:44-60`):

- it writes (`writes_of`), or applies a plan;
- it has a `visitor_param`, `secrets`, an `address_param`, or `credential: session`;
- its operation is on a list the cache keeps as data: the OOM never-cached floor (stock models and `sale.order`) when the binding is a `core.read` or `core.get` of them. The shop's own operations are allowed to carry `stock` only through the projection in 4.5.

Why these. A class means "what one visitor may see, every visitor may see". A read as the connection user with no visitor input is that. A read for one person is not.

Ruling 327 times are defaults the site changes (settings, 4.6).

## 4.3 The key

```text
sha256_hex( "odoo-readcache|1" | binding id | binding digest | operation
          | canonical JSON of the assembled parameters
          | connection digest | class list )
```

- `binding digest`: a hash of the saved binding record, so editing a binding invalidates what it filled.
- `assembled parameters`: what `Binding::assemble` returns, with the keys sorted. It holds the fixed values, the page number, the category, the quantity of a priced line, and nothing the visitor does not choose through the binding. It never holds the visitor key, a session id, an address or a header, because a classed binding refuses those (4.2).
- `connection digest`: a hash of the Odoo url, database and login, as OOM keys its own files (`Data.pm:52-56`), so a second connection never reads a first connection's entry.
- The key does not hold the host. A binding that is domain-scoped (E-Q1, `Hooks.pm:60`) is checked by the gate before the cache is asked, so a hit never crosses domains.
- The key never holds free text. An entry is stored only when every parameter that came from the request has a bounded shape (an integer, or `[A-Za-z0-9_-]{1,32}`). A search string, or any value outside that shape, makes the read live and is counted `skip`. Reason: a visitor chooses the request's parameters, and a key space a visitor can widen at will is a way to fill the disk or to evict the catalogue (4.9).

The file name is the key; the directory is split by its first two characters.

## 4.4 Lifetime, and the mixed answer

Entry shape:

```json
{ "v": 1, "key": "<64 hex>", "classes": ["price","stock"], "at": 1796900000,
  "gen": { "price": 3, "stock": 0 }, "report": { ... } }
```

Rules:

- The lifetime of a class is a setting with ruling 327's default: product 3600, price 600, stock 300 seconds (4.6). A setting of 0 turns that class off: a binding that names it is live.
- An entry is served while `now - at` is below the shortest lifetime of the classes it names, and while its generation equals the class's generation now (4.7).
- A mixed answer lives as long as its shortest class. `shop.catalogue` carries product data, price and band in one answer, so a list page that shows a band is cached for the stock lifetime, 300 seconds, though its product data would allow 3600. This is never staler than the ruling allows. It is more Odoo reads than the ruling's best case, which splits the answer. Splitting needs one read per class (the categories and the descriptions in one operation, the band in `shop.availability`) and is the page author's choice of bindings: a page that wants 60 minutes of product data reads `shop.categories` or a product-only binding for it. Question 1.
- No entry is served past its lifetime, except by the single rule in 4.5 (the refill lock).
- Ceiling. The entry's lifetime is also its ceiling: there is no "until altered" for a catalogue read. A site that sets a class to a long time chooses a long ceiling.
- A scheduled refresh. A schedule entry that runs a classed binding (`mode: scheduled`, `Odoo.pm:1560`) reads live and stores the answer under the same key a page's read would use, when its parameters are the same. That is the filing's "scheduler refresh" with no new job type. A hit is never served to a scheduled run (a refresh is live). Proposal, question 5.

## 4.5 Stock is a status, and the counts never reach the cache

A classed `stock` answer is projected before it is stored and before it is returned, on a hit and on a miss alike, so a page never sees a count on one and no count on the other.

- Removed: `free_qty`, `low_level`, `good_level`, and the `levels` of a row (names from `README.md:139`, `:145`; the exact set is confirmed by step 4 against OOM's fake).
- Added: `status`, one of `available`, `low`, `not-available`, `discontinued`.
- The map (a proposal, held in one place, `ReadCache/Class.pm`): band `none` to `not-available`; band `low` to `low`; band `available` and `good` to `available`; a row with `orderable` 0 and reason `no-longer-available` to `discontinued`; a row with `orderable` 0 and reason `out-of-stock` to `not-available`. Ruling 327 names the four statuses and not their source in OOM's answer (`README.md:81`, `:258`), so the map is a decision to confirm (question 6).
- A status is never an offer. A page that shows "available" from a 5 minute entry may be wrong in either direction, and what happens next never depends on it (4.8).

## 4.6 How a site turns it off, and the settings

All in the extension's `config_schema` (`extensions/odoo.pl:40-170` and `:209-221`), with `lazysite check` lines in `Odoo/Check.pm` (beside `:163`), as the basket's settings are. Names are new.

```text
readcache               0 or 1, default 1; 0 turns the whole read cache off, every read is live
readcache_ttl_product   seconds, default 3600   (0 = product class off)
readcache_ttl_price     seconds, default 600    (0 = price class off)
readcache_ttl_stock     seconds, default 300    (0 = stock class off)
readcache_max_mb        most megabytes held (4.9)
readcache_max_entries   most entries held (4.9)
```

Ways off, from the broadest: `readcache = 0`; a class's time 0; no `cache` field on the binding (the state of every binding today). `lazysite check` says which classes are on, which bindings name one, and the directory's mode, and FAILs a bad value naming its key and its line (as n988 did, `CHANGELOG.md:81`).

The default of `readcache` is 1 because the cache is inert until a binding names a class (4.2). Nothing a site runs today changes on upgrade. Question 7 asks whether the owner wants the opposite.

## 4.7 Invalidation

Four ways an entry stops being served.

1. Its age (4.4).
2. Its generation. Each class has a generation number in a small file `readcache/gen/<class>` (a count, mode 0600). An entry records the generations of its classes when it is filled; it is served only while they are equal to the files now. A purge of a class adds 1 to the file with an atomic write. That is one write for any number of entries, and the old files are removed by the sweep (4.9). A mixed entry follows each class it names, so a purge of `price` removes every entry that carries a price, whether it also carries stock.
3. The binding's digest (4.3): editing the binding.
4. The manager's purge action. A new extension action `readcache-purge` with a `category` parameter (`product`, `price`, `stock`, `orders`, `all`), declared with its MCP twin in `hooks()` like the existing actions (`extensions/odoo.pl:244-253`, `hooks().actions`), held by `manage_odoo`. `product`, `price` and `stock` bump a generation. `orders` bumps the basket copy's generation (section 5). `all` bumps all four.

Not an invalidation, on purpose: a change made in Odoo. Nothing tells lazysite of one, and OOM rules no push (`cache-2.md`). The ruled times bound it; the scheduled refresh (4.4) and the purge shorten it by hand. OOM's signal could shorten it by itself only if the shop's operations accepted `max_age` (an OOM change, question 2).

The core Cache page. Ruling 327 says "the manager's cache page invalidates by category". The Cache page is a core page (`SM1525...md:80`) and ruling 370 keeps core out of this. Whether core's page can list an extension's purge action under a hook is unconfirmed. The action exists on the extension's own page and over MCP regardless. Question 3.

## 4.8 What a stale read may and may not do

A cached read is up to one lifetime behind Odoo, and a purge or a refresh of a class is the owner's tool. The rule is: a cached value may be shown, and it may never be acted on.

May:

- Be drawn on a list or product page, and on a held line before a contact (estimate, `totals.complete` 0).
- Carry its age to the page (`cached_at` in the report, 4.10), so a page may say "as at".

May not:

- Decide an add. `shop.line` reads stock itself and refuses `out-of-stock`, `insufficient-stock`, `no-longer-available` (`README.md:176`). A stale "available" cannot put an unavailable line in a basket, and a stale "not available" does not stop a customer from trying.
- Set a quotation's price. Odoo prices the line when the quotation is made (`packs/shop/README.md:86-108`, "The price"). The basket's `price-changed` notice (`Copy.pm:115`) comes from the quotation, never from the read cache.
- Feed the payment start. `Basket/Pay.pm:42-57` and `lazysite-pay.pl:377-392` read live. The roles `read`, `member_read`, `payable`, `set`, `member_set`, `create`, `member_create` of the basket are refused a class at save (4.2: they have a visitor parameter, a secret, an engine parameter or a write). A unit test (step 8) walks the basket's bindings and fails if any of them names a class.
- Be written back to Odoo, or to the basket's record, or into the copy.
- Be served to a scheduled or authenticated run as a refresh. Those read live.

A read whose entry has expired is refilled by the one request that takes the key's lock (a non-blocking flock on `readcache/<aa>/<key>.lock`). The other requests of that moment, which find the lock taken, serve the expired entry once, marked `stale`, when one exists, and read live otherwise. That is the whole of stale serving. It is bounded by the refill's duration (a held lock is released when its process dies), so no figure is needed. This is the shape of the fix for SM1520 (one build, the rest wait or reuse). Question 8 asks whether to allow it.

An Odoo or oomd outage. A miss that fails returns the failure; nothing is stored for a failure (no negative caching). A page serves its own error. The basket's copy serves a `stale` copy on a failed read (`Copy.pm:95-96`); the catalogue does not, unless question 8 is answered the other way.

## 4.9 Bounds on disk and in memory

Disk.

- An entry is at most `odoo_max_kb` (default 2048, `Odoo.pm:271`), the size an Odoo answer may already be. A larger answer is not stored and is counted `skip`.
- A byte cap `readcache_max_mb` and an entry cap `readcache_max_entries`. Defaults are a proposal and unmeasured (question 9). When either is passed, the sweep removes the oldest entries first, as OOM's does (`Data.pm:301-330`).
- The sweep runs off the request, hourly, detached, bounded per pass, as the basket's prune does: a stamp, a non-blocking flock, the stamp written before the pass, a double fork, at most a fixed batch per pass (`Basket/Prune.pm:41`, `:51`, `:80`; the model is n987, `Odoo.pm:3545-3600`; started after the guard, `lazysite-odoo.pl:161-232`). It also removes expired entries and entries of an old generation, and `.tmp` files older than an hour (`Data.pm:317`).
- A read that finds an expired entry unlinks it (cheap, one file already open), as `Store::get` does for the basket (`Store.pm:188-210`).
- A fill beyond the cap with the sweep not yet run does not wait for it: the fill checks the count it keeps in `readcache/count` (an approximate counter rewritten by the sweep) and, when over, is `skip` rather than stored. So a burst cannot pass the cap by more than one pass of misses. (Design to be proven in step 6; unconfirmed.)
- A visitor cannot widen the key space (4.3). Parameters outside the bounded shape are live, so the number of entries a binding can have is the number of its bounded parameter combinations (pages, categories, quantities), not the number of requests.

Memory.

- Nothing is held between requests (the warm-fork rule, 4.1). The modules have constant file-scope state only; tunables that tests need are `our` variables defaulting to undef, read per request (lint 272, as `Basket.pm:35` holds `$CALLER`).
- In one request, one entry is decoded at a time, at most `odoo_max_kb`.

## 4.10 How a hit and a miss show

Server-Timing and the log carry phases, not descriptions: the access log's `tm` is `{"phase":ms,...}` and has no `desc` (`lib/Lazysite/Timing.pm:206-210`). So a hit and a miss must differ by phase.

- A new phase `cache`, registered with `Lazysite::Timing::register_phases` at the endpoint's start (`lazysite-odoo.pl:106`, which already registers `basket copy`). Its figure is the lookup, the decode and the projection.
- A hit has a `cache` phase and no `call` phase. A miss has both: `cache` (the lookup that missed) then `call`, which says `oomd` or `in-process` in its `desc` (`lazysite-odoo.pl:361-365`). A bypass (class off, `readcache = 0`, a shape not bounded, a scheduled run) has `call` and no `cache`.
- The `desc` of the `cache` phase (`hit`, `miss`, `stale`, `skip`) is in the Server-Timing header that an operator, or a site with `server_timing: on`, receives (`Timing.pm:48-53`, `:187-200`). It is a header word of 32 characters at most (`Timing.pm:155`).
- The call record gets a field `cache` with the same words (`CALL_FIELDS`, `Odoo.pm:749-750`; a field outside the list is refused, `Odoo.pm:781-785`, so the field is added to the list). A hit is then one call record, as "every outcome is one record" says (`Odoo.pm:1504-1508`), at the cost of one append. Whether that append is acceptable at page-render rates is for SM1516 (step 9).
- The report carries `cached_at` and `age` (seconds), in the shape OOM's own answer carries `cached` and `age` (`Data.pm:339-345`), so a page may show them. A live read says `cached: 0`.
- A refusal to store (too large, a shape not bounded, the entry cap) is one `log_event('WARN', 'odoo-readcache', ...)` per cause per pass, never a request's value. Entries never appear in a log line, an audit line or a call record; only the class, the key's first 8 characters, and the age.
- A page render's own timing: the processor's access log has no per-read phase (the Odoo calls inside a render are not phases there; unconfirmed, `lazysite-processor/access-log.pm`). On that path the call record is the evidence of a hit.

# 5. What is shared with the basket's cached copy, and what stays apart

## Shared

- The file practice: a directory 0700 under `lazysite/odoo/`, atomic 0600 writes through `write_private_atomic`, a record that carries `v`, an unknown `v` is a miss and never an error (`Copy.pm:46`, `Store.pm:166-186`).
- The hourly detached prune. `Basket/Prune.pm` is the model; the read cache's sweep is a second instance of the same claim-and-run routine. If the routine's body is generic enough, step 6 extracts it to one module (`Lazysite::Odoo::Sweep`) that both call. If not, the sweep is a copy with its own stamp. The extraction is a refactor of a built, tested file, so it is made only if its tests do not move.
- The Server-Timing phase machinery: `register_phases` and a phase per area (`basket`, `copy`, `cache`).
- The site settings layout and the `lazysite check` lines (`Check.pm:163`).
- The fake pattern: `t/lib/FakeOomShop.pm` (a `$CALLER` seam that records calls and answers) is the model for a new `t/lib/FakeReadSource.pm` (4.1's seam, below).
- The purge category `orders`. `Copy.pm`'s copy gets a generation check beside its age check (`Copy.pm:49-50`): a `gen` field in the copy, equal to `readcache/gen/orders` when it was built. Both caches share the generation files, so the manager's "orders" category and "all" reach the copies too. A copy without `gen` is treated as generation 0, so a record built before the change stays valid until its age.

## Apart

- The basket copy is per visitor, held in the visitor's record, and holds a secret-adjacent order. The read cache is shared by every visitor and holds nothing about any of them. They never share a file or a directory.
- The copy's rule is "until altered" with a ceiling and is dropped by seven events (`Copy.pm:12-21`). The read cache has none of those events: it has an age, a generation, a binding digest and a purge. Merging the event model would make the shared cache respond to a visitor's change.
- The copy is built from two live reads and keeps a version; the read cache keeps no version.
- The copy's ceiling setting (`basket_cache_ceiling`) stays the order row's time. The read cache's three times are new settings. One setting cannot be both "until altered, bounded" and "a class's lifetime".
- The never-cached floor. The read cache refuses a binding of `sale.order` or a stock model for any class other than the projected `stock` (4.2). It does not read the basket's records.

# 6. Build steps

Each step is one commit under the release contract and passes its own tests alone. Steps 1 to 5 need no OOM change and no route. Numbers of tests are chosen at build, from numbers free on the branch (`t/unit/odoo` is at 408 for the basket and 994 for n988 on this tree; I did not check other branches).

1. The classes and the settings. `ReadCache/Class.pm` (the three classes, their ruled defaults, the status map), the six settings in `config_schema` and `owns.config_keys`, and the `lazysite check` lines. Tests R1 to R4.
2. The binding's `cache` field. `Binding.pm` parses and saves it; the save refuses a class on a binding that writes, has a `visitor_param`, `secrets`, `address_param` or a session credential. Tests R5 to R7.
3. The store and the lookup. `ReadCache/Store.pm` and `ReadCache.pm`: the key, the entry, the atomic write, the lifetime rule, generations, the refill lock, `get` and `put`, with the clock a `now` argument. The hook in `Odoo.pm::call` between assemble and `_take_cap`, with the `$Lazysite::Odoo::ReadCache::FETCH` seam (new, default undef, as `Basket.pm:35`). Tests R8 to R19.
4. The stock projection. Counts removed, `status` added, on a hit and a miss alike. Tests R20 to R23.
5. The sweep, off the request, and the bounds (bytes, entries, the entry size). Tests R24 to R28.
6. The purge action and the generations: `readcache-purge` with its MCP twin, the `orders` category in `Copy.pm`. Tests R29 to R33.
7. The scheduled refresh and the refill lock's stale rule (if question 8 allows it). Tests R34 to R37.
8. The guard on the basket. A test walking every basket role binding and the payments binding, failing if one names a class; `lazysite check` says when `basket_binding_read` is unset (the stock check at payment is then skipped, `Pay.pm:48`). Tests R38 and R39.
9. The phase and the log: the `cache` phase, the `desc`, the `cache` call-record field, the `cached_at` and `age`. Tests R40 to R44.
10. The guide and the changelog: a read-cache section in `starter/lazysite/templates/docs/odoo.md` (the five classes, the settings, what a stale read may and may not do), the CHANGELOG entry with `(PENDING)`, the status notes of SM1513. Lints for the filing and the changelog.

Then, owned elsewhere: SM1516 measures the defaults under load (`2026-11-30-the-path-to-0.18-stable.md:51-52`); an OOM change if question 2 is answered that way; the core Cache page if question 3 is.

Dependencies: SM1164 (oomd; shipped 0.16.1, `SM1164...md:11`) for the in-process or daemon read behind a miss; SM1480 for the shop pages. The read cache needs neither Stripe nor the basket's route.

# 7. Test plan

Rule: unit tests with stand-ins. No test touches a real Odoo, a network or a database. The shop pack is not in the vendored OOM (0.44, `t/vendor/oom/lib/Odoo/Ops.pm:12`).

## The stand-in

`t/lib/FakeReadSource.pm` (new), in the style of `t/lib/FakeOomShop.pm` (`:6`, `:50-54`). It installs a code reference at `$Lazysite::Odoo::ReadCache::FETCH` (new), called as `( $binding, \%params )`, and answers a catalogue, a product with variants and `free_qty`, a band list and a category list. It counts calls per operation. Knobs: change a price or a band behind the cache's back, fail the next call, answer a larger-than-allowed body, take a clock.

## Cases (names are the `.t` names or `subtest` names)

Classes and settings

- R1 the three classes carry ruling 327's defaults: 3600, 600, 300.
- R2 a class time of 0 turns that class off; `readcache = 0` turns all off.
- R3 a bad value (negative, text) is a `lazysite check` FAIL naming the key and its line.
- R4 an unset setting uses the ruling's default, and a set one wins.

The binding's field

- R5 a binding that writes cannot name a class.
- R6 a binding with a `visitor_param`, `secrets`, `address_param` or `credential: session` cannot name a class.
- R7 an unknown class name is refused at save; a binding with no `cache` is live.

Lookup

- R8 a first read is a miss that fills, a second within the lifetime is a hit and calls the fake once.
- R9 a read at the lifetime's last second is a hit, one second later is a miss.
- R10 a mixed `price,stock` entry lives for the stock lifetime (300), not the price's.
- R11 the key changes with the binding's digest, the quantity, the page, the connection.
- R12 the key never holds a visitor key, a session id, an address or a header (a scan of the key's inputs).
- R13 a request parameter outside the bounded shape (free text) reads live and stores nothing, counted `skip`.
- R14 a failure is never stored; the next read calls the fake again.
- R15 an unknown `v` is a miss, not an error.
- R16 a file that is not mine, or readable by group or other, is a miss (as `Data.pm:179`).
- R17 two forked readers of one expired key: one refills, the other does not wait.
- R18 a hit is not counted by `_take_cap` and a miss is (the binding's cap state).
- R19 a hit passes the gate: a binding refused for its mode is refused before the cache is asked.

Stock

- R20 no count (`free_qty`, `low_level`, `good_level`) in a stored entry or a returned report, on a hit or a miss.
- R21 the status map: each band and reason gives the status of 4.5.
- R22 a hit and a miss of the same read return the same shape.
- R23 a binding of a stock model or `sale.order` cannot carry `price` or `product`.

Bounds

- R24 an entry over `odoo_max_kb` is not stored.
- R25 over the byte cap, the sweep removes the oldest first, down to the cap.
- R26 over the entry cap likewise; a fill over the cap with the sweep not run is `skip`.
- R27 the sweep: the stamp rule, the non-blocking flock, the batch bound, a corrupt file left alone and counted, `.tmp` files older than an hour removed.
- R28 varying a bounded parameter beyond the cap never exceeds the cap by more than one pass.

Invalidation

- R29 a purge of `price` makes every entry that names price a miss and leaves a `product`-only entry a hit.
- R30 a purge of `stock` reaches a mixed entry.
- R31 `all` reaches all three and the basket's copy.
- R32 `orders` drops a copy made before it and leaves a copy made after.
- R33 editing the binding makes its entries misses; the purge action needs `manage_odoo`.

Refresh and stale

- R34 a scheduled run reads live and stores; the next page read is a hit.
- R35 a scheduled run is never served a hit.
- R36 the lock loser serves the expired entry once marked `stale`, and live when there is none.
- R37 a held lock is released when its holder dies (a killed child), and the next read takes it.

The basket

- R38 no basket role binding, and not the payments binding, names a class (the walk).
- R39 the payment start's stock refusal is unchanged with the read cache on and holding a stale "available" entry.

Showing

- R40 a hit has a `cache` phase and no `call` phase; a miss has both; a bypass has `call` only (the access log's `tm`).
- R41 the Server-Timing `desc` of `cache` is `hit`, `miss`, `stale` or `skip`.
- R42 the call record carries `cache`, and a field outside the list is still refused.
- R43 the report carries `cached_at` and `age` on a hit and `cached: 0` live.
- R44 no entry value, no key beyond its first 8 characters, no parameter value is in a log line, an audit line or a call record (a scan, as the payments tests do).

Lints (held by the build, by name): 02, 06 on each Perl file; 121 (the store reader, held by the unit test as the basket's is); 209 (SBOM, no new module expected; `Digest::SHA`, `JSON::PP` and `Fcntl` are already used by the basket); 240, 321, 335, 391 for the extension's code; 272 and 675 for the warm-fork parent; 351 if an endpoint file is touched; 676 for the new files; 594 if `docs/SECURITY.md` changes (it records a new store and what it holds, mode 0600 in a 0700 directory).

Not run here, by instruction: any of the above. The lab run is SM1516 (`SM1516...md:89-91`), on the HPS lab, never on the shared dev host.

# 8. What lazysite will not do

- Cache price or stock at payment start. It reads them live and refuses by name (R3, `Basket/Pay.pm`).
- Cache a stock count. Only a status leaves the cache, and the count is removed before it is stored.
- Cache anything for one visitor: a basket, a quotation, an address, a person's price, a session binding's answer, a read with a visitor parameter or a secret.
- Cache a read in the browser, in a shared proxy, or in the page cache with another lifetime without saying so. The page's own `ttl:` still stacks on top: a page rendered with `ttl: N` holds its report for N more seconds beyond the read cache's age. The guide says that the two add up (the longest a figure can be old is the page's ttl plus the class's lifetime).
- Compute a price, a tax, a stock figure or a status of its own. The statuses are a map of OOM's bands and reasons.
- Decide from a cached value: add, price, pay, refund or write.
- Learn of an Odoo change without being told. There is no push and no polling of Odoo's signal in v1.
- Hold anything in memory between requests.
- Change core, or the Odoo's OOM packs (OOM is read only here).
- Make a read the shop needs fail because the cache failed. A cache that cannot be read or written is a miss, never an error.
- Store a failure, or a refusal, as an answer.

# 9. Risks, plainly

- A mixed answer lives for its shortest class (4.4). A shop whose list pages show a band re-reads the catalogue every stock lifetime. The saving is real but smaller than 60 minutes suggests, until the page's bindings are split. No figure is measured: SM1516 decides.
- Nothing tells lazysite of a change in Odoo. A staff edit of a price is shown for up to one price lifetime. The payment start catches the money; a page can show an old price (R3 contains it, as SM1513's own "to find out first" says, `SM1513...md:70-72`).
- The `stock` classed read is a status of a figure OOM never lets its own cache keep, and that figure is read for each question on purpose. Caching it above the call is a ruling's decision (327) taken against OOM's design for its own cache. The mitigation is that the add and the payment re-read it.
- A shared entry holds what the connection user may see. A binding that returns a person's data with no visitor parameter would be shared. The save-time refusals (4.2) cover the known ways; they cannot know what an operation returns. The operator who marks a binding takes that responsibility, and the guide says so. Question 10.
- The call record gains an append per hit. Unmeasured.
- The page's `ttl:` and the read cache's lifetime add up (section 8).
- A shop that names no `basket_binding_read` skips the stock check at payment (`Pay.pm:48`). That predates this plan, and `lazysite check` should say it (step 8).

# 10. Questions for the owner

Each question has options and a recommended answer. None re-asks what a filing or ruling settles; those are cited where a question touches them:

- the times, their defaults and that a site changes them: ruling 327;
- that the cache is read-through, filled through oomd, and that price and stock at payment start are never cached: SM1513 R2 and R3, ruling 327;
- a status, never a count, and the four statuses: ruling 327 and SM1513 R5;
- that the order row is the basket's copy, bounded by a ceiling: rulings 332 and 371 (question 3 of the basket plan);
- that the cache is an extension: ruling 370;
- that the manager invalidates by category: ruling 327.

1. A mixed answer.
   Options: (a) a mixed answer lives as long as its shortest class (4.4), and a page that wants 60 minutes of product data reads a product-only binding; (b) split the answer in lazysite: store each class's fields with their own times and refill what expired, which means lazysite knows OOM's field names per operation; (c) ask OOM for split operations.
   Recommended: (a). It is never staler than the ruling and needs no knowledge of OOM's fields. Move to (c) if SM1516 shows the list page's read count matters.

2. Whether OOM's own cache should do the work for what it can hold.
   Options: (a) lazysite caches above the call, as designed; (b) ask OOM for `max_age` on `shop.catalogue`, `shop.product` and `shop.categories`, so product data rides the signal, and lazysite caches only what OOM cannot (price, stock status); (c) both.
   Recommended: (a) now, and file (b) to the OOM agent as an ask, because a signal answers "Odoo changed" and a time cannot. It does not block this build.

3. The manager's cache page.
   Options: (a) the purge action on the extension's own page and over MCP, and a hook so the core Cache page lists extension purges (a generic hook, ruling 370); (b) the extension's page only.
   Recommended: (a), the hook filed on its own as SM1568 and SM1546 did. Until the hook exists, (b) holds. Whether the core page can take such a hook is unconfirmed.

4. A memory tier.
   Options: (a) files only in v1; (b) also memory in a pooled page worker.
   Recommended: (a). A memory tier does not help the warm-forked endpoint, and a page render is cached by its `ttl:` already. SM1516 can show whether (b) pays.

5. The scheduled refresh as a read that stores.
   Options: (a) a schedule entry that runs a classed binding stores the answer (4.4); (b) a separate job type for refresh; (c) none.
   Recommended: (a). It uses what the schedule already is, and a purge does the opposite by hand.

6. The map from OOM's bands to the four statuses.
   Options: (a) the map in 4.5; (b) a site-set map; (c) ask OOM for the four statuses in its answer.
   Recommended: (a), a decision for the owner to confirm because ruling 327 names the statuses and not their source. (c) is an ask to file; it would replace the map and not change the design.

7. The default of the master switch.
   Options: (a) `readcache` is 1 and inert until a binding names a class; (b) 0, a site turns it on.
   Recommended: (a). Nothing changes on upgrade, and ruling 327 gives the defaults.

8. Serving an expired entry to the requests that lose the refill lock.
   Options: (a) yes, once, marked `stale`, bounded by the refill (4.8); (b) no, every loser reads live; (c) also serve a stale entry when Odoo is down.
   Recommended: (a). It stops a stampede at expiry (SM1520's lesson) and is bounded with no figure. Not (c): a catalogue that cannot reach Odoo says so.

9. The two bounds on disk.
   Options: (a) the byte cap equal to OOM's own data cache default of 200 MB (`Data.pm:158`) and an entry cap of the owner's choosing; (b) no entry cap, bytes only.
   Recommended: (a) for the bytes, for parity with OOM; the entry cap is a figure I cannot take from any measurement, so the owner names it, or leaves it for SM1516 to set. Both are unmeasured.

10. Who may mark a binding for the cache.
    Options: (a) `manage_odoo`, as every binding (`Hooks.pm`, `capability_info`); (b) a new capability.
    Recommended: (a). The save-time refusals (4.2) are the guard, and the guide names the responsibility.

# 11. Ruling 373 (2026-12-11): the shop read cache

The owner answered the ten questions of section 10 on 11 December 2026. This section and the sections it amends are the specification for the build.

1. **A mixed answer** lives as long as its shortest class (option a, 4.4).
2. **OOM's own cache.** Lazysite caches above the call now. boom is asked separately for `max_age` on `shop.catalogue`, `shop.product` and `shop.categories` (option a, with b filed as an ask).
3. **The manager's cache page.** The purge is on the extension's own page and over MCP. A generic hook lets the core Cache page list extension purges; it is filed on its own (option a).
4. **Files only** in v1 (option a).
5. **The scheduled refresh** is a schedule entry that runs a classed binding and stores the answer (option a).
6. **The stock map belongs to the site and is managed by a person, not held in code.** Different products have different maps. boom provides the numbers and does no mapping; lazysite maps them. This amends 4.5:
   - The map is site data in the Odoo extension, edited on its manager page under `manage_odoo`, and over MCP.
   - It holds a default rule, and rules for a product category or a product, each giving the thresholds that turn a free quantity into `available`, `low` or `not-available`. The most specific rule wins.
   - `discontinued` comes from Odoo's own answer (`orderable` 0 with reason `no-longer-available`), never from a number.
   - The count is used only to work out the status, at fill time and on a live read alike. It is removed before the answer is stored or returned, so a page still never sees a count (ruling 327: a status, never a count).
   - A change to the map bumps the `stock` generation, so no status worked out under the old map is served.
   - boom's `band` is not used for the status. Where an answer carries a band and no number (`shop.catalogue` today), boom is asked to add `free_qty`. Until it does, that answer's stock status is `not-available` only when the row is not orderable for stock, and `available` otherwise, and the guide says so.
7. **`readcache`** defaults to 1 and is inert until a binding names a class (option a).
8. **A request that loses the refill lock** serves the expired entry once, bounded by the refill, and never during an outage (option a).
9. **The bounds on disk.** The byte cap is 200 MB, as boom's. The entry cap is set from SM1516's measurement, with a provisional default chosen at the build and named in the guide.
10. **Marking a binding for the cache** needs `manage_odoo` (option a).
