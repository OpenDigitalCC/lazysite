# Review 04: revision log (spec draft 2)

Every finding of `01-adversarial-review.md` (F-CRIT-1 to 4, F-MAJ-1 to 13,
F-MIN-1 to 9), every guess of `02-blind-author-bad-url-blocker.md` (1 to 42)
and every guess of `03-blind-author-notify-xmpp.md` (G-1 to G-31), with its
resolution in spec draft 2. Section numbers are draft 2's. Abbreviations: MS
`spec/MODULE-SPEC.md`, CORE `spec/CORE.md`, MAP `spec/MODULE-MAP.md`, MIG
`spec/MIGRATION.md`, VIA `00-viability.md`, SCH `spec/module-manifest.schema.json`,
AG `spec/AUTHORING-GUIDE.md`, WE `spec/WORKED-EXAMPLE.md`.

Counts: 99 rows. FIXED 91, OWNER DECISION 3, REJECTED 5. Fixes that depend on
a recommended ruling name it; the ruling is recorded in VIA 7 (D21 to D28).

## Adversarial review (01)

| ID | Resolution |
|---|---|
| F-CRIT-1 | OWNER DECISION D21 (with D23, D28). Drafted to the recommendation: honest trust model (MS 10.1: in-process checks catch mistakes, not malice); OS-isolated tier for modules with egress, `net.socket`, `process.exec`, outside secrets or `io_deps` (MS 10.3, CORE 5.8 with feasibility evidence and deployment shapes); optree lint without PPI (MS 17.1); `CORE::GLOBAL` tripwire (17.2); opaque `$ctx` (CX-1); waiver where isolation is unavailable (T-5, D23) |
| F-CRIT-2 | FIXED: generated, uneditable conformance file and core-run gate (MS 14.3 GT-1, GT-2); kit-generated fixtures (GT-3); baselines in core's tree (GT-4, CORE 6.2); schema ceilings (SCH `performance.budget`, MS PB-1); observed effects (AC-6, C-33, GT-6); core-verified `signed_body` (RT-3, R-19); closed reason enums (R-8, SCH); generated review checklist (PV-3, GT-7); reviewer set by D22 |
| F-CRIT-3 | FIXED: a capability for every point, elevated for answering, rewriting, defining capabilities and engine pages (MS 6.3 "Contributes with", 9.1, S-16); token parameters removed from the request view (8.2, S-11); security slot (D-5, S-17); `page.output` differential check with token placeholders, markup variables sanitised (6.3, S-8); response header allowlist, core-owned `Set-Cookie` (8.2); audit actions namespaced and stamped (8.7, S-7); log and summary line breaks stripped or refused (8.7, SCH) |
| F-CRIT-4 | FIXED: one order (CORE 5.2: no module code before phase 5); `request.guard` removed, screening as core data (MS 6.5, D27); gate flags and the deny-set read by the hot path (CORE 5.5, 5.15, 5.16); `page.gate` pages never cached (MS 6.3, C-31, CORE 5.15); P-1 and C-29 without exceptions; decision-file writers named (CORE 5.5); executor contract updated (CORE 6.5) |
| F-MAJ-1 | FIXED: runtime counters, breaker with degrade and fail-closed rules, hard deadlines (MS 11.3 RE-1 to RE-5, CORE 5.17, C-34); defaults D25 |
| F-MAJ-2 | FIXED: separate egress budget, per-call and per-request caps, concurrency cap (MS EG-3, 9.3); schema maxima on `timeout_ms` (10 s), `background_timeout_ms` (60 s), `max_calls_per_request` (5); page sources capped (SCH) |
| F-MAJ-3 | FIXED: CPU counters over at least 200 calls, median and p95, on generated scenarios per point; missing strace fails the gate; wall time reported, not gated (MS 6.2, 11.4, 14.3 GT-3, GT-5) |
| F-MAJ-4 | FIXED: `when` required and non-empty on every hook (SCH, R-18); `front_matter_has` keys must be declared (R-15); firing-rate report and review flag (P-8) |
| F-MAJ-5 | FIXED: freshness by the digest of `extensions:` only; gates are data, so a stale registry cannot drop them; rebuild owner is the writer process, never the page worker; policy recomputed at load (CORE 5.6, MS CAP-1) |
| F-MAJ-6 | FIXED: `process.exec` isolated only, through core exec profiles with refused flags, fixed working directory and network per profile (MS 9.5, R-24, CORE 6.2); `git-sync`, `history`, `pandoc` isolated (MAP 2) |
| F-MAJ-7 | FIXED: `fs.site` split into `fs.backup`, `fs.docroot`, `fs.domains` with fixed roots and refused paths (MS 8.8, 9.1); `config_reads` limited to readable keys (CF-5); service methods list `callers` and `effects`, effects need the caller's capability (D-3, SCH) |
| F-MAJ-8 | FIXED: write class by method, read-only contexts in the page worker with core-owned bounded primitives allowed (MS 10.4, CX-5, S-10); `inline` routes safe methods only (R-10); D16 reworded (VIA 7) |
| F-MAJ-9 | FIXED: hostile corpus generated per declared point from the catalogue's args (MS C-12, GT-3); markers instead of author goldens (C-15) |
| F-MAJ-10 | OWNER DECISION D22. Drafted: second-party approval from a generated checklist, elevated and tier changes need an owner ruling, policy bound to version or digest, `files_sha256` mandatory (MS 10.5 PV-1 to PV-4, SCH) |
| F-MAJ-11 | FIXED: `class: system`, `auto_install`, `legacy_key`, in-process exceptions, fail-open and security slot only from the policy file (MS CAP-5, R-1, R-20, 5.2; CORE 6.2; MAP 7) |
| F-MAJ-12 | FIXED: tri-state decide (response, `decline`, fault) (MS 6.1, C-26); gates fail closed, fail-open only by ruling (R-16, S-14); breaker fails gates closed (RE-3); core deny-set failure mode D24 |
| F-MAJ-13 | FIXED: phase 2 delivers storage, content, secrets, broker, rate, gates, lifecycle and migration runners, supervisor (MIG phase 2); phase 1 static checks only (MIG 2, phase 1); two-stage migrations with atomic switch (MS 12.3 MG-2, MG-5); copy-not-move and stated data-loss window (MG-4, MG-6, MIG 5); migration context set (MG-3) |
| F-MIN-1 | FIXED: no PPI, optree lint (MS 17.1); in-tree validator `Lazysite::Core::Schema` (CORE 6.3); packages named (D26) |
| F-MIN-2 | FIXED: registry split into request and doors shards (CORE 5.6, 6.2) |
| F-MIN-3 | FIXED: N-2 cites CORE 6.2; `api.action` cites CORE 5.13; schema `files_sha256` cites MS 10.5; MS sections renumbered (5.1, 5.2; 10.1 to 10.5); CORE 9.3 phases 8, 5, 5, 9, 5 to 8; guide table rebuilt (AG 10); references checked by `tmp/xref-check.pl` |
| F-MIN-4 | FIXED: P-4 is "no increase over core's baseline" (MS 11.2) |
| F-MIN-5 | FIXED: `cached` caps 1 MiB per entry and 8 MiB per module, over-cap counted as a breach (MS 8.4, RE-2) |
| F-MIN-6 | FIXED: one directory stat per request with re-list on mtime change, seen across workers (MS ST-6); dispatch cost a core budget (P-13) |
| F-MIN-7 | FIXED: `registries` row states where outputs live (MAP 2); x402 egress kept as U-11 with its tier effect (MAP 8); `door_channel` binds channel and caller (MS RT-7, 8.8) |
| F-MIN-8 | FIXED: states `migrating`, `failed`, `quarantined`, `removed`, `available`, verb `clear`; `system` module failure fails closed; upgrade transition (MS 4.1, LC-6, LC-7) |
| F-MIN-9 | FIXED: single-line text fields and log stripping (SCH, MS 8.7); `request.unmatched` needs `methods` or `storage_nonempty` and has a 1 ms aggregate (R-18, 6.2); policy bound to version range or digest (PV-2, CAP-1) |

