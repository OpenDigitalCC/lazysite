# Development

Developer-facing notes for the lazysite repo. User-facing docs live
under `starter/lazysite/templates/docs/` and ship inside every installation.

## Working with CC

The development assistant edits the working tree in place at
`/srv/projects/lazysite` and leaves it uncommitted. The operator
(with push rights) reviews and commits; releases are separate from
commits.

The previous `/home/claude/lazysite` sandbox + rsync arrangement was
retired 2026-05-22 (see CLAUDE.md). There is no separate sandbox copy
to sync from; commit.sh commits the in-place tree (SM070).

### Flow overview (SM063, in-place since SM070)

Two scripts, each doing one thing:

- **`tools/commit.sh`** - commits CC's in-place working-tree edits
  with CC's message and pushes to `origin/main`. No tagging, no
  version bump, no tarball build.
- **`tools/release.sh`** - gates main, builds a release as one
  release commit on main with a local tag, and publishes main and
  the tag together. See "Releasing" below.

Main is *unstable*: every landing is gated after it lands, and a
release adds one commit carrying its CHANGELOG section, version
pair and records. Tags are the stable identifiers. Pull a tag if
you want a stable version; pull main if you're developing.

### Commit convention (for CC)

CC writes one file per session:

- **`.commit-message.md`** at repo root. Entire file becomes
  the commit message body. Convention: short title-style first
  line (~72 chars), blank line, markdown body describing
  what changed and why. Example:

  ```
  SM063: split commit and release into two scripts

  Replaces pre-release.sh + make-release.sh. commit.sh handles
  rsync-and-push; release.sh handles test-tag-tarball. Main
  becomes unstable; tags are the stable identifiers.
  ```

Anything else CC used to produce (release-notes, prep scripts,
version-bump commits) is gone. One session, one file, one
commit.

### Running commit.sh

```
tools/commit.sh
```

Preconditions are verified up front (a git working tree, on
main, `origin/main` up to date, CC's `.commit-message.md`
present). Any failure aborts before committing.

The in-place working tree is expected to carry CC's edits;
commit.sh stages and commits them with `git add -A`.
`.commit-message.md` is gitignored, so it is never staged.

On success: commit lands on origin/main, CC's
`.commit-message.md` is deleted so the next session starts
clean.

If the working tree is clean (no edits), commit.sh exits 0
without committing and leaves `.commit-message.md` in place
for a future run.

## Faults found per CPU-hour (SM1551, SM1557)

`docs/reliability/faults.tsv` is the record of faults. When a fault is closed,
add one row (tab-separated, columns `id date kind caught_by note`):

- `id` - the changelog n-number (`n981`; a second fault of one entry takes a
  lower-case suffix, `n981-batch`), or an SM or r number.
- `date` - `YYYY-MM-DD`, the day the fault was found.
- `kind` - `product` (the product was wrong), `test` (the test was wrong) or
  `host` (the machine was wrong). Only `product` counts as a fault found.
- `caught_by` - the repo-relative path of the test file that failed first, or
  `field` when a user or a site found it. Never a guess: when no record names
  the test, leave the fault out.
- `note` - one line.

`t/lint/996` checks the shape and that each named test file exists. The report
reads that file and the test history (SM1548) and only reads:

    perl tools/test-history.pl report-faults --month 2026-12

It prints one table, per tier (the top directory under `t/`, or the name of a
soak or deb row): CPU-hours (the summed wall seconds of each file's rows in the
month), faults found by a test file in that tier, and faults per CPU-hour; then
the files that caught each fault, and a count of faults found in the field.
`--faults FILE` names another record, `--store DIR` another history.

## Releasing

    land -> (auto) gate -> "cut X" -> build -> publish

The release manager lands branches. After each landing Claude gates main's tip
in the background, unattended. When the release manager says "cut X", Claude
runs `build` - minutes, from the receipt the gate already wrote. The release
manager then runs `publish`, which pushes main and the tag together. Nobody waits
for a test, and a release is one commit on main (SM971).

| Step | Who | Command | Takes |
| --- | --- | --- | --- |
| land | release manager | vcs-review | - |
| gate | Claude, after each landing | `tools/gate-remote.sh X.Y.Z [--commit REF] [--beta\|--final\|--certified]` (on the build machine), or `tools/gate-main.sh [--version X.Y.Z] [--beta\|--final]` (on ai-dev) - the release manager chooses | the suite, bench and coverage (~6 min to ~75 min; coverage is reused when its inputs are unchanged) |
| cut | release manager | says "cut X" | - |
| build | Claude | `tools/release.sh build X --notes FILE [--beta\|--final] [--security-critical]` (the last needs `--final`) | minutes |
| publish | release manager | `tools/release.sh publish X` | seconds |

### The release material, written by one generator

`tools/release-material.pl VERSION --dir DIR [--channel C] [--notes FILE]
[--date D]` writes everything mechanical about a release into a clean checkout:

- `CHANGELOG.md` - `## Unreleased` becomes `## X.Y.Z - CHANNEL: subtitle
  (DATE)` under a fresh empty `## Unreleased`, and every entry whose first line
  still carries `(PENDING)` gets its landed SHA;
- `docs/releases/CHANGELOG-archive.md` - at a new minor (X.Y.0), the earlier
  minors' sections move there unchanged (lint 210);
- `docs/FEATURES.md` - the timeline entry and the subtitle's "as of vX.Y.Z";
- `VERSION` X.Y.Z and `NEXT_VERSION` X.Y.(Z+1), by `tools/bump-version.pl`;
- `starter/lazysite/templates/docs/ai-briefing-practice.md`, by `tools/import-field-practice.pl`;
- `docs/INDEX.md`, by `tools/gen-doc-index.pl --write`.
- `docs/feature-requests/*.md` - a filing whose bullet is stamped and whose status is
  `candidate` becomes `shipped` (`partial` when the bullet names a part), and a
  `SHIPPED (PENDING)` status-note says the version (SM1454 R6 b);
