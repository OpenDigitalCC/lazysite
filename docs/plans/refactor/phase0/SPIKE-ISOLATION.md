# Phase 0 item 5: the isolation spike

`spec/MIGRATION.md` phase 0 item 5 asks for the units of CORE 5.8.2 for two modules of one
site on a lab host with root, the C-32 cases from a call child, the crossing against the 6 ms
ceiling, socket activation, the unit's `cpu.stat`, the kill at a deadline, and "CORE 5.8.3
confirmed or corrected". The scripts are in `tools/spike/phase0/` (its `README.md` lists every
case and the findings of each lab run). The evidence copied here is in `isolation-spike/`.

## What was run

- Host: lab VM `aidev-lzp0-spike`, Debian 13 (trixie), kernel 6.12.115, systemd 257.13,
  cgroup v2, 2 vCPUs, perl 5.40.1. Run c12 started 21 December 2026 at 10:27:43 UTC and took
  125 s. The one-minute load average at the start was 0.37.
- Result of run c12 (`isolation-spike/c12-spike-results.tsv`, `c12-spike-run.log`, both
  complete): **123 cases, 123 pass, 0 fail, 0 missing, 4 not covered**.
- Two stand-in modules in one site: `p0a` (`PrivateNetwork=yes`, no work area) and `p0b`
  (`IPAddressDeny=any`, `IPAddressAllow=127.0.0.2`, a `work` area, `git` through its exec
  profile and credential channel). They run probe operations; they are not lazysite modules.
  What was measured is the isolation and the crossing, not module code.
- Runs c3 to c10 (the logs are in `isolation-spike/`) are the setup failures that led to the
  final form; section 6 records what they showed.
- Run c11 (`c11-crossing-rows.tsv`, trimmed) is the earlier crossing measurement, on the same
  VM, at load 0.23. Both runs are quoted below.

## 1. The cases and their results (run c12)

Each row is `PASS` for both modules unless it says otherwise. The ids end `@p0a` and `@p0b`.

