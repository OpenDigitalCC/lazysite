# lazysite - Developer guide

For someone **changing lazysite's code**. The deep references live under
[docs/architecture/](architecture/) and [docs/development.md](development.md);
this is the orientation.

## Architecture in one screen

lazysite is a set of **Perl CGI scripts over a shared `lib/Lazysite/` module
tree** (19 modules since the SM079 modular refactor: `Util`, `Audit`,
`Auth::*`, `Manager::*`, `Capabilities`, `Fetch`, `BadUrl`, `Aliases`). The one deliberate exception is the **processor's
render path**, which stays module-free so the page-serving hot path has no
`@INC` dependency (see `docs/adr/0001-capability-resolution.md` and
`docs/architecture/code-quality.md`). Since SM944 the processor is split by area
into **parts** under `lazysite-processor/`: package-main files it requires by
absolute path from beside itself, never through `@INC`, so the property holds.
State a part shares with the script is declared `our` in the script and aliased
in the part with a bare `our ( ... );`; a part never names the script's `my`
variables (t/lint/215).
Core-Perl only, plus optional Template
Toolkit / Archive::Zip / DB_File.

| Script | Role |
|---|---|
| `lazysite-processor.pl` | the request pipeline: render Markdown pages, TT, cache, registries, auth/payment gates, the trust gate; dual-mode (CGI / FastCGI accept loop) |
| `lazysite-auth.pl` | cookie login, claim redemption, pairing-key exchange, token rotation, forgot-password, TOTP - sets `X-Remote-*` for downstream CGIs |
| `lazysite-manager-api.pl` | the manager UI back-end + the token control API |
| `lazysite-dav.pl` | the WebDAV (class 1+2) publishing endpoint with its own Basic auth |
| `tools/lazysite-users.pl` | the account/credential CLI (also called as an API by the others) |
| `install.pl` / `tools/build-manifest.pl` / `tools/manifest-to-sbom.pl` | install + release tooling |
| `tools/lazysited.pl` + `lib/Lazysite/Daemon/` | the persistent runtime (SM666): a supervisor, one child per service, a scheduler running engine jobs as a `run_jobs` account; born disabled (ADR 0009), `lazysited@.service` per site |

**Dual-mode dispatch (SM142).** The processor detects a FastCGI listen
socket on fd 0 (the spawn-fcgi convention, used by the SM139
`lazysite@.service` pool unit via `tools/lazysite-pool.pl`) and services
requests from a persistent accept loop; invoked as plain CGI it takes the
single-shot path, byte-identical to before. Both paths share
`handle_one_request` (per-request state reset + the die-guard); `FCGI` /
`FCGI::ProcManager` are lazy-required, so the CGI path has no new
dependency. When adding request-scoped state, reset it in
`reset_request_state` - state isolation across consecutive pool requests is
pinned over the real FCGI protocol via `t/lib/MiniFcgi.pm`.

**The persistent runtime (SM666).** Since 0.13.0 a site may run a second per-site
process beside the pool: `tools/lazysited.pl` starts `Lazysite::Daemon::Supervisor`,
which forks one child per service in `services()` (phase 1: the scheduler),
restarts a dying one with backoff until a ceiling, and reports through the
`Lazysite::Lifecycle` contract. **A job is engine code**: the closed table
`%JOBS` in `Daemon/Service/Scheduler.pm` names each with `every` (seconds),
`needs` (the capability the same work costs through the manager - the test reads
it from the manager API's gate table, so a job cannot need less) and `run` (a
body in `Daemon/Jobs.pm` taking `docroot` and `actor`, returning
`{ ok, detail }`, `{ ok => 0, error }`, or dying). Jobs run as the configured
`daemon_job_user`, which must exist and hold `run_jobs`; a refusal is recorded,
not a run. No configuration can add a job. The run record
(`lazysite/daemon/scheduler-runs.json`) is the operator's only view of what a
job did, so `detail` carries numbers. Tests: `t/unit/daemon/`.

Capabilities are channel x action grants carried by **groups**
(`lazysite/auth/groups-settings.json`, edited on the manager Groups page; see
`docs/adr/0003`), resolved per request through the one resolver
(`Lazysite::Auth::Settings::caps_for`); enforcement lives in `lazysite-dav.pl`
(`authorise`), the manager API, and the MCP connector.

