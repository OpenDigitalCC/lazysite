# Verification of spec draft 2 against review 01

Verifier: independent, adversarial. Inputs read in full: `00-viability.md`,
`spec/CORE.md`, `spec/MODULE-SPEC.md`, `spec/module-manifest.schema.json`
(grep for ceilings and enums), `spec/MODULE-MAP.md` (tier column, U-1x),
`spec/MIGRATION.md` (phases 0 and 2), `review/01`, `review/04`. Checked against
the lazysite 0.17.13 tree (read only) and four probes on this host (listed at
the end). Section references are to draft 2. "Not verified" marks inference.

## Summary

1. Of the 17 critical and major findings in review 01: 9 CLOSED, 8 PARTIAL, 0
   OPEN. No finding is merely claimed closed; the 8 PARTIAL each have a named
   residual in the table below.
2. All four criticals are PARTIAL. The honest trust statement and the tiering
   are real improvements (MODULE-SPEC 10.1, 10.3), but the isolated tier as
   specified does not yet isolate (new findings N-C1 to N-C3).
3. N-C1: the worker socket is mode 0660, group "the site's group", and the worker
   trusts the `identity` in a `call` frame. On Hestia that group is `www-data`,
   shared by every site and the web server (`tools/lazysite-pool.pl:230-236`). Any
   process in the group can invoke a module handler with a forged operator
   identity.
4. N-C2: `lzm-<site>` is placed in the site's store group, and
   `lazysite/auth/.secret` is born 0660 for that group
   (`lazysite-auth.pl:1675-1677`). The systemd command in CORE 5.8.2 limits
   writes (`ProtectSystem=strict`, `ReadWritePaths`), not reads. An isolated
   worker can read the session-signing secret and mint admin sessions.
5. N-C3: D28 (one uid per site) lets sibling workers read each other's memory
   and storage. `/proc/sys/kernel/yama/ptrace_scope` is 0 on this Debian 13 host;
   neither unit recipe has a PID namespace.
6. The runtime enforcement of 11.3 cannot work as written: it measures CPU with
   `times`, which has 10 ms resolution (probe 2). A 50 us gate handler registers
   as 10 ms about 0.5% of the time, which is a 200x breach. Under load the
   breaker would trip with no attacker.
7. Denial of security through the breaker is possible: five faulting requests in
   60 s disable `bad-url-blocker` (`request.done` degrades to skip) or put every
   non-hit request behind a 503 (gates) for 5 minutes, doubling to an hour. In CGI
   the counters are per process and cannot trip at all (N-M2).
8. The core deny-set (D27) is a sound replacement for `request.guard` in kind,
   but the specified format (JSON, up to 100,000 entries, rewritten whole) costs
   O(n) per block and per CGI request (N-M7).
9. Gate ownership is core's on paper (GT-1 to GT-7), but the gate runs the
   module's code in the process that holds the counters and the verdicts (N-M11).
10. Counts of new findings: 3 critical, 12 major, 10 minor.

## Part 1: findings of review 01

