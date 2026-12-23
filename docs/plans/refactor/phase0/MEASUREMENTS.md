# Phase 0 item 2: the measurements

`spec/MIGRATION.md` phase 0 item 2 lists what to measure. This file gives each item its
figure or its status, and sets it against the ceiling it is meant for. The rows used are in
`bench/results-c4.tsv`. The method of every row is in `tools/bench/phase0/README.md`.

## Where the figures come from

All figures come from the lab VM `aidev-lzp0-bench` (4 vCPU Xeon E5-2680 v3, 8 GB, Debian
13.8, perl 5.40.1, kernel 6.12.122, `nice -n 19`, engine 0.17.20) on 21 December 2026. The
bench's raw `results.tsv` (kept outside the repository, with the run logs) has 338 rows, on
lines 2 to 339, from four appended collections. This is how each row was assigned, from the
logs and from the one-minute load average each row carries. The rows used are in
`bench/results-c4.tsv`, which every figure below cites by run and item:

| Run | Lines of results.tsv | What it holds | Used |
|---|---|---|---|
| A: first run, no log kept | 2-94 | every stage except the surface pools: hooks, JSON, history commit, clocks, `ualarm`, counters, breaker, rate, dispatch, tripwire, differential, optree, deny-set, hit add-ons, the nine `needs-phase-1` rows; plus the first CGI page row and a failed `surfaces` row | Yes, for everything D lacks. `run-040959.log` prints these rows in its final table, and lines 2-94 are identical in the earlier collections kept outside the repository |
| B: run 040959 | 95-102 | the `surfaces` stage only: three CGI page rows, `surfaces` failed ("no pool worker found", `run-040959.log` line 10), and the derived rows | No: D supersedes it |
| C: run 041737 | 103-201 | surfaces and calibration; `surface.data` failed on both adapters (the request answered 404) | No: D supersedes it |
| D: run 043850 | 202-339 (138 rows) | surfaces (all ten, CGI and pool, no failure), cache hit, calibration with no extensions and with today's twenty, and the derived rows | Yes. This is the latest complete run |

So the rule is: a figure for a surface, the pooled cache hit, the calibration or a derived
ceiling is from **run D (043850)**. A figure for any other item is from **run A**, the only
run that carried those stages. The derived rows in D (`budget.*`, `ceiling.pooled_hit`,
`json.pp_over_xs_first_parse`) combine D's cache hit with A's mechanism rows.

Read these figures with three limits:

- One run each. The README asks for two runs that agree within the p95 spread. For the
  surface and calibration items runs B, C and D give three observations of the same CGI
  page row: mean CPU 410.1, 416.2 and 404.5 ms. The mechanism rows have one run.
- A row under about 5 us is a batch of calls. Its p95 is the p95 of batch means and
  understates the tail of single calls (README, "The results").
- The load average at the start of each stage was 0.33 to 0.82 in run A and 0.54 to 1.10 in
  run D, on a VM with four vCPUs. The VM is shared hardware, so the host's own variance is
  unknown. The isolation spike on a 2-vCPU VM shows how large that variance can be
  (`SPIKE-ISOLATION.md`).

## How fast this host is against the study host

The ceilings were set from a study host. Three rows compare the two:

| Row | This host | Study host or reference | Ratio |
|---|---|---|---|
| `calib.bench.render_cache_hit.ext0` (`tools/bench.pl`, unchanged, mean of 20, CGI wall) | 241.2 ms | 62.2 ms (the reference host, `docs/architecture/performance.md:326-328`) | 3.9 |
| `clock.monotonic` (mean) | 0.98 us | 0.13 us (RE-1) | 7.5 |
| `clock.thread_cpu` (mean) | 0.80 us | 2.1 us (RE-1) | 0.38 |
| `json.parse_first.pp` (mean, a 146,881-byte index) | 141.5 ms | 65 ms (D9, SM1552, a 60 KB index) | 2.2 (the index differs in size) |

The ratio is not one number: CPU-bound Perl runs about 4 times slower here, a vDSO clock read
7.5 times slower and a thread-CPU read 2.6 times faster. A ceiling set in microseconds on the
study host does not transfer by a constant factor. The calibration below uses this host's
figures against each ceiling as stated, and says so where the host difference could change the
verdict.

## 1. Per-surface CPU and RSS (run D)

