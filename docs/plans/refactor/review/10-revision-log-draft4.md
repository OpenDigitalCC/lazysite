# Revision log: spec draft 4

Date: 11 Dec 2026. Input: `08-verification-draft3.md` (verification of draft 3)
and `09-blind-author-git-sync.md` (a blind author porting `git-sync`). Draft 3
as it was before this revision is kept in `../tmp/draft3/`.

Resolutions: **FIXED** (where), **OWNER DECISION** (a new or changed decision
in `00-viability.md` section 7 and `DECISIONS.md`; the spec is written to the
recommendation), **REJECTED** (reason). Every item of both reviews has a row.
Abbreviations: MS `spec/MODULE-SPEC.md`, CORE `spec/CORE.md`, MAP
`spec/MODULE-MAP.md`, MIG `spec/MIGRATION.md`, VIA `00-viability.md`, SCH
`spec/module-manifest.schema.json`, AG `spec/AUTHORING-GUIDE.md`, WE
`spec/WORKED-EXAMPLE.md`, CR `spec/examples/contact-relay/`.

Counts: 85 rows. FIXED 68, OWNER DECISION 13, REJECTED 4 (a row is counted as
OWNER DECISION when its fix rests on a new or changed decision, D37 to D43).
By source: review 08 51 rows (10 earlier items still partial or changed by
draft 4, 25 draft-3 findings, 10 attack answers, 6 proportionality items),
review 09 34 rows. Counted by `../tmp/v4-logcount.pl`.

## 1. Review 08 section 1: items still PARTIAL or affected by draft 4

| Item | Resolution |
|---|---|
| F-CRIT-1 lint and `$ctx` bypassable (PARTIAL: `IO::File` through a computed class) | FIXED. The tripwire refuses when any `Lazysite::Mod::` frame is on the call stack and core has not flagged the call as its own, so an allowed package reached from module code is refused too (MS 17.2). Residual by design: XS and ops that cannot be overridden, D3. |
| F-MAJ-1 no runtime enforcement (PARTIAL: (i) isolated CPU, (ii) regex) | (i) FIXED: the isolated module's CPU is read from the unit's cgroup `cpu.stat` per window and judged by RE-2 (CORE 5.8.4, MS 11.3 RE-1). (ii) OWNER DECISION D42: in-process regex bounded by F-24, Perl's super-linear cache and `RLIMIT_CPU`; no engine sandbox exists in Perl (MS 11.3 RE-6). |
| N-M2 breaker as attacker switch (PARTIAL via V3-M7) | FIXED with V3-M7: `busy` and `service_unavailable` are load, not faults; core chooses the half-open probe from non-anonymous callers; alert past 15 minutes open per hour (MS 11.3 RE-3, RE-4; D31 amended). |
| N-M8 deadline against regex and SQLite (PARTIAL: regex) | OWNER DECISION D42, as F-MAJ-1 (ii). SQLite was already closed. |
| N-C1 socket authenticates nobody (closed in text, defeated by V3-C1) | FIXED with V3-C1. |
| N-C3 sibling uid sharing (scale defect V3-M4) | FIXED with V3-M4. |
| N-M10 waiver file | OWNER DECISION D37 (moot): waivers withdrawn (D30 withdrawn by D37; MS 10.3 T-5). |
| N-M12 supervisor instructed by a site-writable file (defects V3-M8) | FIXED with V3-M8; the supervisor itself is gone (D38). |
| N-m9 `Socket::MsgHdr` | FIXED (changed): no brokered socket hand-over; `Socket::MsgHdr` only for the pre-forked fallback, if phase 0 needs it (CORE 5.8.4, D26 amended). |
| N-m10 `render` exception | OWNER DECISION D37: T-4 withdrawn; `render` holds only core-performed egress and is in-process by T-1 (D37). |

The other review 06 rows review 08 marked CLOSED are unaffected by draft 4.

## 2. Review 08 section 2: new findings in draft 3

