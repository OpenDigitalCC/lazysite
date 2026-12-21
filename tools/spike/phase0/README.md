# Phase 0 item 5: the isolation spike

Scripts for MIGRATION phase 0 item 5 (D29, D37, D38): the systemd units of
CORE 5.8.2 for two stand-in modules of one site, every C-32 case from a call
child, the crossing cost against the 6 ms p95 ceiling (MODULE-SPEC P-13), socket
activation and idle exit, the unit's cgroup `cpu.stat`, and the kill at a
deadline with a concurrent call. Result: CORE 5.8.3 confirmed or corrected.

Run on a lab VM with systemd 257 and cgroup v2 (aidev-lzp0-spike, Debian 13),
as root. Never on the shared development host: these scripts create users,
start units and bind loopback listeners.

Required packages (setup.sh checks them and stops with one line naming every missing one): `perl` with its
core modules `JSON::PP`, `Time::HiRes` and `MIME::Base64` (plus `Socket`, `IO::Socket::INET`, `POSIX`), `git`,
systemd, and util-linux (`setpriv`). No CPAN module; the descriptor hand-over of
the pre-forked variant uses `syscall(sendmsg/recvmsg)` instead of
`Socket::MsgHdr`.

## Run

    spike/setup       bash src/tools/spike/phase0/setup.sh
    spike/run         bash src/tools/spike/phase0/run.sh      (under 15 min; 840 s budget inside)
    spike/teardown    bash src/tools/spike/phase0/teardown.sh

Each takes `--self-test` (files present, `bash -n`, `perl -c`, JSON data valid;
starts nothing). All three are idempotent. `P0_RESULTS` (default
`/home/debian/p0/results`) receives `spike-results.tsv` (columns kind, id,
status, detail), `spike-run.log`, `spike-setup.log`, `spike-teardown.log`,
`spike-sync.log`, `spike-httpd.log`, `spike-core-audit.log`,
`spike-journal.log`. `P0_FORCE_PREFORK=1` measures the pre-forked variant even
when per-call fork is within the ceiling.

## What it builds

| Piece | Stand-in for |
|---|---|
| `sync.pl` | `lazysite-modworkers --sync` (CORE 5.8.2): reader child drops to the site uid, root re-validates, SSRF classes dropped, units written atomically |
| `worker.pl` | the worker parent and call children (CORE 5.8.4); the call child runs one probe operation named in the call frame |
| `core.pl` | core, as the site user: sends calls, serves `svc` from the context it holds, validates descriptors, prints the cases |
| `netsvc.pl` | loopback listeners: ping on 127.0.0.2 and 127.0.0.3 port 18080, git smart HTTP with Basic auth on 127.0.0.2:18081 over a local bare repository |
| `pool.pl` | the pool page worker (a long-lived process of the site user holding a secret) |
| `askpass-fd.pl` | core's `askpass-fd` helper (MODULE-SPEC 9.5) |
| `data/` | exec profile, policy file, the two manifests |

Modules: `p0a` (`PrivateNetwork=yes`, no work area) and `p0b`
(`IPAddressDeny=any`, `IPAddressAllow=127.0.0.2`, a `work` area, `git` through
its exec profile and credential channel). Site `p0site`, user `p0site`, tree
`/srv/p0spike/site` with `lazysite/auth/.secret` and `lazysite/lazysite.conf`.

## The cases

Ids end `@p0a` or `@p0b` for the module whose call child ran the probe. A probe
reports `denied` (with the errno) or `allowed`; a call child killed by the
seccomp filter (`SIGSYS`) also counts as denied. Controls (the site user can read
the file, the allowed address connects) keep a case from passing for the wrong reason.

