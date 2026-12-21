---
id: SM1593
title: "SM1593: the Odoo call record says run-apply when a write went as one request"
subtitle: "An immediate write through oomd's run-apply phase is recorded in calls.jsonl with phase apply, as the three-request path is, so the record cannot tell the two apart."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-18
raised-by: "odoo, from the SM1581 check against a real oomd (boom 0.65, lazysite 0.17.16, lab18) on 18 December 2026"
area: odoo
status-note: "SHIPPED (next release) - a write sent as the one run-apply request is recorded in calls.jsonl with phase run-apply; the three requests, and a fall-back from an old oomd, keep apply. No reader of the field depended on apply. Tests: t/unit/odoo/421 (stand-in, old daemon, real boom 0.65 oomd). FEATURES names the phase."
---

# What happens

SM1581 sends an `apply: immediate` write to an oomd that offers `run-apply` as one request. odoo's check on 18 December 2026 showed that the call record in `calls.jsonl` gives `phase` as `apply` on that path. It gives the same on the three-request path (plan, approve, apply). oomd's own log line and the endpoint's Server-Timing phases do say `run-apply`. Only the call record does not.

So an operator reading `calls.jsonl`, or a measurement counting requests from it, cannot tell which path a write took.

# What is asked

1. **The record says which path.** A write sent as one run-apply request is recorded with phase `run-apply`. The three-request path keeps `apply` for its last request. If a reader of `calls.jsonl` depends on the value `apply`, the build says which reader and keeps it working.
2. **A test** for each path. The vendored oomd (boom 0.65 since SM1588) offers run-apply. A stand-in without it gives the other path.
3. **The Odoo guide**, wherever it lists the call record's phases, names `run-apply`.

# Not asked

- No change to which path a write takes, or to what is sent to oomd.

# Order

After SM1588 lands.