| Item | Resolution |
|---|---|
| V3-C1 call child inherits the listener; descendants unbounded | FIXED. After fork the call child closes the listener and every descriptor but its connection, joins its own process group; the parent is a child subreaper and at call end or deadline kills the group, then every process in the private PID namespace other than itself and live calls; `KillMode=control-group` on the unit. Conformance: C-32 "a call child that forks and calls `accept` does not receive the next call, and no process of a call survives its end"; kit `worker->try_accept`, `processes` (CORE 5.8.4, MS 14.1, 14.2). |
| V3-M1 elevated isolated modules bounded only in what they reach directly | FIXED and OWNER DECISION D43. Per-module `svc` allowlists of (method, call kind) for elevated service methods, checked by core (CORE 5.8.4 (c)); MAP 7 lists `git-sync`, `history`, `odoo`; MS 10.1 now says what an isolated elevated module can still do. |
| V3-M2 Docker `SYS_ADMIN` net loss | FIXED by OWNER DECISION D38: Docker refuses isolated modules; D36 withdrawn; sidecar container named as a later option (CORE 5.8.3). |
| V3-M3 web server serves cache files itself | FIXED. Page cache moved to `lazysite/cache/pages/`, which the vhost refuses; only public static files stay in the document root; C-31 covers any URL reaching a gated page's cache file; phase 0 checks the vhost templates (CORE 5.15, MIG 0 item 5, phase 8). |
| V3-M4 one `DynamicUser` and resident worker per module per site does not scale | FIXED. Seven isolated modules instead of fifteen (D37); socket-activated units exit after 60 s idle, so only modules in use are resident; the scale figure is 4,336 dynamic ids / 7 = 619 sites per host, with a `lazysite check` WARN at 80% (CORE 5.8.2). |
| V3-M5 visitor tokens cost every hit; caching undefined | FIXED by OWNER DECISION D39 (amends D32): `vt2.<form>.<hour>.<mac>` baked into the page at render, valid this hour and the previous; no per-serve filling, no spent set; HP-5 removed; `Cache-Control: no-cache` with ETag and 304 rules stated; precompressed sidecar kept (CORE 5.15, 5.16; MS 7.1 RT-3). |
| V3-M6 crossing charged to no budget; cost larger than stated | FIXED. Cost restated from review 08's probe (fork 4.3 ms median, round trip 0.29 to 0.37 ms); crossing is a core budget with a proposed 6 ms p95 ceiling, shown in `Server-Timing`; pre-forked fallback if phase 0 measures over it; at most 4 crossings per page on render points and 64 `svc` frames per call (CORE 5.8.4, MS P-13). |
| V3-M7 busy counts as a fault | FIXED: as N-M2; one worker slot reserved for non-anonymous callers (CORE 5.8.4, MS 11.3). |
| V3-M8 sync step parses site files as root | FIXED. The root step forks a reader that drops to the site's uid, opens with `O_NOFOLLOW`, accepts only regular files up to 1 MiB and returns ids and host names by pipe; root validates, applies the SSRF address classes and coalesces runs to one per 10 s (CORE 5.8.2). |
| V3-M9 degraded renders cached | FIXED. A render in which a handler faulted, timed out, was refused or hit the crossing cap is `no-store` and never written to the shared cache (CORE 5.15, MS P-9, C-25). |
| V3-M10 no ceiling on the hit path | FIXED. Hit-path ceiling: CPU p95 with every mechanism on at most 1.2 times today's pooled hit (proposed), measured in phase 0 and gated (CORE 5.15, MS P-1, C-29, MIG 0 item 2). |
| V3-m1 `Digest::SHA` `addfile` | FIXED. Functional `sha1_hex`, `sha256_hex`, `sha256_base64`, `sha512_hex` only (MS 17 F-23). |
| V3-m2 single-use collisions | OWNER DECISION D39 (moot): single use removed. |
| V3-m3 sync resolves operator hosts without SSRF classes | FIXED. The root step drops loopback, link-local, private and metadata addresses unless the policy file allows an entry (CORE 5.8.2). |
| V3-m4 roll back to an older listed version | FIXED. Root-owned `min_version` per module in the release manifest (CORE 5.8.5, 6.2). |
| V3-m5 registry freshness by digest only | FIXED. Write-once `(module, version)` directories; the registry records versions; the request path compares versions with one stat (CORE 5.8.5). |
| V3-m6 decision file missing on CGI-only sites | FIXED. Any non-page process that finds it missing rebuilds it under the decision lock (CORE 5.15). |
| V3-m7 `request.done` fires for deny-set refusals | FIXED. Address deny-set refusals fire no `request.done` (CORE 5.16, MS 6.3). |
| V3-m8 one `ITIMER_REAL` shared | FIXED. Core deadline stack, earliest wins, one timer; nested deadlines tested in C-27 (CORE 5.17, MS RE-6). |
| V3-m9 gate measures in-process modules behind the IPC proxy | FIXED. The gate's throwaway worker uses the in-process context implementation for in-process modules (MS 14.3 GT-2). |
| V3-m10 queues filled by a public form | FIXED. 100 places per queue held for non-anonymous calls and for warn and error notices (MS 10.4). |
| V3-m11 "core's read actions" unnamed | FIXED by removal: a module-bound token admits only that module's actions (CORE 5.13 step 8, MS 7.4 MP-3, 17.3). |
| V3-m12 breaker slots by position | FIXED. Registry generation in the slot file header and each slot; other-generation writes ignored (CORE 5.17). |
| V3-m13 operator IPs held by core | FIXED. Listed as personal data in core's documentation (CORE 5.16). |
| V3-m14 C-32 lacks supervisor and control-socket cases | FIXED in its draft-4 form: no supervisor or control socket remain; C-32 adds a connection to the worker socket from another worker's uid (MS 14.2). |

