---
id: SM1613
title: "SM1613: the check calls a live form's rules file a leftover, and the render rewrites it on every view"
subtitle: "On edge, lazysite check warned that two form rules files belong to no registered form and were left by a form delete. Both forms are on live pages with no delivery target, and the render writes their rules file on every view."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-20
raised-by: "the sites agent, edge on 0.17.20 host evidence, 20 December 2026"
area: forms
status-note: "SHIPPED (next release) - the render records the page (and its content root) in NAME.rules and writes the file only when its content differs (atomic, 0640); the check names a file whose page still has the block as a note, gives a file with no page recorded its own note (no rm), and keeps "left by a form delete" for a gone page (t/unit/forms/1613, t/tools/1613)."
---

# What happens

After the 0.17.20 rollout, `lazysite check` on edge warned:

> 2 form file(s) belong to no registered form: .../lazysite/forms/1314e-token-age.rules, .../lazysite/forms/partner-proof.rules - left by a form delete; a new form of the same name would pick up a rules file

The sites agent found both files rewritten during a crawl (15:52 and 15:58 UTC). `_write_form_rules` (`lazysite-processor/forms.pm`) writes the rules file on every render of a `:::form` block. Both blocks are on live pages (`/1314e-token-age` on edge; the providers home page, `form: partner-proof`); neither form has a delivery target, so neither is in the form list. Deleting the files, as the warning implies, changes nothing: the next view writes them again.

# What is asked

1. The check tells a rules file whose form block is on a page (a form with no delivery target) from one whose form is gone, and words each for what it is; the "left by a form delete" text only for the second.
2. The render writes a rules file only when its content changes (compare before writing), so a page view is not a write.
3. Tests for both classes and for no write on an unchanged view.

# Order

Small. The write on every view also matters for a read-only or busy docroot.