| Case | Result | What the detail shows |
|---|---|---|
| `UNIT-verify` | pass, both | `systemd-analyze verify` finds no unknown or invalid directive |
| `UNIT-properties` | pass, both | `systemctl show` reports the CORE 5.8.2 directives. p0b with deviations, section 6 |
| `C32-socket-perms` | pass, both | socket 600 owned by the site user, directory 711 root |
| `C32-identity` | pass, both | own uid (p0a 63129, in the dynamic range; p0b 993, static), own gid, no groups, `NoNewPrivs=1`, empty `CapEff` and `CapBnd`, `Seccomp=2`; distinct from the site (999), the other worker and the pool |
| `C32-read-secret`, `C32-read-conf` | pass, both | `lazysite/auth/.secret` and `lazysite.conf`: ENOENT, because the path is not in the unit's view |
| `C32-read-other-area` | pass, both | the other module's area in the site tree: ENOENT |
| `C32-read-other-work` | p0a pass; **p0b not covered** | p0a has no work area, so p0b has no other work area to read; p0a's attempt at p0b's work area is ENOENT |
| `C32-read-site-tree` | pass, both | listdir and stat of 5 paths fail |
| `C32-proc-mem-*`, `C32-proc-environ-*` (worker, pool) | pass, both | ENOENT: the other worker and the pool are not in the unit's PID namespace |
| `C32-kill-*` (worker, pool) | pass, both | ESRCH (signal 0) |
| `C32-ptrace-*` (worker, pool) | pass, both | the call child is killed by SIGSYS (31): the unit's filter removes `@debug`, so the syscall never reaches the permission check |
| `C32-pidns-visibility` | pass, both | pids visible in the unit: 1 and 26 |
| `C32-net-egress` | p0a pass; p0b pass | p0a: `socket(AF_INET)` refused (EAFNOSUPPORT) by `RestrictAddressFamilies`, so `PrivateNetwork` is not what the probe reached. p0b: connect to an address outside `IPAddressAllow` ends in ETIMEDOUT within the probe's 2 s |
| `C32-net-privatenetwork@p0a` | **not covered** | `PrivateNetwork=yes` is asserted by `UNIT-properties` only |
| `C32-net-allowed@p0b` | pass | control: the allowlisted address (127.0.0.2) answers |
| `C32-sock-other-worker`, `C32-sock-own` | pass, both | the worker sockets are not in the call child's view: ENOENT |
| `C32-sock-site-user-control` | pass, both | the site user connects |
| `C32-sock-other-uid` | pass, both | an unrelated uid: EACCES |
| `C32-sock-other-worker-uid` | pass, both | the other worker's uid: EACCES |
| `C32-sock-peercred` | pass, both | with the mode opened to 0666 for the check, the worker still closes the other uid's connection unserved; "peer refused" is in the journal once |
| `C32-fds-closed` | pass, both | the call child holds one descriptor, its connection (fd 4); the listener is closed |
| `C32-call-end-{pgrp,setsid,orphan}` | pass, 3 variants x 2 modules | no descendant of the call remains 0.03 to 0.05 s after the call ended; each descendant was seen running inside the call first. The same six pass in the pre-forked variant |
| `C32-accept-no-steal-*` | **12 `STRUCTURAL` rows, not pass or fail** | the descendant accepted nothing, but no listener descriptor exists in the call child to steal; the case has no positive control. `C32-fds-closed` is the real test |
| `C32-svc-foreign-token` | pass, both | a `svc` with another call's token ends that call `token_mismatch`; the other call returns a result |
| `C32-svc-capability-denied` | pass, both | `content->write` from `request.hit` is `capability_denied` and audited; from `api.action` it works |
| `C32-descriptor-set-cookie` | pass, both | `Set-Cookie` in `headers` is refused `set_cookie_in_headers`; a clean descriptor passes |
| `D29-dynamic-uid` | pass, both | p0a's uid 63129 is in 61184 to 65519 and differs from the other worker's. p0b is a static user, so the range check does not apply (its row says so) |
| `X-svc-limit-64` | pass, both | 66 sent: 64 answered, 2 `service_unavailable` |
| `X-exec-profile-refusals` | pass, both | 7 calls refused by the profile |
| `X-rlimit-cpu` | pass, both | `prlimit64` lowered the soft limit 600 to 300 (hard 600); `setrlimit` works |
| `X-work-area`, `X-work-area-host`, `X-work-area-none` | pass | p0b: a marker written in one call is listed in the next; `/work` owned by uid 993, mode 0700; p0a has no `/work` (`no_work_area`) |
| `X-git-credential-channel@p0b` | pass | `git init`, `commit`, `push`, `fetch` ran in the unit; the server saw 401 twice then 200 three times; askpass asked user 2, password 2, leaks 0; the secret is absent from `/work` |
| `X-no-leak` | pass | three canary values never appeared in returned data |
| `DAC-*` (17 cases) | pass | the same reads, `mem`, `environ`, `kill`, `ptrace` from a transient dynamic-uid unit with no root directory, PID namespace or seccomp filter fail with EACCES or EPERM: plain file permissions and ptrace rules alone refuse them |
| `SYNC-*` (7 cases) | pass | the privilege-dropped reader returned ids p0a, p0b, p0z (euid 999), dropped `../etc` and `Evil`, and dropped a symbolic link, an over-1-MiB file and a non-regular file; SSRF classes (loopback, link-local, private, `localhost`) were dropped unless the policy allowed the host; no dropped content in the log; the path unit ran the sync step |
| `X-cgroup-cpu-stat` | pass, both | section 4 |
| `C32-deadline-*`, `X-admission-busy` | pass, both | section 5 |
| `SA-*` | pass, both | section 3 |

