# Owner decisions open on spec draft 4

Status: **the twelve phase-0 decisions in section 1 are ruled (18 December 2026, as recommended); the eleven phase-1 decisions in section 2 are ruled (28 December 2026, as recommended); the decisions of section 3 are open.**

The phase order: phase 1 follows phase 0 (owner, 20 December 2026, 12:24 UTC: "phase 1 follows phase 0"). The next stable decision is at the end of refactor phase 5, and there is no feature freeze (owner, 21 December 2026; the rulings are quoted below). The full table with history (amended,
reversed, withdrawn) is `00-viability.md` section 7; D-numbers are stable and
never reused. This file lists every decision still to rule, ordered by what
must be ruled first: those that block phase 0, then phase 1, then the phase
that first depends on them. Not listed because they are closed: D23
(superseded), D28 (reversed by D29), D30 (withdrawn by D37), D36 (withdrawn by
D38).

Section references: CORE = `spec/CORE.md`, MS = `spec/MODULE-SPEC.md`, MAP =
`spec/MODULE-MAP.md`, MIG = `spec/MIGRATION.md`.

## Rulings of 21 December 2026 on stable releases and freeze

The owner wrote on 21 December 2026:

- "No rush for stable, it can be after the refactor 5"
- "Continue without freeze"

Meaning, as recorded:

- The next stable decision is at the end of refactor phase 5. This replaces
  the open question "whether the next stable decision is at the end of phase
  3".
- The early-January 0.18.0 stable cut is dropped.
- There is no feature freeze.

## 1. Blocking phase 0 (what the spike and measurements test)

Ruled on 18 December 2026 at 08:09 UTC. The owner wrote: "take your
recommendations on the 12 decisions". Each of the twelve rows below is
ruled as recommended, and the recommendation in the row is now the ruling.
Where a recommendation says "measure" or "calibrate in phase 0" (D6, D20,
D25), the ruling is to do that measurement; the number it produces is not
yet ruled.

| # | Question | Recommendation | If ruled otherwise | Depends |
|---|---|---|---|---|
| D3 (ruled 18 Dec 2026, as recommended) | Trust model: trusted, reviewed, in-tree Perl modules only; ruling 210 stays | Yes | Untrusted or site modules need a sandbox for every module; the in-process tier, the lint-as-tripwire stance and most of MS 10 no longer hold; the proposal would need a redesign | MS 10.1, 17 |
| D37 (ruled 18 Dec 2026, as recommended) | Isolate only modules with `net.socket`, `process.exec` or `io_deps` (seven); egress and outside-service secrets stay in-process | Yes; the cost is stated in MS 10.1 | Draft 3's fifteen: `include` and `oembed` pay a crossing per cache fill and `render` needs its exception back (T-4); waivers return (D30); twice the units per site (V3-M4) | CORE 5.8.2-5.8.3, MS 9.1, 10.1, 10.3, MAP 1-2, MIG 0, 4 |
| D38 (ruled 18 Dec 2026, as recommended) | One confinement route: socket-activated systemd units; Docker refuses isolated modules | Yes; a sidecar container later if a Docker user needs the seven | A second route (`setpriv`, Landlock, uid registry, seccomp file) roughly doubles CORE 5.8.2-5.8.3 and C-32's matrix; Docker with `SYS_ADMIN` was shown a net loss (review 08 V3-M2) | CORE 5.8.2-5.8.3, MS 10.3, MIG 0 item 5 |
| D29 (ruled 18 Dec 2026, as recommended) | One uid per isolated module and site, no view of the site tree, private PID namespace, peer-checked socket, per-call token, one child per call (as amended by D38) | Yes | A shared uid lets workers read each other's memory and secrets (`00-viability.md` D28) | CORE 5.8, MS 10.3 T-2, MIG 0 |
| D43 (ruled 18 Dec 2026, as recommended) | Per-module `svc` allowlist for elevated service methods of isolated modules | Yes | An isolated elevated module may call its elevated methods from any call kind; its OS confinement then says little about what it can change (V3-M1) | CORE 5.8.4, MAP 7 |
| D40 (ruled 18 Dec 2026, as recommended) | Core size target | 25,000 lines as a gate, with per-component budgets (CORE 3); estimate 20,000 to 24,600 | Keeping 20,000 needs itemised cuts in moved code that the study has not identified; without a ruling the first phase exit over 20,000 stops | CORE 1, 3, MIG 7 |
| D6 (ruled 18 Dec 2026, as recommended) | Numeric budgets (MS 6.2) | Accept as proposals; calibrate in phase 0 | Fixed values now would be guesses gated as facts | MS 0, 6.2, 11 |
| D25 (ruled 18 Dec 2026, as recommended) | Runtime enforcement defaults (deadlines, egress caps), as amended by D31 | Accept as proposals; calibrate in phase 0 with D6 | As D6 | CORE 5.17, MS 11.3 |
| D26 (ruled 18 Dec 2026, as recommended) | Dependencies: no PPI, no JSON Schema library, in-tree validator; `libsocket-msghdr-perl` only for the pre-forked fallback (amended by D38) | Yes | PPI or `JSON::Validator` add a dependency and a slower lint; a second confinement route brings back util-linux tools | CORE 5.8.4, 6.3 |
| D9 (ruled 18 Dec 2026, as recommended) | `Cpanel::JSON::XS` a hard `Depends` | Yes | Registry and index loads stay on `JSON::PP` (65 ms against 0.62 ms for a 60 KB index, assessment 03) | CORE 5.6 |
| D18 (ruled 18 Dec 2026, as recommended) | Test-estate classification in phase 0; white-box tests rewritten or replaced as code moves | Yes | About 830 internal tests break unplanned as code moves | MIG 2 |
| D20 (ruled 18 Dec 2026, as recommended; ruled a job on 23 Dec 2026, `PHASE-0-REPORT.md` section 3.4) | History's git commit: synchronous with the save or a job | Measure in phase 0; prefer a job if over the `content.changed` ceiling, keeping `t/unit/lib/18-git-guarantee.t`'s guarantee | A synchronous commit may break the background budget on large sites | MIG 6, MAP U-3 |

