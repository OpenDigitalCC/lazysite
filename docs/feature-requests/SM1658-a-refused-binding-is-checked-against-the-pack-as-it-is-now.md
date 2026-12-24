---
id: SM1658
title: "SM1658: a binding refused against a stored declaration is checked once against the pack as it is now"
subtitle: "A pack's code changed at the same OOM version, pack names and pack dirs: an operation gained a parameter, and a binding naming it was refused on every call until the stored declarations were deleted by hand."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - a binding that fails against a declaration read from the store is read again from the operation, stored, and checked again; refused only if it fails against that. A refusal so confirmed is held 60 s in decl/<binding>.recheck.json. A dropped parameter is refused cleanly by the operation. t/unit/odoo/1658."
raised: 2026-12-24
raised-by: "the odoo agent, 24 December 2026"
area: odoo
---

# What happens

The Odoo extension stores each binding's operation declaration (`lazysite/odoo/decl/<binding>.json`) so a request does not load the operation class. `Lazysite::Odoo::Decl::fetch` treats it as current while the OOM version, `odoo_packs` and `odoo_pack_dirs` match. A pack's code that changes under all three (an operation gains a parameter) leaves the old declaration in use, and a binding naming the new parameter is refused on every call (`the binding does not fit its operation`). The workaround was deleting `odoo/decl/*.json` by hand.

# What was done

1. `_ready` (`extensions/odoo/lib/Lazysite/Odoo.pm`): when `check_against` refuses a binding and the declaration came from the store, the operation is read again (`recheck_refused`, the path a missing or stale file takes), the declaration stored, and the binding checked again. It is refused only if it fails against that. The call record says `rechecked`; the event log says the stored declaration was out of date.
2. A recheck that still refuses is remembered in `lazysite/odoo/decl/<binding>.recheck.json` (stamp, operation, time) and the same binding is not read again within 60 seconds. The record is read only after a binding has failed its check, so a binding that fits reads no more files than before. Saving or deleting the binding, or a changed stamp, ends the hold.
3. A parameter a pack dropped, still in the stored declaration: the binding passes the stored check and the operation refuses the unknown parameter before it runs (`invalid`, "unknown parameter 'max_age' (known: limit)"), with nothing run or written. Left as it is.
4. The stamp is not widened: no file mtime or digest on the request path.
5. Nothing reports on declarations beyond the call record's `decl` field and the event log; no page was added.

Tests: `t/unit/odoo/1658`; `t/unit/odoo/73` and `74` changed, each had asserted that a stored declaration the binding does not fit is believed.