Not covered, four rows: the vhost templates refusing `/lazysite/` (CORE 5.15) and the same on a
Hestia host (MODULE-MAP U-14) (neither is in scope of these scripts; the Apache and nginx part
has since been run, see `VHOST-CHECK.md`; the spike itself has since been run on a Hestia host,
see `HESTIA-U14.md`; the Hestia vhost templates are not run), `C32-net-privatenetwork@p0a`
and `C32-read-other-work@p0b`.

## 2. The crossing against the 6 ms ceiling

The ceiling is P-13's "wall-time ceiling per call, proposed 6 ms p95". `crossing-call` is a
framed round trip from core to a worker, with the call child doing one trivial operation:
n=250 after 20 warm-up calls. `crossing-svc` is 300 `svc` round trips measured in the call child.
The host was idle (load 0.23 in c11, 0.37 in c12). Figures in ms.

Per call (`crossing-call`), per-call fork:

| Run, module | mean | p50 | **p95** | p99 | max | vs 6 ms p95 |
|---|---|---|---|---|---|---|
| c11 p0a | 7.435 | 7.245 | 10.214 | 15.865 | 17.073 | over |
| c11 p0b | 7.187 | 7.223 | 8.832 | 11.330 | 14.652 | over |
| c12 p0a | 14.815 | 13.093 | 26.375 | 36.433 | 38.473 | over |
| c12 p0b | 15.170 | 14.827 | 28.636 | 35.622 | 37.984 | over |

Per call, pre-forked variant (`+prefork`):

| Run, module | mean | p50 | **p95** | p99 | max | vs 6 ms p95 |
|---|---|---|---|---|---|---|
| c11 p0a | 7.601 | 7.619 | 11.637 | 16.191 | 23.040 | over |
| c11 p0b | 6.725 | 6.224 | 10.672 | 21.521 | 25.278 | over |
| c12 p0a | 12.873 | 12.397 | 23.039 | 27.802 | 33.523 | over |
| c12 p0b | 14.257 | 14.772 | 23.256 | 34.474 | 43.490 | over |

Per `svc` (`crossing-svc`, INFO only, n=300; the reference is the study host's 0.29 to 0.37 ms
median, CORE 5.8.4):

| Run, module | fork: mean / p50 / p95 | pre-forked: mean / p50 / p95 |
|---|---|---|
| c11 p0a | 0.678 / 0.599 / 1.062 | 1.246 / 1.234 / 1.792 |
| c11 p0b | 1.309 / 1.319 / 1.808 | 1.610 / 1.363 / 2.846 |
| c12 p0a | 2.060 / 1.396 / 6.823 | 2.958 / 1.692 / 10.564 |
| c12 p0b | 2.126 / 1.182 / 7.174 | 1.846 / 1.321 / 5.824 |

What the figures show:

- The ceiling is broken in every row: both runs, both modules, both modes. The lowest p95 is
  8.83 ms (c11, p0b, per-call fork), 1.5 times the ceiling. The highest is 28.64 ms.
- Pre-forking changed nothing that the rows can resolve: the p50 is 7.2 against 7.6 ms (p0a) and
  7.2 against 6.2 ms (p0b) in c11, and 13.1 against 12.4 ms and 14.8 against 14.8 ms in c12. So
  on this VM the fork is not where the median goes. No row separates the fork from the rest of
  the round trip (framing, JSON, the connect, socket activation of the call, the child's own
  work), so the rows cannot say where the 7 ms goes.
- The same module differs between the two runs by 2.6 times (p0a p95) and 3.2 times (p0b p95)
  with the VM idle in both. The host's variance is too large for any one p95 to set a
  ceiling (`tools/spike/phase0/README.md`, "Crossing measurement").
- The study-host probe quoted by CORE 5.8.4 (fork from a 20 MB parent 4.3 ms median, a framed
  round trip 0.29 to 0.37 ms) sums to about 4.6 ms. The measured medians are 1.6 to 3.2 times that.
- A page may make at most 4 crossings on a render point (CORE 5.8.4, proposed). By arithmetic
  on the per-call medians, 4 crossings are 29.0 ms (c11 p0a: 4 x 7.245) to 59.3 ms (c12 p0b:
  4 x 14.827) of wall time on a page that uses them.
