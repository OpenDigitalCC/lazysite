---
id: SM1488
title: "SM1488: an extension declares its stores and migrations"
subtitle: "New stores and migrations hooks let an extension declare its directories and its ordered upgrade steps, with an applied-version record per extension; core's store list and install.pl's conversions give up what is an extension's."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n875 survey, filed by the release manager's ruling 289"
area: extensions
status-note: "CANDIDATE, filed 2026-11-27 (ruling 289). Nothing built."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (the n875 survey; ruling 289). This is
step 8. `owns.storage` already declares an extension's paths for backup and packages. Store
classification and migrations are still central.

# What is in core today

- `lib/Lazysite/Stores.pm` (283 lines): 23 hand-listed store directories, among them `db` (line 195),
  `briefs` (200), `git` (211), `notify-templates` (246) and `notify` (134); lint 121 holds a store
  reader to a rule about silent empties.
- `install.pl` (4,045 lines): `run_handler_conversion` (1281), `run_capability_top_up` (1335),
  `convert_address_profiles_store` (1390) and `extensions_rename` (1766) are hard-coded steps;
  briefs migrates through its own `briefs-migrate` action.
- A descriptor's `version` is a string ('0.1' in `extensions/data.pl:66`) that nothing reads for
  compatibility.

# What moves

- A `stores` declaration (directory, kind, readers' rule) read by the store classifier, so `db`,
  `briefs`, `git` and `notify-templates` leave `Stores.pm`.
- A `migrations` list per extension (ordered functions in the payload lib) and an applied-version
  record per extension, run by one loader on upgrade. Handlers and address profiles are core's own
  stores: their conversions run on the same loader as core's migrations.
- A damaged store or a migration that cannot run is a fault: the upgrade refuses, `lazysite check`
  and the log name the fault and the remedy, and the sysadmin repairs it from the command line
  (ruling 206). A migration is never skipped or repeated by guesswork.

# What core keeps

The loader, the applied-version record, core's directories and core's migrations.

# Guard tests

`t/tools/330` (the upgrade rebuilds the hook index) and the upgrade journeys in `t/tools`; lint 121;
a test that a skipped or repeated migration is refused.

# Size, order and dependencies

Size L. Independent of SM1483 to SM1487; SM1492 moves data's store declaration here.

# ADR 0007

No trigger fires.
