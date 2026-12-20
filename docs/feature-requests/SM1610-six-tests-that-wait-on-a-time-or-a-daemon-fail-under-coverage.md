---
id: SM1610
title: "SM1610: six tests that wait on a time or a daemon fail under coverage and pass without it"
subtitle: "Under Devel::Cover, daemon/13, 15 and 97, integration/850, odoo/62 and odoo/361 fail on every run and again alone; each passes plainly straight after. A group that runs them never finishes its coverage."
brand: plain
standard-margins: true
status: partial
raised: 2026-12-20
raised-by: "the lazysite testing agent, the coverage run on v0.17.18, lab machine lazysite-dev-1, 20 December 2026"
area: tests
status-note: "PARTIAL. Fix in: each of the six waits for its event under TestHelper::wait_until, bound scaled by time_scale (4 under Devel::Cover); daemon/15 checks the pid. Coverage-group proof open: only daemon/15 and 97 ran once under Devel::Cover; 13, integration/850, odoo/62 and odoo/361 have no coverage run, none on 4 vCPU."
---

# What happens

In the coverage run on v0.17.18 (4 vCPU, `LAZYSITE_COVER_JOBS=4`), these failed under instrumentation in every group that ran them and again when the tool re-ran each alone:

- `t/unit/daemon/13-the-hardening-residue.t`: "a child that does not die on KILL does not hold the supervisor's shutdown", "and says which service did not go".
- `t/unit/daemon/15-the-warm-fork-parent-forks-a-fresh-child-per-request.t`: "a new parent answers", "the parent is restarted when a file it loaded changes on disk", then `Can't kill a non-numeric process ID` at line 233.
- `t/unit/daemon/97-a-warm-fork-parent-is-started-awaited-and-stopped-by-the-core-launcher.t`: "stop ends the parent on TERM and says so", "the stop returns within 10 s".
- `t/integration/850-the-dev-server-pool-answers-a-warm-endpoint-warm.t` (group `lib`).
- `t/unit/odoo/62-...`: "oomd is up"; `t/unit/odoo/361-the-plan-prune-is-detached-on-every-transport.t`, lines 122 and 126 (group `odoo`).

All six pass plainly on the same machine straight after (361 failed once plainly, then passed three times). Each asserts on a time or on a daemon being up. In the first `odoo` pass, 13 more files failed with four running side by side, nine with "oomd did not start: oomd left no reason"; each passed alone.

The line-233 error in daemon/15 is a test bug in its own right: a pid variable is not a number when the parent did not come up.

# What is asked

1. Each test waits on the event it asserts (a socket answering, a pid file, a log line), with a bound that scales under instrumentation (one factor read from the environment the coverage tool already sets), instead of a fixed short sleep.
2. daemon/15 line 233 checks the pid before killing it.
3. Proof: each of the six passes under `coverage.sh` for its group on a 4-vCPU machine, and still fails when the event it waits for never comes.

# Order

Before coverage floors are set for `daemon`, `lib` or `odoo` (gate 2). WarmFork.pm (50.1 % statement, 32.8 % branch in this run) reads low partly because of these failures.
