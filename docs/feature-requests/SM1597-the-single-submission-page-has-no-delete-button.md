---
id: SM1597
title: "SM1597: the single-submission page has no Delete button"
subtitle: "A notice links to one submission at /manager/submission?file=...&id=..., where the operator reads it. To delete it they must go back to the list and find the row again. The page should offer Delete, as each row of the list does."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - submission.md offers Delete in #sub-actions to manage_forms with read_submissions (manager_caps); it calls form-submission-delete behind the list's mgConfirm and the layout's CSRF token, then says so and goes to the form's list; a failure shows the error. Test: t/unit/manager/1583."
raised: 2026-12-19
raised-by: "the owner, from a client site's manager"
area: manager
---

# What happens

`starter/manager/submission.md` shows one stored form submission (SM938 D5), addressed by `file` and `id`; a notice in the bell links straight to it. Its toolbar (`#sub-actions`) has no Delete.

The list page, `starter/manager/submissions.md`, has a Delete button on every row (`deleteSubmissionRow`, line 357, calling `form-submission-delete`) and a bulk delete (SM187). So an operator who opened a spam submission from its notice has to go to the list, find the same row and delete it there.

# What is asked

1. **A Delete button on the single-submission page**, in `#sub-actions`, calling the same `form-submission-delete` action with the page's `file` and `id`, behind the same confirm dialog the list uses (`mgConfirm`, danger, naming the form).
2. **Shown only to someone who may delete**: the same condition as the list's row button (`manage_forms` with `read_submissions` on the cookie path). No new action and no new capability.
3. **After a delete**, the page says so and returns to the form's list, with the deleted row gone. A failed delete shows the server's error and leaves the page as it was.
4. **A test** in the manager page tests: the button is present for an operator with the capabilities and absent without them, and a delete from the page removes the row.

# Not asked

- No change to `form-submission-delete`, its capabilities or the API/MCP grant `delete_submissions`.
- No undo.

# Order

Small. A manager-page fix; it may land during the feature freeze if the owner wants it.
