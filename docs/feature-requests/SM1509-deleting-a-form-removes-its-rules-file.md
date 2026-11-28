---
id: SM1509
title: "SM1509: deleting a form removes its rules file"
subtitle: "Removing a form's registration leaves lazysite/forms/NAME.rules behind; the delete takes the rules file with it, or says it kept it."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-28
raised-by: "the sites agent, walking the 0.17.5 test plan on edge.explore; filed at the release manager's request"
area: forms
status-note: "SHIPPED (PENDING): built on n889. R1-R3: one delete routine removes the rules file and an empty submissions file, answers removed_files and kept; the check names orphans. t/unit/manager/981, t/integration/822, t/tools/793."
---

# What was seen

On edge.explore at 0.17.5, the sites agent created a test form, `zz77-form`, then removed its
registration and its submission. Afterwards `lazysite/forms/zz77-form.rules` was still on disk.
`lazysite check` listed it, among the files the site user cannot read. The operator deleted it by
hand, and the next check no longer listed it.

A rules file left behind:

- holds a form's patterns after the form is gone;
- shows up in the check as a finding nobody can act on from the manager or MCP;
- would be picked up again by a new form registered under the same name.

# What is asked

R1
: Deleting a form registration (the manager, the control API `form-delete`, MCP `delete_form`)
  removes its `lazysite/forms/NAME.rules` in the same step. The delete's answer lists every file it
  removed.

R2
: If the rules file cannot be removed, the delete still removes the registration and says which
  file it kept, and why.

R3
: `lazysite check` names a `.rules` file that no registered form owns, with the command that
  removes it. That covers files already left behind by earlier deletes.

# To find out first

- Which other per-form files a delete leaves: the empty submissions file
  (`lazysite/forms/submissions/NAME.jsonl`, also seen on edge), templates, verify holds. Decide
  whether a delete removes each one, or keeps it (the submissions may be wanted) and says so.

Filed by the lazysite developer agent.