- `docs/compliance/OBLIGATIONS.md` and `TECHNICAL-FILE.md` - on a **stable patch** whose
  records were walked at the line's previous release: stamped with the target and a
  dated patch-walk clause naming the diff's runtime files and register entries, or a
  refusal saying what to walk by hand (SM1454 R6 a; docs/DEVELOPER.md, "Patch releases").

**A PENDING ref is resolved from git, never guessed.** The SHA is the one commit,
since the newest tag reachable from HEAD, whose diff added that exact line to
`CHANGELOG.md`. No such commit, more than one, or the same line twice: the
generator refuses, naming the entry, and writes nothing. Stamp that one by hand
in a landing; a main that moved only in release material needs no new gate.

`--paths` prints the **release-material allowlist** - the files above plus
`docs/releases/GATE-LOG.md` and `dist/config/coverage-last.json`, which the build
writes itself - and `--lints` the checks that read them (t/lint/214 keeps that
list complete).

### Gate

`tools/gate-main.sh` resolves main to a SHA, takes `NEXT_VERSION` (refusing when
it is not the patch after the newest tag, or is already tagged - pass `--version`
for a new minor), and runs `tools/release.sh gate VERSION --commit SHA` under
`setsid -w ... </dev/null`, its output in `tmp/release-gate/VERSION/gate-main.log`.
A receipt for that commit, version and channel that already passed is printed
instead.

Run it from a worktree of main when the main checkout is in use - bash reads a
script as it runs, so switching branches under a running gate is unsafe:
`git worktree add --detach tmp/wt-gate main`, then `tmp/wt-gate/tools/gate-main.sh`.
Receipts, the coverage store and the lock are kept in the MAIN checkout's
`tmp/release-gate/` wherever the gate runs from, so build finds them.

#### The gate on the build machine (SM1545)

`tools/gate-remote.sh X.Y.Z [--commit REF] [--beta|--final|--certified]` takes the
arguments `release.sh gate` takes and runs the same gate on `aidev-ctr-1`
(6 CPUs, its own disk, no other tenant), so ai-dev keeps only the build and the
publish. It does only light work here: it bundles the commit (`git bundle` and `tar`
at nice 19 on CPUs 0,1), pushes the archive, starts `gate-run ARCHIVE SHA VERSION
CHANNEL` on the build machine with `dispatcher-run --async`, waits for it
(`dispatcher-wait`, 300 s at a time, 8 hours at most), reads back the gate's answer
and its log (`build-log`), checks the receipt, and writes
`tmp/release-gate/VERSION/receipt` (with `coverage-last.json` when coverage ran,
`gate-remote.log` and `gate-remote-run.log`) and `tmp/release-gate/suite-passes/KEY.json`
in the main checkout, where `release.sh build` reads them. The dispatcher calls are
`tools/remote-build-lib.sh`'s, shared with `tools/nightly-remote.sh`.

A wait is read from the waiter's own answer (SM1585): `dispatcher-wait` hands on
ctrl-exec's `ced wait`, whose header `Request REQ (script: S) [COMPLETE|PENDING]` and
exit (0 ended, 1 ended with a host failed, 2 still pending) decide; the words in the
run's output never do. A run still pending at the limit is asked to stop. Any other
answer is the waiter failing: the script says so, names its exit and last line, and
stops nothing, as the run's state is then not known.

On the build machine `gate-run` (installed by hps-tenant, not part of this repository)
unpacks the bundle, checks the commit out and runs `tools/release.sh gate VERSION
--commit SHA` there under the build user's own umask. The gate keeps no ai-dev limit
there: `heavy_shared` in `tools/heavy-lock.sh` says "not shared" on that host, so the suite
takes every CPU, with no pin and no two-job cap (nice 19 and the timeout still apply). The
certified cut's coverage stage runs there too, as part of that gate.

On a failure the script's last lines say `FAILED at step N name: why` (1 resolve, 2 bundle,
3 push, 4 start, 5 wait, 6 result or gate, 7 log, 8 check, 9 write) and that nothing was written
for build to read. `--patch` is not offered: a patch gate needs the base release's receipt, which
is on this host; use `gate-main.sh --patch`.

**Which gate runs is the release manager's choice.** `gate-main.sh` stays for when the build
machine is down; `gate-remote.sh` never runs it and `gate-main.sh` never runs `gate-remote.sh`.
A failed push is a failed gate, not a reason for either script to try the other.

**The build checks the receipt; it does not trust it.** Whichever host gated, `release.sh build`
refuses a receipt unless it names the commit (`sha`, a commit that exists here and that build's
main still descends from by release material only), its `tree` (it must be the tree of that
commit), the `version` and the `channel` this build is for, a `result` of `pass`, and the `host` it
was gated on. The refusal names the field that differs. A receipt from before SM1545 names no tree
and is refused: gate again.

#### The build host and its image

The suite, the release gate, per-file coverage, the bench capture and the soak run on the container host
(`aidev-ctr-1`), as the user `lazysite`, with that user's rootless Docker. Nothing of lazysite's is installed
on the host: every tool the build needs is in lazysite's own image, `tools/build-host/Dockerfile`, which runs the
tests as the non-root user `build` (uid 1000). The agent entry is `lazysite-run SCRIPT ARGS`, which runs
`/opt/lazysite/bin/SCRIPT` (the files of `tools/build-host/bin/`).

| script | where the work runs |
|---|---|
| `build-run ARCHIVE REF JOBS [monthly\|soak]` | the suite and the soak in the image (`docker run --rm --user build`, bounded by `--cpus` and `--memory`); the docker smoke (SM1547) on the host, because it builds and starts the product image on the user's daemon |
| `gate-run`, `cover-run`, `bench-capture` | in the image |
| `deb-smoke ARCHIVE REF` | the debs in the image; then a fresh `debian:13` container, `docker run --rm`, root inside |
| `build-log`, `image-build` | on the host |
| `build-ps`, `build-clean` | on the host; they read and remove containers, and run nothing in the image |
| `nightly` | on the host; it starts `build-run` and `cover-run`, which run in the image |

