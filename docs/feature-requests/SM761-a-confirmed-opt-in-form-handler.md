---
id: SM761
title: "SM761: a confirmed opt-in form handler - the confirm link is the only path to the payload"
subtitle: "Filed from the sites agent's request of 2026-09-06, raised while designing an evaluation-download form on sites.lazysite.io; the operator asked for it to be put to dev. Verified against the engine: no site can mail a submitter today, so the primitive is absent, not merely unused."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (0.17.3): BUILT on branch claude/n854-a-form-mails-its-submitter (awaiting the release manager): verify_field in a form's conf holds the submission, mails a single-use expiring link, and runs the handlers on confirmation; register entry drafted. Decisions below."
---

# The need, in one sentence

A form that gives the visitor something back - a download, an evaluation, a
key, an account - must not give it to an address nobody has proved, because
otherwise the form is a way to make the site mail a stranger with a payload
on the sender's behalf.

# What the source says (2026-09-06, main at SM760)

- The `smtp` handler (`plugins/form-smtp.pl`) sends one message, to the fixed
  `to` in `handlers.conf`, with a generated field-dump body. **Nothing in the
  forms pipeline sends mail to the submitter.** The agent's reading of the
  docs is correct against the code.
- `form-submission-confirm` (SM216) is the **operator's** confirmation of a
  submission from the manager - not a visitor's proof of address. The name
  will collide; the build should pick another word (`verify`).
- The bot defences (honeypot, HMAC window, spam assessment and quarantine) are
  all about the submitter, none about the address. The agent's table is
  right.
- The pieces the build would use exist: `lazysite/forms/smtp.conf`, the JSONL
  store, the `table` handler's declared data table, the dispatch pipeline,
  notifications.

# The shape (from the request; agreed as the right shape)

1. On submission, record the row **unverified** and mint a single-use,
   expiring token.
2. Send a **minimal** message to the submitted address: what was asked for,
   the confirm link, nothing of value.
3. On the click, mark the row **verified**, and only then dispatch the
   handlers that deliver the payload.
4. Three visitor-facing states the site can render: check your mail;
   confirmed, here it is; that link has expired.

**The confirm link is the only path to the payload.** A design that sends
the payload first and confirms afterwards solves neither risk.

# Decisions the build needs (the release manager's)

| # | Question | The request's lean | Note from the source |
| --- | --- | --- | --- |
| 1 | Where the click lands | a form-handler endpoint | `form-handler.pl` is POST-only by design; a GET verb wants its own route and its own rate limit |
| 2 | Where the token and flag live | engine-owned store, not content | `lazysite/forms/` already holds `smtp.conf` and the JSONL store; a per-form `verify.jsonl` beside the submissions is the smallest honest home |
| 3 | What fires on verification | second dispatch of the remaining handlers | the simplest model; handlers would declare `after: verify` or the form would list `verify` first |
| 4 | Quarantine | a quarantined row sends no confirmation | must hold, or the quarantine is bypassed by the mail it suppresses |
| 5 | Resend | bounded, with a cooldown | one open token per (form, address); a resubmit resends the same link, no new token, cooldown ~10 min |
| 6 | Expiry | a working day | 24 h; an expired link says so and offers the form again |
| 7 | The consent record | keep the click deliberately | timestamp, the form's page path and its content version at the time (the content history has it), the address - this is the evidence eleven-year-old records lacked |

# Relationship

SM762 (markdown email templates) supplies the words this message needs; each
stands alone.

# What the build found, and what was built (branch n854)

One claim in "What the source says" is stale. **A form can mail its submitter**: SM877
(an smtp handler's `mail_the_submitter_field`) and SM1362 (a form's `acknowledge_field`)
do, under per-recipient and per-site caps counted in `submitter-mail.jsonl`, never for a
quarantined submission. What was absent is the part that matters here - a submission that
waits for the address to be proved. The build reuses the address rule (SM1017), the caps and
the transport, and adds the hold.

Built, in the form's conf (`verify_field`, `verify_subject`, `verify_message`,
`verify_template`, `verify_expiry_hours`, `verify_done`, `verify_expired`):

- On submission the row is **held** in `lazysite/forms/verify.jsonl` (`Lazysite::FormVerify`),
  not stored and not delivered; the address gets one minimal message with the link, and the
  visitor is told to check their mail (outcome `ok-verify`, mirrored in the processor's banner
  and held by t/lint/156).
- The token is 256 random bits; the store keeps its SHA-256. Single-use (taking removes the
  entry), expiring (24 h by default, 1 to 168), one open hold per form and address.
- The link is `form-handler.pl?verify=TOKEN`. GET shows a page and changes nothing (a mail
  scanner fetches links); the POST it sends confirms, runs the form's handlers on what was held,
  records the consent, and goes to `verify_done` (or says "Confirmed"). An expired link goes to
  `verify_expired`; a used or unknown one says so.
- Quarantine: a quarantined submission is **not held and mails nobody**; it takes the ordinary
  path, where every handler that writes to a submitter already refuses it (SM913).
- The consent record, `lazysite/forms/consent.jsonl`: time, form, page, address, the
  submission's source address, and a hash of the wording sent. Written by a confirmation only.

The decisions, as taken (each is the filing's lean unless said):

| # | Decision |
| --- | --- |
| 1 | The click lands on `form-handler.pl` itself, `?verify=`, GET and POST - not a new CGI. Not rate-limited separately: the token is 256 bits and a lookup is one bounded read (at most 500 holds). |
| 2 | `lazysite/forms/verify.jsonl` beside the other form stores (the `forms` store entry in `Lazysite::Stores` names the module). |
| 3 | The form's handlers run, once, on confirmation - no `after: verify` flag on handlers. A form is a confirmed opt-in or it is not. |
| 4 | Quarantined: not held, no mail (above). |
| 5 | Resend: a second submission inside ten minutes sends nothing and says "check your mail"; after that it replaces the hold (a new link, the old one dead) rather than re-sending the same link, because the store keeps only a hash. |
| 6 | 24 h default, `verify_expiry_hours` 1 to 168. |
| 7 | Kept as above. `page` is the page path the form was posted from; the content version is not recorded (the content history keys on the page and the time, both present). |

Not built: a confirmation message that carries submitted fields (see SM762: the message goes
to an address nobody has proved, so the site's values only); uploads on a confirmed form (it
refuses `no-uploads`); a manager page for held submissions (the store is read with
`lazysite check` for faults only).