## 3. Review 08 section 4: attack answers

| Question | Resolution |
|---|---|
| Root step grants itself something | FIXED as V3-M8 and V3-m3. |
| TOCTOU registry digest against code directory | FIXED as V3-m5 (write-once directories, version compare). |
| Token theft or replay across or within a module | FIXED as V3-C1 (within a module); across modules unchanged. |
| Core broker as confused deputy | FIXED as V3-M1 (D43). |
| Visitor token: fixation, cache poisoning, CSRF bypass; nonce in served cache files | FIXED as V3-M5 and V3-M3: no nonce in the page; the token is public by design and stated as freshness and origin, not a secret (MS 7.1 RT-3). |
| Module A using module B's crypto namespace; `visitor_token->field($form_id)` form id not enforced | FIXED. Core enforces that `$form_id` is the caller's id or `<ns>-<rest>` of its own namespace (CORE 5.16, MS 8.5). |
| Binary deny-set | FIXED: replaced by one file per address (proportionality item 4). |
| Shared breaker slots exhausted or poisoned | FIXED as V3-M7 and V3-m12. |
| Release manifest D35 downgrade | FIXED as V3-m4. |
| Docker `SYS_ADMIN` | FIXED as V3-M2 (D38). |

## 4. Review 08 section 5: proportionality cuts, and what each removes

| Item | Resolution | What it removes |
|---|---|---|
| 1 Isolate only sockets, programs, `io_deps` | OWNER DECISION D37 (amends D21) | Eight isolated modules (`connectors`, `domains`, `include`, `notify-webpush`, `oembed`, `oidc`, `payments`, `themes`); T-4 and `render`'s exception; the render-path crossing for `include` and `oembed`; waivers (D30 withdrawn), their root file, CLI verb and audit row; brokered socket hand-over. Cost stated honestly in MS 10.1: a defect reached by remote content in those eight modules runs as the site user, where the session secret and every module's secrets are readable; reasoning against T-5: what a waiver admitted is exactly this set, which draft 3 already judged acceptable when bounded by core's timeouts |
| 2 One isolation route | OWNER DECISION D38 (amends D26, D29; withdraws D36) | The `setpriv`, Landlock, `unshare`, `prlimit` route, the uid registry `modworker-ids`, the seccomp BPF file, the Docker variant, the root supervisor and its control socket (systemd socket activation is the supervisor) |
| 3 Time-bucket visitor token | OWNER DECISION D39 (amends D32) | HP-5 per-serve filling, the placeholder, the render nonce, the spent set, the `vt` sidecar flag, `min_age_s`, `max_age_s`, `single_use` (SCH) |
| 4 Deny-set as one file per address | FIXED (CORE 5.16, MS 8.5) | The binary `deny.idx`, the 256-record journal, compaction and binary search |
| 5 Breaker without histograms | FIXED (MS 11.3 RE-2, CORE 5.17; D31 amended) | 32-bucket histograms per module, point, window and process; production shows mean and max, CI judges percentiles |
| 6 Budget for the crossing; cap `svc` per call | FIXED (CORE 5.8.4, MS P-13) | Per-service crossing budgets; core-side `svc` work per call bounded at 64 frames (proposed) |