The image is `lazysite-build:current` (`LAZYSITE_BUILD_IMAGE`); the bound is 6 CPUs and 12g
(`LAZYSITE_BUILD_CPUS`, `LAZYSITE_BUILD_MEMORY`); the container's host name, which names a bench baseline,
is `aidev-ctr-1` (`LAZYSITE_BUILD_HOSTNAME`). The scripts print the same lines they always did.

**The nightly.** hps-tenant's timer (`tenant-app-timer`) starts `nightly` once a day as `lazysite`, with no
arguments, bounded at 8 hours. It can also be started by hand with `lazysite-run nightly`. It runs two jobs, one
after the other:

1. `build-run main.tar.gz main 4 soak`: the whole suite, the docker smoke and the soak.
2. `cover-run main.tar.gz main 4 all 10800`: the coverage store kept current, for at most 3 hours.

`main.tar.gz` is a bundle archive of `main` that lazysite pushes to `transfer/in` under that fixed name. The
release gate is not part of the night, since it gates one commit for one version and channel.

A night is skipped, not queued, when:

- `main.tar.gz` is older than 26 hours (its file time): `skip archive is N h old`. The step on ai-dev that refreshes
  the archive has stopped, and a stale archive tests the same commit every night;
- the time is inside the window in `~/work/quiet-hours`: one line `HH:MM-HH:MM` in UTC (a window may pass midnight);
  no file, no window: `skip quiet hours`; a line that is not `HH:MM-HH:MM` is no window, and `nightly.log` says
  `quiet-hours was not understood`;
- another nightly, a gate, a coverage run, a deb smoke, an image build or a bench capture holds its lock; or
- a build container of ours is running.

A skip exits 0. Each job, and each skip, is one line in `~/work/nightly.log`, read with
`build-log nightly FROM LINES`:

```text
2026-12-12T00:30:01Z suite exit=0 secs=5400 run=20261212T003001Z-0123456789ab
2026-12-12T02:00:02Z cover exit=0 secs=900 run=20261212T020002Z-0123456789ab
2026-12-13T00:30:01Z skip cover/cover.lock is held (a run is going)
```

A failed suite does not stop the coverage job. Each job's own output is kept as `~/work/nightly-suite.out` and
`~/work/nightly-cover.out`, and its run is read with `build-log RUN`.

**What a night leaves.** Nothing, unless docker itself fails. The nightly runs `build-clean` before the night (a leftover of an earlier run
would make the busy check skip every night), after each job, and when it is stopped by TERM, INT or HUP; a removal
is a `cleaned: removed ...` line in `nightly.log`. `build-run` and `cover-run` (and the other scripts of this
table) remove their container by name on every way out, since a `timeout` ends the docker client and not always
the container, and on a TERM, INT or HUP. A SIGKILL is the one end they cannot answer: the container of a
killed job stays until the next `build-clean` or nightly removes it, and the lock is free by then, so `gate-run`
refuses to start (exit 4) while a `lazysite-build-gate-*` container of an earlier run is still here; run
`build-clean` first. If `build-run` cannot remove one of its containers at its end (docker failing), it
leaves its lock file in place, not held, so the next `build-clean` removes that container as a leftover.

