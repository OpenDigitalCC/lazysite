# Migration: from today's engine to core plus modules

Status: **PROPOSED**, spec draft 4. Depends on the owner decisions in `../00-viability.md`
section 7. Sources: the assessments 01 (architecture), 02 (extensions), 03
(runtime and performance), 04 (module-system patterns), 05 (features, surfaces and the test estate).

## 1. Shape of the migration

1. **Strangler in the same repository.** The new core grows beside the old
   engine under `lib/Lazysite/Core/` and `modules/`; the old code shrinks
   phase by phase. There is no branch that lives longer than one phase and no
   second repository.
2. **Every phase ships.** Each phase ends in a releasable `.deb` through the
   normal release workflow, with the full current test suite green and the
   bench counters within the margins in
   `dist/config/bench-counters-baseline.json`. A phase that cannot meet that is
   not finished.
3. **Behaviour first, deletion last.** A feature moves in three steps: its
   manifest is written over the old code (adopted), its code moves into the
   module (moved), the old code and its marked copies and holding lints are
   deleted (deleted). A phase may end with features adopted but not moved.
4. **The frozen surfaces do not move.** URLs, script file names, action names,
   MCP tool names, config keys, storage paths, front-matter keys, the audit log
   format and the access-log fields of ADR 0008 stay as they are; where a module
   takes over a name it claims it through `legacy_names` (MODULE-SPEC 3.1).
   Sites need no edit at any phase.
5. **One kernel, one dispatcher.** From phase 2 there is exactly one registry
   and one dispatcher. Old code that needs a point calls the dispatcher through
   a seam (3.4); it never keeps its own list.

## 2. The parity net

The current suite is the safety net, classified once in phase 0 (05, test-estate section, lines 380-430).

| Layer | Today | Role in the migration |
|---|---|---|
| Journey tests (`t/journey/`) | 6 | Must pass unchanged at every phase |
| Smoke tests | 2 | Must pass unchanged at every phase, both adapters |
| Spawning integration tests | about 251 of 290 files (05) | Black-box: must pass unchanged; the main parity evidence |
| Unit and tools files that spawn a process | the rest of about 1,600 of 2,123 files that spawn one (05, heuristic) | As integration |
| White-box tests | about 830 of 2,123 files `use` `Lazysite::*` directly (05) | Classified in phase 0 (D18): rewritten against the module or core API as the code moves, or deleted with it |
| Lints | 234 files in `t/lint` (02 §6) | Classified in phase 0: requirement (becomes a conformance check or a core test), holding lint (deleted with the copy it holds), or style (kept) |
| Bench counters | `tools/bench-surfaces.sh`, baseline file | Gate every phase: execs, failed stats and modules exact; CPU within +40% or 5 ms |

Added by this migration:

- **The parity runner** (phase 2): runs one recorded request corpus against the
  old path and the new path in the same build (a config switch selects the
  path per surface in test mode only) and compares status, headers less
  `Date` and per-request ids, body, audit rows and access-log records. Each
  moved feature adds its requests to the corpus before its code moves.
- **Module conformance**: from phase 1 the static checks (C-01 to C-07, C-20,
  C-28) run on every manifest, adopted ones included; the checks that need the
  kernel and the kit (C-08 to C-19, C-21 to C-27, C-29 to C-34) run from phase 2
  for adopted modules and gate each module from the phase its code moves.

## 3. Mechanisms used across phases

### 3.1 Generated manifests

Phase 1 writes a `module.json` for every current extension (02 §3) and for
every system module in `MODULE-MAP.md`, generated where the descriptor or the
`%ACTION` table already holds the data, hand-completed otherwise. Generated
manifests are checked in and reviewed; from then on the manifest is the source
and the descriptor is generated from it (the reverse of today).

### 3.2 Adopted modules