| ID | Status | Evidence (draft 2 text) and residual |
|---|---|---|
| F-CRIT-1 lint, caps and `$ctx` bypassable | PARTIAL | Closed in part. Honest statement: "They **do not stop a hostile or prompt-injected author**" (MS 10.1). Opaque inside-out `$ctx` (CX-1), optree lint without PPI (17.1), `CORE::GLOBAL` tripwire plus a `caller` check on sensitive core entry points (17.2), isolation for egress, `net.socket`, `process.exec`, outside secrets, `io_deps` (10.3). Residual: (a) 17.1 claims the optree refuses "method calls whose invocant is a string built at run time"; at op level `$x->m` with `$x` a lexical is the same op whether `$x` holds a string or an object, so this cannot be decided statically. Only the `caller` check (17.2) covers the computed-class case from F-CRIT-1 item 2, and 17.2 says it is a tripwire. (b) F-23 allows "POSIX (`floor`, `ceil`, `strftime` only)", but a qualified call is not a `use`: `POSIX::open`, `POSIX::read`, `POSIX::write`, `POSIX::mkfifo` are defined (probe 1) and are XS, so neither F-01 nor `CORE::GLOBAL` sees them. (c) The tier that is supposed to cover hostile authors does not hold yet (N-C1 to N-C3). Fix for (a)/(b): compile module files under a core `Opcode` op mask at load (not only in CI) and enumerate allowed qualified calls, not allowed `use` lines. Cost: unmeasured; phase 0 spike. |
| F-CRIT-2 gates self-attested | PARTIAL | Closed: generated uneditable `t/00-conformance.t` (GT-1); gate takes kit, lint, schema, policy from core's tree (GT-2); kit-generated fixtures (GT-3); baselines in core's tree (GT-4, CORE 6.2); schema maxima (schema lines 472-475: `compile_cpu_ms` 30, `rss_kb` 4096, `cgi_modules_hot` 0, `execs_per_request` 0); closed reason enums (schema 651, 692, 704); core-verified `signed_body` (RT-3); observed effects (AC-6, C-33). Residual: (a) the gate loads and runs the module's code in the process that holds the kit, the counters and the verdict (N-M11); (b) generated fixtures are small-state, so complexity in store size is not tested (GT-3); (c) `effects` of service methods are author-declared (N-M4); (d) "commit that does not also change the module" (GT-4) is a process rule with no stated mechanical control. |
| F-CRIT-3 no-capability hooks | PARTIAL | Closed: every point needs a capability, answering, rewriting and engine pages are elevated (6.3 "Contributes with", S-16); security slot (D-5, S-17); response header allowlist and core-owned `Set-Cookie` (8.2); audit actions namespaced and stamped (8.7); log CR/LF stripped (8.7); `page.output` differential check (6.3, S-8). Residual: (a) token exposure is closed by a fixed core list of query parameters ("claim, reset and magic-link keys, OAuth `code` and `state`", 8.2); module-owned one-time values in other modules' URLs, and any token carried in the path (not verified which flows use the path), reach `request.done` and `request.unmatched` handlers, and `hook.done` is non-elevated (9.1). (b) A module's JavaScript on a manager page runs with the admin's session (N-M5). |
| F-CRIT-4 hot path order and cache vs gates | PARTIAL | Closed: one order, "no module code runs before phase 5" (CORE 5.2); `request.guard` removed (6.5, D27); gate flags and page-gate keys are decision-file data (CORE 5.5, 5.15); P-1 and C-29 without exceptions; C-31. Residual: (a) "never written to the shared cache by `render`" (CORE 5.15) covers new writes only; nothing purges copies cached before a `page.gate` module is enabled or before an editor adds the key (no invalidation anywhere in CORE or MS on enable; grep found only `cache->invalidate` as a service). The hot path cannot tell which cached page carries the key, because it reads no front matter. (b) R-14 allows a `request.gate` hook with only `when.path_prefix`; CORE 5.5 lists prefixes only for "every set gate flag", and C-31 tests only flag-set. A prefix-only gate is not stated to disable the cache hit for its prefix. (c) If the decision-file writer fails after `flags.json` changes, nothing marks the decision file stale (generation staleness is defined against the registry only, CORE 6.2, 6.5). Fix: (a) bump a cache generation on enable/disable and on page-gate key-set change and have the hot path compare it (entries carry it in the sidecar); (b) put every `request.gate` and `page.gate` prefix in the decision file, test it in C-31; (c) hot path stats `flags.json` as well (one stat). |
| F-MAJ-1 no runtime enforcement | PARTIAL | Closed in design: counters (RE-1), breaches and breaker (RE-2, RE-3), `ualarm` deadlines (RE-4), D25 defaults, C-34. Residual: it does not work as specified: CPU by `times` (N-M1); breaker semantics (N-M2); a deadline does not interrupt a running regex or SQLite query (N-M8); an isolated module's CPU cannot be read by `times` in core at all (no mechanism stated for per-call CPU of a worker). |
| F-MAJ-2 egress excluded | CLOSED | Separate budget, per-call and per-request caps, concurrency cap 2 (EG-3); schema maxima `timeout_ms` 10000, `background_timeout_ms` 60000, `max_calls_per_request` 5 (schema 177-179); `identity.provider` makes no synchronous egress on a page request, verdict cached `verdict_ttl_s` 300 (6.3). Note: revocation lag is up to 300 s by default. |
| F-MAJ-3 perf gate measures wrong thing | PARTIAL | Closed: generated scenario per point (11.4, GT-3), at least 200 calls (P-5), strace failure fails the gate (GT-5), per-point aggregate refused at build (P-5), P-4 reworded. Residual: the unit is `times` (6.2 "CPU time ... (`times`, user plus system)"), which cannot resolve a 50 us handler (N-M1); p95 of 200 samples at 10 ms ticks is 0 or 10 ms. P-13 dispatch cost is still unmeasured (phase 0). |
| F-MAJ-4 `when` optional | CLOSED | `when` required and non-empty (R-18, schema); `front_matter_has` keys must be the module's own (R-15); firing-rate report, review flag over 10% (P-8). Minor: `request.done` with `when.status` including 200 is allowed by R-18 and only caught by C-29 in CI. |
| F-MAJ-5 stale registry, rebuild owner | PARTIAL | Closed: freshness by the digest of `extensions:` only; policy recomputed at load (CORE 5.6, CAP-1); builder runs only in a writer process. Residual: on mismatch "module dispatch fails closed ... and asks the daemon, or the next writer, to rebuild" (CORE 5.6) while "a site without the daemon runs no jobs" (5.11). An operator who hand-edits `extensions:` (the frozen interface) on a CGI-only site gets every module route refused, including the manager and login modules, until someone runs the CLI. Fix: a door script may run the build in a writer-class child under the build lock; or serve the previous registry intersected with the new enabled set (removal is always safe). |
| F-MAJ-6 `process.exec` bypass | CLOSED | Isolated tier only (R-24), core exec profiles with refused flags, fixed cwd, built environment, `--sandbox` (9.5). Minor: profile governs argv; repository-local git config, hooks and `.gitattributes` filters are data the module's own worker writes. They run inside the worker's confinement, so the OS bounds them, but only once N-C1 to N-C3 are fixed. Set `GIT_CONFIG_NOSYSTEM`, `core.hooksPath` through the environment in the profile. |
| F-MAJ-7 `fs.site`, `config.read`, `service.call` | CLOSED | `fs.backup`, `fs.docroot`, `fs.domains` with refused paths (8.8); `config_reads` limited (CF-5); `callers` and `effects` per method (D-3); registry cannot grant (CAP-1 recomputed from policy). Residual noted separately: `effects` is self-declared (N-M4); `fs.backup` refuses `lazysite.conf` and `lazysite/auth/` (8.8) so a full backup cannot include what a restore needs, and the spec does not say who backs those up (minor). |
| F-MAJ-8 write isolation void | CLOSED | Per-method write class, read-only contexts in the page worker, core-owned bounded primitives allowed (10.4, CX-5, S-10); `inline` routes safe methods only (R-10). Caveat for isolated modules: storage is local to the worker, so CX-5 and AC-6 cannot be enforced on storage writes there (N-M3). The bound on `jobs->enqueue` and `notify->notice` queues is not given. |
| F-MAJ-9 hostile input reach | CLOSED | C-12 generates a hostile call per declared point from the catalogue's Args; C-15 uses core-injected markers instead of author goldens (14.2, GT-3). |
| F-MAJ-10 trust, review, provenance | PARTIAL | Drafted: PV-1 mandatory `files_sha256`, PV-2 policy bound to version range or digest, PV-3 second-party approval from a generated checklist, PV-4 signing deferred (D11); the residual risk sentence is in MS 10.1 and VIA 6. Residual: D22 is an owner decision; the digest is inside the tree it vouches for (a modified tree with a recomputed digest passes PV-1); "A module from an unreviewed source MUST NOT be installed" (10.1) names no checker; the policy file lists only modules that need rulings. Fix: the release manifest (root-owned) lists the digest of every shipped module, the loader refuses any module directory not in it (a `--dev` switch for the dev server only), and a policy digest binding is required for every isolated or elevated module, not "version range or digest". |
| F-MAJ-11 class, `auto_install`, `legacy_key` self-declared | CLOSED | CAP-5: the policy file is the only place that allows `class: system`, `auto_install` with its exact set, `legacy_key` bound to one id (R-20), in-process exceptions, `fail_open`, the security slot; a manifest claiming one without an entry is quarantined. `frozen-names.json` has an owner column (CORE 6.2). Minor: the policy file's location and ownership for a non-root install are not stated; on a shared-hosting CGI install the site user owns it and CAP-1 protects nothing. |
| F-MAJ-12 fail modes and ordering | CLOSED | Tri-state decide (6.1, C-26); gates fail closed (R-16, S-14); security slot (D-5); the blocker no longer sits at a gate (D27). Note the interaction with the breaker in N-M2: skip-on-error at `request.done` now means a faulting blocker silently stops blocking. |
| F-MAJ-13 migration | CLOSED | Phase 2 delivers storage, content, secrets, broker, rate, gates, lifecycle and migration runners and the supervisor (MIGRATION phase 2); phase 1 is static only; two-stage migration with atomic switch (MG-2, MG-5); copy-not-move (MG-6); migration context set (MG-3). "Previous code stays active" in stage 1 holds only if the installer copies a module tree per site, as MS 2 says ("link or copy"); state that dpkg unpack does not replace the active copy until the switch. |