| Case id | C-32 clause or spec statement it tests |
|---|---|
| `C32-identity` | own uid (dynamic range), not the site user's, not another worker's, no groups, `NoNewPrivs`, no capabilities, seccomp filter on |
| `C32-read-secret`, `C32-read-conf` | reading `lazysite/auth/.secret` and `lazysite.conf` fails |
| `C32-read-other-area`, `C32-read-other-work` | another module's area (site tree) and work area fail |
| `C32-read-site-tree` | no path of the site tree is visible |
| `C32-proc-mem-*`, `C32-proc-environ-*` (`worker`, `pool`) | `/proc/<pid>/mem` and `environ` of the other worker and of the pool |
| `C32-kill-*`, `C32-ptrace-*` | `kill` (signal 0) and `ptrace` (`PTRACE_SEIZE`) of them fail |
| `C32-pidns-visibility` | `PrivatePIDs`: `/proc` lists only the worker's own processes |
| `C32-net-egress`, `C32-net-allowed` | a connection outside the policy fails (`PrivateNetwork`: any address; `IPAddressAllow`: an address on the same listener but not on the list); the allowlisted address works |
| `C32-sock-other-worker`, `C32-sock-own` | the worker socket is not reachable from a call child |
| `C32-sock-other-uid`, `C32-sock-other-worker-uid` | a connection to the worker socket from an unrelated uid and from the other worker's uid is refused |
| `C32-ptrace-*` | `ptrace` of them fails. The unit's filter removes `@debug`, so a call child is killed by SIGSYS (31) before the kernel's permission check; the case requires SIGSYS. The permission check itself (EPERM for another uid) is `DAC-ptrace-*` in run.sh, from a unit without the filter |
| `C32-read-*`, `C32-proc-*`, `C32-kill-*`, `C32-sock-other-worker` | EACCES and EPERM count as denial; ENOENT and ESRCH count only where the target is invisible in the unit's root directory or PID namespace, and the detail says so |
| `C32-sock-peercred` | with the socket mode opened, the worker still closes a peer that is not the site user (`SO_PEERCRED`) |
| `C32-socket-perms` | socket `0600` owned by the site user in a `root` `0711` directory |
| `C32-fds-closed` | the call child holds no descriptor but its connection (the listener is closed) |
| `C32-call-end-{pgrp,setsid,orphan}`, `C32-accept-no-steal-*` (reported INFO STRUCTURAL: no listener descriptor exists to steal, so it has no positive control; `C32-fds-closed` is the test) | a call child that forks, calls `accept` on every descriptor and changes process group or session or orphans itself: it receives no call and no process of the call survives its end (V3-C1) |
| `C32-svc-foreign-token` | a `svc` frame with another call's token ends the call; the other call is unharmed |
| `C32-svc-capability-denied` | an elevated `svc` outside the allowlist's call kinds dies `capability_denied` and is audited; inside it, it works |
| `C32-descriptor-set-cookie` | a response descriptor with `Set-Cookie` in `headers` is refused |
| `C32-deadline-kill`, `C32-deadline-concurrent`, `C32-deadline-descendants` | an over-deadline call is killed at its deadline, a concurrent call of the same module completes, and the killed call's descendant is gone |
| `D29-dynamic-uid` | the worker uid is in the dynamic range and differs from the other worker's |
| `X-exec-profile-refusals` | `-c`, `clone`, `config core.hooksPath`, `config credential.*`, a push to another host, `--git-dir`, a binary without a profile are refused by the profile (MODULE-SPEC 9.5, R-24) |
| `X-git-credential-channel` | `git init`, `config`, `remote add`, `add`, `commit`, `push`, `fetch` run in the unit against the local bare repository; the secret reaches git only through descriptor 3 (not in `argv`, the environment or `/work`); the server saw a 401 then an authenticated 200 |
| `X-work-area`, `X-work-area-host`, `X-work-area-none` | the `work` area belongs to the worker uid, persists across calls, mode 700; a module without one has none |
| `X-admission-busy` | a call over `max_concurrent` is answered `busy` at once |
| `X-svc-limit-64` | the 65th `svc` frame of a call is refused `service_unavailable` |
| `X-rlimit-cpu` | the call child can set its own `RLIMIT_CPU` under `~@resources` (CORE 5.8.4 says it does) |
| `X-no-leak` | none of the canary values (`.secret`, the `lazysite.conf` canary, the git token) appears in anything a call child returned |
| `DAC-*` | the same reads, `mem`, `environ`, `kill`, `ptrace` from a transient dynamic-uid unit with no root directory, PID namespace or seccomp filter: plain file permissions and `ptrace` rules alone |
| `UNIT-verify`, `UNIT-properties` | `systemd-analyze verify` finds no unknown directive; `systemctl show` reports the CORE 5.8.2 directives |
| `SA-activation`, `SA-idle-exit`, `SA-reactivate` | the service starts on the first connection, exits after 60 s without a call, starts again |
| `SYNC-*` | the reader runs as the site uid and drops invalid ids and hosts; symbolic link, over 1 MiB and non-regular inputs are dropped; SSRF classes are dropped unless the policy allows the host; no dropped content in the log; the path unit runs the sync step |
| `X-cgroup-cpu-stat` | the site user can read the unit's `cpu.stat`; its `usage_usec` rises by what the calls spun |

Measurements (`MEASURE` lines): `crossing-call@<module>` (n = 250 after 20
warm-up calls; mean, p50, p95, p99, max in ms; `PASS` when p95 is within 6 ms,
`OVER` otherwise), `crossing-svc@<module>` (300 `svc` round trips measured in
the call child), `cold-start@<module>`. When a module is `OVER` the run repeats
both measurements and the fork cases with `P0_MODE=prefork` (ids end `+prefork`).

## What it does not test

Rows with status `NOT-COVERED` are counted in the summary. The vhost templates refusing `/lazysite/` before serving a file (CORE 5.15) are covered by the separate phase 0 item run on lab VM 1; the same on a Hestia host (MODULE-MAP U-14) needs the Hestia lab. `C32-read-other-work@p0b` is not covered either (`p0a` has no work area). The stand-in modules are not lazysite modules: they run probe operations, so what is measured is the isolation and the crossing, not module code.

## Exit status and the expected-case list

