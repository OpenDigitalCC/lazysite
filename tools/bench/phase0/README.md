# Phase-0 measurements

What `docs/plans/refactor/spec/MIGRATION.md` phase 0 item 2 asks to be measured, for the
items that do not need the refactored code. One command, one results file.

## Run it

On a quiet Debian 13 VM (4 vCPU), as an ordinary user, from a checkout of the commit to
measure:

    tools/bench/phase0/run.sh --out ~/p0-results

It re-runs itself at `nice -n 19` (and `ionice -c3` when present), installs the checkout
with `install.pl --mode provision` into a new directory under `/var/tmp`, measures, and
removes that directory (`--keep` keeps it). `--n 100` raises the requests per surface for a
figure to quote. `--items surfaces,today,mech,calib` selects stages. `--self-test` compiles every
helper, stages the checkout and asks `install.pl --dry-run` for its plan, and runs each
mechanism once with no timing kept; it needs no site and writes no results.

Needs: perl 5.40 and the checkout's own dependencies; `git` for the history item;
`libfcgi-perl` and `libfcgi-procmanager-perl` for the pool (without them the pool rows say
`skipped`); `libcpanel-json-xs-perl` for the XS rows (the script does not install it; absent
means a `skipped` row and the JSON::PP rows only); `libdbd-sqlite3-perl`, `libyaml-pp-perl`
for the `data` surface. About 0.5 GB of disk on a disk filesystem for the deny-set item
(below 1 GB free it is skipped; on tmpfs it warns). No item needs root, so no step is skipped
for lack of it.

Bounds: stage timeouts 3, 10, 5, 7 and 5 minutes (30 minutes in the worst case; a normal run is
about 10 to 15). Nothing runs in parallel; the pool has one worker.

## The results

`results.jsonl` (one object per line) and `results.tsv` in the output directory:
`item, status, n, mean, p50, p95, unit, warmup, reps, note`, and the host facts (kernel, CPU
model, vCPUs, memory, load average at start, nice value, perl, Debian version, clocksource,
filesystem of the work directory, commit and version). `status` is one of `measured`,
`mechanism-only`, `needs-phase-1`, `skipped`, `failed`. `n` is the number of repetitions the
statistics are over. A repetition under about 5 us is a batch of calls and the repetition is
the batch mean, so p95 of such rows is the p95 of batch means and understates the tail of
single calls. The mean and p95 are the figures to compare with a ceiling; `p0-summary.pl`
adds the comparison rows (`ceiling.*`, `budget.*`).

## Items

Warm-up and repetitions are in each row. "today" means the engine code of this commit.