Size (review 08 section 5): FIXED and OWNER DECISION D40. CORE 3 now itemises
per component (estimate 20,000 to 24,600 lines; new code 7,000 to 11,600) and
asks for the target ruling now (recommended 25,000 as a gate with per-row
budgets). The cuts above remove draft-3 mechanisms but not enough to return
under 20,000: the module workers' row alone is 1,800 to 2,900 (estimate).

## 5. Review 09: `git-sync` blind author

| Item | Resolution |
|---|---|
| G-01 (B) MAP row cannot be built | FIXED. Row rewritten: `content.read`, `content.write` (E), `identity.read`, `process.exec` (E), `secrets.own`, `egress.operator`, `storage.own`, `service.call`, `action.serve`; points `api.action`, `config.key`, `storage.area`; depends `backups` (MAP 2, 7). |
| G-02 (B) exec profile content not given | FIXED. Profile format and the `git` and `pandoc` profiles (MS 9.5). |
| G-03 (B) no credential channel | FIXED. `exec->run(..., secret => $name)`: core writes the secret to descriptor 3; the profile's `askpass-fd` helper answers git's prompt; never in argv, environment or a file; arguments containing a secret refused; C-13 covers program arguments (MS 8.6, 9.5). |
| G-04 (B) who runs the exec child | FIXED. The call child, in the unit, cwd the `work` area (MS 9.5, CX-6, CORE 5.8.2). |
| G-05 (B) network program egress declaration | FIXED. `direct_reason: program_opens_own_socket`; R-17 accepts a networked `deps.bins` entry in place of `io_deps` (MS 3.3, 9.5, SCH). |
| G-06 DNS for the program | FIXED. `dns: direct` allowed with a networked program (SCH, MS 9.5). |
| G-07 periodic or on demand | FIXED. On demand (`git-sync.pl:5-14`); U-2 resolved; `scheduler.job` and `jobs.run` removed from the row (MAP 2, 6, 8). |
| G-08 action deadline for network work | FIXED. Action `timeout_s` default 30, at most 120; exec kinds `exec_refused`, `exec_failed`, `exec_timeout` (MS AC-7, CX-4, SCH). |
| G-09 content path form and types | FIXED. Paths start with `/`; octets; binary allowed (MS 8.4). |
| G-10 ACL-filtered snapshot | FIXED. `list` returns a `hidden` count so a module can refuse a partial tree (MS 8.4). |
| G-11 content names in storage paths | FIXED. A `work` area follows the content path rules (MS 8.4, ST-9). |
| G-12 protected-folder relocation | FIXED. The content service applies the private-store relocation (CORE 5.10, MS 8.4, C-33). |
| G-13 pre-change snapshot | FIXED. `backups` provides `snapshot` (MS ST-3, MAP 2). |
| G-14 conflict choice needs a parameter on a config button | REJECTED. Two buttons ("Keep mine", "Take theirs") express the choice without a parameterised button type. |
| G-15 legacy `extension-action` calls | FIXED. Core maps `script`, `action_id` to `<id>-<action_id>` through `legacy_key` until phase 9 (MIG 6). |
| G-16 import cannot refuse the ssh shape | FIXED. Imported values pass the key's `validate`; refused values are not imported and `lazysite check` reports them (MS 12.4). |
| G-17 SSH keys | OWNER DECISION D41: no SSH keys in 1.0; https with a token. |
| G-18 shared root with `history` | OWNER DECISION D41: own mirror repository; content copied through the content service. |
| G-19 no exec fake | FIXED. `fake_exec` (MS 14.1). |
| G-20 kit return types | FIXED (MS 14.1). |
| G-21 `cookie_cap` besides `gate` | FIXED. Defaults to `gate` (MS AC-1, SCH). |
| G-22 core user capabilities unlisted | FIXED. `core_user_capabilities()` generated from core's schema (MS 7.4, 14.1). |
| G-23 exec in a `mutates: false` action | FIXED. A program run is an observed effect (MS AC-6, C-33). |
| G-24 storage kind `git` undefined | FIXED. Kind `work` replaces it (MS ST-9, SCH; `history` exports a bundle to an ordinary area). |
| G-25 digest definition | FIXED. One stream, no newline after the JSON; reference implementation `tmp/tree-digest.pl` and the examples' digests as vectors (MS 10.5 PV-1). |
| G-26 elevated column for `git-sync` | FIXED with G-01 (MAP 7 `content.write`). |
| G-27 interface table columns | FIXED. `Kind | Name | Gate`, rows listed (MS DOC-1). |
| G-28 exec CPU in budgets | FIXED. Program waits are outside the CPU ceilings like egress waits (MS 9.5). |
| G-29 lint on hash keys named `exit` | FIXED. Source scan ignores hash keys and quoted words (MS 17.1). |
| G-30 plurals | FIXED. `.one` and `.other` keys chosen by `count` (MS 13 I-2). |
| G-31 run-time message keys | REJECTED. Allowing computed keys weakens C-18; a module maps codes to literal keys. |
| G-32 25 s operations on a request | FIXED by AC-7 (`timeout_s` up to 120). |
| G-33 re-running the `git-sync.conf` import | REJECTED. Renaming the old file breaks rollback (D12): the previous engine still reads it. |
| G-34 tools specified, not built | REJECTED as a spec change: MIG phase 1 builds them before any module moves. |

