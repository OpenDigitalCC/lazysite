---
id: SM1484
title: "SM1484: the briefs, bad-url, remap, forms and git actions are declared"
subtitle: "The 29 control-API actions of five extension families and their MCP twins are declared by the extensions that own them, as SM1483 does for data."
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
step 4: the same move as SM1483 for the briefs, bad-url-blocker, remap, form-handler and
content-history (git) extensions. It may be built as one filing or one slice per family.

# What is in core today

In `lib/Lazysite/ControlApi/Actions.pm`, `%GATE` and `%ACTION`:

- briefs, 5 actions: `brief-append`, `brief-delete`, `brief-read`, `briefs-list`, `briefs-migrate`
  (`lazysite-manager-api.pl:1935-1962` and `_briefs` at 3395; `lazysite-mcp.pl:557` `_briefs`, and the
  `manage_briefs` gate at 1136).
- bad-url, 4 actions (`bad-url-pattern-add` among them).
- remap, 2 actions (`remap-list`, `remap-save`).
- forms, 12 actions (`form-list`, `form-submissions`, `form-submission`, `form-submission-approve`,
  `form-submission-confirm`, `form-submission-delete`, `form-submissions-delete-bulk`, `form-delete`,
  `form-notify-save`, `form-targets-read`, `form-targets-save`, `form-uploads-save`).
- git, 6 actions (`git-history`, `git-history-summary`, `git-init`, `git-restore`, `git-show`,
  `git-status`).

The MCP twins in `%TOOLS` include `read_brief`, `append_brief`, `list_briefs`, `delete_brief`,
`list_bad_url_blocks`, `add_bad_url_pattern`, `form_list`, `read_form_submissions`,
`read_form_submission`, `create_form`, `delete_form`, `bind_form`, `set_form_uploads` and
`set_form_notify`, with the content-history tools.

# What moves

The rows, gates and manager-door branches of these families into each extension's `api_actions`, the
handlers in each extension's payload lib, dispatched through `Declared::run_action`. The form-manager
code behind the 12 form actions moves in SM1491; the briefs, bad-url, remap and git modules move in
SM1493 or stay as thin calls until then.

# What core keeps

The doors and the mirror. The form capabilities (`manage_forms`, `read_submissions`,
`delete_submissions`, `approve_accounts`) and `:::form` rendering (`lazysite-processor/forms.pm`) are
core's and are outside this filing.

# Guard tests

Lints 23, 52 and 90; the form tests (`t/unit/forms`, 50 files); a wire capture per family, as in
SM1483.

# Size, order and dependencies

Size M. After SM1481 and in step with SM1483, whose dispatch it reuses. SM1491 follows for forms.

# ADR 0007

No trigger fires: the same handlers run behind the same gates.
