---
id: SM1527
title: "SM1527: a site-wide spam keyword list, on by default, with an editor"
subtitle: "spam_keywords is per form and empty by default, and the manager cannot edit it; a site owner asks for one list every form uses, a per-form opt-out, and a screen for the words."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-29
raised-by: "a site owner, through the sites agent, after scripted enquiry-form probes (see SM1526)"
area: forms
status-note: "CANDIDATE: request recorded; design open; not built."
---

# What was seen

Scripted probes of a contact form repeated a constant set of values (a placeholder telephone number,
'Test Company', 'Test'). The owner's only tools were `spam_keywords:` in the form's `.conf`, which is
per form and empty by default, and deleting rows by hand. The owner added the words from the shell:
the manager has no place to edit `spam_keywords`. Nothing feeds a form outcome into the bad-URL
blocker.

The owner's words: "can this be json file rather than in form? its likely to be common, and should
be included by default on forms, an opt-out would be useful for edge cases."

# What is asked

R1
: One site-level JSON list of spam keywords (under `lazysite/forms/`), applied to every form by
  default. A missing file means an empty list.

R2
: A per-form opt-out in the form's conf, for a form whose genuine posts contain a listed word.

R3
: A form's own `spam_keywords:` still adds words of its own on top of the site list.

R4
: The manager edits the site list and shows, per form, whether it opts out and its own words; the
  editor needs the capability that edits form settings today.

R5
: A match is handled exactly as a per-form `spam_keywords` match is today; this request adds no new
  outcome.

Not asked here: feeding a form outcome into the bad-URL blocker; that is a separate decision.

Filed by the lazysite developer agent (n903).
