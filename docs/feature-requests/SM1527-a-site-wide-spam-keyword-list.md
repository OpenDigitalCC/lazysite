---
id: SM1527
title: "SM1527: a site-wide spam keyword list, on by default, with an editor"
subtitle: "spam_keywords is per form and empty by default, and the manager cannot edit it; a site owner asks for one list every form uses, a per-form opt-out, and a screen for the words."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-29
raised-by: "a site owner, through the sites agent, after scripted enquiry-form probes (see SM1526)"
area: forms
status-note: "SHIPPED (PENDING): built on n907, R1-R5. The list is lazysite/forms/spam-keywords.json; opt-out is site_spam_keywords: off; actions spam-keywords-read, spam-keywords-site-save, form-spam-save (manage_forms; MCP twins). t/unit/forms/151, t/unit/manager/984."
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

# Built (n907)

R1
: `lazysite/forms/spam-keywords.json`, read by `Lazysite::Handlers::site_spam_keywords`, the one reader the form handler and the manager share. No default words ship. A missing file is an empty list; a file that is not valid JSON or not an array of strings (a nested value or `null` counts) is logged once per submission and read as empty.

R2
: `site_spam_keywords: off` in the form's conf, read with the spellings `quarantine:` takes (`0 off no false disabled`); anything else, and absence, is on. `quarantine: off` still turns every content signal off, the site list included.

R3
: The form's own `spam_keywords:` words are matched first, then the site's: the union, first match wins, so a form that matched on its own list gives the reason it always gave.

R4
: The Handlers page: a Spam keywords card (the site list, one word per line) and, in each form's card, the opt-out and the form's own words. The actions are gated `manage_forms`, the capability that saves a form's settings today: `spam-keywords-read`, `spam-keywords-site-save` (instance-wide, so refused to a domain-confined caller before dispatch) and `form-spam-save` (the form rule). MCP twins `get_spam_keywords`, `set_site_spam_keywords`, `set_form_spam_keywords`; lint 23 pairs them. Writes go through `_write_text`, which holds `Util::store_umask` and keeps a new store file 0660.

R5
: The match is `_spam_assessment`'s existing loop over a longer list: the same case-blind substring, the same `keyword 'x'` reason, stored and flagged `_quarantined`. No new outcome.
