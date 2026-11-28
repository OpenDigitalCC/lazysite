---
id: SM1508
title: "SM1508: the counters baseline is taken where the gate measures"
subtitle: "A counters baseline taken in a tree nested inside another checkout counts fewer failed lookups than the gate does; the baseline and the check measure from the same kind of place, and a baseline taken elsewhere is refused."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-28
raised-by: "the developer agent, after the first 0.17.4 gate failed its counters check; filed at the release manager's request"
area: tools
status-note: "SHIPPED (PENDING) on claude/n890-counters-baseline: R1 (clone outside any checkout), R2 (refusal naming the path), R3 (Timing lookup stops at first match); baseline re-taken by the R1 path. t/tools/795."
---

# What happened

The first 0.17.4 gate passed its full suite and failed `tools/bench.pl --check`. Three surfaces made
one failed stat more than the baseline:

```datatable
columns: Surface | Gate | Baseline
---
page/cgi | 729 | 728
page-signed-in/cgi | 1162 | 1161
manager-page/cgi | 1360 | 1359
```

The engine did not change. The baseline (SM1496) had been re-taken in a worktree at
`tmp/wt-edge-0173`, inside the main checkout. The gate measures in its staging clone under
`/var/tmp`.

# Why

`lazysite-processor.pl` looks for `Lazysite/Timing.pm` in each of `$bin/lib`, `$bin/../lib`,
`$bin/../../lib` and `$DOCUMENT_ROOT/../lib`, with a `grep`, so every candidate is stat'ed on every
request. From a worktree two levels inside the checkout, `$bin/../../lib` is the main checkout's own
`lib`, and the stat succeeds. From the staging clone, nothing is there and the stat fails. The
counts are exact by design, so a one-stat difference in where the tree sits fails the gate.

The module was still loaded from the tree's own `lib`, the first match. Nothing foreign was loaded.

The fix in 0.17.4 was to re-take the baseline in a clean clone of main under `/var/tmp`
(92ab63dcd). Its counts equalled the gate's.

# What is asked

R1
: `tools/bench-surfaces.sh --counters`, both with and without `--baseline`, measures from a clone of
  the tree's commit in a fresh directory outside any checkout, as the gate stages it. Then the
  baseline and the check count the same lookups wherever the command is run from.

R2
: Until R1 is built, `--baseline` refuses when the tree sits inside another git work tree, or under
  a directory whose `lib/Lazysite` would be one of the engine's lib candidates. It names the path
  and says to run it from a clone under `/var/tmp`.

R3
: Optional, a small saving on every site: the processor's Timing lookup stops at the first
  candidate that has the module (`List::Util::first`), not a `grep` over all of them. A tree with
  its own `lib` then makes up to three fewer stats per request. The counters re-baseline in the same
  commit.

# Decisions to take

- Whether R1 replaces R2, or R2 ships first as the cheap guard.
- Whether R3 is wanted now, or folded into the lighter-page work in SM1481-SM1495.

Filed by the lazysite developer agent.
