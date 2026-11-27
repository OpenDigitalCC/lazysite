---
id: SM1494
title: "SM1494: one manifest, and generated install rows"
subtitle: "An extension's descriptor gains an engine floor and a schema version, and the 23 per-extension rows of classification.json are generated from the descriptors."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n875 survey, filed by the release manager's ruling 289"
area: installers
status-note: "CANDIDATE, filed 2026-11-27 (ruling 289). Nothing built."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (the n875 survey; ruling 289). This is
step 14. The manifest stays the Perl descriptor, `extensions/<id>.pl` `describe()`, with the index the
only thing a request reads (ruling 289); no second manifest file is added.

# What is in core today

- A descriptor carries `id`, `name`, `version`, `config_*` and `owns`. The `version` is a string
  (`'0.1'` in `extensions/data.pl:66`) that nothing reads for compatibility, and no engine-version
  floor exists.
- `dist/config/classification.json` (840 lines) has 23 per-extension directory rows by path:
  Odoo 10, app-offline 5, OIDC 4 and payments 4, plus the `lib/Lazysite/Data` row at line 715.

# What moves

- `engine` (a floor) and `schema` (a version, with SM1488's migrations) join the descriptor, and enable
  or upgrade refuses an extension whose floor the engine does not meet.
- The per-extension rows are generated from each descriptor's `owns`, so a new extension adds no
  hand-written row.

# What core keeps

The descriptor contract, the index, and `classification.json`'s rows for core's own directories.

# Guard tests

The `t/lint` classification lints stay green with the generated rows equal to today's; a test for a
refused floor.

# Size, order and dependencies

Size S. After SM1482 and SM1488. SM1490 uses the generated rows for Odoo's directories.

# ADR 0007

No trigger fires.
