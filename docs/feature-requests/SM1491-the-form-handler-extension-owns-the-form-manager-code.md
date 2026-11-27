---
id: SM1491
title: "SM1491: the form-handler extension owns the form manager code"
subtitle: "About 800 lines of form-list, submissions, approval and delete code leave Manager/Extensions.pm for the form-handler extension's payload."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n875 survey, filed by the release manager's ruling 289"
area: forms
status-note: "CANDIDATE, filed 2026-11-27 (ruling 289). Nothing built."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (the n875 survey; ruling 289). This is
step 11: the code the form-handler extension's actions call moves into the extension.

# What is in core today

`lib/Lazysite/Manager/Extensions.pm` is 2,382 lines. Lines 1-1578 are the extension registry (list,
enable, save, extension actions: `action_extension_action` at 1510). Lines 1579-2382, about 800 lines
to the end of the file, are the form manager: `action_form_list` (1579), `dispatch_form_list` (1655),
`submission_store_dirs` (1690), `action_form_submissions` (1803), `action_form_submission_delete`
(1925), `action_form_submission` (1963), `action_form_submission_confirm` (2000),
`action_form_submission_approve` (2150), `action_form_submissions_delete_bulk` (2287) and
`action_form_delete` (2338), with their helpers. The twelve `form-*` actions of SM1484 call them.
`extensions/form-handler.pl` (2,099 lines) is the extension's own script.

# What moves

Lines 1579-2382 into the form-handler payload lib (`extensions/form-handler/lib`), reached through the
`api_actions` SM1484 declares and loaded on call.

# What core keeps

The registry code (lines 1-1578), `:::form` rendering and authoring (`lazysite-processor/forms.pm`,
1,094 lines), `Handlers.pm`, and the form capabilities.

# Guard tests

`t/unit/forms` (50 files) and the manager tests; the submissions and approval journeys. Forms are on
every site, so a failure shows at once: the build runs each form journey before and after.

# Size, order and dependencies

Size M. After SM1484 (the form actions are declared there) and before SM1492, which it does not
require and makes cheaper.

# ADR 0007

No trigger fires: the same code runs behind the same gates (approval creates accounts and keeps its
checks unchanged).