An adopted module has a full manifest whose handlers are thin wrappers calling
the current code (`Lazysite::Manager::*`, `Lazysite::Remap`, ...). This is how
the registry can know every action, route and capability before any code moves,
and why a module may depend on another whose code moves in a later wave
(MODULE-MAP 1 point 6). Adopted handlers are exempt from the lint rules F-04,
F-05 and F-08 only, with the exemption recorded in the registry and listed by
`lazysite module lint --adopted`; the exemption ends when the module is moved.

### 3.3 The compatibility index

Until phase 9 the registry builder also writes `extensions.index.json` in its
current format, so code that still reads it (01 §4: Extensions.pm, the
installer, the manager page) keeps working. Each reader is moved to the
registry as its phase reaches it; the file is removed in phase 9.

### 3.4 Seams

A seam is a one-line call from old code into the dispatcher at the place where
the old code hard-codes a feature today. The seams are, in order of phase:

| Seam | Where | Replaces |
|---|---|---|
| `request.unmatched` | processor, before the 404 (`lazysite-processor.pl:2049-2052`) | the alias and remap calls |
| address deny-set check (core data) | auth wrapper, front door, MCP script, dev server | four calls into the bad-URL blocker's block check |
| `request.done` | the same four places, after the response | the bad-URL blocker's counting |
| `request.gate` | the five maintenance call sites (01 §6.1) | the maintenance checks |
| `page.gate` | `gates.pm` | the x402 branch |
| `content.changed` | each door's post-write calls | per-door calls to aliases, briefs, history, registries |
| `api.action` | the manager API's `if/elsif` chain, top | unknown actions fall to the registry |
| `request.route` | front door | per-script dispatch for moved routes |

A seam is added in the phase where its first module moves and is deleted when
the old code around it is deleted.

## 4. Phases

Durations are not estimated here: 00-viability section 5 gives the cost basis.

### Phase 0: measure and decide

Work:

1. Owner rulings on the decisions in 00-viability section 7.
2. Measurements from 03's phase-0 list: per-surface CPU and RSS on the pool and
   CGI adapters with today's 20 extensions, the dispatch cost of an empty hook
   point, the cost of loading `Cpanel::JSON::XS` versus `JSON::PP` at the
   registry's size, the content.changed cost of a history commit (U-3 in
   MODULE-MAP), and calibration of the proposed budget values
   (MODULE-SPEC 6.2) against them; the core dispatch cost (MODULE-SPEC P-13);
   the cost of the runtime counters, the `ualarm` deadline and the
   `CORE::GLOBAL` tripwire per call (MODULE-SPEC 11.3, 17.2); the `$ctx->rate`
   cost per `hit`; the clock reads of RE-1 on the pool host (study host: 0.13
   us monotonic, 2.1 us thread CPU, `tmp/v3-clock.pl`; measured on the bench
   VM: 0.98 us and 0.80 us, `phase0/MEASUREMENTS.md` item 6); the breaker slot file
   under CGI; the deny-set `stat` at 100,000 files; the cache hit with every
   mechanism enabled against its ceiling (CORE 5.15); the `page.output`
   differential check; the load-time optree re-walk (MODULE-SPEC 17.1); the
   tripwire's stack walk (MODULE-SPEC 17.2).
3. Test classification (2 above): every test file tagged journey, smoke,
   black-box, white-box or lint class.
