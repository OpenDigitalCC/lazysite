---
id: SM1492
title: "SM1492: the data extension owns its code"
subtitle: "lib/Lazysite/Data and Manager/Data.pm, 8,560 lines, move into extensions/data/lib; core's callers reach them through hooks, and db: and the table type stay core's names."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n875 survey, filed by the release manager's ruling 289"
area: data
status-note: "CANDIDATE, filed 2026-11-27 (ruling 289). Nothing built."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (the n875 survey; ruling 289). This is
step 12, the largest. Data is an extension in earnest (ruling 289, as ADR 0009 says): its code lives
in its payload, with `db:` and the `table` handler type staying core's names.

# What is in core today

- `lib/Lazysite/Data/` holds 15 modules, 6,772 lines (Tables 1,916, SQLite 710, Descriptor 711,
  Schedule 529, Wizard 451, Schema 404, StructuredData 380, Query 331, Value 330, Export 208, Connect
  201, RowHistory 210, Csv 173, Owned 123, Access 95); `lib/Lazysite/Manager/Data.pm` adds 1,788:
  8,560 lines.
- Callers in core: `Outbox.pm`, `Validate.pm`, `Handlers.pm`, `Manager/Connectors.pm`,
  `Daemon/Jobs.pm`, `Manager/SitePackage.pm`, `Manager/Common.pm`, `Manager/Files.pm`,
  `Stores.pm`, `Capabilities.pm`, `lazysite-processor/{sources,layout,front-door,registries}.pm`,
  `lazysite-mcp.pl`, `lazysite-manager-api.pl`, `tools/lazysite-check.pl` and
  `tools/lazysite-site-create.pl`. `lazysite-data.pl` (508 lines) is the extension's declared
  endpoint.
- `dist/config/classification.json:715` has the `lib/Lazysite/Data` install row.
- Shipped docs: `data-tables.md` 1,411 and `ai-briefing-data.md` 187 lines.

# What moves

`lib/Lazysite/Data/*` and `Manager/Data.pm` to `extensions/data/lib`, in sub-steps. Each core caller
goes through a hook (`Lazysite::Extensions::require_payload` or a declared hook), never a `use`.

# What core keeps

The `db:` page-source prefix (`lazysite-processor/sources.pm`, resolved through a hook) and the
`table` handler type: the validator refuses an extension a core prefix (SM1369 X3), so these stay
core's names. With data off, `db:` reports that the extension is off, as today.

# Guard tests

`t/unit/data` (57 files), the data journeys, and a lint of the kind of lint 335 for data: core's lib
holds no data module, and core loads one only by the rule.

# Size, order and dependencies

Size L, last of the large moves, in sub-steps. After SM1481, SM1483, SM1485 (its check walks),
SM1486 (its pages), SM1487 (its jobs) and SM1488 (its stores). Themes, domains and backups stay core
until SM1481 to SM1492 are done.

# ADR 0007

No trigger fires: the same code runs behind the same gates and the same data stays where it is.