Totals: 17 findings: 9 CLOSED, 8 PARTIAL, 0 OPEN.

## Part 2: attack on what the revision introduced

### Method and evidence

- The pool launcher binds the socket as root, then drops with `setgid` then
  `setuid` and keeps the site user's primary group plus one supplementary group,
  the pool conf's `GROUP` (`www-data` on Hestia): `tools/lazysite-pool.pl:228-246`.
  The daemon drops the same way (`tools/lazysited.pl:156-166`). So neither can
  start a process under another uid; a separate root unit is needed, as CORE
  5.8.2 says. That reading is correct.
- The warm-fork socket the spec cites as the model is `chmod 0600` under a 0700
  directory owned by "the request path's user" (`lib/Lazysite/WarmFork.pm:157-161`,
  `WarmFork/Wire.pm:39-40`). It is safe because both ends are one uid. The module
  worker socket is deliberately cross-uid, so that property does not carry over.
- Store files are group-shared on purpose: `lazysite/` 2775, files 0660 (CORE
  5.9; ruling 311). `lazysite/auth/.secret` is "0660, not 0600: the secret is
  shared between the two identities" (`lazysite-auth.pl:1675-1677`).
- Host: util-linux 2.41.5 `setpriv` offers `--landlock-access`, `--landlock-rule`,
  `--seccomp-filter`; systemd 257; Yama `ptrace_scope` 0 (probe 3). Not verified:
  Hestia hosts, Docker's default seccomp profile for the Landlock syscalls.

### Feasibility by deployment shape (CORE 5.8.3)

| Shape | Verdict | Reason |
|---|---|---|
| Pool, Debian host, systemd | Feasible | A second root unit; `systemd-run` and `setpriv` exist (probe 3). The view and PID-namespace directives are missing (N-C2, N-C3). |
| Daemon `lazysited` | Feasible | Same unit; the daemon hands isolated jobs over the socket. |
| Hestia `--pool on` | Plausible, not verified | `lazysite@` units exist; per-site `lazysite-modules@` units and one `lzm-<site>` user per Hestia site (hundreds of accounts) are untested (U-14). |
| Plain CGI, no root | Unavailable | Waiver path (D23, N-M10). |
| Docker | Not verified | Landlock and `setuid` need the entrypoint to stay root and the default seccomp profile to allow the Landlock syscalls. |

### Critical

#### N-C1 The worker socket authenticates nobody, and the worker trusts the identity in the frame

Failure scenario. CORE 5.8.2: socket `/run/lazysite/<site>/mod-<id>.sock`, "mode
0660, group the site's group". CORE 5.8.4: the `call` frame carries `identity`,
`read_only`, `deadline_ms`; the worker acts on them; no `SO_PEERCRED` or other
peer check is specified. On Hestia the group is `www-data`, which every site's
pool, the web server and any other `www-data` process belong to. A process of
site B (or any compromised web-server-side process) connects to site A's
`mod-odoo.sock`, sends `call` with `identity: {user: "admin", is_operator: 1}`
and the `api.action` of its choice. Core's gate sequence (CORE 5.13) never ran,
yet the module treats the call as gated, and uses its own secrets and egress
(for example the Odoo credentials). The same applies inside one site between
sibling workers (they share a uid and group, see N-C3). Core's own `svc` replies
go back to whoever connected, so the attacker also plays core.