4. A corpus for the parity runner from the integration tests' requests.
5. Isolation spike (D29, D37, D38), on a lab host with root, never on the
   shared development host: the units of CORE 5.8.2 for two modules of one
   site, written by the sync step (with its privilege-dropped reader), one
   with `PrivateNetwork`, one with `IPAddressAllow` and a `work` area running
   `git` through its profile and credential channel. The C-32 cases from a
   call child: read `lazysite/auth/.secret`, `lazysite.conf`, the other
   module's area, `/proc/<pid>/mem` and `environ` of the other worker and of
   the pool; `kill` and `ptrace` of them; a connection outside the allowlist;
   a connection to the worker socket from another uid and from the other
   worker; a `svc` frame with another call's token; a call child that forks,
   calls `accept` and changes process group (V3-C1). Also: the crossing per
   call and per `svc` on an idle host against the ceiling (proposed 6 ms;
   13 ms p95 per crossing on lab hardware, with the pre-forked variant used,
   ruled by the owner on 23 December 2026, CORE 5.8.4), and the pre-forked
   variant with `Socket::MsgHdr` (CORE 5.8.4; the spike passed the C-32 cases
   with `syscall(sendmsg/recvmsg)`, `phase0/SPIKE-ISOLATION.md` section 6 item 8);
   socket activation and idle exit; whether core can read the unit's cgroup
   `cpu.stat`; the kill-at-deadline path with a concurrent call; whether the
   vhost templates refuse `/lazysite/` before serving a file (CORE 5.15); the
   same on one Hestia host (MODULE-MAP U-14). Result: CORE 5.8.3 confirmed or
   corrected.
6. Lint spike: the `B` optree walk of MODULE-SPEC 17.1 run over today's
   `extensions/` and `lib/Lazysite/Remap.pm`, to measure false positives.

Exit: rulings recorded in the decision register; the budget table and the
runtime-enforcement defaults updated from measurement; the isolation and lint
spikes reported; the classification file committed; no runtime change.

Outcome (reported in `../PHASE-0-REPORT.md`; the spec edit pass of 24 December
2026 carried it into the spec). Rulings of the owner of 23 December 2026: the
crossing ceiling is 13 ms p95 per crossing on lab hardware with the pre-forked
form used, and the design goes ahead unchanged (N1); the history commit is a
job (N3, D20); the 1.2 times pooled-hit ratio stays against the engine after
SM1622, with an absolute figure added in phase 2 (N4); core's per-page work gets
a per-KB figure after the real check exists, in phase 5 (N5); the wall clock and
the CPU clock are both sampled on one call in 16 for `hot` and `post` (N6). Not
decided: the work-area form of CORE 5.8.2, until the cause of the
`StateDirectory=` failure is found (N2). Run after the first report (item 5):
the vhost template check on Apache and nginx (no canary served in 8,986
requests, `phase0/VHOST-CHECK.md`) and the isolation spike on a Hestia host
(second run 123 of 123, after a harness change for Hestia's `/proc` mount;
`phase0/HESTIA-U14.md`). Not run: the Hestia vhost templates.

### Phase 1: contract and tooling

Work:

1. `module-manifest.schema.json` with the in-tree validator
   `Lazysite::Core::Schema`, the registry builder, the lint (optree walk and
   source scan), `lazysite module validate|lint|new|digest|review`, and the
   static half of `Lazysite::Module::Test` (C-01 to C-07, C-20, C-28).
2. Generated manifests for every module in `MODULE-MAP.md` (adopted).
3. The registry builder writes the two registry shards and the compatibility
   index; the old engine still reads only the compatibility index.
4. The policy file `policy/modules.json` with the MODULE-MAP 7 entries, the
   exec profiles and the frozen-names list with owners.
5. The CI gate job (MODULE-SPEC 14.3) with an empty `module-baselines/`.

Exit: every manifest validates and passes the static conformance checks in
adopted mode; the
compatibility index written by the builder is byte-identical to the one the
current code writes for the same site set (tested on the starter site and the
test fixtures); bench unchanged.

Deleted: nothing.

### Phase 2: kernel beside the old engine

Work:

1. `Lazysite::Core` with the context object (read-only contexts, observed
   effects), the dispatcher (security slots, deadlines, counters and breakers),
   the hot path module with gate flags and the address deny-set, the decision
   file, refusal kinds and the generated capability and config tables (CORE 5);
   the first hot-path measurement sets the absolute pooled-hit ceiling that
   goes beside the 1.2 times ratio (CORE 5.15, N4).