| Item (rows) | Status | Method | Shows | Cannot show |
|---|---|---|---|---|
| `surface.<name>.cgi.cpu`, `.rss_peak`, `.wall` for page, page-ref, page-signed-in, manager-page, manager-api, control-api, mcp, dav, data, odoo | measured | The installed site with all extensions but `app-offline` enabled. One fresh perl per request, `P0Rss` (via `PERL5OPT`) writes the process CPU clock and `VmHWM` at exit. 3 warm-up requests, `--n` (30) measured. The first request's CPU is in the note. | CPU and peak RSS of one CGI request per surface, today | Anything but a loopback client with no web server in front; request mix; a request that ends by `_exit` writes no line |
| `surface.<name>.pool.cpu_worker`, `.cpu_children`, `.wall`, `.rss_worker_idle`, `_after_first`, `_after_n`, `.rss_master` | measured | One pool (the engine's launcher, one worker, front door on) per surface; requests over the unix socket one at a time. Worker CPU from `/proc/PID/schedstat` across each request; relay children from the worker's `cutime`+`cstime` over the batch (10 ms ticks, mean only); RSS and `smaps_rollup` (Pss, private) from `/proc`. | Pool CPU and RSS per surface, with the relay cost split out | Memory at 500 requests or across respawns; the pool runs the checkout's engine tree on the installed docroot |
| `surface.page.cgi.breakdown` | info | Perl start (`perl -e 1`, mean of 40), compile of the processor (`perl -c`, mean of 10, children-time ticks of 10 ms), and the remainder, with the `%INC` count at exit | Where the CGI page CPU goes | Per-module compile cost |
| `cache_hit.pool.cpu`, `.wall` | measured | `GET /p0-ref` (a 4 KB page) after a miss and 20 warm-up requests, `--hit-n` (300) measured, worker CPU by schedstat. The note carries the miss cost, whether the cache file exists, and 1.2 x p95 | Today's pooled hit: the baseline of the CORE 5.15 ceiling | The hit with the new mechanisms (needs phase 1); transport versus engine split (03 phase-0 item 4 needs a trivial FastCGI echo, not written here) |
| `hook.empty.*`, `hook.real.*` | measured | Today's `Lazysite::Extensions::Hooks` consumers (`read_index`, `page_sources`, `identity_providers`, `warm_endpoints`, `call_hook`) over an index that declares nothing and over today's real index; 300 warm-up, up to 1,500 repetitions | The cost of a hook point nobody declared, and of today's per-call gate (`call_hook` reads `lazysite.conf` each call) | The proposed dispatcher; today has no ordered multi-handler hook point, so "empty" is the memoised index read plus an empty walk |
| `json.parse_warm.{xs,pp}`, `json.load.{xs,pp}`, `json.parse_first.{xs,pp}` | measured | Decode of today's registry index, repeated to 60 KB when smaller (the note says which); warm in one process, and cold in 15 to 25 fresh perls (require, then first decode) | Load and parse cost of `Cpanel::JSON::XS` against `JSON::PP` at that size; absent XS is a `skipped` row | The size of the registry after the refactor, which is a guess |
| `history.commit.wall`, `.cpu_children` | measured | `Lazysite::Git::commit_paths` of one changed page in a 301-file repository after `init`; 5 warm-up, 60 measured; compared to the 20 ms `content.changed` ceiling | What a content save pays for history today (D20) | A larger or colder repository; a commit on a loaded host |
| `clock.*` | measured | `clock_gettime` monotonic, thread CPU and process CPU, `times`, an empty sub; Perl call included | The RE-1 read costs on this host against 0.13 us and 2.1 us | Nothing beyond the host's clock |
| `ualarm.arm_cancel`, `ualarm.fire_latency` | mechanism-only | Arm and clear a timer; latency of a 5 ms timer interrupting a `select` sleep, 60 repetitions | Cost to arm per call; delivery latency when idle | A deadline landing inside a CPU loop (needs a busy loop; not run) |
| `counters.*` | mechanism-only | A wrapper doing the RE-1 reads and the RE-2 hash counters, and the 1-in-16 sampled form, against a bare call | The wrapper overhead per call | The real dispatcher's window flush |
| `dispatch.*`, `dispatch.mock_total` | mechanism-only | The P-13 parts as stand-ins (context hash, `when` check with ten prefixes, one stat, counters, breaker stat), alone and in sequence | A floor for core's per-handler cost | Ordering, on-error handling, the real context services, the handler itself |
| `breaker.*` | mechanism-only | A fixed-slot file of 500 64-byte slots as CORE 5.17 describes: stat when unchanged; positioned read; flock read-add-write; the same with a fresh handle; first touch in 80 fresh perls (the CGI case) | The cost of the slot file in the pool and under CGI, page cache warm | Cold disk; contention between processes; the real file |
| `rate.*` | mechanism-only | The MODULE-SPEC 8.5 bucket: keyed hash, flock, positioned read, sliding-window estimate, positioned write; handle kept open and fresh | Cost per `hit` against "tens of us" | `max_keys` collisions, contention |
| `tripwire.*` | mechanism-only | `CORE::GLOBAL::open` and `require` overrides walking `caller()` for a `Lazysite::Mod::` frame, bare against override at stack depth 3 and 25, and a refused call | The stack walk per overridden call | The other ten overridden ops (same walk); core's own-call flag handling beyond one lexical test |
| `page_output.differential.{5,20,100}kb` | mechanism-only | Regex counts of script elements, event attributes and URL schemes before and after, refuse if any rose | A lower bound for the S-8 differential check by page size | The sanitiser; a real HTML parse |
| `optree.*` | mechanism-only | In fresh perls, `B::walkoptree` over every named sub of `lib/Lazysite/Remap.pm` and each extension payload lib, refused ops by name from 17.1; median of 20 walks; compile time beside it | Walk cost per file and per op; raw by-name hit counts for the false-positive spike (item 6) | The argument checks of 17.1 (non-constant `require`, `entersub` names, `ENV`); file-level code outside subs; extension `.pl` scripts |
| `denyset.stat_present.N`, `.stat_absent.N` for 1,000, 10,000 and 100,000 | mechanism-only | Files named by a 32-hex key in one directory, future mtimes; stat of a present and an absent name, dentries cached | `stat` cost against directory size on this filesystem | A cold dentry cache (dropping caches needs root) |
| `hit_addons.*`, `ceiling.pooled_hit` | mechanism-only | One stat of `flags.json`, one of the decision file, ten prefix compares, plus the deny stat; summed at p95 and set against 1.2 x today's pooled hit | Whether the stated added work alone fits the ceiling | The decision file's parse, the visitor-token page, the real hit path |
| `budget.*`, `json.pp_over_xs_first_parse` | derived | `p0-summary.pl` sets measurements against the MODULE-SPEC 6.2 ceilings | Calibration inputs for D6 | |

## Needs phase 1 code

These rows are written with status `needs-phase-1` and a note naming what stands in for them:
core dispatch with the real context (P-13), the counters inside the real dispatcher, the
tripwire installed by core, the load-time optree walk with its argument checks, the real
`page.output` differential and sanitiser, the real breaker slot file under CGI, the real
`$ctx->rate`, the hit with every mechanism enabled, and the isolation crossing (the phase-0
isolation spike, on a lab host with root, is a separate piece of work and not in this script).

## Reading the numbers

Run on a quiet VM; the load average at start is in the host facts. Compare p50 and p95, not
means alone, and repeat the run once: two runs that disagree by more than the p95 spread
mean the host was not quiet. The `mechanism-only` rows are floors written from the spec's
description; they say a mechanism cannot be cheaper than that, not what it will cost. Not
measured at all: request mix, fleet pool status, memory at 500 requests (03 phase-0 items 1
to 3, 8, 9), the compiled-executor spikes, the isolation spike and the test classification.

Each surface and each adapter runs in its own `eval`: a failure is a `failed` row with the
error text in the note, and the run goes on. When a pool fails, the launcher command line,
its state and the last 40 lines of its stderr are printed (in the run log). `install.pl` exit
4 means "installed, and the health check finds the site not serviceable"; the run prints the
check's lines and carries on.

## Calibration (`--items calib`)

`p0-calib.pl` separates the host, the extensions and the method when a figure disagrees with the
plan's reference (performance.md:326-328: plain CGI cache hit 62.2 ms, pooled 0.4 ms, mean of 50).
It runs the repo's own benchmarks unchanged and our method, with no extensions enabled (`ext0`)
and with today's set (`ext20`; the scratch site's `extensions:` block is rewritten and the hook
index rebuilt, then restored):