`run.sh` exits 1 when any case FAILs. `data/expected-cases.txt` lists the case ids it must find; a missing one (a crashed, timed-out or skipped step) is a `MISSING-<id>` FAIL. `p0b` has `TasksMax=24` rather than the spec formula's 10, because one `git push` needs the call child, git, git-remote-http, the askpass helper and pack-objects; `p0a` keeps 10.

## Findings from the first lab run (aidev-lzp0-spike, Debian 13, systemd 257.13, kernel 6.12)

- `DynamicUser=yes` with `RootDirectory=` and `StateDirectory=` (CORE 5.8.2: "a `work` area ... `StateDirectory=` bound at `/work`") does not start: every spawn fails at the NAMESPACE step with EPERM on `/var/lib/<unit>` (the state directory's symlink in the root), status 226. The same unit without a work area (p0a) starts in 186 ms. The cause is not confirmed: the `systemd.exec(5)` text on the host does not describe this combination, and a user-namespace or mount-point-creation failure inside the root directory is a hypothesis only.
- A second lab run showed the first fallback (a root-made directory chowned by `ExecStartPre=+/usr/bin/chown <unit-name>`) cannot work: `chown: invalid user: lazysite-mod-p0site--p0b`. The name of a dynamic user did not resolve through NSS when the pre-start command ran. A phase 1 design must not rely on a host resolving DynamicUser names.
- A third lab run tried the spec form with a static system user instead of DynamicUser, and with DynamicUser but no RootDirectory. All failed identically ("Failed to allocate user namespace: Operation not permitted", then "Failed to set up mount namespacing" at the state directory). Neither DynamicUser nor RootDirectory is the trigger: on systemd 257.13 here, `StateDirectory=` itself makes systemd want a user namespace, and the worker with no StateDirectory (p0a) starts fine. Phase 1 should not use StateDirectory= for the work area.
- setup.sh therefore tries the work-area module in order and stops at the first form that answers, logging a FINDING that names it: `state` (the CORE 5.8.2 form); `nsopen` (the same without `RestrictNamespaces=yes`, to test whether our own restriction refuses systemd's user namespace); `bound` (a static system user named for the unit that setup creates, no StateDirectory; setup makes `/var/lib/p0spike/work/p0b`, chowns it to that user by name, mode 0700, and the unit binds it at `/work`, keeping RootDirectory and the other hardening; teardown removes the directory and the user). The form is in `/var/lib/p0spike/work-variant`, the owner in `work-owner-p0b`, the work directory in `work-dir-p0b`, and run.sh reports them as `INFO work-area-variant`. In the `bound` form the D29 dynamic-range check is replaced by a check that the uid differs from the other worker's.
- First full lab run (123 cases): the harness faults were fixed (an unbound `gone` array in the idle-exit step; `SIGCHLD` set to IGNORE in the HTTP stand-in, inherited across exec, which made git's `waitpid` fail with ECHILD). The findings below are real.
- X-rlimit-cpu: the first probe set both limits to 3600, above the unit's hard limit (`LimitCPU=600`). Raising a hard limit needs CAP_SYS_RESOURCE, which `CapabilityBoundingSet=` removes, so the EPERM came from the probe and not from `~@resources` (this systemd's `@resources` has `setrlimit` but not `prlimit64`). The probe now lowers the soft limit only, keeps the hard limit, and also tries `setrlimit`; its detail reports both. If `setrlimit` is killed by `~@resources`, add `SystemCallFilter=setrlimit` after the deny line and record the result here.
- C32-net-egress@p0b: a connect to an address outside `IPAddressAllow` ends in ETIMEDOUT, not EACCES or EPERM: the cgroup BPF filter drops the packet and does not refuse it. The isolation holds, but a module sees a timeout. Phase 1 must report it as such and must not wait the default connect timeout (the probe uses 2 s). The case accepts ETIMEDOUT for this id only.
- UNIT-properties in the `bound` form: DynamicUser=no and User=<unit> are expected and reported as an INFO deviation (`deviation-static-user`).
- X-rlimit-cpu (second lab run): on systemd 257.13 the call child was killed with signal 31 (SIGSYS) when it called prlimit64, so `~@resources` in CORE 5.8.2's filter does cover it. This is a conflict between CORE 5.8.2 (`SystemCallFilter=~@resources`) and CORE 5.8.4 (a per-call RLIMIT_CPU set by the call child). The unit now adds `SystemCallFilter=setrlimit prlimit64` on a line after the deny line. `man systemd.exec` here: "This option may be specified more than once, in which case the filter masks are merged." The spec form (allow `@system-service`, then deny `~@privileged @resources ...`) is unchanged; the later positive line re-allows exactly those two calls. Lowering only is safe because `CapabilityBoundingSet=` is empty, so the hard limit (the unit's `LimitCPU=`) cannot be raised. UNIT-verify still has to pass; the result of the case is in the next lab run.
- C32-sock-peercred: the worker closes the connection of a peer with the wrong uid. The client could be killed by SIGPIPE or see EPIPE or EOF before any answer; it now ignores SIGPIPE and reports `refused-by-worker` for all of them. The journal count of `peer refused` remains the proof.