2. The core services the modules of phases 3 and 4 need: storage (CORE 5.9),
   content (5.10), secrets, the HTTP and socket broker (`$ctx->http`,
   `$ctx->net`), `$ctx->rate` and `$ctx->gates`, `request.done` dispatch, the
   lifecycle verbs and the migration runner with `imports` and `$ctx->legacy`.
3. The root sync step `lazysite-modworkers --sync` with its path unit, the
   generated worker units, the worker parent and the IPC contract (CORE 5.8),
   with the kit's simulated worker; the installer installs module code in
   versioned write-once directories with the release manifest (CORE 5.8.5).
   No module account is created (`DynamicUser`), except that the form of a
   `work` area is open (CORE 5.8.2, N2: a static uid may be needed for it); the
   `TasksMax=` formula needs a term from the exec profile, and the phase which
   sets it is not yet stated (CORE 5.8.2).
4. The dynamic half of `Lazysite::Module::Test` and the bench scenarios it
   generates; baselines for adopted modules recorded by the gate job.
5. The CGI and FastCGI adapters calling the kernel for the routes it owns; at
   this phase it owns none in production.
6. The parity runner, run in CI on every change.
7. Generated capability and config-key allowlists replace the hand-kept ones,
   with the hand-kept ones kept as a test fixture that must equal the generated
   ones (01 clumsy 3, 5).

Exit: parity runner green on the corpus with the kernel serving it in test
mode; hand-kept allowlists equal the generated ones; a test module runs in a
real worker on the CI host with C-32 green; bench unchanged in production mode.

Deleted: the hand-kept capability and config-key lists (replaced by
generated ones, same content).

### Phase 3: pilot modules (wave W1)

Modules: `remap`, `aliases`, `bad-url-blocker`, `maintenance`, `briefs`,
`link-audit`, `x402`, `payment-demo`.

Work: seams `request.unmatched`, the address deny-set check, `request.done`,
`request.gate`, `page.gate`, `content.changed`; code moved; the bad-URL
blocker's import of `bad_url_block: disabled` as its switch and its migration
of current blocks from `cache/bad-url-blocked.json` into the deny-set (the old
files stay until phase 9); the alias map copied into `aliases/`; maintenance's
switch becomes a gate flag.

Exit: parity green; every W1 module conformant without the adopted exemption;
bench within margins with the hot-path module and the decision file in place;
the pool's per-request cost for a site with no W1 module enabled unchanged
(execs and modules exact).

Deleted: `lib/Lazysite/Remap.pm`, `Manager/Remap.pm`, the processor's
`_remap_parse` and lint 129; the processor's alias copy and its holding lint;
the bad-URL calls in four scripts; the five maintenance checks;
`Capabilities.pm:417-439` (manage_briefs); the bad-URL blocker's special cases
in `starter/manager/extension-config.md:299-313` and
`Manager/Extensions.pm:1114`.

### Phase 4: extension endpoints become routes (wave W2)

Modules: `oidc`, `payments`, `data`, `pandoc`.

Work: the route table in the registry; the front door dispatches moved routes;
`lazysite-oidc.pl`, `lazysite-pay.pl`, `lazysite-data.pl` become one-line shims
calling the kernel with their `legacy_script` name; the payments hand-off job
moves out of `Scheduler.pm:159` into `scheduler.job`; payments reaches Odoo
through `$ctx->service('odoo')` (on the adopted `odoo` module). `pandoc` is
the first isolated module: it runs in a module worker from this phase
(MODULE-MAP 1 point 7) and is refused where the host has no isolation.
`oidc` and `payments` are in-process (D37).

Exit: parity green on the three scripts; `webserver-wiring.md` unchanged; vhost
generators produce identical output; bench within margins on each script's
surface; C-32 green for `pandoc`.

Deleted: the scripts' bodies (shims remain until phase 9); the per-script
config parsing they carried.

### Phase 5: doors and the action registry (wave W3)

Split in two because it carries the largest single deletion.

5a. Every action is served from the registry by the control-API door; the
`if/elsif` chain's branches become adopted handlers wrapping `Manager::*`. The
MCP door (`door-mcp`) consumes `api.action` twins and `mcp.tool`; its own
capability gate block goes.