Today's twenty extensions enabled (`app-offline` excluded, README). CPU in ms; RSS in kB.
Each surface: n=30 requests after 3 warm-up. Run D rows `surface.<name>.cgi.*` and
`surface.<name>.pool.*`.

| Surface | CGI CPU mean / p50 / p95 | CGI wall p95 | CGI RSS peak (mean) | Pool worker CPU mean / p95 | Pool relay children CPU mean | Pool wall mean / p95 | Pool RSS worker idle / after n |
|---|---|---|---|---|---|---|---|
| page | 404.5 / 388.3 / 511.4 | 520.2 | 27,950 | 13.74 / 15.53 | 0 | 14.21 / 15.91 | 33,910 / 36,860 |
| page-ref | 313.9 / 302.8 / 401 | 425 | 27,620 | 13.79 / 17.85 | 0 | 14.46 / 18.49 | 33,680 / 36,510 |
| page-signed-in | 607.3 / 585.5 / 732.8 | 739.4 | 27,910 | 56.31 / 73.72 | 0 | 60 / 80.37 | 33,880 / 36,820 |
| manager-page | 1,028 / 1,011 / 1,226 | 1,511 | 33,930 | 346.7 / 361.8 | 0 | 347.2 / 362.3 | 33,740 / 38,120 |
| manager-api | 837.1 / 835.9 / 1,037 | 1,046 | 36,050 | 13.38 / 20.1 | 688.7 | 701.4 / 951.7 | 33,890 / 36,070 |
| control-api | 808.4 / 788.8 / 1,058 | 1,084 | 36,070 | 11.49 / 15.63 | 812 | 824.8 / 987.5 | 33,930 / 35,900 |
| mcp | 590.5 / 585.1 / 703.4 | 710.5 | 33,870 | 9.84 / 12.6 | 537.7 | 637.8 / 891.4 | 34,020 / 35,830 |
| dav | 514.6 / 501.7 / 642.6 | 650.7 | 19,940 | 10.9 / 15.03 | 476 | 506.1 / 771.7 | 33,640 / 35,840 |
| data (`?csrf=1`) | 267.5 / 266.3 / 336.3 | 341.5 | 22,230 | 9.274 / 13.52 | 224 | 232.6 / 291.8 | 34,050 / 35,980 |
| odoo | 353.2 / 350.1 / 421.8 | 426.7 | 21,500 | 10.06 / 14.38 | 210.3 | 222 / 291.1 | 33,630 / 35,820 |

Pool master RSS is 37,100 to 37,270 kB on every surface (`pool.rss_master`). Children CPU is a
mean over the batch in 10 ms ticks, so it has no p50 or p95.

Status: measured, run D. Ceiling: none in the spec for a surface. The references quoted by
MODULE-SPEC 6.2 and CORE 5.15 are "page/pool 5.5 ms CPU", "81 modules, 210 ms CPU on page/cgi"
and "pooled cache hit 0.4-0.5 ms mean" (all `03 §1`, not in this repository). Against them:

- page/cgi: 404.5 ms CPU mean against 210 ms; 86 modules in `%INC` at exit against 81. The
  breakdown row says 6.0 ms Perl start, 244 ms compile of the processor and its modules, and
  160 ms for render, runtime requires and I/O.
- page/pool: 13.74 ms CPU mean against 5.5 ms.
- Pooled `manager-api`, `control-api`, `mcp`, `dav`, `data` and `odoo` are relays: the worker
  routes and a fresh perl child runs the CGI (README). Their pooled cost is the children
  column, 210 to 812 ms, which is 0.4 percent above the CGI CPU of the same surface for control-api and 7.5 to 40 percent
  below it for the others (dav 7.5, mcp 9, data 16, manager-api 18, odoo 40). The CGI-hit target
  of D2 remains to be set from the page row.
- Memory at 500 requests and across respawns was not measured (README, "Not measured at all").

## 2. The cost of loading extensions (run D, calibration)

| Row | No extensions (`.ext0`) | Today's twenty (`.ext20`) |
|---|---|---|
| `calib.bench-method.render_cache_hit` (CGI, wall mean of 20) | 353.1 ms (p95 443.4) | 389.2 ms (p95 463.6) |
| `calib.bench-surfaces.page.cgi` (median; p95 column holds p90) | 268.2 ms (317.2) | 373.3 ms (491.6) |
| `calib.bench-surfaces.page.pool` | 14.46 ms (16.01) | 14.73 ms (19.32) |
| `surface.page.cgi.cpu` (n=30 mean) | 338.8 ms (p95 431) | 404.5 ms (p95 511.4) |
| `surface.page.pool.cpu_worker` | 14.36 ms (p95 18.61) | 13.74 ms (p95 15.53) |
| `cache_hit.pool.cpu` | 11.14 ms (p95 13.52) | 13.15 ms (p95 19.54) |

