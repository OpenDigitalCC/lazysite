# Verification of spec draft 3 against review 06

Verifier: independent, adversarial. Read in full: `00-viability.md`,
`spec/CORE.md`, `review/06`, `review/07`. Read in the parts the findings point
to: `spec/MODULE-SPEC.md` (sections 3.3, 6, 7, 8, 9, 10, 11, 14.2-14.3, 17),
`spec/MODULE-MAP.md` (isolated rows, section 7), `spec/MIGRATION.md` phase 0,
the manifest schema (`crypto_keys`, `isolation`). Checked against the lazysite
0.17.13 tree (read only) and two probes on this host (one script run twice; the systemd man page read). I did not re-run the
repository's check scripts (`tmp/spec-check.pl` and the others) and take their
results from review 07 section 7 as reported, not verified. "Not verified"
marks inference.

## Summary

1. Review 06 had 8 old PARTIALs and 25 new findings (3 critical, 12 major, 10 minor,
   plus the part-3 notes). Against the draft-3 text: of the 8 old PARTIALs, 6 are
   CLOSED, 2 PARTIAL (F-CRIT-1, F-MAJ-1), 0 OPEN. Of the 25 N-*
   rows, 23 are CLOSED in text and 2 PARTIAL (N-M2, N-M8), 0 OPEN. Nothing is
   claimed closed without text; several closures introduce the new defects below.
2. New findings in draft 3: 1 critical, 10 major, 14 minor.
3. Critical (V3-C1): the call child inherits the worker's listening socket and
   nothing kills its descendants, so a compromised call child can accept the next
   core connection. It then receives another caller's identity view, request and
   per-call token, and can issue `svc` calls under that caller's context. That
   defeats the property N-C1's fix rests on ("the token is useless outside that
   connection").
4. D36 (Docker with `SYS_ADMIN`) is a net loss as written: the whole container
   gains a capability and a seccomp profile for the sake of 15 modules, and the
   same isolation is reachable without it (V3-M2).
5. The cache-hit path gains new work in draft 3 (deny-set read, flags stat,
   generation compare, visitor-token filling). The token filling is the costly
   one: it disables the precompressed sidecar for any page with a form, which by
   a basis-labelled estimate roughly doubles the hit cost for those pages (V3-M5).
6. Per-call fork is not compatible with the spec's own budget model as written:
   the crossing is charged to no budget (P-13 does not list it), and measured on
   this host (load about 11, so an upper bound) a fork from a 20 MB parent costs
   about 4.3 ms median against "a few hundred microseconds" in CORE 5.8.4.
7. Proportionality: the isolated tier (15 modules) has become a second system, a
   small container runtime plus an RPC broker, two implementations of it (systemd
   and `setpriv`), and five root-owned files. Eight of the 15 isolated modules hold
   only core-performed egress and `secrets.own`, which the spec itself treats as
   safe enough to waive (T-5). Cuts are listed in section 5; they remove roughly
   a third of the draft-3 additions and no requirement of the owner's.
8. The CORE size target (20,000 lines) no longer has an honest margin: the
   draft-3 row (500 to 800 lines) is low by analogy with the repository's own
   supervisor code by a factor I estimate at 3 to 4.
9. The study host changed nothing: probe script `tmp/v4-fork.pl`, no root,
   nothing under `/srv/projects/lazysite/` touched.

## 1. Findings of review 06

Quotations are from draft 3. CORE = `spec/CORE.md`, MS = `spec/MODULE-SPEC.md`.

### 1.1 Old PARTIALs