## Blind author: bad-url-blocker (02)

| ID | Resolution |
|---|---|
| 1 | FIXED: worked example moved to WE; guide embeds no example (AG header; `tmp/build-guide.pl`; spec-check) |
| 2 | FIXED: new `post` point `request.done` (MS 6.2, 6.3); blocks through core's deny-set (8.5); MAP row corrected |
| 3 | FIXED: P-1 and C-29 without exceptions; blocked addresses refused by core data on hits (CORE 5.2, 5.16; D27) |
| 4 | FIXED: lock files in `lazysite/locks/<id>/`; dot files ignored; `{}` counts (MS ST-5, ST-6, 8.4) |
| 5 | FIXED: `cached` documented: stat per call, absent gives undef, characters, die gives `store_unreadable`, shared read-only value (MS 8.4) |
| 6 | FIXED: `cgi_modules_hot` capped at 0 (SCH, P-3); fixture state generated by core (GT-3) |
| 7 | FIXED: generated bench scenarios and optional `t/bench/fixtures.json` (MS 14.3 GT-3, 2) |
| 8 | FIXED: constants and file-scope `qr//` allowed; F-17 and F-18 follow calls in own packages (MS 17 F-15, F-17, F-18) |
| 9 | FIXED: string `die` allowed inside callbacks passed to core services (MS F-05) |
| 10 | FIXED: validator signature, read-only context, return `decline` or refusal; `references` check by core (MS CF-3, SCH) |
| 11 | FIXED: typed returns, toggle 1/0, defaults applied (MS CF-2) |
| 12 | FIXED: `list` is comma-separated, returns an arrayref (MS CF-2) |
| 13 | FIXED: `in: "any"` (MS AC-1, SCH) |
| 14 | FIXED: `instance_wide` applies to reads (MS AC-1); C-33 calls actions as a confined caller |
| 15 | FIXED: core kinds listed (CORE 5.12); module kinds namespaced; hyphenated frozen kinds through `legacy_names.refusal_kinds` (MS N-7, SCH) |
| 16 | FIXED: `actions[].mcp` twins are MCP tool names under N-1 (MS N-1) |
| 17 | FIXED: namespace exceptions named by MAP (N-5); i18n keys with hyphenated namespaces and dotted names, flat files (N-6) |
| 18 | FIXED: `legacy_names.files` and `$ctx->legacy` for migrations (MS 12.4 LG-2, 8.4, SCH) |
| 19 | FIXED: migration scripts define `sub run` and end with `1;` (MS MG-1) |
| 20 | FIXED: `address` undef means no address (MS 8.2) |
| 21 | FIXED: `path_decoded` added; core refuses undecodable paths (MS 8.2, CORE 5.2 phase 3) |
| 22 | FIXED: `request.done` sees core refusals with `refused_by`; `request.unmatched` methods via `when.methods` (MS 6.3) |
| 23 | FIXED: response signatures (MS 8.2) |
| 24 | FIXED: audit stamping of user, origin and module for non-door rows; legacy origins claimed (MS 8.7, CORE 5.14, SCH `legacy_names.audit_origins`) |
| 25 | FIXED: storage method returns and failures, `lock` nesting and timeout, `remove` idempotent (MS 8.4) |
| 26 | FIXED: `rebuildable` areas (MS ST-2, SCH); counters now in `$ctx->rate` (ST-7) |
| 27 | FIXED: kit additions `now`, `address`, `set_clock`, `set_conf`, `conf_get`, `write_address_profile`, `module_calls`, `store_exists`, `audit_all` (MS 14.1) |
| 28 | FIXED: `acl->profile_exists`, `profile_names`; unknown profile is 0 and logged once; config `references` (MS 8.3, CF-3, SCH) |
| 29 | FIXED: `config->set` and `update` lock, validate, audit with the acting user, fire `content.changed` (MS 8.3); MAP capabilities checked by `tmp/spec-check.pl` |
| 30 | FIXED: `confined` defined as today's `caller_is_confined` (MS 8.3) |
| 31 | FIXED: manager-page subsection (MS 7.7) |
| 32 | FIXED: deletions listed (CORE 9.3, MIG phase 3, MAP 2 row) |
| 33 | FIXED: `security.personal_data` and SECURITY "Data held", checked by C-20 (SCH, MS 3.1, DOC-3) |
| 34 | FIXED: `when.config` (SCH); `imports[].switch` turns a legacy key into the module switch; default-on modules enabled on upgrade unless imported off (MS 4.1, LG-1, CF-7) |
| 35 | REJECTED: the spec already answers it (D-4: constraints naming disabled modules are ignored); no change needed |
| 36 | FIXED: `$ctx->rate` specified: storage, bounds, cost, counting of refused hits, config-driven limit and window (MS 8.5, CORE 5.16, SCH `rate_buckets`) |
| 37 | FIXED: arrayref stated (MS 6.3 `ops.check`, OC-1) |
| 38 | REJECTED: the spec already answers it (AC-3: core writes the row); the author's reading was right |
| 39 | REJECTED: a statement of what was kept; no spec gap (gate per action is AC-1) |
| 40 | OWNER DECISION D24: gates fail closed, the core deny-set fails open with a logged error and `lazysite check` FAIL; the blocker no longer has a guard handler (D27) |
| 41 | REJECTED: no spec gap; `legacy_key` is the MAP's value by design (MS 3.1, R-20 binds it in the policy file) |
| 42 | FIXED: "write `^1.0` for core API 1.x" (MS 3.1 `core_api`) |

