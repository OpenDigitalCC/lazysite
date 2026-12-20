---
id: SM1581
title: "SM1581: an apply-immediate write is one daemon request where oomd offers run-apply"
subtitle: "A write on a binding with apply: immediate costs three requests to oomd: run, approve, apply. boom 0.65 offers run-apply, which plans, approves and applies in one request bound to one idem key. The Odoo extension uses it where the daemon lists it, and keeps the three requests where it does not."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-15
raised-by: "the owner, 15 December 2026, on odoo's note of the same day that boom 0.65 ships run-apply (answering lazysite's request of 7 December)"
area: odoo
status-note: "SHIPPED (0.17.16) - an apply-immediate write is one run-apply request where oomd lists it (Odoo.pm _run_apply; Daemon.pm offers, kept per oomd pid), else the three requests; keyless writes get a one-use key; idem-phase and idem-unapplied refused. Stand-in tests: t/unit/odoo/421, 422. Real oomd: a keyed repeat answers ok and adds nothing (odoo, lazysite 0.17.19, boom 0.66, 20 Dec)."
---

# What happens

`_run_daemon` in the Odoo extension (`extensions/odoo/lib/Lazysite/Odoo.pm:2699`) sends a write as `run`, stores the plan under `plans_dir()`, and, when the binding says `apply: immediate`, sends `approve` and then `apply` for the same run, all three with the request's `idem` key (SM1223). That is three round trips to oomd, and three of the endpoint's own per-request costs, for a write the operator has already approved standing (Q1).

# What boom 0.65 offers

From odoo's note of 15 December 2026 (spec `docs/specs/core-67.md` in boom):

- a daemon phase `run-apply`: the fields of a `run`, plus `note` (as `approve` takes it) and `options` (as `apply` takes them); `idem` is required;
- oomd plans and writes the plan to its run folder, approves it against the plan's fingerprint, applies it and saves `result.json`;
- the answer on success is `kind: result` with `result`, `path`, `dir`, `idem`, `run_id`, `fingerprint` and `approval`; with nothing to do, `kind: nothing` and nothing is approved;
- a repeat with the same key, also while the first is running, gives the first answer with `repeat: 1`;
- refusals: no `idem` (`usage`); the key used for a different request (`refused/idem-mismatch`); the key first bound by a `run`, `approve` or `apply` (`refused/idem-phase`, so the two paths never mix on one key); a read-only config, a read, or an operation applied at once (`refused/read-only` and the like), all before anything is made;
- if the apply is refused after the approval (a stale plan), the run stays approved and unapplied, and a repeat answers `kind: plan` with `repeat: 1` and the approval; it does not retry;
- `{"v":1,"verb":"health"}` lists `run-apply` in `result.phases` when it is offered.

Measured by odoo on its test cluster (median of 20, `core.set`): 52 ms saved on series 16, 18 ms on series 19. Through lazysite's endpoint, each request not made also saves the endpoint's per-request cost, which SM1576 measures.

# What is asked

1. **Use run-apply where it is offered.** For a write on an `apply: immediate` binding, when the daemon's `health` lists `run-apply` in `phases`, the extension sends one `run-apply` with the request's `idem`, the binding's actor and the note it sends today (`apply: immediate on the binding`). Where `phases` is missing or does not list it, the three requests stay exactly as now. What the daemon offers is read once per daemon and kept, not asked on every write.
2. **The answer is the same answer.** The caller gets what `_applied_answer` gives today: a success, nothing to do, and a repeat answer alike. The local plan record (`meta.json` under `plans_dir()`, with binding, operation, owner, fingerprint, `run_id` and `idem`) is still written, from what `run-apply` returns, so a run can still be found, resumed and withdrawn as now.
3. **The two paths never mix on one key.** A key a three-request write already holds stays on that path; `refused/idem-phase` is mapped to a refusal that says so, never retried down the other path.
4. **An apply refused after the approval** (`kind: plan`, approved, unapplied) is answered as the three-request path answers a refused apply today, and SM1275's resume still works on it.
5. **Refusals keep their meanings:** `usage`, `idem-mismatch` and `read-only` map to the kinds the extension gives for them today.
6. **Tests** against a stand-in daemon: a daemon that lists `run-apply` gets one request; one that does not gets three; the answers are the same; a repeat; a key bound by the other path; an apply refused after approval. And `docs/` names the boom version that offers it.

Ruling 370 holds: the change is inside the Odoo extension; the core is not touched. Built after 0.17.14, and after the SM1576 measurement, which says what the saved requests are worth through the endpoint.