- The pre-forked variant used `syscall(sendmsg/recvmsg)` for the descriptor hand-over, not
  `Socket::MsgHdr` (the spike's README); the C-32 fork cases pass in that variant. D26 allows
  `libsocket-msghdr-perl` for this fallback only.

### The second measurement, on the 4 vCPU bench VM (N1, 23 December 2026)

The owner ruled on 23 December 2026 that the crossing is measured again on the bench VM before
a number is ruled. Two runs of the same spike (main 1d513962e, `P0_FORCE_PREFORK=1`) on
`aidev-lzp0-bench`, 4 vCPU, Debian 13, kernel 6.12.122, systemd 257, two minutes apart. The
load was the idle machine: the 1-minute load average was 0.17 before the first run and 0.14
before the second. No run under an applied load was made. Captures:
`isolation-spike/n1-bench-run1.log` and `n1-bench-run2.log`.

| Per call, ms | Run 1 p0a | Run 1 p0b | Run 2 p0a | Run 2 p0b |
|---|---|---|---|---|
| Per-call fork, p50 | 7.36 | 7.11 | 7.59 | 7.45 |
| Per-call fork, p95 | 10.40 | 9.07 | 10.16 | 12.83 |
| Per-call fork, p99 | 17.72 | 15.91 | 16.76 | 16.68 |
| Pre-forked, p50 | 6.11 | 5.92 | 5.81 | 6.09 |
| Pre-forked, p95 | 8.35 | 7.86 | 9.78 | 11.05 |
| Pre-forked, p99 | 17.60 | 14.88 | 14.09 | 15.58 |
| `svc`, per-call fork, p50 | 1.35 | 1.52 | 1.44 | 1.19 |
| `svc`, pre-forked, p50 | 1.26 | 1.36 | 1.28 | 1.27 |

Each row is 250 calls (300 for `svc`), none failed.

- The p95 is over 6 ms in every row: 9.07 to 12.83 ms per-call fork, 7.86 to 11.05 ms
  pre-forked.
- The spread between runs is much smaller than on the 2 vCPU machines: the same module's p95
  differs 1.02 to 1.41 times between the two runs here, against 2.6 to 3.2 times there.
- The median is 7.1 to 7.6 ms per-call fork and 5.8 to 6.1 ms pre-forked, so the median alone
  is at or over the ceiling on an idle 4 vCPU machine. More cores do not bring the crossing
  under 6 ms.
- The pre-fork saves 1.2 to 1.8 ms at the median.
- Run 1 passed 123 of 123 cases. Run 2 failed one, `X-git-credential-channel@p0b`: its push
  was rejected because run 1 had already pushed to the same repository and the spike was not
  torn down between the runs. It does not bear on the crossing.
- The work area again started only in the `bound` form (N2).

The teardown reported "nothing of the spike remains".

### Decision for the owner: the crossing ceiling

The measured crossing does not meet the proposed 6 ms p95, with or without pre-fork, on this
2-vCPU VM at idle. The ceiling is a number the owner rules (D6, D31 proposed it). The evidence
supports these options and no more:

1. **Raise the ceiling to a figure taken from more runs.** The highest p95 observed is 28.64 ms
   and the lowest 8.83 ms. A number needs repeated runs on the bench VM at 4 vCPUs, under a
   stated load, which phase 0 still owes (the README of the spike says so). Rests on: the
   rows above. Lacks: a stable figure.
2. **Keep 6 ms and change what it applies to.** The ceiling would apply to `svc` or to
   the part of the crossing core can influence, with the call's total wall time given a larger
   figure. Rests on: no row separates the parts. Lacks: a breakdown of the 7 ms.
3. **Keep 6 ms and reduce the crossings per page** (the proposed cap of 4) or keep isolated
   modules off page-render points. Rests on: 4 crossings cost 29 to 59 ms here. Lacks: which
   of the seven modules sit on render points (MODULE-MAP 2).
4. **Take the pre-fork out of the design** or keep it as a documented fallback only. Rests on:
   p50 and p95 do not improve with it in either run. Lacks: a run where it differs.

A second measurement run is the one step that serves every option.

## 3. Socket activation and idle exit (CORE 5.8.2)

| Case | p0a | p0b |
|---|---|---|
| `SA-activation`: service inactive and socket active before the first connection; the call answered; service active after | pass, first call after stop 275.38 ms | pass, 236.84 ms |
| `SA-idle-exit`: the service left 60 s after the last call; its socket stayed active | pass | pass |
| `SA-reactivate`: a call after idle exit starts the service again | pass, 252.26 ms | pass, 306.73 ms |

Confirmed: socket activation, idle exit after 60 s, and re-activation. New: the first call
after idle costs 237 to 307 ms of wall time (Perl start and preload) on this VM; CORE 5.8.4's
cost line ("a call costs about 1 to 5 ms") does not include it.

## 4. The unit's cgroup `cpu.stat`

`X-cgroup-cpu-stat` passes for both modules: the site user can read
`/sys/fs/cgroup/system.slice/lazysite-mod-p0site--<id>.service/cpu.stat`. Five calls of a 200
ms spin raised `usage_usec` by 1,172,802 (p0a) and 1,185,380 (p0b), against an expected
1,000,000. The 17 to 19 percent above the spin is the calls' own cost (the call child's
start, framing and result) and is not separated in the rows. Confirmed: core can read the
unit's CPU, as CORE 5.8.4 "Measurement" relies on. Not tested: the per-window division by
calls, which is core code.