## Blind author: notify-xmpp (03)

| ID | Resolution |
|---|---|
| G-1 | FIXED: handler lists and contracts for every module-defined point (MS 6.4.1 to 6.4.3); `defines_points` requires them (SCH) |
| G-2 | FIXED: notice schema; `notify` renders per-channel text (MS 6.4.3) |
| G-3 | FIXED: `own_recipient` data key decides (MS 6.4.3) |
| G-4 | FIXED: optional `status` handler used by the route report (MS 6.4.3) |
| G-5 | FIXED: outbox retries 1, 5, 30 minutes then failed; `retry => 0` fails at once (MS 6.4.3) |
| G-6 | FIXED: data keys per point (MS 6.4.1 to 6.4.3) |
| G-7 | FIXED: `net.socket` and `io_deps` modules are isolated; the OS limits the worker to the resolved policy addresses; `net->check` pre-flight and brokered `net->connect` (MS 9.3, 9.4, 10.3, 8.6; CORE 5.8.4); C-32 tests it |
| G-8 | FIXED: `jid` type; hosts from `host`, `url`, `email`, `jid` keys; `operator_srv`; `ports` (MS EG-2, R-22, SCH) |
| G-9 | FIXED: declarative `imports` with key map and secret destination (MS 12.4 LG-1, SCH) |
| G-10 | FIXED: `password` keys name their secret; core stores it (MS CF-4, R-21, SCH) |
| G-11 | FIXED: MAP row adds `config.read`, `api.action`; readable core keys listed (MS CF-5); MAP capability columns checked by `tmp/spec-check.pl` |
| G-12 | FIXED: `deadline_ms`, `check_deadline`; core enforces the hard deadline by killing the worker (MS 8.5, 11.3 RE-4); F-16 covers timed library polls |
| G-13 | FIXED: ceilings are CPU only; egress waits have their own budget; `notify.channel` 200 ms CPU (MS 6.2, 6.3, EG-3) |
| G-14 | FIXED: `fake_net`, `stub_io_dep` (MS 14.1) |
| G-15 | FIXED: `dispatch`, `set_secret` (MS 14.1) |
| G-16 | FIXED: see G-7; the socket surface is tested by C-32 in a real worker |
| G-17 | FIXED: longest namespace owns a name (MS N-4) |
| G-18 | FIXED: validator signature and return (MS CF-3) |
| G-19 | FIXED: toggle default is a JSON boolean (MS CF-2, SCH) |
| G-20 | FIXED: `mutates` means any state change or external effect (MS AC-6) |
| G-21 | FIXED: a test that ran returns `ok` with `result: failed` (MS AC-5); refusal kinds namespaced (N-1, N-7) |
| G-22 | FIXED: `config.actions` buttons on the generic form (MS CF-6, SCH) |
| G-23 | FIXED: non-door rows use origin `system` or a claimed legacy origin (MS 8.7, CORE 5.14) |
| G-24 | FIXED: flat files, hyphenated namespaces (MS N-6) |
| G-25 | FIXED: `handles_credentials` defined (MS 3.1) |
| G-26 | FIXED: static `require` of an `io_deps` module allowed (MS 9.4, F-23); C-23 with `io_deps` loaded (P-6) |
| G-27 | FIXED: write rules are per method and sockets put a module in the isolated tier, so no page worker opens one (MS 10.3, 10.4) |
| G-28 | FIXED: first versions are `1.0.0` (MS V-1, 3.1; MAP 1 point 8) |
| G-29 | REJECTED: `deps.perl[].min` is optional on purpose; an unknown minimum is omitted, as the author did (SCH `deps.perl`) |
| G-30 | FIXED: README interface table generated between markers and checked (MS DOC-1) |
| G-31 | FIXED: `lifecycle.configured` may use `net.socket` (MS LC-4) |

