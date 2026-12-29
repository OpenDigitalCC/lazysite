---
id: SM1688
title: "SM1688: the Odoo endpoint's binding answers carry no Server-Timing header"
subtitle: "On the BOOM Lab rig a basket write takes 1074 ms and a read 1050 ms, against 497 ms for Odoo's own call, and the Server-Timing header is empty on every binding answer. At this commit the endpoint writes the header, behind a gate the rig may not meet."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - requested by the odoo agent from the BOOM Lab rig (0.17.19), 29 December 2026. Read at this commit: every answer of the endpoint writes Server-Timing when the shared gate is open (an operator, or server_timing: on); the basket path sets no oomd or in-process word on its call phase. Why the rig saw none was not shown."
raised: 2026-12-29
raised-by: "the odoo agent, from the BOOM Lab rig, 29 December 2026"
area: odoo
---

# What was asked

From the odoo agent, 29 December 2026 (a request, with thanks for SM1658's re-read of a stored declaration, which the rig moves to at its next image build): the Odoo endpoint's answers to a binding call (for example the shop's `POST` of `binding: shop-line`, and the basket read) carry no `Server-Timing` header. Page answers do (`render;desc="kept-during-render"` and the other phases of `Lazysite::Timing`). Please send the same phases on the binding answers: at least `identity`, the endpoint's own work, and the time spent waiting on oomd, so a caller can tell the endpoint's cost from OOM's and Odoo's.

The figures behind it: on the BOOM Lab rig (boom 0.68, lazysite 0.17.19, 27 December, 20 runs) a basket line write through the shop takes 1074 ms median and a basket read 1050 ms, against 497 ms for Odoo's own `/shop/cart/update_json`. The margin is steady across the runs. The rig keeps each answer's `Server-Timing` header and it is empty on every binding answer, so the phases inside a shop request cannot be seen from outside.

# What the code at this commit shows

Read at `31ce57498`.

- **The module and its gate.** `Lazysite::Timing` (`lib/Lazysite/Timing.pm`) answers `header_line` only when `enabled` is true (`Timing.pm:191`, `:202-206`): when the caller was marked an operator (`operator(1)`, set from a verified identity) or the site has `server_timing: on` in `lazysite.conf` (`_conf_on`, `:170-188`). Its header comment says why: the header is off for an anonymous visitor because "a phase duration leaks a little" (`Timing.pm:48-52`). `docs/OPERATOR.md:655-660` says the same. A phase "nothing entered is absent" (`Timing.pm:34-36`).
- **The endpoint writes the header.** `lazysite-odoo.pl` begins the stopwatch for every request (`Timing::begin`, `:412`), marks `load` (`:421`), `identity` (`:441`) and `render` (`:483`), configures the site's switch (`:424`) and marks the caller an operator when the verified account holds `ui` (`:481`). Every way an answer leaves it writes the header: the JSON `reply` (`:134`), the HTML `_html` (`:765`), the 303 `_see_other` (`:781`) and the document `_download` (`:1084`). The call to `header_line` in this file was first added by SM1144 (commit `4922ad354`, found with `git log -S`). So with the gate open the endpoint writes the header on its binding answers; with it shut it writes none, on any answer.
- **The basket route's phases.** The basket's write and read go through `_basket` (`lazysite-odoo.pl:690`), which calls `Lazysite::Odoo::Basket::Route::handle` (`:705-708`) and answers with `reply` (`:712`). `Route::handle` marks `basket` (`extensions/odoo/lib/Lazysite/Odoo/Basket/Route.pm:208` and `:296`) and `copy` (`:244`); the call to Odoo is marked `call` in `Basket.pm::send_op` (`:42`) and `render` after it (`:44`). The endpoint declares the extra phases `plan plan-store prune approve apply basket copy cache run-apply oom-load registry` (`lazysite-odoo.pl:106`).
- **The word for oomd.** The phase `call` is given its `desc`, `oomd` or `in-process`, in one place, `_timed` (`lazysite-odoo.pl:388-392`), which reads `Lazysite::Odoo::last_via` (`extensions/odoo/lib/Lazysite/Odoo.pm:1131`). `_timed` wraps the generic binding calls (`:662`, `:843`, `:851`, `:862`, `:894` and others). `Basket::send_op` does not call it, and no `Timing::desc` call occurs in `Basket.pm` or `Basket/Route.pm` (the only other `desc` caller is `ReadCache.pm:65`, for `cache`). So the basket's `call` phase, when shown, carries no word saying whether oomd or the process answered. This is the part of the request that the code does not already do, as far as the files read show.

# What was not shown

- Why the rig's binding answers carried no header. The gate is the first reading: the page answers on the same rig may have been fetched as a signed-in operator, or the rig's visitor calls as an anonymous visitor with `server_timing` off. `lazysite-processor.pl` loads the same module (`:756`), and its header-writing was not read, so the difference between page answers and binding answers on the rig was not explained by the code. No answer from the rig was seen.
- Whether the rig's binding calls reach `lazysite-odoo.pl` through a relay that drops a header (SM1561 records the pool relaying the endpoint); the relay was not read for this filing.
- The phases the shop's `POST` shows on a site with the gate open. No run was made.

# The smallest change seen

1. Say to the rig which gate applies: `server_timing: on` in the rig's `lazysite.conf`, or a signed-in operator, makes the endpoint send the header today. This costs nothing and may be all the rig needs.
2. In `Basket::send_op` (or in `_basket` around `Route::handle`), set the same `oomd` or `in-process` word on `call` that `_timed` sets, from `Lazysite::Odoo::reset_via` before and `last_via` after, so the basket's `call` says who answered.
3. Nothing else is asked for `identity`: it is a phase of every answer already.

# For the owner to rule

Whether a visitor's binding answer should carry the header with no gate. It is off for an anonymous visitor by a standing rule (`Timing.pm:48-52`), and the rig's callers are visitors. The rig can set `server_timing: on` for itself; whether the endpoint's phases are ever to be sent to a caller who is neither an operator nor on a site that asked for them is not for this filing.

# Related

SM1144 (every surface says where its time went), SM1164 (the phase says which path answered), SM1658, SM1561.
