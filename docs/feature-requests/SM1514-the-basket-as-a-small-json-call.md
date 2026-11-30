---
id: SM1514
title: "SM1514: the basket as a small JSON call"
subtitle: "Add, change, remove and read a basket through one small JSON call that returns the basket and its totals, and let the page script update the page in place instead of reloading it."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-28
raised-by: "the release manager (ruling 288), from the n876 performance survey, proposed filing 7"
area: performance
status-note: "CANDIDATE, filed 2026-11-28. Nothing built. The endpoint is new; there is none today. Works on the Odoo endpoint's warm-fork first (SM1226), better after SM297. Depends on SM1480, SM1513 and SM1499. Ruling 332 (2026-11-30): R1's basket is no longer held wholly in the session store; once a quotation exists the session holds the visitor's key and a cached copy, invalidated on any change."
---

# What was seen

SM1480 makes the basket an Odoo quotation held in the site's own session store until payment. Today a
change to a basket is a page: n876 (`tmp/n876-performance.md`, 27 November 2026) measured an anonymous
page at 5.6 KB and 9.5 ms in a pooled worker (measured, loaded host), 5.6 KB being the page's bytes
before compression. A basket change returns a few hundred bytes of facts; the size of those bytes is an
estimate and was not measured.

The n876 budget for a basket update is 100 ms at the worker on the lab VM, p95 of 200 sequential requests.
There is no such endpoint, so there is no figure for it: "no such endpoint; a page is 9.5 ms" is the whole
of what was measured.

A signed-in request is relayed through the pool (86 ms measured on the pool, 454 ms on CGI), so a basket
that carries an identity pays the relay until SM297 ships. The endpoint's warm-fork parent answers in 5.0
ms (measured, SM1226, the Odoo endpoint with `?csrf=1`): that is the nearest measured path and is the one
this filing starts on.

# What is asked

R1
: One JSON endpoint for the basket: add, change quantity, remove and read. Each call returns the basket
  and its totals and nothing else. The basket is held in the site's own session store (SM1513's table:
  live, never cached).

R2
: The page script updates the basket count and the basket in place from that answer. A visitor without
  script gets the same actions as an ordinary form post and a page, as today.

R3
: The endpoint runs on a path that does not compile per request: the warm-fork first (SM1226), the pooled
  path once SM297 puts identity in-process. The call reports its phases in `Server-Timing`, so the 100 ms
  budget is read from the endpoint, not guessed.

R4
: A change that alters a price or removes stock from under the basket says so in the answer. The check
  that counts is the live read at payment (SM1513 R3); the basket call does not replace it.

# To find out first

- Whether the endpoint rides the Odoo endpoint's warm-fork or is its own pooled handler: the budget is
  the same, the trust boundary is not.
- The shape of the answer, kept small on purpose (the basket lines and the totals).
- An anonymous basket, as a session cookie without identity, against a signed-in one (n876 question 3):
  the endpoint is the same; what it costs before SM297 is not.

# What it depends on

- SM1480 (the basket is a quotation).
- SM1513 (shop reads): the table that says a basket is live.
- SM1499 (the pool on Hestia, shipped in 0.17.5-0.17.6) and SM1226 (the warm-fork).
- SM297 (identity as a value, SM1082 C2): for the best figure on a signed-in basket. It does not wait for
  SM297; n876 ranks the signed-in figure as "to a few ms" after it, which is an estimate and not a
  measurement.

Filed by the lazysite developer agent.

# Ruling 332 (2026-11-30): where the basket is held

R1 says the basket is held in the site's own session store. That changes.

- Before an email or a phone number is given, lazysite holds the lines (SM1480 decision 4). The session
  store holds them, as R1 says.
- After that, the basket is the Odoo quotation. The session holds the visitor's key and a cached copy,
  invalidated on any change (ruling 327). The endpoint reads and changes the quotation, and answers from
  the cached copy until a change invalidates it.
- SM1516 measures the basket call in both states.