## 2. Blocking phase 1 (contract and tooling)

Ruled on 28 December 2026. Asked how to rule the eleven decisions below, the
owner chose "Accept all eleven (Recommended)": each row is ruled as
recommended, and the recommendation in the row is now the ruling.

- D22's second-party reviewer, asked the same day: "You, with an independent
  agent's report (Recommended)". An independent reviewer agent, which did not
  write the module, reads it from the code alone and reports; the owner rules.
- When phase 1 starts, asked the same day: "After SM1663 (Recommended)". The
  form field listing of SM1662 and the five steps of SM1663 come first.

| # | Question | Recommendation | If ruled otherwise | Depends |
|---|---|---|---|---|
| D4 (ruled 28 Dec 2026, as recommended) | Static JSON manifest replaces `--describe` descriptors | Yes; descriptors generated until phase 9 | The registry cannot be built without running module code; schema checks and the generated conformance file lose their input | MS 3, schema |
| D5 (ruled 28 Dec 2026, as recommended) | Vocabulary: "module" in code and docs; `extensions:` config key kept | Yes | Renaming the key breaks a frozen surface (ADR 0008 item 1) | MS 1 |
| D1 (ruled 28 Dec 2026, as recommended) | Ratify ADR 0008 and freeze core API 1.0 once the first modules ship | Yes; additive-only after 1.0 | Module authors (agents) work against a moving contract | MS 16 |
| D22 (ruled 28 Dec 2026, as recommended) | Gates and review owned by core; a second-party reviewer who is not the authoring agent | Yes; the owner or a reviewer the owner names | Gates become self-attested again (F-CRIT-2, review 08 section 1.1) | MS 10.5, 14.3 |
| D11 (ruled 28 Dec 2026, as recommended) | Who rules on the elevated-capability allowlist; out-of-tree modules wait for signing | Owner rules each entry | Elevated grants without a named ruler drift | MAP 7, MS 10.1, 10.5 |
| D35 (ruled 28 Dec 2026, as recommended) | Module code in versioned root-owned directories with a root-owned release manifest and `min_version` | Yes | Site users can swap or roll back module code on root hosts | CORE 5.8.5, MS 10.5 |
| D42 (ruled 28 Dec 2026, as recommended) | Regex in in-process modules bounded by lint F-24, `RLIMIT_CPU` and review, no engine sandbox | Accept | A regex sandbox means a second engine or a process per match; no Perl-native option exists (MS 11.3 RE-6) | MS 11.3, 17 |
| D33 (ruled 28 Dec 2026, as recommended) | `$ctx->crypto` with keys core holds per module; `$ctx->random_bytes` | Yes | Modules hold key material in their own storage, readable by any defect in them | CORE 5.16, MS 8.6 |
| D32, D39 (ruled 28 Dec 2026, as recommended) | CSRF for anonymous public POSTs: core's hourly visitor token baked into the page (`vt2`), with origin checks | Yes | Draft 3's per-serve filling costs every cache hit (V3-M5); with no token, public forms rely on origin headers alone | CORE 5.16, MS 7.1 RT-3 |
| D14 (ruled 28 Dec 2026, as recommended) | Module-defined points for system and bundled modules only | Yes | Separate modules could define points the core review never saw | MS 6.4 |
| D16 (ruled 28 Dec 2026, as recommended) | No durable writes in a pool page worker; read-only contexts there | Yes | Page workers would need write locks and lose the hit-path guarantee | MS 10.4 |

