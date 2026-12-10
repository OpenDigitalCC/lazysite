---
title: "lazysite - Changelog"
subtitle: "Release history, newest first. Tags are the stable identifiers."
brand: plain
standard-margins: true
---

## About this changelog

Versioning
: Releases are git tags (`vX.Y.Z`). Since SM063, `main` is unstable and
  carries unreleased work. Since SM971 a release is ONE commit on `main` -
  this file's section, the FEATURES entry, `VERSION`/`NEXT_VERSION`, the
  briefing, the index and the gate record, written by
  `tools/release-material.pl` - and the tag names that commit.

Keying
: Entries are high-level. Released versions are keyed by tag; unreleased
  entries are keyed by SM number and short commit ref.

Shipped versus mentioned
: An item that SHIPPED in a release **begins its own bullet and names the commit
  that implemented it** - `- SM238 (37e7c37) per-domain tools over MCP`. The
  commit ref is what marks it as built rather than merely written down, so a
  bullet like `- SM184 (publish pages by email) recorded as a candidate proposal`
  is a filing, not a ship. An SM number appearing anywhere else in an entry, such
  as inside a `Docs:` bullet, is likewise a reference: newly filed backlog items
  are routinely listed that way while still open.
  `t/lint/26-backlog-status-matches-changelog.t` relies on this distinction to
  check that everything a release claims to have shipped is marked accordingly
  in `docs/feature-requests/`, so the two cannot drift apart unnoticed.

Naming the commit: AFTER it lands, never before
: vcs-review lands a branch onto `main` **by rebase**, which gives every commit
  a new SHA. So a ref written while the work is still on a branch is stale the
  moment it lands - and the old object lingers in the reflog just long enough
  for a spot check to pass ([[SM354]], where seventeen entries were wrong and
  seven named commits that no longer existed).

  While the work is on a branch, write `(PENDING)`. The release commit
  replaces it with the landed SHA - the commit that added that exact line -
  and the build refuses an entry whose commit it cannot tell (SM971).
  `t/lint/53-changelog-commit-refs-exist.t` ignores `(PENDING)` and fails on any
  ref that no branch contains, so the placeholder is safe and a stale ref is
  not. SM354's own entry went stale in its own landing, which is how this
  paragraph came to be written.

Archive
: This file holds the current minor release line and Unreleased. Earlier
  releases are in `docs/releases/CHANGELOG-archive.md` (SM946), moved there
  unchanged by the release commit of a new minor; the lints that check history
  read both.

## Unreleased

