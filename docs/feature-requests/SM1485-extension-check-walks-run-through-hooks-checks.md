---
id: SM1485
title: "SM1485: extension check walks run through hooks.checks"
subtitle: "The ten walks in lazysite-check.pl that examine an extension's data move into that extension's check module and run through hooks.checks, with the output unchanged."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n875 survey, filed by the release manager's ruling 289"
area: check
status-note: "CANDIDATE, filed 2026-11-27 (ruling 289). Nothing built."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (the n875 survey; ruling 289). This is
step 5. `hooks.checks` is live and Odoo alone uses it (`report_extension_checks`,
`tools/lazysite-check.pl:4827`); the walks of the other extensions move to it.

# What is in core today

`tools/lazysite-check.pl` (6,099 lines, 117 subs) holds these walks, about 590 lines together as the
survey counted them (start lines re-checked on main):

| Walk | Line | Owner |
|---|---|---|
| `report_unscoped_data_tables` | 2554 | data |
| `report_uncompilable_form_patterns` | 3080 | form-handler |
| `report_double_escaped_db_templates` | 3146 | data |
| `report_unconverted_delivery` | 3196 | handlers (core store) |
| `report_schedule_floor` | 3271 | data |
| `report_structured_data` | 3589 | data |
| `report_bad_url_blocker` | 3772 | bad-url-blocker |
| `report_retired_notify_keys` | 3799 | notify (core store) |
| `report_daemon_runtime` | 4146 | daemon |
| `report_login_rate_limit` | 4755 | login-rate-limit |

# What moves

Each walk that examines an extension's own data into that extension's `Check` module in its payload
lib, named by `hooks.checks`. The walks that read a core store (`report_unconverted_delivery`,
`report_retired_notify_keys`) stay in core's check; the build confirms each against this table and
records the split in the status-note.

# What core keeps

The check tool, `report_extension_checks`, the walks over core's stores, and the words of every
report: the output keeps its text.

# Guard tests

`t/tools/351` (an extension checks itself through the check) is the pattern; a golden output of the
check on a site with each extension on holds the words unchanged before and after.

# Size, order and dependencies

Size M. Independent of the other filings; SM1492 depends on it for the data walks.

# ADR 0007

No trigger fires.
