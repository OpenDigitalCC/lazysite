---
id: SM1591
title: "SM1591: the access log says whether the warm-fork parent answered an endpoint call"
subtitle: "The front door's access record sets ch to front whether the warm-fork parent answered or the endpoint ran as a forked program, so the log cannot tell an operator, or a measurement, which one did."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-18
raised-by: "odoo, from the SM1576 measurement rig on aidev-odoodev-1 (note of 18 December 2026, 01:05 UTC)"
area: performance
---

# What happens

`lazysite-processor/front-door.pm` sets `$ACCESS_REC{ch} = 'front'` in each of its answer paths: lines 317, 334, 654, 693, 824 and 867. The warm hand-off (`_front_warm`) and the relay that forks and runs the endpoint set the same value. So the access-log line of an Odoo endpoint call is the same whether the warm-fork parent's child answered it or a fresh program did.

The SM1576 plan (`docs/plans/2026-12-17-the-odoo-call-without-a-program-start.md`, section 4.3) assumed `ch` told them apart. It does not. odoo's rows 1 and 2 had to record the parent's socket before and after each run instead.

# What is asked

1. **The record says who answered.** A call the warm-fork parent answered carries a value that says so: either a new field, or a new `ch` value if ADR 0008's frozen access-log fields allow one. A call that fell back to the forked program carries the other value. Which of the two forms to use is the build's question, under ADR 0008.
2. **A test** for each value: a call through a running parent, and the same call with the parent stopped.
3. **The SM1576 plan's section 4.3**, and the Odoo guide wherever it says what `ch` means, say what the field now tells.

# Not asked

- No change to which path answers a call.

# Order

After SM1576 lands.