## Conventions

- **Self-contained CGIs**, core-Perl, no CPAN at runtime. New deps must be added
  to `dist/config/sbom-deps.json` or the strict SBOM gate fails the release.
- **`.perlcriticrc`** is the enforced lint profile; `return undef` is the project
  idiom (see code-quality.md).
- **`.perltidyrc`** is the formatting profile, gated CHANGED-CODE-ONLY: the
  existing hand-formatting stays, but code you add or edit must match it. Run
  `perltidy -b <file>` on what you touch, or `tools/tidy-check.pl` to see which
  lines the gate (`t/lint/06-tidy.t`) will flag.
- **Conventional names** (view.tt, lazysite.conf, /manager, …) are settled -
  see code-quality.md.
- **Engine-owned vs author files.** The engine owns `lazysite/auth`, `lazysite/cache`,
  `lazysite/manager`, `cgi-bin`, the `*.pl` scripts and the form-secret configs;
  these are protected (the WebDAV blocklist and the whole-`lazysite/` denial refuse
  writes to them) and enumerated for agents in the capability map's `engine_owned`
  list. A partner should reach the site through the API / MCP / WebDAV surfaces,
  never by editing the engine. For an author's own *private* content (drafts, notes
  not meant to publish), the convention is an `_` prefix (e.g. `_drafts/`) as a
  do-not-touch signal; it is a convention for new content, not a rename of the
  existing tree and not an enforced mechanism.

## Validating page source (SM887 F2)

`Lazysite::Validate` is the engine's page checker, and every surface that wants
one calls it rather than growing its own. It was `_validate_page` inside
`lazysite-mcp.pl`, reachable only by an authenticated partner over HTTP against
a live site; it is a module now, so CI, a pre-commit hook, a test, or a person
with a file can ask the same question and get the same answer.

```perl
use Lazysite::Validate qw(validate_content validate_file);
my $r = validate_file( $path, docroot => $d );   # docroot optional
#  { valid => 0|1, issues => [...], warnings => [...] }
```

On the shell, and the reason the exit status exists:

```sh
lazysite validate page.md && publish     # 1 on an issue, 2 on bad usage
lazysite validate --docroot /srv/site --json page.md
lazysite validate --strict page.md       # warnings count too
```

- **A message carries its own `severity`** (`issue` / `warning`), plus `kind`,
  `message`, `line` where there is one, and `file` where the caller gave one.
  MCP still returns them split into `issues` and `warnings`, because that is
  what partners parse.
- **`valid` is false only for an ISSUE.** A warning is a judgement the author
  may have made deliberately, and a gate that failed on those would be a gate
  people learn to bypass.
- **Two checks need a site** - `db:` table bindings and whether a named form is
  bound. Without a docroot they report that they could not check, rather than
  passing: a check that skips silently is a check that always passes.

## Tests

### Which tests to run when (the tier ladder)

One answer per situation, so "which directory" stops being the question people
get wrong. `make tiers` prints this.

| Tier | Cost | When | What |
|---|---|---|---|
| `make tier-dev AREA=x` | seconds | every edit | compile + tidy lint, plus `t/unit/<AREA>/` |
| `bash tools/precheck.sh` | minutes | each commit, and **the handoff's test run** | every lint, the tests naming a changed file, and the tests of each AREA the change touches (`tools/precheck-areas.pl`, SM1061) |
| `bash tools/handoff.sh [--stack BASE]` | minutes | **before a branch is offered for review** | the precheck on each stack branch plus the review's own tripwires (clean tree, the generators, the mangled-literal check, the tracked-tree check); prints the one line the handover carries (SM764, SM1061) |
| `bash tools/suite.sh` (`make tier-review`) | ~18 min | **on demand** | the whole plain suite at `-j<nproc>`, one run at a time on the host (a lock in the common git dir; a second run waits) |
| `bash tools/handoff.sh --full` / `--release` | + the suite | a branch that wants the suite / a branch bound for a cut | the handoff plus `tools/suite.sh`; `--release` adds the bench |
| `tools/gate-main.sh` | the release gate | **required for a release**: after a landing, before a cut | `tools/release.sh gate`: suite, bench, coverage on main's tip |
| `make tier-release` | ~80 min | by hand, once per cut | suite (through `tools/suite.sh`), then bench, then coverage |
| `bash tools/overnight.sh` | the night | 00:30, from claude's crontab | **where READY comes from**: the queued stacks prechecked, cherry-picked onto main in queue order and tested with one whole suite, run on the build machine (`tools/integration.pl`, SM1062, n989); an empty queue runs `tools/nightly-remote.sh` (the build machine) on main |