5b. The `Manager::*` implementations move into their modules (`accounts`,
`files`, `themes`, `nav`, `backups`, `domains`, `access`, `address-profiles`,
`connectors`, `validate`, `audit-trail`, `modules-admin`, `manager`).

Exit: parity green; every one of the 206 actions (05) and 108 MCP tools reached
through the registry; the audit row for every mutating action written by core,
compared row for row by the parity runner; manager p99 within the 2 s SLO
(phase 0 measured p95 only: manager-api pooled wall 951.7 ms; p99 was not
measured, MODULE-SPEC 6.2). The per-KB figure for core's per-page work (the
`page.output` differential check and the sanitiser, MODULE-SPEC P-13) is set
here, once the real check exists (N5).

Deleted: the 235-branch `if/elsif` chain; `Declared`; the MCP gate block; the
hand-kept `%ACTION` table (generated from manifests from 5a); lints 22, 57
and 58, which held those lists equal (classification from phase 0 confirms
each). Lint 218 (a host-addressed action asks the one domain rule) is a
requirement: it becomes a registry rule on actions declaring `scoped`.

### Phase 6: forms, mail, notifications, history, statistics (wave W4)

Modules: `forms`, `forms-verify`, `forms-upload`, `handlers`, `mail`,
`mail-smtp`, `notify`, `notify-xmpp`, `notify-webpush`, `history`, `git-sync`,
`stats`.

Work: the module-defined points `handlers.type`, `mail.transport`,
`notify.channel`; core's visitor tokens replace the forms timing token
(today's tokens stop verifying at the switch; a token lives at most two
hours); `forms/smtp.conf` moves to `mail-smtp/` with a `pre` migration and
value maps (MODULE-SPEC 12.4); the stats rollup job leaves `Daemon/Jobs.pm`; the stats installer
lines become the module's lifecycle; the history commit is a job (D20, ruled
23 December 2026; U-3), keeping the contract of
`t/unit/lib/18-git-guarantee.t` (one commit per write operation, a failed
commit reported in the same state by every surface), and how a queued job keeps
it is phase 6 work;
history's repository moves from `lazysite/git/` to its `work` area with a
`pre` copy, and its bundle job feeds backups (MODULE-SPEC ST-9); `git-sync`
takes its own mirror (D41); legacy `extension-action` calls (`script`,
`action_id`) are mapped by core to `<module id>-<action_id>` through the
module's `legacy_key` until phase 9.

Exit: parity green; a form submission, a notification through each channel and
a history restore exercised by journey tests on both adapters; outbox and
ledger files unchanged in format.

Deleted: the XMPP code in `Notify.pm`; the hand-kept handler-type list; the
stats lines in the installer.

### Phase 7: identity surfaces and WebDAV (wave W5)

Modules: `auth-web`, `auth-totp`, `auth-passkey`, `oauth`, `door-dav`.

Work: sessions, credentials, tokens and the login rate limiter consolidated in
the kernel (CORE 5.4); the auth script becomes a shim; OAuth and DAV routes.
This phase is a significant change under the security register: it gets its
own threat review and entry before release.

Exit: parity green; the auth journey tests and the security test corpus green
on both adapters; the login rate limiter shown to be on with every module off;
the security register entry recorded.

Deleted: the auth script's body; the identity code in the scripts it replaced.

### Phase 8: the render path and Odoo (wave W6)

Modules: `render`, `include`, `oembed`, `components`, `registries`,
`languages`, `app-offline`, `odoo`.

Work: the processor's render path becomes the `render` module over the kernel
and the hot path (`Lazysite::Core::Hot`); the page cache moves to
`lazysite/cache/pages/` and the old `foo.html` cache files are deleted (CORE
5.15); the module-free render path rule is replaced by the hot-path budget
(D2); the Odoo special cases leave the 13 core files (lint 321).

