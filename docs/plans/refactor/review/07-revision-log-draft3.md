# Revision log: spec draft 3

Date: 11 Dec 2026. Input: `06-verification-draft2.md` (verification of draft 2)
and `05-blind-author-forms.md` (a blind author porting `forms`). Draft 2 as it
was before this revision is kept in `../tmp/draft2/`.

Resolutions: **FIXED** (where), **OWNER DECISION** (a new or changed decision
in `00-viability.md` section 7; the spec is written to the recommendation),
**REJECTED** (reason with evidence). Every item of both reviews has a row.

Abbreviations: MS `spec/MODULE-SPEC.md`, CORE `spec/CORE.md`, MAP
`spec/MODULE-MAP.md`, MIG `spec/MIGRATION.md`, VIA `00-viability.md`, SCH
`spec/module-manifest.schema.json`, AG `spec/AUTHORING-GUIDE.md`, WE
`spec/WORKED-EXAMPLE.md`, CR `spec/examples/contact-relay/`.

Counts: 74 rows. FIXED 64, OWNER DECISION 8, REJECTED 2.

## 1. Review 06, part 1: items PARTIAL in draft 2

| ID | Resolution |
|---|---|
| F-CRIT-1 lint and `$ctx` bypassable | FIXED. (a) the undecidable claim is removed: F-07 now refuses method calls on a bareword class outside the allowlist and `->can`/`->import`, and 17.1 says a call on a lexical invocant is not classified statically and is covered by the 17.2 tripwire and review (MS 17, 17.1). (b) F-23 is by function: `POSIX::floor`, `ceil`, `strftime` and five `Encode` functions; the optree walk refuses any other `entersub` of a named function of those packages, so `POSIX::open` is refused (MS 17 F-23, 17.1). The walk is repeated at load in the process that compiled the module, so it is not CI-only (MS 17.1). An `Opcode` mask was not chosen: `POSIX::open` compiles to the same `entersub` op as `POSIX::floor`, so a mask cannot separate them; the name check can. (c) the isolated tier is rebuilt (N-C1 to N-C3 below) |
| F-CRIT-2 gates self-attested | FIXED. (a) the gate runs every module, in-process tier included, in a throwaway worker and reads CPU from the parent (MS 14.3 GT-2). (b) worst-case-state fixtures at declared caps (GT-3, C-35, kit `fill_store`, `fill_bucket`). (c) `effects` enforced by core (N-M4). (d) GT-4 names a code-owners rule enforced by the repository host and the gate job's refusal of a baseline and module change in one commit |
| F-CRIT-3 no-capability hooks | FIXED. (a) `contributes.token_params` and route `path_token` are removed from every other module's request view and from the access log; `request.done` sees `Referer` undef (MS 6.3 `request.done`, 7.1 RT-8, 8.2 `path`, `query_string`; SCH). Which current flows carry a token in the path is not verified; a module declares it. (b) manager-page tokens bound to the module's namespace, CSP per module, Fetch Metadata (N-M5) |
| F-CRIT-4 hot path and cache vs gates | FIXED. (a) gate generation in the decision header and each sidecar entry, bumped on page-gate or request-gate module enable, disable, upgrade, key-set or prefix change; older entries are not served (CORE 5.15 HP-4, C-31). (b) every `request.gate` `when.path_prefix` is in the decision file and the hot path falls through under it (CORE 5.15 HP-3, C-31). (c) writer protocol: remove the decision file, change the input, write anew; a missing file or a `flags.json` identity mismatch means no hit (CORE 5.15 HP-2, 5.5, 6.5) |
| F-MAJ-1 no runtime enforcement | OWNER DECISION D31 (amends D25). Clocks, windows, faults, half-open breakers, shared counters, security points never trip (MS 11.3 RE-1 to RE-6; CORE 5.17); deadlines and regex/SQLite limits (N-M8); worker CPU (N-M1) |
| F-MAJ-3 perf gate measures the wrong thing | FIXED. Thread CPU clock in 6.2, RE-1, P-5, 11.4 and the gate (N-M1); P-13 stays a phase 0 measurement, now with its full list (MIG phase 0 item 2) |
| F-MAJ-5 stale registry | FIXED. On a digest mismatch a page request dispatches with the previous registry intersected with the new enabled set; a writer-class request rebuilds under the build lock before dispatch, so a CGI-only site recovers on its next door request (CORE 5.6) |
| F-MAJ-10 provenance | OWNER DECISION D35. Root-owned release manifest of every module version's digest; the loader and supervisor refuse unlisted module directories (`--dev` only on the development server); policy entries for isolated or elevated modules bind to a digest (MS 10.5 PV-1, PV-2; CORE 5.8.5, 6.2) |