**The whole suite is not the handoff (SM1061).** The release manager ruled on
2026-10-12: *a targeted subset on each commit and handoff (precheck); the whole
suite on demand; the whole suite required for a release; and, as safety nets,
"Area subset + nightly".* That day four agents each ran the whole plain suite
in their handoff at once on an 8-core host; the load reached 26-30 and every
suite slowed from ~1,080 s to ~1,950 s - and the handoff suite caught nothing:
every handoff fault was found by the precheck, and the one cross-stack clash
(t/unit/processor/101, broken by a change to `lazysite-processor/sources.pm`)
by a whole-suite run on main. The precheck now runs the tests of every area a
change touches, which selects that test.

**The overnight queue: the night tests what is about to land (SM1062).** The
release manager ruled on 2026-10-12: *"maybe the suite runs on its own branch,
not main, then the review process checks that in to main"*. A stack is queued
rather than handed off in the day: `bash tools/overnight.sh --queue WORKTREE TIP
[--full|--release]` appends `WORKTREE TIP [FLAG]` to `tmp/overnight/queue.txt` in
the main checkout (FLAG is still accepted and changes nothing: every stack gets
the whole suite, and the bench is the release gate's). At 00:30
`tools/overnight.sh` takes the whole queue (lines added while it runs wait for
the next night) and runs `tools/integration.pl` at nice 19 and idle I/O:

1. **Release.** Every queued worktree, and any worktree holding a branch of a
   queued stack, is detached at main, so vcs-review can offer the branches in
   the morning. One with uncommitted changes is left alone; its stack is NOT
   READY.
2. **Precheck, on the integration tree (SM1080).** Each stack is prechecked
   as `tools/handoff.sh` does - the mangled-literal check, then
   `tools/precheck.sh` - but AFTER its commits are cherry-picked onto the tree
   (step 3), branch by branch, each against the tree before its commits. A stack
   based on an older main is therefore checked where main's later fixes are
   present, as the suite is; on its own tree it failed on faults main had
   already fixed. A failure is NOT READY, the tree goes back to what it was
   before the stack, and the stack stays out. The results file says where each
   stack was based: `BASE: <tip> sits on <sha>; stack base is older than main by
   N commits`.
3. **Build** `tmp/wt-integration`, a detached worktree, fresh from main: each
   stack's commits that `git cherry` says are not yet applied are cherry-picked
   in queue order. vcs-review lands by cherry-pick, so landing the stacks in
   that order makes main this tree - a merge would test a tree no landing
   produces. A stack that does not apply is reported `CONFLICT with <earlier
   stack>: files` (or with main), left out, and the rest continue; a commit
   already on main (a stack landed in part) is skipped. The tip is kept as
   `review/assess/integration`: vcs-review offers no `review/assess/` branch
   (`review/integration` it would offer).
4. **One whole suite** on that tip, **on the build machine** (n989, home-tech
   W-2 to W-5, the owner's ruling of 2026-12-07). `tools/integration.pl` calls
   `tools/integration-suite-remote.sh`, which bundles `review/assess/integration`
   with main and the tags, pushes the archive with `dispatcher-push`, starts
   `build-run ARCHIVE review/assess/integration 4` with `dispatcher-run --async`,
   waits with `dispatcher-wait` (waits of 300 s, 3 h at most and inside the 5 h
   the whole run keeps to; then it stops the run), and reads the machine's prove
   log back with `build-log`. It uses `tools/remote-build-lib.sh`, as
   `tools/nightly-remote.sh` does. There is no ai-dev limit on the build machine.
   What stays on this host is light git work: the queue, the merge, each stack's
   targeted precheck (`tools/precheck.sh`: compile, lint, and the tests that
   cover the change, two jobs at nice 19 on CPUs 0,1 - a medium run, never the
   whole suite), conflicts and the landing decisions. **There is no local
   fallback.** When the build machine cannot be reached, or answers no `prove
   exit` line, the results say `NO VERDICT: the build machine gave no answer
   (unreachable|noresult): ...; the suite was NOT run on this machine`, the
   stacks go back on the queue, `integration.pl` exits 4, and
   `DATE-overnight-integration-no-verdict.md` is filed in `inbox/`. A run still
   going after the wait is stopped and the night is RED for it.
5. **The verdict**, in `tmp/overnight/results-DATE.txt`. GREEN: `LAND IN THIS
   ORDER:`, the stack tips with SHAs, and a `READY FOR REVIEW: BRANCH SHA (...)`
   line per branch, as `tools/handoff.sh` prints it. RED: each failing test file
   is run again alone - on main, on each stack applied alone on main, and, when
   no single stack fails it, on each pair - and put down to `main itself`,
   `stack X` or `stacks X+Y together (clash)`. Only the stacks named are NOT
   READY; the rest are READY and say they were not implicated. These re-runs
   are single test files, one at a time, on this host at nice 19 on CPUs 0,1:
   at most `2 + N + N(N-1)/2` per failing file for N stacks, and at most
   `LAZYSITE_ATTRIBUTE_RUNS` (default 24) in the night; a file left when that
   budget is spent is `not attributed` and implicates every stack (it is never
   read as a pass or a clash). The verdict carries a `BUILD RUN:` line with the
   build machine's run id. A red night, or
   any CONFLICT, also files `DATE-overnight-integration-red|green.md` in
   `inbox/`; a green night files nothing there.

An empty queue (or one where every stack was left out) runs the plain nightly
instead: `tools/nightly-remote.sh` (n982), the whole suite on main's tip on the
build machine, logged to `tmp/nightly/DATE.log` (the newest 14 kept); a
failure files `DATE-nightly-suite-failed-on-SHA.md` in `inbox/`. Either way main
is checked every night. A second overnight run finds the runner lock held and
logs a skip rather than queueing, so one night cannot overlap the next.
`tools/handoff.sh` keeps its daytime role: a quick precheck-only check for an
agent that wants one before queueing.

Two measured facts that explain the shape (SM269 phase 0/1, 6 cores): the plain
suite is ~330s sequential and ~122s at `-j4`, and the release gate is ~80
minutes of which **coverage is 92%**. So the ladder does not speed up the gate -
nothing short of phase 3 does. It exists so a problem surfaces while the code is
being written rather than at the cut. (The suite has since grown to ~1,200
files; on 2026-10-12 it took ~1,080 s on a quiet host.)

**A branch is not offered for review without `tools/handoff.sh` saying READY.**
The 0.13.4 cut was launched three times because two faults - one a textual
pin one test file over from the change - reached review and the build without
the whole suite having been run on the branch; each cost a review round-trip
through a release manager who was not watching (SM764). The tier existed; the
script is what makes running it the handover rather than a step before it.
Since SM1061 what that script runs is the precheck, widened by area; the whole
suite is on demand, nightly, and required for a release. Since SM1062 the READY
a stack is offered with comes from the overnight integration run, which runs
that precheck and then the whole suite on the stack together with everything
else queued; `tools/handoff.sh` by day is the quick check before queueing.

Every tier passes `-l`. Without it, tests that load `Lazysite::` modules die
with zero tests run and `prove` reports a failure whose cause is not on screen.


Five-level taxonomy under `t/`: `unit/`, `integration/`, `journey/`, `smoke/`,
`lint/`, plus `tools/`. Run `prove -r t/`; the run prints its own totals on the
final `Files=… Tests=…` line, which is the number to quote. (A count written
into prose here is stale by the next release and misleads about the suite's
size - this one said "≈2,700" while the suite had grown well past it.) The CGIs are exercised
as **subprocesses** (`open3`/`open2`) with CGI env, or in-process via a
`LOAD_ONLY` hook. `t/lib/TestHelper.pm` has the fixtures (`setup_dav_site`,
`run_processor`, …). `tools/bench.pl --check` is the performance gate.

## Extension hooks (SM1369, ruling 55)

Core names no extension: what an extension needs from core is a hook its descriptor
declares, never a line in core that knows it by name. `t/lint/321` fails a new such line;
the files that have them today are an allow-list in that file that may only shrink, so
when a hook slice removes some, lower the counts there.

- **Declaring.** `owns.hooks` is a mapping of hook kind to declaration, and
  `owns.requires` lists the ids of the extensions this one builds on. The kinds are
  `%Lazysite::Extensions::Hooks::KINDS`. A kind is refused until the slice that builds
  its consumer marks it `live`, with its shape (`form`, `functions`, `fields`,
  `required`); make it live in the same change that adds the code calling it. A
  function is named in full, `Module::Name::function`.
- **The payload.** The extension's code sits beside its descriptor:
  `extensions/<stem>.pl` and `extensions/<stem>/lib/`. A hook module must be a file
  there and must not exist anywhere else on `@INC`.
- **The index.** `lazysite/extensions.index.json`, built by
  `Lazysite::Manager::Extensions::rebuild_hook_index` on enable, disable and save, and
  by `install.pl` on upgrade. A site with no hooks has none.
- **A public page (`site_pages`, SM1587).** `site_pages: [ { page => 'name.md', path =>
  'Module::function' } ]` serves `pages/name.md` from the extension's payload at the
  site path the function answers (`/shop/hello`; nothing means no page now). It is
  called with the hook context (`docroot`, `lazysite_dir`, `version`) on a request no
  page of the site's own answers, only while the extension is on. The site's own `.md` or
  `.url` at the path wins; core refuses a path the engine owns (a system page, `docs`,
  `assets`, `cgi-bin`, `lazysite`, the manager and sign-in paths, `index`) and one
  that is not plain segments of letters, digits, hyphens and underscores. `depends: [ 'file' ]` (SM1589)
  lists the files in the site's `lazysite/` directory the path function reads: with it the
  worker keeps the answer, per site, until the index, the conf, the version or one of those
  files changes (device, inode, size, mtime and ctime), and does not keep it while any of them
  is stamped within a quarter second, or within two seconds when the stamp is a whole second
  (a file system that keeps no finer time); without it the function is asked on every request. The page carries
  its own `auth:`; the hook adds no gate, and its render is never cached. Two extensions
  that answer one path: the first by id serves. `system_pages` is not this: it is
  reserved for the engine's own pages (SM1490).
- **Calling.** `Lazysite::Extensions::Hooks::call_hook( $docroot, $id, $function, @args )`
  returns `( 1, @result )` or `( 0, $why )`. The caller decides the safe answer for a
  failure: signed out, an empty value, a failed delivery, not wanted.

## The Odoo extension's tests and OOM (SM1081)

The Odoo extension uses OOM (`libodoo-oom-perl`), which is another project and changes on its
own schedule. **An OOM change must never stop a lazysite build** (release manager,
2026-10-14: "it isn't intended that oom changes will prevent a lazysite build ... we can't be
testing against odoo to run a lazysite, it's just an extension, not core"). So:

- **Every Odoo test runs on a pinned snapshot of OOM inside the repository**, `t/vendor/oom/`:
  its library, its test doubles, its data and its specification, taken from one released commit.
  `t/lint/261` holds it to its `MANIFEST`, so it never changes by accident; `t/lint/262` fails
  any file under `t/`, `lib/` or `tools/` that names OOM's tree or reads OOM from the host's
  perl5 directory. Nothing in the gate reads `/srv/projects/odoo` or an installed OOM.
- **Adopting a newer OOM is one reviewable commit**: `tools/vendor-oom.sh [--deb FILE] COMMIT`
  refreshes `t/vendor/oom/`, rewrites the `MANIFEST`, and prints what the SM747 filing's copy
  of the specification must now say. Update the filing in the same commit; `t/lint/207`
  fails until the filing and the snapshot agree. Run the Odoo tests, and the compatibility
  tier below, before proposing it.
- **The compatibility tier is advisory**: `tools/ext-compat.sh` runs the same tests against the
  installed deb and against OOM's tree, one line per target. It always exits 0 and is never the
  gate. `tools/overnight.sh` runs it after the nightly suite and a failing target files one
  short note in the inbox naming the failing files. `LAZYSITE_OOM_LIB`, `LAZYSITE_OOM_TEST_LIB` and
  `LAZYSITE_OOMD` (the target's daemon) exist for it alone; each target runs with no host packs
  (SM1330).
- **Live Odoo is never in an automatic run.** `tmp/live/odoo-live.pl` is manual: read-only unless
  `--writes` is given, and `--writes` refuses to run unless its config says
  `test_database: yes`. It never prints a password, key or session id.
- The lazysite packages do not depend on OOM: `debian/control` has no `libodoo-oom-perl` in any
  relation. The extension declares it (`owns.deps`) and refuses, by name, when it is missing or
  older than 0.03.

## A reliable gate (SM1083)

A gate must not start where it cannot finish, and a failure must be cheap to read.

- **The guard.** `tools/preflight.sh HEAVY` refuses to start a heavy job unless
  MemAvailable is at least 5 GB, the stage base has 3 GB and 600,000 inodes
  free and the heavy lock is free; swap in use over 1 GB refuses only when
  MemAvailable is also under 7 GB (swap lags), and is otherwise a note. It prints one line
  naming the failed condition and exits 3, which a caller treats as a SKIP.
  Thresholds are env-overridable (`LAZYSITE_PF_*`, see the script header).
- **The lock.** The gate, `tools/coverage.sh` run alone and `tools/suite.sh`
  share one lock under the git common dir (`tools/heavy-lock.sh`); a waiter
  names the holder. A nested job (the gate's own coverage stage) sees
  `LAZYSITE_HEAVY_HELD=1` and does not lock again.
- **The disk stage.** The gate stages in /var/tmp/lazysite-stage unless
  `--stage-dir` or `LAZYSITE_STAGE_DIR` is given; /tmp is RAM-backed and /srv is
  nearly full. Retained stages older than 2 days are removed at the next run.
- **Coverage for certified only** (ruling 256, release manager, 2026-11-15; it
  replaces SM1083's "stable only" of 2026-10-16). An edge, beta or stable gate is
  the suite, the bench and the release material checks, and its receipt says
  `coverage=not run (channel stable; certified only, ruling 256)`; build accepts
  that for edge, beta and stable and refuses it for certified. The coverage stage
  runs for `--certified`, or on any channel with `LAZYSITE_COVER_FORCE=1`, or on
  demand through `tools/coverage.sh` as advice.
- **Coverage on demand.** `tools/coverage.sh` is not scheduled. It skips when
  its inputs digest matches a recorded pass (the gate reuses one), uses 4 jobs
  when MemAvailable is at least 8 GB and else 2, and a killed `cover` is
  reported as `KILLED (memory/signal)`: not a test failure, not a shortfall.
- **A stopped gate resumes where it stopped** (SM1449 R1, R2, R3). The suite stage keeps a
  pass by tree id (see "A tree is never run twice", below), so a gate rerun on a tree that
  passed prints `suite: passed on this tree (TREE) at WHEN, reused`, skips the suite, and puts
  `suite_from=` and `suite_passed_at=` in the receipt: the release evidence says what was reused
  and from when. A suite stopped or failed keeps nothing. Coverage groups run cheapest first:
  `coverage-parts.sh` stamps each measured group's wall time into its pass record (`seconds`),
  and the next run orders the groups by the time of each one's last pass, shortest first; groups
  never timed come after, in map order (`tools/coverage.sh --groups` lists them in that order).
  A group that takes over an hour is run as parts (R2): `%SPLIT` in `tools/coverage-groups.pl`
  names it and the most parts (the processor group: six), and its tests are dealt among
  `GROUP-1` to `GROUP-N` by a hash of each test's path, at least 20 tests a part. Every part has
  its own digest, cover DB (`cover_db-GROUP-N`), floors and pass record, and gates the group's
  whole file set, so no floor moves. `coverage-parts.sh` says when a group or part took over an
  hour: raise its count in `%SPLIT`, or add the group.
- **The overnight run** does nothing when main is the commit the last green
  night tested and the queue is empty.
- **The digest.** `perl tools/failure-digest.pl LOG` prints at most 20 lines:
  file, first failed assertion, first diagnostic, class ENV or TEST. The
  nightly inbox note and the gate's failure message use it.

## Patch releases (SM1454)

A patch to a stable line (0.17.1 after 0.17.0) is gated on its diff, not on the whole suite.

- **`tools/gate-main.sh --final --patch`** takes the newest release tag of the line below the
  target (v0.17.0), needs that release's gate receipt to say `result=pass`, and runs every lint,
  `bench --check` and the tests `tools/precheck-select.sh` picks for the diff from that tag (the
  tests that name a changed file, the changed tests, and each touched area's tests, slow ones
  included). It is the whole suite instead, with the reason in one line and in the receipt, when
  the diff changes `t/lib/`, a file under `t/lint/` that is not a test, `tools/release.sh`,
  `tools/gate-main.sh`, `tools/patch-plan.pl`, `tools/precheck*`, `Makefile`, `cpanfile`, `dist/`
  or `debian/`, or any file `tools/precheck-areas.pl` has no row for (documents, the changelog
  and `download/` are not counted). Edge, beta and certified gates refuse `--patch`.
- **A stable patch is built from its branch (SM1475).** Main carries the next release's
  unreleased work, so a patch is gated and built where it is, on its own branch:
  `tools/gate-main.sh --ref BRANCH --version X.Y.Z --final --patch`, then
  `tools/release.sh build X.Y.Z --notes FILE --final --ref BRANCH`. `--ref` is the name
  `gate-main.sh` already uses for the same thing. Build refuses `--ref` off stable and for main,
  unless the gate receipt for the version is a `--patch` receipt (it names `suite_base`) for the
  branch's current tip, the branch descends from the base tag (the newest release of the line
  below the target) and its `download/` holds that base's stable set. It then does what a build
  does, on the branch: the release commit and the stable `download/` commit go on the branch's
  tip (in a worktree of it; one checked out elsewhere moves with it and must be clean), the tag
  is on the release commit, the branch ref moves to the `download/` commit, and the release
  material tool and the checks are the branch tip's own. **Local main is not moved.** The build
  ends by printing the way the release commit reaches main: a branch made from main
  (`claude/land-vX.Y.Z`, with its worktree and the SHAs, ready to run) that merges the branch's
  new tip, which the release manager lands by fast-forward. `publish` is unchanged: it pushes
  main and the tag together, and refuses while the tag's commit is not reachable from local main,
  so a stable tag never reaches origin ahead of main; after the merge has landed the tag is
  reachable and one `publish` pushes both. The patch branch itself is not pushed.
- **A tree is never run twice.** A suite pass is kept under `tmp/release-gate/suite-passes/` by
  tree id, version, channel and mode; a gate of that tree skips the suite and the receipt names the
  record. A record that does not read is a refusal naming the file; `LAZYSITE_SUITE_FRESH=1` runs
  the suite and replaces it.
- **Its register entry is drafted on the branch.** Put the entry in `docs/SECURITY.md` with the
  fix, as drafted by the developer agent and "awaiting the release manager's confirmation" in
  both its Assessment line and its verdict line; `t/lint/594` fails an entry dated 2026-11-16 or
  later that says it otherwise ("for the release manager's confirmation" is not the marker).
  The compliance check names it and passes it (it blocks a certified cut). After the release
  manager's ruling the developer agent runs `tools/release.sh confirm-register SMNNNN --ruling N`
  (and `--trailer "Assisted-by: ..."` for the commit's trailers); it cuts the branch
  `claude/confirm-SMNNNN` from main in a worktree under `tmp/`, rewrites the marker in every
  entry that names the number to "confirmed by the release manager on D Mon YYYY (ruling N)",
  commits `docs/SECURITY.md`, holds the branch for vcs-review and prints it. That branch is
  what lands; nothing is committed on main by the tool or by anyone.
- **The records are written by the release, not by a branch (R6).** `tools/release-material.pl`
  runs in the gate's stage and in the build's release commit, so both agree.
  - *Compliance stamp.* For a stable, edge or beta patch X.Y.Z (Z above 0) whose line has an
    earlier release (the base, the newest `vX.Y.*` tag below the target, whatever channel it
    was cut on; R7) and whose `docs/compliance/OBLIGATIONS.md`
    (`reviewed_at_version`) and `TECHNICAL-FILE.md` (`covers_version`) both say the base, it
    stamps them with the target, sets `reviewed_on`, puts a "Walked for X.Y.Z" section above the
    earlier ones in OBLIGATIONS.md and a patch-walk clause at the front of the technical file's
    `status`. The clause names the diff's runtime files (a path `dist/config/classification.json`
    does not exclude; tooling, tests and docs are not) and the register entries the diff adds to
    `docs/SECURITY.md` (`### DATE - SMNNNN ...`). A runtime file with no such entry, or a record
    that does not say the base, is a refusal naming it: walk by hand. The clause names the
    channel ("a **stable patch**", "an **edge patch**", "a **beta patch**"). A new minor (X.Y.0)
    and a certified cut, on any channel, are not stamped (the compliance check names a record
    that is behind), and a record already at the target (a hand walk) is left alone. It stamps
    that the diff was read against the register, not that each row was re-read.
  - *Filing status.* A `candidate` filing whose CHANGELOG bullet is stamped with its landed SHA
    becomes `shipped`, its status-note opened `SHIPPED (X.Y.Z): `; a bullet that names a part
    (`SM1454 (R3)`, `SM1369 X4`, `SM12 partial`) makes it `partial`, `PARTIALLY SHIPPED (X.Y.Z): `.
    Write a part's bullet that way; a filing with work left under a plain bullet is marked
    shipped, and says what remains in its note only after a hand edit. A status-note that
    contradicts the new status (a `shipped` note that says "not built") fails t/lint/09.
  - *Record checks first.* The gate runs the compliance check and then every release-material
    lint (`release-material.pl --lints`: t/lint/09 and 26 among them) on the stage before the
    suite, so a record fault fails in seconds. `t/tools/687` pins the order.

## The suite on the HPS lab (SM1454 R3)

The full suite is about 6,000 CPU-seconds; `tools/suite-lab.sh STAGE_DIR JOBS OUTFILE` can
run it on an HPS lab VM instead of the dev host. It is a suite runner: the gate's
`LAZYSITE_SUITE_RUNNER` hook runs it in place of its local prove, reads OUTFILE and takes
the exit status. It does nothing unless `LAZYSITE_SUITE_LAB=1`, because the lab path makes
network calls (the lab operator API and ssh) and belongs to whoever runs the gate on a host
that keeps such calls visible. With it set, a bounded check runs first (not the lab's quiet
hours 21:00-07:00 CET, the IPS answers, no open issue names `sch-001`, 20 GiB of guest
memory free, the `~/.ssh/hps-lazysite` key exists); a miss prints
`suite-lab: lab not available (REASON) - running locally` and runs `tools/suite-local.sh`,
the gate's own prove. Otherwise it creates one 8 vCPU / 16 GiB VM (the catalogue's "large",
capped at 75 %), sends the stage tree as a tar stream, installs the Perl modules and tools
the suite loads with apt, runs `prove -lr -j8` and streams its output into OUTFILE. A
failure while provisioning or preparing falls back to the local run; a failure once prove
has started is a failure, as is an exit 0 without prove's `Result: PASS` line. The VM is
destroyed on every exit; a destroy that fails is named on stderr with the command to run.
The installed set is not cached (the lab has no image-build verb), so each run installs it
(about 80 s). The VM has no `md-to-pdf`, so t/unit/extensions/41 and 44 fail there, and
t/unit/manager/98 fails there for a reason not yet found: until those are settled a
lab run of the suite is not clean.

## Where to start a change


1. Read the relevant `docs/feature-requests/SM0xx-*.md` (the design of record).
2. Add tests first where practical (red→green).
3. Keep the change in one self-contained script; update the architecture doc +
   CHANGELOG (commit-ref keyed).

The release contract and commit flow are in [development.md](development.md).
