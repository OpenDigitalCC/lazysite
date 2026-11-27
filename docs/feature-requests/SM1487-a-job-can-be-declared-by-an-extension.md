---
id: SM1487
title: "SM1487: a job can be declared by an extension"
subtitle: "A new jobs hook lets an extension declare a scheduled job (name, capability, function, interval floor); the scheduler's closed table keeps only core's jobs."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n875 survey, filed by the release manager's ruling 289"
area: extensions
status-note: "CANDIDATE, filed 2026-11-27 (ruling 289). Nothing built. ADR 0007 trigger fires: a SECURITY register entry."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (the n875 survey; ruling 289). This is
step 7. Jobs are declarable (ruling 289), which reverses SM666's "a job is engine code, not
configuration" (`lib/Lazysite/Daemon/Service/Scheduler.pm:12`). The reversal keeps SM666's discipline:
a declared job runs under the same job-account rules as a core job.

# What is in core today

- `Scheduler.pm` (494 lines), `%JOBS` at lines 60-156, a closed literal of eight jobs:
  `daemon-heartbeat`, `stats-rollup` (needs `analytics`), `sessions-sweep` (`manage_users`),
  `connectors-sweep` (`manage_connectors`), `row-history-prune`, `schedule-run`, `notify-outbox`
  (`manage_notifications`) and `schedule-exceptions` (`manage_data`).
- `lib/Lazysite/Daemon/Jobs.pm` (434 lines) holds the bodies: `stats_rollup` at 62,
  `connectors_sweep` at 98, `row_history_prune` at 121, `notify_outbox` at 382, `sessions_sweep` at
  388. The job account must hold `run_jobs` and the job's own `needs` capability
  (`Scheduler.pm:22-45`, 230).
- `run_jobs` is declared by the daemon extension after SM1481.

# What moves

- A `jobs` hook (name, capability, function, interval floor) validated by
  `Lazysite::Extensions::Hooks` and read from the index.
- `stats-rollup` to the stats extension, `row-history-prune` and `schedule-exceptions` to data (the
  survey omitted `schedule-exceptions`; it needs `manage_data`), `connectors-sweep` and
  `notify-outbox` to the extension that owns the code each calls. Where that owner is still core
  (connectors; the outbox until SM1493) the declaration waits for that move.

# What core keeps

The scheduler, the job account and the `run_jobs` and `needs` checks, `daemon-heartbeat`,
`sessions-sweep` and `schedule-run` (it calls handlers, which are core's). A job with a missing or
refused account is refused and reported, never run as someone else (ruling 206).

# Guard tests

`t/unit/daemon` (20 files) with the jobs unchanged in name, interval and capability; a test that a
declared job runs as the job account and is refused without the capability.

# Size, order and dependencies

Size M. After SM1481. SM1492 and SM1493 depend on it for the jobs their code owns.

# ADR 0007

Yes. Extension code runs in process inside the scheduler as a privileged job account, a new caller of
extension code. A `docs/SECURITY.md` register entry is drafted with the build, with the marker
"awaiting the release manager's confirmation" (`t/lint/594`).