| ID | Draft 2 | Draft 3 | Evidence and residual |
|---|---|---|---|
| F-CRIT-1 lint and `$ctx` bypassable | PARTIAL | **PARTIAL** | The two named defects are fixed: the undecidable claim is gone ("A method call on a lexical (`$x->m`) compiles to the same op whether `$x` holds an object or a class name, so the lint does not claim to classify it", MS 17.1) and POSIX is by function ("any other `POSIX::` call ... is refused by the optree walk, which sees every `entersub` of a named function", F-23). The load-time repeat is stated (17.1). Residual: the cover given for the unclassified case does not cover it. 17.2 says the `CORE::GLOBAL` overrides "refuse ... a call whose calling package is under `Lazysite::Mod::`". A computed class (`my $c = join '::','IO','File'; $c->new($path)`) reaches `open` from inside `IO::File`, whose package is not `Lazysite::Mod::`, so the tripwire does not fire either. Second hole in the allowlist: F-23 lists `Digest::SHA` as pure, but `addfile($path)` opens a named file inside Digest::SHA (V3-m1). Both are "mistake" class for in-process modules and the spec says so honestly (10.1), so this stays PARTIAL, not worse |
| F-CRIT-2 gates self-attested | PARTIAL | **CLOSED** | GT-2: "Module handlers never run in the process that holds the kit's counters, trace or verdicts: the gate runs every module, in-process tier included, in a throwaway worker process ... reads its CPU from the parent". GT-3 worst-case fixtures at declared caps (C-35). GT-4: "The repository host enforces a code-owners rule ... and the gate job refuses a commit that changes a baseline and the module's tree together". `effects` now enforced (5.7). Caveat in V3-m9: the harness measures through an IPC-proxy `$ctx`, not the in-process one |
| F-CRIT-3 no-capability hooks | PARTIAL | **CLOSED** | Token exposure: RT-8 and `contributes.token_params` remove the values "from the access log and from every other module's request view"; `request.done` view has "`header('Referer')` undef" (MS 6.3). Module JS: "the page's CSRF token is minted by core bound to the user, the hour and **the module's namespace**" (MP-3) and Fetch Metadata refusal (MP-2). Caveat: the log admits "Which current flows carry a token in the path is not verified"; a flow that carries a token in the path without declaring `path_token` still reaches `request.unmatched` handlers |
| F-CRIT-4 hot path order, cache vs gates | PARTIAL | **CLOSED** (one new bypass, V3-M3) | (a) gate generation: "a cache entry whose sidecar `gate_generation` differs from the decision file's: fall through" (HP-4), bumped on enable, disable, upgrade, key-set and prefix change (CORE 5.15). (b) "every `request.gate` hook's `when.path_prefix`" is in the decision file (HP-3). (c) writer protocol "removes the decision file, changes the input, writes the new decision file", missing file or `flags identity` mismatch means no hit (HP-2). Residual in V3-M3 (the web server serves cache files itself) and V3-m6 (a failed writer leaves the site hit-less until a writer runs) |
| F-MAJ-1 no runtime enforcement | PARTIAL | **PARTIAL** | In-process: closed (thread clock, windows, deadline with deferral, RE-1 to RE-6). Not closed: (i) for an isolated module the CPU budget is not enforced at all at run time: "`cpu_us` ... is advisory: core records it ... and core never trusts it for a breach. The enforceable bounds for workers are the deadline kill, `RLIMIT_CPU` and the worker unit's cgroup CPU accounting" (CORE 5.8.4), and cgroup `cpu.stat` is "read by core per window for `lazysite check`". The owner's requirement names per-hook cost budgets enforceable per module; for 15 modules the enforceable bound is the 100 ms to 30 s deadline. (ii) in-process regex: "a regex match is bounded only by F-24 and Perl's super-linear cache" (RE-6), and F-24 does not lint overlapping alternation (stated in review 07 N-M8 row). (iii) one `ITIMER_REAL` shared by `ualarm`, `WarmFork`'s `alarm $REQUEST_TIMEOUT` (`WarmFork.pm:283`) and the call child's `alarm`; no deadline stack is specified (V3-m8) |
| F-MAJ-3 perf gate measures wrong thing | PARTIAL | **CLOSED** | MS 6.2: "measured with the thread CPU clock (`clock_gettime(CLOCK_THREAD_CPUTIME_ID`)"; P-5, 11.4 use it; P-13 now lists the differential check, visitor-token filling and the sanitiser. P-13 still omits the isolation crossing (V3-M6) |
| F-MAJ-5 stale registry | PARTIAL | **CLOSED** | CORE 5.6: "a page request dispatches with the previous registry intersected with the new enabled set ... a writer-class request ... runs the builder under the build lock before it dispatches". Residual V3-m5: freshness is the `extensions:` digest only, so a manifest or code change under an unchanged enabled set is not noticed |
| F-MAJ-10 trust, review, provenance | PARTIAL | **CLOSED on hosts with root, conditional on D35** | CORE 5.8.5: "The loader and the supervisor load module code only from a directory the release manifest lists with a matching digest"; PV-2: "an entry for an isolated or elevated module binds to a digest". The digest-inside-its-own-tree flaw is fixed for post-install tampering. Not a provenance control against a hostile commit: the manifest ships in the same package as the module, so approval remains PV-3 and D22 (process). Without root the policy file and manifest are site-owned and the spec says "review only" (MS 10.1). Downgrade residual: V3-m4 |

### 1.2 Residuals the log marks on items I had CLOSED

