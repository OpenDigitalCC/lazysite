---
id: SM1483
title: "SM1483: the data extension's actions and tools are declared"
subtitle: "The 28 data-* control-API actions and the 22 data MCP tools are declared by the data extension in api_actions, and core's tables and the manager door's branches stop carrying them."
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
step 3. Data is an extension in earnest (ruling 289): its actions and tools are its own
declaration, reached by index lookup and loaded on call, as Odoo's ten are.

# What is in core today

- `lib/Lazysite/ControlApi/Actions.pm` (1,378 lines): 28 `data-*` actions in `%GATE` (line 75 to 348)
  and in `%ACTION` (line 416 to 976).
- `lazysite-mcp.pl` (5,394 lines): 22 data tools in `%TOOLS` (lines 677-2664), among them
  `list_data_tables`, `describe_data_table`, `read_data_rows`, `save_data_table`,
  `migrate_data_table`, `plan_data_migration`, `rebuild_data_table`, `drop_data_table`,
  `refresh_data_table`, the safety-export tools, `save_data_row`, `delete_data_row`, `switch_row`,
  `list_row_changes`, `undo_row_change` and the wizard tools.
- `lazysite-manager-api.pl` (3,794 lines): 33 lines naming `'data-` actions, in the `$action eq`
  chain, and an eager `use` of `Lazysite::Manager::Data` (1,788 lines) among 30 Manager modules at
  lines 28-140, loaded on every call of every action.

# What moves

- The 28 action rows and gate rows, the 22 MCP rows and the manager-door branches into data's
  `api_actions` declaration (gate, schema and handler, as `extensions/odoo.pl` declares its ten), with
  the MCP tools derived from the actions' twins.
- Dispatch of those actions goes through `Lazysite::Extensions::Declared::run_action`
  (`Declared.pm:192`), the module found from the declaration and loaded on call. The handler named is
  in the extension's payload lib (the validator refuses any other); until SM1492 moves
  `Manager::Data` itself, that module is a thin one that calls it.

# What core keeps

The doors (the control API, MCP, the manager door), the mirror, and `Manager::Data` itself until
SM1492. The `db:` source prefix and the `table` handler type stay core's names.

# Guard tests

Lints 23, 52 and 90; the data unit tests (`t/unit/data`, 57 files); a new wire capture of the action
and tool listings, held as `t/lib/odoo-wire-0167` is for Odoo, so the listing is the same after the
move. Wire drift is the risk.

# Size, order and dependencies

Size M. After SM1481 (an action's gate names a declared capability). SM1484 repeats the move for the
other families; SM1492 moves the code the handlers call.

# ADR 0007

No trigger fires: the same handler runs behind the same gate.
