---
id: SM1573
title: "SM1573: the Cache page lists the purges an extension declares"
subtitle: "From SM1513 (ruling 373 item 8): the Odoo extension's read cache has its own purge, on its own manager page, because the core Cache page cannot list an extension's caches. A generic hook would put every extension's purge in one place."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-11
raised-by: "the release manager (ruling 373 item 8), filed from SM1513's build"
area: extensions
---

# What happens

- The core Cache page in the manager purges lazysite's own caches. It knows no cache an extension keeps.
- The Odoo extension now keeps one, the shop read cache (SM1513): files under `lazysite/odoo/readcache/` that a purge empties by class (`product`, `price`, `stock`, `orders` or all).
- That purge is the extension's own: an action `odoo-readcache-purge` (MCP `odoo_readcache_purge`) gated `manage_odoo`, and a button on the extension's page `Odoo read cache`.
- An operator who wants to clear every cache goes to the Cache page for lazysite's and to each extension's page for its own. Nothing tells them an extension has one.

# What is asked

1. **A hook an extension declares.** In `owns.hooks`, a `cache_purges` list: each row names a label, a short description, the capability that may run it, and the action that does it (an `api_actions` row of the same extension). The hook is generic: core reads the rows and knows nothing of what any cache holds (ruling 370: core stays small).
2. **The Cache page lists them.** Under lazysite's own caches, one line for each declared purge the signed-in manager's capabilities allow, with a button that calls the declared action. A purge the manager may not run is not listed.
3. **Nothing else moves into core.** The extension keeps its action, its gate and its page; the hook only lets the Cache page find them. The control API and MCP twins are unchanged.
4. **Tests.** An extension that declares a purge has it listed for a holder of its capability and not for another; a row naming an action the extension does not declare is refused at indexing, as other hook rows are; core's own purges are as they were.

The Odoo extension would declare its purge with the hook once it exists: `odoo-readcache-purge` with the argument `all`.