- n980 (PENDING) **a test's read of a server's answer had no bound, so one stuck request hung the 0.17.13 release gate for 2.5 hours** (from the gate of 4 December 2026, where `t/integration/810` waited 2.5 hours: its `req` helper bounded the connect with `Timeout => 20` and then read with `local $/; <$s>`, which waits for the server to close, and the dev server's request child was dead in kernel state X and never answered; killing the worker let the read return empty and the assertions then passed). The new `t/lib/SocketRead.pm` reads a whole answer under an overall deadline (60 seconds by default, a `select` and `sysread` loop, so a trickle cannot extend it) and returns undef with a reason naming the request on timeout; `fail_timeout` turns that into a failed assertion. It is used by the helpers of `t/integration/810` (its cache-filling `/big` request now has its own assertion, so a timeout fails the file and an empty answer cannot pass), `t/integration/296`, `t/lib/NginxHarness.pm` (`http_get`, which the front-end tests share), `t/unit/tools/83` and `t/unit/daemon/15` (whose `time`-checked `sysread` loop blocked inside the read). `t/unit/lib/196` and `t/unit/mcp/31` read files with `local $/`, not sockets, and are unchanged. The new `t/unit/lib/331` points the helper at a listener that accepts and never answers (and at one that sends part and stalls) and asserts it returns within its 2-second deadline with the timeout reason, and that a real answer still returns every byte. Tests only.
- n981 (PENDING) **on the one-rule front end, a docroot's static files were a 404 unless the site had `lazysite/auth/acls.json`** (SM223; reported by BOOM Lab against the 0.17.13 pool; for the release after 0.17.13). The front door's route answers an existing file on a site with no ACL store as `static` ("serve it": the vhost templates did, straight from disk) and sends it to the processor, which "already serves content statics". The processor's serve of the primary docroot ran only for `$croot ne $DOCROOT || -f acls.json`, a condition written for the templates, so under the pool's front door and `lazysite-front.pl` nothing served the file and the answer was a 404; adding a store (which routes the file through the wrapper's path) made it work. The processor now serves it whenever it runs behind a front door (`LAZYSITE_FRONT_DOOR`, which `lazysite-front.pl` now sets for a page or static route), whatever the store; the ACL check inside the serve is unchanged, so a site with a store is enforced as before, and the plain processor keeps t/integration/35's rule. New `t/integration/847` (fails on the old code) serves a stylesheet and a PDF through both the pool worker's rule and `lazysite-front.pl` with no store, and requires a protected file to bounce with a store. The per-file fork BOOM Lab measured on a site with a store (71 ms against 26 ms) is not changed here.

- n981 (PENDING) **API.batch refused every batch with "a batch holds 1 to  calls", because a file-scope assignment sat below the line that runs main()** (SM1146; reported by BOOM Lab on a dev server; for the release after 0.17.13). `lazysite-odoo.pl` ends its set-up with `exit main() if !caller;`, and `our $MAX_BATCH = 10;` was written below it, so when the file ran as the program the assignment never ran and the cap was undef; a test that loads the file with `require` reads the whole file first and saw 10, which is why no test saw it. `$SITE_FAULT` in the same file, `$ID`, `$WEBHOOK_CAP` and `$START_CAP` in `lazysite-pay.pl` and `$PRIOR_TPL`/`$PRIOR_PROXY` in `tools/lazysite-hestia-domain.pl` (whose dispatch runs at line 119) were the same class. Each is now set above the line that runs the program. New `t/lint/675` fails for any script with a file-scope `my`/`our`/`local` assignment after its `exit main() if !caller` (or `unless caller`) line and fails on the old code in three files; new `t/integration/846` runs the endpoint as a child and requires a batch of two to be answered (it fails on the old code with the reported message).
- n982 (PENDING) **the nightly whole suite runs on the build machine, and the suite wrapper runs two jobs pinned to two CPUs** (after the shared dev VM wedged at 100% CPU on 7 December 2026, when `tools/overnight.sh` had run the suite there with `prove -j<nproc>`, unwatched, from 00:30 to 02:05). `tools/suite.sh` defaults to `-j2` whatever `nproc` says (`LAZYSITE_SUITE_JOBS` raises it), runs prove under `timeout`, `nice -n 19`, `ionice` and `taskset -c 0,1` (`LAZYSITE_SUITE_CPUS` is the CPU list; empty means no pin, for a machine of its own). The new `tools/nightly-remote.sh` bundles `main` with the tags, pushes it with `dispatcher-push`, runs `build-run` with 4 jobs through `dispatcher-run --async`, waits for at most 3 hours with `dispatcher-wait` and writes `tmp/nightly/DATE.log`, whose last line `DATE TIME nightly: prove exit N` is the one `tools/overnight.sh` reads; on a failure it reads the build machine's log and writes the failing files and their first failed assertions to the log and the inbox. `tools/overnight.sh` calls it in place of `tools/suite.sh --nightly`, and `tools/ext-compat.sh` runs its prove at nice 19 on CPUs 0,1. Tooling only; no product code changes.
- n983 (PENDING) **every runner keeps to two cores: the release gate, the precheck, coverage, the lab-fallback runner, the overnight integration and the make targets** (after the shared dev VM wedged at 100% CPU on 7 December 2026; home-tech rules W-2 to W-5, finishing what n982 did for `tools/suite.sh`). The limits are now defined once, in `tools/heavy-lock.sh`: `heavy_jobs` (two, `LAZYSITE_SUITE_JOBS` raises it) and `heavy_limits` (`timeout --kill-after=60`, `nice -n 19`, `ionice -c3`, `taskset -c $LAZYSITE_SUITE_CPUS`, default `0,1`, empty for no pin, skipped when taskset is missing or its probe fails); `tools/heavy-run.sh` applies them to one command for callers that cannot source the file. The two-core defaults hold on a shared host only (`heavy_shared`: `LAZYSITE_HOST_SHARED`, or the short hostname in `LAZYSITE_SHARED_HOSTS`, default `ai-dev`); an HPS build machine or lab VM has resources of its own, so there the job count defaults to the CPU count and nothing is pinned. `tools/suite.sh` takes them from there, as before. `tools/release.sh gate` ran `prove -lr -j4 t/` (and `t/lint` plus the selection for a patch gate) with no pin and no nice, and passed 4 to `LAZYSITE_SUITE_RUNNER`; it now runs 2 jobs under the limits and a 6 hour timeout (`LAZYSITE_GATE_LIMIT`), and `tools/gate-main.sh` inherits that. `tools/suite-local.sh`, `tools/coverage.sh` (its default was 2 or 4 by free memory, now 2), `tools/precheck.sh` (its default was `-j8`, now 2, `LAZYSITE_PROVE_JOBS` and `--jobs` still win) and `scripts/pre-review.sh` (was `-j4`) run their `prove` under the same limits, `tools/overnight.sh` pins the integration it starts to CPUs 0,1, `tools/integration.pl` runs each attribution `prove` through `tools/heavy-run.sh`, and the Makefile's `prove` targets go through it at `-j2`. `tools/bench.pl` is unchanged: its ops are single-process wall-clock timings and its per-surface counters already pin to one CPU at nice 19. Tooling only; no product code changes.
- n984 (PENDING) **a test that cannot do its work fails and never skips; the release manifest is built once per tree state; every test file has a time limit; process starts are bounded** (after 7 December 2026, when a whole suite passed on main while every test that builds a manifest was silent, and 18 November, when one hung file cost a night). `t/lib/ManifestCache.pm` builds the manifest once per state of the tree: the key is a digest of every file the classification does not exclude, `classification.json`, `build-manifest.pl` and `VERSION`, so a changed file or classification is a new key and the old entry is never looked at, a damaged entry is rebuilt, and a refused build dies with the builder's own words (the unclassified files). `repo_manifest_guard` copies the cached manifest to the repo root, where `install.pl` reads it, instead of running the 26 s build for each of the 38 files that hold it. The skips that followed a failed manifest build, install or set-up are failures (`TestHelper::cannot_run`, or a plain `fail`) in `t/integration/59` and `810`, `t/integration/43` and `58`, `t/integration/18`, `t/tools/698` and `213`, `t/unit/users/38` and `39`, `t/unit/manager/134`, `127` and `22`, `t/unit/lib/52` and `t/unit/auth/17`; lint 912 fails on those reasons coming back. Skips for a missing tool or root (docker, apache, nginx, FCGI, node, strace, root-only modes) stay. The first run of `t/integration/59` as a failure showed why it had skipped in every nightly: it called `install.pl` without the `--mode` that SM892 made required (exit 2); it passes `--mode provision` now and runs. `tools/test-file-limit.sh` is given to every `prove` the runners start (`HEAVY_PROVE_EXEC` in `tools/heavy-lock.sh`; `tools/heavy-run.sh` adds it to a `prove` it is handed, which covers the Makefile): a file runs under `timeout` for `LAZYSITE_TEST_FILE_LIMIT` seconds (default 900, 3600 under Devel::Cover), and past it the file and its children are killed and a `not ok` line names the file, so prove lists it as failed and the run goes on. `run_child` counts the children a test file starts: more than 60 in 2 s makes the next wait 1 s, and more than 2000 in a file dies naming the ceiling (`LAZYSITE_TEST_CHILD_MAX`, `_BURST`, `_WINDOW`, `_PAUSE`; `LAZYSITE_TEST_CHILD_STATS=1` prints a file's count). The heaviest files measured start 122 (`t/unit/manager/228`), 92 (`t/unit/manager/10-control-api`), 342 (`t/integration/112`) and 255 (`t/integration/116`) children, at a peak of 7 to 10 in a window. A file that fails no longer stops the run: 327 `BAIL_OUT` calls in 218 test files (a missing fixture, a failed set-up, a forked process that did not start; prove stops every remaining file on a bail, and the build machine lost 1,334 of 2,063 files to one in `t/tools/688`) are now `TestHelper::cannot_run`, which fails and ends only the file that called it, whatever it had run before; none guards the whole suite, so lint 912 now fails on any `BAIL_OUT` (a kept call must be named in its allow-list, empty today). Scratch trees work without the manifest cache: `TestHelper` loads `ManifestCache` where it builds a manifest and not at compile time, so a scratch repository that copies `TestHelper.pm` alone still runs (`t/tools/686` died with "Can't locate ManifestCache.pm"), and the release rig copies `tools/test-file-limit.sh` beside `heavy-lock.sh`, which a gate run in a scratch tree needs. New tests: `t/unit/lib/332`, `t/unit/lib/333`, `t/tools/918`, `t/lint/912`. Prove drops its own `-l` and `-I DIR` when it is given `--exec`, so `tools/test-file-limit.sh` puts `-I$PWD/lib` back (every runner passes `-l`), `tools/heavy-run.sh` hands a prove `-I DIR` to it as an absolute `-I` in `HARNESS_PERL_SWITCHES`, and `t/tools/923` proves both through the real `--exec` path (a test that relied on `-l` died with "Can't locate" in every runner, which is why `t/tools/60` failed). Tooling and tests only; no product code changes.

- SM1548 (PENDING) **every whole-suite run records each test file's result, test count and time in a history that keeps 180 days** (from the test-suite review of 7 December 2026: 2,059 files and 35,000 tests, only 14 files in any failure record, no per-file time kept, failures on branches never recorded, and only the last 14 nightly logs). A prove formatter, `TestHistory` (`tools/lib/TestHistory.pm`), writes one row per test file when its TAP ends: `ts kind host commit file result tests secs`, kind `nightly`, `branch`, `gate` or `local`, result `pass`, `fail`, `skip` or `timeout` (a file `tools/test-file-limit.sh` killed). It is prove's own output, so nothing extra runs. `HEAVY_PROVE_RECORD` in `tools/heavy-lock.sh` names it, and `tools/suite.sh` (nightly, local and `--tree`), the release gate, `tools/precheck.sh` and `tools/handoff.sh` give it to prove. The store is one append-only TSV a month under `tmp/test-history/` of the main checkout (`LAZYSITE_TEST_HISTORY`; empty or `off` records nothing), kept 180 days (`LAZYSITE_TEST_HISTORY_DAYS`) and pruned when a run writes; a store that cannot be written is one warning and never fails a run. The build machine's runs are not lazysite's (`build-run` is installed by hps-tenant): `tools/test-history.pl record-log` turns the prove log that comes back through `build-log` into rows on ai-dev, and `tools/nightly-remote.sh` now reads that log after every nightly, a pass too, and records it. A result, and the test count of a failed file, are in any prove log; a passing file's test count is not, and its seconds appear only when `build-run` runs prove with `--timer`, so a log without it records them as `-`. `tools/test-history.pl` answers `never-failed DAYS`, `failures [DAYS]` (with counts and commits), `slowest [N]`, `flaky` (failed, then passed on the same commit) and `file PATH`. The history is an observation and never a gate: where `tools/lib/TestHistory.pm` is missing beside `tools/heavy-lock.sh` or does not load (a scratch tree that copied only some tools), `heavy_limits` leaves the formatter off, prints one line on stderr saying recording is off and why, and every test still runs; the test rigs copy the recorder (`TestHistory.pm`, `TestHistory/Store.pm` and `TestHistory/Log.pm`) so scratch trees run the same code as a real one. New tests: `t/tools/919`, `t/tools/920`, `t/tools/921`, `t/tools/922`; `t/tools/916` also reads the log of a pass and `t/lint/208` and the suite-wrapper tests allow the formatter on the prove line. Tooling and tests only; no product code changes.
- n985 (PENDING) **a test whose repository file is missing fails and never skips** (the owner's ruling of 7 December 2026, after n984: "convert those to failures too"). A file the repository ships cannot be missing from a checkout, so a skip for one ("manager api missing", "install.pl not found", "no $tool", "no manager pages") only ever hid a rename or a deletion, and the test passed while it checked nothing. 318 such skips in 298 test files now call `TestHelper::cannot_run` with the missing path, in one shape: `TestHelper::cannot_run( 'a file the repository ships is missing: ' . $path ) unless -f $path;`. Skips for a path of the host (apache and nginx modules, a tool on PATH, `/etc`, `/proc`, a checkout without `.git`) or of an install the test made stay. `t/lint/912` fails on a skip guarded by a file test on a repository path, and on a skip because a listing of the repository is empty; a host path that must stay a skip is added to its `$host_path`. Tests only; no product code changes.

- SM1545 (PENDING) **the release gate can run on the build machine, the build checks the receipt it is given, and a bench figure is compared only with a baseline from its own host** (the 0.17.12 gate on 4 December 2026 took five runs on ai-dev: a stage disk 55 MB short, a one-off hang, three benchmark refusals under other sessions' load). `tools/gate-remote.sh X.Y.Z [--commit REF] [--beta|--final|--certified]` bundles the commit, pushes it, starts `gate-run` on `aidev-lzs-build-1` with `dispatcher-run --async`, waits, reads back the receipt, the suite-pass record and the log, checks the receipt, and writes them where `release.sh build` reads them; a failure says which of its nine steps failed and writes nothing for build. The gate there keeps no ai-dev limit (`heavy_shared` says "not shared" on that host: every CPU, no pin, no two-job cap) and a certified cut's coverage runs there too. `gate-main.sh` stays for when the build machine is down: which gate runs is the release manager's choice, and neither script falls back to the other. The dispatcher calls (push, asynchronous start, bounded wait, log read) are now `tools/remote-build-lib.sh`, shared by `tools/nightly-remote.sh` and the new script. `gate-run` is a build-machine script that hps-tenant installs beside `build-run` (it is not in this repository), so the filing is `partial` until it is installed. The receipt now carries `tree=` (the tree of the gated commit; `host=` was already there), and `release.sh build` refuses a receipt, from either gate, unless it names the commit that exists here, that commit's tree, the version and channel the build is for, a pass and a host; the refusal names the field that differs, and a receipt from before this change names no tree and is refused. The bench compares only with a baseline captured on the same host, named in the baseline file: `tools/bench.pl --check` and `tools/bench-surfaces.sh --counters --check` read `dist/config/bench-baseline.json` and `bench-counters-baseline.json` (ai-dev's, unchanged) or the file beside it with the host in its name (`tools/lib/BenchHost.pm`), and on a host with none they refuse, naming the capture command, instead of warning and comparing; a capture writes that host's file. The build machine's own baselines are captured once on a quiet machine (`docs/development.md`); until then a remote gate stops at the bench. New tests: `t/tools/924`, `t/tools/925`, `t/tools/926`; `t/tools/916`, `t/tools/101` and the receipt fixtures name the new fields. Release tooling and tests only; no product code changes.

- n989 (PENDING) **the overnight integration's whole suite runs on the build machine** (home-tech W-2 to W-5; the owner's ruling of 7 December 2026: heavy work moves to the HPS build machine where that adds little complexity, and the build machine needs no ai-dev limits). `tools/integration.pl` still takes the queue, merges the stacks onto main in `tmp/wt-integration`, prechecks each stack there (`tools/precheck.sh`, targeted: a medium run at nice 19 on two CPUs, not the whole suite), handles conflicts and decides what lands, all on ai-dev. Only the whole-suite run of the integrated tip moved: the new `tools/integration-suite-remote.sh` bundles `review/assess/integration` with main and the tags, pushes it, starts `build-run ARCHIVE review/assess/integration 4` with `dispatcher-run --async`, waits (3 hours at most, inside the night's limit) and reads the build machine's log back, all through `tools/remote-build-lib.sh`, which `nightly-remote.sh` and `gate-remote.sh` share. A red suite is attributed to main, a stack or a clash as before, from the failing files of that log; the single-file re-runs that decide it stay on ai-dev, at nice 19 on CPUs 0,1, at most `2 + N + N(N-1)/2` per failing file for N stacks and at most `LAZYSITE_ATTRIBUTE_RUNS` (default 24) in a night. A file left when that budget is spent is "not attributed" and implicates every stack; it is never read as a pass or as a clash. There is no local fallback: when the build machine cannot be reached, or answers no `prove exit` line, the results say `NO VERDICT: the build machine gave no answer`, the suite is not run on ai-dev, the stacks go back on the queue, `integration.pl` exits 4 and `DATE-overnight-integration-no-verdict.md` is filed in the inbox. The night's report keeps its shape and gains a `BUILD RUN:` line with the build machine's run id. New test: `t/tools/927`; `t/lib/OvernightRig.pm` gains a fake dispatcher, and `t/tools/146`, `148` and `149` name the new truth (the suite lock no longer applies to the integration suite). Tooling and tests only; no product code changes.
- SM1550 (PENDING) **a branch's handoff runs the lints and the tests its change reaches, and says what it chose** (release manager, 7 December 2026, after the test-suite review). `tools/handoff.sh` already left the whole suite to `--full`; it now gives `tools/precheck.sh` `LAZYSITE_PRECHECK_HANDOFF=1`, and the precheck runs ALL of `t/lint/` (the three changelog lints included) plus the tests the branch's changed files reach against the merge base with main, by the one map in `tools/precheck-areas.pl`, which gains `--why` (the path and row that reached each test) and `--widen`. A changed file under `lib/` or `t/lib/`, a runner or test harness file (`tools/suite.sh`, `tools/heavy-*.sh`, `tools/test-file-limit.sh`, the precheck and handoff scripts, the test-history formatter) or a path the map does not know widens the selection to the whole suite, and the precheck says "widened to the whole suite: PATH is REASON"; a document alone does not. `tools/precheck-select.sh` takes `--why` and `--widen`; without `--widen` (a patch gate) it selects as before. The selection is printed with each test's reason and written to `tmp/handoff-selection.txt` and, in the test history's store, to `selections/COMMIT.txt` (branch, commit, merge base and each file); the store's pruning drops old ones. New `perl tools/test-history.pl map-faults [DAYS]` reads those against the recorded runs and prints `map fault: FILE failed on SHA (BRANCH); the selection reached N files and not this one` for a failing file the selection lacked, and nothing else; the join is on the commit, which the history already records, so SM1548's rows are unchanged. A selection that widens, and `--full`, run the whole suite ON THE BUILD MACHINE, not on ai-dev (the owner's ruling of 7 December 2026, as n989 and SM1545): the lints stay local, and `tools/handoff.sh` calls `tools/integration-suite-remote.sh --ref BRANCH --jobs 6`, which bundles the branch and main, pushes, starts `build-run` with `--async`, waits and reads the `prove exit` line and the log through the shared `tools/remote-build-lib.sh` (that script gains `LAZYSITE_INTEGRATION_STAGE`, so each worktree bundles in its own directory). The build machine's answer decides READY, its run id is printed and kept in the selection file as `remote-run: ID`, and its log is recorded in the test history with the commit, so `map-faults` has data. There is no fallback: an unreachable machine, or an answer with no `prove exit` line, fails the handoff and nothing runs on ai-dev. A selection that does not widen stays local. The full suite also runs on the build machine nightly and at the gate (SM1545). New tests `t/tools/928`, `929` and `930`; `t/tools/106` and `141` name the new `--full`. Tooling only; no product code changes.

- SM1549 (PENDING) **the suite can be ranked by what each test file alone covers, and a monthly tier exists** (release manager, 7 December 2026, after the test-suite review; no test file is deleted, merged or moved by this change: the candidate list goes to the release manager first). `tools/coverage-remote.sh` sends a ref to the build machine, where the new `cover-run` (installed beside `build-run`; it is not in this repository) runs `tools/coverage-per-file.sh`: each test file alone under Devel::Cover, CGI children included as in `tools/coverage.sh`, into its own cover DB, which `tools/coverage-extract.pl` turns into a set of covered lines and branches before the DB is deleted. It refuses on a shared host and never runs on ai-dev. `tools/coverage-unique.pl` ranks the sets by unique lines and branches, and the ranking is kept as `tmp/coverage-unique/COMMIT12.tsv`. `perl tools/suite-prune.pl [--days 60]` joins the newest one with the test history and lists, for the release manager, candidates (no unique coverage, no failure in 60 days, each with merge, monthly or delete and why), files kept on risk (timing, load, concurrency and integration files are never proposed for deletion), the lints, and files with no history. `t/tiers/monthly.list` (empty) names files the suite skips: `tools/test-file-limit.sh`, which every runner gives prove, reports a listed file as skipped; `tools/integration-suite-remote.sh --tier monthly` runs only those on the build machine. CLAUDE.md records the growth rule (a fix extends a file; a new file is for a new feature). New tests `t/tools/931` to `935`. Tooling and tests only; no product code changes.

- SM1547 (PENDING) **the docker image serves a site as shipped, with the compose file's four capabilities and no more, and a smoke test proves it on the build machine** (BOOM Lab, rig-1, 6 December 2026: serving two sites from the 0.17.13 image took KILL and DAC_READ_SEARCH added, a wrapper around `nginx -t` and a chmod of Docker's log pipes). A pool checks its docroot after it drops to the site's uid, so root needs no `DAC_READ_SEARCH`. The supervisor signals nginx, the waker and a pool by becoming their user through `lazysite-spawn` (which `SETUID` allows), reads `/proc` and not `kill -0`, and learns of a wake or an idle site from the waker's files each half second, as the waker (the web server's user) cannot signal root: no `KILL`, and the first request to a stopped site starts it. nginx's access log is a file the supervisor's root `tail` carries to the container's stdout, as Docker's stdout and stderr are root-owned 0600 pipes the web server's user cannot open: its logs and every `nginx -t` work. `lazysite-site-move.pl import` makes every `*.key` file 0600, and an install whose health check fails says the failure lines, with the file, in the site's status. `export` packs a dev-server site (a conf and no install state) with an install state at this engine's version in the package. `tools/docker-smoke.sh` builds the image from the tree, starts it with the shipped compose file and one site, fetches a page and a static file, removes what it made and prints `docker smoke: PASS` or `FAIL <why>`; it uses `$DOCKER_HOST` and refuses on a shared host; `build-run` runs it after the suite and reports its line beside the prove exit. `compose.yaml` names each capability with its reason (`t/tools/210`). The image makes its own `release-manifest.json` when the tree it is built from has none (a checkout, which the smoke builds from): install.pl made one at each site's first start and the builder refused the tree with the three files the Dockerfile adds, so every site was refused and answered 503; a smoke FAIL now prints `lazysite-sites status`, the supervisor's and the pool's lines and the last log lines that are not access lines before it tears down. t/tools/936, 937, t/tools/730, 210, 861, t/unit/daemon/18.

- SM1546 (PENDING) **an Odoo binding carries a request secret to an operation's `perform()`, and a value the operation marks secret goes back only to the request that made it** (reported by BOOM Lab, 4 December 2026; accepted with rulings 6 December; for the release after 0.17.13). boom's `shop.password` is applied at once and takes `password` as a secret of the request, and no binding could send one, so a set-password page from a mailed link could not work; `shop.guest_basket` answers the order's `access_token` as a secret of its custom change, which the engine's answer, built from the journal, never carried, so a guest could make no later call. A binding gains `secrets:` (request fields, in the POST body's `params`): their values go in memory to `perform()` of an operation applied at once that declares them in `secret_names`, and to nothing else - never the plan, the journal, a log (each is scrubbed from a fault's text), the answer, the call record or a stored submission; saving the binding is refused, naming the secret, when its operation does not declare it, is not applied at once, or the binding is scheduled, and a form, the schedule, a page render , a `GET` and an agent's `odoo_run` refuse one (a form stores its submission, a URL is logged, the control API and MCP keep a call's parameters). Each call that carries a secret counts on the sign-in limiter's own IP key (`odoo-ip=ADDRESS`, `Auth::LoginRate`, five in five minutes, the sixth refused `rate` before Odoo is asked), writes its call record and its `odoo-call` audit row with `secrets=N` and no value, and is allowed in every mode, public included. A secret an operation returns (a custom change's `secret` beside `returned`, OOM 0.60) is taken out of the result in memory before anything is saved from it and put back only in the answer to the immediate apply's own request, in that change's `returned`; a repeat with the same key, a confirm and a resume answer without it. Everything is in the Odoo extension, nothing in core; a call with a secret runs in-process and never sends one to `oomd`, so under `odoo_daemon: required` it is refused, naming the setting. New `t/unit/odoo/269` (engine: the refusal at save, each "never" shown by searching every file under the test's temp tree, the log and the answer for the value, the audit row, the limiter's sixth call; fails on the old code at the first assertion) and `t/unit/odoo/270` (the endpoint from the wire, and the `GET` refusal); `docs/SECURITY.md` carries the register entry.

- n986 (PENDING) **a surface can declare timing phases of its own, so core names no feature's phases** (ruling 370; the generic hook the Odoo endpoint's finer phases below use). `Lazysite::Timing::register_phases(@names)` adds phases after the six built-in ones, in the order given: a name is lower-case letters, digits and `-`, 1 to 32 characters; one already known is a no-op; an invalid name is not registered and the call returns a refusal that names it (it never dies, so a typo costs a figure and not a request). The registered set is per process, fixed once a module has registered at load, and is entered with `to()` and reported like a built-in phase, in `Server-Timing` and in the access log's `tm`. The `%KNOWN` entries of `t/lint/269` and `t/lint/272` now say it holds the built-in names plus the names registered at load, the same for every request. New `t/unit/lib/334`, and `t/unit/lib/335` holds the access log to the same names pins the accepted names, the order, the no-op, the refusals and the output. Core names no feature.
- n986 (PENDING) **the Odoo endpoint records its own phases and each request as a line in the access log** (from odoo/boomlab, 7 December 2026, where about 2.2 seconds passed inside `/cgi-bin/lazysite-odoo.pl` between oomd's plan answer and the endpoint's approve request on a first write after sign-in, and the endpoint's own records could not show where; the owner ranks shop performance a project risk). The endpoint timed one phase, `call`, around the whole engine call, and nothing wrote an access-log line for an endpoint request. `Lazysite::Odoo` now enters five more `Lazysite::Timing` phases inside a write's call, on the oomd path, the in-process path and a confirm: `plan` (oomd's `run` request, or the operation run in the process), `plan-store` (the plan's folder, `plan.json` and `meta.json`), `prune` (the old plans cleared on the way, counted apart from `plan-store`), `approve` and `apply`; `call` is what is left of the engine call. They are in the endpoint's `Server-Timing` header where that is shown today. Every endpoint answer also writes one line to `lazysite/logs/access-YYYYMMDD.jsonl` through the new `Lazysite::AccessLog`, with `t`, `p` (the path, the query cut off), `s`, `ch` (`odoo`, which the stats extension does not count as a visit), `h`, `ms` and `tm`; it carries no cookie, token, session id, address, user agent, account or body, writes nothing for a site with `first_party: off` in `stats.conf`, and prunes by `retention_days` as the processor does. The five names are declared by the extension and the endpoint through core's generic `Lazysite::Timing::register_phases` (the entry above), and core gains the small generic `Lazysite::AccessLog`, which the processor's own module-free writer (ADR 0001) is not changed to call. New `t/unit/odoo/271` (one line per request, its fields, the phases, no secret from a cookie, bearer header, query or body, none when the log is off), `272` (the five phases through the real oomd, and the confirm) and `273` (the same in-process); each fails when its target is broken.
- n987 (PENDING) **the Odoo plan prune is out of a customer's write: in a detached process, at most hourly, bounded** (from odoo/boomlab, 7 December 2026; the owner ranks shop performance a project risk; n986 timed it as the `prune` phase). Every new plan called `_prune_plans` and `_prune_runs` inside the basket write: they opened and decoded every `odoo/plans/*/meta.json`, statted every `odoo/runs/*` and removed what was older than `$PLAN_KEEP_DAYS`, so the cost grew with the number of plans and the first write after a quiet spell paid for every deletion. `_new_plan_dir` no longer prunes. A first version ran the pass after the body was flushed in the same process, which still delayed the answer where it matters: the warm-fork child (`lib/Lazysite/WarmFork.pm`) runs the endpoint with STDOUT on an in-memory scalar and sends it only when the endpoint returns, and Apache's mod_cgi and fcgiwrap end a response only when every holder of stdout has closed it. So `reply()` in `lazysite-odoo.pl` writes the access-log line (no `prune` in its `tm`), then calls `Lazysite::Odoo::prune_claim` in the request and, when a prune is due, forks twice: the parent waits for the intermediate only and returns, the intermediate exits at once (the pruner is init's child, so no zombie), and the pruner calls setsid, points stdin and stdout at /dev/null and stderr at `lazysite/logs/odoo-prune.log`, closes every inherited descriptor but the stamp's lock, runs `prune_run` and leaves with `_exit`; it logs one line with the entries removed and its milliseconds. One stat of `odoo/prune.stamp` decides (at most once an hour per site); only the process that wins an exclusive non-blocking flock prunes (a busy lock skips); the stamp is set before the pass, so a crash is not retried on every request; one pass removes at most 500 entries (plans and runs together), the rest wait for the next pass; the pass runs in an eval and a failure is one `the plan prune failed` line that changes no reply or status. No daemon job: `%Lazysite::Daemon::Jobs::JOBS` is a closed literal and an extension cannot add to it without a new core mechanism, which is not added. Tests 272 and 273 now assert a write's phases without `prune` (and that none is there), 271 drops `prune` from the write's `tm`, and 69, 109 and 110 call `prune_if_due` where they relied on a new plan pruning. New `t/unit/odoo/361` (the answer arrives while a deliberately slow prune still runs, through the real warm-fork parent and as a plain CGI whose stdout pipe reaches EOF; the pruner is not a child of the request's process) and `t/unit/odoo/360` (the prune begins only after the whole answer is out; none within the hour; one after it; expired plans and runs removed, at most N a pass; a busy lock skips; the stamp is set first; a dying prune changes nothing).
- n988 (PENDING) **a site's odoo.conf carries the five OOM cache keys, on both paths** (from odoo/boomlab, 3 and 7 December 2026; the owner ranks shop performance a project risk). n973 passed `data_cache` and `data_cache_max_mb`; the field-definition lifetimes were never passed, so OOM's 300 s defaults applied: a shop's connection login is a portal user that may not read `ir.model.fields`, and after five quiet minutes oomd fetched every model's `fields_get` again (13 models, about 0.8 MB; the catalogue went from 0.9 s to 2.3 s, and with both lifetimes at 3600 it was 1.17 s). `lazysite/odoo.conf` may now carry `odoo_data_cache` (`0` or `1`) and `odoo_data_cache_max_mb` (1 to 1048576) of n973, and three new keys: `odoo_cache_ttl_fields_unstamped` and `odoo_cache_ttl_stamp_denied` (whole seconds, 0 to 2592000; these two need OOM 0.50) and `odoo_cache_stamp_conf`; one spelling only, the `odoo_` prefix. Each key a site sets is written to the oomd config `Lazysite::Odoo::Daemon::write_conf` makes and given to both in-process OOM Configs; an unset key is written nowhere, so OOM's own default applies and lazysite changes none. A bad value is refused naming the key as the line spells it and the line of `lazysite/odoo.conf`, by the existing `connection()` path; `read_conf` now remembers the line of each key. `odoo_cache_stamp_conf` is the NAME of an ops config whose login may read `ir.model.fields` (OOM takes a path; lazysite resolves the name to `lazysite/odoo/ops/NAME.conf` in the site's own tree, where the operator places it): only `[A-Za-z0-9][A-Za-z0-9_-]{0,63}` is accepted, so a path, a URL or a `user:password` is refused and the refusal does not repeat the value. `lazysite check` says which of the keys the site sets, FAILs a bad one, warns when the file an `odoo_cache_stamp_conf` names is not there or when OOM older than 0.50 meets a lifetime, and, with `odoo_daemon` on and neither `odoo_cache_stamp_conf` nor `odoo_cache_ttl_fields_unstamped` set, names the 300 s gap (it does not ask Odoo which login the connection is, so it is a note and not a warning). The three new keys are on the Odoo settings page; the Odoo guide documents all five. New `t/unit/odoo/994`; the SECURITY.md entry records that `odoo_cache_stamp_conf` is a name only.
- n990 (PENDING) **a CGI the pool relays kept none of the pool's own library path, so a site's `odoo_packs` namespaces that lived only on `PERL5LIB` were refused `no-operation`** (SM1561; reported by BOOM Lab against the 0.17.13 container; for the release after 0.17.13). The pool relays a CGI (the Odoo endpoint among them) as a child that execs a fresh perl whose environment is the FastCGI request's parameters, so the pool's `PERL5LIB` and `SSL_CERT_FILE` were gone and the endpoint's registry knew none of the site's operation namespaces; the dev server passes `PERL5LIB`, so the same site worked there. The relayed child's environment now gets `PERL5LIB` and `SSL_CERT_FILE` from the pool's own environment as it was at start (`@POOL_PASSED_ENV` in `lazysite-processor/front-door.pm`, generic for any relayed CGI, nothing Odoo-specific in core), and a request parameter or header of those names is dropped and never sets or extends them (before, a `PERL5LIB` parameter reached the child as sent). The dev server and the one-shot `lazysite-front.pl` are unchanged. The docs (`odoo.md`) say an `odoo_packs` namespace must be on the engine's `@INC` and that `odoo_pack_dirs` takes OOM packs (a folder with `pack.yaml`), not plain namespace folders. New `t/integration/848` (fails on the old code) runs a probe CGI through the pool with `PERL5LIB` in the pool's environment and requires its directory on the child's `@INC` with a namespace module loading, `SSL_CERT_FILE` passed, and a request carrying both as parameters to change neither.
- SM1515 R2, R4 (PENDING) **the payment start gives up a slow provider at the site's own timeout, and reports the provider's share of its time apart from lazysite's** (SM1515; ruling 288, from the n876 performance survey; for the release after 0.17.13). The provider client's fixed 20 seconds is now `payments_provider_timeout` in `payments.conf` (1 to 60, default 20), passed to every call the start and the hand-off job make; a call past it answers the start's own `unavailable` / `transport-failure`. `lazysite-pay.pl` runs under `Lazysite::Timing` and enters the provider's call as its own phase, `provider;desc="stripe"`, apart from `call` (Odoo's), so a site that says `server_timing: on` reads the two budgets separately. Tests: `t/integration/808`, `t/unit/payments/77`; the fake provider takes a `delay`.
- SM1158 (PENDING) **a payment the signed webhook records as paid is handed to Odoo at once, not at the job's next turn** (SM1158 S6, "on demand after a webhook"; for the release after 0.17.13). The webhook applies the event, and for an Odoo order's attempt that is now paid, on a site with its hand-off binding and postings set, starts that one attempt's hand-off in a process detached from the request (`Lazysite::Util::detach`, the double fork the backups use) before it answers, so the provider's `200` never waits on Odoo. The detached process runs the job's own step for one attempt (`Lazysite::Payments::Handoff::run_attempt`: the same due test, retries and flags), under a per-attempt lock the job also takes, so the two never ask Odoo for one attempt at once. A try that fails is `failed` with its `next` set and the five-minute job retries it; the job stays the catch-up for anything missed. Tests: `t/integration/835`.
- SM1158 (PENDING) **the operator sees the payments: a manager page, two reads, a bell notice for a hand-off a day late, and health lines** (SM1158 S7, "Not built here"; for the release after 0.17.13). The payments extension's own manager page, `/manager/payments-attempts` (declared in `hooks.panels`, under `manage_payments`, linked from its card), shows the attempts by state, the hand-offs that failed or are held and why, the flags, the last webhook per mode, a filtered list and the call record. It reads two new control-API actions, `payments-list` and `payments-calls` (reads, `manage_payments`, no MCP twin), which show no order token, actor or event. The hand-off writes a `handoff` line to the call record for each try. A payment taken more than a day ago that Odoo has not been told of is one bell notice (`service-degraded`) naming the order and the attempt, once. `lazysite check` adds a line only for a fault: no webhook signing secret for the mode, live mode on an `http://` site, no webhook seen for seven days while payments start, a payment a day late. Tests: `t/unit/payments/102`, `t/unit/payments/79`.
- SM1480 decisions 2 and 5 (PENDING) **the guide says to remove Odoo's own Stripe webhook, and a starter page is the pay link for a quotation** (SM1480; rulings 286 and 287; for the release after 0.17.13). `card-payments.md` says the operator removes from the Stripe account any webhook endpoint that points at Odoo, so Stripe sends events to the site only, and why. A customer who phones is sent `https://<site>/pay?order=<reference>&access_token=<token>` (Odoo's portal link carries both), and the new starter page `pay.md` opens it: a button that starts the payment through the existing start route with the link's order and token, on a page that carries no amount (the amount is Odoo's, via `pay.payable`). Tests: `t/unit/payments/103`.
- SM1480 decision 4, ruling 336 (PENDING) **a visitor's basket before a contact is held in one store, for at most 7 days** (SM1480, ruling 371; for the release after 0.17.13). `Lazysite::Odoo::Basket::Store` keeps one JSON file per visitor key in `lazysite/odoo/basket/`, named by a hash of the key, mode 0600 in a 0700 directory and written under the record's own lock. A record in `lines` or `creating` is gone 7 days after its first line was added: the clock is absolute and touching the basket never moves it, the site may lower the 7 and never raise it, and every read and write unlinks a record past it. A basket is at most 50 lines and 16 KB, and the site's record cap refuses a new one. Nothing reaches the store yet; the route that uses it is a later step.

## 0.17.13 - EDGE: a full restore gives its directories their declared modes under any umask, and a WebDAV upload ends promptly when the web server times it out (2026-12-04)

- n978 (81fa3bd7) **five tests depended on the user's name or skipped after running** (from the build-machine run of 3 December 2026, where the suite runs as the Unix user `lazysite`). `t/tools/634` looked for the user's name anywhere in a web-door refusal; the product prints `lazysite/auth/...` paths and `lazysite check`, so for a user called `lazysite` it failed tests 1 and 2 though nothing leaked (the refusal says "the web server's user"). It now takes the product's paths and backticked commands out of the text before looking for the name as a whole word, and a new subtest shows a real leak of `lazysite`, `claude` or `www-data` is still seen. `t/unit/lib/198` and `t/unit/manager/204` ran assertions and then called `plan skip_all` when chromium rendered nothing, and `t/unit/manager/480` and `t/unit/extensions/78` asserted before the `skip_all` for a missing node; each now decides the skip before any assertion (a layout that is not found still fails rather than skips). Tests only.

- n979 (85aecf8e) **a SIGTERM that landed just before a WebDAV PUT's blocking read was lost, and the child hung with its temp file** (SM1114; from the 0.17.12 release gate of 4 December 2026, where `t/unit/dav/33` sent TERM mid-body and the child was still running 300 seconds later; for the release after 0.17.12). Perl runs a signal handler at the next op boundary, not on arrival. A TERM that arrived after the last boundary and before the `read()` that then blocked on the front's pipe was noted by the C handler and never acted on, so `guarded_put`'s `exit 143` (and the END block that removes the temp) never ran, and a front that sends TERM once - the timeout path - was ignored until its kill. The window is a few instructions wide, so it was met about once in forty gate runs, on a loaded host. The PUT body is now read through `_read_body_chunk`: a `select` that returns every half second, then a `sysread` of data already there, so the loop passes an op boundary at least that often and the TERM guard runs; a TERM ends the PUT within half a second of arriving, whenever it arrives, and the temp goes. The new `t/unit/dav/40` makes the TERM land in the window on every run (`t/lib/DavTermInGap.pm`: TERM blocked, sent to self, and unblocked inside the expression that makes the blocking call) and fails on the old code (the child still running at 20 seconds, temp left) and passes on the new. `t/unit/dav/33` passes 20 runs in a row. The other body reads (the refusal drain, PROPFIND and LOCK bodies) hold no temp file and are unchanged.

- n977 (ac5e9128) **the suite passed only under umask 002** (from the build-machine run of 3 December 2026, user umask 022, log `tmp/n977-build-machine-umask-022.log`; for the release after 0.17.12). On a umask-022 host `t/tools/36` failed `install exited 0` and called BAIL_OUT, which stopped the whole run after 645 of 2,051 files, and `t/tools/35`, 03, 28, 29 and the tests that provision through `site_tempdir` failed the same way. One product fault, in `--restore-full`: the directories `tar` made took the umask (`--no-same-permissions`), and so did a docroot the restore had to make and the docroot's own mode from the archive's `./` entry, so a restore under 022 left `manager`, `assets`, `lazysite/templates` and the rest without group write while the same restore under 002 came out right; the restore now gives the declared mode to the declared directories the extraction made, to a docroot it made, and puts back the docroot's mode from before the extraction (a directory that was already there is the sysop's and is left alone; t/tools/628 under 022). Everywhere else the installer already sets every directory and runtime path it creates to its declared mode whatever the umask (the new `t/tools/914` runs a real install under umask 0077 and 0022 and reads the modes back). The other faults were the fixtures: they made the docroot, which the platform makes on a real host, with a bare `make_path`, so it was 0755 under 022, and the install's closing health check (SM270) rightly returned 4 for a docroot the CGI cannot write. `TestHelper::serviceable_docroot` makes it 02775, the mode `classification.json` declares for `{DOCROOT}`, and the install fixtures use it (`site_tempdir` makes it 0775, what it was under 002, because setgid is inherited by every directory beneath and t/unit/payments/76 and 78 correctly refuse a 2700 store); `t/tools/04` made its private store 0755 where the engine makes it 2770; no test sets a umask to pass. `t/tools/36` no longer BAIL_OUTs over a failed install (nor does `t/tools/96`); its repair assertion asserted `chmod 2775` anywhere in the report and passed only because a 0775 docroot printed that string for itself, so it now names the repair for the directory it broke. The tag-reading failures of that run (`t/lint/06`, 53, 63, `t/tools/104`) were a bundle with no tags, not this.

## 0.17.12 - EDGE: the debs take a Hestia host over from the tarball and switch a domain on and off, every site's pool runs with CPU and memory limits, and each site in the shared container runs as its own user (2026-12-04)
- n976 (77928c27) **`lazysite check` read the pool's cgroup at the wrong path, so it never saw a memory kill** (SM1512 R2; from the Hestia lab, 3 December 2026; for the release after 0.17.11). With `MEMORY_MAX=48M` the kernel killed the pool's master and systemd restarted it, yet `check` printed `the pool's cgroup numbers were not readable` for every pool and stayed `[ ok ]`: it read `/sys/fs/cgroup/system.slice/lazysite@INSTANCE.service`, but systemd puts a template's instances in `system.slice/system-lazysite.slice/` (`systemctl show -p ControlGroup` gave `/system.slice/system-lazysite.slice/lazysite@pooled.lab.test.service`), and a restart makes a new cgroup whose `memory.events` starts from 0. The check now takes the cgroup from `systemctl show` (`ControlGroup`), else `system-lazysite.slice/`, else the old path (`LAZYSITE_POOL_CGROUP_DIR` still overrides all; `LAZYSITE_CGROUP_ROOT` moves `/sys/fs/cgroup` for tests), and reads the unit's `NRestarts` and `Result`: a restart count above 0, or `Result=oom-kill`, is a WARN naming the count and MEMORY_MAX. With neither systemd nor the cgroup readable it says so in one line, not a FAIL. The journal is not read (not cheap or reliable enough). Docs: SM1512 R2. t/tools/913 (template slice, systemd's path, fallback order, override, NRestarts=2 with oom-kill, a clean unit).

- n975 (728d6eda) **a deploy after `remove` puts the domain back on** (SM1540; ruling 364; from the Hestia lab, 3 December 2026; for the release after 0.17.11). In the lab's second on/off cycle on `onoff.lab.test`, `lazysite-hestia-domain deploy` after `remove` printed `48 ok, 4 warning(s), 0 failure(s)`, `pool: no (plain CGI)` and `registry: none for this site`, and left the domain on `default` / `caching` with no entry and no pool: `remove` leaves the docroot alone, so the engine was still there, and the deploy took the domain for an existing site, which switches no template and writes no entry. `remove` now leaves a record that it took lazysite off the domain, `/var/lib/lazysite/removed/DOMAIN` (mode 0644: `removed=<UTC time>`, `prior_template=` and `prior_proxy=` as put back, `owner=`; `LAZYSITE_REMOVED_DIR` moves it for tests; only the deb's `remove` verb exists, the tarball has none). A deploy (the deb's and the tarball script's) that finds an install marker, no registry entry and that record says `DOMAIN: lazysite was removed from it (the engine is in the docroot, no registry entry), so it is put back on`, notes the templates, writes the entry (the channel from the site's own conf unless `--channel` is given), switches the templates, the pool follows, and the record is deleted once the entry is written; the docroot's content and the site's engine are kept (the install is still an upgrade). An install marker and no entry and no record is a site deployed before the registry existed and is deployed exactly as before (no template switch, no entry); a domain with an entry is deployed as before. Docs: SM1540 ("Deploy and remove are an on/off pair"). t/tools/912 (both flows through the parity harness; deploy, remove, deploy, remove on one domain, each flow).

- n973 (b4c8c7ff) **a site's odoo.conf can switch on OOM's data cache, which a binding's `max_age` needs** (from the OOM agent's finding of 3 December 2026 on the BOOM Lab wall-1 build; for the release after 0.17.11). A binding can carry `fixed: "max_age=60"` and OOM's operations accept `max_age`, but OOM answers from its data cache only when its config says `data_cache = 1`, and the Odoo extension passed neither `data_cache` nor `data_cache_max_mb`: `max_age` did nothing on every site, and all nine reads of the wall reached Odoo on every refresh. Two new odoo.conf keys, `odoo_data_cache` (`0` or `1`) and `odoo_data_cache_max_mb` (whole megabytes above 0), are passed to OOM's Config in both in-process contexts (the connection user's and a person's own session) and to `oomd`'s own conf. Unset passes nothing, so OOM's own default (off, 200 MB) stands and a site opts in. When it is on, the in-process path keeps the files in the site's own `lazysite/odoo/cache` (the directory `oomd` uses, made `0700`), never in a home directory the sites of one Hestia user share; if the directory cannot be made the cache stays off for that request and `lazysite check` warns. OOM keys an entry by Odoo address, database and login (and the directory by the same three), so one person's entries are never served to another person, to the connection user, or to another database or site. A value OOM would refuse is refused by name in the connection and is a FAIL in `lazysite check`, and never reaches OOM; `lazysite check` says when the cache is on. Both keys are on the Odoo settings page and in the Odoo guide. t/tools/910 (set, unset and bad on both paths and in the check, and a second read within `max_age` served from the cache with one read of Odoo, on the vendored OOM and no Odoo).
- n972 (0793a75f) **a site's pool limits ship ON, low, with no swap, and the check says when a site meets one** (SM1512 R2, ruling 365; for the release after 0.17.11). An unset `CPU_QUOTA`, `MEMORY_MAX` or `RELAY_NICE` in a pool conf is now the default (`100%`, `768M`, `10`), all in one file, `tools/pool-limits.defaults`, which the launcher, both deploys and `lazysite check` read; the value `off` turns a key's limit off for that site. A conf that predates this gains the defaults at its next deploy, which says so in one line naming the three values. With `MemoryMax=` the drop-in also carries `MemorySwapMax=0` and `MemoryHigh=` at 90% of it, so a pool over its limit is killed and restarted (`Restart=always`, unchanged), never swapped. On a systemd host `lazysite check` reads the pool's cgroup (`cpu.stat`, `memory.events`, `memory.peak`) and its `pool limits:` line WARNs, naming the key to raise, on an `oom_kill` or `max` event or on CPU throttling in over 5% of periods; the counters are read, never reset, and an unreadable cgroup is said so. The container applies the default `RELAY_NICE=10` and warns only about a CPU or memory value someone set. The tarball flow installs the defaults file beside the launcher, and the file ships with the launcher everywhere it goes (the dev server's and the bench's engine, the deb, the container; t/lint/911 holds it); a launcher that finds it missing still starts and logs one line, since the limits are systemd's and only the default relay priority is dropped (a relay runs at the worker's own priority), while a bad value someone set is still refused by name and the deploys and `lazysite check` still refuse or FAIL a release without it. Tests: t/tools/894, 896 and t/integration/839 updated; 903 (`off`), 904 (no swap, `MemoryHigh=`, `Restart=`), 905 (the cgroup readings); t/lint/911 (no copy of the launcher without the defaults); 839 holds a launcher with no defaults file serving and logging the one line. Docs: `docs/OPERATOR.md`, SM1512, `docs/notices/pool-limits-on.md`.
- n971 (d9d32208) **the container could stop every site when a reload reached nginx before it was ready** (for the release after 0.17.11). The supervisor wrote the pid of the nginx it had just started and sent it a HUP at once; real nginx installs its signal handlers only after it has read its configuration, and a HUP before that kills it with the default action, so the supervisor logged `nginx exited (129)` and stopped every site (seen once in the suite, t/tools/864, after n967 had made the stub set its trap first). The supervisor now signals only the pid nginx writes to its own pid file (`LAZYSITE_NGINX_PIDFILE`, default the `pid` of the shipped `nginx.conf`, `/tmp/nginx/nginx.pid`), and only when that pid is the nginx it started or its child; the file is removed before nginx starts. A reload asked for earlier still runs `nginx -t` with the same refusal message, is kept, and the main loop sends the one HUP when the file appears. If nginx has not written its file in `LAZYSITE_NGINX_READY_WAIT` seconds (default 30) the supervisor says so once, naming the file, and keeps waiting without signalling anything. `run/nginx.pid` is unchanged. Stopping and `children_go` are unchanged. The stub nginx writes that file after its delay. t/tools/902 (a reload held while the stub is held, then sent exactly once; a file naming another process is never signalled).
- n970 (4263d0c1) **the way back from the deb to the tarball is one command the removal names, and `remove DOMAIN` puts back the domain's web template** (SM1540; ruling 364; for the release after 0.17.11). After a restore that left nothing behind, the `lazysite-hestia` postrm prints that the sites keep the code they have, which is fine, and the one command for an operator who wants the tarball's version back (`cd /opt/lazysite-0.17.11 && bash installers/hestia/lazysite-hestia-update-all.sh /opt/lazysite-0.17.11`, with the newest release folder under `/opt/lazysite-*` that holds the updater; when it finds none it says so and names what to look for); it runs nothing. In the lab a site the deb deployed was `not in scope (untouched)` for the tarball updater because of its channel: both deploys leave `update_channel: stable` unless `--channel` is given, and the 0.17.11 build is an `edge` one, so the channel rules refused it as written; nothing was changed. The first `deploy` (the deb's and the tarball script's, the same keys) records the Hestia web template and nginx proxy template the domain had before it switched them, in its registry entry as `prior_template=` and `prior_proxy=` (never replaced once recorded; none for a domain already on a lazysite template); `lazysite-hestia-domain remove` sets them back with `v-change-web-domain-tpl USER DOMAIN TEMPLATE yes` and `v-change-web-domain-proxy-tpl USER DOMAIN TEMPLATE`, says what it set, and with nothing recorded changes nothing and names the command (`default` the usual choice); a failing Hestia command is reported with the command to run by hand and the rest of the removal goes on. SM1543 (lazysite in Hestia's Quick Install App list) is filed as declined. Docs: the Hestia install runbook ("Going back to the tarball", "Taking a domain off lazysite"), SM1540, `remove`'s help and manual. t/tools/892, 897.
- n969 (0ed88b6c) **a site's pool carries its own CPU, memory and priority limits** (SM1512 R2; for the release after 0.17.11). Three optional keys in the site's pool conf: `CPU_QUOTA=150%`, `MEMORY_MAX=768M` and `RELAY_NICE=0-19`; unset is no limit and no change from before. On a systemd host both deploys (`lazysite-hestia-deploy.sh` and the deb's `lazysite-hestia-domain deploy`, held to one another by the parity harness, t/tools/894) check the values, refuse a bad one by name, and write `/etc/systemd/system/lazysite@DOMAIN.service.d/50-limits.conf` (`CPUQuota=`, `MemoryMax=`) for that instance only, then `daemon-reload`; with neither set the file is removed. A limit takes effect when the pool next restarts, and the deploy says so. The takeover and the restore never touch a drop-in directory (t/tools/895). `RELAY_NICE` lowers the priority of the child a relayed request runs in (never a worker, so the cached pages keep theirs), on systemd hosts and in the container; the container has no systemd, so `CPU_QUOTA` and `MEMORY_MAX` are ignored there and said to be. `lazysite check` has one `pool limits:` line and a WARN naming the deploy when the conf and the drop-in differ (t/tools/896). `getpriority` of the relay's child and of the workers: t/integration/839. Docs: `docs/OPERATOR.md`, `installers/hestia/INSTALL-RUNBOOK.md`, `installers/docker/README.md`. The proof that the limits change the order of degradation stays SM1516's lab test.
- SM1540 step 5 (3d9149c5) **the install-origin marker names the installed version, and a probe that cannot resolve the site's name says so** (n968, from the lab proof on a real Hestia host; for the release after 0.17.11). Two findings. (1) After the takeover at 0.17.11 the debs were rolled out to 0.17.99 and `/var/lib/lazysite/install-origin` still said `version=0.17.11`: the version at takeover, named as if it were the installed one. `version=` is now the installed version, rewritten by the postinst's verb (`lazysite-hestia-domain takeover`) on every configure with every other line kept; a new `adopted-version=` records the version the host had at takeover (`unknown` when its own marker did not say), is written once and never changes; a marker written before this gains it on the first configure, from the `version=` it finds, before `version=` is rewritten. A marker the deb did not write (`origin=tarball`) is left alone. The tarball flow's writer is unchanged. No code read `version=`; the postrm reads only `adopted-from=tarball`, so the restore holds. (2) The rollout's routing check and ACL probe said "the site root did not answer" and "got no usable answer" for a site whose name did not resolve on the host (the lab's `*.lab.test`), though the site was serving. `lazysite-check` (which both flows run) now asks whether the name resolves from the host when nothing answers and says `the site's name does not resolve from this host (NAME), so the probe could not reach it; it was not tried at an address`; no probe is sent to a guessed address, and a name that resolves but does not answer keeps the old messages. Both sides of the deploy parity harness run the same check, so the messages are one. t/tools/895 (an upgrade, an old marker, a second configure, a host with no marker, a deb-only host, the postrm after an upgrade), t/tools/894 (resolution and curl stubbed; no DNS, no request).
- SM1540 step 5 (84230809) **the install-origin marker names the installed version, and a probe that cannot resolve the site's name says so** (n968, from the lab proof on a real Hestia host; for the release after 0.17.11). Two findings. (1) After the takeover at 0.17.11 the debs were rolled out to 0.17.99 and `/var/lib/lazysite/install-origin` still said `version=0.17.11`: the version at takeover, named as if it were the installed one. `version=` is now the installed version, rewritten by the postinst's verb (`lazysite-hestia-domain takeover`) on every configure with every other line kept; a new `adopted-version=` records the version the host had at takeover (`unknown` when its own marker did not say), is written once and never changes; a marker written before this gains it on the first configure, from the `version=` it finds, before `version=` is rewritten. A marker the deb did not write (`origin=tarball`) is left alone. The tarball flow's writer is unchanged. No code read `version=`; the postrm reads only `adopted-from=tarball`, so the restore holds. (2) The rollout's routing check and ACL probe said "the site root did not answer" and "got no usable answer" for a site whose name did not resolve on the host (the lab's `*.lab.test`), though the site was serving. `lazysite-check` (which both flows run) now asks whether the name resolves from the host when nothing answers and says `the site's name does not resolve from this host (NAME), so the probe could not reach it; it was not tried at an address`; no probe is sent to a guessed address, and a name that resolves but does not answer keeps the old messages. Both sides of the deploy parity harness run the same check, so the messages are one. t/tools/901 (an upgrade, an old marker, a second configure, a host with no marker, a deb-only host, the postrm after an upgrade), t/tools/900 (resolution and curl stubbed; no DNS, no request).
- n966 (189fc479) **the container's supervisor leaves nothing running when it is told to stop** (follows n959; for the release after 0.17.11). A TERM that arrived while a site was being started on demand could end `entrypoint.sh` with that site's supervisor, its pool and its runtime still running: the site's supervisor was found by the pid file written after it was started, and its pool and runtime by variables set after they were started, so a signal between the start and the record found nothing to stop; and a site could still be started by a scan that a TERM had interrupted. In the container, PID 1's exit hid it; under `lazysite-sites` or a supervisor restart the pool kept its socket. Now TERM stops every job from the job table, no site, pool or runtime starts once stopping has begun, and the supervisor tells what is left again each second and ends it after ten. t/tools/861 (a TERM at six moments of an on-demand start, and nothing left holding the test's directory; it fails against the old script), and t/tools/393, 395, 396, 732, 810, 861, 864 start each container as its own process group and sweep it (TERM, KILL) however the test ends.
- SM1541 (73387d21) **a `?v=<hash>` static address is kept a year on every path the engine answers, shown by a trace through real nginx, Apache and a pool worker; the hash is kept by the file's whole identity** (n963; for the release after 0.17.11). A site on a pool measured `no-cache, must-revalidate` on `/<app>/assets/<file>?v=<hash>`. Its engine, `v0.17.9-25`, predates SM1533 (0.17.10), which built the rule into the processor; on 0.17.10 and later the pool, the CGI, the auth wrapper and the dev server answer a matching `?v=` with `public, max-age=31536000, immutable`, and a stale `?v=`, none, and a protected file are as before. The trace (docs/feature-requests/SM1541) names who answers on each shipped vhost: `install.pl` lays `lazysite/auth/acls.json` on every installed site and the SM223 rules then send every static to the engine, so an installed site is answered by the engine on every vhost; a site with no store is answered by nginx's `try_files` or Apache directly, which cannot compare a hash and send no engine header (the path is documented, no vhost changed, nothing is added to nginx or Apache for lazysite's pages). A fault found on the way: `Lazysite::StaticVersion` kept the hash by (size, mtime in whole seconds, inode), so a second write of the same size inside one second left the key as it was and the old hash was taken for the new bytes, kept a year at an address that no longer named the file. It is now kept as the pooled worker keeps its parsed conf (SM1512 R3): device, inode, size, mtime and ctime at the clock's resolution, a file stamped in the last quarter second is not kept, and an entry in the old format is recomputed. Docs: the layouts guide's Cache section, `docs/architecture/performance.md`. t/integration/845 (fails against a processor that never matches), t/unit/lib/330.
- n965 (1f682e6e) **a basket payment keeps the order's access token that `pay.payable` returns** (ruling 353, boom 0.54; completes the n962 work; for the release after 0.17.11). A visitor paying for a basket names no order, so the attempt had no token and was held `no-access-token`. From boom 0.54 `pay.payable` without `order` adds the found order's portal `access_token` to its report; `Oom::payable` passes it through when it is a string of printable ASCII, 1 to 128 characters (anything else is dropped, not refused), and the start keeps it with the attempt when the request named none. A token the request named wins. The token is in no note, log line or response. An older boom answers with no token and the attempt has none, as before. The card-payments guide says a basket payment's token comes from boom 0.54 and later. t/unit/payments/101.
- n962 (c6935254) **the payment hand-off runs `pay.settle` and keeps the order's access token with the attempt** (SM1158, ruling 353; boom 0.51 and pay pack 1.1.0; for the release after 0.17.11). `pay.record` acts for a signed-in customer and the scheduled hand-off has none, so it was refused `no-person`. The hand-off now calls `pay.settle`: `pay.record`'s parameters plus the order's `access_token`, run as the Odoo service credential alone (SM1538), planned and applied in one call, the answer read as `custom[0].returned`. The token is the order's own, the one `pay.payable` accepted when the visitor started the payment; it is stored in the attempt's file (`lazysite/payments/attempts/`, the file's own mode, 0660), dropped from it when the hand-off ends (posted, held for a person, or given up), and never in a log line, a command line, an error, a page, the call record or a spent plan's records (the Odoo extension nulls `access_token` there, and scrubs it from the text of a fault it logs). A start that reuses an open attempt made before the token was kept gives it the token. An attempt with no stored token (made under 0.17.11, or a basket start with no order token) is not sent: it is held, reason `no-access-token`, to be recorded in Odoo by hand, as ruling 353 says. `recorded` is `done` for `created` 1 and 0 alike, and a retry with the same PaymentIntent still follows `post_processed`; an apply that lists a change as unknown is retried as the same call on the hand-off's schedule (three days at most), and OOM never makes a second transaction for it. Every refusal in boom's list is mapped and tested: a person's (`conflict`, `not-found` without echoing the token, `changed`, `amount-mismatch`, `cancelled`, `already-paid`, `not-a-quotation`, `expired`, `nothing-to-pay`) is held with the reason and a sentence for the operator; a configuration fault (`no-service-credential`, `not-permitted` with `pay_settle = off` or without the provider group, `no-provider`, `provider-disabled`, `no-payment-method`, `postings-mismatch`, `not-applicable`) names its setting; `usage` is logged at ERROR as a bug of ours. A `payments_handoff_binding` for any other operation is a configuration fault (`wrong-operation`) and nothing is sent to it. `lazysite check` has one payments line: whether the hand-off can run, meaning the service credential is set, with no call to Odoo. Attempts made under 0.17.11 are recorded in Odoo by hand. The card-payments and Odoo guides say boom 0.51 and the pay pack 1.1.0 are needed and that the hand-off runs as the service credential. t/unit/payments/100, 93 to 98, t/unit/odoo/262 and 263, t/integration/835.
- SM1542 (c46c3cc9) **an Odoo binding's `fixed:` value may hold commas, and a page is told when the Odoo sign-in completes** (n964, from the BOOM Lab demo shop; for the release after 0.17.11). A `name=value` list in a binding is split on commas, so `fixed: model=res.partner,fields=name,street,city` was refused and a binding could not pin a comma-list parameter such as boom's `core.read` `fields`. A value may now be written in double quotes and hold commas: `fixed: model=res.partner, fields="name,street,city"`; inside the quotes `\"` is a quote and `\\` a backslash, any other backslash, an unterminated quote and text after the closing quote are refused; a value without quotes is read as it always was. It serves `fixed`, `params` and `file_params` (the last two hold parameter names, which never hold a comma). The editor, the control API, MCP and `lazysite-handlers.pl` store the text and read it back unchanged. The browser helper (`lazysite-odoo.js`) now dispatches a `CustomEvent` `lazysite-odoo:signed-in` on `document` once per successful sign-in (through `data-ls-odoo-signin` after the page's `data-ls-odoo` regions are refreshed; straight away for a page's own `LazysiteOdoo.prompt()`), with `detail` `{name}` and never a credential; a refused or cancelled sign-in fires nothing. Docs: `docs/odoo`, `docs/app`. t/unit/odoo/267, 268.
- n959 (2fbe2064) **each site in the shared container runs as its own Unix user** (SM1361 R1, ruling 332; rulings 359-362; for the release after 0.17.11). Every process in the container ran as `www-data`, so a flaw that gave code execution in one site's pool reached every other site's stores, accounts, keys and secrets. Now a site is a numeric uid from `/srv/sites/uids.conf` (`NAME UID`, 20000-59999, gid = uid, never reused, no passwd entry; `lazysite-spawn uid` allocates it under a lock and refuses a line it cannot read). The container's one root process is the supervisor and `installers/docker/lazysite-spawn`, which it goes through for everything that touches a site: `prepare` makes a site's folder its uid's, 2770, with nothing for the world (a `www-data` folder is walked once, at the site's first start after the upgrade, modes first, never through a symbolic link, and marked `.owner-migrated` and `.pre-r1-owner` last); `run` runs the installer, the check, the account tool, a brief, an export and an import as the site's uid and its own group only; `pool` and `daemon` start `lazysite-pool.pl` and `lazysited.pl` as root, told `uid:gid`, so they bind and drop themselves (neither starts for a name with no uid: t/lint/673); `front` runs nginx and the waker as `lazysite-front` (uid and gid 19000, made in the image), and each socket is the site's uid's in that group, 0660. `lazysite-pool.pl` (`USER=`, `GROUP=`) and `lazysited.pl` (`--user`) take `uid:gid` beside a name, never root by uid or gid; the pool's new `KEEP_SOCKET_GROUP=0` (default 1, ruling 311 as before) keeps its own group alone, which the container sets, so no site's pool can connect to another's socket; `lazysite-check.pl` reads digits as a number for `--owner` and `--group`. Compose: `user: "0:19000"`, `cap_drop: ALL` and `cap_add: SETUID, SETGID, CHOWN, FOWNER` (no `DAC_OVERRIDE`), `no-new-privileges` and the read-only root stay; the supervisor reads nothing inside a site's folder. `lazysite-sites chown-back NAME|--all` is the rollback to the image before this one (stop, hold, give the folder back to `www-data`, take the markers away). Not built, and named as residual risk: quotas, per-site `/tmp`, network namespaces and user-namespace remapping. Not proven without Docker and root, and named for the lab: real separation, the capability set, numeric uids on a read-only root, nginx through the socket group, uids kept across a rebuild, a real migration, the walk's time at scale (SM1516), and `git`, mail and Odoo with no passwd entry. docs/SECURITY.md (the SM1361 R1 entry and the STRIDE row), docs/architecture/security.md, installers/docker/README.md. t/tools/860-864, t/unit/daemon/18, t/lint/673; t/tools/210, 393, 395, 396, 732, 810, t/lint/563 and t/integration/825 follow the changes.
- SM1535 (cc995c07) **a form checks that an email address can be delivered to** (ruling 342, n948; for the release after 0.17.11). A form that sets `email_check: domain` or `email_check: mailbox` checks every field it declares as `email` that holds a value, once the submission is otherwise going to be accepted (after the honeypot, the time token, the rate limit and the spam checks, and not for a quarantined one). `domain` looks up MX, then A, then AAAA (`Net::DNS`, new: `libnet-dns-perl`, a Recommends, in the container image, lazy-required); `mailbox` also asks the address's own mail server as an ordinary MTA would, on port 25 only (EHLO, STARTTLS whenever offered with no certificate check and EHLO again, MAIL FROM the address the notify mail goes out as, one RCPT TO, RSET, QUIT; never DATA; two hosts at most; a 250 is verified), and never connects to a loopback, private, link-local, CGNAT, multicast or other non-public address, v4 or v6, judged on the resolved address just before connecting (`private-address`, the next MX is tried); each mail host gets at most one session in five minutes and 20 a day per site (`rate-capped`; ruling 350). Only a definite answer refuses (NXDOMAIN, no MX/A/AAAA, a null MX, a 550, 551 or 553), and the visitor is told only "That email address cannot receive mail. Please check it." with what they typed kept; SERVFAIL, a timeout, a 4xx, a non-public mail host, a rate cap and a missing `Net::DNS` accept the submission and store `_email_unverified` with the reason (`timeout`, `temporary`, `private-address`, `rate-capped`, `servfail`, `no-resolver`), shown on the submission. Six seconds for the whole check, every query, connection and SMTP step bounded inside it; an answer cached 24 hours in `lazysite/cache/email-check/` (a refused and an accepted one, not an unverified one); five checks per address per hour. The page says "Checking your email address..." and holds the button. `lazysite check` warns when outbound port 25 looks blocked on a site with a `mailbox` form and makes no connection otherwise. Off by default; a missing key is off. The sender chain of the notify mail moves to `Lazysite::Mail::resolve_sender` (the Form SMTP extension calls it; no change in what it sends). Docs: the forms guide, one sentence in `docs/POLICY.md`, `docs/reference/host-dependencies.md`, and a pending `docs/SECURITY.md` entry (the server now makes DNS and SMTP connections a visitor causes). t/unit/forms/156, 157 and 158, t/unit/tools/90.
- SM1536 (b0a56705) **a new form quarantines a sender at the site's own domain, by default** (ruling 343, R1-R3; for the release after 0.17.11). A form's conf is made by four writers - `form-targets-save` (`bind_form`, `lazysite-handlers.pl bind`), `form-notify-save`, `form-uploads-save` and `form-spam-save`; `create_form` and a `:::form` block write a page, not a conf, and a form with no conf refuses every submission. Each writer, when the conf did not exist, now writes `spam_own_domain: on` beside the rest (`_new_form_defaults`, `lib/Lazysite/Handlers.pm`), so the SM930 check holds a submission whose sender field is an address at the site's own domain, with its reason, exactly as before; there is no new outcome. An existing conf is never rewritten and an upgrade migrates nothing: a conf without the key still means off. The opt-out is the existing key, `spam_own_domain: off`; the Handlers page shows it in each form's Spam keywords section ("Hold a sender at this site's own domain") and turns it off and on through `form-spam-save`, which takes a new `spam_own_domain` (on or off; MCP `set_form_spam_keywords`), gated `manage_forms` as before. Docs: `docs/forms` (the own-domain section), `docs/reference/control-api-actions.md`, a pending `docs/SECURITY.md` entry. t/unit/forms/153 (every writer writes the key; a new form quarantines an own-domain sender, an existing form without the key does not, `off` lets it through; fails on main), t/unit/manager/991 (the control round-trips the key and is gated; fails on main).
- SM1540 (7f482cfd) **the deb's Hestia tools reach parity with the tarball deploy** (n957, rulings 355-358; step 1 of the takeover design, filed as SM1540; steps 2-5 are not built). `lazysite-hestia-domain add` merges into an existing `/etc/lazysite/sites.d/<domain>` entry instead of overwriting it, so `pool=on|off` and any key it does not set survive; the CLI's registry reader and writer carry `pool=`; the channel defaults to `edge` on Hestia, as the tarball deploy does; the pool conf carries `CGIBIN=` and the daemon conf `ENGINE=<domain root>`, so the runtime runs the site's own engine; `lazysite-hestia` Depends on `libfcgi-perl` and `libfcgi-procmanager-perl` (the pool is the Hestia default); and `/var/lib/lazysite/install-origin` records `origin=deb` or `origin=tarball` (written when absent, never over an existing one; `LAZYSITE_INSTALL_ORIGIN` moves it for tests). t/tools/852, t/tools/853; t/tools/66 and 811 name the new keys.
- SM1540 step 4 (c90ed0c0) **installing `lazysite-hestia` over a tarball Hestia host takes the host over without interrupting it, and removing it puts the tarball back** (n961, rulings 355-358; step 4 of the takeover design; step 5, the lab proof, is not built). The postinst runs the new `lazysite-hestia-domain takeover` on every configure. A host the tarball flow installed (its pool launcher at `/usr/local/lib/lazysite/tools/lazysite-pool.pl`, or a `lazysite@`, `lazysited@` service or timer in `/etc/systemd/system` that names that path or is a copy a release shipped) is recorded in `/var/lib/lazysite/install-origin` as `origin=deb`, the version, `adopted-from=tarball` and what was found (the one place the marker is rewritten over an existing one; a host with no tarball install gets `origin=deb` from the step 1 writer as before). Then it does only what cannot interrupt serving: each of the three units and the launcher that is, by sha256, a copy some tarball release shipped is kept under `/var/lib/lazysite/adopted` with a manifest line saying where it came from, and the unit is removed or the launcher replaced by a link to the package's; one `systemctl daemon-reload` follows when a unit went. No pool or runtime is stopped, started or restarted: they move to the package's launcher and units at the next `lazysite-hestia-domain rollout`, which the install says in one line. An edited file stays and is named. A second configure (an upgrade) changes nothing and prints nothing. The list of what the tarball shipped is `installers/hestia/tarball-shipped.sha256` (the sha256 of every copy at the 160 release tags that held one: 19 copies), made by the new `tools/gen-tarball-shipped.pl` and shipped in `lazysite-hestia`; t/lint/674 fails when the working tree's copy of any of the four files is not in it, so a release that changes one cannot ship without regenerating it. `apt remove` runs the new `debian/lazysite-hestia.postrm`, POSIX shell because it runs after the package's tools are gone: every kept file goes back, byte for byte, to the path the manifest records, the launcher's link is replaced by the kept launcher, the marker goes back to what the host had, and one daemon-reload follows; a file an operator put at a path since is never overwritten, it is named and left, and `purge` removes `adopted/` only once everything in it is restored. The tarball updater run on a host the deb has taken over would undo the takeover (it reinstalls the units and the launcher); the tarball scripts are not changed. Environment overrides for tests: `LAZYSITE_TARBALL_UNIT_DIR`, `LAZYSITE_POOL_LAUNCHER_DIR`, `LAZYSITE_ADOPTED_DIR`, `LAZYSITE_TARBALL_SHIPPED`, `LAZYSITE_DEB_LAUNCHER`. `debian/lazysite-hestia.README.Debian` and the runbook say what the install does on a tarball host, the one rollout after it, and the rollback. t/tools/890-893, t/lint/674.
- SM1540 step 3 (c2921b7b) **`lazysite-hestia-domain rollout`: the debs update every Hestia site in one command** (n960, rulings 355-358; step 3 of the takeover design; steps 4-5 are not built). `rollout [--list] [--verbose|-v] [--templates] [--rebuild] [--rebuild-exposed] [--proxy] [--reapply-acls] [--reapply-acls-dry-run] [--force-security]` is a port of `lazysite-hestia-update-all.sh`, function by function, run from the debs (the release at `/usr/share/lazysite`, the templates at `/usr/share/lazysite-hestia/templates`): every option of the script, its table, summary and findings line for line, and its exit statuses (0, 1, 2, 3; a site whose deploy ends with status 6 is `FAILED (status 6)`). Each site's update is the step 2 `deploy`, run in process. The script's `STAGE_DIR` is the package's release, so a word that is not an option is a usage error; its three "no ... under STAGE" refusals are one, and the hint after the excluded domains names `rollout --list`, not the lister, which the deb does not ship (its listing is ported). The script gained a functions-only guard (`LAZYSITE_UPDATE_FUNCTIONS_ONLY`, no change in behaviour) so the parity harness can source it. Each port has a parity test against the same fixture; the whole-run tests cover a host with a CGI site, a pooled site, an orphaned template domain (SM1537), a stale vhost, a template refresh and a deploy that fails with status 6; what the deb does differently is declared in the tests and a declaration that does not occur fails. The real repair and probe, `install.pl` and the FastCGI pool are stand-ins in the fixture. `debian/lazysite-hestia.README.Debian` and the runbook name `rollout` for deb hosts. t/tools/870, 881-889.
- SM1540 step 2 (98242310) **`lazysite-hestia-domain deploy`: the debs deploy a Hestia site in one command, and a pool that does not start fails the deploy** (n958, rulings 355-358 and 356; step 2 of the takeover design; steps 3-5 are not built). `deploy USER DOMAIN [--sysop NAME] [--channel edge|beta|stable|certified] [--pool on|off]` is a port of `lazysite-hestia-deploy.sh`, function by function, run from the debs (the release at `/usr/share/lazysite`, the templates at `/usr/share/lazysite-hestia/templates`; `LAZYSITE_RELEASE_DIR` moves the first, `LAZYSITE_HESTIA` finds Hestia): a new site is installed and an existing one, from either flow, is adopted and upgraded rather than refused. The options and the environment (`LAZYSITE_FORCE_SECURITY`, `LAZYSITE_APPLY_TEMPLATE`, `LAZYSITE_STARTER`, `LAZYSITE_RELOAD_NGINX`) are the script's, as are its exit statuses (0, 1, 2, 4, 5); the script's `STAGE_DIR` is the package's release. F1: before it applies `lazysite-app` (a first deploy) or `lazysite-proxy` the deploy copies the template into Hestia by the updater's rule (a missing one is installed, one that differs is replaced and the old copy kept as `.bak-STAMP`) and stops with a FAILURE line when it cannot; `debian/lazysite-hestia.install` ships `lazysite-app.{tpl,stpl,sh}` and `lazysite-fcgi.sh`, which the package lacked. Ruling 356 (F2), in the deb's deploy and in the tarball script alike: before a pool is started the site's own processor is compiled as the site user (`perl -c`), and the first missing module is named with its Debian package; when the pool does not answer the unit's last ten journal lines are quoted; the line is `FAIL: pool:` (it was `WARN:`), the summary gets a `pool: FAIL - why` line, the site stays on `lazysite-app` and keeps serving, and the deploy ends with exit 6, a status the updater reports as FAILED. The port is held by `t/lib/DeployParity.pm`, which runs a shell function of the script (sourced with `LAZYSITE_DEPLOY_FUNCTIONS_ONLY=1`) and the Perl sub of the same name against one fixture and compares the files left, the host commands called, the lines printed and the globals set; the deb's deliberate differences (the package ships the launcher and the units, the conf headers and the marker name the flow) are declared in each test, and a declaration that does not occur fails. Writing it found one fault in step 1's marker writer (a directory that could not be made died where the script is silent), fixed, and three quirks of the script that the port keeps and SM1540 names. t/tools/870-880; t/tools/790, 874 and 876 name the FAIL line.

- n956 (ce40d837) **a pooled worker holds the parsed `lazysite.conf`, keyed by the file's identity** (SM1512 R3). Every request re-opened and re-read the conf from about seven places in its `config` phase (the site vars, the proxy identity three times, the security-header settings, the account and manager switches, the domain-access and extension lists) and re-split it each time. The worker now reads and splits the file once per identity (device, inode, size, mtime and ctime as `Time::HiRes::stat` gives them, never the mtime alone) and every reader asks that held copy (`_conf_snapshot` in `lazysite-processor.pl`). A save inside the same second, a rename over the file, a chmod and a removal are each seen on the next request, and a file that cannot be read is not served from the hold; the hold is per process, in memory, never shared and never on disk, and under CGI (one request per process) it is read once and used once. Every value derived from the file per request (the host's alias, the nav, the environment) is still computed per request, and what the readers are handed is a copy, so a request cannot change what the next one sees. Tests: `t/integration/838-a-pooled-worker-holds-the-parsed-conf.t` (parsed once across N requests, a same-second same-size edit, a rename over, a removed and an unreadable file, a request that mutates its config); `t/lint/55` gives its extracted copies a plain reader.
## 0.17.11 - EDGE: every dynamic request on a pooled Hestia site goes through the pool, a site takes a card payment for an Odoo quotation, and the shared container starts a site on its first request (2026-12-01)

- n953 (fb7be43d) **a seeded `smtp.conf` sets no method, so the pool's SMTP default applies** (SM1534, ruling 354, 0.17.11; found by n945, F3). `starter/lazysite/forms/smtp.conf.example` had the live line `method: sendmail`, and the installer lays it down as `lazysite/forms/smtp.conf` byte for byte, so every installed site said sendmail and ruling 345's default (SMTP to 127.0.0.1:25 under a pool) never applied: a fresh pooled site's form mail failed under `NoNewPrivileges` and `lazysite check` warned. The example now sets no method and its comment says what each value is and what happens with none (under a pool, SMTP to 127.0.0.1:25; with no pool, the local sendmail at `sendmail_path`, as before, so a non-pooled site delivers as it did). The upgrade replaces a `smtp.conf` that is byte-identical to the example 0.17.10 shipped (a sha256 list in `install.pl`, `_old_shipped_sha`, since the state file's baseline cannot tell it for a site whose state predates the entry or whose baseline a preserve moved to the new sha), keeps its mode, and the install summary lists it under `Updated:`; an edited file is never touched, and on a pooled site `lazysite check` keeps its WARN for `method: sendmail`. The forms guide says both. t/tools/851 (a fresh install's file, the pool's SMTP and the non-pool sendmail from it, the replace with each state, the edits left alone).
- n950 (0b48a8c0) **an Odoo connection carries a service credential, for the operations that act for a person** (SM1538, rulings 351, 352). OOM refuses every `shop.*` operation (the reads, `shop.catalogue` and the rest, as much as the writes), `pay.payable` and `pay.record` as `no-service-credential` without one, and the extension had no setting for it. `odoo_service_login` and `odoo_service_key_file` are one service credential for the site's connection, not one per binding (OOM uses it only for an operation that acts for a person, taking the person from their own session): both set is on, neither is off as before, one alone is refused when the connection loads naming the one missing, and a service login equal to `odoo_login` is refused naming both. In-process OOM is given `act_as_conf`, an owner-only (0600) ops config of the connection's url and db, the service login and the path of its key file, written in `lazysite/odoo/service.conf` and rewritten when the settings change; through oomd the generated config gains the credential (label `service` unless taken) and `act_as`, and the config save signals the reload it already did. The key file must deny group and other, be owned by the site's user and lie outside the docroot or inside its `lazysite/` directory (realpath; refused at load and FAIL in `lazysite check`); one that is not is not handed to OOM, the log names the path and mode, never the key. `lazysite check` reports both set, the key file's mode and the login difference, and never signs in. `Payments::Oom`'s `no-service-credential` fix names the two settings and `no-person`'s says the scheduled hand-off runs with no signed-in customer, so the payment is recorded in Odoo by hand until OOM supports it (ruling 352; the hand-off is unchanged). The Odoo and card-payments guides say what the login is for and that it is never an administrator. t/unit/odoo/265 and 266, t/unit/payments/99.
- SM1539 (026601d7) **an upload over the size limit gets the engine's JSON refusal, not a front 502 page** (ruling 351; seen on edge 0.17.10: a 12 MB upload against the 10 MB `manager_upload_max_mb` came back as nginx's HTML 502 in 0.8 s, and the Files page showed "Unexpected token '<'"). The manager API's `file-upload` size gate answered before it read the body and exited; under a web server's CGI handler the server was still writing the body into a script that had gone, and the proxy in front gave up with its own page. The gate now reads and drops the body first (64 KB chunks, none kept, at most 64 MB or the limit if higher, at most 20 s) and then gives the refusal, status 413, which now names `manager_upload_max_mb`. A pooled site did not drop the connection (the relay reads the body and the FastCGI library discards what is left; t/integration/836 sends 20 MB past a 1 MB cap and reads a whole answer), but its relay's body-cap 413 for a request to the manager API was text/plain, which the Files page could not read; it is now the JSON `too-large` refusal, naming the cap and `front_max_body_mb`, and every other surface keeps its plain 413. The Files page shows a reply that is not JSON as its HTTP status and "the upload was refused by the server (size limit?)". t/integration/836 and 837 and t/unit/manager/993 fail on main. `docs/SECURITY.md` has the pending assessment.
- n943 (9908a0ff) **the Backups page lists the site packages for an account that holds `manage_domains` only** (R4, edge 0.17.10). `loadBackups` filled the content, site-package and full-system lists from one `backup-list` call, which needs `manage_config`, so that account's package list stayed at "Loading..." with no Download button although `site-backup-download` serves it. A new read-only `site-backup-list` (`manage_domains`, no MCP twin yet, not instance-wide) answers the site packages only, each one filtered by the rule the package download and delete use, so a domain-confined manager lists its own domains' packages and no others. The page asks both actions and fills each list from the one that answered; a list whose action was refused shows the server's refusal in its place, never "Loading...". The content and full-system lists stay `manage_config`; an account with `manage_config` and not `manage_domains` reads the packages from `backup-list` as before. t/unit/manager/990.
- n943 (9c14b486) **the URL remapper page renders as HTML** (R1, edge 0.17.10). `starter/manager/remap.md` indented its card's markup; the Markdown renderer ended its HTML block after the `remap-note` div and read the rest of the card as an indented code block, so the rule table and toolbar were printed as escaped text, `#remap-errors` and `#remap-rows` did not exist and `loadRemap` threw at `errs.textContent`. The card's markup is now flush left, as on the other manager pages. t/unit/manager/989 renders every shipped manager page through the processor (the remapper fails it on the old source; no other page holds the trap).
- n944 (f94bab01) **payments meet OOM 0.48 as released: a wrongly configured site stops retrying and names the setting, and a recorded payment's posting is watched** (SM1158; OOM's pay pack 1.0.0, `packs/pay/README.md`). `pay.record`'s `refused/postings-mismatch`, `not-permitted`, `no-provider`, `provider-disabled` and `no-payment-method` were answered as a retry, so a site whose Odoo was not set up retried every payment for three days; they, and `not-applicable`, `no-service-credential` and `no-person`, are now a `config` refusal: flagged on the first try with `kind: config`, the reason, the setting to fix and what to change (`postings-mismatch` names both values OOM gave: `Lazysite::Odoo::fault` passes that one refusal's sentence, through the usage filter), logged at ERROR each time, and off the retry schedule. The payment is taken and `pay.record` is idempotent, so a config-flagged hand-off is tried again hourly, one call a try, for seven days: once the operator fixes the setting the next try records the payment and clears the flag, and after seven days it is `config_gave_up` with a WARN that a person must record the payment in Odoo. A person's refusals (`changed`, `conflict`, `amount-mismatch` ...) are still never retried. `Lazysite::Payments::Oom::classify` maps every refusal code the README lists, and t/unit/payments/97 fails when one is unmapped. `pay.record` now reports `post_processed`, false until Odoo's cron posts the payment: the hand-off is `done` with `posted` 0, asked again with the same PaymentIntent after 15 minutes and then hourly until `posted` 1, or for a day, then `post_gave_up` and a WARN that the cron is not running; nothing else waits for it. `pay.choices` is read as the README shapes it (no change). The guide says what the operator makes in Odoo. t/unit/payments/97 and 98, t/unit/odoo/264.
- n942 (6d1f9970) **the four suite failures on the 0.17.11 stack, each fixed at its cause.** `lazysite check` reported a pooled site whose `smtp.conf` says `method: sendmail` as `INFO` (SM1534, ruling 345); a check level of that spelling is outside the one OK/WARN/FAIL vocabulary t/tools/64 holds, and the site's form mail may not be sent, so it is now a `WARN`. The other three were tests and generated docs behind the code: t/integration/114 now calls `payments-postings-set` and `payments-handoff-run` as a confined caller (both are instance-wide and refused), t/tools/30 holds the pool templates by what they now are (no ScriptAlias, no ExecCGI, `/cgi-bin/` and `/dav` proxied to the pool, and the pool front door's route wrapping the processor and the manager API), and the capability map and control API action reference are regenerated.
- n937 (05a65c84) **`lazysite acl --domain NAME` and `acl --all` run the acl command** (open since n931). `run_tool_per_site` put `--docroot D` ahead of the caller's arguments; `lazysite-acl.pl` reads its first argument as the subcommand, so it took `--docroot` for the subcommand and stopped with `lazysite acl: --docroot is required`. The CLI now hands a tool that reads its subcommand first (`%TOOL_VERB_FIRST`: `lazysite-acl.pl`) the caller's subcommand ahead of `--docroot`. A call with no subcommand (`acl --domain NAME --help`) is passed through as given. t/unit/tools/89 fails on the code before this change (5 of 7).
- SM1532 (7fbf1283) **the Odoo endpoint says when it could not check the site session** (n923b, ruling 340). On a site with the Odoo site sign-in on, the first
  `?csrf=1` after a sign-in ended the person's Odoo session without a word when the verifier could not run the sign-in provider (a pool worker given
  `LAZYSITE_EXTENSION_DIRS` without `LAZYSITE_DEV_SERVER`: verdict `odoo-failed`), and the write the page made next was refused 401 `signin-required`
  while the reads before it answered. The session still ends (fail closed), but a check that could not be made (`<provider>-failed`, `cannot-tell`) is now
  said: the `?csrf=1` reply carries `site_session: "unchecked"` and `site_session_reason`, the page script shows a message to sign in again or contact the
  site operator, and the log line is an ERROR naming the cause. Every other verdict is unchanged. t/integration/828 and t/unit/odoo/261.