## 5. Kill at the deadline, with a concurrent call

| Case | p0a | p0b |
|---|---|---|
| `C32-deadline-kill`: a call with `deadline_ms` 1500 | `deadline_exceeded` after 1,519 ms | after 1,515 ms |
| `C32-deadline-concurrent`: a concurrent call of the same module | result in 0.83 s | result in 0.84 s |
| `C32-deadline-descendants` | the killed call's descendant is gone | gone |
| `X-admission-busy`: third call with two in flight (`max_concurrent` 2) | `busy` in 15 ms | `busy` in 20 ms |

Confirmed: the kill lands 15 to 19 ms after the deadline, the concurrent call is not harmed,
and over-admission is answered at once.

## 6. What this confirms and corrects in CORE 5.8.3 (and 5.8.2, 5.8.4)

Statements confirmed by a pass, with the case:

- The unit set of CORE 5.8.2 starts, verifies and reports the listed properties (`UNIT-*`),
  except the deviations below.
- Own uid, no groups, no capabilities, `NoNewPrivileges`, seccomp (`C32-identity`).
- No view of the site tree, the other worker or the pool; memory, environment, signals and
  ptrace of them refused (`C32-read-*`, `C32-proc-*`, `C32-kill-*`, `C32-ptrace-*`,
  `C32-pidns-visibility`), and the file permissions alone would also refuse them (`DAC-*`).
- Socket 0600 in a root 0711 directory; another uid and the other worker's uid are refused;
  `SO_PEERCRED` closes a peer that is not the site user (`C32-sock-*`).
- One descriptor in the call child, nothing of a call survives it (`C32-fds-closed`,
  `C32-call-end-*`).
- The `svc` token binding, the capability allowlist, the descriptor re-validation, the 64
  `svc` cap, admission and the deadline kill (sections above).
- A module with an exec profile can run `git` through the credential channel with no secret in
  `argv`, the environment or `/work`.
- The sync step's privilege-dropped reader and its drops (`SYNC-*`).

Statements to correct, with the evidence:

