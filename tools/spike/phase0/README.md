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

Rows with status `NOT-COVERED` are counted in the summary. The vhost templates refusing `/lazysite/` before serving a file (CORE 5.15) are covered by the separate check in `tools/spike/phase0/vhost/` (result: `docs/plans/refactor/phase0/VHOST-CHECK.md`); the same for the Hestia templates is not run and needs a Hestia web domain. The spike itself was run on a Hestia host (MODULE-MAP U-14; result: `docs/plans/refactor/phase0/HESTIA-U14.md`): there `/proc` is mounted with `hidepid`, so `core.pl`, as the site user, cannot see a worker's `/proc/PID`, and it reads the worker's pid and uid from systemd (`MainPID`, `UID`, `ActiveState`) instead; an `INFO proc-hidden` row and each affected case's detail say so. `C32-read-other-work@p0b` is not covered either (`p0a` has no work area). The stand-in modules are not lazysite modules: they run probe operations, so what is measured is the isolation and the crossing, not module code.

## Exit status and the expected-case list

`run.sh` exits 1 when any case FAILs. `data/expected-cases.txt` lists the case ids it must find; a missing one (a crashed, timed-out or skipped step) is a `MISSING-<id>` FAIL. `p0b` has `TasksMax=24` rather than the spec formula's 10, because one `git push` needs the call child, git, git-remote-http, the askpass helper and pack-objects; `p0a` keeps 10.

## Findings from the lab runs (aidev-lzp0-spike, Debian 13, systemd 257.13, kernel 6.12)

Evidence is copied under `docs/plans/refactor/phase0/isolation-spike/` (the c-numbers are the coordinator's run directories). The logs there are trimmed to the relevant lines unless said otherwise; line numbers are those of the source log. Each finding states what the log shows, and marks an inference as one.

- **StateDirectory= is the common factor in every form that failed to start.** In run c4 the spec form (DynamicUser, RootDirectory, StateDirectory), a form with a static system user instead of DynamicUser, and a form with DynamicUser but no RootDirectory all failed identically: "Failed to allocate user namespace: Operation not permitted", then "Failed to set up mount namespacing: /var/lib/lazysite-mod-p0site--p0b: Operation not permitted", then "Failed at step NAMESPACE" (`c4-setup-statedirectory.log`). In run c5 the spec form without `RestrictNamespaces=yes` also failed, and the `bound` form (static user, no StateDirectory, a work directory made and chowned by setup, bound at `/work`) started (`c5-setup-nsopen-bound.log`). p0a, which has no StateDirectory, starts in every run. This shows StateDirectory= is the one thing the failing forms share; it does not prove the mechanism. Phase 1 should not rely on StateDirectory= for the work area on this host image without finding why.
- **A dynamic user's name did not resolve.** In run c3 an earlier fallback ran `ExecStartPre=+/usr/bin/chown <unit-name> ...` and failed with `chown: invalid user` (`c3-setup-nss.log`). The likely cause is that `libnss-systemd` is not installed or not in `nsswitch.conf` on this image. That is unverified; the log does not show it. A phase 1 design should not depend on a host resolving DynamicUser names.
- **Deviation recorded: the work-area module runs as a static user.** The final runs use the `bound` form. A static `User=` does not imply what `DynamicUser=yes` implies, so the unit sets `ProtectSystem=strict`, `RemoveIPC=yes` and `ReadWritePaths=/work` explicitly, and UNIT-properties asserts them and reports the deviation (`deviation-static-user`).
- **X-rlimit-cpu: two separate causes.** Run c6: the probe raised both limits to 3600, above the unit's hard limit (`LimitCPU=600`), and got EPERM (`c6-run-rlimit.log`); that was the probe. The probe now lowers the soft limit and keeps the hard limit. Run c7: `prlimit64` then killed the call child with signal 31 (SIGSYS) under the unit's deny filter (`c7-run-rlimit.log`). The unit now has `SystemCallFilter=setrlimit prlimit64` after the `~@privileged @resources ...` deny line; `man systemd.exec` says the option "may be specified more than once, in which case the filter masks are merged". The final run (c12) passes the case on both modules: the soft limit is lowered from 600 to 300 and setrlimit also works (`c12-spike-run.log`). Which syscall group lists `prlimit64` was not checked. CORE 5.8.2's `~@resources` and CORE 5.8.4's per-call RLIMIT_CPU conflict unless those two calls are re-allowed. CapabilityBoundingSet= is empty, so the hard limit cannot be raised.
- **C32-net-egress@p0b: ETIMEDOUT.** A connect to an address outside `IPAddressAllow` ended in ETIMEDOUT at the probe's 2 s `select` timeout (`c12-spike-run.log`). That the address filter drops the packet and does not refuse it is an inference from the timeout. The case accepts ETIMEDOUT for this id only. Phase 1's error reporting must say a module sees a timeout, and must not wait the default connect timeout.
- **C32-net-egress@p0a tests RestrictAddressFamilies, not PrivateNetwork.** The probe's `socket()` is refused (EAFNOSUPPORT) before the private network is reached. PrivateNetwork=yes is asserted by UNIT-properties only, and `C32-net-privatenetwork@p0a` is listed as NOT-COVERED.
- **Harness faults found and fixed, not findings:** an unbound array in the idle-exit step, SIGCHLD set to IGNORE in the HTTP stand-in (inherited across exec, so git's waitpid failed), and a connect client that was killed silently when the worker closed first.
- **Setup race between form attempts (fixed).** Run c10: setup stopped only the `.service` between attempts, so the smoke connections that timed out in the `state` and `nsopen` attempts stayed queued on the `.socket`. The `bound` worker started cleanly, accepted those first, filled `max_concurrent=2`, and the real smoke call answered `busy` after 276 ms (`c10-setup-socket-backlog.log`, lines 284-403). Setup now stops and resets the socket as well, starts it again after the sync, and `smoke_one` retries a `busy` answer up to 3 times.
- **Crossing measurement (CORE 5.8.4), two runs, no single figure.** The ceiling is 6 ms p95 per call. Per-call fork p95: 10.2 ms (p0a) and 8.8 ms (p0b) in run c11; 26.4 ms and 28.6 ms in run c12. Pre-forked p95: 11.6 ms and 10.7 ms in c11; 23.0 ms and 23.3 ms in c12. Both modes were over the ceiling in both runs, and pre-forking did not bring p95 under it in either. The 1-minute load at the start was 0.23 (c11) and 0.37 (c12) on a 2-vCPU VM. The same module differs between the runs by 2.6 times (p0a) and 3.2 times (p0b), so this host's variance makes it unfit to set the ceiling. The svc crossing is reported as INFO only. Phase 0 still owes the crossing measurement on the bench VM; no conclusion is drawn from these numbers. (Rows: `c11-crossing-rows.tsv` (trimmed) and `c12-spike-results.tsv`.)
- **Final result:** run c12 on c6a922826: 123 of 123 cases pass, none missing, 4 not covered (`c12-spike-results.tsv`, `c12-spike-run.log`, both complete).
