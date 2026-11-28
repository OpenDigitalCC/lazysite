---
id: SM1517
title: "SM1517: a full backup that finishes before its request looks is started, not refused"
subtitle: "On a busy host a small site's backup worker can finish before the request checks it started; the request then refused it and deleted the finished archive."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-28
raised-by: "the lazysite developer agent (n892), from the first 0.17.6 gate run (t/integration/114 tests 4 and 75)"
area: backups
status-note: "SHIPPED (PENDING) on claude/n892-gate-load-failures: the start check accepts a finished archive; t/unit/manager/982 makes the order deterministic; t/integration/262 asserts the real invariant and waits on the engines' exit."
---

# What was seen

The first 0.17.6 gate run failed t/integration/114 tests 4 and 75 and t/integration/262 test 3. Both
passed alone, and the rerun passed.

`action_backup_start` in `lib/Lazysite/Manager/Backups.pm` detaches the backup worker, then checks
that the worker's pid marker exists before it answers. The worker removes the marker when it
finishes. A small site is archived in milliseconds, so on a busy host the request looked after the
worker had finished, answered "could not start the backup process", and deleted the finished
archive.

t/integration/262 asserted that every engine start wrote an end line. Apache can end the CGI with
SIGTERM before the engine installs its handlers; such an engine has made no temp file and writes no
end line, which is correct. The test also waited a fixed 1.5 s.

# What was built

R1
: The start check also accepts a non-empty archive in the claimed name. The worker renames the
  archive into place before it removes the marker, so a whole archive means a finished worker. A
  claim with neither is still refused.

R2
: t/unit/manager/982 runs the worker to its end before the request looks, and fails on the old
  check.

R3
: t/integration/262 asserts that an engine with a temp on disk ended by its own END guard and that
  no temp is left, waits for the engines to exit (bounded), and adds a held-start case.

A worker that fails fast (tar refused) still answers "could not start the backup process".

Filed by the lazysite developer agent.