**See and clean up.** `build-ps` (no arguments, read-only, exit 0) prints one line per lazysite container
(`lazysite-build-*`, `lazysite-deb-*` and the docker smoke's `lzsmoke*`) as `container ID NAME created=... status=...
job=JOB lock=PATH (held|not held|unknown)`; then each lock under `~/work` that is held, with its holder; then `idle`,
or `busy N` (the containers and held locks counted). The locks are read from `/proc/locks`, never probed with
`flock`, so a job that starts as `build-ps` runs is not refused; a lock whose state cannot be read is `unknown`. When
`docker ps` fails it prints `docker could not be read: ...` and ends `unknown (docker could not be read)`, still
exit 0. `build-clean [--dry-run]` removes each container whose job's
lock is not held and prints what it removed; a container whose lock is held, or unknown, is never touched, and
it deletes no lock file (a delete between `build-run` creating its lock and taking it would leave a live run
locking a file nobody can find). A container the daemon already removed (they run with `--rm`) counts as removed.
When docker cannot be read it exits 1 and removes nothing. The locks are
`nightly.lock`, `gate/gate.lock` (gate-run and test-files), `cover/cover.lock`, `deb-smoke.lock`,
`image/image.lock`, `bench/bench.lock` and, one a run, `build-run/ID.lock`. A container named for no script here
is kept while any lock is held. The `chown` container each script starts to hand its files back is named
`lazysite-build-gate-reclaim-ID-PID-N` (and the like for the other jobs), so it maps to its job's lock too. The dispatcher's script list (`scripts.conf`/`machines.conf`) is HPS's; it
needs `build-ps` and `build-clean` beside `build-log` before they can be called through `lazysite-run`.

**Rebuild the image:** push a bundle archive of the branch with `tools/build-host/` to the host's `transfer/in`
and run `image-build ARCHIVE REF`. It builds on that daemon, tags `lazysite-build:SHA12` and `:current`, keeps
the image in the daemon's own store (no registry) and prints `image: lazysite-build:SHA12 IMAGEID` and a
`tool NAME VERSION` line for perl, prove, nginx, apache2, perltidy, perlcritic, pandoc-wrapper, chromium,
shellcheck and strace. The two packages that are not Debian's, `pandoc-wrapper` and `libodoo-oom-perl`, are
read from `transfer/in/debs/`, which is filled from `transfer/in/debs.tar.gz` when that is there (dispatcher-push
delivers only archives; push the two `.deb` files at the top of one). The build refuses, naming them, when
either is missing.

**Add a tool:** add its package to the install list in `tools/build-host/Dockerfile` (say in the header where the
need came from), then run `image-build`. The host is not remade. `t/lint/913` fails when a test skips for a
missing command or module the Dockerfile does not install, unless it is allow-listed there with its reason.

#### The deb smoke (SM1556)

`deb-smoke ARCHIVE REF` builds the packages from the commit and installs them on a machine that has never seen
lazysite. It checks the ref out as `build-run` does, runs `tools/build-deb.sh` in the build image (as `build`, into
`runs/ID/debs`), then starts a fresh `debian:13` container (`LAZYSITE_SMOKE_IMAGE`): `docker run --rm`, root inside,
the default network (apt needs the Debian mirrors), the CPU and memory limits above, and a bound of 1500 s
(`LAZYSITE_SMOKE_SECS`). The debs and `tools/deb-smoke-inside.sh` are mounted read-only and the script runs the steps
in order, each printing `step NAME: ok` or `step NAME: FAIL REASON`, stopping at the first failure:

1. `apt`: `apt-get update`, then `apt-get install -y` of `lazysite-common` and `lazysite-nginx` from the debs, so apt
   pulls what the packages declare. No Perl module is installed by hand: the smoke tests what the packages pull.
2. `site`: steps 1 to 4 of the install guide's nginx path, in its order: a site user, `lazysite provision` as that user
   at `/var/www/smoke.test/public_html` (exit 0, or 4 with its health report), as root `usermod -aG siteuser www-data`
   and `lazysite check --docroot ... --fix` (which must end with no failure), and the registry entry `provision`
   prints. A change to the guide's sequence changes this step with it (SM1570).
3. `vhost`: `lazysite-nginx-vhost add smoke.test --docroot ...`, and the enable step the command prints (the guide's
   step 5; the reload is step 4's start of nginx).
4. `serve`: fcgiwrap and nginx started directly (there is no systemd), waited for within a bound.
5. `fetch`: through nginx on 127.0.0.1 with `Host: smoke.test`, the home page (200, HTML), a static file under the
   docroot's `assets/` (200) and `/search-index` (200, `application/json`, a body that parses as JSON).
6. `remove`: `apt-get remove` of both packages; every file of the site is still there.

The host script prints `run: ID (REF at SHA)`, then `deb smoke: PASS` or `deb smoke: FAIL STEP: REASON` (STEP is one of
the six, or `build` for the debs, or `run` when the container ended without naming a step), then the `log:` line;
the whole output is `runs/ID/deb-smoke.log`, which `build-log` reads. The exit is 0 on PASS, 1 on FAIL, 2 for a usage
or archive error and 4 while another deb smoke holds the lock.

**What it does not prove.** A container has no systemd, so the units are not tested: the pool service
(`lazysite@DOMAIN`), the fcgi vhost that needs it, and what the package's maintainer scripts do with systemd. That is
the short-lived VM's work, later (the owner's ruling of 9 December 2026). The nightly does not run `deb-smoke` yet.

**What the smoke caught (SM1562, SM1570, SM1571).** The first runs found that the packaged vhost tool could not find
its modules, that `lazysite-common` did not recommend the search index's JSON::Escape module and that the guide gave no
root step after `provision`. The packages and the guide now carry all three, and the smoke follows the guide with no
`PERL5LIB` and no package installed by hand; a failure at `site`, `vhost` or `fetch` is the smoke working.

#### The bench baseline is per host

A bench figure is compared only with a baseline captured on the same host, named in the
baseline file (`host`). `dist/config/bench-baseline.json` and
`dist/config/bench-counters-baseline.json` are ai-dev's; another host's file sits beside
them with its host in the name (`bench-baseline.aidev-ctr-1.json`,
`bench-counters-baseline.aidev-ctr-1.json`). `tools/bench.pl --check` and
`tools/bench-surfaces.sh --counters --check` read the file that names the host they run on; on a
host with none they refuse (exit 1), name the files they found and the host each names, and name
the command that captures one. They never compare across hosts and never pass silently. A capture
writes that host's file and leaves another host's alone (`tools/lib/BenchHost.pm`).

The build machine's baseline is captured on a quiet machine with `bench-capture`, from a bundle of
the commit pushed as for `build-run` (the gate fails with the message above until the files are
committed). It refuses while a gate, coverage or build container is running:

```
dispatcher-run --async lazysite aidev-ctr-1 lazysite-run bench-capture main.tar.gz main
```

It prints `dist/config/bench-baseline.aidev-ctr-1.json` and
`dist/config/bench-counters-baseline.aidev-ctr-1.json` between `==== NAME ====` lines; copy
them unchanged to a branch and land it. The first were captured on 14 December 2026. The `work_*` counters in the first file are counts
of the code, so a change that moves one updates both files in its commit.

The gate clones the commit into a stage, **runs the generator there** with a
placeholder subtitle, commits that in the stage only, and runs the compliance
check, the full suite at -j4, the bench, coverage, and the manifest, SBOM and
man-page checks on that tree. So it tests exactly what will ship apart from the
subtitle and FEATURES prose, and any commit on main can pass. The receipt
(`tmp/release-gate/VERSION/receipt`, every log beside it) records the commit, the
counts, the coverage verdict and the generator's digest (`material_tool`).

**Coverage may be reused.** Every passing coverage run is kept in
`tmp/release-gate/coverage-passes/DIGEST.json`, stamped with the commit that
measured it. A later gate whose coverage-inputs digest matches offers coverage.sh
that record and skips the instrumented run; the receipt says `coverage=reused`
and `coverage_from=sha=... version=...`. The release material changes nothing
the digest reads. `LAZYSITE_COVER_FORCE=1` measures anyway. The digest
(`tools/coverage-inputs.pl --list` says why for each test) leaves out a test only
when its code, read with PPI, can start no process, load no file and call no sub
that does.

**A group with no floored file is still measured.** A group none of whose files is floored
(`daemon`, `odoo`, `payments`, `lib`, `data`) is measured like the others, and the report names it
with each of its files' statement and branch numbers, so a floor can be set from a gate run. It
cannot fail the run on a number: only a floored file can. A recorded pass is reused, with the numbers
it recorded; a nothing-gated group with no tests selected is said and not run. If such a group's
instrumented suite does not finish (or `cover` fails), the driver prints `GROUP: NOT MEASURED (suite did not
finish, exit N)`, records no numbers for it, carries on, and names it in the summary; the driver's exit
reflects the floored groups, refusals (5) and kills (6) only. `tools/coverage.sh --group G` run directly on
such a group still exits 3. Measuring these groups adds time to the coverage stage, paid only when a group's digest changes. The
testing agent's run on v0.17.18 (lazysite-dev-1, 4 vCPU, `LAZYSITE_COVER_JOBS=4`, 20 December 2026) took: daemon
23 files 240 s; lib 114 files 1,279 s; payments 99 files 3,834 s; odoo 247 files 17,657 s (4 h 54 min); `data`
was not timed. Those four are about 6 h 24 min together, at 4 jobs; at the 2 jobs ai-dev allows, expect more.
The same run did not finish daemon, lib and odoo under instrumentation (timing-sensitive tests that pass
plainly), which is the case this paragraph's NOT MEASURED line is for.

### Coverage exit codes

`tools/coverage.sh` and the driver `tools/coverage-parts.sh` (`tools/coverage.sh --help` prints the
same table) exit:

| Code | Meaning |
| --- | --- |
| 0 | measured, or every group matched a recorded pass; with `--check`, no floored file is below its floor |
| 1 | a floored file is below its floor (`--check`; `COVERAGE BELOW FLOOR`) |
| 2 | a bad argument |
| 3 | the instrumented suite did not pass, with or without `--check` (the numbers describe a run that did not finish); or the host guard said "not now" (`coverage: SKIPPED (not now)`, a skip) |
| 4 | no groups, a pass that left no record, or the report step failed |
| 5 | refused: the coverage lock (`.coverage.lock`) is held by another run, the driver's run lock is held, `cover_db` is still being written to after its removal, or the heavy-lock file cannot be opened (a held heavy lock is waited for, not refused) |
| 6 | killed (memory or signal) in the report step |

A caller reads a non-zero code as "not measured". `--check` adds only the floor comparison (code 1);
an unfinished suite and a refusal fail with or without it.

### Build

`tools/release.sh build X --notes FILE`. The notes file is a header block ended
by a blank line, then the tag annotation:

    Subtitle: an install says whether the site works
    Features: Provision ends by running the health check (SM933) ...
      continuation lines are indented
    Assisted-by: Claude:claude-opus-5-5[1m]
    Claude-Session: https://claude.ai/code/session_...

    lazysite 0.15.3 (edge)
    ...

Subtitle and Features are required; Assisted-by is required and, with
Claude-Session, becomes the release commit's trailers. Then build:

1. refuses unless a receipt for X passed on main's tip, for this channel, from a
   gate that ran the generator. If main has moved past the receipt it refuses
   unless every commit since touched only the allowlist - exactly the files
   build rewrites and then re-checks, so such a landing changes nothing the gate
   measured;
2. refuses if main is checked out in a worktree with uncommitted changes;
3. makes a worktree of main, runs the generator with the notes, appends the
   GATE-LOG row (naming the gated commit) and copies the gate's coverage record;
4. commits that as ONE release commit on top of main, and refuses unless its
   diff touches only the allowlist;
5. runs the compliance check and the checks that read the material
   (`release-material.pl --lints`) on it - the gate runs the same two, on its stage,
   before the suite;
6. builds the manifest, SBOM, man pages, tarball, the four .debs and the
   claude.ai skill from the release commit;
7. on a stable cut, commits the new `download/` set on top (download/ only;
   lint 113 runs on it);
8. tags the release commit `vX` LOCALLY and moves main to it (fast-forward:
   the worktree on main moves with it). Until this step main and the tags are
   untouched, whatever failed.

The artefacts land in `dist/`. There is no post-release record: the GATE-LOG row
and the coverage record are in the release commit.

**A security release** is built with `--security-critical` (SM1305), on stable:
`tools/release.sh build X --notes FILE --final --security-critical`. Build refuses
the flag without `--final` (or `--certified`): a security release is cut on stable
so the standard deploy reaches every site (SM1314, ruling 45). Build passes it to
`tools/build-manifest.pl`, so the shipped manifest carries
`"security_critical": true` - the declaration without which
`lazysite upgrade --all --force-security` refuses to push the release past each
site's channel and policy (OPERATOR.md, "Security releases"). A build without the
flag carries no such key.

### Publish

`tools/release.sh publish X` - the release manager's only step, and the only one
that touches the network. It pushes main and `vX` together (`git push
--atomic`), and refuses when the tag is not on local main, when origin's main is
not an ancestor of local main (nothing is forced), or when `vX` is already on
origin (a burned version is never reused, SM064).

### Where the gate runs, and why it matters

The gate's Devel::Cover run is the constraint, and not in the way anyone
expects. **Devel::Cover writes one directory per instrumented process.** This
suite drives real CGI subprocesses rather than mocking them, so a gate run
produces hundreds of thousands of small directories. It exhausts a filesystem's
**inodes**, not its bytes.

That is why the staging location is `${LAZYSITE_STAGE_DIR:-${TMPDIR:-/tmp}}` and
overridable with `--stage-dir`, and why the pre-flight check reads `df
--output=iavail` rather than free space. On this host `/tmp` is a 4.8G tmpfs with
a fixed 1,048,576 inodes; a release fills it while reporting 3% of bytes used, so
`df -h` looks healthy right up to the failure. **Build scratch belongs on `/srv`
here** - the root filesystem is small and `/tmp` cannot hold a gate run.

```bash
export LAZYSITE_STAGE_DIR=/srv/tmp
```

On any abort the stage is kept and its path printed, and the NEXT run removes it
at start once the process that made it is gone (SM895 G3), so at most one failed
stage sits there at a time and a live run's stage is never touched.

### Handing off a stack of branches

`bash tools/handoff.sh --stack BASE` hands off every branch from BASE to the
checked-out tip at once: the precheck on each, against the branch below it
(and, with `--full` or `--release`, the whole suite once, on the tip, through
`tools/suite.sh` - SM1061). Each branch is READY only if all
of it passed; the first precheck that fails stops the run, naming the branch.
When only part of a stack lands, rebase what is left onto the new main and run
`--stack main` again on it.

### Pruning the suite by what each file alone covers (SM1549)

The suite grew a file per fix. To find the files that cover nothing no other file covers, the build machine runs each
test file alone under Devel::Cover (children included, the way `tools/coverage.sh` does) and the result is joined with the
test history (SM1548). One whole-suite run is too long to finish (the first took 26 hours at 4 jobs; it reached 823 of about
2,100 files in 10), so the ranking is a store filled a bit at a time (SM1558):

```bash
bash tools/coverage-remote.sh --tier unit [--budget 28800] [--ref BRANCH] [--jobs 4]   # on aidev-ctr-1; stores tmp/coverage-unique/COMMIT12.tsv
perl tools/suite-prune.pl [--days 60]                                                    # the release manager's list; reads only
```

`coverage-remote.sh` bundles the ref, pushes it, starts `cover-run ARCHIVE REF JOBS TIER BUDGET` (a build-machine script
beside `build-run`; hps-tenant installs it) with `dispatcher-run --async`, waits, and keeps the ranking. It never runs the
coverage here: when the machine cannot be reached it says so and stops. The tier is `unit`, `tools`, `integration`, `journey`
or `smoke` (the `t/` subdirectory), or `--all`; there is no default. `t/lint` is never measured: it covers no product code,
so there is nothing for the ranking to read, and it is judged by the test history. The budget is seconds (default 28800).

**The store.** `tools/coverage-per-file.sh` (on the machine) runs each test file of the tier alone, N at a time, and puts the
file's set in the store as soon as that file ends (`cover-run` keeps it at `~/work/cover/store`, between runs; the script's
default is `tmp/coverage-per-file`): `sets/<file, / as __>.tsv`, one row per covered item (`tools/coverage-extract.pl`:
`kind source item`, kind line or branch), and beside it `sets/<file>.stamp`, the key: the sha256 of the test file, of each
source file the set touches, the criteria, the result and the seconds. Both are written atomically (`tools/lib/CoverStore.pm`,
`tools/coverage-store.pl`; a stamp is renamed into place last), so a half-written set is never read as whole, and a run that is
killed loses only the file in flight.

**The budget.** Before it starts each file the run checks that its budget has room, and stops cleanly when it has none; a file
already started finishes, within its own limit (`LAZYSITE_TEST_FILE_LIMIT`, 3600 s under Devel::Cover). The last line says
how many files it measured, how many were already current and how many are still to do.

**Increments.** A file is *current* when its test file, every source in its last set and its criteria hash as they did when it
was measured. Current files are skipped; the rest are measured never-measured first, then changed, the cheapest known first
(the seconds in the old key; unknown last). Once a tier is full a run measures only what changed, so unit can be kept current
nightly and tools and integration weekly, each with its own budget. A test whose own result is `fail` or `timeout` is stored and
is current like any other; edit it, or its sources, and it is measured again. Its output under coverage is kept in the
store's `logs/`; on the build machine, read it with `build-log cover:t/tools/FILE.t FROM LINES`.

**Less instrumentation.** Only the statement, branch and condition criteria are collected (`-coverage`: Devel::Cover sees a
branch arm only while condition is on, which a run with statement and branch alone shows: the sets then hold no branch item;
subroutine, pod and time are off), and the product code (`lib/`, `extensions/`, `lazysite-processor/`, `tools/`, `skills/`,
`scripts/`, `installers/` and the root scripts) is selected with `+select`, every other file being ignored by a catch-all
`+ignore,.` after it (Devel::Cover has no select-only mode). `-dir` is the checkout, so a CGI child started elsewhere names
its files the same way.

**The ranking.** `perl tools/coverage-unique.pl --siblings STORE` ranks the current sets only (a stale set, or one with no
whole key, is never used): `file lines branches unique_lines unique_branches result secs covered_by`, where unique means no
other ranked file's set holds the item. Its first line is a header, `# coverage store: N of M test files measured and
current, S stale, U not yet measured (unit: ...; tools: ...)`; `suite-prune.pl` skips it. `--dir t/unit/manager` ranks one
directory (unique among its files) and says whether it is complete: this filing's candidates are same-directory siblings, so a
directory's ranking is for use once the header says `complete: yes`. `coverage-per-file.sh` refuses on a shared host
(`heavy_shared`).

`suite-prune.pl` prints four sections. **Candidates** have no unique line or branch, no failure in 60 days and are no timing, load,
concurrency or integration file, each with `merge` (a file in the same directory covers every item of it), `monthly` (it costs
10 s or more, or its time is unknown) or `delete`, and why. **Kept on risk** are the same files by path or name (`t/integration/`,
bench, load, concurr, race, lock, timing, timeout, parallel): never proposed for deletion, because a test with no unique line can
still guard an ordering or a concurrency path. **Lints** are all of `t/lint/`, with seconds and last failure, for the judgement
"does the fact still matter". **No history** are files with no row in the test history. Removals go to the release manager first
and land in batches by area, each with a build-machine full suite.

The monthly tier is `t/tiers/monthly.list` (one test file a line; empty today; a move into it needs the release manager's approval).
Every runner gives prove `tools/test-file-limit.sh` (`HEAVY_PROVE_EXEC`), and that wrapper reports a listed file as skipped, so the
suite never runs it; `LAZYSITE_TIER=monthly` runs only the list and `LAZYSITE_TIER=all` everything. The build machine runs the tier with
`bash tools/integration-suite-remote.sh --tier monthly ...` (`build-run`'s optional fourth word `monthly`).

### The docker smoke (SM1547)

`bash tools/docker-smoke.sh` proves the docker image serves a site as shipped: it builds the image from the tree, starts it with
the shipped `installers/docker/compose.yaml` (read-only root, four capabilities) and one site, fetches a page and a static file from
inside the container (curl against nginx, with the site's `Host`), checks each is 200 with the expected body, and removes the
container, its volume and the image. The last line is `docker smoke: PASS` or `docker smoke: FAIL <why>` and the exit code is 0 or 1.
It uses `$DOCKER_HOST` (the build machine's rootless Docker is `unix:///run/user/2002/docker.sock`), and it refuses on a shared host
(`heavy_shared`, so never on ai-dev) before it calls docker; a machine without docker is a FAIL. `build-run` (a build-machine script
beside the others, not in the repository) runs it after prove, when the checkout has it, docker is there and the tier is not
`monthly`, with a 1800 s limit; its output goes into the suite log and its last line is printed after the `prove exit` line. The
prove exit stays `build-run`'s own exit code. `t/tools/936` runs the script against a stand-in `docker` on PATH, so no test starts docker.

### The load and soak tier (SM1555)

The four product faults the suite caught by chance were timing or concurrency faults found under load. The soak looks for
that class on purpose: `tools/soak.sh` builds a real install in a temporary directory (the pool launcher with the front door
on, nginx in front of it with the shipped one-rule vhost, and the site `tools/lib/InstallRig.pm` builds, which the bench uses
too) and, for `--seconds` (default 1200), sends it `--concurrency` (default 8) clients' requests over the page, static, API,
form and WebDAV surfaces. At seeded-random intervals (`--seed`) it sends TERM to a pool worker, stops and starts the pool, and
sends a request that times out; each disruption opens a window (kind, start, end), logged on stderr as `window KIND start=+Ns end=+Ns`.

```bash
tools/soak.sh [--seconds N] [--concurrency N] [--seed N] [--log FILE]   # the build machine only
tools/soak.sh --dry-run [--seconds N]                                    # the one mode ai-dev may run
```

It runs nightly on the build machine, after the suite, and never on ai-dev: on a shared host (`heavy_shared`) a real soak is
refused, exit 2, naming why. `--dry-run` forces concurrency 1 and at most 10 seconds, with a pause between requests; it proves the
driver, and t/tools/938 is that run.

The last lines read:

```
soak: PASS requests=N wrong=N lost=N leaked=N 5xx_outside=N seconds=S
soak/soak .. ok   1200000 ms
```

`wrong` is an answer whose status or body marker is not the URL's; `lost` a request with no answer; `5xx_outside` a 5xx that
did not overlap a window the soak caused (a second of grace after it); `leaked` a process of the install left at the end (its
process group, or any process whose command line is in its directory) plus a worker above the pool's memory limit
(`tools/pool-limits.defaults`). After a FAIL line come the first 5 failures in full (kind, request, status, start of the body).
Exit 0 PASS, 1 FAIL, 2 a refusal or a set-up failure (the run never began; the message says what). The `soak/soak` line is the one
`tools/test-history.pl record-log` reads: the soak is one row in the history, named `soak/soak`, with its result and seconds.

### Strict dependency check

`release.sh` runs `tools/manifest-to-sbom.pl --strict`. This:

1. Walks every file in `release-manifest.json` with `.pl` or `.pm`
   extension.
2. Parses every `use` and `require` statement.
3. Skips Perl pragmas (`strict`, `warnings`, `feature`, etc).
4. Fails the release if any module name is not listed in
   `dist/config/sbom-deps.json`.

Consequence: you cannot add a `use Some::Module` to shipped code
without also adding an entry for it to `sbom-deps.json`. This
prevents SBOM drift - the metadata stays in sync with what the
code actually imports.

### Adding a new dependency

1. Add the `use`/`require` in the code.
2. Open `dist/config/sbom-deps.json`.
3. Add an entry under `modules`:

   ```json
   "Some::Module": {
     "core": false,
     "license": "Artistic-1.0-Perl",
     "debian_pkg": "libsome-module-perl",
     "rhel_pkg": "perl-Some-Module",
     "alpine_pkg": "perl-some-module",
     "used_by": "what lazysite feature pulls this in"
   }
   ```

4. Run `tools/manifest-to-sbom.pl --strict` (or let the next
   `tools/release.sh` catch any omission) to confirm it passes.

If `license` is genuinely uncertain, use `"UNKNOWN"` and flag in
your commit message. Do not guess.

### Files involved

| File | Role |
|---|---|
| `VERSION` | Committed value, informational only under SM063. Release version lives in the tag name. |
| `NEXT_VERSION` | Vestigial under SM063. No longer consumed by the flow; still in the tree for historical reasons. |
| `release-manifest.json` | File catalogue with SHA-256 and install targets. Committed; checked by `--strict`. |
| `sbom.json` | CycloneDX SBOM covering source + direct deps. Committed; checked by `--strict`. |
| `tools/build-manifest.pl` | Manifest generator. |
| `tools/manifest-to-sbom.pl` | SBOM generator + strict dep check. |
| `tools/commit.sh` | In-place working tree → main push. SM063; in-place since SM070. |
| `tools/release.sh` | Test + tag + tarball. SM063. |
| `dist/config/classification.json` | Rules mapping repo paths to install targets and buckets. |
| `dist/config/sbom-deps.json` | Curated metadata (license, distro packages, used_by) for every module the code imports. |
| `dist/` | Release artefacts (tarball, .sha256). Root is gitignored; tarballs force-added. `dist/config/` is tracked. |

### Verifying an installed manifest

Once D021c lands, the installer writes the manifest under the
install root. Until then, you can verify a staged tarball:

```
tar xzf dist/lazysite-0.1.0.tar.gz -C /tmp
/tmp/lazysite-0.1.0/tools/build-manifest.pl \
    --staged /tmp/lazysite-0.1.0 \
    --out    /tmp/lazysite-0.1.0/release-manifest.json \
    --check
```

`--check` reads the existing manifest and verifies every listed file
exists with matching size and SHA-256. Exit 0 clean, non-zero with
a diff summary on mismatch.

### Manifest classification buckets

Each shipped file falls into one of three buckets:

- **code** - overwritten on every upgrade. Scripts, system theme,
  manager UI pages, vendored assets.
- **seed** - installed on a fresh install. On upgrade, the installer
  (D021c) overwrites only if the on-disk SHA matches the
  last-installed manifest entry, i.e. the operator has not edited
  the file. Landing pages, user docs, `.example` templates, feed
  templates.
- **runtime** - directories created by the installer at install time
  and never touched again. Per-install credentials, cache, logs,
  edit locks.

Rules and overrides are defined in
`dist/config/classification.json`. Adding a shipped file means
either matching an existing rule or adding a rule/override.

## Installer (install.pl)

`install.pl` at repo root is the real installer, and it is
not the operator's command: `tools/lazysite-cli.pl` drives it
through the `provision`, `upgrade` and `reinstall` verbs
(SM892 D3). `install.sh` is a signpost to those verbs and
installs nothing - the Hestia scripts, which need the
implementation rather than the verb, call `install.pl`
directly with an explicit `--mode`.

The Perl script reads `release-manifest.json` at the tarball
root and tracks installed state at
`{docroot}/lazysite/.install-state.json`.

### Three modes, DECLARED not inferred

The mode comes from `--mode provision|upgrade|reinstall`,
which is required. It used to be read off the disk - no state
file meant fresh, a version difference meant upgrade, the
same version meant reinstall - and `declared_mode()` now
checks the declaration against that same state and refuses a
mismatch instead of silently doing the other thing. SM892:
an operator ran the documented command on a live site and was
told "Next steps: 1. Create the first account", because the
installer had decided it was doing a reinstall and nothing
had asked what they meant.

- **provision** (`fresh` internally): expects no state file.
  Walk the manifest, install everything, write state. No
  backup (nothing to back up). REFUSED if a site is already
  installed there.
- **upgrade**: expects a state file at a different version.
  Compare manifest against state per-file: overwrite code
  always, preserve operator-edited seed, remove unedited
  orphans, leave edited orphans with a warning. Back up
  everything tracked in state before any changes. REFUSED
  with nothing installed; already current is a no-op.
- **reinstall**: expects a state file at the SAME version.
  Same logic as upgrade; re-lays this version's files over a
  site whose engine was edited or lost. REFUSED when the
  versions differ.

## The tidy gate is changed-code-only, deliberately

`t/lint/06-tidy.t` runs `tools/tidy-check.pl`, which flags only lines a change
touched since the last release tag - not the whole tree. The existing tree keeps
its hand-formatting.

Written down here because it is surprising: running `perltidy` across the
repository produces a long list of files that are **not** defects and that the
project has decided against reformatting. A reviewer who does that and files the
result has measured a standard this project does not hold. New files should be
tidied wholesale; existing ones only where you touched them.

### Backup format

Pre-upgrade tarball at
`{docroot}/lazysite/backups/lazysite-backup-{YYYYMMDD-HHMMSS}-pre-{new-version}.tar.gz`.
Contains every file listed in the pre-upgrade
`.install-state.json` plus the state file itself. `tar`
shells out; backup paths are absolute (captured via
`--absolute-names`). Extract uses relative mode (no
`--absolute-names`) into a temp dir, and `install.pl`
iterates the state file's keys to copy each file to its
real destination.

Retention: `backup_retention` in `lazysite.conf`, default 3, set on the Site config page ("Backups to keep"); one reader for every kind of backup - manual, pre-restore, theme and layout snapshots (SM753); 0 keeps all.
0 keeps all; negative is an error.

### Imperative post-steps

A few steps can't be captured declaratively in the manifest:

- `cgi-bin` symlinks for `form-handler.pl` and
  `payment-demo.pl` (Apache routes `/cgi-bin/<name>.pl` at
  the extension files under `../extensions/`).
- Duplicating the manager CSS to a web-accessible path.
- Seeding `auth/users`, `auth/groups`, `nav.conf`, and
  `lazysite.conf` from their `.example` copies on fresh
  install.
- SGID on `{docroot}/lazysite/` so files created there
  inherit the group.

These stay as named subs inside `install.pl` rather than
growing the manifest schema. The manager CSS duplicate and
the `cgi-bin` symlinks are deliberately NOT tracked in
`.install-state.json` - they are derived from manifest-tracked
sources and rebuilt on every run, so tracking them would
cause a false "in stored but not in manifest" match on the
next upgrade.

### Restore

`install.pl --restore` takes the system back to a backed-up
state - reached by an operator as
`lazysite backups --docroot D --restore`. Without
`--backup PATH`, it picks the most recent backup. Restore:

- Extracts the backup to a temp dir.
- Reads the backup's `.install-state.json`.
- For each file listed there, copies the backup content to
  the real destination, replacing whatever is there.
- Writes the backup's state file as the current state.
- Clears `{docroot}/lazysite/cache/` (rendered HTML may
  reference state that no longer matches).
- Leaves runtime state (auth users, logs, edit locks) alone.

No cascading-backup on restore: if you're restoring, you've
already decided.

### --dry-run

Prints the plan without touching the filesystem. Useful
before an upgrade to see which files will be preserved,
overwritten, or removed.