- SM1532 (8d277d67) **a write oomd holds reaches the page as its hold, and an apply that says nothing is an error** (n923b). With `odoo_daemon: on`, oomd answers a plan
  whose every change is held or skipped (a clock-in with no position) as `nothing` with no result, and the engine made that an applied answer with an empty result
  (`total 0`, no `changes`, no `counts`): a pooled site's page said "Clocked in." for a write Odoo held, where the in-process answer carries the hold and its reason.
  The result is now built from the plan's own held and skipped changes, with their reasons, and the endpoint answers an applied write whose result holds no change and no
  count as 502 `empty-result` (an ERROR is logged) instead of a success. t/integration/832 fails on the code before this change.
- n931 (377d3874) **pay-48: OOM's answers** (OOM commit 8bf607d; SM1158). `pay.choices` is read in OOM's shapes: `method_lines` is the only name (the `payment_method_lines` alias is gone), a method line carries `journal_id` and `payment_provider_id`, a journal its `type`, a provider its `journal_id`; with the service login unable to read `payment.provider` (Odoo 18.0, administrators only) `providers` is `null` and `providers_reason` says why. `payments-postings-set` now takes the method line and its journal and sets `provider_id` from the line's `payment_provider_id`, so nothing depends on reading providers: a line with no provider is refused naming it, a journal that is not the line's is refused, and a `provider_id` in the request is not taken. `refused/usage` is flagged for a person and never retried (it was retried). `livemode` is sent as a JSON boolean (it was `0`/`1`) and `amount`, `fee`, `net` as strings whatever the caller held. `t/lib/FakeOomPay.pm` answers in the confirmed shapes and refuses a money field in the wrong form as `usage`. t/unit/payments/92, 93 and 95 changed with it: the old ones asserted the number `livemode`, a retried `usage` and a provider id taken as given.
- SM1158 (94c41a7d) **a site takes a card payment for an Odoo quotation: the start, the hand-off, the sweep, the postings and the guide** (S5-S7, 0.17.11, n928;
  built to OOM's `pay-48`). With `payments_order_binding` set, the start (`lazysite-pay.pl?start=1`) asks `pay.payable` through that Odoo binding, refuses an
  order that is not payable with the reason (409 `not-payable`), takes the amount, currency and the quotation's `version` from Odoo and never from the
  request, carries the order and version in the Stripe session's metadata and the attempt, refuses a stale version (409 `changed`) and reuses an open attempt
  only for the same version; a wrong token answers as a missing order does. The daemon job `payments-handoff` (every five minutes) first reads the
  provider's session for each attempt left `open` past an hour (SM1531's sweep now asks, and applies the answer as the webhook does), then reads each paid
  attempt's payment from the provider and calls `pay.record` with every field of the spec; `changed`, `conflict` and `amount-mismatch` flag the attempt for a
  person and are never retried, any other failure is retried (5 minutes, 15 minutes, an hour, then hourly) for three days, then flagged. New config keys
  `payments_order_binding`, `payments_handoff_binding`, `payments_choices_binding`, `payments_provider_id`, `payments_journal_id`,
  `payments_payment_method_line_id`, none with a default: a site with no postings starts no payment and the refusal names the setting. New actions
  `payments-choices` and `payments-postings-set` (the settings offer the postings from `pay.choices`; only offered ids are taken) and `payments-handoff-run`.
  Stripe's `charge.refunded` is recorded against the attempt (partial or full, the total refunded, the event id; the status route answers `refund`); nothing
  starts a refund (T8 changes as ruling 332 says). The Odoo extension gains `engine_params` (the engine gives `pay.record` its own parameters, the json
  `postings` among them, and a binding that sets one is refused) and returns an OOM refusal's `code`. Docs: `card-payments` (the operator's guide, listed beside
  the x402 `payment` page, with the privacy-notice sentence). SM1158 records every difference from its A1 and A2 under "OOM pay-48 (2026-11-30)". SECURITY has
  the pending entry (new processing of restricted data; the start route is reachable anonymously). t/unit/payments/91 to 96, t/integration/835,
  t/unit/odoo/262 and 263; the job is in the scheduler's closed table until SM1487's `jobs` hook exists (t/unit/daemon/05 names it).
