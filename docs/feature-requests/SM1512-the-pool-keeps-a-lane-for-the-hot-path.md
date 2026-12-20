---
id: SM1512
title: "SM1512: the pool keeps a lane for the hot path"
subtitle: "A manager request or a signed-in relay must not take the worker that serves the shop's cached pages: a relay cap that answers 503 with Retry-After, CPU, memory and nice limits in the unit, and an always-on flag."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-28
raised-by: "the release manager (ruling 288), from the n876 performance survey, proposed filing 3"
area: performance
status-note: "CANDIDATE, filed 2026-11-28. R1 built on n930 (0.17.11); R3 on n956 (PENDING); R2 on n969, ON by default (low defaults, no swap, check reads the cgroup) on n972 under ruling 365 (PENDING; t/tools/894-896, 903-905); R4 is built as SM1477's always-on flag (installers/docker/lazysite-sites cmd_always_on, t/tools/810), not here. The order of degradation is still to prove in the lab (SM1516)."
---

# What was seen

Ruling 288: an ecommerce site on a contended remote server must feel rapid. The n876 survey
(`tmp/n876-performance.md`, 27 November 2026, the shared dev host at load average 14-33 on 8 cores)
measured two things that bear on a pool under contention.

- A request that compiles degrades with the host's load; one that does not hardly does. Measured: 150-180
  ms of CPU for a compile became 260-290 ms of wall at a load average of about 22 on 8 cores, and the
  manager API's 1.2 s of CPU became 1.1-2.6 s of wall. The pooled anonymous page took 9.5 ms (median, one
  worker, loaded host; its p90 was 61 ms, host noise on one render).
- A request relayed through the pool forks and execs a child that compiles, so it degrades like CGI.
  Measured on the pool: a signed-in page 86 ms (454 ms on CGI), the manager 1,202 ms (1,561 ms on CGI).
  So under contention the signed-in shopper is the first to slow, not the anonymous visitor.

A pool has two workers by default. The relayed path (signed-in pages, the manager, the control API, MCP,
DAV, the data endpoint, forms, `/account`, the Odoo endpoint apart from its warm-fork parent) runs in
the same workers as the cached pages. A manager request that holds one of two workers leaves one for the
shop. Nothing caps how many relays run at once (`RELAY_TIMEOUT` is 120 s), and nothing in the unit
limits the CPU or memory of a site's pool or lowers the priority of the relayed children.