## Checks run after the revision

Commands (run on ai-dev, one at a time):

- `perl tmp/schema-check.pl`: ALL CHECKS PASSED. The remap example and the two
  updated blind manifests (`tmp/schema-cases/bad-url-blocker.json`,
  `tmp/schema-cases/notify-xmpp.json`, made by `tmp/make-cases.pl` from
  `tmp/blind/`, which is unchanged) valid; 30 mutated manifests refused,
  including the 16 draft 2 cases (missing `files_sha256`, budget over ceiling,
  `p99_us`, `fs.site`, `request.guard`, hook without or with empty `when`,
  free-text reasons, param without schema, line break in summary, unknown
  egress mode, egress timeout over cap, compile and RSS over caps).
- `perl tmp/spec-check.pl`: ALL SPEC CHECKS PASSED. 34 catalogue points, 63
  capabilities (27 elevated), 49 modules; contribution capability per point
  held by every MAP row; Tier column equal to the computed tier (15
  isolated, `render` the one exception); allowlist and exceptions equal MAP 2;
  remap `files_sha256` equal to the tree digest (`tmp/tree-digest.pl`);
  WORKED-EXAMPLE copies equal the files; the guide embeds none.
- `perl tmp/build-guide.pl`: wrote `spec/AUTHORING-GUIDE.md` and
  `spec/WORKED-EXAMPLE.md`.
- `perl tmp/xref-check.pl`: 130 cross-document section references, all
  resolve.
- `prove -I spec/examples/remap/lib spec/examples/remap/t/10-rules.t`: PASS;
  `perl -c` on the remap handlers: syntax OK.

## Left open

- Phase 0 must confirm the isolation route on Debian 13 and on a Hestia host
  (CORE 5.8.3, MAP U-14), measure the IPC round trip, and test the
  `CORE::GLOBAL` overrides and the optree lint for false positives (MIG phase 0).
- MAP U-12 and U-13 are new: `app-offline` injection and root-run CLI verbs.
- All numbers marked proposed (D6, D25) remain unmeasured.
