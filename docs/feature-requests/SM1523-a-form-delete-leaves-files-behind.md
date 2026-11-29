---
id: SM1523
title: "SM1523: a form delete leaves its files"
subtitle: "The 0.17.8 rollout's check found rules and submissions files that belong to no registered form; a delete still leaves the submissions lock, and the check does not name it."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-29
raised-by: "the developer agent, from the 0.17.8 rollout's check on an edge site, filed at the release manager's request"
area: forms
status-note: "SHIPPED (PENDING): built on n907, R1-R2. R3 built as a WARN naming a non-empty orphan store (mv, never rm; --fix leaves it) PENDING the release manager's ruling. t/unit/manager/983, t/tools/801."
---

# What was seen

The 0.17.8 rollout's `lazysite check` on an edge site found four files in `lazysite/forms/` that
belong to no registered form (no `NAME.conf` beside them): two `forms/<name>.rules` and two
`forms/submissions/<name>.jsonl`. A delete also leaves the submission lock,
`forms/submissions/.<name>.jsonl.lock`, which the check does not look for at all.

A rules file left behind is picked up by a new form registered under the same name: the old
patterns validate the new form's fields until the rules are derived again.

# What the delete does now

The delete is `action_form_delete` in `lib/Lazysite/Manager/Extensions.pm`. The manager, the control
API `form-delete` and MCP `delete_form` all reach it. It

- refuses a reserved name, an unregistered name, a form with stored submissions (the listing's
  `row_count` above 0) and a call without `confirm` naming the form;
- reads the form's store path through its handler, unlinks `lazysite/forms/NAME.conf`, and calls
  `_remove_form_leftovers`;
- removes `lazysite/forms/NAME.rules` and the default `lazysite/forms/submissions/NAME.jsonl` when
  that file is 0 bytes (SM1509, shipped in 0.17.7);
- keeps, and names in the answer's `kept` list, a non-empty default submissions file, a store
  configured elsewhere, `forms/templates/NAME.md` and any held submission in `verify.jsonl`.

It does not touch `lazysite/forms/submissions/.NAME.jsonl.lock`, which `Util::store_lock` creates
beside the store on the first submission (the sidecar is `.<file name>.lock`) and which nothing removes.

`lazysite check` (`report_orphan_form_files` in `tools/lazysite-check.pl`) names a `.rules` file and
an EMPTY `.jsonl` with no registered form. It does not name a `.lock` or a non-empty `.jsonl`, so
the two submissions files the rollout found are either empty ones the check names, or
files the check would not have listed; the report on the edge site does not say which, and
it does not say whether a delete before 0.17.7 left them.

# What is asked

R1
: A form delete removes the form's submissions lock beside the submissions file it removes, and
  lists it in `removed_files`. A lock beside a file the delete keeps stays.

R2
: `lazysite check` names a submissions lock whose form has no registration and whose
  submissions file is absent, with the command that removes it, as it does the rules and empty
  submissions files.

R3
: The filing's open question for the release manager: a non-empty `.jsonl` with no registered form
  (personal data, kept on purpose by the delete) is named by the check today only when it is
  empty. Say whether the check should name a non-empty one too, with a remedy that keeps the rows
  (move, not `rm`).

# Test

A delete in `t/unit/manager` that submits once (so the lock exists), deletes the empty form and
holds that no `NAME.rules`, `NAME.jsonl` or `.NAME.jsonl.lock` remains. It fails against the code at
0.17.8, which leaves the lock.

# Built (n907)

R1
: `_remove_form_leftovers` removes `.NAME.jsonl.lock` when the form's default submissions file is gone (removed, or never there) and lists it in `removed_files`. A lock beside a file the delete keeps stays. t/unit/manager/983 makes the lock with `Util::store_lock`, so the name the delete looks for is the name the engine creates.

R2
: `report_orphan_form_files` names a `.NAME.jsonl.lock` with no `NAME.conf` and no `NAME.jsonl` beside it, in the same warning and with the same `rm`, and the clean line is unchanged. t/tools/801.

R3
: BUILT AS A WARN, PENDING THE RELEASE MANAGER'S RULING. A non-empty `submissions/NAME.jsonl` with no `NAME.conf` is named on its own line ("hold submissions but have no registered form"), with `mv -- FILE DESTINATION` and never an `rm`; it is not in the `rm` list, `--fix` does not touch it, and the check removes no data. A store a handler registration names by path in `handlers.conf` is a shared store and is not named. The question stays open: whether the check should name a non-empty orphan at all, or leave it to the operator.
