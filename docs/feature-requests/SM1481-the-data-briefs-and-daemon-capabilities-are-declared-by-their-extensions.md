---
id: SM1481
title: "SM1481: the data, briefs and daemon capabilities are declared by their extensions"
subtitle: "manage_data, write_data, manage_briefs and run_jobs leave core's capability literal and are described by the extensions that own them, as Odoo's and payments' already are; this completes SM1369's C-15."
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
step 1 and completes SM1369's C-15: the data, briefs and daemon extensions describe their own
capabilities (`hooks.capability_info`) and core's literal stops carrying them. Core keeps the
channel capabilities and its own.

# What is in core today

- `lib/Lazysite/Auth/Settings.pm:50-66`, `@CAP_KEYS`: `manage_data`, `write_data` and `manage_briefs`
  (line 57), `run_jobs` (line 58). The comment at line 148 says the first two are "declared by the
  data extension and mirrored here", and `t/lint/76` holds each capability to one state: described
  and indexed, or owned and literal.
- `lib/Lazysite/Capabilities.pm` (1,347 lines), `%ACTION_INFO` rows: `write_data` at 293 (with
  `implied_by => ['manage_data']`, the SM740 hierarchy, line 307), `manage_data` at 376,
  `manage_briefs` at 426, `run_jobs` at 445.
- The descriptors own them and describe none: `extensions/data.pl:134` (`owns.capabilities`),
  `extensions/briefs.pl:48`, `extensions/daemon.pl:140`. Odoo (`extensions/odoo.pl:200`) and payments
  (`extensions/payments.pl:126`) describe theirs through `capability_info`, which core mirrors from
  the extension index (`Lazysite::Extensions::Declared::mirror`, line 175).

# What moves

- The four rows from `@CAP_KEYS` and `%ACTION_INFO` into each descriptor's `capability_info`, with
  their grants text, unlocks and the `write_data` hierarchy.
- The upgrade top-up (`install.pl:1335`, `run_capability_top_up`; ruling 167) gives every group that
  held a capability the same reach after the move, so a group saved before the upgrade loses no grant.

# What core keeps

The channel capabilities and every capability core implements itself. The mirror stays the only way
an extension's capability reaches the tables.

# Guard tests

Lints 14, 19, 23, 52, 76, 90 and 218 stay green with the rows gone. `t/tools/339` (the upgrade tops up
a declared capability) is the pattern for the top-up proof. A wire capture of the capability listing,
as `t/lib/odoo-wire-0167` is for Odoo, shows the same listing before and after.

# Size, order and dependencies

Size S. First in the programme: SM1483 and SM1484 name their actions' gates by these capabilities, and
SM1487's jobs name `run_jobs` and each job's `needs` capability, so all three follow it.

# ADR 0007

No trigger fires: the same capabilities gate the same actions, and the top-up keeps every grant.
