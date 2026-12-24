# lazysite as a small core plus modules: viability

Status: **PROPOSAL; D3, D37, D38, D29, D43, D40, D6, D25, D26, D9, D18 and D20 ruled as recommended on 18 Dec 2026 (`DECISIONS.md` section 1, which holds the amended wording the ruling attaches to).** Specification: `spec/CORE.md`,
`spec/MODULE-SPEC.md`, `spec/module-manifest.schema.json`,
`spec/AUTHORING-GUIDE.md`, `spec/WORKED-EXAMPLE.md`, `spec/MODULE-MAP.md`,
`spec/MIGRATION.md` (spec draft 4; review history in `README.md`, latest
`review/10-revision-log-draft4.md`). Open decisions, in the order they must be
ruled: `DECISIONS.md`. Evidence: `assessment/01` to `05`. Studied tree:
lazysite 0.17.13, read only.

## 1. Verdict

**Viable, as an evolution of what exists, not a rewrite.** lazysite already has
the shape of a module system: a hook registry (`Hooks.pm:78-173`, 13 live hook
kinds and 3 refused ones), a descriptor and index, "off means off" and owned
storage (ADR 0009, draft), a frozen-surfaces rule (ADR 0008, proposed), and the
SM1369 hook index. What it lacks is a kernel that everything, core features
included, plugs into; so the extension system serves only extras while the
large features (auth, forms, mail, manager, remap, aliases) are hard-wired
(01 clumsy 6; 02 §4).

The proposal: a core of about 20,000 to 24,600 lines in all (estimate, CORE
3), of which about 7,000 to 11,600 are new kernel code and the rest moves from
today's library. That is over draft 1's 15,000 to 20,000; the target is owner
decision D40 (recommended: 25,000 as a gate, with per-component budgets). It
owns requests, identity, ACL, the one action registry, storage, config, the
scheduler, audit, the hot path and the module workers. 51 modules
(MODULE-MAP) declare what they contribute in a static `module.json` and
receive one context object.