## 2. Review 06, part 1: residuals noted on CLOSED items

| ID | Resolution |
|---|---|
| F-MAJ-2 revocation lag up to 300 s (`verdict_ttl_s`) | REJECTED as a change. It is the stated trade-off that keeps `identity.provider` free of synchronous egress on page requests (MS 6.3); the schema caps it at 300 s and an operator can lower it. No new evidence that 300 s is unsafe |
| F-MAJ-4 `request.done` with `when.status` 200 | FIXED. R-18: a 2xx status in `when.status` needs a `done_all` policy entry (MS 3.3 R-18; MAP 7 lists none) |
| F-MAJ-6 git repository-local config and hooks | FIXED. The `git` profile sets `GIT_CONFIG_NOSYSTEM`, `GIT_CONFIG_GLOBAL=/dev/null`, `core.hooksPath=/dev/null`, `core.fsmonitor=false` (MS 9.5) |
| F-MAJ-7 who backs up `lazysite.conf` and `auth/` | FIXED. `fs('backup')->core_bundle($dest_rel)`: core writes them into the backup; the module never reads them (MS 8.8) |
| F-MAJ-8 isolated storage local; queue bounds | FIXED. Isolated storage goes through core `svc`, so CX-5 and AC-6 hold for both tiers (CORE 5.8.4, 5.7; MS CX-6, S-23). Job and notice queues capped at 1,000 per module, proposed (MS 10.4) |
| F-MAJ-11 policy file site-owned without root | FIXED. Hosts without root are labelled "security enforcement: review only" by `lazysite check` (MS 10.1; CORE 5.8.3; VIA 6) |
| F-MAJ-12 a faulting blocker stops blocking | FIXED. `bad-url-blocker` is `breaker: "alert_only"`: it is never skipped on later requests (MS 11.3 RE-5; MAP 7) |
| F-MAJ-13 previous code active in stage 1 | FIXED. Versioned root-owned module directories; the package keeps a version while any site's state file names it (CORE 5.8.5) |

## 3. Review 06, part 2: new findings