## 6. Checks run on draft 4

All run once each, one at a time at nice 19, by `tmp/v4-run-checks.sh`:

| Check | Result |
|---|---|
| `tmp/build-guide.pl` | AG and WE rebuilt from the templates |
| `tmp/schema-check.pl` | ALL CHECKS PASSED; 54 PASS lines (examples valid; negative cases refused, draft 4 adds `max_age_s`, `single_use`, `direct_reason` unknown, kind `git`, `timeout_s` 121) |
| `tmp/spec-check.pl` | ALL SPEC CHECKS PASSED; 295 ok lines (tier rule of D37 with `io_deps` from MAP notes; no in-process exception; seven isolated; `svc` allowlist entries isolated; contact-relay in-process with no isolation block) |
| `tmp/xref-check.pl` | ALL REFERENCES RESOLVE, 290 references (now also over this log, `DECISIONS.md`, `README.md`) |
| `tmp/tree-digest.pl --check` remap, contact-relay | ok (contact-relay digest rewritten after its draft 4 changes) |
| `tmp/v3-syntax.sh` | every example file compiles against the stubs; `t/10-message.t` 10 tests PASS |

`tmp/xref-check.pl` checked 290 references.

## 7. Size of the specification

Line counts (`wc -l` equivalent, `tmp/v4-linecount.pl`), draft 3 against
draft 4:

| File | Draft 3 | Draft 4 | Change |
|---|---:|---:|---:|
| `00-viability.md` | 203 | 218 | +15 |
| `CORE.md` | 1,116 | 1,136 | +20 |
| `MODULE-SPEC.md` | 1,999 | 2,086 | +87 |
| `module-manifest.schema.json` | 783 | 781 | -2 |
| `AUTHORING-GUIDE.md` | 242 | 247 | +5 |
| `WORKED-EXAMPLE.md` | 1,170 | 1,204 | +34 |
| `MODULE-MAP.md` | 379 | 382 | +3 |
| `MIGRATION.md` | 392 | 394 | +2 |
| All | 6,284 | 6,448 | +164 |
| Normative (without AG, WE) | 4,872 | 4,997 | +125 |

The spec did not shrink. The cuts removed whole mechanisms (section 4) and
their text (CORE 5.8.2 to 5.8.5 went from 16.8 KB to 15.3 KB; MS 10.3 lost
T-4 and the waiver rules; the draft 2 and 3 changelog entries were condensed),
but the blind author's blocking gaps required new normative text: the exec
profile format, the `git` profile, the credential channel and network
declaration (MS 9.5, about 45 lines), the `work` area, `fake_exec`, AC-7 and
the stated cost of in-process egress (MS 10.1); and WE gained the program
module fragment (section 14). New files: `DECISIONS.md`, `README.md`, this log.
