---
id: SM1595
title: "SM1595: the gate's own tests do not share the real gate's lock"
subtitle: "t/tools/168 runs tools/gate-main.sh from a worktree, and gate-main takes its lock under the main checkout's tmp/release-gate (it finds the checkout through git-common-dir), so a test run while a real gate is gating fails."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-18
raised-by: "the lazysite dev agent, from the SM1592 test run of 18 December 2026"
area: tooling
status-note: "SHIPPED (next release) - gate-main.sh and gate-remote.sh honour LAZYSITE_GATE_STATE_ROOT and LAZYSITE_HEAVY_LOCK for a test only (LAZYSITE_GATE_TEST=1, path under the temp dir; else exit 2); release.sh refuses the state root. t/tools/168, 681 set their own. t/lint/1033 fails a test naming a real lock or running the real gate script without them; t/tools/1032 proves the refusals."
---

# What happens

`tools/gate-main.sh` sets `STATE_ROOT` from `git rev-parse --git-common-dir` (lines 156-158), which is the main checkout even when it runs from a worktree. It then takes `$STATE_ROOT/tmp/release-gate/.gate-main.lock` (line 178). `tools/gate-remote.sh` takes the same lock for the whole of a remote gate.

`t/tools/168-an-edge-gate-is-not-refused-on-stale-swap.t` runs `gate-main.sh` and expects its guard to exit 3. On 18 December 2026 it ran while the 0.17.17 gate held the lock, from 17:50 to 19:30 UTC. gate-main refused with "another gate-main run holds ... wait for it" and exit 2, so 7 of 8 tests failed. On any other run it passes.

So a branch's test run fails, or passes, depending on whether a real gate is running at the same time. Other tests that run gate-main may do the same; that has not been checked.

# What is asked

1. **Find every test** that runs `gate-main.sh`, `gate-remote.sh` or `release.sh` and could reach the real `tmp/release-gate`.
2. **Point them elsewhere.** Each such test runs against its own state root: either a setting gate-main honours for tests, or a temporary repository whose `git-common-dir` is its own. The real gate's lock and receipts are never touched by a test.
3. **A test or lint** that fails if a test reaches the real `tmp/release-gate`.

# Not asked

- No change to how a real gate locks.

# Order

Any time.