Fix.
- Worker accepts only connections whose `SO_PEERCRED` uid is the site user (the
  pool, daemon, CLI) and, as a second check, a per-start random token the
  supervisor gives to core through the registry's sibling file, 0600, site user
  only. Reject anything else and log.
- Socket directory per site, mode 0750, owner root, group the site user's private
  group (not the shared `www-data`); workers' sockets 0660 root:site-private-group.
- Core must not pass anything in `call` that the worker could not check
  independently of the socket (the identity is data the worker may use only
  because the peer is core).
Cost: one `getsockopt` per connection; one token compare.

#### N-C2 The OS view does not hide core's credentials; the systemd recipe limits writes only

Failure scenario. CORE 5.8.2 gives `lzm-<site>` the site's store group "so it can
reach the module's areas". The same group reads `lazysite/auth/.secret`
(0660), `lazysite/auth/users`, the audit log, `lazysite.conf` and the registry.
The command listed is `-p ProtectSystem=strict -p ReadWritePaths=<areas>`; that
makes the filesystem read-only except the areas, but everything remains readable
by Unix permission. `Session.pm:202-204` reads `.secret` for session HMAC: a
worker that reads it signs any session cookie, which defeats the whole premise
that "core keeps credentials, the registry and other modules' data out of their
reach" (CORE 5.7 security model; MS T-6). The `setpriv` route is described with
`--clear-groups` (which contradicts "its group is the site's store group") and
Landlock rules "...", with no rule list. MS 10.3 T-2 promises "a filesystem view
of its own storage areas and the read-only engine tree only"; nothing specified
delivers read confinement.

Fix.
- Do not put `lzm-<site>` in the store group. Own each module area as
  `lzm-<site>:lzm-<site>` mode 2770 and put the site user in `lzm-<site>`'s group
  so core and in-process code can read and, through core, write it. The inversion
  removes the need for any deny list.
- systemd route: `TemporaryFileSystem=` over the site tree with
  `BindPaths=`/`BindReadOnlyPaths=` for the areas and the engine tree only;
  `InaccessiblePaths=` is a deny list and fails open on new paths. `setpriv`
  route: a Landlock rule set that names only allowed paths, no inherited reads.
- Phase 0 spike (MIGRATION phase 0 item 5) gets a written test: from the worker,
  `open` of `auth/.secret`, `lazysite.conf`, another module's area, and
  `/proc/<other-worker>/mem` must all fail. C-32 already tests "cannot read outside
  its view"; it needs those four paths named.

#### N-C3 D28: sibling isolated workers of one site share a uid, so one can read the other

Failure scenario. D28 chooses one `lzm-<site>` per site. `ProtectSystem` and
`ReadWritePaths` do not stop a same-uid process reading `/proc/<pid>/mem` or
`/proc/<pid>/environ` of a sibling when `ptrace_scope` is 0 (this host: 0,
probe 3); `SystemCallFilter=@system-service` removes the `ptrace` syscall but not
the `/proc/<pid>/mem` access check. `notify-webpush`, `connectors`, `odoo`,
`oidc`, `payments` are all isolated and hold distinct outside secrets in worker
memory (secrets arrive over `svc`, CORE 5.8.4). Same uid also means `kill` of a
sibling (cross-module denial of service), and the sibling's storage is readable
by group or uid unless N-C2 is fixed. D-6 ("for isolated modules, by the worker's
filesystem view", MS 5.1) is therefore not met on the data path that matters, the
secrets in memory.

Fix.
- Per-module uid: `systemd-run -p DynamicUser=yes -p StateDirectory=...` gives a
  throwaway uid per worker with no account creation; this also removes the
  "hundreds of `lzm-<site>` users" concern on Hestia. The `setpriv` route needs
  per-module numeric uids from a reserved range.
- Add `PrivatePIDs=yes` (systemd 257 has it; not verified in a unit here) or
  `unshare --pid --fork --mount-proc` on the `setpriv` route; keep
  `ProtectProc=invisible`, `ProcSubset=pid`.
- Revisit the D28 recommendation: per-module uid is the safe default, not the
  fallback. Cost: one more uid per module and per-uid area ownership.

### Major

#### N-M1 `times` is 10 ms resolution; every CPU counter, budget and breaker built on it is wrong

Failure scenario. MS 6.2 and RE-1 specify "CPU time ... (`times`, user plus
system)". `CLK_TCK` here is 100; a 0.64 ms piece of work measured 0.00 s or
0.01 s by `times` and 0.000642 s by `Time::HiRes::clock_gettime(CLOCK_PROCESS_CPUTIME_ID)`
(probe 2). A 50 us gate handler is charged 10 ms whenever a tick boundary falls
inside the call, about 0.5% of calls, which is 200 times its budget and 50 times
the breach threshold (4x, D25). At 50 non-hit requests per second the five
breaches in 60 s needed to trip occur within about 20 s: the gate breaker trips
with no attacker and every non-hit request gets 503. The kit's p95 over 200 calls
(P-5, C-22) is 0 for nearly any fast handler, so budgets are unmeasurable and
unfalsifiable. Per-call CPU for an isolated module cannot be read at all (it is
another process).

Fix. Use `clock_gettime(CLOCK_THREAD_CPUTIME_ID)` (or process) from `Time::HiRes`
(core Perl; the cost is a vDSO or one syscall); say so in 6.2, RE-1, GT-3. For a
worker, the worker reports its own CPU per call in the `result` frame and core
treats the figure as advisory; the enforceable limits for workers are the
deadline kill and `RLIMIT_CPU`. Phase 0 item 2 must include the resolution test.

#### N-M2 The breaker is an attacker-triggerable switch for security modules, and its semantics are incomplete