Memory (SM1477's lab measurement, not repeated by n876): 43 MB per idle site worker, 160 sites. A site with
two workers holds about two such, and a relayed child adds its own compile footprint while it lives.
A cold site (SM1477): the first request after a container restart waits for the reinstall (5.2 s each,
measured by SM1361; later sites answered 503 until their turn). An ecommerce site must never be in that
state.

Not measured: resident memory per worker before and after the first manager request (the shared host
cannot afford a pool of several workers); the order in which surfaces degrade as the stress rises; the
worker count at which the hot path holds its budget. These belong to the lab test (SM1516).

# What is asked

R1
: A pool never gives its last free worker to a relay. With the default two workers, one is for the hot
  path only (anonymous pages, cache hits, content statics, denials). The cap on concurrent relays is a
  setting with a default; beyond the cap the pool answers 503 with `Retry-After`, and does not queue.
  `RELAY_TIMEOUT` stays as it is.

R2
: The pool's unit carries per-site limits: `CPUQuota` and `MemoryMax` for the site's pool, and `Nice=` for
  the relayed children and the manager, so the shop's hot path outranks an operator's page. Worker
  recycling (`MAX_REQUESTS` 500) stays. The limits are in `lazysite-pool.pl` and the units, not in the web
  server's configuration (nothing is added to nginx).

R3
: A worker holds the parsed `lazysite.conf` keyed by its mtime, so `config` leaves the per-request path.
  The pool spent 7-8 ms of its 9.5 ms in `config` under load (measured); the saving is 1-3 ms of 9.5 ms
  on a loaded host (estimate, not measured), so this is the smallest part of the filing and may be dropped
  first.

R4
: SM1477 gains an always-on flag (its question 1): a site may be held running, never started on its first
  request. The ecommerce site is the first user. This is a ruling on SM1477, not a second filing.

# To find out first

- Question 4 of n876 for the release manager: whether a pool lane and per-site `CPUQuota` belong in the
  engine's own pool launcher (`lazysite-pool.pl` and the units). R1 and R2 assume they do.
- The default relay cap, and whether the lane is one worker of two or a share of a larger pool.
- What a 503 with `Retry-After` shows a shopper who is signed in; the page that answers it is part of R1.

# What it depends on

- SM1499 (the pool on Hestia, shipped in 0.17.5-0.17.6): the pool must be the serving path before a lane
  in it changes anything. A site still on CGI has no lane to keep.
- SM1082 R5 (the fleet audit: which sites run the pool): an operator row per host.
- SM1477: the always-on flag (R4) and the start-on-first-request model the limits sit in.
- SM297 (identity as a value) would remove the relay for signed-in pages; if it ships, R1's cap protects
  only the manager and the APIs. It does not wait for SM297.

# What it is checked by

Counters first (`tools/bench-surfaces.sh --counters`, SM1496): processes started per pooled request (0).
Wall figures are re-taken on the lab VM, not the shared dev host, as the lab test (SM1516) sets out. The
order in which operator pages, signed-in pages, Odoo-backed pages and the anonymous hot path degrade is a
proposal and is to be proved there, not assumed.

Filed by the lazysite developer agent.

# Ruling 332 (2026-11-30): the order

SM1512 moves from 0.17.10 to 0.17.11, with SM1477.

- SM1477 is built before SM1512. R4's always-on flag is part of SM1477's build, so that the lane is
  built on it.
- A shop is never a cold start (R4). The lane and the flag ship in the same release.

# R1 built (n930, with SM1534)

`RELAY_MAX=` in the pool conf is the cap on concurrent relayed requests; the default is `WORKERS` less one,
at least 1, and `0` is no cap. A request beyond it is answered 503 with `Retry-After: 2` after waiting up to `RELAY_WAIT` seconds (default 5, ruling 345) for a slot.
The count is shared by the workers through slot files (`lazysite/cache/relay-slots/`), taken with `flock`
for the length of a relay. The Odoo endpoint is not counted, and where the slot directory cannot be made the
relay runs uncapped and logs why. What it does not do: it does not limit CPU, memory or priority (R2), cache
the parsed `lazysite.conf` (R3) or hold a site running (R4), and it counts a relay, not the page that waits
behind a busy pool. The default answers the first question under "To find out first" as proposed: one
worker of two. SM1534 moved forms, MCP, DAV and the manager API into the pool, so the cap now bounds them
too. t/integration/833 holds it.

# R3 built (n956)

A pooled worker holds the parsed `lazysite.conf` (`_conf_snapshot` and its accessors in
`lazysite-processor.pl`). The file is read and split once per identity and every reader of it in the
render path asks the held copy.

Where it was read. Seven opens of the file per anonymous page in a pooled worker (nine under the front
door), from `resolve_site_vars` (read and split, once a request), `_proxy_identity` (three times),
`_trusted_proxy_spec`, `_pp_ceiling` and `_conf_value` (the security headers), `_front_bad_url` and, on
other pages, `_account_page_enabled`, `_enabled_extensions`, `_manager_style`, `_read_domain_access`,
`_unit_enabled`, `peek_conf_key`, `_language_set`, the maintenance gate's text and
`_declared_content_roots`. All of them now ask the held copy; `_canonical_of`'s split of the text is held
by the text.

The key. Device, inode, size, mtime and ctime, the two times as `Time::HiRes::stat` gives them (a double:
microseconds, not nanoseconds), never the mtime alone. A replaced file has a new inode; a chmod or a new ACL
moves the ctime, so a file that has become unreadable is looked at again; a file that cannot be statted or
opened is dropped from the hold and the caller gets what it got from a failed open. A file whose newest
stamp is within the last quarter second is not held at all (as git treats a "racily clean" file): the
kernel stamps in ticks of several milliseconds, so a second write of the same size inside the first's tick
leaves every part of the key as it was (t/lint/125 rewrites one file at one size in a tight loop and
found it). The hold is per process, in memory, never shared and never on disk; under CGI it is read once
and used once. What a reader is handed is a copy (a new array or hash of copied strings).

What it is checked by. t/integration/838 counts reads of the file, not time: N requests in one worker read
it 0 times once the stamp has aged (7 per request before). It also holds a same-second same-size edit, a
rename over, a removed and an unreadable file, a request that scribbles on what it was handed, and 300
same-size rewrites each followed at once by a request.

What it moved, and what it did not. All figures are from the shared dev host (load average 2-3), not the
lab, one worker, taken with the bench's constraints. `tools/bench-surfaces.sh --with-pool --surface page
--n 60`, on the bench's own few-line conf: `config` 5.1-5.7 ms median before and after, no difference
beyond run-to-run noise (the file is 56 bytes; what the phase spends there is not the file). Reads of the
file per request: 7 before, 0 after (9 and 0 under the front door). On a conf of 8.8 KB (150 settings, two
aliases, an extensions list), one in-process worker under the front door answered an anonymous page in
5.9-6.8 ms before and 4.8-5.3 ms after (two runs each), so about 1-2 ms of the page, which is the order
the filing estimated. What is left of `config` on a large conf is the per-request derivation this filing
keeps per request: `resolve_site_vars` copies its memo about thirteen times a request, and
`resolve_tt_vars` re-derives every setting (about 0.9 ms of 4.8 on the large conf). Those are the next
saving if the figure is wanted, and not part of R3.

# R2 built (n969)

Three optional keys in the site's pool conf, read where `WORKERS=` and `RELAY_MAX=` are: `CPU_QUOTA` (a
percentage such as `150%`, systemd's `CPUQuota=`), `MEMORY_MAX` (a size such as `768M`, `MemoryMax=`) and
`RELAY_NICE` (0 to 19). Unset is no limit and no change from today, for all three; the defaults are the
release manager's to set later, and `docs/OPERATOR.md` gives suggestions marked as suggestions.

Where each lives. The limits are in `tools/lazysite-pool.pl` (validation, and `RELAY_NICE` handed to the
processor as `LAZYSITE_RELAY_NICE`) and in the deploys: both write
`/etc/systemd/system/lazysite@DOMAIN.service.d/50-limits.conf` for the site's instance only (`CPUQuota=`,
`MemoryMax=`), then `daemon-reload`, and remove it, and its directory when empty, when neither key is set.
`installers/hestia/lazysite-hestia-deploy.sh` (`pool_limits`) and `tools/lazysite-hestia-domain.pl`
(`pool_limits`) are twins under the parity harness, which shows the drop-in on both sides (t/tools/894). The
drop-in directory is `LAZYSITE_DROPIN_DIR` (default `/etc/systemd/system`), not the deb's unit directory.
A bad value is refused by name by the launcher at start, by both deploys (the site stays on plain CGI with the
reason, as for any pool fault) and by `lazysite check` (a FAIL). The limit takes effect at the pool's next
restart, which is the restart the deploy already does; the deploy says so. Nothing is added to nginx or Apache.
`MAX_REQUESTS` is unchanged.

Priority. A relayed request runs in a child the worker forks (`_front_relay_run`), never in the worker. The nice
value is applied in that child between fork and exec (`_front_relay_renice`), so the worker, which answers the
cached pages, is not touched and nothing has to be restored (an unprivileged process cannot raise its priority
again, so lowering a worker per relay would have been wrong; no change of shape was needed). The value is
absolute, as systemd's `Nice=`: a child already at or beyond it is left, and it is only ever raised. The
manager API, forms, MCP, DAV and signed-in pages are all relays, so all are niced; the Odoo endpoint, the
shop's own path, is not (the same exemption as the relay cap). t/integration/839 reads `getpriority` of the
relay's child (a probe reports its own) and of the pool's workers; no CPU load.

The container. It has no systemd, so `CPU_QUOTA` and `MEMORY_MAX` (`LAZYSITE_CPU_QUOTA`,
`LAZYSITE_MEMORY_MAX`) are ignored there: the launcher says so in its log and `lazysite check` warns.
`LAZYSITE_RELAY_NICE` applies (`installers/docker/entrypoint.sh`, `compose.yaml`, `README.md`).

`lazysite check`. One line, `pool limits: ...`: what is set, and on a systemd host whether the drop-in on disk
matches the conf; a WARN naming the deploy when they differ (t/tools/896).

The takeover (SM1540) adopts only the three unit templates and the launcher; a per-instance drop-in directory is
never adopted, removed or restored by it or by the postrm (t/tools/895).

What it does not do. It does not prove that the limits change the order in which surfaces degrade: that is
SM1516's lab test on an HPS node, and the suggested values are not measured. A suite run under `nice -n 19`
cannot show a relay rising above its worker (everything starts at 19); the raise is asserted where there is room,
and the decision is held apart (`_relay_nice_target`). A hand edit of the conf is seen by the check, not applied,
until the deploy runs; `lazysite-hestia-domain remove` does not remove a drop-in.

# R2 defaults on (ruling 365)

The owner ruled on 3 December 2026 (n972): the limits ship on, low, and never into swap. "Unset is no limit",
above, no longer holds; the rest of R2 stands.

Defaults. An unset or empty key is the default: `CPU_QUOTA=100%`, `MEMORY_MAX=768M`, `RELAY_NICE=10`. The value
`off` turns that key's limit off for the site; any other value is validated as before, and a bad one is refused
by name (the message now says `or off; unset = the default ...`). Being wrong is affordable: projects are told
the limits, a limit is raised on request, and the values come from what sites meet.

Where they live. One file, `tools/pool-limits.defaults` (four `KEY=VALUE` lines: the three values and
`MEMORY_HIGH_PERCENT=90`). The launcher reads it beside itself, both deploys read `$STAGE/tools/` (the tarball
flow also installs it beside the launcher in `/usr/local/lib/lazysite/tools`, since the launcher runs from
there; the deb ships the whole `tools/` directory), and `lazysite check` reads it beside itself. None has a
copy; a missing file stops the deploys by name and makes the check say so. The file ships with the launcher
everywhere the launcher goes (the dev server's and the bench's engine, the tarball's launcher directory, the
deb, the container image; t/lint/911 holds it), and a launcher that finds it missing still starts: the
limits are systemd's, from the deploys' drop-in, so only the default relay priority is lost, and the
launcher logs one line naming the file and saying a relay then runs at the worker's own priority (n974). In the container
the default `RELAY_NICE` applies, `LAZYSITE_CPU_QUOTA` and `LAZYSITE_MEMORY_MAX` stay ignored, and the launcher
warns only about a value someone set (not a default, not `off`).

A site whose conf predates this gains the defaults at its next deploy or rollout. The deploy says so in one
line naming the three values, `pool: limits not set in CONF take the defaults: CPU_QUOTA=100% (default),
MEMORY_MAX=768M (default), RELAY_NICE=10 (default); ...`, and the drop-in line follows (t/tools/894, 903).

No swap. Whenever `MemoryMax=` is in the drop-in, so are `MemorySwapMax=0` and `MemoryHigh=` at 90% of it (in
bytes, rounded down, the same sums in both twins), so the kernel reclaims the pool's cache before the hard
limit and a pool that reaches it is killed, never thrashed (t/tools/904). The unit's `Restart=always` with
`RestartSec=2` brings a killed pool back; it is unchanged.

The site says when it meets a limit. On a systemd host `lazysite check` reads the pool's cgroup. It finds it from
systemd (`systemctl show` `ControlGroup` for `lazysite@INSTANCE.service`, under `/sys/fs/cgroup`; systemd puts a
template's instances in `system.slice/system-lazysite.slice/`), else at
`/sys/fs/cgroup/system.slice/system-lazysite.slice/lazysite@INSTANCE.service`, else at
`/sys/fs/cgroup/system.slice/lazysite@INSTANCE.service`; `LAZYSITE_POOL_CGROUP_DIR` overrides all of these. A
memory kill restarts the unit into a new cgroup whose counters start from 0, so the check also reads the unit
(`NRestarts`, `Result`): a restart count above 0 or `Result=oom-kill` is a WARN naming the count and
`MEMORY_MAX` (the Hestia lab, 3 December 2026; t/tools/913). The cgroup files are `cpu.stat`
(`nr_periods`, `nr_throttled`, `throttled_usec`), `memory.events` (`high`, `max`, `oom_kill`) and
`memory.peak` where present. An `oom_kill` or `max` event is a WARN naming the count and `MEMORY_MAX`;
throttling in more than 5% of periods is a WARN naming `CPU_QUOTA` (the threshold is `POOL_THROTTLE_PERCENT` in
`tools/lazysite-check.pl`; the counters are since the pool started); `high` events and the peak are shown, not
warned; no events is an ok line with the numbers; no readable files says the numbers were not readable. The
counters are read, never reset (t/tools/905).

Takeover and postrm are unchanged: a per-instance drop-in is never adopted, removed or restored (t/tools/895).
The notice to projects is `docs/notices/pool-limits-on.md`.