- SM1534 (19551ea7) **on a pooled Hestia site every dynamic request goes through the pool** (R1-R6, ruling 341, 0.17.11; n930). The `lazysite-fcgi`
  template sent the pool only page renders and the Odoo endpoint; the form handler, the manager API, MCP, WebDAV and every request that reached the
  auth wrapper (a session cookie, a source-type URL, a protected file) ran as CGIs under Apache, as `www-data`, so each store file they wrote was
  `www-data`'s and `lazysite check` named it (edge on 0.17.9, P3 and P4). The template (revision `2026-11-30`, `.tpl` and `.stpl`) now runs no CGI:
  `/cgi-bin/` and `/dav` are proxy locations to the pool's socket beside the page route, `+ExecCGI` is gone, and the pool's front door
  (`FRONT_DOOR=1`, which the deploy and `lazysite-hestia-domain add --fcgi` write, and which the deploy adds to a conf from an older deploy before the
  pool is restarted) decides which surface a request is. Static files, `/lazysite/` denied and Hestia's `/vstats/` and `/error/` aliases are as before.
  The front door now gives a CGI surface its own `SCRIPT_NAME` and `PATH_INFO` (`/cgi-bin/<name>`; `/dav` and the decoded rest of the path), as WebDAV
  and the Odoo session cookie's `Path` (SM1532) need. SM1512 R1 is built with it: `RELAY_MAX=` in the pool conf caps the relays that run at once
  (default `WORKERS` less one, at least 1; `0` = none), the one beyond it is answered 503 with `Retry-After: 2` and not queued, the Odoo endpoint is
  not counted, and the CPU, memory and nice limits, the config cache and the always-on flag stay with SM1512. Checked, in a real Apache with a real
  pool: the trust headers and sentinel (nothing a client sends is an identity), HTTPS (Apache's own TLS reaches the pool; `X-Forwarded-Proto` is not
  mapped, deliberately), the body cap and 413, `ProxyTimeout 150` above the 120 s relay, and `PROPFIND` with its `Authorization` header. Ruling 313's
  check is unchanged and now names only a real fault. t/tools/790 (a form post, a manager call and a signed-in page reach the pool and what they write
  is the pool user's; it fails on the template before this change), t/integration/833 (SCRIPT_NAME and PATH_INFO, the cap, `RELAY_MAX=0`, a bad value),
  t/lint/269. In t/tools/790 the three checks that a source-type URL, a session cookie and `/cgi-bin/` reach "the auth wrapper" now say they reach the
  pool, which is what the ruling changes; and t/integration/824 expects the pool, not the wrapper, for the Hestia template's session-cookie requests.
  Ruling 345: under a pool the form mail's default is SMTP to 127.0.0.1:25 (the pool unit's `NoNewPrivileges` blocks a setuid `sendmail`; a site's own
  `method` wins, and `lazysite check` notes a pooled site that says `sendmail`; t/integration/834); a request over the relay cap waits up to `RELAY_WAIT`
  seconds (default 5) for a slot before the 503 (t/integration/833); a new pool defaults to `WORKERS=3`, so the cap is two (an existing conf's `WORKERS=`
  is left alone). The HPS lab proof of the real `lazysite-dav.pl` and the form mail is a release condition for 0.17.11.
  **Upgrade (0.17.11): a vhost rebuild, then `lazysite check --fix` once.** The updater reports `rebuild` for every pooled site (the template's revision
  moved) and the deploy rebuilds the vhost as it does for any new revision, after it has added `FRONT_DOOR=1` to the pool conf and restarted the pool.
  Then run `lazysite check --docroot <docroot> --fix` once, as root, to hand the store files `www-data` wrote before the rebuild to the site user.
  A form post or manager call that arrives while the relay cap is reached now gets a 503 with `Retry-After`: a site that takes many at once raises
  `WORKERS=`.
  Form mail's pool default applies to an installed site only when its `lazysite/forms/smtp.conf` says no `method`: the upgrade replaces a `smtp.conf` that
  is exactly the example 0.17.10 shipped (which said `method: sendmail`) with the new one, which sets none, and a pooled site that edited it removes
  its `method: sendmail` line; `lazysite check` names it (n953).