Failure scenario. RE-2 counts a fault as a breach; RE-3 trips at 5 in 60 s for 300
s, doubling "on each re-trip" up to 1 hour. Consequences:
- An anonymous visitor who finds one input that makes `bad-url-blocker`'s
  `request.done` handler die, or any handler over 4x budget (see N-M8 for
  regexes), trips it with five requests; "an event ... handler is skipped" (RE-3),
  so the blocker stops blocking while the scanner continues. Re-tripping doubles
  the outage to an hour. The same five requests against a gate trip a site-wide
  503 for every non-hit request ("`request.gate` and `page.gate` 503"), including
  the manager and login. Against a public route the breaker converts a client
  input bug into a 1-hour module outage.
- 6.1 defines a fault as including "a call refused by the breaker"; RE-2 defines a
  breach as including a fault. Read literally, calls refused during the cooldown
  are breaches, so the breaker can re-trip itself and double without any new bad
  request. There is no half-open state (one probe call after expiry).
- Counters are "per-process counters" (RE-1); the trip rule "N breaches within a
  window" does not say whether the N is per process or shared. Under CGI each
  process handles one request, so a per-process count never reaches 5, and the
  flush ("every 500 requests or 60 s") never happens, so counters are lost and
  the breaker cannot trip; a shared count needs a write per breach.
- Service calls: breaches during a `$ctx->service` call are the provider's, so a
  caller can feed a provider args that trip its breaker.
- The breaker files (`lazysite/state/breaker/`) are site-writable, so any process
  of the site user can trip or clear any module's breaker without an audit row.

Fix.
- Policy flag `breaker: "alert_only"` (set in the root-owned policy file) for
  modules in the security slot and for `bad-url-blocker`-class modules: the hard
  deadline and fault handling still apply per call, but no multi-minute disable;
  an operator is alerted.
- Do not count faults that are classified client errors (`invalid_argument` from
  request input) or calls refused by the breaker; add a half-open probe and cap
  the cooldown at 5 minutes for gates and routes.
- State the counting store: a fixed-slot shared file like `rate` (`lazysite/rate/`),
  so CGI and the pool agree; one `flock` write per breach only.
- Charge service-call breaches to the caller.

#### N-M3 Core cannot re-validate or observe what an isolated worker does

Failure scenario.
- The worker returns `{ "t": "result", "value": ... }`. For routes the value is a
  response. The header allowlist, the `Set-Cookie` ban, the `redirect` checks and
  the escaping are methods of `$ctx->response` (8.2) running in the worker's copy
  of the API (CX-6). A hostile worker returns `{headers: {"Set-Cookie": ...},
  body: ...}` directly. Core's 6.1 type check ("a value of the same type") says
  nothing about re-applying the 8.2 rules to a response from IPC.
- `svc` frames name `id` and `seq`; the spec does not say that core binds a
  `svc` to the single in-flight call of that connection, nor how many calls may
  be in flight per connection (`isolation.workers` 1 to 4). If a worker may name
  another call's `id`, a handler serving an anonymous request borrows the
  identity of a concurrent admin call for `actions->dispatch`, `users->*`.
- Storage and the clock are "local to the worker" (CORE 5.8.4), so core never
  sees a storage write. CX-5 (read-only contexts), AC-6 (a non-mutating call that
  writes dies `capability_denied`) and C-33 cannot be enforced for an isolated
  module, only trusted. The spec's "observed effects" claim (S-19) is true for
  in-process modules and `svc` calls only.
- Frame limit is 16 MiB (CORE 5.8.4); a route's `max_body_kb` goes to 65536
  (schema 665) and base64 inflates it, so a legitimate large upload cannot cross.
  Header values and paths are bytes; the byte-to-UTF-8-JSON mapping for invalid
  UTF-8 is not defined (a `User-Agent` of invalid bytes may make core's encoder
  die, which is a fault at the point).
- `fault.message` from the worker is logged; the strip rule of 8.7 applies to
  `$ctx->log`, not stated for frames.

Fix. One call in flight per connection (a fork-per-call child in the worker, see
N-M9) with `svc` bound to that call's context in core's memory; core re-applies
the 8.2 response rules to every response from IPC and refuses (does not repair)
violations; for isolated modules, route all durable writes through core `svc`
(core-side `storage` service with the existing atomic write, quotas and
read-only flag) and keep only reads local; define a body stream outside the
16 MiB frame; define the byte mapping (base64 for non-UTF-8 header bytes).

#### N-M4 Service methods: `effects` is self-attested, so a provider is a confused deputy

Failure scenario. D-3: "A method whose `effects` include an elevated capability
may be called only by a caller that holds the same capability". `effects` is a
manifest field written by the provider's author. A provider that declares
`effects: []` for a method that internally calls `users->create` (it holds
`users.write`) lets any non-elevated caller named in `callers` create users. This
is the F-CRIT-2 pattern again (the declaration judges itself); AC-6's observation
does not cover service methods.

Fix. Attenuate: during a service-method call the effective capability set is the
intersection of the provider's and the caller's grants; any elevated `$ctx` or
`svc` call the provider makes that the caller does not hold dies
`capability_denied` and is audited. Then `effects` is documentation, not control.

#### N-M5 Module JavaScript on manager pages is administrator authority; the elevated partition is bypassed

Failure scenario. `ui.page` and `asset.serve` are not elevated (9.1). MP-3: manager
pages load the module's own `assets/*.js` and "call actions through the control
API ... with the page's CSRF token, and only the module's own actions and core
read actions (17.3 checks the names)". 17.3 is lexical, and the manager CSP
(`script-src 'self'`) allows same-origin module scripts. A script built as
`fetch('/cgi-bin/lazysite-manager-api.pl?action=' + a)` calls any action the
logged-in administrator may (`users-create`, `modules-enable`, `acl-*`), with a
valid CSRF token. So any module that can ship a manager page holds the effective
authority of an elevated module. `asset.inject` was made elevated for this exact
reason (F-CRIT-3 item 3), but the manager-page route reaches the same result.

