---
id: SM762
title: "SM762: email bodies as markdown templates with the submission's fields in scope"
subtitle: "Filed from the sites agent's request of 2026-09-06; the operator asked for it to be put to dev. Verified against the engine: the smtp handler's body is generated and fixed - three config fields, one of them a subject prefix, and no template anywhere in the mail path."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (0.17.3): BUILT on branch claude/n854-a-form-mails-its-submitter (awaiting the release manager): Markdown templates in lazysite/forms/templates/ word an smtp handler's mail, a form's acknowledgement and a confirmation, as text and HTML from one source. Decisions below."
---

# The need

The wording of a message to a customer is content, owned by whoever edits the
site's content. Today every notification from every form on every site is the
same generated shape, differing by a subject prefix, and no site can say
"thank you for asking about X - here is what happens next".

# What the source says (2026-09-06, main at SM760)

`plugins/form-smtp.pl` builds the body from the non-internal fields as
`label: value` lines (`_build_body`, ~line 259), wraps uploads as
multipart/mixed, and sends via sendmail or SMTP. Its config is `from`, `to`,
`subject_prefix`, the transport settings, and `attach`. There is no template,
no interpolation, no per-form wording. The agent's reading is correct.

The engine renders markdown in the page pipeline and has a variable
mechanism there; neither reaches the mail path.

# The shape (from the request; agreed)

A handler names a template; the template is markdown; the submission's
fields are in scope; the engine renders it to the body at send time, text
part and HTML part from one source.

# Decisions the build needs (the release manager's)

| # | Question | The request's lean | Note from the source |
| --- | --- | --- | --- |
| 1 | Where templates live | engine-owned, `lazysite/forms/templates/`, not the content tree | the pandoc plugin's `brand_dir` reasoning applies: a template in the docroot answers an anonymous request. Against: authors reach content, not `lazysite/`. A middle: templates under `lazysite/forms/templates/`, editable from the Forms manager page and over MCP by `manage_forms`, never served |
| 2 | Escaping | every value inserted as text, never markup; HTML part escaped | non-negotiable; and no value may reach a header |
| 3 | The subject | template it too, stricter | strip CR/LF and control characters; refuse the send if a value would put a newline in a header |
| 4 | Missing variables | refuse to send | for a message that must not go out malformed; a form that gained a field renders empty for that field only |
| 5 | Scope | the submission's fields; site name and a link back; nothing about the visitor beyond what they typed | agreed |

# Relationship

SM761 (confirmed opt-in) is the first message that needs a body worth
sending; each stands alone. SM184 (publish by email) is a different thing -
inbound mail, not outbound wording.

# What was built (branch n854)

`Lazysite::FormMail` renders a template to `{ subject, text, html }` from one source. The
template is `lazysite/forms/templates/NAME.md`; its first line may be `Subject: ...`, the
rest is Markdown with `{{name}}` placeholders. Three places name one:

- an `smtp` handler's `template` (the operator's copy, and the submitter's acknowledgement
  when that handler sends one): the submission's fields are in scope;
- a form's `acknowledge_template`, instead of `acknowledge_message`;
- a form's `verify_template` (SM761).

The Form SMTP extension's composed-message path takes an optional `html` and sends
multipart/alternative, text part first.

| # | Decision, as taken |
| --- | --- |
| 1 | Templates are engine-owned, under `lazysite/forms/templates/`, never served. A template is a file the operator places there; editing from the Forms manager page and over MCP is **not built** (no existing editor reaches that directory; it would be its own piece of work). The handler save and `form_conf_problems` check that a named template exists. |
| 2 | Every value is text. The HTML part is made from the template alone, each placeholder held as an inert word, and the escaped value put in afterwards; so a value of `[x](http://evil)` or `<b>` is never markup (t/tools/710, 712). The text part carries the value as typed. |
| 3 | The Subject is templated and stricter: a value with a line break in it refuses the send; tabs become spaces; 200 characters at most. The transport folds CR/LF again. |
| 4 | A template naming a variable the send does not have, or holding a `{{` that is not a placeholder, refuses the send, naming it. |
| 5 | Scope: the submission's fields for an smtp handler (the operator's own copy; the submitter's acknowledgement from that handler already echoed the fields, SM877). For `acknowledge_template` and `verify_template` **the submission is not in scope**: those go to an address a visitor typed, and ruling 123's rule is that the visitor chooses the recipient and never the words. They get `site_name`, `site_url`, `form_name` (and `confirm_link`, `expires_in` for a confirmation). The engine's variables win over a submitted field of the same name. |

Why not Template Toolkit, which notification rules use: it puts a value into the template's
text, which is the Markdown injection decision 2 rules out; a form template needs only
placeholders. A template message carries no attachments (the handler save refuses `template`
with `attach_files`).
