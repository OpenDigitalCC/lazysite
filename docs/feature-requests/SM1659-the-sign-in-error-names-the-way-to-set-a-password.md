---
id: SM1659
title: "SM1659: the sign-in error names the way to set a password"
subtitle: "A site that imported its members without passwords answered each first sign-in with \"Invalid username or password.\" and nothing else, and a reset asked for an account with no email address went nowhere in silence. The page now names Forgot password, and the operator is told of the reset that could not be sent."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - The starter sign-in page's one error text says the username and password did not match and, where the page offers Forgot password, that a person with no password yet sets one with it. A reset for an account with no email answers as before; the log and audit name it; lazysite check counts such accounts. Tests: unit/auth/1659, 1660."
raised: 2026-12-24
raised-by: "the lazysite sites agent, 24 December 2026"
area: auth
---

# What happened

A site imported its members without passwords, by design: each sets one through "Forgot password?". A member who tried to sign in was answered as for a wrong password (`?error=1`, the same delay; SM798 made it so, so the answer does not show which accounts exist). The starter sign-in page then said "Invalid username or password." and nothing else. The member tried another name and gave up without reaching the reset.

Second, `_forgot_dispatch` in `lazysite-auth.pl` returned silently for an account with no email address. The person saw "if an account matches, a link has been sent", nothing arrived, and the operator learned of it only if they read the log.

# What changed

1. **One text for every failed sign-in.** The starter page (`starter/lazysite/templates/system/login.md`) shows, for `?error=1` and any other error value it has no text for: "That username and password did not match." and, where the page offers the link, " If you have not set a password on this site yet, use "Forgot password?" to set one." The text is the page's, chosen by the query value alone, so it cannot differ by cause. A wrong password, an unknown account, an account with no password and a disabled account already answer the same bytes from the auth script (a redirect to `/login?error=1`); test 1659 compares the four whole answers.
2. **The hint follows the link.** The sentence about "Forgot password?" is inside the same condition as the link at the foot of the page, `smtp_configured` (SMTP settings saved and the Form SMTP extension listed in `lazysite.conf`; `_smtp_configured` in `lazysite-processor/render.pm`, SM1619). Where the site cannot send mail the text is the first sentence only and names no route that is not there.
3. **Translation.** The sign-in page's strings are plain English in the page; there is no catalogue entry for them (the engine's chrome strings, `chrome_string`, cover the layout, not this page). The string is in the page with the others, and no language needed adding.
4. **A reset for an account with no email.** The visitor's answer is unchanged: `?reset=1`, the same as for an unknown account (test 1660 compares them whole). The log gets a WARN line naming the account ("forgot-password: no reset sent, the account has no email address") and the audit trail a `forgot` row, status `fail`, "no reset could be sent - the account has no email address". Only a username is matched, only for an account that is not disabled and is interactive; an unknown name leaves nothing. This holds with and without SMTP configured.
5. **`lazysite check` counts them.** The manager has no page that lists accounts needing attention, so the count is in the check: "N accounts have no password and no email address (names, up to five)", a WARN with the two remedies (give an address, or mint a claim link by hand); OK when there are none. A disabled account and a token-only one are not counted. The count includes a local-only operator account that has neither, which can sign in from this machine only.

# How a site picks it up

A site with its own `login.md` is not changed: that is its content. A site with no `login.md` of its own is served the engine's default under `lazysite/templates/system/`, so it has the new text after the upgrade. A site that holds a copy of the starter page keeps what it has, as for any starter page (SM1285); `lazysite starter --docroot D --list` shows whether the copy is unmodified, and `--remove-unmodified` removes an unmodified copy so the default serves. A site with its own page can copy the sentence from the starter page.

# Tests

- `t/unit/auth/1659-a-failed-sign-in-names-the-way-to-set-a-password.t`: the four whole answers byte-identical; the page text; the hint present with mail and absent without; any other error value shows the same text.
- `t/unit/auth/1660-a-reset-for-an-account-with-no-email-is-told-to-the-operator.t`: the no-email reset answers as an unknown account, with and without SMTP; the log line; the audit row; nothing for an unknown name; the check's count and its OK line.