| ID | Draft 3 | Evidence |
|---|---|---|
| F-MAJ-2 revocation lag 300 s | REJECTED change, **agreed** | Cached verdict is the stated trade-off (MS 6.3 `identity.provider`), schema caps it |
| F-MAJ-4 `request.done` with 2xx | CLOSED | R-18: "a `status` list holding a 2xx value needs a `done_all` entry ... in the policy file"; MAP 7: `done_all`: none |
| F-MAJ-6 git local config | CLOSED | MS 9.5: `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, `core.hooksPath=/dev/null`, `core.fsmonitor=false` |
| F-MAJ-7 backing up `lazysite.conf` and `auth/` | CLOSED | MS 8.8 `fs('backup')->core_bundle($dest_rel)` |
| F-MAJ-8 isolated storage, queue bounds | CLOSED | CORE 5.8.4 storage over `svc`; MS 10.4 caps of 1,000 jobs and 1,000 notices per module ("proposed"); the cap itself is a DoS lever, V3-m10 |
| F-MAJ-11 policy file owner without root | CLOSED | MS 10.1, CORE 5.8.3 "security enforcement: review only" |
| F-MAJ-12 faulting blocker stops blocking | CLOSED | RE-5, MAP 7 `breaker: "alert_only"` for `bad-url-blocker` |
| F-MAJ-13 previous code active in stage 1 | CLOSED | CORE 5.8.5 versioned root-owned directories, pruned only when no state file names them |

### 1.3 New findings of review 06

| ID | Draft 3 | Evidence and residual |
|---|---|---|
| N-C1 socket authenticates nobody | **CLOSED in text; defeated by V3-C1** | Socket "owned by the site user, mode 0600", directory `root:root 0711`, inherited descriptor, `SO_PEERCRED` on every connection, "A 16-byte per-call token binds `svc` frames", "authority from the context core holds, never from the frame" (CORE 5.8.2, 5.8.4). Cross-uid and cross-site access is genuinely closed. Within a module the token binding fails because the call child inherits the listener |
| N-C2 OS view hides nothing | **CLOSED in text** | "The worker is in no group of the site. It owns no file in the site tree"; `RootDirectory=` empty with read-only binds (CORE 5.8.2). Phase-0 item 5 lists the four required denials. Not run (no root), as the log says |
| N-C3 sibling uid sharing | **CLOSED in text** (scale defect V3-M4) | D29: one uid per module and site, `PrivatePIDs`. Verified here: `systemd.exec(5)` on this host gives the `DynamicUser` range as 61184 to 65519 (4,336 uids), which bounds the whole host |
| N-M1 `times` resolution | **CLOSED** | RE-1 uses `CLOCK_MONOTONIC` and `CLOCK_THREAD_CPUTIME_ID`, with the measured 0.13 us and 2.1 us per read |
| N-M2 breaker as attacker switch | **PARTIAL** | Gates and the security slot are fixed (RE-5); faults exclude refusals and request-input errors; half-open exists; counters are shared (CORE 5.17). Two defects remain: V3-M7 (busy answers count as faults; the half-open probe can be captured) |
| N-M3 core cannot re-validate | **CLOSED** | "a response is a descriptor ... core applies the MODULE-SPEC 8.2 rules ... and refuses (does not repair)"; one call per connection; body streams; `$b64` mapping (CORE 5.8.4) |
| N-M4 `effects` self-attested | **CLOSED** | "core limits the provider's context to the method's declared `effects` ... A `$ctx` call outside that set dies `capability_denied`" (CORE 5.7); R-26, R-27 both sides |
| N-M5 module JS holds admin authority | **CLOSED** (minor residual V3-m11) | MP-3 as above; CORE 5.13 step 8 admits "only that module's actions and core's read actions". "Core read actions" are not enumerated |
| N-M6 decision file and flags | **CLOSED** | `gates->set` refused in a read-only context; `deny_address` writes the journal only (CORE 5.15) |
| N-M7 deny-set | **CLOSED** | Binary `deny.idx` plus 256-record `deny.log`, binary search, `/32` and `/64` only, refusal list, quotas, audited, `lazysite gates allow` (CORE 5.16). Cheaper alternative in section 5 |
| N-M8 deadline vs regex and SQLite | **PARTIAL** | SQLite closed (`sqlite_progress_handler`, MS 8.4 and RE-6). Regex: lint only (see F-MAJ-1 (ii)) |
| N-M9 one worker serialises | **CLOSED** | "one forked call child per call, at most `isolation.max_concurrent`" (CORE 5.8.4). Cost and DoS properties in V3-M6, V3-M7 |
| N-M10 waiver file | **CLOSED** | T-5: waiver "in the root-owned `/etc/lazysite/waivers/<site>.json` ... A waiver in any site-writable file is ignored"; waived set limited to core-performed egress and `secrets.own` |
| N-M11 gate runs author code beside verdict | **CLOSED** | GT-2, GT-3, C-35 |
| N-M12 supervisor instructed by a site-writable file | **CLOSED in text, with defects** | Root-owned `/etc/lazysite/modworkers/<site>.json` written only by `--sync` from root-owned manifests and policy; control socket "exactly two verbs" (CORE 5.8.2). Defects: V3-M8 (root reads untrusted files), V3-m3 (host to address allowlist) |
| N-m1 POSIX by function | CLOSED | F-23 |
| N-m2 `direct` DNS | CLOSED | schema `isolation.dns` default `brokered`; residual stated (T-2) |
| N-m3 worker-written data read by privileged code | CLOSED | Areas owned by the site user and written by core; no-follow reads; `templates` scanned at write (CORE 5.9) |
| N-m4 L-3 | CLOSED | `*.pm` only (MS 2 L-3, per log; not re-read) |
| N-m5 `ualarm` in critical sections | CLOSED | RE-6 deferral. Shared timer defect in V3-m8 |
| N-m6 gate responses cacheable upstream | CLOSED | "Gate responses are served with `Cache-Control: no-store` and `Vary: Cookie` set by core" (CORE 5.16). Not extended to visitor-token pages, V3-M5 |
| N-m7 `hook.done` privacy | CLOSED | `request.done` view without tokens and `Referer` |
| N-m8 `--clear-groups` contradiction | CLOSED | no store group |
| N-m9 `Socket::MsgHdr` | CLOSED | enable refusal `isolation_unavailable` (CORE 5.8.2) |
| N-m10 `render` exception | CLOSED | T-4 gives the reason (crossing once per cache fill for `include` and `oembed`, per page for `render`) and a withdrawal condition. The reason is weaker than stated: see V3-M6, and section 5 on removing the need |

Totals. Old PARTIAL, 8 rows: CLOSED F-CRIT-2, F-CRIT-3, F-CRIT-4, F-MAJ-3, F-MAJ-5,
F-MAJ-10 (6); PARTIAL F-CRIT-1, F-MAJ-1 (2). N-* 25 rows (3 C, 12 M, 10 m): 23
CLOSED in text, 2 PARTIAL (N-M2, N-M8), 0 OPEN. Rows marked "closed in text with
defects" (N-C1, N-C3, N-M12) are counted CLOSED because the text answers the
finding; the defects are new findings.

## 2. New findings introduced by draft 3

### Critical

#### V3-C1 The call child inherits the listening socket and nothing bounds its descendants

Scenario. CORE 5.8.4: the worker parent "accepts, checks the peer, forks a
**call child** for the connection and goes back to `accept`". The listener is an
inherited descriptor (5.8.2). A forked child keeps every descriptor of its
parent, so the call child holds the listening socket. The spec does not say it
closes it. The parent kills a child at the deadline with `SIGKILL`, "same uid",
which ends that child only. Attack, needing code execution inside one call child
of module M (the exact event the tier exists for, for example a parser defect in
`oembed` on remote content):

1. The compromised child forks a grandchild (the seccomp set `@system-service`
   allows `fork`; `RLIMIT_NPROC` is per uid, not zero) and calls `accept` on the
   inherited listener in a loop. The deadline kill ends the child, not the
   grandchild.
2. The next core connection to M may be accepted by the grandchild instead of
   the parent. The `call` frame carries the request view, the identity view, the
   module's config values and the per-call `token` for that call (CORE 5.8.4). If
   that call is an admin's `api.action` or an `identity.provider` call, the
   grandchild holds the admin's context and valid token, and issues `svc`
   requests that core authorises "from the context it holds" - that is, as that
   admin, within M's capabilities. For `domains` (`acl.write`,
   `config.write_core`, `fs.domains`), `history` (`content.write`), `oidc` and
   `odoo` (`identity.provide`) and `payments` (`caps.define`) that is the
   authority the elevated policy entry was written to confine to its own
   actions.
3. It persists across calls (the parent never learns of it) until the worker
   unit is restarted.

This reverses the guarantee in C-32 and T-6 ("the token is useless outside that
connection and after the call").

Fix, all cheap:
- the call child closes the listening descriptor and the control descriptors
  immediately after `fork`, before reading anything;
- the worker unit uses `KillMode=control-group` and the parent kills the call by
  cgroup (`cgroup.kill` where available) or by process group with
  `PR_SET_CHILD_SUBREAPER` in the parent, not by pid;
- seccomp for the call child denies `fork`, `clone` (thread flags only) and
  `accept` unless the module's profile needs `process.exec`;
- C-32 gains the case "a call child that forks and accepts does not receive the
  next call".

### Major

#### V3-M1 Elevated isolated modules are described as bounded by the OS; they are bounded only in what they can reach directly

Scenario. `domains`, `history`, `odoo`, `oidc`, `payments`, `connectors` hold
elevated capabilities (`acl.write`, `config.write_core`, `fs.domains`,
`content.write`, `identity.provide`, `caps.define`; MAP section 2) and are in the
isolated tier. 00-viability section 1 and CORE 7 say isolated modules "are
bounded by the operating system". What the OS bounds is direct file, process and
network reach. Every elevated capability is exercised through `svc` with the
module's full grant, so a compromised `oidc` call child can ask core to start a
session for any user, a compromised `domains` child can rewrite ACL rules,
whatever the OS view. Nothing in the spec states that `provider_session->start`
is accepted only inside an `identity.provider` `on` call, or that `acl->set_rule`
is accepted only inside the module's own action calls with the caller's gates
passed.

Fix. (1) State the real bound in 10.1 and 00-viability: "an isolated elevated
module can do anything its elevated grants allow". (2) Make each elevated `svc`
call valid only in the call kinds that legitimately use it, recorded per
capability (for example `identity.provide` only in `identity.provider`
handlers; `acl.write` and `config.write_core` only in `api.action` calls whose
gate sequence passed), and refuse otherwise as `capability_denied`. This is a
table in core, not code in modules.

#### V3-M2 D36: `--cap-add SYS_ADMIN` in Docker is a net loss

Scenario. D36 and CORE 5.8.3: in a container, isolated modules are refused until
the operator runs with `--cap-add SYS_ADMIN` and "a seccomp profile allowing
`unshare`, `landlock_*`". A container-wide seccomp profile applies to every
process in the container, including the web-facing pool, so the same profile
that lets the supervisor create namespaces lets a compromised page worker create
user and mount namespaces too, which is the largest local-kernel attack surface
Docker's default profile removes. `SYS_ADMIN` itself also stays in the container's
bounding set. The gain is isolation for 15 modules; the cost is weaker
confinement for every module and for core. Not verified: the exact calls the
"lazysite profile" would allow (it is not written).

The spec does not need `SYS_ADMIN`. What each mechanism needs: a uid per module
needs `CAP_SETUID` and `CAP_SETGID` (in Docker's default set); Landlock needs no
capability; a seccomp filter that refuses `socket` for every family but
`AF_UNIX` gives network `none` and `brokered` without `unshare --net`; distinct
uids already deny `/proc/<pid>/mem`, `environ`, `kill` and `ptrace` across
modules, so the PID namespace adds listing only. Only `direct` egress (address
allowlist) and the PID namespace need `SYS_ADMIN`.

Fix. Define the container shape as uid + Landlock + a per-process seccomp filter
installed by the supervisor on the worker only (not a container profile), no
`SYS_ADMIN`, `direct` unavailable (as already stated). Reverse D36 to that.
Cost: Landlock under Docker's default seccomp is unverified (phase 0 item 5
already tests it); if it fails, containers refuse isolated modules, which is the
honest default.

#### V3-M3 The web server serves cache files itself, outside every hot-path rule

Scenario. The front-end contract item 1 (`docs/reference/webserver-wiring.md:66-70`)
is "Serve existing files directly"; only `index.html` is excluded. The page cache
is `foo.html` "next to their `.md` source"
(`docs/architecture/performance.md:117-124`). Not verified: how the processor
treats a request for `/foo.html` today. If the web server finds `foo.html` it
answers with no core involvement: no address deny-set (HP-1), no gate flag or
`request.gate` prefix (HP-3), no gate-generation compare (HP-4), and a page with
visitor-token placeholders (HP-5) is sent with the raw
`@@lzs-vt:<form>:<render nonce>@@` text and the render nonce. CORE 5.2 and 5.15
promise these rules "to cache hits"; they hold only for the URL the page is
published under. "Nothing added to nginx" (PR-5) forbids closing it in the server
config.

Fix. Either write the cache outside the document root (`lazysite/cache/pages/`,
which the hot path already reads for the sidecar), or state that every cache
file under the docroot is unlinkable by the server (a deny rule in the
generated vhost templates, which the spec already generates), and add a
conformance case: GET `/foo.html` for a gated page returns the gate's answer.
Cost: one path change and a migration of existing caches (delete and let them
refill).

#### V3-M4 One `DynamicUser` and one resident worker per module per site does not scale to the stated hosts

Scenario. D29 uses `DynamicUser=` "which allocates a uid per unit name ... with
no account to create". Verified on this host: dynamic users come from "the
UID/GID range 61184...65519" (`systemd.exec(5)`), 4,336 ids for the whole host,
recycled when the unit ends. A Hestia host with 300 sites each enabling the 15
isolated modules needs 4,500 ids. The spec's other half: nothing says workers are
started on demand and stopped when idle (CORE 5.8.2 says "Restart with back-off
on exit"; the `setpriv` route "execs the worker with it open"). A resident Perl
parent that preloaded its module costs real RSS (the schema caps the delta at
4,096 KB but a Perl interpreter with core libs is a floor of the order of 10 to
20 MB; my probe used 20 MB, an estimate of the floor, not measured on a lazysite
worker). 15 workers per site is about 150 to 300 MB per site against today's
about 43 MB per site (03 summary 6, as cited in 00-viability section 4). Not
addressed anywhere: per-site limits, idle exit, memory per worker.

Fix. Socket-activated, idle-exit workers (systemd already does the first; add
`RuntimeMaxSec` or a 60 s idle exit in the parent) and a stated worst case: ids
and memory for N sites times M enabled isolated modules; a root-owned per-site
allowlist of isolated modules the host admin permits (default: none), checked by
`--sync`, so a tenant cannot start workers the host did not plan for.

#### V3-M5 Visitor tokens put a per-serve cost on the hit path and leave caching undefined

Scenario. CORE 5.15 HP-5 and 5.16: a page with `vt` "is served with the
placeholders filled, uncompressed or compressed on the fly, never from the
precompressed sidecar body"; per placeholder "one HMAC and one 16-byte random
read". Costs, by the spec's figures: pooled hit "0.4-0.5 ms mean" (MS 6.2
basis). Filling is a body scan plus HMAC and random per form, microseconds; the
loss of the precompressed body is the cost: gzip of a page on every request. By
a basis-labelled estimate (zlib level 6 compresses of the order of tens of MB/s;
not measured here), a 30 KB page is about 0.3 to 1 ms, so a contact or login-
adjacent page costs about two to three times a plain hit. Under CGI the same.

Correctness gaps in the same mechanism:
- no `Cache-Control`, `ETag` or `Vary` rule is given for a filled page (grep of
  the spec: `no-store` appears only for gate responses). A 304 on the
  sidecar's ETag lets a browser keep an old body with an expired token (form
  returns 403 after `max_age_s`); a shared cache in front gives every visitor
  the same token, breaking `single_use`.
- the token is bound to host, form and time but not to the visitor, so it is not
  a bot barrier (any client fetches one from the page, cheaply), and `single_use`
  can be defeated: the spent set is "a fixed-slot core file ... a slot collision
  can forget a nonce"; an attacker who holds a spent token fetches tokens until
  one collides with its slot, then replays it once. What the mechanism does give
  is the Origin and Fetch Metadata check, which is the real CSRF control.

Fix. Drop the per-serve nonce, `single_use` and `min_age_s`. Use a token that
is the same for everyone for a time bucket: `HMAC(key, host|form_id|bucket)` with
hourly buckets, verified for the current and previous bucket, baked into the
cached page at render (page `ttl` capped at the bucket for pages with a form).
Then the hit path is unchanged, the sidecar stays precompressed, there is no
spent-set file, no HP-5, no placeholder text in cache files. Rate limiting and
honeypots (already in the spec) carry the bot control. State in RT-3 that the
token is a freshness and origin check, not a per-visitor secret, and that a
public route must not act on ambient identity.

#### V3-M6 The isolation crossing is charged to no budget, and its cost is larger than the spec's figure

Scenario. CORE 5.8.4: "Cost: one connection, one fork and the frames per call,
plus one round trip per `svc` (estimate: a few hundred microseconds per call;
not measured)". Probe `tmp/v4-fork.pl` (200 iterations, nice 19, host load
average about 11, so an upper bound): fork, touch one page, exit and wait with a
20 MB parent: median 4.3 ms, p95 5.3 ms (two runs: 4.29 and 4.27 ms); a framed
JSON round trip over a socketpair with `JSON::PP`: median 0.29 to 0.37 ms. So
the round trip matches the spec's figure and the fork does not. An idle host
would be lower; the order is still about 1 ms or more per call, plus one round
trip per storage or secret access.

Effects:
- P-13 lists dispatch, `page.output`, visitor-token filling and the sanitiser as
  core budgets (MS 11.2), not the crossing. Isolated handlers are judged on
  advisory `cpu_us`, so a page with ten `::: include` blocks pays ten forks (tens
  of milliseconds, against the warm miss of 12.6 ms in MS 6.2's basis) and no
  budget sees it. `odoo` contributes `page.source` and `template.var` (warm, 2 ms
  ceiling each, aggregate 5 ms); each is one crossing.
- T-4 argues `include` and `oembed` can pay the crossing "once per cache fill".
  That holds for the page cache, not for a page with a TTL of zero or per-viewer
  output, and not for a cold cache after a deploy (gate generation bump).

Fix. Add the crossing to P-13 with a wall-time ceiling per call (for example
2 ms p95, proposed, calibrated in phase 0), judge it per window like the CPU
budget, count it per page in `Server-Timing`, and let the registry builder refuse
an isolated module on `markdown.block` or `template.var` without a declared
per-page call cap. Section 5 removes most of the need.

#### V3-M7 A busy worker counts as a fault, so two slow public requests can trip a module and keep it tripped

Scenario. CORE 5.8.4: a connection over `max_concurrent` (default 2, maximum 8)
"is answered at once with `{ "t": "busy" }`, which core turns into
`service_unavailable`". RE-3 lists what is not a fault: refusals, declines,
request-input `invalid_argument`, `egress_*` dies, and "a call refused while a
breaker is open"; `service_unavailable` (CX-4) is not listed, so it is "a die
that is not one of the classified outcomes", a fault. Chain:
1. An anonymous client opens two requests to a public route of an isolated
   module whose handler waits on egress (`oidc` callback, `payments` webhook,
   `include`), holding both slots for up to the egress timeout.
2. Every other call to that module (an admin action, `identity.provider` for
   signed-in users of `odoo` or `oidc`, the same route for real users) is
   answered `busy` and counted as a fault. Ten faults at 50% opens the breaker
   (RE-4) for 60 s, doubling to 300 s on each re-open.
3. The half-open probe is "the next single call": the attacker's next request is
   the probe, it is slow or faulty, the breaker re-opens at the doubled
   cooldown. One request per five minutes keeps the module off. For
   `identity.provider` (RE-5) the effect is "not signed in" for requests whose
   verdict has expired, with no breaker involved.

Fix. `busy` and `service_unavailable` from the worker are not faults; reserve
slots by caller class (at least one slot held for identity, gate and
authenticated calls, public routes limited to `max_concurrent - 1`); the
half-open probe is chosen by core (a health call or the first call after the
cooldown from an authenticated caller), not "the next request"; cap total open
time per hour and alert.

#### V3-M8 The root sync step parses site-controlled files as root, and nothing says it drops privilege to read them

Scenario. CORE 5.8.2: `--sync` "(1) reads the site's enabled set from the
site-writable registry and `lazysite.conf` as untrusted nominations ... (4) takes
operator-chosen host names from the declared config keys only". It runs as root,
triggered by a path unit "watching the site's registry" or a 10 s poll. The
spec says the data is untrusted but not how it is read. Root opening a path in a
site-writable tree has the usual defects: a symlink in place of
`lazysite.conf` or the registry, a FIFO that blocks the step for every
site if the units share a process, a very large file, a parser fed hostile
JSON, and error messages that echo file content to a root-readable log. The site
user can also trigger the step at will by rewriting the registry (every touch
runs a parse and a DNS resolution as root; no rate limit is stated).

Fix. Specify: the sync forks, drops to the site uid (the supervisor knows it
from the root-owned site table), opens with `O_NOFOLLOW`, regular files only,
size cap 1 MiB, decodes there, and hands the validated nomination (a list of ids
and host strings matching a strict pattern) back over a pipe; the resolver runs
in root only for names that passed. Rate-limit syncs per site (for example one
per 10 s with coalescing). Say where the site to uid mapping comes from
(root-owned, not derived from the site directory's owner).

#### V3-M9 Faulted, busy or breaker-degraded renders can be written to the shared page cache

Scenario. Degraded behaviour: `markdown.block` "fail_call (the block renders an
error notice in place)", RE-4 "a block or page variable renders its error
marker", busy workers as above. P-9 says per-viewer output and gate-keyed pages
are never cached; nothing says a page rendered while a handler faulted or was
refused is not cached. `include` and `oembed` output is "baked into the page
cache" (T-4). A visitor (or plain load) that causes `busy` or an open breaker
during a page miss gets the error notice baked into `foo.html` until the source
changes or `ttl:` expires. Existing code did not have this exposure because
nothing in the render path could be refused by a breaker.

Fix. `render` marks a render "degraded" when any handler on it faulted, was
refused (busy, breaker, egress failure) or timed out; a degraded page is served
and never written to the shared cache (or written with a TTL of 60 s). Add to
C-25 and C-34.

#### V3-M10 No ceiling on the hit path as a whole

Scenario (performance, see section 3 for the figures). HP-1 to HP-5 add, per
hit: deny-set lookup, `flags.json` stat, decision-file prefix scan (linear over
every governed prefix, every set flag and every `request.gate` prefix; the
format is "line format", so a linear scan is implied), sidecar generation
compare, placeholder fill. No requirement states a ceiling for the hit path as a
whole (the 1,500-line target is for code, not time), and the 0.4 to 0.5 ms hit is
the number the viability verdict rests on. P-1 and C-29 test "zero module calls",
not "hit within budget".

Fix. Put one number in P-1 (the hit-path CPU p95 on the reference page, for
example not more than 1.2 times today's pooled hit, proposed) and make C-29 and
the bench gate it with every mechanism enabled (a deny-set at 100,000 entries,
ten `request.gate` prefixes, one form page).

### Minor

- **V3-m1** `Digest::SHA` in F-23's pure list has `addfile($path)` (opens a named
  file) and the method form is an unclassified lexical call. Allow the functional
  `sha*_hex` and `sha*_base64` only, and refuse the constant method name
  `addfile` in the optree walk.
- **V3-m2** Visitor-token single-use and spent-set collisions: see V3-M5 (slot
  collisions allow a replay). Moot if V3-M5's fix is taken.
- **V3-m3** `--sync` resolves operator-chosen host names to the worker's
  `IPAddressAllow`. Nothing excludes loopback, link-local, private or metadata
  addresses (the in-process SSRF guard applies to `egress.content` only, EG-1).
  A site user can point a `direct` module's allowlist at `127.0.0.1` or
  `169.254.169.254`; ports are unrestricted in this mode. Apply the SSRF
  address classes in the sync step unless the policy file allows an entry.
- **V3-m4** The site's state file selects the module version and the release
  manifest lists "every module version" (CORE 5.8.5), so a site user can roll an
  isolated or in-process module back to an older listed, vulnerable version.
  PV-2 closes it for elevated and isolated modules (digest-bound); for the rest,
  add a root-owned `min_version` per module to the release manifest and refuse
  below it.
- **V3-m5** Registry freshness is the `extensions:` digest only (CORE 5.6), so
  a package upgrade that changes a manifest or tightens a capability under the
  same enabled set leaves the old shard in force. State that a
  `(module, version)` directory is write-once (the package build refuses a
  changed digest under an existing version), that the registry records the
  version of each module and that the request path compares versions with the
  state file (one stat), not digests (a per-process hash of the tree would add
  a cost on the CGI path, and 5.8.5 does not say how often the digest is
  computed).
- **V3-m6** A decision-file writer that fails after removing it leaves no hits
  "until the next writer, the daemon, or `lazysite check --repair`" (CORE 5.15).
  On a CGI-only site that is full-render cost for every page (today's CGI hit is
  210 ms CPU, CORE 5.15) for an unbounded time. Let the first non-page process
  that finds it missing rebuild it under the decision lock, or have the kernel
  schedule the rebuild as a `request.done`-time core task.
- **V3-m7** `request.done` fires for core refusals including `address_deny`
  (MS 6.3). A denied scanner at hundreds of requests per second runs module
  handlers in the pool for each refused request. Make `address_deny` refusals
  not fire `request.done`, or fire only core's own counters.
- **V3-m8** One `ITIMER_REAL`: core's per-call `ualarm` (RE-6), `WarmFork.pm:283`
  (`alarm $REQUEST_TIMEOUT`) and the call child's `alarm` (CORE 5.8.4) overwrite
  each other, and clearing the inner one cancels the outer. Specify a deadline
  stack in core (earliest deadline wins, one timer) and test nested deadlines in
  C-27.
- **V3-m9** The gate runs in-process modules behind an IPC proxy `$ctx`
  (GT-2: "in a throwaway worker process"), so the measured CPU includes proxy
  overhead that production in-process dispatch does not have, and the baseline
  is calibrated on the wrong object. Run the throwaway worker with the
  in-process context implementation (same code as the page worker), and keep the
  proxy only for isolated modules.
- **V3-m10** The 1,000-entry job and notice queues (MS 10.4) can be filled by an
  anonymous visitor through a public form that notifies (`notify->notice` from a
  public route), after which legitimate notices (payment failure, security
  alerts) are dropped. Reserve a share per `severity`, or count per source address
  with `rate`.
- **V3-m11** MP-3 lets a manager-page script call "core's read actions"; the list
  is not given (CORE 5.13 step 8). If it includes user, session, audit or config
  listing, any module with `ui.page` and `action.serve` reads that data as the
  administrator. Name the list in the policy file, exclude users, sessions, audit
  and secrets-adjacent reads.
- **V3-m12** Breaker slots "assigned at registry build" (CORE 5.17) are indexed
  by position; a process still holding the previous registry writes its deltas
  into a slot that now belongs to another module or point. Put the registry
  generation in the slot file header and in each slot, and ignore writes from a
  different generation.
- **V3-m13** `deny.log` and the "operator signed in during the last 7 days"
  list (CORE 5.16) are operator IP addresses held by core; list them under
  personal data in core's documentation (the module rule C-20 does not cover
  core).
- **V3-m14** The conformance check C-32 names `kill` and `ptrace` against
  siblings and the pool, but not against the supervisor, nor a connection to the
  control socket from a worker uid (the socket is owned by the site user, mode
  0600, so refused by permissions; add the case, one line).

## 3. Performance

Is any new mechanism on the cache-hit path? Yes, five, all in CORE 5.15 and 5.16.

| Mechanism | Per-hit cost, pool | Per-hit cost, CGI | Basis |
|---|---|---|---|
| HP-1 deny-set lookup | stat of `deny.idx` and `deny.log`, one read of up to 256 x 24 B = 6 KB, `rindex`; index memoised | `open`, up to 17 positioned reads on the index, one journal read | CORE 5.16 ("at most 17 reads ... one `open` and at most 18 small reads", estimate, phase 0 measures); roughly 5 to 10 us pool, 30 to 50 us CGI by syscall count (my estimate) |
| HP-2 `flags.json` identity | one `stat` | one `stat` | CORE 5.15 |
| HP-3 prefix scan | linear over governed prefixes, flag prefixes, every `request.gate` prefix | same, plus decision-file parse (the CGI hit parses it each request) | format is "line format"; cost grows with module count; not given |
| HP-4 generation compare | in-memory | in-memory | free |
| HP-5 visitor-token fill | scan, HMAC and random per placeholder, plus on-the-fly compression because the precompressed body is not used | same | CORE 5.16 gives "a few microseconds each"; compression not costed (V3-M5) |

Against the 0.4 to 0.5 ms pooled hit that the verdict rests on (00-viability
section 4), HP-1 to HP-4 are about 2% in the pool and a small fraction of
today's CGI hit; HP-5 is the only one that matters and V3-M5 removes it.

Also on the path outside hits, per non-hit request with a module call: the
shared breaker file costs one `stat` plus a positioned read (its mtime changes on
every flush, so the read happens on most requests), and under CGI one `flock`
write at the end of each request that called a module (CORE 5.17); on gates the
two clock reads, `ualarm` set and clear, context build and counters in 6.2's
single-digit-microsecond estimate against the 50 us hot ceiling. None of it is
measured; phase 0 item 2 lists each.

Per-call fork. Not compatible with the budgets as written (V3-M6): the crossing
is in no budget; the fork measured here is about 4.3 ms median under load 11 and
needs an idle-host re-run before it is quoted; the spec's own round-trip figure
holds. Isolated modules stay off `hot` points (T-3), so no hit path pays it;
signed-in `identity.provider` calls are verdict-cached; the cost lands on page
misses that carry isolated blocks or page sources and on every action served by
an isolated module (cold class: acceptable).

## 4. Attacks the brief listed, answered

| Question | Answer |
|---|---|
| Can a site-user process get the root step to grant itself something? | Not code, uid, paths or capabilities (CORE 5.8.2 takes those from root-owned manifests and policy; I found no path to change them). It can: choose which packaged isolated modules run (V3-M4), choose the addresses a `direct` module may reach (V3-m3), roll a module back to an older listed version (V3-m4), and make root parse its files (V3-M8). The control socket has two verbs, owner-only; a worker uid cannot open it |
| TOCTOU between registry digest and code directory | On a root host the code directories are root-owned and versioned, so replacing code after a check needs root. The real gap is the other direction: registry shard and code can diverge after a same-version replacement, because freshness ignores manifests (V3-m5). Without root there is no protection by design |
| Token theft or replay across modules | Across modules: no. Worker sockets are 0600 owned by the site user and the call child sees no other socket path; a call token is valid for one connection. Within one module: yes, V3-C1 |
| Core broker as confused deputy | Authority is taken from the context core holds, not the frame (good). The deputy risk is that elevated `svc` calls are valid in every call kind of the module (V3-M1). Provider-to-caller service calls are limited to `effects` (good) |
| Visitor token: fixation, cache poisoning, CSRF bypass | Fixation: nothing to fix, the token is not visitor-bound (V3-M5). Cache poisoning: typed text cannot carry the render nonce, so no; but the nonce sits in cache files the web server may serve (V3-M3), and degraded renders can be cached (V3-M9). CSRF: the check that works is Origin and Fetch Metadata; a token fetched by the attacker passes the MAC check, so the token is not CSRF protection for routes that use ambient identity. Origin `null` is refused (not the site's origin) |
| Module A using module B's `crypto` namespace | No in the specified API: the key id comes from the call context, not the argument; `$key` is the module's own declared name (schema `secret_name`). The weak point is `visitor_token->field($form_id)`: "the module's namespace or `<ns>-<rest>`" is not stated as enforced against the caller, so A could mint tokens for B's form; harmless since tokens are public, but enforce it |
| Binary deny-set | Sound; the cheaper alternative is in section 5. Poisoning: refusals list, quotas and TTL cap are specified; CGNAT blocks still catch innocent visitors, stated trade-off |
| Shared breaker slots: exhaust or poison | Slots are fixed per (module, point) so exhaustion is bounded; a client can open a breaker only by faults (V3-M7 shows how cheaply for isolated modules); stale-generation writes can poison (V3-m12); resets are audited |
| Release manifest D35 | Real control against post-install tampering and unlisted directories; not a provenance control; downgrade open (V3-m4) |
| Docker `SYS_ADMIN` | Net loss as written (V3-M2) |

## 5. Proportionality

Direction is right and the owner's requirement (security and performance
enforced for every module) is met by in-process checks, core-owned gates and
CI budgets for all 51 modules. The OS-isolation tier is the part that has grown
past what a small core carries. Plainly: complexity is now itself the main
risk, and it is concentrated in one place.

What the isolated tier now needs, all of it new in draft 2 or 3: a root
supervisor tool; a root `--sync` step; a path unit or poll; a control socket with
two verbs; five root-owned files (`modworkers/<site>.json`, `waivers/<site>.json`,
`modworker-ids`, the release manifest, the policy file) beside the exec profiles
and frozen names; two implementations of one confinement policy (systemd
`DynamicUser` and `setpriv` with Landlock, a BPF file and a uid registry); a
Docker variant; a four-frame IPC with token binding, streams, a base64 mapping,
response re-validation and a core-side `svc` implementation of every service; one
fork per call; a conformance check (C-32) whose cases cannot be run without
root. All of it is documented from `man` pages and none of it has run (review
07 section 8). The spec has about 190 numbered rules (R, F, C, S, P, RE, GT, T,
D) and 36 owner decisions across 5,300 lines of specification.

Size. CORE section 3's draft-3 row says 500 to 800 lines for the root sync
step and control channel, per-call children and IPC streams, core-side storage
for workers, visitor tokens and module keys, the binary deny-set and the
breaker slots. By the repository's own analogues (cited in that table:
`WarmFork` plus `Wire` 589 lines for fork-per-request alone; `lazysite-pool.pl`
503 for a launcher; and `Daemon/Supervisor` 1,155 for a supervisor), I estimate
that row at 2,000 to 3,000 lines (estimate, basis: those analogues; unbuilt code
cannot be counted). The table's own total is "about 18,000 to 22,300", whose low
end omits the hot path's floor; with the row corrected the target of 20,000
needs "minus several thousand" of removals that the table does not itemise. The
spec says "a core change that would cross it needs an owner ruling"; it should
ask for that ruling now, not at phase exit.

What could be cut, with cost, in order of return:

1. **Isolate only what opens its own sockets, runs programs or loads `io_deps`.**
   Of the 15 isolated modules (MAP), 8 hold only core-performed egress and
   `secrets.own` (`connectors`, `domains`, `include`, `notify-webpush`,
   `oembed`, `oidc`, `payments`, `themes`); T-5 already says that set is bounded
   by core's timeouts and is acceptable for a waiver. Seven need the OS
   (`history`, `git-sync`, `mail`, `mail-smtp`, `notify-xmpp`, `odoo`,
   `pandoc`). Halving the tier removes the render-path crossing for `include` and
   `oembed` (V3-M6), the `render` in-process exception's rationale (T-4), and
   half the worker count (V3-M4). Cost: a parser defect in remote content
   (`oembed`, `include`) runs in the site process with outside-service secrets
   reachable. Mitigation inside the spec: those modules hold no secret
   (`include`, `oembed`) so there is nothing to read; `oidc` and `payments` keep
   theirs and could stay isolated by policy entry.
2. **One isolation route, not two.** Pick systemd (`DynamicUser`, `RootDirectory`,
   socket unit). Everywhere else: isolated modules refused. Removes the `setpriv`
   route, the uid registry, the BPF file, the Landlock rule lists, the
   supervisor's own poll and the Docker shape (V3-M2). Cost: no isolated modules
   in containers or on non-systemd hosts; the spec already says that for plain CGI.
3. **Visitor token as a time-bucket MAC baked into the cache** (V3-M5). Removes
   HP-5, the spent-set file, the placeholder text, the render nonce and the
   `vt` sidecar flag. Cost: no single-use; it had none in practice.
4. **Deny-set as one file per address** (`lazysite/gates/deny/<key-hex>`, mtime
   as expiry): the hot path does one `stat`; the filesystem is the sorted index;
   no format, journal, compaction or binary search (about 300 lines of
   positioned-I/O code, estimate). Cost: up to 100,000 small files in one
   directory (inodes, backup noise); needs a quota check by directory count; the
   list for `lazysite check` is a `readdir`. Acceptable for a deny-set that is
   normally small.
5. **Breaker without histograms.** RE-2's 32-bucket log-scale histograms per
   (module, point, window, process) exist to judge budgets that "never trip a
   breaker on its own" (RE-2). Keep calls, faults, summed CPU and max per window
   in the slot file; leave percentile judging to the CI gate. Cost: production
   shows mean and max, not p95.
6. **Write the budget for the crossing, not for each service** (V3-M6) and cap
   isolated `svc` calls per call, so core-side `svc` stays small.

Items 1 to 4 remove roughly a third of the draft-3 additions (estimate) and the
two largest unverified-in-practice mechanisms (two confinement routes, the
Docker shape). They leave the owner's requirement met: every module still
passes the same manifest checks, lint, generated conformance, core-owned bench
gate and run-time counters; the 7 that need the OS still get it.

What I would not cut: the registry, one gate sequence, the capability checks at
call time, the read-only contexts, the decision file with the generation, the
core-owned gate, the release manifest (cheap, real), and `crypto`
(small, removes a reason to isolate).

## 6. Order of fixes

1. V3-C1 (hours of spec work and a few lines of code), V3-M1, V3-M7.
2. V3-M3, V3-M5, V3-M9, V3-M10: they change the cache contract and the hit path
   before phase 0 calibrates anything.
3. Decide section 5 items 1 and 2 before phase 2 builds the supervisor; V3-M2,
   V3-M4, V3-M6 and V3-M8 largely disappear or shrink with them.
4. Minor items at the next revision.

## Probe

`tmp/v4-fork.pl`, run twice at nice 19 on this
host with load average about 11: fork from a 20 MB parent, median 4,288 and
4,271 us, p95 5,581 and 5,349 us, max 8,686 and 11,101 us (n = 200); framed
JSON round trip over a socketpair with `JSON::PP`: median 373 and 294 us. The
first run's round-trip percentiles were corrupted by a lexical `$a` in a
`sort` and are not used; the second run fixed it (p95 605 us). Also read:
`systemd.exec(5)` on this host (dynamic id range 61184 to 65519, `PrivatePIDs`
present), `lib/Lazysite/WarmFork.pm:283`, `docs/reference/webserver-wiring.md`
66-70 and 255-266, `docs/architecture/performance.md` 115-141.
