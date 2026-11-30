---
id: SM1530
title: "SM1530: a pool's process manager can hang when it is stopped"
subtitle: "In a test, a pool's FCGI::ProcManager manager kept running for hours after TERM with no workers left; a pool stopped by systemd would hold its stop or restart until systemd's stop timeout kills it."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-29
raised-by: "the developer agent (n909), from a hung full-suite run of t/tools/790"
area: runtime
status-note: "SHIPPED (0.17.10): Built (R1-R3): the processor runs the manager as Lazysite::PoolManager, which clears its worker table when wait() fails with ECHILD; both lazysite@.service units gain TimeoutStopSec=5. t/integration/830."
---

# What was seen

In the 0.17.9 full suite on 29 November 2026, `t/tools/790` started a real pool as the user running the
suite, then stopped it with `kill 'TERM', -$pid; waitpid $pid, 0`. The wait never returned. The test
process and its `perl-fcgi-pm` child were still running 2 hours 34 minutes later, when they were
killed by hand. The suite then hit its 3-hour timeout.

While reproducing it, the n909 subagent caught one stuck manager:

- It was a `perl-fcgi-pm` with no child processes left.
- It had caught TERM.
- It used about 15% of a CPU.
- Its kernel wait channel was `do_wait`.

The test now bounds its own wait (b78f05cb9 on claude/n908-0179). That fixes the test, not the pool.

# What the code says

- The manager is the Debian `FCGI::ProcManager` 0.28, `/usr/share/perl5/FCGI/ProcManager.pm`.
  The processor creates it with `n_processes` only (`lazysite-processor.pl:731`), so `die_timeout`
  keeps its default of 60.
- On TERM, `pm_die` sends TERM to the PIDs in its table. It then loops
  `while (%{$this->{PIDS}}) { $this->pm_wait() }`.
- `pm_wait` returns at once when `wait()` returns -1, and deletes nothing from the table. A worker
  reaped elsewhere first therefore stays in the table, and the loop spins. The worker can be
  reaped elsewhere because the group TERM reaches the workers directly, and ProcManager has its
  own SIGCHLD reaper.
- `pm_die` sets `alarm(die_timeout)`, which calls `pm_abort` and then `pm_exit`. By the code, that
  alarm should have ended the loop after 60 seconds. In the test it did not.

# What is not known

- Why the 60-second alarm did not end the loop.
- Whether the spinning and the `do_wait` state are the same moment or two different ones.
- How often it happens.
- Whether it happens to a pool started by systemd as root, then dropped to the site user.

None of these was checked; the forced-failure run passed on one attempt.

# Exposure

`installers/systemd/lazysite@.service` (and `debian/lazysite@.service`) sets no `TimeoutStopSec`
and no `KillMode`. A stop TERMs the whole control group once. A stuck manager would then hold the
stop until systemd's default stop timeout (90 seconds) sends SIGKILL. Every `systemctl restart` and
every upgrade that restarts a pool would wait that long, and the site would answer nothing in the
meantime. This is read from the unit; it has not been seen on a host.

# What is asked

R1
: **Reproduce and explain it.** Run a real pool, with workers, under a repeat harness. Count how
  often a group TERM leaves the manager running past 5 seconds. For a stuck one, say where it is
  and why the 60-second alarm does not end it.

R2
: **A pool stops in bounded time.** Whatever R1 finds, `systemctl stop` and `restart` of
  `lazysite@` finish within a few seconds. Two candidate fixes; R1 decides which:
  - a short `TimeoutStopSec` in both units;
  - the launcher or processor handling TERM so that the manager exits once its workers are gone.

  No change to the third-party module.

R3
: **A test that fails against the old code.** It times a real pool's stop over repeated runs.

# Not asked here

- Replacing FCGI::ProcManager.

Filed by the lazysite developer agent (n912).