## 3. Needed before a later phase

| # | Question | Recommendation | If ruled otherwise | Depends | By |
|---|---|---|---|---|---|
| D27 | Request screening as data: no per-request code hook in 1.0; deny-set and gate flags | Yes | A code hook on every request costs every hit and becomes an "override anything" point | MS 6.5 | Phase 3 |
| D24 | Fail modes: gates fail closed; deny-set fails open with a FAIL in `lazysite check` | Yes | A broken deny-set takes the site down | CORE 5.16, MS 10.2 | Phase 3 |
| D31 | Measurement and breakers (as amended in draft 4) | Yes | Draft 2's breaker let attacker input switch a security module off (review 06) | CORE 5.17, MS 11.3 | Phase 3 |
| D10 | Login rate limiter and other security controls in core, not switchable | Yes | A module could disable a security control | MAP 4 | Phase 5 |
| D15 | MCP and DAV are modules over the core action registry; the control API is core | Yes | Doors re-implement the gate sequence (assessment 01 §6.1) | CORE 5.13 | Phase 5 |
| D34 | Split forms into `forms`, `forms-verify`, `forms-upload` | Yes | One larger module with public routes and uploads in one review unit | MAP 1 | Phase 6 |
| D41 | `git-sync` 1.0: own mirror, https with a token, no SSH keys | Yes | Sharing `history`'s repository couples two modules' state; SSH keys need a key facility in core (review 09 G-17, G-18) | MS 9.5, MAP 2, MIG 6 | Phase 6 |
| D12 | No down migrations; rollback is restore plus the previous `.deb` | Yes | Every migration needs a tested inverse | MS 12.3 | Phase 4 |
| D13 | Off never destroys data; purge only on request, after a backup | Yes | Disabling a module could lose data | MS 4 | Phase 4 |
| D2 | Replace the module-free render path rule with a measured hot-path budget | Yes, in phase 8, after phase 0 measures it | The marked copies and their lints stay (assessment 01 clumsy 1) | CORE 5.15, MIG 8 | Phase 8 |
| D17 | Strangler sequencing; removal of legacy descriptors and shims in phase 9 | Yes | Two systems remain | MIG | Phase 9 |
| D19 | CRA technical documentation restamped at phase 9, before 11 December 2027 | Yes; earlier if phase 9 slips past mid-2027 | Documentation describes a superseded architecture at CE marking | MIG 9 | Phase 9 |
| D7 | Compiled executor | Defer; revisit only if phase 0 shows hot-path CPU or memory binding | A second language for security decisions now | CORE 6.5 | none |
| D8 | No Mojolicious or Dancer2; PSGI adapter only if a host needs it | Yes | A framework port with no hot-path gain (assessment 03) | CORE 2.2, 5.1 | none |
| D21 | Two tiers (as amended by D37) | Rule with D37 | See D37 | MS 10.1 | with D37 |