Security and performance are enforced for every module by core, not left to
authors: every injection point needs a capability, checked at load and on
every call; the seven modules that open sockets, run programs or load
libraries doing their own I/O run in an OS-isolated systemd unit under a uid
of their own per module and site, with no view of the site tree and a forked
child per call (D29, D37, D38); on hosts without systemd such modules are
refused; gates, baselines and the conformance file are core's (D22); ceilings
are hard schema limits; and every module call is timed at run time, with
breakers that never switch a security module off and hard deadlines (D31).
In-process modules, including those whose HTTP calls core performs, remain
trusted, reviewed Perl: their checks catch mistakes, not malice (D3, D37).
What that costs for modules holding egress or secrets is stated, not hidden
(MODULE-SPEC 10.1). Phase 0 has run the isolation spike (123 of 123 cases
pass on a lab VM, 4 not covered in the spike itself: the vhost templates, the
Hestia host, `C32-net-privatenetwork@p0a` and `C32-read-other-work@p0b`; the
vhost check on Apache and nginx was run afterwards, with no canary served in
8,986 requests, `phase0/VHOST-CHECK.md`; the spike on a Hestia 1.10.11 host
passed 123 of 123 on its second run after a harness change for Hestia's
`/proc` mount, `phase0/HESTIA-U14.md`; the Hestia vhost templates are not run;
in the second
N1 run one case failed, `X-git-credential-channel@p0b`, because "its push was
rejected because run 1 had already pushed to the same repository and the spike
was not torn down between the runs. It does not bear on the crossing") and the
cache-hit and crossing measurements (`phase0/MEASUREMENTS.md`,
`phase0/SPIKE-ISOLATION.md`); the owner ruled on 23 December 2026 that the
design goes ahead unchanged with a crossing ceiling of 13 ms p95 per crossing
on lab hardware, with the pre-forked form used (`PHASE-0-REPORT.md` section
3.4).

Stay on Perl and the current deployment (CGI, the FastCGI pool, warm-fork).
No framework port. No compiled executor now; its contract is specified so it
can be built later without changing the core.

## 2. Why

1. **The cost of the current shape is measured, not felt.** A new action
   touches 4 to 6 places (01 clumsy 11); 235 `eq` branches plus a table
   written to describe them, held equal by lints (clumsy 3); the render path
   carries marked copies of identity, ACL, headers, config and remap logic held
   equal by six lints (clumsy 1); about 28 config parsers (clumsy 5); CSRF in
   about 6 places, rate limiting 4 (clumsy 7). Every one of these is a list kept
   by hand that a registry generates.
2. **AI agents author reliably against explicit contracts.** 04 §3 found the
   reliable pattern to be a small fixed set of named injection points, a static
   manifest validated by schema, a single handler convention and a test kit
   that runs without the author's help; and the unreliable one "override
   anything" (Drupal and WordPress-style alteration, 04 §3.1). The specification
   takes the first and forbids the second: 34 catalogue points, no `around`
   point in 1.0, a new need is a new generic point filed on its own (ruling 370).
3. **Security becomes structural where a machine can hold it.** Today a
   security property holds because a lint notices drift (clumsy 7). Under the
   proposal the gate sequence, CSRF and signature checks, body caps, header
   and cookie policy, redirects, path confinement and audit stamping are core
   and run before or around a module's code. A module that opens its own
   sockets or runs programs runs in a worker the operating system confines;
   the rest are checked by capability, lint and review, which catch mistakes
   rather than malice (MODULE-SPEC 10.1).
4. **Performance stays where it is.** The pooled hit (0.4-0.5 ms, 03 summary 4;
   13.15 ms mean CPU on the bench VM in phase 0, about 1.6 ms at its 3.9 times
   CPU ratio for the 0.4 ms, with a since-fixed defect, SM1622, part of the
   gap: `phase0/MEASUREMENTS.md` item 13) is kept by a hot-path module and a
   decision file that loads no module code
   for a cacheable anonymous hit; modules on hot points must preload in the pool
   and fit a per-handler budget; everything else loads lazily on its point
   (MODULE-SPEC 11, CORE 5.15).

## 3. What it fixes (01, "What feels clumsy")

| # | Clumsy today | Under the proposal |
|---|---|---|
| 1 | Two engines: render path module-free, marked copies of identity, ACL, headers, config, confinement | One kernel; the hot path is a small core module with a measured budget, so the copies and lints 37, 42, 215, 263, 267 go (MIGRATION phase 8). Needs D2 |
| 2 | 11 scripts each re-implement bootstrap, parsing, output, `_request_ip`, `log_event`, killswitch, maintenance, audit | Scripts become one-line shims over adapters; the kernel does each once (CORE 5.1, 5.13) |
| 3 | `if/elsif` dispatch plus descriptive tables held equal by lints | One registry generated from manifests; chain, `Declared` and lints 22/57/58 deleted (MIGRATION phase 5) |
| 4 | Global state as the module interface; ~40 `our` variables with reset lists in the pool | One context object per request; file-scope state forbidden or registered and reset by core (F-15, C-24) |
| 5 | ~28 config parsers, no typed schema | One config service; every key typed in core's schema or a module's manifest; allowlists generated (CORE 5.3) |
| 6 | Core is not a module consumer; Odoo, pay, forms named in core | Every feature is a module, the kernel names none (lint 321 becomes a rule with no exceptions) |
| 7 | CSRF, rate limit, confinement, cookies, maintenance repeated per surface | Each once in core, declared per route or action (MODULE-SPEC 7.1, 10) |
| 8 | No privilege separation; extensions in-process with no sandbox | Removed for modules with sockets, programs or `io_deps`: they run in OS-isolated systemd units, one uid per module and site, and are refused where the host cannot isolate (D29, D37, D38, CORE 5.8). Narrowed for the rest (trusted in-process Perl, D3): capabilities checked per call, HTTP performed by core, read-only contexts in the page worker (D16), relay and warm-fork chosen per route (MODULE-SPEC 10.3, 10.4) |
| 9 | Cold-start cost paid differently per surface; special-case mitigations | One model: preload class and execution mode declared per module, budgets per point, the bench gate on every module (MODULE-SPEC 11) |
| 10 | Very large multi-purpose files | Split along module lines (MODULE-MAP 2); size checked by review, not mechanically |
| 11 | One operation, 4-6 front doors with twin lists | An action is declared once; the API, MCP, DAV and manager doors consume the declaration (MODULE-SPEC 7.2, 7.3) |
| 12 | Routing in Perl twice plus three web-server template sets | One generated route table; vhost generators read it (MODULE-MAP 3, #78-81). The web-server templates still exist, but no longer hold a second copy of routing rules |
| 13 | No common storage layer; atomic writes and locks re-implemented | Storage areas declared per module; one write, lock and backup service (CORE 5.10, MODULE-SPEC 12) |
| 14 | Operational surface larger than the product | Not addressed: tooling, installers and starter content stay; the kernel's own size target is in CORE 3 |

## 4. The runtime question

| Option | Answer | Reason |
|---|---|---|
| Perl, current deployment | **Recommended** | The pooled hit is already 0.4-0.5 ms (phase 0 measured 13.15 ms mean CPU on the bench VM, part of it a defect since fixed, SM1622, and the baseline is to be re-run: `phase0/MEASUREMENTS.md` item 13); the measured problems are cold starts, relays under host load and Odoo waits (03 summary 3-4), which modularisation with lazy loading and declared execution addresses |
| Mojolicious / Dancer2 / Plack port | **Not recommended** (D8) | No gain over the pool on the hot path; rewrite of about 1.5 MB of glue; its daemon-behind-proxy model conflicts with "nothing added to nginx" and Hestia unless run under a FastCGI adapter, which discards most of its value (03 summary 5, §3). A PSGI adapter for the kernel stays possible (CORE 5.1) if a host ever needs one |
| Compiled executor (Rust or C) | **Deferred** (D7) | Could cut a hit from about 400 us to tens of us and idle memory from about 43 MB per site (03 summary 6), but re-implements security decisions in a second language, which lint 42 shows drifting even between two Perl copies (03 §4 cost); a new toolchain needs an owner ruling; no figure in the tree shows hot-path CPU to be the binding cost. The kernel's hot path and its decision file are specified as the contract an executor would read (CORE 6.5), so the option stays open at no cost now |

## 5. Cost

No duration is estimated: nothing in the evidence gives a velocity to derive
one from. The scale, from the measured tree:

- **Code moved.** The runtime engine is about 120k lines including comments
  (01 clumsy 14): library 68.9k, processor 15.4k, scripts 20.4k, extensions
  about 31k. Most moves, little is rewritten; the rewrite is concentrated in
  the kernel (new code about 7,000 to 11,600 lines inside a core of 20,000 to
  24,600, estimated per component in CORE 3; the growth over draft 1 is the
  module workers, egress, rate and gate data, runtime enforcement, the
  migration runner, visitor tokens, module keys and breaker slots; draft 4's
  cuts remove the supervisor, waivers, the second confinement route, the
  binary deny-set and histograms but do not bring it back under 20,000), the
  registry and doors (phase 5), the
  identity consolidation (phase 7) and the render path (phase 8).
- **Tests.** About 830 of 2,123 test files reach internals and must be
  rewritten against the new API or replaced by black-box tests as code moves
  (05 test estate); the 6 journey, 2 smoke and about 251 spawning integration
  files are the parity net and must not change.
- **Tooling first.** Schema, registry builder, lint, conformance kit and bench
  wrapper (phase 1) are built before any feature moves. They are what makes
  module authoring by agents reliable; without them the rest is not worth
  starting.
- **Ten phases, each shipping** (MIGRATION 4). The largest are 5 (actions) and
  8 (render path).
- **Ongoing.** Each new point is a core change with review (6.6); the
  elevated-capability allowlist needs owner rulings (D11); the contract,
  once frozen, can only grow (D1).

## 6. Risks

| Risk | Likelihood basis | Control |
|---|---|---|
| Hot-path regression from dispatch | 03 §6.1: an empty point costs a hash lookup; a loaded module costs compile | Decision file, preload class, budgets, bench gate on every phase (MIGRATION 2) |
| Parity break in a frozen surface | ADR 0008 lists nine | Parity runner comparing headers, audit and access log; frozen names claimed explicitly |
| An in-process module can do anything the site user can | Inherent to D3 for the in-process tier; since D37 this includes modules holding egress or outside-service secrets (`oidc`, `payments`, `include`, `oembed` and others), where a defect reached by remote content runs as the site user | Core performs their HTTP and decodes with allowlisted libraries; own parsers or protocol libraries force `io_deps` and isolation; checks catch mistakes; review by a second party (D22), provenance (D35) and the policy file carry the rest; ruling 210 keeps site code out of the engine |
| Isolation unavailable on a host | CORE 5.8.3: socket-activated systemd units with a root installer (documented in systemd 257 on the study host; run in a unit on a lab VM in phase 0, 123 of 123 cases pass, 4 not covered in the spike itself: the vhost templates, Hestia, `C32-net-privatenetwork@p0a`, `C32-read-other-work@p0b`; later runs: Hestia 1.10.11 host 123 of 123 on the second run, the first run's 10 failures being the harness's, not the isolation's, `phase0/HESTIA-U14.md`; Apache and nginx vhost check, no canary served, `phase0/VHOST-CHECK.md`; Hestia vhost templates not run); Docker refused (D38) | The seven isolated modules are refused there (`git-sync`, `history`, `mail`, `mail-smtp`, `notify-xmpp`, `odoo`, `pandoc`); without root the in-process checks are review only, because the policy file is site-owned there; `lazysite check` says so. A Docker sidecar container is a later option |
| Isolation costs more than expected | Fork measured at 4.3 ms on the study host, round trip 0.29 to 0.37 ms (review 08); crossing measured end to end in phase 0 with stand-in modules: p95 8.83 to 28.64 ms on 2 vCPU, 7.86 to 12.83 ms on 4 vCPU idle (`phase0/SPIKE-ISOLATION.md` section 2) | Ceiling 13 ms p95 per crossing on lab hardware with the pre-forked form used (owner, 23 December 2026; the proposed 6 ms was not met); at most 4 crossings per page; isolated modules on no hot point; identity verdicts cached |
| The isolation directives do not behave as documented | Read from `systemd.exec(5)` on systemd 257; run on a lab VM in phase 0: 123 of 123 cases pass, 4 not covered in the spike itself (see section 1), with deviations (the work-area form, `~@resources` against `RLIMIT_CPU`, `TasksMax=`; CORE 5.8.2) | The work-area form is open until the cause of the `StateDirectory=` failure is found (`PHASE-0-REPORT.md` N2) |
| Runtime enforcement and the hot-path mechanisms add cost | Measured in phase 0 on stand-in code: the pooled hit's added work is 7.4 us p95; core's dispatch floor 24.09 us p95 against the 50 us `hot` ceiling; the clock cost differs from RE-1 (`phase0/MEASUREMENTS.md` items 6, 7, 13) | Hit ceiling 1.2 times today's pooled hit against the engine after SM1622, with an absolute figure added in phase 2 (CORE 5.15); core's dispatch budget gated (MODULE-SPEC P-13) |
| The kernel exceeds its size target | Estimate 20,000 to 24,600 against draft 1's 20,000 (CORE 3) | D40; per-component budgets measured at each phase exit |
| Security weakened during identity consolidation | Phase 7 touches every sign-in path | Own threat review and security register entry; security corpus unchanged |
| The migration stalls half-way with two systems | Strangler projects do | Every phase ships and deletes; adopted modules make the registry complete from phase 1, so a stall leaves one registry, not two |
| Budgets set wrongly | Values are proposals | Calibrated in phase 0 (D6) |
| History commit cost under content.changed | Measured in phase 0: 62.39 ms p95 against the 20 ms ceiling (`phase0/MEASUREMENTS.md` item 5; MODULE-MAP U-3) | Ruled a job (D20, 23 December 2026); how a queued job keeps the guarantee of `t/unit/lib/18-git-guarantee.t` is phase 6 work |
| Agents work around a missing point | 04 §3.1 | Points enumerated in the schema; lint forbids the workarounds; guide tells them to stop |

## 7. Decisions for the owner

Ruled: D3, D37, D38, D29, D43, D40, D6, D25, D26, D9, D18 and D20 ruled as recommended on 18 Dec 2026 (`DECISIONS.md` section 1, which holds the amended wording the ruling attaches to). The rest are open.

Each has a recommendation. Spec sections that depend on one cite it.

| # | Decision | Recommendation |
|---|---|---|
| D1 | Ratify ADR 0008 and freeze the module contract (core API 1.0) once the first modules ship | Yes; additive-only after 1.0 |
| D2 | Replace the module-free render path rule (ADR 0001 decision 3) with a measured hot-path budget | Yes, in phase 8, after phase 0 measures it |
| D3 | Trust model: trusted, reviewed, in-tree Perl modules only; ruling 210 stays (no site extensions in the shared engine) | Yes |
| D4 | Static JSON manifest replaces `--describe` descriptors | Yes; descriptors generated until phase 9 |
| D5 | Vocabulary: "module" in code and docs; the `extensions:` config key kept | Yes |
| D6 | Numeric budgets (MODULE-SPEC 6.2) | Accept as proposals; calibrate in phase 0 |
| D7 | Compiled executor and its language | Defer; revisit only if phase 0 shows hot-path CPU or per-site memory is the binding cost |
| D8 | No Mojolicious or Dancer2; PSGI adapter only if a host needs it | Yes |
| D9 | `Cpanel::JSON::XS` a hard `Depends` (65 ms versus 0.62 ms for a 60 KB index, 03; phase 0 on today's 146,881-byte index: first parse in a fresh perl 2.10 ms against 141.5 ms, ratio 67.35, load plus first parse about 10.6 against 172.6 ms, the `JSON::PP` figure 2.2 times the quoted one, `phase0/MEASUREMENTS.md` item 4) | Yes |
| D10 | Login rate limiter and the other security controls in core, not switchable (decision register) | Yes |
| D11 | Who rules on the elevated-capability allowlist; signing and provenance before any out-of-tree module | Owner rules each entry; out-of-tree modules stay deferred until signing exists (ADR 0009) |
| D12 | No down migrations; rollback is restore from backup plus the previous `.deb` | Yes |
| D13 | Uninstall: off never destroys data; purge only on explicit request, after a backup | Yes |
| D14 | Module-defined points (`handlers.type`, `mail.transport`, `notify.channel`) for system and bundled modules only | Yes |
| D15 | MCP and DAV are modules over the core action registry; the control API is core | Yes |
| D16 | Durable writes never run in a pool page worker: contexts there are read-only, with core-owned bounded primitives (rate, gates, log, audit, job enqueue) allowed (MODULE-SPEC 10.4) | Yes |
| D17 | Strangler sequencing (MIGRATION) and the removal of legacy descriptors and shims in phase 9 | Yes |
| D18 | Test-estate classification in phase 0; white-box tests rewritten or replaced as code moves | Yes |
| D19 | CRA technical documentation restamped at phase 9, before CE marking is due (11 December 2027) | Yes; earlier if phase 9 slips past mid-2027 |
| D20 | History's git commit: synchronous with the save or a job | Measure in phase 0; prefer a job if over the content.changed ceiling, provided `t/unit/lib/18-git-guarantee.t`'s guarantee can be kept another way. **Ruled a job on 23 December 2026** (62.39 ms p95 against 20 ms; `PHASE-0-REPORT.md` section 3.4) |
| D21 | **Amended by D37.** Trust model with two tiers: in-process modules are trusted, reviewed code whose checks catch mistakes, not malice; any module holding egress, `net.socket`, `process.exec`, outside-service secrets or `io_deps` runs in an OS-isolated module worker (own uid, no new privileges, filesystem view of its own areas, network per its egress mode, resource limits, killed at its deadline), started by a root supervisor and reached over the IPC contract (MODULE-SPEC 10.1, 10.3; CORE 5.8) | Yes; one in-process exception, `render`, whose egress is only through core's broker and whose path cannot pay a process crossing per page |
| D22 | Gates and review owned by core: the conformance file generated and not editable; the gate runs core's kit, fixtures and bench, never the module's; baselines held in core's tree and changed only by an owner-reviewed commit; every module change approved by a second party that is not the authoring agent, from a generated checklist; elevated, tier, `system` and `auto_install` changes need an owner ruling (MODULE-SPEC 10.5, 14.3) | Yes; the second party is the owner or a reviewer the owner names, never the agent that wrote the change |
| D23 | Isolation waiver where a host cannot isolate (plain CGI without root, dev server) | **Superseded: amended by D30, which D37 withdraws; no waivers.** Draft 2: refuse isolated-tier modules by default; allow an operator waiver per module and site, recorded in `modules.state.json` and the audit log |
| D24 | Fail modes: `request.gate` and `page.gate` fail closed; a module may fail open at a gate only by a policy-file ruling; core's address deny-set fails open (an unreadable deny-set does not take the site down) with a logged error and `lazysite check` FAIL | Yes |
| D25 | Runtime enforcement defaults: in-process hard deadline 100 ms (hot, post) or 1 s (warm); egress wall cap 10 s per request on routes and actions, 2 s on warm points; 2 concurrent blocked egress calls per module and site | Accept as proposals; calibrate in phase 0 with D6. **Measurement and breaker parts amended by D31** (draft 2 tripped on 5 budget breaches in 60 s for 300 s doubling to 1 hour, which review 06 showed could switch a security module off site-wide on attacker input) |
| D26 | **Amended by D38** (no `setpriv`, `unshare` or `prlimit` route; `libsocket-msghdr-perl` only if the pre-forked fallback is needed). Dependencies: no PPI and no JSON Schema library (`JSON::Validator`): the lint walks the `B` optree and the manifest is checked by an in-tree validator; new Recommends `libsocket-msghdr-perl` (fd passing for brokered sockets); isolation uses util-linux `setpriv`, `prlimit`, `unshare` (Essential) and `systemd-run` where systemd runs; `libcpanel-json-xs-perl` per D9; `libnet-dns-perl` stays a Recommends | Yes |
| D27 | Request screening as data: core API 1.0 has no code hook on every request (`request.guard`); the bad-URL blocker counts in `request.done` and blocks through core's address deny-set, which the hot path applies to cache hits too; maintenance is a gate flag | Yes; a code guard waits for a second user and a ruling (MODULE-SPEC 6.5, 6.6) |
| D28 | Module-worker identity: one module user per site (`lzm-<site>`) with a Landlock view per worker, or one uid per module per site | **REVERSED in draft 3 by D29.** One shared uid let any worker of the site read another's `/proc/<pid>/mem` and `environ`, signal or ptrace it (Yama `ptrace_scope` is 0 on the study host), and the group membership it needed opened the site's 0660 files; the Landlock view does not cover `/proc` or signals (review 06 F-CRIT-2) |
| D29 | Module-worker isolation mechanism (**amended by D38**: systemd units only, socket-activated, no supervisor or control socket) | One uid per isolated module per site (systemd `DynamicUser=`, or a numeric uid from an installer-reserved range with `setpriv`); in no site group; no view of the site tree (storage, secrets and keys through core); private PID namespace; `NoNewPrivileges`, empty capability set, `SystemCallFilter=@system-service` minus the privileged groups; network per egress mode (`PrivateNetwork`, or `IPAddressAllow` for `direct`); `SO_PEERCRED` on every connection; a per-call token binds `svc` frames; one forked child per call, at most `max_concurrent`; supervisor configuration root-owned and generated by a validated root `--sync` step; a two-verb peer-checked control socket (CORE 5.8) |
| D30 | **WITHDRAWN by D37** (what a waiver admitted is now in-process by rule). Waivers and hosts without isolation (amends D23) | Isolated-tier modules refused where isolation is unavailable; a waiver only by root, in `/etc/lazysite/waivers/<site>.json`, audited; a waived module keeps only `egress.fixed`, `egress.operator`, `egress.content` (core performs the call) and `secrets.own`, never `net.socket`, `process.exec` or `io_deps`; no waiver without root; such hosts are labelled "security enforcement: review only" |
| D31 | Measurement and breakers (amends D25; **amended in draft 4**: window counts and means, no histograms; `busy` is load, not a fault; core chooses the half-open probe; an alert past 15 minutes open per hour) | Monotonic wall clock and thread CPU clock both on every warm, cold and background call and, for `hot` and `post`, both on the same one call in 16 (owner, 23 December 2026, `PHASE-0-REPORT.md` N6); budgets judged on 60 s windows with at least 50 samples and reported, never tripping alone; faults exclude refusals, declines, request-input `invalid_argument` and egress failures; breakers open at 10 faults and 50% in 60 s, half-open probe, cooldown 60 s doubling to 5 minutes; counters shared across processes in one slot file; gates, identity, the security slot and `alert_only` modules never trip: they fail closed for that request and alert (MODULE-SPEC 11.3) |
| D32 | CSRF for anonymous public POSTs (**amended by D39**: an hourly token baked into the page; no filling, no single use) | Draft 3: core visitor tokens: a placeholder in cached markup filled by core when it serves the page, HMAC under a core key over form id, host, issue time and nonce, checked before the handler for age, host, form, single use and origin; required on every public non-safe route unless it verifies a signature (R-25; CORE 5.16) |
| D33 | Module cryptography | `$ctx->crypto` (sign, verify) with keys core holds per module (`crypto_keys`, `crypto.own`, not elevated, in-process allowed); `$ctx->random_bytes`; modules never hold key material |
| D34 | Forms scope | Split today's forms into `forms`, `forms-verify` and `forms-upload` (MODULE-MAP 2), with `uses_services` contracts to `handlers` |
| D35 | Module provenance on the host | Module code installed in versioned root-owned directories listed with their digests in a root-owned release manifest; the loader refuses anything else (`--dev` only on the development server); policy entries for isolated or elevated modules bind to a digest (MODULE-SPEC PV-1, PV-2; CORE 5.8.5) |
| D36 | **WITHDRAWN by D38.** Docker | Draft 3: isolated modules refused in a default container; the image documents `--cap-add SYS_ADMIN` with the lazysite seccomp profile, which makes the `setpriv` route available (no `direct` egress) |
| D37 | What is isolated (amends D21; withdraws D30 and MODULE-SPEC T-4) | Only modules holding `net.socket` or `process.exec` or with an `io_deps` entry (seven); egress and outside-service secrets stay in-process because core performs the call; the stated cost is in MODULE-SPEC 10.1 |
| D38 | Confinement route (amends D26, D29; withdraws D36) | Socket-activated systemd units only; Docker refuses isolated modules (a sidecar container is a later option); no supervisor, control socket or `setpriv` route |
| D39 | Visitor token form (amends D32) | `vt2.<form>.<hour>.<mac>` baked into the cached page, valid this hour and the previous; form id enforced; freshness and origin, not a bot barrier |
| D40 | Core size target | 25,000 lines as a gate with per-component budgets (CORE 3); estimate 20,000 to 24,600 |
| D41 | `git-sync` 1.0 scope | Own mirror repository, independent of `history`; https with a token through the exec credential channel; no SSH keys in 1.0 |
| D42 | Regex in in-process modules (review 08 F-MAJ-1, N-M8) | Accept: bounded by lint F-24, RLIMIT_CPU on the process and review; no regex engine sandbox |
| D43 | `svc` allowlists for isolated elevated modules (V3-M1) | Yes: per module, in the policy file, the call kinds in which each elevated service method may be called (CORE 5.8.4) |

Open decisions are listed, with recommendation, consequence and dependent
sections, in the order they must be ruled, in `DECISIONS.md`.

## 8. Unresolved

The items in `spec/MODULE-MAP.md` section 8 (U-1 to U-15) are where the study
did not reach the code: data's scheduled runs, the history
commit, the boundaries of `ProtectedHistory.pm` and `DomainRewrites.pm`, backup
participation per store, the `/.well-known/` list, payments' Odoo dependency,
`robots.txt`, the full config key set, x402's outbound calls, app-offline's
injection, which CLI verbs run as root, the module-worker unit on Hestia (run in phase 0,
`phase0/HESTIA-U14.md`; the Hestia vhost templates are not run),
and whether any site uses the `sendmail` mail method.
None changes the verdict; each changes one module's manifest or one deployment
shape's isolation.
