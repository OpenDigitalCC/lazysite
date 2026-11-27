---
id: SM1496
title: "SM1496: the performance gate checks counters"
subtitle: "The gate holds what a request starts and loads, per surface: processes started, failed stat calls, modules loaded and CPU. A baseline file records them, and a counter above it fails the gate by name. Row 1 of ruling 290; item 9 of the n876 plan."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-27
raised-by: "the n876 report (ruling 288), filed as row 1 of ruling 290"
area: performance
status-note: "SHIPPED (PENDING) on n878: tools/bench-surfaces.sh --counters [--check|--baseline], run by tools/bench.pl --check; dist/config/bench-counters-baseline.json, taken on main 7be369403. Tools and tests only; no engine code. t/tools/777, 778."
---

# What happened

n876 measured where a page's second goes on the shared dev host and found that wall time cannot hold
a gate there: a pooled request of 9.5 ms had a p90 of 61 ms, and a CGI page took 290-320 ms where the
repository documents 44-72 ms. What does not move with the load average is what a request starts and
loads: a cached CGI page makes one `execve`, 728 failed `stat` calls and opens 81 modules; a pooled
one makes none of the three. A change that puts a process or a module back on the hot path is
visible in those figures on any host, in one run.

Until now the gate (`tools/bench.pl --check`) held timings it only reported (SM342) and a handful of
work counters about log reads and the size of the users tool. It held nothing about the surfaces a
visitor and an operator reach. SM1144's bench measured them per phase but its report was never a gate.

# What shipped

`tools/bench-surfaces.sh --counters` builds the bench's throwaway site, sends single requests, one
after another, to seven surfaces and records four counters for each:

| Surface | Path | What it is |
|---|---|---|
| `page` | `cgi`, `pool` | an anonymous cached page, as a CGI process and as a pool worker answers it |
| `page-signed-in` | `cgi` | the same page behind the auth wrapper with a session cookie |
| `manager-page` | `cgi` | `/manager/`, behind the wrapper |
| `manager` | `cgi` | the manager API's `whoami` with a session cookie |
| `control-api` | `cgi` | the same call carrying the operator's token (Basic, `lzs_`) |
| `odoo` | `cgi` | the Odoo endpoint's `?csrf=1`, no Odoo call |

| Counter | Taken from | Gate |
|---|---|---|
| `execs` | strace: successful `execve` calls (processes started) | exact |
| `failed_stats` | strace: `stat`, `lstat`, `newfstatat`, `statx` calls that returned an error | exact |
| `modules` | strace: distinct `.pm` files opened. A pooled request counts those loaded after the worker's first request | exact |
| `cpu_ms` | user plus system CPU, the median of N requests (a pool: the least of at least five requests' on-CPU time, from `/proc/PID/schedstat`) | the baseline plus 40 per cent and 5 ms |

The CPU is taken in its own untraced run, because tracing changes it. The pool is started twice, once
plain for the CPU and once under strace for the three counts; the launcher's engine root is a
throwaway copy (the launcher answers 503 from a source tree that is not installed, and a mark in the
engine root is how it runs one), so nothing is written to the tree.

The baseline is `dist/config/bench-counters-baseline.json`: the counters per surface, the margins, and
the host, perl and date it was taken on. `tools/bench-surfaces.sh --counters --check` compares a run to
it and exits 1 when a counter is above its baseline by more than its margin, naming the surface and the
counter and the way to re-baseline. `tools/bench.pl --check`, which the release gate and
`handoff --release` run, runs it too. A counter that is lower than the baseline is reported, so the
change that lowered it re-baselines in its own commit; `--counters --baseline` refuses to write a
baseline that is higher than the old one unless `--accept-regression` says the rise is meant (the
SM327 rule, kept).

It runs in one CPU at nice 19 (the SM1144 wrapper) and takes about a minute on a loaded host.

## What it will not do

No counter is ever passed by default:

- Without strace, or where the kernel refuses it, `execs`, `failed_stats` and `modules` are
  SKIPPED and named in the output (`SKIPPED execs (every surface): strace is not installed on this
  host`); `cpu_ms` is still checked. A baseline is refused where a counter is skipped.
- A surface that does not answer 200 (a pool that did not start, a login that failed, a missing
  page) is an error of the run, naming the surface, not a small count.
- A trace with no process start in it is an error: its counts would be false zeros.
- A surface in the baseline that this run did not measure, and a surface in the run that has no
  baseline, are each named as NOT CHECKED.
- A host that cannot pin to one CPU (no `taskset`) is refused by the wrapper as before; `bench.pl
  --check` prints `perf counters: SKIPPED` for it, never a pass.

# Rows 2 and 3

The baseline is the engine as it is on main 7be369403. Rows 2 and 3 of ruling 290 move counters down
(the manager and control API starting no second program; the identity relay); each re-baselines on its
own branch with `tools/bench-surfaces.sh --counters --baseline`.

# Security register

None. Tools and tests only; nothing a visitor can reach and no engine code.