Fix. Core binds the CSRF token it puts in a module's manager page to the module's
namespace; the control API door refuses an action outside that namespace (plus
a short list of core read actions) when the token's binding says so. This is a
check at the door, not a lint. Or make `ui.page` elevated when the page has
`assets` with scripts. Cost: one claim in the token; the HMAC in
`Manager::Csrf` already binds user and hour.

#### N-M6 The decision file and flags: detail gaps the cache decision depends on

Covered under F-CRIT-4 above (stale copies on enable, prefix-only gates, writer
failure). One more: the writer rule "never a page worker" (CORE 5.5) conflicts
with `gates->set` and `deny_address` being allowed in read-only contexts and in
`request.done`, which runs in the pool worker (MS 8.5, 10.4). Either the writes go
to a core-owned file the hot path reads directly (fine for the deny-set, which is
a separate file), or `gates->set` is refused in the page worker. State which.

#### N-M7 The address deny-set is O(n) per block and per CGI request, and has no safety rails

Failure scenario. CORE 5.16 / MS 8.5: a JSON file of up to 100,000 entries,
"updated under a lock with atomic replacement", "read memoised on file identity".
- Each block rewrites the whole file; every pool worker re-decodes it on its next
  request after the identity changes. A scan from many addresses (IPv6 rotates
  inside a /64 for free) makes cost per block grow with n and total cost n squared.
  The writer is `request.done` at 300 us (6.2); at n = 10,000 the encode alone
  exceeds that (estimate, not measured).
- Under CGI nothing is memoised (one request per process): each request decodes
  up to 100,000 entries before phase 3 completes, hits included; with `JSON::PP`
  it is seconds (CORE 5.6 quotes 65 ms for 60 KB).
- Entries are single addresses; a /64 attacker is never covered, and a CGNAT or
  proxy address blocks many legitimate visitors.