The twenty extensions add about 66 ms CPU (mean) to a CGI page request, mostly in the
`config` phase of Server-Timing (70.1 ms with none, 152.9 ms with twenty). A pooled page
request shows no measurable change: +0.27 ms in the calibration median, -0.6 ms in the worker
CPU mean of the surface rows. A pooled cache hit costs 2.0 ms more CPU on average (11.14 to
13.15) and 6.0 ms more at p95 (13.52 to 19.54), with one run to go on.

## 3. The dispatch cost of an empty hook point (run A, `hook.*`)

Today has no ordered multi-handler hook point, so "empty" is today's memoised index read plus
an empty walk. Mean / p50 / p95 in us; n=1,500 (batch means).

| Row | Mean / p50 / p95 |
|---|---|
| `hook.empty.read_index_hit` | 11.4 / 9.55 / 22.05 |
| `hook.empty.page_sources` | 12.79 / 10.72 / 24.29 |
| `hook.empty.identity_providers` | 12.04 / 10.38 / 23.25 |
| `hook.empty.warm_endpoints` | 46.7 / 38.25 / 90.72 |
| `hook.empty.call_hook_unknown` | 52.39 / 38.49 / 96.81 |
| `hook.real.read_index_hit` (today's index, 4 extensions with hooks) | 11.43 / 8.14 / 25.8 |
| `hook.real.page_sources` | 24.22 / 19.78 / 49.46 |
| `hook.real.identity_providers` | 212.6 / 208.9 / 292.4 |
| `hook.real.warm_endpoints` | 158.6 / 142.3 / 207.6 |
| `hook.real.call_hook_declared` (module loaded; every gate check) | 330.8 / 326.9 / 399.9 |

Status: measured (today's mechanism). Ceiling: the `hot` class, 50 us per call of the
handler's own CPU (MODULE-SPEC 6.2). The memoised reads (p95 22 to 25 us) are within it. The
`call_hook` rows that read `lazysite.conf` on every call (p95 96.8 us unknown, 399.9 us
declared) are over it. They are today's per-call gate, which the registry replaces; they show
what the proposed dispatcher has to beat, not what it costs.

## 4. JSON: `Cpanel::JSON::XS` against `JSON::PP` (run A)

The index decoded is today's, 146,881 bytes (the plan's reference index is 60 KB).

| Row | XS mean / p50 / p95 | PP mean / p50 / p95 |
|---|---|---|
| `json.parse_warm` (module loaded, one process; n=400 XS, 40 PP) | 0.819 / 0.806 / 0.881 ms | 103.2 / 98.35 / 117.7 ms |
| `json.load` (require plus constructor, fresh perl; n=25 XS, 15 PP) | 8.539 / 8.961 / 11.09 ms | 31.14 / 28.72 / 54.56 ms |
| `json.parse_first` (first decode in a fresh perl; n=25 XS, 15 PP) | 2.101 / 2.174 / 2.775 ms | 141.5 / 125.2 / 229.7 ms |

`json.pp_over_xs_first_parse` is 67.35 (mean ratio; p50 57.59). A CGI request pays load plus
first parse: about 10.6 ms with XS and 172.6 ms with PP. Status: measured. Ceiling: none; it
bears on D9 (hard `Depends` on `Cpanel::JSON::XS`), which it supports: the ratio is 67 against
the 65 ms to 0.62 ms (105 times) of SM1552, and the absolute PP cost is 2.2 times the quoted one.

## 5. The history commit under `content.changed` (run A, D20)

`history.commit.wall`: n=60 (5 warm-up), `Lazysite::Git::commit_paths` of one changed page in a
301-file repository; 0 commits returned false. Mean 45.97 ms, p50 42.51, **p95 62.39 ms**.
`history.commit.cpu_children` (the git processes): mean 37.17 ms. Ceiling: `content.changed`
20 ms (MODULE-SPEC 6.2, D20). **Over, by 3.1 times at p95** (`budget.content_changed_history`
says OVER). D20 says "prefer a job if over" and to keep the guarantee of
`t/unit/lib/18-git-guarantee.t`. Not measured: a larger or colder repository, or a loaded
host. If the whole figure scaled with the 3.9 times CPU ratio of this host, the p95 would be
about 16 ms and under the ceiling. Whether git's process starts scale that way is not known,
so the row stands as over until it is measured on a host of the study host's speed.

## 6. Clock reads, counters, deadline (run A)

Mean / p50 / p95; n=1,500.

| Row | Figure | Spec figure and ceiling |
|---|---|---|
| `clock.monotonic` | 0.98 / 0.945 / 1.376 us | RE-1 and CORE 5.17: 0.13 us. 7.5 times over the study host |
| `clock.thread_cpu` | 0.80 / 0.808 / 0.876 us | RE-1: 2.1 us. Below it |
| `clock.process_cpu` | 0.82 / 0.831 / 0.90 us | none |
| `clock.times` | 0.95 / 0.946 / 1.025 us | not used (10 ms resolution); `clock.clk_tck` is 100 |
| `clock.empty_loop` | 0.063 / 0.059 / 0.070 us | the Perl loop's own cost |
| `counters.bare_call` | 0.170 / 0.129 / 0.353 us | |
| `counters.measured_call` | 4.24 / 4.14 / 5.091 us | |
| `counters.sampled_call` | 2.527 / 2.52 / 2.769 us | |
| `counters.overhead_measured` | 4.071 / 4.011 / 4.738 us | RE-1: "about 4.5 us". Within |
| `counters.overhead_sampled` | 2.358 / 2.391 / 2.417 us | RE-1: "about 0.3 us". **About 8 times over** |
| `ualarm.arm_cancel` | 2.235 / 2.024 / 3.668 us | none |
| `ualarm.fire_latency` (a 5 ms timer in an idle `select`; n=60) | 308.9 / 300.2 / 493.1 us | none; a deadline inside a CPU loop was not measured |

Status: mechanism-only (stand-in wrappers, not core's dispatcher). The sampled form stays at
2.4 us because the wall clock is read on every call (RE-1 says so) and costs 0.98 us here, plus the counter
updates; the 0.3 us in the spec assumed the 0.13 us read. Against the `hot` ceiling of 50 us
the sampled overhead is 4.7 percent and the measured one 8.1 percent.

## 7. Core dispatch cost, P-13 (run A, `dispatch.*`)

Mean / p50 / p95 in us; n=1,500.

| Part | Figure |
|---|---|
| `dispatch.ctx_construct` | 3.307 / 2.572 / 5.963 |
| `dispatch.when_eval` (ten prefixes) | 1.265 / 1.207 / 1.476 |
| `dispatch.storage_nonempty_stat` | 2.075 / 2.063 / 2.393 |
| `dispatch.clock_and_counters` | 5.16 / 4.412 / 9.758 |
| `dispatch.breaker_slot_read` | 2.593 / 2.29 / 4.769 |
| `dispatch.mock_total` (the five in sequence, one handler) | 14.82 / 13.39 / 21.67 |
| `budget.hot_class_core_share` (total p95 plus the sampled-call counter overhead p95; derived, run D) | 24.09 (p95) |

Status: mechanism-only; a floor (no ordering, `on-error` or real context services). P-13 keeps
core's cost apart from the module's 50 us `hot` ceiling, so there is no ceiling for it. For
reference the floor is 48 percent of 50 us at p95. The real dispatcher is `needs-phase-1`.

## 8. The breaker slot file and `$ctx->rate` (run A)

Mean / p50 / p95 in us.

| Row | Figure | Note |
|---|---|---|
| `breaker.read_unchanged` | 2.383 / 2.289 / 2.96 | one `stat`, n=1,500 |
| `breaker.read_after_change` | 4.597 / 4.612 / 5.063 | |
| `breaker.flush_delta_pool` | 8.16 / 7.361 / 11.65 | handle kept open |
| `breaker.flush_delta_cgi_open` | 20.95 / 18.89 / 30.87 | fresh handle |
| `breaker.cgi_first_touch_read` (n=80 fresh perls) | 119.6 / 96.26 / 246.3 | page cache warm |
| `breaker.cgi_first_touch_flush` (n=80) | 69.92 / 50.57 / 163.8 | |
| `rate.keyed_hash` | 15.66 / 15.15 / 22.73 | |
| `rate.hit` | 20.71 / 12.98 / 40.73 | handle kept open |
| `rate.hit_cgi_open` | 30.19 / 25.05 / 64.64 | fresh handle |

Status: mechanism-only (the real file and contention are `needs-phase-1`). `$ctx->rate`:
MODULE-SPEC 8.5 estimates "tens of microseconds per `hit`"; 20.7 us mean and 40.7 us p95 are
within that. The breaker slot file under CGI: a request that made a module call pays a first
read and an end-of-request flush, 119.6 + 69.9 = 189.5 us mean (p95 values add to 410 us).
CORE 5.17 states no ceiling. Against the 300 us `post` ceiling the flush alone (mean 69.9 us,
p95 163.8 us) is within; against a CGI request of 400 ms CPU the flush alone is 0.017 percent
and the read plus flush (189.5 us) is 0.05 percent.

## 9. The tripwire (run A)

Mean us per overridden call, bare against overridden, a `Lazysite::Mod::` frame found at the
named depth; n=1,500.

| Op and depth | Bare | Overridden | Added |
|---|---|---|---|
| `open`, depth 3 | 34.15 | 38.08 | 3.93 (p50 8.03, p95 20.19) |
| `require`, depth 3 | 0.134 | 2.888 | 2.75 |
| `open`, depth 25 | 10.18 | 21.1 | 10.92 |
| `require`, depth 25 | 0.113 | 9.326 | 9.21 |
| a refused `open` (stack walk, die, catch) | | 1.343 | |

Status: mechanism-only. The `open` bare cost differs between depths (34.15 and 10.18 us), so
the `added` rows of `open` carry the noise of the bare row; `require` is clean: 2.75 us at
depth 3, 9.21 us at depth 25. No ceiling is stated for the tripwire; it is per overridden
call. The other ten overridden ops run the same walk (README). Phase 0 also owes "tests each
override on perl 5.40" (MODULE-SPEC 17.2): the benchmark does not do that, and no row says so.

## 10. The `page.output` differential check (run A)

`page_output.differential.{5,20,100}kb`, regex stand-in, n=600, mean / p50 / p95:

- 5 KB: 595.6 / 483 / 1,079 us
- 20 KB: 1,651 / 1,628 / 1,792 us
- 100 KB: 8,133 / 8,065 / 8,453 us

Status: mechanism-only; a lower bound (the real check also sanitises). It scales at about 80
us per KB. Ceiling: P-13 gives core's per-page work no number. The `warm` class aggregate per
point is 5 ms (MODULE-SPEC 6.2); a 100 KB page costs 8.1 ms before the sanitiser. Core budgets
are outside the module's aggregate, so this is not a breach, but P-13 needs a number: this is
the item that most needs one. The real check is `needs-phase-1` (`page_output.differential_real`).

## 11. The load-time optree re-walk, MODULE-SPEC 17.1 (run A)

`optree.*`, by-name walk of the 60 payload libraries of `lib/Lazysite/Remap.pm` and the
extensions (108,940 ops in all, 60 files, n=60):

| Row | Mean / p50 / p95 |
|---|---|
| `optree.walk_median` | 1.738 / 1.021 / 4.351 ms |
| `optree.walk_first` (cold) | 2.051 / 1.315 / 5.209 ms |
| `optree.walk_per_op` | 1,084 / 908.9 / 1,783 ns |
| `optree.compile` (`require` in a fresh perl) | 49.16 / 52.92 / 94.33 ms |

Status: mechanism-only for the by-name walk; `optree.walk_at_load` (with the argument checks)
is `needs-phase-1`. `lint-spike.pl` (`SPIKE-LINT.md`) now runs the walk with the checks that
can be written against today's code; it compiled and walked the 60 files in 1,954 ms in total
(compile included), on ai-dev, not on the bench host, so it is not comparable with this table.
Ceiling: the walk's cost is part of the module's compile budget `compile_cpu_ms`, capped at 30
(MODULE-SPEC 11.1 PB-1). The walk median (1.74 ms mean, 4.35 ms p95) is within it. The compile
row is not: these files compile in 49.16 ms on average, p95 94.33 ms, over the 30 ms cap. That
row is wall time of a `require` in a fresh perl, including the engine modules each file loads;
the cap is CPU of the module's own compile, so the two are not the same quantity and this is a
warning, not a breach.

## 12. The deny-set `stat` at 100,000 files (run A)

Mean / p50 / p95 in us; n=1,500; dentries cached.

| Directory size | Present | Absent |
|---|---|---|
| 1,000 | 2.623 / 2.503 / 3.316 | 1.675 / 1.651 / 1.945 |
| 10,000 | 2.212 / 2.126 / 2.766 | 1.492 / 1.472 / 1.665 |
| 100,000 | 2.584 / 2.5 / 3.289 | 1.533 / 1.494 / 1.748 |

Status: mechanism-only. The cost does not grow with the directory size on this filesystem
(ext2/ext3 on a disk, 100,000 files created in 5.4 s). Not measured: a cold dentry cache
(needs root). The `stat` is one of the three added works of the hit path; see item 13.

## 13. The cache hit with every mechanism, against its ceiling (CORE 5.15)

| Row | Figure |
|---|---|
| `cache_hit.pool.cpu` (run D, n=300, `GET /p0-ref`, anonymous, one worker, today's twenty extensions) | mean 13.15, p50 11.79, **p95 19.54 ms** |
| `cache_hit.pool.cpu.ext0` (no extensions) | mean 11.14, p50 10.61, p95 13.52 ms |
| `cache_hit.pool.wall` / `.wall.ext0` (mean) | 15.22 / 11.7 ms |
| `hit_addons.stat_flags_json`, `stat_decision_file`, `ten_prefix_check` (run A, mean us) | 2.004, 1.962, 1.094 |
| `hit_addons.total_p95` (with the deny-set stat at 100,000) | 0.007367 ms |
| `ceiling.pooled_hit` (derived, run D) | 19.542 + 0.007 = 19.550 ms against 1.2 times 19.542 = **23.451 ms: within** |

The ceiling is "at most 1.2 times today's pooled hit". The added work the section lists, taken
alone, is 7.4 us at p95, which is 0.04 percent of today's hit: within, by a wide margin. This
is a floor: the decision file's parse, the visitor-token page and the 403 path for a deny-set
hit are not in it, and the hit with every mechanism enabled is `needs-phase-1`
(`cache_hit.all_mechanisms`).

The baseline is the finding. The plan's reference for a pooled hit is "0.4-0.5 ms mean"
(MODULE-SPEC 6.2). Today's pooled page request here costs 13.15 ms CPU even when the cache file
exists (the note: "cache file beside the page: yes"). The calibration run reports Server-Timing
phases for a pooled page: `config` 12.1 ms, `identity` 0.2 ms, other 1.2 ms, `render` 1.0 ms
(`calib.bench-surfaces.page.pool.ext0`, median total 14.46 ms). The configuration phase makes
up most of the request. That is the defect filed as SM1622
(`docs/feature-requests/SM1622-a-pooled-cache-hit-spends-12-ms-in-its-config-phase.md`; the fix,
commit 3c2659c9b, is on main and an ancestor of bd8b29e0b): the store-fault gate decoded `groups-settings.json` on every request, and
the worker now holds the verdict by the file's identity. Its probe, 50 requests, took the config
phase from 10.76 to 1.12 ms and the hit from 12.32 to 2.60 ms. **The figures in this file are of
the engine before that fix** (0.17.20; SM1622 names main 4264d9491 for the bench run; the run
logs say "commit unknown"). The bench was run again on the fixed engine on 23 December 2026:
section 17 has the new baseline.

With the pre-fix baseline, 1.2 times today's pooled hit is a ceiling of 16.2 to 23.5 ms, far
above what a hot path reading one decision file needs, and the ceiling is met by construction.
With a baseline near the probe's 2.6 ms it would be near 3 ms, and the added work of 7.4 us
would still be within it. Which baseline P-1 uses is a revision (see `../PHASE-0-REPORT.md`).
The CGI hit's target is set by
phase 0 (D2): today's CGI page request costs 404.5 ms CPU mean and 511.4 ms at p95 (run D), of
which 244 ms is compile.

## 14. The `page.output` differential and other `needs-phase-1` rows (run A)

Nine rows have status `needs-phase-1`, each naming what stands in for it:

| Row | Stand-in measured above |
|---|---|
| `core_dispatch.real` | item 7 |
| `counters.real` | item 6 |
| `tripwire.real` | item 9 |
| `optree.walk_at_load` | item 11 (and `lint-spike.pl`) |
| `page_output.differential_real` | item 10 |
| `breaker.slot_real_under_cgi` | item 8 |
| `rate.real` | item 8 |
| `cache_hit.all_mechanisms` | item 13 |
| `crossing.isolation` | measured separately by the isolation spike, with stand-in modules: `SPIKE-ISOLATION.md` |

## 15. Calibration of the proposed budgets (MODULE-SPEC 6.2)

| Ceiling (proposed, D6) | Measured on this host | Verdict |
|---|---|---|
| `hot`: 50 us per call, handler CPU | core's floor 24.09 us p95 (item 7); handler cost not measured | core's floor within; handlers need phase 1 |
| `post`: 300 us | breaker flush 163.8 us p95 (item 8) | within |
| `warm`: 200 us to 2 ms, aggregate 5 ms | differential check 1.08 ms (5 KB) to 8.45 ms (100 KB) p95 (item 10), core's own | core budget; the 100 KB case exceeds 5 ms |
| `cold`: 300 us to 50 ms | no cold handler measured | no figure |
| `background` `content.changed`: 20 ms | history commit 62.39 ms p95 (item 5) | **over** |
| `compile_cpu_ms`: 30 | walk 1.74 ms mean; module compile 49.16 ms wall (item 11) | walk within; compile unmeasured as CPU |
| Pooled hit: 1.2 times today's (CORE 5.15) | added work 7.4 us; ceiling 23.451 ms (item 13) | within, and loose |
| RE-1 clock cost (CORE 5.17) | monotonic 0.98 us, thread CPU 0.80 us, sampled overhead 2.36 us (item 6) | monotonic and sampled overhead over the stated figures |
| `$ctx->rate`: tens of us (8.5) | 20.71 us mean | within |
| Crossing: 6 ms p95 (P-13) | not on this host; see `SPIKE-ISOLATION.md` | over, in the spike |

## 16. Items not measured

- The vhost template check of CORE 5.15 on Apache and nginx has been run since (MIGRATION
  phase 0 item 5; result in `VHOST-CHECK.md`). The isolation spike has been run on a
  Hestia host since (MODULE-MAP U-14; result in `HESTIA-U14.md`). The Hestia vhost templates
  are not run.
- The nine `needs-phase-1` rows (item 14).
- Request mix, fleet pool status, memory at 500 requests, a trivial FastCGI echo for the
  transport share of a hit (README, "Not measured at all").
- A cold dentry cache for the deny-set; a deadline landing inside a CPU loop; contention on
  the slot file and the rate bucket.
- A second run of the mechanism stages, to check them against the p95 spread.

## 17. The re-run on the engine after SM1622 (23 December 2026)

Sections 1 to 15 are of the engine before the SM1622 fix. The whole of
`tools/bench/phase0/run.sh` was run again, twice, on the same VM (`aidev-lzp0-bench`), from main
at 1d513962e (0.17.21, which has the fix), with the default `--n 30`. Run 1 started at 06:10 UTC
at a 1-minute load of 0.60, run 2 at 06:26 UTC at 0.63. Each run gave 156 `measured` rows, 52
`mechanism-only`, 9 `needs-phase-1`, 2 `info`, none `failed` or `skipped`. The rows are
`bench/results-main-1d513962e-run1.tsv` and `-run2.tsv`; the "before" column is run D
(`bench/results-c4.tsv`). Figures are mean / p95.

The pooled hit and the pooled page, ms CPU unless said:

| Row | Before | Run 1 | Run 2 |
|---|---|---|---|
| `cache_hit.pool.cpu` (today's extensions) | 13.15 / 19.54 | 3.695 / 5.941 | 3.436 / 3.842 |
| `cache_hit.pool.wall` | 15.22 / 20.95 | 4.326 / 6.607 | 4.012 / 4.476 |
| `cache_hit.pool.cpu.ext0` (no extensions) | 11.14 / 13.52 | 3.270 / 4.893 | 3.511 / 4.378 |
| `surface.page.pool.cpu_worker` | 13.74 / 15.53 | 3.800 / 5.588 | 3.863 / 5.025 |
| `surface.page-ref.pool.cpu_worker` | 13.79 / 17.85 | 3.836 / 5.620 | 4.260 / 5.672 |
| `calib.bench-surfaces.page.pool.ext0` (median / p90, wall) | 14.46 / 16.01 | 4.050 / 4.701 | 3.844 / 4.233 |
| `calib.bench-surfaces.page.pool.ext20` (median / p90, wall) | 14.73 / 19.32 | 5.539 / 6.609 | 4.149 / 4.559 |
| `ceiling.pooled_hit` (hit p95 plus added work) | 19.55 | 5.953 | 3.854 |

The calibration tool's Server-Timing phases for a pooled page with no extensions were `config`
1.9 ms, `identity` 0.1 ms, other 1.2 ms, `render` 0.8 ms in run 1 (`config` was 12.1 ms before).

What the two runs show:

- The pooled hit is now 3.4 to 3.7 ms CPU mean. That is the baseline for P-1's "1.2 times
  today's pooled hit" on this host: a ceiling of 4.6 to 7.1 ms at p95 from these two runs,
  against 23.5 ms before. The added work of the listed mechanisms (12 us at p95 in both runs)
  is within it.
- The two runs agree on the mean to within 0.3 ms and differ at p95 (5.941 against 3.842 ms),
  sixteen minutes apart on the same VM. A ceiling taken from one run's p95 would move by that
  much with the run.
- The mean is above the SM1622 probe's 2.60 ms. The probe timed 50 requests of `/` by
  Server-Timing; this row is worker CPU by `schedstat` over 300 requests of `/p0-ref`. They are
  different measures and I did not reconcile them.
- At the host's 3.9 times ratio the spec's 0.4 ms would be about 1.6 ms here. Today's hit is
  still about twice that.
- With no extensions the hit is not measurably cheaper in these runs (3.27 and 3.51 ms against
  3.70 and 3.44 ms): the 2.0 ms the extensions added before the fix (section 2) does not show
  now.

The history commit (item 5) on the same two runs: `history.commit.wall` 41.97 / 59.07 ms and
49.72 / 70.03 ms, against 45.97 / 62.39 ms before. It is still over the 20 ms `content.changed`
ceiling on this host. This VM is the same host as before, so the re-measurement N3 asks for (a
host of the study host's speed) has not been made.

The other surfaces are in the two files and are not tabled here. Two of them:
`surface.page.cgi.cpu` 404.5 / 511.4 before, 413.7 / 480.3 and 417.5 / 479.6 now;
`surface.manager-page.pool.cpu_worker` 346.7 / 361.8 before, 378.3 / 482.6 and 374.9 / 528.6
now. I did not look for the cause of the higher manager-page p95.

The mechanism stages ran a second and a third time with these runs. Selected rows, us:

| Row | Before | Run 1 | Run 2 |
|---|---|---|---|
| `dispatch.mock_total` | 14.82 / 21.67 | 18.07 / 29.70 | 14.55 / 22.73 |
| `counters.overhead_sampled` | 2.358 / 2.417 | 2.701 / 3.043 | 2.412 / 2.941 |
| `counters.overhead_measured` | 4.071 / 4.738 | 5.916 / 5.971 | 4.384 / 5.465 |
| `clock.monotonic` | 0.980 / 1.376 | 1.101 / 2.017 | 1.055 / 1.983 |
| `rate.hit` | 20.71 / 40.73 | 14.51 / 19.29 | 15.31 / 17.40 |
| `tripwire.require.added.depth25` | 9.213 / 9.526 | 14.57 / 19.57 | 9.411 / 9.783 |
| `tripwire.open.added.depth3` | 3.929 / 20.19 | 12.55 / 32.04 | 3.105 / 1.941 |
| `denyset.stat_present.100000` | 2.584 / 3.289 | 2.609 / 3.070 | 2.245 / 2.516 |
| `page_output.differential.100kb` | 8133 / 8453 | 8360 / 8715 | 9563 / 13470 |

Run 1's mechanism rows are higher than the other two in several places (the dispatch total,
the measured counter overhead, the tripwire at depth 25). Against the ceilings of section 15:
the hot-class floor (`budget.hot_class_core_share`) was 32.75 and 25.67 us against 50 us, and
`rate.hit` stayed in the tens of microseconds. `tripwire.open.added.depth3` is not a stable
row (its bare and override forms each vary more than their difference), and the 100 KB
differential check reached 13.5 ms at p95 in run 2. I did not re-derive the other verdicts of
section 15 from these runs.