- n931 (d8b437c0) **`lazysite users --domain NAME` and `users --all` run the users command** (found by the sites agent on 0.17.9). `run_tool_per_site` handed `--cgibin <cgibin>` to every per-site tool; `lazysite-users.pl` does not take it and read it as its command (`unknown command '--cgibin'`), and `lazysite-acl.pl` refused it as an unknown option, so both fleet forms failed on every site with a cgibin in the registry - every Hestia site, and the CLI's own help example. The tools that take it are now one declared table (`%TOOL_TAKES_CGIBIN`: check, handlers, install.pl) and only they get it; the other tools were left unchanged (the users tool has no use for the value). t/unit/tools/88 fails on the code before this change. `lazysite acl --domain NAME` is fixed beside it (n937).
- SM1477 (8aa4fb62) **a site's instance starts on its first request in the shared container, and stops after 15 minutes idle** (rulings 332, 333). A listed, installed site is `idle` at container start: no reinstall, no pool, its socket held by the new `installers/docker/lazysite-waker`. The first request is held while one instance starts (one for any number of concurrent requests, at most `LAZYSITE_MAX_STARTS` sites at once) and is answered, or answered 503 with Retry-After past `LAZYSITE_WAKE_BUDGET`. A site with no request for `LAZYSITE_IDLE_SECONDS` (900) has its pool stopped; its runtime (`lazysited`) keeps running when its daemon extension is on, so scheduled jobs and notices still run on an idle site (`lazysited --wanted`, new). `lazysite-sites always-on NAME on|off` keeps a site running and starts it with the container (the shop sets it, SM1512 R4); `status` shows an idle site as `idle` and does not probe it. `LAZYSITE_ON_DEMAND=0` starts every site with the container as before. Docs: `installers/docker/README.md` (the start-on-demand text, and the SM1361 sizing figures), `docs/OPERATOR.md` (the flag), a pending `docs/SECURITY.md` entry (resource exhaustion). Hestia pools are not changed.
- SM1537 (8af335de) **a domain left on the lazysite template after its site was deleted no longer fails the rollout** (0.17.11; seen on the 0.17.10 edge rollout, which reported
  1 updated, 1 failed and `ROLLOUT FAILED`). `lazysite-hestia-update-all.sh` took every domain on the template as a site to update, installed the one whose site had been
  deleted, probed it ("no registered site named ...") and failed the whole rollout. Before anything is installed it now asks the CLI's own registry read, the new
  `lazysite sites --registered` (the names of the registry's entries, one per line), which template domains have a registered site. One with none is listed as
  `orphaned (on the lazysite template, no registered site)`, counted on the summary line next to `excluded`, and named in one finding that gives the Hestia remedy
  (`v-change-web-domain-tpl`, or `v-delete-web-domain`); it is not installed, repaired, probed or checked, and the updater changes no template and deletes nothing. The
  registry alone decides: a registered site whose install fails still fails the rollout, and a marker without the template stays `excluded`. A registry that cannot be read
  (missing, or unreadable) stops the run before any install and names the cause; it never makes every domain an orphan, and a readable registry with no entry calls none. t/tools/850
  drives the updater's own text over the real CLI and a real registry: one registered site and one orphan (updated, listed, exit 0), the same with the install failing (exit 1), an
  unreadable registry (stops, cause named), and a marker without the template (excluded); the first three fail on the updater before this change.

## 0.17.10 - EDGE: a pool stops in bounded time, lists page, a page with a non-ASCII letter is sent as UTF-8 under the pool, and the dev server can run on a pool (2026-11-30)

- n936 (caeef61a) **the bench site carries an `.install-state.json`, as an install does** (ruling 347; 0.17.10). `tools/bench-surfaces.pl` built its docroot with none, so the
  processor's `_asset_version` took SM1533's dev-hash branch (a checkout run in place), loaded `Lazysite::StaticVersion` and hashed five assets, which no install does: after
  n935 that made manager-page/cgi read 1380 failed stats and 109 modules against a baseline of 1357 and 108. The bench now writes the state with the installer's fields
  (`schema_version`, `version`, `installed_at`, `files`), the version being the tree's own `VERSION`. The baseline is not re-taken. Bench only; no engine file changes.
- n929 (009f4991) **a page with a non-ASCII letter is sent as UTF-8 by the pool, not as one Latin-1 byte** (0.17.10; seen on edge 0.17.9 as note F5, a select option "Zürich").
  The option text was right in the form renderer and in the SM1526 sidecar; the page's bytes were wrong. Under the pool STDOUT is FCGI's stream, which has no layers: the
  `binmode(STDOUT, ':utf8')` in `output_page` did nothing, and FCGI sends a string that fits in Latin-1 as Latin-1, so every character below U+0100 (ü, é, ß) went out
  as one byte on a page declaring `charset=utf-8`, while a page with any character above U+00FF (an em dash) went out whole as UTF-8. It was in the engine before SM1526
  and not caused by it, and plain CGI was never affected. A browser guessed the byte and posted the right value, which is why a form still worked; a strict client saw
  U+FFFD. `output_page` now encodes the body itself and sends bytes on every runtime. The posted value and the sidecar are the same string as before, so SM1526's check is
  unchanged. t/unit/forms/152 renders a select, radio and checklist with non-ASCII options through plain CGI and a real FCGI worker, reads the page as strict UTF-8, posts
  what a browser posts (accepted) and an invented value (refused); the pool half fails on the code before this change.
- SM1531 (94002e7c) **a paid event is never lost between its marker and its apply** (ruling 332; SM1158 T22). `apply_event` made the event's marker
  before it changed the attempt, so an attempt whose change failed (the door answered 503), or whose process died between the two, was answered
  `duplicate` on Stripe's resend and the payment was never applied. The marker is now created `pending` and made final only after the change, and
  the attempt's own `events` list, checked under its lock, is what says "already applied": a failed change removes the marker, a crash leaves a
  pending one a resend does not take for done, and two resends at once apply once. A marker with no `pending` key (made before) is final; every
  outcome code and the 64-byte cap on an unverified call's line (ruling 281) are unchanged. `Record::reconcile_open`, run by the daily prune, names
  an attempt left `open` past an hour in one WARN line; no provider is asked (the session read, S5/S6, is not built). t/unit/payments/90 fails on the
  code before this change.
  With it, the extension libraries (`extensions/*/lib`) enter perlcritic, the compile check and tidy, which globbed `extensions/*.pl` only (review dimension 2, F2.2); five findings fixed, no behaviour change.
- SM1530 (2576dadf) **a pool stops in bounded time** (R1-R3). In a real pool with 2 workers, a group TERM left the manager
  spinning (`wait()` failing with ECHILD for ever) in 44 of 200 stops, because `FCGI::ProcManager::pm_die` waits for a worker
  that was reaped just before its handler ran; only the module's 60-second alarm ended it, and not at all when SIGALRM was
  blocked at start. The processor now runs the manager as `Lazysite::PoolManager`, which empties the manager's table of
  workers when `wait()` fails with ECHILD (the module is not changed); 200 stops, with SIGALRM blocked, took 0.36 s at most.
  Both `lazysite@.service` units gain `TimeoutStopSec=5` and keep `Restart=always`. t/integration/830 times 25 stops of a real pool.
- SM1361 (145f092d) **paging: every list that grows pages, in the manager, the control API and the connector tools** (0.17.10, n919). One contract,
  `Lazysite::Paging`: a request's `limit` (1 to 500, default 50 once a cursor is sent) and an opaque `cursor`; a reply's `next_cursor` (absent at the end)
  and, where counting is cheap, `total`. A call with neither is answered as it was. Built for the accounts (`users` `list`, `users-detail`, `users-page`,
  and `lazysite users list --limit N --cursor TOKEN`), `groups-list` / `list_groups`, `form-submissions` / `read_form_submissions` (pages run newest first
  through the whole store, past the old 500), `data-rows` / `read_data_rows` (`offset` stays, the same position as a cursor), `data-row-changes` /
  `list_row_changes`, `git-history` / `list_versions` (past the old 200) and `git-history-summary` / `list_content_history`; the Users, Submissions, Files
  history and content-history pages each take a "show more" button. A bad cursor or limit is refused naming `cursor` or `limit`. Room messages and the photo
  queue do not exist yet, so nothing was built for them. t/unit/lib/329, t/unit/manager/986, t/unit/users/117, t/integration/827.
- SM1529 (924e8edd) **the dev server can run the site on a pool: `lazysite-server.pl --pool`** (R1-R5; local development and labs only).
  The server starts `lazysite-pool.pl` as the user running it (`FRONT_DOOR=1`, the served docroot, its own cgi-bin tree, a socket in a
  private 0700 directory under the temp dir) and waits a bounded time for it to answer. Static files and the bad-URL guard are as before; every
  other request goes to the pool with `Wire::request` and the CGI environment the server builds, with no perl per request. A pool that is down
  is a 503 that says so, never a fall-back to running the processor. The pool's process group stops with the server (INT, TERM or a normal
  end), and its socket and run directory are removed. Without `--pool` nothing changes. The warm-fork parent is still not started for a
  dev-server site (ruling 273), so Odoo endpoint calls still run their CGI (t/tools/802).
  Two field-test defects fixed (n922): the pool now stops on HUP as well as INT and TERM (HUP ended the server with no clean-up), and a pool
  that died before the stop no longer makes the stop wait ten seconds for a status the server's own child reaper had already taken (a caller
  that gave up first left the run directory behind); a signal repeated during the stop does not cut it short. And a CGI the pool's front door
  relays (the Odoo endpoint) now has the server's development environment: the server hands `PERL5LIB`, `SSL_CERT_FILE`, `SSL_CERT_DIR`,
  `LAZYSITE_EXTENSION_DIRS`, `LAZYSITE_CACHE_DIR`, `LAZYSITE_DEV_SERVER`, `LAZYSITE_LOG_LEVEL` and `LAZYSITE_LOG_FORMAT` over as FastCGI
  parameters, each only when set and never an identity variable. Before, a pool worker's environment was the request's parameters alone,
  so the Odoo sign-in failed with `kind=transport-failure` for want of the CA (t/tools/802).
