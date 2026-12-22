---
id: SM1619
title: "SM1619: the password reset mail is laid out as a form submission"
subtitle: "The mail from /forgot has a right link, a subject that ends `Set your password - ` with nothing after the dash, a body headed `Form submission` with the text under `message:`, and a closing `Submitted:` and the requester's IP address."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - The reset mail goes through Lazysite::Notify::send_mail, as the import's does: it needs form-smtp listed in lazysite.conf extensions, and mail.per_hour applies. /login offers Forgot password only then. A refusal is audited without the address; /forgot answers as before. Subject: Set your password for <site name>; body: text and link. Test: unit/auth/1619."
raised: 2026-12-20
raised-by: "the sites agent, sites.lazysite.io on 0.17.2, 20 December 2026"
area: auth
---

# What happens

Seen on a multi-domain instance running 0.17.2; the reset mail text is the same on main (0.17.20 and later). The mail from `/forgot` arrives and its link is right. Its subject is `Set your password - ` with nothing after the dash. Its body is headed "Form submission", with the text indented under `message:`, and ends with "Submitted:" and the requester's IP address.

The cause on main: `_send_setup_email` (`lazysite-auth.pl:1390`-`:1417`) pipes `config => { to, subject_prefix => 'Set your password - ' }` and `form => { message => ... }` to `form-smtp.pl --pipe`. `send_email` there lays out a form: the subject is the prefix plus the first of the form's `subject`, `name` or `email` fields (`extensions/form-smtp.pl:375`-`:381`), and the form has none, so the prefix stands alone; the body is the form's fields and the `Submitted:` and `IP:` lines (`:370`-`:372`).

The extension already takes a composed message (SM1020, `send_message`, `extensions/form-smtp.pl:128`-`:129` and `:428`), and the account import mails its claim link that way, with the subject `Set your password` and its own text through `Lazysite::Notify::send_mail` (`lib/Lazysite/Manager/AccountImport.pm:345`-`:354`). About 680 migrated members of one site will meet the reset mail first.

# What is asked

1. `_send_setup_email` sends a composed message: a plain subject carrying the site name (for example `Set your password for <site name>`), the text, and the link, with no form heading, no `message:` indent, and no requester address in the body.
2. Say whether the reset mail goes through `Lazysite::Notify::send_mail` as the import's does, which brings its hourly bound (`mail.per_hour`, `lib/Lazysite/Notify.pm:524`) and the extension-enabled check, or straight to the extension's composed path without the bound. The bound may be wanted on a request anyone can make; it may also stop a flood of resets from sending mail to members. State the choice and test it.
3. A test that the mail built for a reset has a subject with the site name and no trailing dash, a body without `Form submission` or `Submitted:`, and the link; run against a fake transport, as the import's mail test does.

# Order

Small. The link and the one-time claim are unchanged.