- `calib.bench.render_cache_hit.ext0`, `.render_miss.ext0`: `perl tools/bench.pl`, as it is. It
  builds its own fixture site (no extensions) and cannot be pointed at another, so it has no ext20 row.
- `calib.bench-method.render_cache_hit.<ext0|ext20>`: bench.pl's method (2 warm-up, 20 runs of the
  processor, `DOCUMENT_ROOT`, `REDIRECT_URL=/index`) on the scratch site.
- `calib.bench-surfaces.page.<cgi|pool>.<ext0|ext20>`: `tools/bench-surfaces.sh --docroot SCRATCH
  --socket POOL --n 20 --surface page --json`, unchanged, with a one-worker pool of its own.
- `surface.page.cgi.*.ext0`, `cache_hit.pool.*.ext0`: our own rows with no extensions.

Reading: the ext0 rows against the plan's reference give host plus method; ext20 against ext0 gives
the extensions. The clock-read rows (`clock.*`) say how the host's speed compares with the study host.

## Notes on particular rows

- Pooled `manager-api`, `control-api`, `mcp`, `dav` and `data` rows are relays: the worker routes
  and a fresh perl child runs the CGI (front-door.pm:162-169, :183-185, :895/:898, :589; the manager
  API "cannot run in the worker", :850-852). Each row's note says so; the child's CPU is the
  `cpu_children` row, so the surface's pooled cost is that, not `cpu_worker`.
- `data` is requested as `?csrf=1`: `?table=notes` answered 404 because no table `notes` exists
  (lazysite-data.pl:463-487 answers 404 "no such table, or not available to you"; a table must also be
  published for an anonymous caller, :8-14). `?csrf=1` needs no table (lazysite-data.pl:145-147, :264)
  and measures the endpoint start and identity, not a table read.
- The install's health check said the docroot is not group-writable. Every request runs as the user
  who owns the docroot, so the page cache and the history commit write regardless; p0-install.pl
  still runs the site's own `lazysite-check.pl --fix` so the check is clean, and prints the mode.