- n925 (ruling 311) **check: the pooled store layout is not warned**. On a pooled Hestia site the stores are `<site user>:www-data`, 2770 setgid, and the
  site user is not in www-data by design. `report_store_groups` exempted a store in the pool conf's GROUP only from the shared-group case, so
  `lazysite check` still warned "its group (www-data) is one the site user is not in" for `lazysite/auth/` and `lazysite/forms/`, and `--fix` would have
  queued a chgrp to the site's group. A store in the conf's group is now correct for both cases: no warning, no `--fix` action, no "web user not in the
  site's group" line and no unreadable-file line for it. The ownership check (ruling 313) judges owner and group of those paths, so the two checks
  agree. A site with no pool conf, or a group that is neither the site's nor the pool's, is checked as before (t/tools/803).

- SM1533 (233a23dd) **a static file versioned by its own hash is kept a year, wherever it sits** (R1-R3, ruling 339). A static under the docroot asked
  for with `?v=` equal to the first 12 hex characters of its own SHA-256 is `public, max-age=31536000, immutable`, on the processor (which the pool,
  the CGI and the auth wrapper all run) and on the dev server's own static path, through one helper (`Lazysite::StaticVersion::hash_matches`); a
  wrong or stale `?v=` keeps `no-cache, must-revalidate`, and a path the access rules protect (or an address limit governs) is `no-store` whatever it
  carries, never `public`. The hash is the file's content, kept by (size, mtime, inode) in the process and in `lazysite/cache/static-hash.json`, so a
  changed file is a new URL and no file is read again until its stat moves. R1: an extension's asset (`/assets/lazysite-odoo.js`) is kept at the
  installed version as the engine's other assets are, and a site with no installed version links it by its own hash. R3: a layout on a site with no
  `.install-state.json` (the dev server) emitted an empty `?v=` because `_lazysite_version` is read from that file alone (lazysite-processor/layout.pm);
  such a site now links the engine's assets with `dev-` and 12 hex of the five core assets' own bytes (`_asset_version`), which changes when one does.
  A site's own `/<app>/assets/<file>?v=<hash>` no longer needs copying under a theme. t/unit/processor/265, t/tools/779; t/unit/processor/262's
  "a content hash outside the theme mirror is not versioned" is superseded by R2.
