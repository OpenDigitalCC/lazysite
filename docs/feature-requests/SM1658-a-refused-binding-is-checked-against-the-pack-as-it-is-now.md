---
id: SM1658
title: "SM1658: a binding refused against a stored declaration is checked once against the pack as it is now"
subtitle: "A pack's code changed at the same OOM version, pack names and pack dirs: an operation gained a parameter, and a binding naming it was refused on every call until the stored declarations were deleted by hand."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - a binding that fails against a declaration read from the store is read again from the operation, stored, and checked again; refused only if it fails against that. A hold is written first and keeps the binding from being read again for 60 s (decl/<binding>.recheck.json); no hold can be written, no read. t/unit/odoo/1658."
raised: 2026-12-24
raised-by: "the odoo agent, 24 December 2026"
area: odoo
---

# What happens

The Odoo extension stores each binding's operation declaration (`lazysite/odoo/decl/<binding>.json`) so a request does not load the operation class. `Lazysite::Odoo::Decl::fetch` treats it as current while the OOM version, `odoo_packs` and `odoo_pack_dirs` match. A pack's code that changes under all three (an operation gains a parameter) leaves the old declaration in use, and a binding naming the new parameter is refused on every call (`the binding does not fit its operation`). The workaround was deleting `odoo/decl/*.json` by hand.

# What was done

1. `_ready` (`extensions/odoo/lib/Lazysite/Odoo.pm`): when `check_against` refuses a binding and the declaration came from the store, `recheck_refused` looks up the hold. If none is in force it writes the hold first (stamp, operation, time) in `lazysite/odoo/decl/<binding>.recheck.json`, and only if that write succeeded reads the operation again (the path a missing or stale file takes), stores the declaration, and checks the binding again. It is refused only if it fails against that. If the binding fits, the hold is removed. The call record says `rechecked`; the event log says the stored declaration was out of date.
2. The same binding is not read again within 60 seconds. This holds whether the read showed the binding wrong ("refused by the operation as it is now" in the event log) or could not be made at all (OOM missing, the operation absent, a registry error: "could not be read again"). The hold file is read only after a binding has failed its check, so a binding that fits reads no more files than before. Saving or deleting the binding, or a changed stamp or operation, ends the hold. A record that is unreadable, has no numeric time, or is dated in the future is not a hold.
3. If the hold cannot be written (the decl directory is not writable by this process) no read is made: the binding is refused on the stored declaration as before this change, and the event log says once per process that a refused binding is no longer read again because the store cannot be written.
4. A parameter a pack dropped, still in the stored declaration: the binding passes the stored check and the operation refuses the unknown parameter before it runs (`invalid`, "unknown parameter 'max_age' (known: limit)"), with nothing run or written. Left as it is.
5. The stamp is not widened: no file mtime or digest on the request path.
6. Nothing reports on declarations beyond the call record's `decl` field and the event log; no page was added.

What is left: two calls can still both pass the lookup before either writes the hold, so a few reads at once are possible, once a minute per binding. That is at most a handful of reads once a minute per binding; it was not measured.

Tests: `t/unit/odoo/1658`; `t/unit/odoo/73` and `74` changed, each had asserted that a stored declaration the binding does not fit is believed.

# From the independent review

Found and left.

- The hold is keyed on the stamp and the operation, not on the binding's content. A binding edited by hand without a save stays refused for up to 60 seconds. A slow re-read that ends after a save can leave a hold over the fresh save: a refusal of up to 60 seconds of a binding that was refused anyway.
- `json_budget`, `upload_budget` and `writes_of` read the stored declaration before the check, so the one call that triggers a successful recheck has its budgets from the old declaration. Sizes fail closed. `writes_of` believing a stale "reads" is older than this change.
- A refused call of a binding that does not fit now reads one more small file per call and, once a minute, loads the operation. Before, a refusal loaded nothing.
- Not tested: two processes at once, pooled workers, a call through a running daemon, a write or `apply: immediate` binding through the recheck (the check applied is the same `check_against` a fresh save gets).
