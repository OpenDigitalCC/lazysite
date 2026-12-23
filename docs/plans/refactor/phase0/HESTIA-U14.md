# MODULE-MAP U-14: the isolation spike on a Hestia host

Run on 23 December 2026 on the lab VM `aidev-hestia-1` (2 vCPU, 3.4 GB, Debian 13.8, kernel
6.12.122, systemd 257.13, cgroup v2), from main at 1d513962e plus the harness change described
below. The question is MODULE-MAP U-14: "whether Hestia hosts allow the module-worker unit",
which CORE 5.8.3 leaves as "not verified" for Hestia.

What this run covers: the unit set of CORE 5.8.2 and every case of `tools/spike/phase0/`
(`SPIKE-ISOLATION.md` describes them) on a host with Hestia installed. What it does not cover is
listed at the end.

## The host

The VM was a fresh Debian 13.8 with no web server (`hestia-u14/probe-before-install.log`).
Hestia 1.10.11 was installed with its own installer, with Apache, php-fpm, the nginx proxy, exim
and dovecot, and without a database, DNS, FTP or firewall (`hestia-u14/hestia-install.log`).
`apache2`, `nginx` and `hestia` were active when the spike ran.

Two things about the host matter for reading the result:

- The installer ended with "You must restart the system before continuing". The VM was not
  restarted: the lab entry I have cannot restart it. The spike ran on the host as the installer
  left it.
- No lazysite was installed on the host and no Hestia web domain existed. The spike brings its
  own stand-in site, users and units.

## Result

The second run passed 123 of 123 cases, none missing, 4 not covered (the same four rows as on
the plain lab VM): `hestia-u14/h2-spike-results.tsv`, `hestia-u14/h2-spike-run.log`.

The first run, with the harness as it was on main, failed 10 cases
(`hestia-u14/h1-spike-results.tsv`): `C32-identity` on both modules, and
`C32-proc-mem-worker`, `C32-proc-environ-worker`, `C32-kill-worker` and `C32-ptrace-worker` on
both. Each failed on its control, before any probe was judged: the harness could not find the
target worker's process.

The cause is the host, and it was confirmed on the host: Hestia mounts `/proc` with
`hidepid=invisible` (`findmnt -no OPTIONS /proc` printed
`rw,nosuid,nodev,noexec,relatime,hidepid=invisible`), and the site user could list `/proc/self`
and could not list `/proc/1`. The spike's stand-in for core runs as the site user and read each
worker's pid and uid from `/proc/PID`, which that user cannot see there.

The harness now takes the pid and uid from `/proc` first and, where the entry is not visible,
from systemd's record of the unit (`MainPID`, `UID`, `ActiveState`). `systemctl show` gave
`UID=63129` for the dynamic-user worker and `UID=992` for the static-user one, the same uids the
call children reported for themselves in `C32-identity`. Each case judged that way says so in
its detail, and an `INFO proc-hidden` row names the units. Nothing changes on a host whose
`/proc` shows the entries.

So the ten failures were the harness's, not the isolation's. No case failed on what the call
child was able to do, in either run.

## What is the same as on the plain lab VM

- The spec form of the work-area module (`DynamicUser=`, `RootDirectory=`, `StateDirectory=`)
  did not start: "Failed to allocate user namespace: Operation not permitted", then "Failed at
  step NAMESPACE". The form without `RestrictNamespaces=yes` did not start either. The `bound`
  form (static user, no `StateDirectory=`, a work directory bound at `/work`) started
  (`hestia-u14/h2-setup-trimmed.log`). This is finding N2 of `../PHASE-0-REPORT.md`, now seen
  on a second host image. Both images are Debian 13 lab VMs of the same kind, so this does not
  separate the image from the unit as the cause.
- The module without a work area (`p0a`, `DynamicUser=yes`, `PrivateNetwork=yes`) started in
  the spec form, in the dynamic uid range.
- Socket activation, the idle exit after 60 s, the unit's `cpu.stat` read by the site user, the
  kill at a deadline with a concurrent call, and the `busy` answer all passed.

## The crossing figures

Not a measurement to rule on: a 2-vCPU VM, and the first run started at a 1-minute load of
0.61 (the spike's own row warns of it). The second run started at 0.48. Per call, in ms:

| Row | Run 1 p50 / p95 | Run 2 p50 / p95 |
|---|---|---|
| `crossing-call@p0a` (per-call fork) | 10.57 / 17.93 | 12.29 / 21.62 |
| `crossing-call@p0b` (per-call fork) | 13.44 / 22.23 | 16.17 / 31.92 |
| `crossing-call@p0a+prefork` | 10.35 / 21.07 | 12.02 / 25.68 |
| `crossing-call@p0b+prefork` | 12.11 / 23.82 | 15.68 / 33.93 |

Both modes are over the 6 ms ceiling in both runs, as on the spike VM. Cold start after idle:
276.80 and 215.85 ms (run 1). These settle nothing for decision N1: it is one more small lab VM.

## What this means for CORE 5.8.3 and U-14

- The module-worker units of CORE 5.8.2 can be created, started by socket activation and held
  to every C-32 case on a host with Hestia 1.10.11 installed, on systemd 257.13. Hestia's own
  services and its `/proc` mount did not prevent any of it.
- Core, as the site user, cannot read another uid's `/proc/PID` on a Hestia host. Anything in
  the design that has core look at a worker through `/proc` (its uid, whether it is alive, its
  memory) has to use systemd's record or the worker's socket on such a host. The unit's cgroup
  `cpu.stat` is not affected: the site user read it here.
- The work-area finding (N2) stands as it was.

## Not covered

- The Hestia vhost templates (`installers/hestia/*.tpl`, `*.stpl`) refusing `/lazysite/` before
  a file is served: not run. It needs a Hestia web domain with lazysite deployed on it; none
  was made.
- Hestia's own per-site units beside the module-worker units (a deployed lazysite site with its
  pool on the same host): not run, for the same reason.
- A restarted host, and any Hestia release or distribution other than 1.10.11 on Debian 13.8.
- The four `NOT-COVERED` rows of the spike itself (`SPIKE-ISOLATION.md`).

The spike was torn down after the second run ("nothing of the spike remains"). Hestia stays
installed on the VM.
