---
id: SM1513
title: "SM1513: shop reads - a short-lived read cache, and price and stock live at payment"
subtitle: "The shop shows catalogue data from a short-lived read cache fed through oomd, and reads price and stock live at the start of payment. The table below is the proposal for a ruling."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-28
raised-by: "the release manager (ruling 288), from the n876 performance survey, proposed filing 6"
area: performance
status-note: "CANDIDATE. Cache table RULED (ruling 327). Built on claude/the-basket-before-and-after-a-contact (unreleased): the quotation copy held in the visitor record and dropped on a write, a payment event, sign-out or its age (ruling 332), and stock read live at the payment start. Not built: the short-lived read cache. Depends on SM1164, SM1480 and OOM staying resident (SM1082 C3)."
---

# What was seen

SM1480 has the shop sell from Odoo: a basket is a quotation, the visitor pays on the site through Stripe.
Every catalogue page and every basket needs Odoo data. The n876 survey (`tmp/n876-performance.md`, 27
November 2026) measured what an Odoo read costs to start, not what a shop page costs end to end.

- An Odoo read from a CGI page costs 190 ms to start the endpoint (measured: `?csrf=1`, no Odoo call, on
  CGI, one CPU, nice 19) before the call itself. On the pool the endpoint's warm-fork parent answers in
  5.0 ms (measured, SM1226).
- Through oomd, SM1164 D5 measured 116 ms through the pool before SM1226's warm-fork and 17 ms after,
  against OOM's fake Odoo (the filing's own figures, not repeated by n876). SM1472 records the
  reporter's 150-260 ms for `get_session_info` (the reporter's figure).

Not measured: any Odoo-backed page end to end (the bench's odoo-oomd surface was skipped in n876 with
"no handler type 'odoo'" in the throwaway site; cause not investigated); a read against a real Odoo; a
page that calls Odoo more than once (SM1082 Q2, batch). No live Odoo was touched.

# What is proposed for a ruling

What may be cached, for how long, and what must be live. The times are proposals; none was measured.

| Data | Rule | Proposed time | Invalidation |
|---|---|---|---|
| Product name, description, images, category | read-through cache in the worker or page | 5-15 min | scheduler refresh; manual purge |
| Price shown on a list or product page | may be cached | 60-300 s | scheduler refresh; Odoo change |
| Stock shown on a list or product page | may be cached, shown as a band (in stock, low, out) | 30-60 s | as above |
| Basket contents | live, held in the site's own session store | - | - |
| **Price and stock at payment start** | **never cached: read live through oomd and compared with the basket** | 0 | - |
| Order write to Odoo | after payment is recorded; never blocks the redirect | - | - |

# What is asked

R1
: The release manager rules the table: the catalogue freshness the shop accepts for prices and stock shown
  to a browser, and the rule that payment start reads live (n876 question 2). The ruling is written
  into SM1480.

R2
: A read cache for catalogue data, filled through oomd (the warm client, 17 ms against 190 ms for a CGI
  start, both as measured above). A short-lived cache in the worker, fed by the daemon, avoids even that
  for the catalogue. A scheduler job refreshes it; a purge empties it by hand.

R3
: Price and stock at the start of payment are read live through oomd and compared with the basket. A
  change is shown to the customer before they pay; it is never silently absorbed.

R4
: The order write to Odoo happens after the payment is recorded and never blocks the redirect to the
  customer (the work after the redirect is SM1515's).

R5
: A stock band, not a count, on list and product pages (in stock, low, out), so a cached figure never reads
  as a promise.

# To find out first

- The risk is a stale price shown, which R3 contains by the live read at payment. How long a stale price
  may be shown is the ruling's question; the proposed 60-300 s is not a measured figure.
- What a page that calls Odoo more than once costs: measure it once the odoo-oomd bench surface runs on a
  site that registers the extension.
- Whether the cache lives in the worker or in the daemon (one copy for every worker of a site, against no
  extra hop).

# What it depends on

- SM1164 (the Odoo extension uses oomd): reads go through the daemon client.
- SM1082 C3 (the persistent runtime and OOM staying resident): both the live read and the cache assume a
  resident daemon.
- SM1480 (the site sells from Odoo): this filing shapes its read side.
- SM1499 (the pool on Hestia, shipped in 0.17.5-0.17.6): the serving path the figures above assume.
- SM1477 for an always-on shop, so the first request after a restart is not a cold start.

Filed by the lazysite developer agent.

# Ruling 327 (2026-11-30)

The release manager ruled the table. Every time is a default that the site can change in its own
configuration.

| Data | Default |
|---|---|
| Product data (name, description, images, category) | 60 min |
| Price on a list or product page | 10 min |
| Stock status: available, low stock, not available, discontinued (a status, never a count) | 5 min |
| Price and stock at payment start | Real time (R3) |
| An order (the basket's quotation) | Cached until it is altered; an alteration invalidates it |

The manager's cache page invalidates by category (product data, prices, stock, orders), as well as all
at once. R5's band becomes the four statuses above.

# Ruling 332 (2026-11-30): the basket row

The table's row "Basket contents: live, held in the site's own session store" is replaced.

- Before an email or a phone number is given, lazysite holds the basket's lines (SM1480 decision 4).
- After that, the basket is the Odoo quotation. The session holds the visitor's key and a cached copy of
  the quotation. The cached copy is the "order" row of ruling 327's table: kept until it is altered, and
  invalidated on any change.
- The live read at payment is unchanged (R3).

# Ruling 373 (2026-12-11): the read cache

Ruling 373 answers the ten questions of `docs/plans/2026-12-11-the-shop-read-cache.md` (section 10). It is recorded in full there, as that plan's section 11, and the plan is the specification for this filing. In short: a mixed answer lives as long as its shortest class; the cache sits above the call, in files; and the stock map belongs to the site. That map is managed under `manage_odoo`, with per-category and per-product rules. boom provides the numbers and lazysite works out the status. A page never sees a count.
