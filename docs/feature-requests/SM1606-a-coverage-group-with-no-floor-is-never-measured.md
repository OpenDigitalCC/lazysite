---
id: SM1606
title: "SM1606: a coverage group with no floored file is never measured, so the stable gate measures none of payments, the daemon, the warm-fork code or the Odoo extension"
subtitle: "`coverage-groups.pl --state` reports `daemon`, `odoo`, `payments` and `lib` as nothing-gated, and `coverage-parts.sh` passes over a nothing-gated group without measuring it. The stable gate's coverage stage gives no number for the code most at risk."
brand: plain
standard-margins: true
status: partial
status-note: "PARTIAL (next release) - built: a group with no floored file is measured, never failed on its number, and reported with each file's stmt/branch numbers (kept in its pass record, reused with it); only a floored file can fail. Remaining: the owner sets floors for daemon, odoo, payments and lib from the 0.17.18 run (item 3). Test: tools/1606."
raised: 2026-12-19
raised-by: "the lazysite testing agent, the coverage run on 0.17.17, lab machine lazysite-dev-1, 19 December 2026"
area: tooling
---

# What happens

`coverage-groups.pl --state` gives `daemon`, `odoo`, `payments` and `lib` as `nothing-gated` ("no file of this group is floored"). `coverage-parts.sh` skips such a group. So `lazysite-pay.pl`, `extensions/payments/lib/`, `lib/Lazysite/Daemon/`, `lib/Lazysite/WarmFork*` and `extensions/odoo/lib/` are never measured by the gate, and a floor for them can never be set from a gate run: the floor waits for a number that only a floor would produce.

# What is asked

1. A gate run with coverage measures every group. A nothing-gated group is measured and reported, and passes whatever its number; only a floored file can fail the gate.
2. The report names each nothing-gated group and its numbers, so floors can be set from it.
3. Floors for the four areas are set from the testing agent's measured run on 0.17.18 (the coverage-floors gate of the 0.18.0 plan), by the owner.
4. A test: a group with no floored file is measured and reported, and does not fail the run.

# Order

A gate-2 blocker for 0.18.0: the coverage-floors gate means nothing for these areas until it lands.