Exit: parity green on the full corpus; bench: pooled cache hit and warm miss
within margins, `page/cgi` modules count no higher than today; the marked copies
gone with their lints.

Deleted: the processor's marked copies and lints 37, 42, 129 (if not already),
215, 263 and 267; the processor parts as their code moves; the Odoo branches
in core.

### Phase 9: parity and deletion

Work: remove the compatibility index and its readers, `--describe` and the
legacy descriptors, the seams, the adopted-mode exemption; verify the ADR 0008
surfaces one by one; the script shims stay (they are frozen file names) but
hold only the kernel call.

Exit: no file under `lib/Lazysite/` outside `Core/` and the adapters except the
modules' code; core size within CORE 3's target; every manifest conformant
without exemptions; full suite and bench green; the CRA technical documentation
restamped for the new architecture (D19), well before CE marking is due on
11 December 2027.

Deleted: `extensions.index.json` and its writer and readers; `--describe`; the
legacy descriptor code in `extensions/*.pl`; the seams.

## 5. Coexistence rules

- **Old and new never both answer.** For each point, either the seam calls the
  dispatcher or the old code runs; the switch is per feature and is the code
  move itself, not a runtime flag in production.
- **Test-mode switch only.** The parity runner's old/new selection exists only
  when the test harness sets it; production code paths have no such switch.
- **A module disabled is off everywhere.** From phase 3 the registry is the
  only answer to "is this on"; the old engine reads it through the
  compatibility index.
- **Rollback is the previous `.deb`.** Every phase's data moves copy into new
  paths in the stage step and never change or remove the old paths before
  phase 9 (MODULE-SPEC 12.3 MG-2, MG-6), so installing the previous release
  finds its data as it left it. What is lost on such a rollback is stated per
  release: writes made by the new code after the switch, which went to the new
  paths only (MG-4). Where that window is not acceptable for a store (none
  found in the map), the move waits for phase 9.

## 6. What is deleted when: summary

| Phase | Deleted |
|---|---|
| 2 | Hand-kept capability and config-key lists |
| 3 | Remap and alias copies and lints; bad-URL calls in four scripts; five maintenance checks; manage_briefs hand entry |
| 4 | Bodies of the OIDC, pay and data scripts; payments' Scheduler line |
| 5 | The action `if/elsif` chain, `Declared`, the MCP gate block, `%ACTION`, lints 22/57/58 |
| 6 | XMPP in `Notify.pm`; hand-kept handler types; stats installer lines |
| 7 | Auth script body; scattered identity code |
| 8 | Processor marked copies; lints 37/42/215/263/267; Odoo branches in core |
| 9 | Compatibility index; `--describe`; legacy descriptors; seams |

## 7. Risks particular to the migration

| Risk | Control |
|---|---|
| Parity runner misses a difference (headers, audit) | Compare audit and access-log rows, not only bodies; corpus grows with each moved feature |
| White-box tests deleted with code they protected | Phase 0 classification names, for each, the black-box test that replaces it before deletion |
| Bench drift accumulating within the margin over phases | Baseline re-recorded only by owner ruling; drift reported per phase |
| Phase 5 too large to review | Split 5a/5b; 5a is mechanical and generated |
| Identity consolidation (phase 7) weakens a control | Separate threat review; the security corpus and journey tests unchanged |
| History commit cost (U-3) breaks the background budget | Ruled a job on 23 December 2026 (D20; 62.39 ms p95 against 20 ms, `phase0/MEASUREMENTS.md` item 5); how the queued job keeps the guarantee of `t/unit/lib/18-git-guarantee.t` is phase 6 work |
| Isolation unavailable or too costly on a deployment shape | Phase 0 spike; the first isolated module starts in phase 4, after the worker units have run in CI since phase 2; where unavailable (no systemd with a root installer, Docker) the seven isolated modules are refused (00-viability section 6) |
| The kernel grows past its target | Per-row budgets of CORE 3 measured at every phase exit; the target itself is D40 |