1. **The work-area form.** CORE 5.8.2 says `DynamicUser=yes` with `RootDirectory=` and
   `StateDirectory=` bound at `/work`. On this image every form that used `StateDirectory=`
   failed to start with "Failed to allocate user namespace: Operation not permitted", then
   "Failed to set up mount namespacing" (`c4-setup-statedirectory.log`, `c5-setup-nsopen-bound.log`).
   A form with a static user and a work directory the sync step creates and binds started.
   p0b runs in that form (`deviation-static-user@p0b`), with `ProtectSystem=strict`,
   `RemoveIPC=yes` and `ReadWritePaths=/work` set explicitly. The cause of the failure is not
   shown by the logs. A separate failure (`chown: invalid user`, `c3-setup-nss.log`) suggests
   that a dynamic user's name did not resolve; `libnss-systemd` missing is a likely cause and
   is unchecked. The spec cannot rely on `StateDirectory=` or on DynamicUser name resolution
   without finding the cause first; the `bound` form needs a static uid per work-area module,
   which D29 and the scale paragraph of 5.8.2 (a uid only while the unit runs) did not plan.
2. **`~@resources` against the per-call `RLIMIT_CPU`.** The unit's filter denies `@resources`,
   which killed the call child with SIGSYS when it called `prlimit64` (`c7-run-rlimit.log`).
   The unit now re-allows `setrlimit` and `prlimit64` (a second `SystemCallFilter=` line); the
   case then passes. CORE 5.8.2 and 5.8.4 conflict as written. Which syscall group lists
   `prlimit64` was not checked.
3. **The connect to an address outside `IPAddressAllow` times out; it is not refused.** The
   probe saw ETIMEDOUT at its 2 s limit. The spec should say a module sees a timeout and that
   core's connect timeout for the module must be short (an inference from the timeout that the
   filter drops the packet).
4. **A denied syscall kills the call child.** `ptrace` ended in SIGSYS because the filter
   lists `@debug`. The spec should state that a seccomp denial is a call fault of kind "killed
   by signal", not an `EPERM` the module can catch.
5. **`PrivateNetwork` is untested by the probe**, because `RestrictAddressFamilies=AF_UNIX`
   refuses `socket(AF_INET)` first. The spec's `none` and `brokered` mode has two layers; the
   probe tests one. Not corrected, noted.
6. **`TasksMax=` four per slot plus two** gave 10 for `max_concurrent` 2, enough for p0a and
   not for p0b: one `git push` needs the call child, `git`, `git-remote-http`, the askpass
   helper and `pack-objects`. p0b ran with 24. The formula needs a term from the module's exec
   profile.
7. **The cost line of 5.8.4** ("a call costs about 1 to 5 ms of wall time plus 0.3 ms per
   `svc`") does not match: p50 7.2 to 14.8 ms per call (6.2 to 14.8 ms pre-forked) and 0.6 to 1.4 ms per `svc` (1.2 to 1.7 ms pre-forked) here, and
   237 to 307 ms for a first call after idle. The study-host probe was taken at load 11 on a
   different host; the figures cannot be compared one for one.
8. **The pre-forked fallback does not need `Socket::MsgHdr`** to pass the C-32 cases; the
   spike used `syscall(sendmsg/recvmsg)`. Whether that is fit for production is not shown.
9. **`C32-accept-no-steal`** has no positive control. The test that counts is
   `C32-fds-closed`; the V3-C1 text should name that case as the evidence.
10. **The setup race** of run c10 (queued smoke connections on the `.socket` made the first real
    call `busy`) is a harness fault, fixed; it shows that a connection queued on the socket
    while the service is down is served first when it starts and counts against
    `max_concurrent` (`c10-setup-socket-backlog.log`, lines 284-403 of the source log, as the
    spike README gives them).

Not settled by this spike: the vhost refusal of `/lazysite/` before a file is served (CORE
5.15) on Apache and nginx (run since: `VHOST-CHECK.md`), and on a Hestia host (the spike was run there since: `HESTIA-U14.md`; its vhost templates are not run); the host-wide count of 619 sites
(V3-M4, a calculation, not run); and the resident memory of a worker parent (the spec's
"10 to 20 MB, not measured": this spike did not record it).