| ID | Resolution |
|---|---|
| N-C1 worker socket authenticates nobody; identity in frames | FIXED. Socket 0600 owned by the site user in a root `0711` directory, handed over as an inherited descriptor; `SO_PEERCRED` checked on every connection; one call per connection; a 16-byte per-call token binds `svc` frames; authority from the context core holds, never from the frame (CORE 5.8.2, 5.8.4; MS T-6; C-32) |
| N-C2 OS view does not hide core credentials | FIXED. The worker is in no site group and has no view of the site tree: `RootDirectory` with read-only binds of system paths and its own code only (systemd), Landlock read rules on the same paths (`setpriv`); its storage, secrets and keys are served by core (CORE 5.8.2, 5.8.4; MS T-2) |
| N-C3 sibling workers share a uid | OWNER DECISION D29 (D28 REVERSED). One uid per module and site (`DynamicUser` or a reserved numeric range), `PrivatePIDs` or `unshare --pid`, `ProtectProc=invisible`; Unix permissions alone then deny `/proc/<pid>/mem`, signals and ptrace across modules (CORE 5.8.2; VIA 7) |
| N-M1 `times` resolution | FIXED. `CLOCK_MONOTONIC` and `CLOCK_THREAD_CPUTIME_ID`, measured here at 0.13 us and 2.1 us per read; `times` delta 0 where the process CPU clock read 0.6 ms (probe `tmp/v3-clock.pl`); worker CPU advisory, enforced by deadline kill, `RLIMIT_CPU` and cgroup `cpu.stat` (MS 6.2, 11.3 RE-1; CORE 5.8.4, 5.17) |
| N-M2 breaker as an attacker switch | OWNER DECISION D31. Faults exclude refusals, declines, request-input `invalid_argument`, egress failures and breaker-refused calls; 10 faults and 50% in 60 s; half-open probe; cooldown 60 s doubling to 300 s; budget breaches never trip; gates, identity, security slot and `alert_only` fail closed per request and alert; counters in a shared slot file; provider faults charged to the caller (MS 11.3 RE-2 to RE-5; CORE 5.17; C-34) |
| N-M3 core cannot re-validate or observe a worker | FIXED. One call per connection; responses re-checked against 8.2 and refused, not repaired; returns checked against type and schema; markup sanitised; durable writes through core; body streams in 1 MiB binary chunks up to `max_body_kb`; non-UTF-8 values as `{"$b64": ...}`; log and fault text stripped (CORE 5.8.4; MS T-8, S-23) |
| N-M4 `effects` self-attested | FIXED. During a method call core limits the provider's context to `effects` (other capabilities die `capability_denied`, audited); elevated effects need the caller to hold them; `uses_services` on the caller and `callers` on the provider must agree (MS D-3, R-26, R-27, 8.8; CORE 5.7; C-16, C-03). The review's alternative (intersection with the caller's grants) was not chosen: a provider legitimately uses its own non-elevated capabilities (`storage.own`) that a caller does not hold |
| N-M5 module JavaScript has admin authority | FIXED. Manager-page CSRF token bound to the module's namespace; the control API door admits only that module's actions and core read actions with it; per-page CSP listing the module's own scripts; Fetch Metadata refusal of non-navigation fetches of manager pages. Residual stated: browsers without Fetch Metadata (MS 7.7 MP-2, MP-3; CORE 5.13 step 8) |
| N-M6 decision file and flags detail | FIXED. Decision header carries gate generation and `flags.json` identity; writer protocol; `gates->set` refused in read-only contexts, `deny_address` allowed (journal only) (CORE 5.15; MS 8.5, 10.4) |
| N-M7 deny-set O(n), no safety rails | FIXED. Sorted fixed-width `deny.idx` plus a 256-record `deny.log`, binary search by positioned reads; IPv4 /32 and IPv6 /64 only; never loopback, link-local, multicast, unspecified, trusted proxies, the proxy hop, private ranges without `trusted_proxies`, the `never_deny` profile or recent operator addresses; per-module quota, total cap, TTL cap; audited; `lazysite gates allow` (CORE 5.16, 6.2; MS 8.5) |
| N-M8 deadline does not bound regex or SQLite | FIXED. Perl defers signals to the op boundary (probe `tmp/v3-signal.pl`: a 2 ms alarm ran at 62 ms); F-24 refuses nested unbounded quantifiers, and non-constant patterns in hot, warm and post handlers; SQLite gets `sqlite_progress_handler` and a busy timeout (DBD::SQLite 1.76 present); otherwise worker-deadline-only, stated (MS 11.3 RE-6, 17 F-24, 8.4). The suggested core regex-guard function was not added: a length cap is the author's job under F-24's remedy column, and an API function would not bound a pattern it does not see. Overlapping alternation is not linted (residual, stated as worker-deadline-only) |
| N-M9 one worker serialises calls | FIXED. Warm-fork parent with one child per call, at most `max_concurrent` (1 to 8, default 2), `busy` answered at once as `service_unavailable`; a deadline kills only that child (CORE 5.8.4; SCH `isolation.max_concurrent`; C-32) |
| N-M10 waiver in a site-writable file | OWNER DECISION D30 (amends D23). Waiver only by root in `/etc/lazysite/waivers/<site>.json`, audited; a waived module keeps only core-performed egress and `secrets.own`; no waiver without root; "review only" label (MS 10.3 T-5; CORE 5.8.2, 5.8.3; VIA 6, 7) |
| N-M11 gate runs author code beside the verdict | FIXED. Every module runs in a throwaway worker in the gate; CPU read from the parent; worst-case fixtures (MS 14.3 GT-2, GT-3; C-35) |
| N-M12 supervisor instructed by site-writable file; kill channel | FIXED. Root-owned `/etc/lazysite/modworkers/<site>.json` written only by the root `--sync` step from root-owned manifests and the policy file, with the site choosing only the enabled set and operator hosts; path unit or root poll; control socket with two verbs, peer-checked, rate-limited (CORE 5.8.2) |
| N-m1 POSIX by function | FIXED (F-CRIT-1 (b)) |
| N-m2 `direct` DNS and ports | FIXED. `isolation.dns` brokered by default; `direct` DNS and unrestricted ports stated as residuals (MS T-2; SCH) |
| N-m3 worker-written data read by privileged code | FIXED. Areas are owned by the site user and written by core for both tiers, so a worker cannot plant a symlink; core refuses symlinks and opens without following; kind `templates` scanned on write and the only source `render` reads templates from (CORE 5.9; MS 12 ST-8) |
| N-m4 L-3 any file under `lib/` | FIXED. `*.pm` only (MS 2 L-3) |
| N-m5 `ualarm` inside core critical sections | FIXED. Deferred across core critical sections (MS 11.3 RE-6; CORE 5.17) |
| N-m6 gate responses cacheable upstream | FIXED. Core forces `Cache-Control: no-store` and `Vary: Cookie` (CORE 5.16) |
| N-m7 `hook.done` privacy | FIXED. `request.done` view without other modules' tokens and without `Referer`; 2xx-wide hooks need a policy entry (MS 6.3, R-18) |
| N-m8 `--clear-groups` vs store group | FIXED. No store group (N-C2) |
| N-m9 `Socket::MsgHdr` absent | FIXED. Enable refusal `isolation_unavailable` and `lazysite check` cover it (CORE 5.8.2); absent on the study host (probe) |
| N-m10 `render` exception rationale | FIXED. T-4 states why `include` and `oembed` pay the crossing (once per cache fill) and `render` would pay it per page; phase 0 measures and the exception is withdrawn if affordable (MS 10.3 T-4) |

## 4. Review 06, part 3

| ID | Resolution |
|---|---|
| P-13 `page.output` differential check uncounted | FIXED. P-13 lists the differential check, visitor-token filling and the sanitiser as core budgets measured in phase 0 (MS 11.2 P-13; MIG phase 0 item 2) |
| Part 3 other notes (breaker forcing, counter cost, deny-set vs guard, author influence) | Covered by N-M2, N-M1, N-M7, F-CRIT-4 and N-M11 above |

## 5. Review 05: guesses of the blind author

| ID | Resolution |
|---|---|
| G-01 visitor token for a public form | OWNER DECISION D32. Core placeholder filled at serve time, HMAC over form id, host, time, nonce; `csrf: "visitor_token"` with age, single use and origin checks; R-25 in SCH (CORE 5.16; MS 7.1 RT-3, 8.5; WE 8 to 13) |
| G-02 module-held key forces isolation | OWNER DECISION D33. `$ctx->crypto` with core-held `crypto_keys`, `crypto.own` not isolated (MS 8.6, 9.1; CORE 5.16) |
| G-03 no secure random | FIXED. `$ctx->random_bytes($n)` (MS 8.5) |
| G-04 forms to handlers hand-over | FIXED. `uses_services` and `callers` both sides; `handlers` provides `deliver` (MS D-3, R-26; MAP 2) |
| G-05 front matter in block args | FIXED. `page.front_matter` limited to declared keys (MS 6.3 `markdown.block`) |
| G-06 `content.changed` args and reads | FIXED. Args spelled out; `path_prefix` matches `path` or `from`, `/` matches all; content reads as core's system identity, no private stores (MS 6.3 `content.changed`) |
| G-07 who stores submissions | FIXED. `forms` stores; `handlers` deliver only (MAP 2 `forms`) |
| G-08 `rate->hit` per-form limit | FIXED. `limit` clamped to the bucket; peek-then-hit documented (MS 8.5) |
| G-09 undefined address | FIXED. Shared key `'-'`; undef key dies (MS 8.2, 8.5) |
| G-10 refusal status for legacy clients | FIXED. Route `legacy_shape` keeps HTTP 200 shape until phase 9 (MS 7.1 RT-6; SCH) |
| G-11 redirect target from a request field | FIXED. S-12 allows a validated same-site path; `redirect` refuses `//`, `\` and other hosts (MS 8.2, S-12; CR `safe_return`) |
| G-12 `csrf` semantics on public routes | FIXED with G-01 (MS 7.1 RT-3, R-25) |
| G-13 sanitiser allowlist | FIXED. Normative element, attribute and scheme lists including form elements; no `style`; `lazysite-visually-hidden` (MS 10.2 S-8) |
| G-14 `read_jsonl`, JSON::PP | FIXED. `read_jsonl`, `count_jsonl`; `json_encode`/`json_decode` in `Lazysite::Module::API` (MS 8.4; CORE 6.1). JSON::PP not added to F-23: core's JSON functions cover the need |
| G-15 MAP `forms` capabilities | FIXED. Row re-derived; `secrets.own` replaced by `crypto.own` (G-02); `render.template` kept for today's confirmation and notification mails (not verified in code; phase 6 re-derives from the moved code) (MAP 2) |
| G-16 conformance file text | FIXED. Printed in MS 14.3 GT-1; spec-check compares both examples with it |
| G-17 kit signatures | FIXED. Full API in MS 14.1 |
| G-18 form grammar scope | FIXED with the split (D34): `forms` holds the whole grammar except file fields (MAP 2) |
| G-19 `cookie_cap` `a|b` | FIXED. String or a list of at least two, any of (MS 7.2; SCH). `a+b` (all of) is expressed by `gate` |
| G-20 param `in` semantics | FIXED. Already in MS 7.2 (`any`: the body wins); no `path` value |
| G-21 legacy param names | FIXED. Param `legacy_name` (MS 7.2; SCH) |
| G-22 stats reads form log fields | FIXED. MAP rows of `forms` and `stats` say so |
| G-23 dot-file `.secret` not importable | REJECTED. Today's tokens live at most two hours, so they expire on their own; replaced by core visitor tokens at the switch (MIG phase 6). Allowing dot files in `site_rel_file` would widen imports to `.htaccess`-class files for no lasting gain |
| G-24 import value maps | FIXED. `imports[].values` (MS 12.4; SCH) |
| G-25 `sendmail` method | FIXED as an unresolved item: MAP U-15 |
| G-26 STARTTLS on a brokered socket | FIXED. EG-5 and `direct_reason: library_upgrades_tls_on_own_socket` (MS 9.3; SCH); `mail` row notes it |
| G-27 runtime i18n keys | FIXED. C-18 uses the kit trace (MS 13, 14.2) |
| G-28 audit from a route | FIXED. AC-3: a route writes its own row with `audit.write`; C-14 checks it |
| G-29 body cap ceiling | FIXED. RT-9: `max_body_kb` is a ceiling, `max_body_key` lowers it, streams beyond 1 MiB (MS 7.1; SCH) |
| G-30 every path | FIXED. `/` matches every path (MS 6.3 `content.changed`) |
| Section 4: retention | FIXED. `personal_data[].retention_job` names the job enforcing a finite retention of own data; core-owned stores expire on their own (MS 3.1 `security`; C-20; SCH) |
| Section 4: split forms | OWNER DECISION D34 (MAP 1 point 9, 2; MIG phase 6) |

## 6. Feasibility probes (read only, no root, study host ai-dev)

Debian 13, kernel 6.12, systemd 257.13, util-linux 2.41.5, perl 5.40.1,
DBD::SQLite 1.76 (SQLite 3.46.1), cgroup v2. `systemd.exec(5)` documents
`DynamicUser`, `PrivatePIDs`, `ProtectProc`, `TemporaryFileSystem`,
`BindReadOnlyPaths`, `SystemCallFilter`, `RestrictAddressFamilies`;
`IPAddressAllow` is in `systemd.resource-control(5)`; `ptrace` is not in
`@system-service`; Landlock and Yama are active LSMs; Yama `ptrace_scope` 0;
unprivileged user namespaces enabled; `setpriv` has `--landlock-*`,
`--seccomp-filter`, `--clear-groups`; `unshare` has `--pid --mount-proc --net`;
`Socket::MsgHdr` not installed; no Hestia; Docker daemon not touched. Nothing
was run in a unit or namespace (no root). Scripts: `tmp/v3-probe.sh`,
`tmp/v3-probe2.sh`, `tmp/v3-clock.pl`, `tmp/v3-signal.pl`. Verdict per shape:
CORE 5.8.3.

## 7. Check results

Run one at a time at nice 19 by `tmp/v3-run-checks.sh` after the last edit:

| Check | Result |
|---|---|
| `tmp/build-guide.pl` | wrote `AUTHORING-GUIDE.md` and `WORKED-EXAMPLE.md` (both examples embedded) |
| `tmp/schema-check.pl` | ALL CHECKS PASSED: 51 cases (2 examples valid, 2 positive cases valid, 30 draft 1-2 negatives and 17 draft 3 negatives refused, including R-25 in the schema) |
| `tmp/spec-check.pl` | ALL SPEC CHECKS PASSED: 292 checks; 34 catalogue points; 64 capabilities (27 elevated); 51 modules (28 system, 22 bundled, 1 separate); 15 isolated; contact-relay checks, both digests, GT-1 text equal to both `t/00-conformance.t`, guide copies equal |
| `tmp/xref-check.pl` | ALL REFERENCES RESOLVE: 216 references, now including `examples/contact-relay/*.md` and this log |
| `tmp/tree-digest.pl --check` | remap `a6b325b2...`, contact-relay `8688c7a6...`: ok |
| `tmp/v3-syntax.sh` | 15 example files compile against stub kit and API packages; `remap/t/10-rules.t` 3 tests and `contact-relay/t/10-message.t` 10 subtests pass. The kit tests (`20-*`, `30-*`, `40-*`) compile only: the kit is specified, not built |

## 8. Open after draft 3

- Every isolation directive is read from documentation, not run: phase 0 item 5
  on a lab host with root (MIG phase 0).
- Costs not measured: IPC per call and per `svc`, fork per call, deny-set at
  100,000 entries, visitor-token filling, the differential check, the
  load-time optree walk (MIG phase 0 item 2).
- Hestia (U-14), `sendmail` users (U-15) and the other MAP 8 items.
- Owner rulings D29 to D36, and the amended D23 and D25.
