---
id: SM1605
title: "SM1605: tools/coverage-parts.sh loses its arguments when it re-runs itself under nice, so a one-group run measures every group"
subtitle: "Outside the gate, `coverage-parts.sh` re-runs itself under `nice` with `\"$@\"` after its argument loop has shifted every argument away. `tools/coverage.sh --group daemon --check` then measures every group."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - coverage-parts.sh now keeps its arguments before its option loop shifts them off and hands those to the re-run under nice, so --group and --check survive; a one-group run measures one group. Test: tools/1605 (stand-in nice and ionice, no gate environment)."
raised: 2026-12-19
raised-by: "the lazysite testing agent, the coverage run on 0.17.17, lab machine lazysite-dev-1, 19 December 2026"
area: tooling
---

# What happens

`tools/coverage-parts.sh` parses its options in a loop that shifts them off, then, when `LAZYSITE_HEAVY_HELD` is not 1 and it has not yet re-run itself, runs `exec $_gentle bash "$0" "$@"` (about line 96). By then `"$@"` is empty, so the re-run has no `--group` and no `--check`. Asked for `daemon`, the run began "group processor-1: MEASURING".

Inside the gate `LAZYSITE_HEAVY_HELD=1` skips the re-run, so the gate's own coverage stage is not affected. Every run by hand, and every agent's run, is.

# What is asked

1. Keep the original arguments before the loop and pass those to the re-run (or re-run before parsing).
2. A test: `coverage-parts.sh --group G` with a stub measuring step, outside the gate's environment, measures G only and carries `--check` through.

# Order

A fix; small. It also makes a one-group run take hours instead of minutes on ai-dev, which the load rules forbid.