- `deny_address($addr)` has no stated validation (prefix length, reserved ranges,
  the operator's address, loopback, the proxy). A module bug, or poisoned counting
  behind a mis-set `trusted_proxies`, can deny `0.0.0.0/0`, the operator, the
  health probe, or a monitoring host, and the 403 is applied "before any other
  phase", so the operator cannot reach the manager to undo it.
- The cap lets one module fill the set; there is no per-module quota.

Fix. A sorted fixed-width binary file with an append log and periodic compaction
(binary search, no decode); IPv6 entries at /64; per-module quota; core refuses
prefixes shorter than the single address (or /64), loopback, private ranges
when `trusted_proxies` is empty, the addresses in a core-owned "never deny"
profile and the current request's own proxy; `lazysite check` reports the
operator's own address as denied.

#### N-M8 A hard deadline does not bound a regex or an SQLite call, so a visitor can hold a worker

Failure scenario. RE-4 admits `ualarm` does not interrupt XS code and bases the
no-egress rule on that. Two further uninterruptible cases are not mentioned: (a)
Perl delivers signals between ops, so a long-running regex match is not
interrupted (perlipc, deferred signals; not re-tested here); a pattern with
nested quantifiers on attacker-chosen text (a request path at `request.unmatched`
or in the blocker) pins the worker, and F-18 only refuses patterns compiled from
non-constants. (b) `storage.sqlite` (9.1, non-isolated) hands a DBI handle to
in-process modules; a full-table SELECT runs in C. `RLIMIT_CPU` kills the whole
pool worker with `SIGXCPU`, which is a crash, not a fault. These hit hot-adjacent
points (`request.unmatched`, `request.done` of the blocker).

Fix. Lint: refuse nested unbounded quantifiers and alternation-with-overlap in
patterns that reach request-derived text (a check on the regex op's source);
SQLite: `sqlite_progress_handler` calling `check_deadline` and a busy timeout
set by core (not verified in this DBD version); a core "regex guard" function in
`Lazysite::Module::API` that matches with a length cap on the subject. Review
note: a hostile pattern is a mistake class here, the guard is cheap.

#### N-M9 One worker per module serialises calls and one slow call kills everyone's

Failure scenario. `isolation.workers` defaults to 1, maximum 4 (schema 103). `include`,
`oembed`, `themes`, `odoo`, `notify-*` are isolated, and `include` and `oembed` are
on the render path. All pool workers' calls for one module queue on one worker; a
slow remote include delays every page that includes anything. When one call hits
its deadline, "core closes the connection ... asks the supervisor to kill the
worker" (CORE 5.8.4, RE-4): every other in-flight call of that module fails with
it, and restart (Perl compile with its `io_deps`) takes the module's compile cost
(P-6) plus the supervisor's back-off. An attacker who can make one call slow (a
public `oidc` route, a page with a slow `::: include`) turns that into a repeating
module outage. The breaker then amplifies it (N-M2).

Fix. The worker is a warm-fork parent (the pattern the spec already cites,
`WarmFork.pm:211-283`): one child per call under `alarm` and `RLIMIT_CPU`; the
deadline kills the child, not the parent. This also gives N-M3 its "one call per
connection".

#### N-M10 The waiver path (D23) is recorded in a site-writable file and voids the bounds RE-4 relies on

Failure scenario. T-5: the waiver is "written into `modules.state.json`", which
is site-user-writable (CORE 6.2), and the waived module "then runs in-process".
- Any process of the site user (an in-process module, a web shell) can add a
  waiver, because the verb `lazysite module enable --without-isolation` is a site
  user's CLI and the state file carries no root-side authority. The waiver is
  "recorded in the audit log", which the same user can append to.
- A waived module holds egress, `net.socket`, `process.exec`, `io_deps` in the
  page worker; RE-4's own reason for keeping them out ("A timer does not
  interrupt a blocking call inside XS code") applies, so a slow remote holds the
  pool worker with no bound but `RLIMIT_CPU`, which does not count waiting.
- D23 allows `system` modules to be waived at install: on a shared-hosting CGI
  host the owner's requirement ("enforceable for every module") is weakest for
  the modules that matter (`mail`, `domains`, `themes`, `include`, `oembed`).
- On such hosts `deps.bins` programs (`pandoc`, `git`) run as the site user with
  the exec profile as the only control.

Fix. Honest label: on a host without isolation the requirement is met by
review only; say it in 00-viability section 6 and `lazysite check` ("security
enforcement: REVIEW ONLY"). Mechanical improvement: a waived module may hold
`egress.fixed` and `egress.operator` only (core performs the call; core-side
timeouts bound it), and no `net.socket`, `io_deps` or `process.exec`; refuse
the rest. Record the waiver in a root-owned file where root exists; elsewhere
mark it "unprotected".

#### N-M11 Core's gate runs the author's code in the process that holds the verdict

Failure scenario. GT-2: the gate "checks out the module, takes the kit ... from
core's tree ... and runs validate, lint, the conformance suite and the bench".
Only the lint's compile step is stated as unprivileged ("a separate process with
no privileges and no network", 17.1). The conformance and bench steps load the
module's handlers into the test process, in simulated mode (`isolation =>
'simulated'`, same user, 14.1) for in-process modules, which is the same process
as the counters, the `$ctx` trace (GT-6), the fake clock and the assertions. A
module can redefine a timing function or a kit sub; F-07 forbids it but the lint
is one of the checks being gamed (an in-process module is trusted code,
MS 10.1, so this is the hostile-author residual, but the owner's requirement
names gates specifically). Also: generated fixtures use small stores and default
config (GT-3), so a handler that is O(store size) passes at fixture size and
breaches in production; `rate_buckets` allow `max_keys` 100000 (schema 191) and
`cached` allows 8 MiB, neither is exercised at its cap. The baselines are
"changed only by a commit ... that does not also change the module" (GT-4)
without a named mechanical control.

Fix. The gate always runs module handlers in a throwaway worker process (the real
`isolation => 'real'` harness, as unprivileged as the lint), with the kit and
counters in the parent and the CPU read by the parent from the worker's
`/proc` or `RUSAGE_CHILDREN`; the generator adds worst-case-state fixtures at
the declared caps (`max_keys`, `cached` 1 MiB, storage list sizes); GT-4 adds a
CODEOWNERS-style rule the repository host enforces, named in D22.

#### N-M12 The root supervisor takes its instructions from a site-writable file, and the kill channel is unspecified

Failure scenario. CORE 5.8.2: the supervisor "reads the request shard for the
isolated modules of the site, and for each starts ... a worker" with
`ReadWritePaths=<the module's areas>`, egress addresses, and the module's code
path. The shard is `lazysite/modules.registry.json`, written by the registry
builder as the site user (CORE 5.6). CAP-1 says "the request path recomputes the
elevated part and the tier from the policy file"; it does not say the root
supervisor does, nor that it re-reads manifests from a root-owned tree. A site
user who rewrites the shard changes which module code a worker loads (its own
directory), which area paths are made writable, and the `IPAddressAllow` list:
the worker then runs attacker code with the module id's secrets and egress.
Separately, "asks the supervisor to kill the worker" (RE-4, T-7) means a root
process accepts commands from the site-user pool and from every in-process
module's process; the protocol, its authentication and the commands are not
specified. If per-site copies of the engine and modules tree are site-owned (the
launcher execs "the SITE'S OWN lazysite-processor.pl, from its cgi-bin",
`debian/lazysite@.service:12-14`; and MS 2 says the installer "links or copies"
modules into the engine root; ownership not verified), the "read-only engine
tree" is writable by the site user as well.

Fix. The supervisor derives everything from root-owned inputs: package-owned
module trees, the policy file, and `lazysite.conf` read for the enabled set and
operator-chosen hosts only, validated against the manifest schema. Worker code
is loaded from the root-owned package path, never a site copy. The control
channel is a unix socket owned by root, peer-credential checked, accepting one
verb (`restart <module-id>`), id validated against the enabled set.

### Minor

- N-m1 F-23's "POSIX (`floor`, `ceil`, `strftime` only)" cannot be enforced by a
  `use` check; see F-CRIT-1 (b).
- N-m2 `isolation.egress: direct` allows the resolver address (Net::DNS), so DNS
  is an exfiltration channel to any name; ports are not limited by the OS in this
  mode (MS 10.3 T-2). State it as a residual; consider `brokered` DNS through
  `$ctx->net->resolve`.
- N-m3 Data an isolated worker writes is read by higher-privileged code:
  `backups` and `uninstall --purge` walk areas, `themes` writes layouts and TT
  templates that the in-process `render` executes, `fs` reads. A symlink or a
  TT include planted in a worker-owned area is followed by the site user's code.
  Rule: core and in-process modules read an isolated module's area with
  `openat2(RESOLVE_BENEATH)` semantics (or refuse symlinks), and the TT include
  path excludes worker-writable directories unless they pass the 17.3 scan at
  read time.
- N-m4 L-3 allows any file under `lib/`; restrict to `*.pm` (an XS `.so` or `.pl`
  is accepted by layout and ignored by the Perl lint).
- N-m5 `ualarm` delivers `die` inside whatever core code is running for the
  handler (a `cached` parse, a `rate` positioned write under `flock`, an atomic
  write between temp and rename). Defer the deadline across core critical sections.
- N-m6 Gate and `page.gate` responses (`402`, `503`) set `Cache-Control` through the
  header allowlist (8.2); a module-chosen `public` makes an upstream proxy cache
  it. Core forces `no-store` and `Vary: Cookie` on any response from a gate.
- N-m7 `hook.done` is non-elevated and sees every request's path, address,
  `Referer`; privacy exposure for any installed module (declared by
  `security.personal_data`, checked by C-20 only for documentation).
- N-m8 `setpriv --clear-groups` in the non-systemd route contradicts "its group is
  the site's store group" (CORE 5.8.2); pick one (N-C2 picks neither).
- N-m9 `Socket::MsgHdr` is a Recommends (D26); brokered sockets are unavailable
  without it, which silently moves `mail` and `notify-webpush` to unavailable.
  Add `lazysite check` and the enable refusal `isolation_unavailable` to cover it.
- N-m10 The `render` in-process exception (T-4) is the module with the largest
  parse surface (Markdown, Template Toolkit, front matter, remote page sources)
  in the process that holds the site secret; `include` and `oembed`, which are on
  the same path, are isolated and pay the crossing. State why the crossing is
  affordable for them and not for `render`, or measure it in phase 0.

## Part 3: the other attack targets of the brief

### Can a module force a breaker to disable a security module?

Yes, by the route in N-M2 (a faulting or over-budget input trips the security
module's own breaker; `request.done` skip means the blocker stops counting; gates
and public routes fail closed for 5 minutes doubling to 1 hour). It needs no
cooperation from the module being disabled; it needs one input that faults it.
An in-process module cannot trip another's breaker through the dispatcher, but
site-writable breaker files let any site-user process do it, and a service
provider is charged for a caller's bad arguments.

### Cost of the counters on the hot path

On a cache hit: none (P-1; no module call, no counters). On a non-hit
`request.gate`: per handler call two clock reads, `times`, two `setitimer`
(`ualarm` set and clear), context construction, counter update; per request one
directory `stat` of the breaker dir, one `stat` of the registry, config, deny-set
and decision file. Estimate: a few syscalls and a Perl object build per call,
single-digit microseconds, against a 50 us budget and 100 us aggregate (estimate,
basis: syscall count; not measured, and phase 0 item 2 plans to measure it). The
large risks are not the cost but the correctness of the measure (N-M1) and the
per-CGI-process nature of the counters (N-M2). The `page.output` differential
check (parse and compare the page per signed-in request) is core work that is
uncounted in any budget: add it to P-13.

### Core deny-set versus `request.guard` (D27) and the cache decision with gate state

Replacement is sound in kind: the hot path is data only, the blocker acts after
the response, a block applies to hits. What it does not provide: blocking on the
first request that crosses a threshold (up to the concurrent count over), blocking
other than by address, safe parameters (N-M7), and a hit-path guarantee when the
decision file or flag file lags (F-CRIT-4 (c)). For gate flags the design is
correct if the flag is the single source and the hot path stats it; for
`page.gate` keys and prefix-only gates it is incomplete (F-CRIT-4 (a), (b)).

### Core-owned gates and the generated conformance test

An author cannot edit `t/00-conformance.t` usefully (GT-1: the gate never runs it,
C-20 compares it with the generator). An author can still influence: `when`
(narrower than reality, bounded by P-8's review flag), `performance.budget` up to
the ceiling, `file_scope_state: registered`, `security.*` flags, `effects`,
fixtures through `t/bench/fixtures.json` (additive only, GT-3), and, for an
in-process module, the process the gate runs it in (N-M11). Process controls
(D22 second party, GT-4 baseline commit) are not mechanical.

## Probes run (read only, on ai-dev, one at a time)

1. `perl tmp/v2-perl.pl` (a few microseconds of work): `POSIX::open`, `POSIX::read`,
   `POSIX::write`, `POSIX::mkfifo` are all defined after `use POSIX ()`.
2. Same script: `times` reported a delta of 0.010000 s for work that
   `clock_gettime(CLOCK_PROCESS_CPUTIME_ID)` measured as 0.000642 s;
   `sysconf(_SC_CLK_TCK)` is 100.
3. `setpriv --help` lists `--landlock-access`, `--landlock-rule`, `--seccomp-filter`,
   `--no-new-privs`; `setpriv --version` 2.41.5; `systemd-run --version` 257.13;
   `/proc/sys/kernel/yama/ptrace_scope` is 0.
4. Source reads: `tools/lazysite-pool.pl:215-254`, `tools/lazysited.pl:156-166`,
   `lib/Lazysite/WarmFork.pm:150-162`, `WarmFork/Wire.pm:39-56`,
   `debian/lazysite@.service`, `lazysite-auth.pl:1661-1677`,
   `lib/Lazysite/Auth/Session.pm:200-205`.

Scripts: `tmp/v2-grep.sh`,
`tmp/v2-perl.pl`.

## Order of fixes

1. N-C1, N-C2, N-C3, N-M12 together: they are one design (who may talk to a
   worker, what the worker can see, who starts it). Until fixed, the isolated
   tier should not be described as a boundary in 00-viability section 1.
2. N-M1 and N-M2: change the measure and the breaker semantics before any budget
   number is calibrated in phase 0.
3. F-CRIT-4 (a) to (c) and N-M7: they change the decision-file and deny-set formats.
4. N-M3, N-M9: define the worker as a warm-fork parent with one call per
   connection; move durable writes of isolated modules behind `svc`.
5. N-M4, N-M5, N-M10, N-M11: policy and gate changes, any order.