- SM1525 (61def7f7) **the manager has a page for the URL remapper, and the Backups page downloads a site package by its own action** (R1, R2; ruling 312).
  `/manager/remap` ("URL remapper", under Setup) lists a domain's redirect rules and saves them through the existing `remap-list` and `remap-save`:
  the domain is picked, each rule is a prefix, a destination and a 301 or 302 with how often it was followed, and a refusal is shown in the server's
  words. No new action and no new grant: the gate is `manage_domains` and the extension switch, so the nav and palette entries show only where the
  account may use the page. The package rows on Backups called `backup-download`, the full-system action (`manage_config`); they call
  `site-backup-download` now (`manage_domains`, the package's own scope), and a refusal is shown instead of replacing the page with JSON. R3-R10
  are not built. t/unit/manager/987, t/unit/manager/988.

## 0.17.9 - EDGE: the Hestia pool runs as the site's own user, a chooser accepts only what it offered, one site-wide spam list, and a folder with a space can be opened (2026-11-30)

- SM1522 (2c7d0bfb) **a stale registry request sends the copy it judged stale** (t/unit/processor/141 failed about one run in ten).
  `_serve_registry` opens the stale file before it schedules the detached rebuild and reads from that handle, so a fast rebuild
  renaming its result into place cannot be what the request sends (t/unit/processor/264 makes the rebuild win every time).
- SM1524 (2c7d0bfb) **`extensions/stats.pl --describe` answers where no lib sits beside the script**. The descriptor listed the trail days,
  which loaded `Lazysite::Paths` and died before printing, so the extension list was always one short in the bench. An unloadable resolver
  now offers no days (t/unit/lib/328); the descriptor with the lib is unchanged.
- SM1527 (bc2a32e4) **one site-wide spam keyword list, with a per-form opt-out and a manager editor** (R1-R5). `lazysite/forms/spam-keywords.json` is a JSON
  array of words every form checks by default (nothing ships in it; a missing file is an empty list; a file that is not an array of strings is logged
  once and read as empty, never a refused submission). A form's own `spam_keywords:` adds to it and `site_spam_keywords: off` in the form's conf
  opts that form out of the site list; the match is the per-form match exactly (same split, case-blind substring, `keyword 'x'` reason, stored and
  quarantined). The Handlers page edits the site list and, per form, the opt-out and its own words. New actions, gated `manage_forms` (no new grant):
  `spam-keywords-read` (MCP `get_spam_keywords`), `spam-keywords-site-save` (`set_site_spam_keywords`, instance-wide) and `form-spam-save`
  (`set_form_spam_keywords`). t/unit/forms/151, t/unit/manager/984.
- SM1523 (f4f86b36) **a form delete takes the submissions lock too, and `lazysite check` names a leftover one** (R1-R3). `action_form_delete`
  (the manager, `form-delete`, MCP `delete_form`) removes `.NAME.jsonl.lock` beside the submissions file it removes and lists it in
  `removed_files`; a lock beside a store the delete keeps stays. The check names a lock with no registered form and no store beside it, with
  the `rm` that removes it, and (R3, built pending the release manager's ruling) names a NON-EMPTY submissions file with no registered form on
  its own line as holding submissions, with a `mv` and never an `rm`; `--fix` does not touch it. t/unit/manager/983, t/tools/801.
- SM1526 (3c9cd96f) **a select, radio or checklist field accepts only a value its form offered**. The render writes each chooser's options
  (the ones `_form_options` parsed, so a space, a quoted comma or punctuation in an option is the same string in both) into the form's
  rules sidecar, and `validate_fields` refuses any other value as `field-option` naming the field; an empty value is still accepted unless
  `required`; a checklist's `; `-joined values (and checklist-qty's `=N`) are each checked. The handler also reads the sidecar as bytes: a
  rules file holding one non-ASCII character used to fail the JSON decode and enforce nothing for the whole form. t/unit/forms/150.
- SM1518 (94f18215) **the Hestia pool runs as the site's own user and keeps the web group, and every CGI sets umask 007** (rulings 310, 311).
  The deploy writes `USER=<site user>` in a new pool conf and moves a conf with `USER=www-data` to the site user (the daemon conf
  follows; a tuned `USER=` is left alone; a second run changes nothing; t/tools/790). The launcher drops to the site user with its
  primary group plus the conf's `GROUP` as its one supplementary group and checks the set (t/integration/825). `lazysite check` names a
  store path owned by anyone but the site user or the pool user (www-data included) or outside the conf's group, and `--fix` repairs it
  (t/tools/800). The form POST and the manager API are CGIs under the web server's umask 0022, so a submission was 0644: the store
  writers (the form submission, the store lock, registrations, the auth stores) narrow the umask around themselves with
  `Util::store_umask` and put it back, so a page or upload keeps the web server's default, and a new form registration is 0660
  (t/unit/forms/79). The wrapper still creates store files as www-data; the check names them until `--fix` runs. UPGRADE: the next deploy or rollout moves an existing site and restarts its pool.
- SM1528 (0ea6ad97) **a folder with a space can be made and opened, a confined account's page load is no longer refused, and a refusal says why** (R1-R3).
  R1: `list` no longer strips the characters outside `[a-zA-Z0-9/_.-]` from its path; one rule
  (`Common::path_char_fault`, asked by `validate_path` and `list`) takes a name as sent and refuses only control
  characters, naming the character (t/unit/manager/985). R2: `git-status` names no path, so a confined account's
  manager pages are answered it (`enabled` only for a confined caller) instead of "denied: outside dav_scope" on
  every load (t/integration/826).
  R3: the "not a listable folder" refusal names the path as given and the cause (does not exist and how to make it,
  outside the account's scope, resolves outside the site, is a file); a scope refusal on a files action names the
  account's scope and says to ask the site owner, and that a whole new site is an operator action. Codes unchanged.

## 0.17.8 - EDGE: store files the pool writes are private to the site, statics on a site with rules are served at pool speed, and whoami no longer spikes after a quiet minute (2026-11-29)

- SM1518 (89db7d76) **a store file the pool writes is the site's to read, and no one else's** (R1-R3).
  R1: the heal stamp takes its directory's group like every store write (t/unit/auth/77); it does NOT fix the Hestia
  case, where the directory's group is already www-data. R2: the pool creates files under umask 007 (the launcher sets
  it before it execs the engine, and both `lazysite@.service` units carry `UMask=0007`; t/integration/823). R3:
  `lazysite check` WARNs each file under lazysite/auth and lazysite/forms that others can read and each store
  directory others can enter, submissions included, and `--fix` makes them 0660 and 2770 (t/tools/796); the Hestia
  deploy, lazysite-fcgi.sh and lazysite-app.sh take every directory below the two stores back to 2770 after their
  blanket 2775 (t/tools/799), and a submissions directory the file handler makes is 0770.
- SM1520 (52a55563) **the extension list is kept while its scripts are unchanged, not rebuilt on a
  timer** (option A, R1-R3). The list was rebuilt (a `perl X.pl --describe` for each of 20 extensions,
  one after another, inside whoami's render) whenever its cache file was over 60 seconds old. It is now
  kept while its fingerprint holds, with no age limit; `_enabled` is read from `lazysite.conf` on every
  call, a build that dropped an extension is kept as partial and trusted for 60 seconds (n901: not rebuilt
  on every call; the 0.17.8 gate's bench had `whoami` at 42 execs), the stats trails directory joins the
  fingerprint (the one descriptor that reads another path), and `whoami` reads the list once
  (t/unit/lib/327). `extensions=0` still reads the list for `site_capabilities`, which needs the
  descriptors' `provides`; that read is now the cache.
- SM1519 (c30106c1) **performance: a cookie-less static request on a site with access rules is decided
  and served by the pool**. The SM223 rules sent every existing static file on a site with an ACL store
  to the auth wrapper, a CGI that starts perl and the processor for each request (460 ms for a 184-byte
  file on edge at 0.17.7, where a page took 145 ms). In the `lazysite-fcgi` Hestia templates and
  `installers/apache/vhost-fcgi.conf.example`, a request with no `lazysite_auth` cookie now goes to the
  pool; one with the cookie keeps the wrapper. The pooled processor decides as the wrapper's anonymous
  path does (t/integration/824 holds the two answers equal, whole). Built R1 and R3; R2's bench row is
  not added (it needs the counters baseline re-taken). The template revision moves, so a rollout asks
  for a vhost rebuild.

## 0.17.7 - EDGE: a pooled site's rebuild renders every vhost file, its log lines name the page, a form delete takes its files with it, and a quick backup is no longer refused (2026-11-28)

- SM1517 (c9c2a2bb) **a full backup that finished before its request looked is started, not refused**
  (found by two gate failures in 0.17.6). `action_backup_start` checked for the worker's pid marker
  after the detach; a worker done first had removed it, so the request refused and deleted the finished
  archive (t/integration/114 tests 4 and 75 under load). The check accepts the finished archive too
  (t/unit/manager/982). t/integration/262's "every engine start ended" assertion held an engine
  killed before its signal handlers existed to an END line it cannot write; it now holds the real
  invariant (an engine that made a temp ended by its guard; none leaves one), waits on the engines
  ending rather than a fixed 1.5 s, and has a held-start case (`t/lib/DavTrace.pm`).
- SM1511 (9d7e3644) **logging: a pooled site's log lines name the page**. Apache's pool rewrite
  (`RewriteRule ^ /lazysite-pool [PT,L]`) sets no `REDIRECT_URL`, and 84 engine log calls read that
  alone, so each named its page `-`. One helper (`_request_page` in the processor, `request_page` in
  `Lazysite::Util` for `Lazysite::Fetch`) now picks the page as the routing does, `REDIRECT_URL` else
  `REQUEST_URI`, less the query string, which never reaches the log. t/integration/820 and t/lint/672.
- SM1510 (04718d0a) **hestia: a pooled site's vhost rebuild renders the nginx files too, and the stale
  check is one definition**. The deploy rebuilt an already-pooled site with
  `v-change-web-domain-tpl ... lazysite-fcgi yes`, which renders the Apache files only, so the updater
  still said "rebuild" for it (edge, 0.17.6; and 32 other sites, because 0.17.6 moved every template's
  revision although only lazysite-fcgi's content changed). The deploy now runs
  `v-rebuild-web-domain USER DOMAIN yes` when the rendered vhost is stale, after the first switch to the
  pool as well, so every file the updater checks is rendered from the release's templates.
  `installers/hestia/lazysite-hestia-vhost.sh` holds the one definition of a stale vhost, which the deploy's
  check and the updater's VHOST column and summary line both use: the Apache files are read against the web
  template's revision (lazysite-fcgi for a site on the pool, read from Hestia's registry), the nginx files
  against lazysite-proxy's. `t/lint/135` holds each template's revision to its content in both directions
  against the last release tag, per template. The revisions 0.17.6 moved are left where they are (a
  revision that moves back would make every vhost rendered since look newer than its template); the
  lint starts from 0.17.6.
- SM1509 (8e95bdce) **deleting a form removes its rules file**. The manager, the control API's
  `form-delete` and MCP's `delete_form` (one routine) now remove `lazysite/forms/NAME.rules` with the
  registration, and `lazysite/forms/submissions/NAME.jsonl` when it is 0 bytes. A non-empty one is kept.
  The answer lists `removed_files` and `kept`, each kept file with its reason (a rules file that could not
  be unlinked, a template, verify holds). `lazysite check` names a `.rules` file or an empty submissions
  file no registered form owns, with the `rm` command. R1, R2 and R3 built.
- SM1508 (d626c858) **tools: the counters baseline is taken where the gate measures** (R1, R2 and R3).
  `tools/bench-surfaces.sh --counters --baseline` measures a clone of the tree's commit in a fresh
  directory outside any checkout (`/var/tmp`, or `BENCH_COUNTERS_CLONE_DIR`), as the gate stages it,
  and `--check` does the same when its place is not clean; a place that would count differently (a
  `lib` one or two levels above, or another git work tree around it) is refused, naming the path.
  The processor's `Lazysite/Timing.pm` search stops at the first candidate that has it, so a tree
  with its own lib makes one stat, not up to four: two fewer failed stats on every CGI request, and
  the count no longer depends on how deep the tree sits. The counters baseline is re-taken by the
  new path. t/tools/795.

## 0.17.6 - EDGE: the pool template routes pages to the pool, the deploy proves it through Apache, and the doors say no-store (2026-11-28)

- SM1499 (follow-up 2) (1ae33a6a) **hestia: the lazysite-fcgi vhost sends pages to the pool, and the
  deploy asks Apache before it says so**. On the first real host every page of a pooled site got
  Apache's stock 403 or 404 while the pool answered 200 over its socket: `FallbackResource` is not
  fired for a target that is a proxy `<Location>`. `lazysite-fcgi.tpl`/`.stpl` and
  `installers/apache/vhost-fcgi.conf.example` now carry a `RewriteRule ^ /lazysite-pool [PT,L]` for a
  URL that maps to no file (after the source-type, ACL and session-cookie rules; `/cgi-bin`, `/dav`,
  `/lazysite` and `/lazysite-pool` stay out; a directory holding `index.htm` or `index.shtml` is still
  mod_dir's), `FallbackResource` kept as a backstop, and every Hestia template carries the revision
  2026-11-28. The deploy rebuilds the vhost of a site already on `lazysite-fcgi` that was rendered from
  an older revision (edge's hand-patched copy included), and before it reports "pool switched on" asks
  Apache for `/` (`curl --resolve` at the IP and SSL port of the rendered vhost, User-Agent
  `lazysite-agent/deploy-probe`): a 403, a 404, any answer that is not 2xx or 3xx, an error page or no
  answer puts lazysite-app back with a `WARN: pool:` line naming the status. The pool unit now starts
  at `LAZYSITE_LOG_LEVEL=WARN`, so Apache's `proxy_fcgi` no longer writes the engine's INFO line per
  request into the site's error log (AH01071); the worker keeps that level across requests, below the
  request's own level and the site's `log_level`. A pooled site takes the new unit on its next deploy.
  And every answer from the manager API, the control API and MCP, refusals and errors included,
  carries `Cache-Control: no-store, private` (the header the manager pages send), set in one place per
  door (`door_headers` in Manager::Common; `_door_headers` in lazysite-mcp.pl). t/tools/790,
  t/integration/819.

## 0.17.5 - EDGE: the Hestia deploy's pool probe asks a real request, so a site goes on the pool (2026-11-28)

- SM1454 (edge patch) (fdde6ec3) **release: an edge fix is gated on its diff**. `tools/gate-main.sh
  --patch` and `tools/release.sh gate --patch` take an edge gate as they take a stable one (ruling
  297): every lint, bench --check and the tests the precheck selects for the diff from the line's
  last release, and build takes the edge patch receipt whose base is still that release. Beta and
  certified keep the whole suite. t/tools/681.
- SM1499 (follow-up) (26646cbd) **hestia: the deploy's pool probe asks a real request**. The probe
  sent one FastCGI GET_VALUES record, which the pool's perl FCGI workers never answer, so on the first
  real host every site was left on lazysite-app with `WARN: pool: ... did not answer`. It now sends
  `HEAD /` with a front end's params and the User-Agent `lazysite-agent/deploy-probe` (bot traffic in
  the visitor log) and passes on a `Status:` or `Content-type:` header followed by END_REQUEST; a 5xx
  or anything else fails and the WARN line carries the status or the first bytes. The wait is a 15 s
  deadline. t/tools/790 now runs the probe against a real pool.

## 0.17.4 - EDGE: the pool by default on Hestia, a page that answers 304 and is sent compressed, and a lighter manager API (2026-11-28)

- SM1496 (aa898555) **tools: the performance gate checks counters**. `tools/bench-surfaces.sh
  --counters` takes, for the anonymous page (CGI and pool), the signed-in page, the manager page,
  the manager API, a control API call and the Odoo csrf call, the processes started, the failed
  stat calls, the modules loaded and the CPU; `dist/config/bench-counters-baseline.json` holds them
  (taken on main 7be369403) and `tools/bench.pl --check` fails a counter above it, naming the
  surface and the counter and how to re-baseline: exact for the three counts, 40 per cent and 5 ms
  for CPU. Without strace the counts are skipped by name, never passed. Tools and tests only.
  t/tools/777 and 778.
- SM1499 (6ae1c953) **hestia: the tarball deploy puts a site on the FastCGI pool**. On a tarball
  Hestia host, every deploy and upgrade of a site on the lazysite-app template now installs the pool
  (a root-owned launcher under `/usr/local/lib/lazysite/tools`, `lazysite@.service`, the pool conf,
  the `lazysite-fcgi` templates and its rebuild hook), starts it, and changes the template only once
  it answers; a pool that does not answer leaves the site on lazysite-app with one `WARN: pool:`
  line. A site on another template is left alone. `lazysite-hestia-deploy.sh USER DOMAIN --pool
  off` is the per-site opt-out (`pool=off` in the registry entry; `--pool on` clears it), and the
  updater keeps a pooled site in its rollouts. t/tools/790 and 791.
- SM1497 (22c29f85) **performance: the manager, control API and MCP do less per call**. A cookie
  request's account settings (`settings-get`) and the group map are read in the door's own process,
  through `Lazysite::Auth::Verify`, instead of by starting `tools/lazysite-users.pl`: the tool still
  heals the group store (SM645) and now stamps the heal in `lazysite/auth/groups-healed`, and the door
  reads in-process only while that stamp is current (an upgrade, a group edit or a changed capability
  list sends the call back to the tool once). JSON for the doors goes through `Lazysite::Json`:
  `Cpanel::JSON::XS` for encoding when installed, with the bytes JSON::PP writes (a whole-number
  float, infinity or an unwritable code point is encoded by JSON::PP); decoding stays JSON::PP.
  The manager API and MCP compile a Manager module when an action that needs it runs
  (`Lazysite::Manager::Lazy`). A cookie `whoami` fell from 1,100 to 470 ms of CPU and from two
  programs started to one, with the same answers. t/unit/lib/323, t/unit/manager/978,
  t/unit/users/549, t/integration/818.

- SM1449 (R2) (f209668f) **tools: a coverage group that runs over an hour is run as parts**. The
  processor group, one instrumented `prove` of some 280 tests that ran for hours, is now six
  parts, `processor-1` to `processor-6`: `tools/coverage-groups.pl` deals the group's tests among
  them by a hash of each test's path (a new test moves one part's digest), and each part keeps its
  own digest, cover DB, floors and pass record. Each part gates the group's whole file set, so no
  floor moves. `coverage-parts.sh` says when a group or part took over an hour. A tree with too
  few tests to give each part 20 is not split. t/tools/775 and 776.
- SM1498 (b1b50a7e) **performance: an anonymous page carries a validator, answers 304 and is sent
  compressed**. A page the shared cache holds, sent as cached to a request with no identity, is now
  `Cache-Control: public, max-age=0, must-revalidate` with a strong `ETag` of the bytes sent and
  `Last-Modified`; a request that holds that version is answered `304` from a sidecar written beside
  the cache entry (`lazysite/cache/enc`), without the page being read or rendered, and a client that
  takes gzip is sent the compressed copy kept in the same sidecar (`Vary: Cookie, Accept-Encoding`, its
  own ETag). Anything signed in, ACL-governed, `auth:`-gated, with a form token or a gated nav item,
  rendered per request, or carrying a session cookie keeps the header it had and is never answered 304
  or compressed. An engine-served static is `public, max-age=31536000, immutable` only at a versioned
  URL (the theme mirror's fingerprint or the file's hash, or the engine version on its own assets) and
  otherwise keeps max-age 0 with its ETag; the dev server's own static serve sends validators and
  answers 304 as the engine does. No front-end configuration changes. Register entry drafted. t/unit/processor/259
  to 262, t/tools/779 and t/integration/810.

## 0.17.3 - EDGE: a payments extension, forms with sections and a confirmed opt-in, a site per instance, and a refused sign-in that names its cause (2026-11-27)

- SM1478 (990c3f89) **tools: the quiet report lists what the upgrade found**. Findings that differ
  only by a number in a count clause or the order of a listed set are one line, with the numbers by
  site under it. One site's unreadable directory is one line that names the checks that met it. A
  changed `lazysite check` finding that is a known content warning (and not an upgrade finding,
  by a declared list) is one line, `N sites have content warnings - lazysite check --domain DOMAIN
  shows each`; an unknown message stays listed, `--verbose` and the full-list file keep every line.
  Rollout output only; what is checked or refused is unchanged. t/tools/770.
- SM1158 (S0-S4) (5c699de7) **the payments extension: its configuration, its secrets, the Stripe client, the record and the page endpoint.** A new
  `payments` extension ships in lazysite-common, off by default: `extensions/payments.pl` with the
  capability `manage_payments` (the operator group's), the settings in `lazysite/payments.conf`
  (provider, test or live, return page, signature tolerance, the two start caps, retention, and the
  one fixed order a payment can be started for until orders come from Odoo - a request never names an
  amount), and the four secrets (the API key and the webhook signing secret, for test and for live),
  each in its own 0600 file in the shared secrets store. `payments-status`, `payments-secret-set` and
  `payments-secret-clear` are control-API actions (no MCP twin); a key whose prefix does not belong in
  its slot is refused by name at set and again at use, so a live key never runs in test mode. A value
  in the config that is not one of the key's values is a fault, named, never a default. Live mode over
  plain http is refused. The provider seam is one module per provider (`Lazysite::Payments::Provider`);
  `Lazysite::Payments::Stripe` is the first and holds every Stripe name: it creates, ends and retrieves
  a hosted payment (the amount only what the caller gave, the answer refused by name when a field is
  missing or disagrees, a redirect never followed, the hosted page on its declared host only, the
  attempt id as the idempotency key), and verifies a webhook signature (tolerance, a secret being
  rolled, the mode of the secret that verified it). The record (`Lazysite::Payments::Record`) is one
  file per attempt, written under its lock, with no card data and no customer detail; an attempt
  moves only by the state machine (started, open, then paid, processing, failed or expired; refused
  before the provider is called); a provider event is applied once, keyed on its id by an exclusive
  create of its marker, even from two processes at once; a paid attempt whose amount is not the
  one asked for, or that is the second paid for one order, is flagged; each state change is one
  `payment` line in the audit trail, each event and call one fixed-field line in `calls.jsonl`
  (a stray key is refused), and the records are pruned by age (an unfinished hand-off is kept).
  The page endpoint `/cgi-bin/lazysite-pay.pl` (SM1158 S4): `?start=1` starts a payment for one
  fixed order set in the config (a request never names an amount; the visitor is sent only to the
  host the provider module declares; one open attempt per payer and order; per-visitor and
  per-site caps), `?status=<attempt>` gives the return page a code (`paid`, `processing`,
  `cancelled`, `expired`, `failed`, `refused`, `unknown`) and prints nothing of the request, and
  `?webhook=stripe` is the provider's signed notice: **a new public door, checked by its signature
  alone** (the raw body read through the new `Lazysite::Endpoint::read_signed_body`, which t/lint/351
  allows to go without the request token and nothing else; an ADR 0007 trigger, ruling 280, with a
  register entry awaiting confirmation). `payments-status` says when a notice last arrived per
  mode. S5-S7 (the Odoo quotation, the hand-off, the operator page) follow.
- SM1158 (unverified calls) (d478ea7d) **payments: a webhook call that is not verified writes a bounded line.**
  A delivery with no signature or a bad one, and a delivery when no webhook secret is set, still write
  one line to the call record, but every field of that line is now cut to 64 bytes of printable ASCII
  (`$Lazysite::Payments::Record::UNVERIFIED_FIELD_BYTES`), so a flood of unauthenticated calls cannot
  write large lines (about 1 KB at most each). A verified call's line is unchanged. The record is
  still pruned by age only. t/unit/payments/89.
- SM1158 (start lock) (827b2802) **payments: one payer starts one payment at a time.** Two `?start=1`
  requests from one payer used to each pass the open-attempt scan and each make a provider session.
  A start now holds an exclusive lock (one of 64 files chosen by the payer, so they never pile up)
  from before the scan until its attempt is opened or refused, so the second finds the first's
  attempt and reuses it. The wait is 10 seconds; after that the start is refused (`unavailable`,
  reason `busy`) and asks the provider nothing, never run unlocked. No site-wide start cap.
  t/integration/809.
- Docs: SM1472 (a signed-in Odoo call does not ask Odoo who the person is each time) filed as a candidate.
- Docs: SM1471 (the dev server runs the Odoo endpoint as a pooled site does) filed as a candidate.
- SM1472 (f3718324) **odoo: oomd is the answer for a call a person waits for (ruling 273, option c)**.
  The Odoo docs and the `odoo_daemon` note recommend `odoo_daemon: on` and say why. New setting
  `odoo_fields_stamp_ttl` (default 60 s, OOM's own is 5) is passed as `cache_ttl_fields_stamp` in the
  in-process Config and in oomd's conf. A person's session reads the field stamp through the
  connection user in memory, with no `cache_stamp_conf` file. `lazysite check` has an INFO level
  and notes a pooled site with `odoo_daemon` off. R1 (passing the identity) is not built, by
  ruling. t/tools/760 to 762.
- SM1471 (R2) (f3718324) **docs: what a lab's Odoo timing means**. The dev-server docs say its Odoo
  endpoint is plain CGI (no warm-fork parent, no oomd) and give the commands to run a lab site
  behind a pool. R1 (the dev server calling the parent) is not built, by ruling. No code.
- Docs: SM1469 (a form field can be hidden or read-only) filed as a candidate.
- SM1475 (77e53dd5) **a stable patch is built from its branch.** `tools/release.sh build VERSION
  --notes FILE --final --ref BRANCH` puts the release commit, the stable `download/` commit and
  the tag on the patch branch it was gated on and does not move local main; the build prints the
  merge that brings the release to main. Refused off stable, for main, and unless the gate receipt
  is a `--patch` receipt for the branch's current tip on the newest stable base. `publish` is
  unchanged and refuses until the tag is reachable from main. Release tooling only. t/tools/765-767.
- SM1460 (50ce942f) **the auth session's hints spell the check in full**. The four hints in
  `Lazysite::Auth::Session` that said "(lazysite check --docroot names it)" or "lazysite check
  --docroot <docroot> names it" now name `<cli> check --docroot <the site's docroot>` as this host
  runs it, through one helper (`Lazysite::Util::check_command`, which SM1459's `_check_names_fix`
  also uses). The same helper spells the log hints of Acl, Credential, LoginRate, Notify, Settings,
  the supervisor and the scheduler, the users tool's refusal, the unreadable-file note and the
  check's group note. A web door's text keeps its placeholder (a page carries no host path).
  t/unit/auth/184.
- SM1461 (50ce942f) **the site user a refusal names cannot read a store the web server wrote**.
  Filed on one decision, not built: user-settings.json is written by the web server's user at
  0660, which the site user (owner of the directory, not in its group) cannot open, so `acl`
  commands log "cannot read user-settings.json". Options A (0664), B (site user joins the web
  group) and C are in the filing, for the release manager.
- SM1461 (D) (59cc359d) **a site's stores belong to its own group**. user-settings.json is written
  by the web server's user at 0660 in the shared web group, which the site user (owner of the
  directory, not in that group) cannot open, so `acl` commands logged "cannot read
  user-settings.json". Ruling 272 built option D: `lazysite/auth/` and `lazysite/forms/` belong to
  the site user's own group (setgid, directories 2770, files 0660) and the web server's user is a
  member of it (host setup, which the engine never does). `lazysite check` names a store in the
  shared web group or a group the site user is not in, a web user that is not in the site's group
  (`usermod -aG SITEGROUP WEBUSER` as an operator command) and a store file the site user cannot
  read, each with the real paths and names; `check --fix`, `lazysite repair` and
  `lazysite-fix-perms --apply` hand the stores to the site's group once the web user is in it. The
  check reads the web user from `LAZYSITE_WEB_USER` (default `www-data`). Option A is not built (it
  rests the secrets' protection on the directory alone), B is withdrawn (the shared group would give
  the site user every site's web-group files) and C is not built. t/tools/755, 756; UPGRADE.md.
- SM1399 (50ce942f) **the template filters can be tested from outside**. The layout reference
  documents loading the engine's real `| json` and `| url_safe` from an installed engine by
  requiring `lazysite-processor/include.pm` (no -I, no site, no Lazysite:: module loaded), and
  t/tools/700 holds it: the documented load, the filters' answers, and a Template that uses them.
- SM1469 (R1) (a419dc22) **forms: a field can be hidden**. `type:hidden` renders a hidden input with its `value:` or `prefill:` value and no label; validate_page refuses a hidden field with neither. The value is whatever the browser sends and proves nothing. R2 (readonly) and the two questions are WONT-DO (ruling 264).
- SM923 (limit 1) (843373e5) **forms: a long form has sections**. A `--- section: Heading ---`
  line (optionally `--- section: Heading | intro ---`) inside a `:::form` groups the fields after
  it as a `<fieldset>` with a `<legend>`, the intro naming it by `aria-describedby`. It adds no
  field and no rule, so what a handler receives is unchanged; `validate_page` reads the line as
  a delimiter. Limit 2 was built earlier. t/tools/720.
- SM1470 (07533508) **manager: a user row with many groups keeps its Edit button**. The
  `.mg-acc-line` row on the Users page wrapped only at narrow widths, so an account with many
  role chips pushed its Edit button out of view. The row now wraps at every width and a button
  in it never shrinks, in all three manager styles. t/tools/745.
- SM1445 (R1, R2, R4) (019b535e) **security: the bad-URL blocker for agents, and a built-in a site
  serves**. R1: `add_bad_url_pattern` (MCP) and `bad-url-pattern-add` (control API) add one
  pattern to the site's `bad_url_extra` under `manage_config`, by the one rule the Config page's
  save now applies too (3 to 120 plain characters, at most 100, and nothing inside an address the
  site serves: a page, the manager, the sign-in page); the audit trail names the account and the
  pattern. R2: `list_bad_url_blocks` and `bad-url-blocks` (with `ip`) read the blocked addresses,
  the site's patterns, the built-ins switched off, and for one address whether it is blocked and
  why; read only, a store that cannot be read is a fault and not an empty list, and both are
  refused to a grant confined to some domains (the list was open to one before). R4:
  `bad_url_builtin_off` in `lazysite.conf` switches a built-in probe path off by name (`console/`,
  `vendor/`, `.php`, ...); an upgrade keeps it, a name that is no built-in is refused at save and is
  a failure in `lazysite check`, and `lazysite check` names every built-in switched off. R3 was
  SM1444. t/tools/695 to 698, t/integration/733 and 734.
- SM911 (2ffd66f0) **layouts: the activation report reads what the layout renders**. LD1's
  regex accepted the documented loop but still counted a variable only tested in an `IF`, in a
  `[%-# %]` comment or assigned and never used, and missed one rendered by an `INCLUDE`d partial.
  `renders` (nav, meta_title, meta_desc, content) now comes from the compiled template: output,
  iterated, passed to a partial that renders it, or assigned to something rendered. With no
  Template parser `renders` is empty and no warning is made. LD4 stays open. t/tools/705.
- SM761 (fc09e2e6) **forms: a confirmed opt-in**. A form whose conf names `verify_field` holds the
  submission (`lazysite/forms/verify.jsonl`) and mails that address a single-use, expiring link
  (256-bit token, hash kept, 24 hours by default); the form's handlers run only when the link is
  confirmed (GET shows a page and changes nothing, the POST confirms), and a consent record is
  kept. Quarantined submissions are not held and mail nobody; one hold per form and address, a
  ten-minute cooldown, 500 holds at most, the SM877 caps shared. Keys `verify_subject`,
  `verify_message`, `verify_template`, `verify_expiry_hours`, `verify_done`, `verify_expired`.
  All of the filing is built except a manager page for held submissions. Register entry confirmed by the release manager on 17 Nov 2026 (ruling 279).
  t/tools/711 and 714 fail on the old code.
- SM762 (fc09e2e6) **forms: mail worded from Markdown templates**. `lazysite/forms/templates/NAME.md`
  (engine-owned, never served) words an smtp handler's mail (`template`), a form's acknowledgement
  (`acknowledge_template`) and a confirmation (`verify_template`), as text and HTML from one source;
  every value is text, never markup, a line break cannot reach the Subject, and a missing variable
  refuses the send. An acknowledgement or confirmation template has the site's values and no
  submitted field. Built except editing templates from the Forms page and over MCP. t/tools/710,
  712 and 713 fail on the old code.
- SM688 (82db4960) **navigation: an item offered to named viewers, and named navs placed
  anywhere**. Both requests. A nav line may end `| who: @group, user`: the item is shown only to
  those users and groups (a child with none of its own follows its parent; a `who:` naming no
  valid principal shows to nobody; a nav.conf without the marker reads exactly as before, a later
  `|` in an address included). The page stays cached once for everyone: a gated item is a token
  in the cached file, resolved for the viewer as the response is sent, and such a response is
  `no-store, private`; a page holding one is cached only once `auth/acls.json` exists, since the
  front end then sends every request through the engine. Hiding a link is not access control: the
  page's own ACL wins, and the docs and the editor say so. Named navs are `lazysite/navs/NAME.conf`
  in the same format, placed with `navs.NAME.html` (class `nav-NAME`, the styling hook) or
  `navs.NAME.items`, for the default site and the domains that share its menu; `nav-read`,
  `nav-save`, `read_nav` and `set_nav` take a `name` and carry each item's `who`, and the Navigation
  page has a picker, New nav, Remove and a Shown-to field. Not built: the editor's per-item
  expander in the Files style with the `mgRights` chips (the field is in the edit form and the
  add panel). t/tools/715-719; SECURITY register entry awaiting the release manager's confirmation.
- SM414 (df5f7205) **search: the results are rendered on the server**. `/search-results?q=...` is
  read server-side and its results are in the HTML, so a crawler and a visitor without JavaScript
  see them. A `scan:` takes `match=NAME`: it keeps the pages the query parameter NAME matches and
  adds `score` and `snippet`, best first, the best 20; the starter page binds it, and its script
  now only marks the search words. A query is limited to 200 characters and 8 words (`<var>_refused`
  says so past either), matches as plain text, and is rendered fresh and never cached, so no query
  fills the cache. Register entry drafted, awaiting the release manager's confirmation. t/tools/725.
- SM1361 (d80794fa) **an instance per site: create from a brief, move to a domain**. Built:
  `lazysite-sites create NAME DOMAIN BRIEF` adds a site and fills it from one JSON brief (name,
  layout and theme, owner, pages, preloaded rows; repeatable, a differing page is a conflict that
  refuses before any write); `export`, `import` and `move` pack a whole site (pages, content
  history, accounts, data, submissions, settings) into one package, lay it as a new site, or give
  a site a new main host, with the old host answering 301 (`redirects`, `redirect-remove`); a move
  that does not serve on the new host puts everything back, and an import that fails half way
  undoes its swap. The same tools run on the host: `tools/lazysite-site-create.pl`,
  `tools/lazysite-site-move.pl`. Not built: paging, the shared layout catalogue (a brief copies a
  layout from a catalogue folder you give it). t/tools/730 to 732.
- SM1449 (R1, R3) (e5ef0056) **tools: a stopped gate resumes where it stopped**. R1: the suite
  pass record SM1454 R2 keeps by tree id is now named when it is reused - `suite: passed on this
  tree (TREE) at WHEN, reused` - and the receipt carries `suite_passed_at=`, so the release
  evidence says what was reused and from when. R3: `tools/coverage-parts.sh` stamps each measured
  group's wall time into its pass record and runs the groups cheapest first by the time of their
  last pass, groups never timed after, in map order. R2 (splitting a group over an hour) is not
  built and the filing stays open. t/tools/688 and 689.
- SM1458 (c5e6b427) **check: the advice for what it could not read names the owner of it, and
  the full command**. The address-rule and address-profile walks no longer advise "run the
  check as X, who owns the store files" while running as X: they name the owner of what they
  could not read, and where that is the running user's own, say its permissions are the fault.
  The different-owners sentence spells the command as every other advice does, not a bare
  `lazysite`, and where the owner is root the advice says root once. t/unit/lib/212 and
  t/tools/690 fail on the old text.
- SM1452 (c5e6b427) **tests: t/integration/315 does not race the clock**. Its Retry-After bound
  is the time from the clock read just before the request to `maintenance_until`, and the
  tolerance covers the render, not the run, as SM1450 did for t/unit/processor/185. Test only.
- SM1459 (003b8225) **auth: a refused provider sign-in names its cause**. `mint_provider_session`
  refuses for four reasons - the provider is not usable (not in the extensions index, the extension
  or one it requires off), the login is not a session's, there is no auth secret (a missing
  `.secret` was silent), the registry cannot be written - and each now gives its own reason and one
  event-log line naming the provider and the path. The Odoo and OpenID Connect extensions' 503
  carries the reason (the cause and what to do, no path) in place of a fixed "auth secret missing or
  registry unwritable". `lazysite check` warns of an extensions index built by an older engine, with
  the rebuild command. The log hints that name the check spell it as every other advice does
  (SM1458), with the real docroot. t/unit/auth/178, t/unit/odoo/63, t/tools/691.
- SM1457 (368942e4) **tools: the deploy reports what it did, and a test holds it to that**. The quiet
  rollout report lists only the deploy's own findings (a failure, a repair needing a human, a
  probe exposure or one that could not run, a refused permission, a site root that did not
  answer) and a `lazysite check` finding that changed since that site's last rollout; a site's
  standing check warnings are one line with a count and the file that holds them all. One cause
  is one finding: an unreadable directory named by several walks is one line naming it, its
  owner and the fix. The baseline is `.rollout-check-findings`, written beside
  `.install-state.json` as the site's own user. t/tools/684 runs a 32-site fleet with two real
  faults and fails over 15 lines after the summary table. `--verbose` is unchanged.
- SM1453 (28c5b876) **tools: the rollout reads the probe's cache verdict as a verdict**. When the ACL
  probe finds only the front end's cache holding files the engine refuses, `lazysite probe` now
  says `cache residue, clears itself`, counts it with the verified (exit 0; exposure stays exit 1)
  and the rollout's summary reads `probe: N clean (K cache residue, clears itself), ...` where it
  said the probe could not run. A test builds the verdict from lazysite-check.pl's own text.
- SM1454 (R3) (b2bb1d49) **tools: the full suite can run on an HPS lab VM, with a local fallback**.
  `tools/suite-lab.sh STAGE_DIR JOBS OUTFILE` is a suite runner for the gate's
  `LAZYSITE_SUITE_RUNNER` hook: when `LAZYSITE_SUITE_LAB=1` and a bounded check finds the lab
  available, it runs the suite on a throwaway 8 vCPU / 16 GiB VM, writes prove's output to
  OUTFILE, exits with prove's status and destroys the VM; otherwise it says `suite-lab: lab not
  available (REASON) - running locally` and runs `tools/suite-local.sh`. A lab failure after the
  tests started is a failure, never a fallback.
- SM1454 (R6) (922f4dc2) **release: a patch's records are written by the release, not by a branch**.
  `tools/release-material.pl`, in the gate's stage and the build's release commit alike, now
  stamps what 0.17.1 walked by hand. For a stable patch of a release at which OBLIGATIONS.md and
  TECHNICAL-FILE.md were walked it sets `reviewed_at_version`, `reviewed_on` and `covers_version`
  and prepends a dated patch-walk clause naming the diff's runtime files (`classification.json`
  decides) and the register entries it carries; it refuses a runtime change with no register
  entry naming an SM and records not walked at the base, and leaves a minor, a certified cut,
  edge and beta to the compliance check. A `candidate` filing under a bullet it stamps becomes
  `shipped`, or `partial` when the bullet names a part (`SM1454 (R3)`). The release-material
  lints (t/lint/09 and 26 among them) now run in the gate, after the compliance check and before
  the suite, so a record fault fails in seconds. `confirm-register` commits the confirmation on a
  new branch `claude/confirm-SMNNNN` from main, held for vcs-review, and the developer agent runs
  it on the release manager's ruling. t/lint/594 holds a drafted register entry to the marker
  `confirm-register` reads. Tests t/tools/685 to 687, 682 and t/lint/594.
- SM1454 (R7) (3f441331) **release: an edge or beta patch's records are written by the release too**
  (ruling 262). R6 stamped the compliance records only for a stable patch, so the 0.17.2 edge gate
  stopped at the check with the records at 0.17.1. `tools/release-material.pl` now stamps a patch
  (X.Y.Z, Z above 0) on the edge and beta channels as it does on stable, from the line's newest
  earlier release whatever its channel, and its clause names the channel ("an **edge patch** of
  0.17.1"). The same refusals stand (a runtime change with no register entry naming an SM, records
  not walked at the base); a new minor and a certified cut stay with the hand walk. Test
  t/tools/692; t/tools/685 no longer expects edge and beta to be left alone.
- Docs: SM1454 R6 (a patch's compliance stamp and filing status are written by the release material, and its record checks run before the suite) filed from the 0.17.1 measurement.
- Docs: SM1457 (the deploy reports what it did, and a test holds it to that) filed as a candidate.

## 0.17.2 - STABLE: a binary upload over WebDAV writes no warnings (2026-11-17)

- SM1473 (a9e2a706) **webdav: a binary upload writes no UTF-8 warnings**. A PUT ran the page-parse
  and address-profile checks on every file through a `:encoding(UTF-8)` read, so an image or
  archive was decoded twice and warned once per bad byte sequence (hundreds of MB of error log).
  Only a page, a form config and a nav file are read now, raw then as the processor reads them;
  the refusals are unchanged.
- SM1474 (6b4b0170) **docs: the compliance records cover 0.17.2, a stable patch.** OBLIGATIONS.md
  and TECHNICAL-FILE.md are patch-walked against `git diff v0.17.1 HEAD` and stamped 0.17.2: the
  one change that ships (SM1473) touches the register, threat-model, technical-file,
  significant-change and vulnerability-handling rows. SM1473's register entry in docs/SECURITY.md
  is drafted for the release manager's confirmation. Docs only.

## 0.17.1 - STABLE: the bad-URL blocker counts probes behind Apache (2026-11-16)

- SM1456 (f0226a87) **docs: the compliance records cover 0.17.1, a stable patch.** OBLIGATIONS.md
  and TECHNICAL-FILE.md are patch-walked against `git diff v0.17.0 main` and stamped 0.17.1: the
  one line that ships (SM1455) and the release tooling (SM1454) touch the register, threat-model,
  technical-file, significant-change and vulnerability-handling rows; the rest stand as walked
  for 0.17.0. SM1455's register entry and STRIDE row are drafted by the developer agent; for the
  release manager's confirmation. The bench is not re-captured and the Declaration is not
  stamped.
- SM1455 (cc154218) **security: the bad-URL blocker counts probes behind Apache.** The auth
  wrapper took its path from `REDIRECT_URL`, which Apache sets only on an internal redirect and
  leaves unset on the two routes into the wrapper (the source-type rewrite `[PT]` and
  `FallbackResource`), so the blocker checked `/` for every request and never counted a probe:
  eleven requests for `/wp-login.php` from one address were all answered 404. The wrapper's path
  is now `REDIRECT_URL`, else `REQUEST_URI` less its query, as the front door's is. Access
  rules were never affected (the processor reads the right path). A real-Apache test
  (t/integration/732) sends probes by both routes; t/integration/14 stops setting
  `REDIRECT_URL` where Apache would not.
- SM1454 (3d1756c0) **release: a patch gates on its diff, a tree is never run twice, and a patch's
  register entry is confirmed once.** The 0.17.0 gate spent 2096 s in the full suite and under two
  minutes in every other stage; a one-line patch would have cost the same. R2: the suite stage keeps a pass by the tree id
  of the gated commit, the version, the channel and the suite mode (`tmp/release-gate/suite-passes/`),
  a gate of a recorded tree says so in one line, skips the suite and names the record in the
  receipt, only a pass writes one, and a damaged record refuses by name (ruling 206);
  `LAZYSITE_SUITE_FRESH=1` ignores them. R1: `tools/gate-main.sh --patch` (and
  `release.sh gate --final --patch`) gates a stable patch on its diff from the line's last release,
  whose gate receipt must say pass: every lint, `bench --check` and the precheck's selection
  (`tools/precheck-select.sh`, now shared with `tools/precheck.sh`; `tools/patch-plan.pl`); it runs
  the whole suite, and says why, for a change to `t/lib/`, a lint's library, the release and
  precheck tools, the build's control files or a file the area map does not cover. The receipt says
  `suite=patch (base vX.Y.Z, N files)` or why it is full, and build accepts it for a stable whose
  base is the receipt's. `LAZYSITE_SUITE_RUNNER` hands the full suite to an external runner. R4: a
  register entry drafted on the patch's branch passes the compliance check (named, advisory; it
  blocks a certified cut), and `tools/release.sh confirm-register SMNNNN --ruling N` records the
  release manager's confirmation in one commit on main. t/tools/680 to 682.
- SM1454 (20edf21e) **tests: the slow ones are trimmed (R5), 449 s to 123 s over six files, no
  assertion removed.** Timed alone, before and after: `t/lint/218` 114 s to 1.3 s (its closures
  matched a pattern per name over every sub body; the names a body calls are now read once), the
  changelog lints `53` 88 s to 0.2 s, `65` 27 s to 1.0 s and `75` 10 s to 0.2 s (they started one
  git process per ref, per SHA and per tag; each now asks git once for the whole set and looks
  each up, with the same answers, checked against the old method), `t/tools/03` 125 s to 96 s (the
  plain first install that fourteen subtests only start from is made once and restored from a
  tarball to the same path; the one-second sleeps between backups wait for a new backup name
  instead), and `t/tools/154` 85 s to 24 s (a daemon test waits for the service it started and
  now stops waiting when that service has exited, which the OOM that cannot start one does at
  once, so the thirty seconds are not waited out; `OdooDaemonTest::wait_until` takes the
  service's pid). The rest of the slowest in the suite are one CGI process per case
  (t/integration/112 to 117, t/unit/manager/226, 228) and are left. Tests only; no engine change.

- Docs: SM1453 (the rollout reads the ACL probe's cache verdict as a verdict, not as "could not
  run") filed as a candidate.

- Docs: SM1449 (a gate stopped part way resumes where it stopped) and SM1452
  (t/integration/315 does not race the clock) filed as candidates.

## 0.17.0 - STABLE: the stable release of the 0.16 line, with an unfinished backup named and a full backup that runs detached (2026-11-15)

- SM1451 (2138b509) **release: the coverage stage runs for certified only; a stable gates like a
  beta.** Ruling 256 (the release manager, 2026-11-15) replaces SM1083's "coverage for stable
  only". The 0.17.0 stable was held for three days by the coverage stage alone: the suite and
  bench passed each time, and every failure was the stage's own (two tests that raced the clock
  under instrumentation, SM1450, and repeated memory kills in the Devel::Cover merge of the
  processor group). In its history the stage has found no engine fault; every coverage filing is
  about the stage itself. A stable that cannot ship its fixes is the larger risk. `release.sh`
  and `gate-main.sh` now run coverage for `--certified` only (or `LAZYSITE_COVER_FORCE=1`); a
  stable receipt says `coverage=not run (channel stable; certified only, ruling 256)` and build
  accepts it. `--final` keeps the release-material lints and the download/ commit.
  `tools/coverage.sh` stays, on demand, as advice. t/tools/104 and 168 follow the rule.
- SM1450 (ee644e44) **tests: two processor tests no longer race the clock under Devel::Cover.**
  The 0.17.0 `--final` gate's coverage stage failed `t/unit/processor/185-a-schedule-page-is-cached-until-its-state-changes.t`
  and `t/unit/processor/131-a-static-says-when-it-changed.t`, both of which passed in the plain
  suite minutes earlier. Under instrumentation a render takes tens of seconds and each test read
  the clock at the wrong moment. 185 bounded a `ttl:` page's max-age by `time` read after the
  render returned, though the engine fixed max-age when it rendered, so the bound was as much
  too tight as the render was slow; it now uses the time read before the request. 131 stamped
  the "fresh" file a minute ahead once at the top of a file that runs for over a minute, so by the
  If-Range request it was more than a second behind the clock and the engine rightly answered
  206; the stamp is now set an hour ahead immediately before that request. Each assertion still
  fails when the engine is wrong (checked by scratch edits to the clamp and to the one-second
  rule). Tests only; no engine change.
- SM1448 (e36cef5f) **docs: the compliance records cover 0.17.0, the stable.** OBLIGATIONS.md
  and TECHNICAL-FILE.md are walked against the 0.17.0 line (`git log 930e7f32a..f02c7cbb0`, 19
  commits: SM1442 to SM1447) and stamped 0.17.0, channel stable (rulings 227, 242). 0.17.0 is cut
  with `--final` as the stable promotion of the 0.16.12 beta with only the fixes of the 0.16.11
  and 0.16.12 field passes; the first stable since 0.16.0, it carries 0.16.1 to 0.16.12, and the
  feature freeze (ruling 228) ends with it. It is not security-critical: no change since
  0.16.12 fixes a known vulnerability. Drafted by the developer agent and confirmed by the release
  manager on 12 Nov 2026 (ruling 251): register entries for SM1444 (a hardening of a default list, no trigger), SM1447 (messages and
  check text, no trigger) and the finished SM1446 (the detached full backup: who, how long, one at
  a time, and the residual that two starts in the same instant can both pass the check; no
  trigger; the residual is accepted as written), the walk's entry, one STRIDE row and a section in
  docs/architecture/security.md. The restore-rehearsal row is closed (ruling 247). The 0.17.0
  stable is not the beginning of general-availability marketing, so the first third-party
  pentest stays due by 31 Dec 2026 (ruling 249); the bench baseline is re-captured after 0.17.0
  (ruling 250). The Declaration of Conformity, which a stable cut
  does not require signed (ADR 0010), is restamped to 0.17.0 and stays unsigned. UPGRADE.md's
  0.17.0 notes are one section whose opening paragraph takes a site on the 0.16.0 stable through
  0.16.1 to 0.16.12 in order.

- SM1446 (2f58e1c1) **fix: a backup that did not finish is never listed as a backup.** A full
  backup of a large instance from the Backups page was killed mid-tar by a deadline in front of
  the manager; the empty name it had claimed was listed as a full backup (size 0, no sha256),
  the page showed nothing, and the audit trail had no row. `backup-list` now lists an empty
  claim, and an archive whose gzip stream stops part way with no sha256 beside it, under
  `unfinished` with its time and how to remove it, never under `backups`; restore and site-package
  apply refuse one by name, `install.pl --restore-full` refuses one before anything is laid, and
  `lazysite check` names each, and a staging directory a killed backup left. A request terminated
  mid-tar (TERM, the pool relay's first signal) stops tar and keeps nothing. The trail records a
  backup's start by file name as well as its outcome, which now names the file and, for a full
  backup, the kind `full` (it read `manual`). The Backups page shows the outcome beside the button
  (the name, the refusal, or that the server stopped waiting), reads the list again whatever
  happened, and shows unfinished backups apart with a Delete. A finished backup records its
  sha256, as it has since SM183. **A full backup now runs detached from its request (ruling
  248):** `backup-create&scope=full` answers at once with the name and `in_progress`, a worker
  takes the backup and writes its start and outcome to the trail, and `backup-list` lists it
  under `in_progress` while its process is alive (for at most six hours), then as a backup or as
  unfinished; the page follows it until then. Restore and delete refuse one in progress, and a second full backup is refused while one is. The
  registry rebuild and the backup share one detach helper (`Lazysite::Util::detach`). A
  field-pass fix (rulings 206, 227, 228, 248).
- SM1447 (0dcc97a7) **a refusal names the user who can actually run the command.** On a Hestia
  host the store files in `lazysite/auth/` belong to the web server's user, not to the
  directory's owner, so the root refusal of `lazysite acl` and the check's advice sent the
  operator to a user who then could not read them. The user named is now the owner of the files
  the command reads and writes (each owner, where they differ), through one helper used by acl,
  handlers, check and users. The address-profile refusal names the file's owner and the user to
  run as. The upgrade's ADDRESS PROFILES line says it could not check the unread directory, names
  its owner and the rerun, and no longer says calls are false.
  The check says ok only about what it read: a walk that could not read part of the tree prints no
  ok (form patterns, protected content, the template cache, ownership, content history, content
  provenance, theme assets, the asset mirror) and its warning names the user who owns what was not
  read; an unreadable acls.json, which hid every page from the public page set, now makes the page
  check say so instead of "0 public page(s)". Every piece of advice spells the command through
  cli_spelling, never a bare `lazysite`.
- Docs: SM1445 filed, for after stable, the owner's other bad-URL blocker requests. An agent
  adding patterns (R1), an agent seeing blocked addresses and a visitor's block state (R2) and a
  built-in pattern edited or switched off for a site that serves it (R4) are features under the
  freeze (ruling 246); `docs/feature-requests/SM1445-*.md` records them for 0.17.x edge. It is a
  candidate, not shipped. No code.
- SM1444 (55fa35c2) **security: the bad-URL blocker counts probes for credential files.** Scanners
  fish for the dot-directories of developer and cloud tools and for app config files no lazysite
  site serves; those requests stayed under the threshold. The built-in patterns now include
  `/.docker/`, `/.claude/`, `/.cursor/`, `/.kube/`, `/.azure/`, `/.vscode/`, `/.idea/`,
  `/.terraform/`, `/.gnupg/`, `appsettings*.json`, `aws-exports.js` and `/wp-json/batch`, in the
  blocker and, but for the batch endpoint (the stats sweep catches that), in the stats noise set
  (the same block in both, checked by t/tools/640).
  `/app.js` and `/app.config.js` stay out: a real site can serve them. A site's `bad_url_extra`
  still adds to the list, and a real file is still spared. A field-pass hardening (ruling 245):
  no new setting, tool or UI.
- SM1443 (28d9e917) **docs: the restore rehearsal is rerun on the shipped 0.16.12 tarball, and
  a full restore is one command that gives a site that serves.** `install.pl --restore-full`
  onto a new docroot and cgi-bin took 743 ms; the content, the auth store, `lazysite.conf`, the
  three cgi-bin entry points and the 0.16.12 install state were present, and `lazysite check
  --group` reported 0 failures (it was 3 on 0.16.11). A backup whose `lazysite/` is a symlink is
  refused before anything is changed. SM602 stands. `docs/RELIABILITY.md` has the new row and the
  0.16.11 row's date is now ISO, so the compliance check reads the newest rehearsal. The release
  manager confirmed the rerun on 12 Nov 2026 (ruling 247) as the 0.17.0 stable cycle's rehearsal,
  and the obligations row closes. Docs only; no shipped code changes.
- SM1442 (78b74915) **tests: t/tools/158 proves a killed cover is not a test failure in a quarter
  of a second, not 270 s.** The 0.16.12 gate failed on 158 alone, killed at the suite's 300 s
  per-test deadline. Before its report step `tools/coverage.sh` digests every input that decides
  coverage (`tools/coverage-inputs.pl`, PPI over the tree); that costs 238 s of CPU on a cold
  cache, and the gate's staged tree has none. 158 now runs the real coverage.sh from a fixture
  root that has no coverage-inputs.pl, so the digest is empty and the stage goes straight to the
  cover step the test is about. Every assertion is kept; the deadline is unchanged. Test-only; no
  shipped code changes.
