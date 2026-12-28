---
id: SM1673
title: "SM1673: a form's time token is bound to no form or page, and the form handler answers with its extension switched off"
subtitle: "The token a page carries proves only a time, so a token taken from any public page is accepted for any form's name, a form on a gated page included; and the handler, run by name, does not ask whether its extension is enabled."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - seen on 28 December 2026 by the security read of SM1662 step 4, by a direct anonymous POST to the form handler on a scratch site. Long-standing behaviour of the handler, unchanged by SM1662. The second point was not checked behind a real web server. It needs the owner's ruling on whether either is wanted."
raised: 2026-12-28
raised-by: "the lazysite dev agent, from the security read of SM1662 step 4"
area: forms
---

# What was seen

Two things about `extensions/form-handler.pl`, each seen by posting to it directly as a visitor with no account. Neither was changed or made reachable by SM1662; its form tool is narrower than a direct POST, since it must load the form's page first.

1. **The time token names no form and no page.** `_tk` is an HMAC of `_ts` under the site's form secret (`check_timestamp`). A token taken from one public page was accepted for another form's name. So a form that sits only on a page behind a sign-in, a payment or an address rule can be submitted by anyone who knows its name, with a token from any public page that holds a form. The handler's other checks (validation, the rate limit, spam assessment, the confirmation hold) still apply.
2. **The handler answers with its extension switched off.** With the form-handler extension disabled in the registry, a POST to the handler program was accepted and stored. The handler does not read the registry, and the installer links it into `cgi-bin` by name. This was seen by running the handler as a program; it was not checked behind a real web server.

# What is not known

- Whether any live site relies on a page's gate to limit who may submit a form.
- Whether a web server configuration in use stops the second case.

# What is asked

A ruling on each:

1. Whether the token should be bound to the form's name (and perhaps the page), so a token is good only for the form it was issued with; and whether a form on a gated page should need the page's gate to be met at submission.
2. Whether a disabled form-handler extension should refuse a POST.

# Related

- SM1662: the public tool set; step 4's section records these under "Seen and left".
- SM501, SM888: the token's window and its shown refusals.
