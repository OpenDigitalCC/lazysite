---
id: SM1506
title: "SM1506: the page-pdf action is declared by its extension"
subtitle: "The control-API action page-pdf is declared through the pandoc extension's api_actions, which removes core's do-load of the extension; it joins the core-to-extension programme."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n882 review, filed by the release manager's ruling 293"
area: extensions
status-note: "CANDIDATE, filed 2026-11-27 (ruling 293). Nothing built."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (ruling 293 adds this filing to it). The
programme does not list `page-pdf`. It is still core code in `lib/Lazysite/Manager/PagePdf.pm` that
loads the extension script with `do`. Declaring the action through the extension's `api_actions`,
as SM1484 does for five other families, finishes the job. Independent of SM1500 to SM1505.

# What is in core today

- `lib/Lazysite/ControlApi/Actions.pm:107`, the `%GATE` row (`manage_content`), and line 827, the
  `%ACTION` row (`mutates`, `scoped`, `file_surface => 'read'`, the `path` query parameter);
  `docs/reference/control-api-actions.md:220`.
- The manager door's branch `page-pdf` in `lazysite-manager-api.pl:2590`.
- `lib/Lazysite/Manager/PagePdf.pm` (`action_page_pdf`, line 40): the account, ACL and scope
  checks, the `do` of `extensions/pandoc.pl` and a lookup of `main->can('convert')` (header comment
  lines 4-9), the audit event at line 138 and the stream at line 143.
- The action has no MCP twin: MCP has no convention for returning a binary body
  (`docs/plans/next-release.md:92`, SM732).

# What moves

The row, the gate and the door branch into the pandoc extension's `api_actions`, dispatched through
`Declared::run_action`, as SM1484 does. The `do` load goes: the handler is the extension's own
payload lib. The access checks (account, ACL `read`, scope, each part) stay core's, as the engine's
business and the caller's, and are handed to the extension as callbacks as they are today.

# What core keeps

The doors, the mirror, the checks and `stream_attachment` (`Manager::Upload`). The action's name,
gate and parameters are unchanged on the wire.

# Guard tests

Lints 23, 52 and 90; a wire capture of the action's listing before and after, as in SM1483; the PDF
tests `t/unit/manager/219`, `t/unit/extensions/40` to `44` and `t/integration/122` stay green.

# Size, order and dependencies

Size M. After SM1483 and SM1484, whose dispatch it reuses. Independent of SM1500 to SM1505: the
engine switch of SM1502 works with the action where it is or where it goes.

# ADR 0007

No trigger fires: the same gate guards the same action with the same checks.
