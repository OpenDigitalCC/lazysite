---
id: SM1535
title: "SM1535: a form checks that an email address can be delivered to before it accepts it"
subtitle: "Spam and mistyped addresses pass every current check. A form that asks for it checks the address's domain, its mail servers and, by choice, the mailbox, while the visitor is told the address is being checked."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-30
raised-by: "the release manager, in chat, after the ctrl-exec.com contact-form spam (sites agent observation, 2026-11-30)"
area: forms
status-note: "SHIPPED (0.17.12): BUILT on n948 (for the release after 0.17.11, pending). `email_check: domain|mailbox` in a form's conf; Lazysite::EmailCheck (Net::DNS, a Recommends); refusal sentence, `_email_unverified`, six-second budget, 24 h cache, five an hour per address; the page says it is checking; `lazysite check` probes port 25 for a mailbox form. Ruling 342."
---

# What was seen

The ctrl-exec.com contact form held 16 submissions, 13 of them product spam, and a scripted test series
posted to several sites. Every one passed the honeypot, the time token and the rate limit. Several used
addresses that look made up.

# What is asked (ruling 342)

R1
: **The checks, in order, each only if the one before passed.**
  - The address's syntax.
  - The domain: its MX records, falling back to A or AAAA. A domain that publishes a null MX (RFC 7505)
    is refused.
  - By choice, the mailbox: the mail server is asked over SMTP whether it accepts the recipient
    (`RCPT TO`), and the session is closed without sending.

R2
: **A refusal is a definite answer only.** These refuse: no such domain, no mail server, a null MX, and
  a permanent "no such user" (5xx) for the recipient. A temporary failure (greylisting, 4xx), a timeout,
  or a server that accepts every address is not proof either way: the submission is accepted and marked
  `_email_unverified` with the reason, so the owner can see it.

R3
: **About six seconds in all.** The form says "Checking your email address…" and disables its button
  while the check runs. When the budget is spent, the submission is accepted as unverified.

R4
: **Per form.** A form sets `email_check: domain` (DNS only) or `email_check: mailbox` (DNS and the SMTP
  question). Off by default. The mailbox check is opt-in because it connects to port 25. Many hosts
  block outbound port 25, and repeated probing can harm the sending host's mail reputation.
  `lazysite check` says when port 25 is blocked on a site that asks for the mailbox check.

R5
: **No abuse of the check.**
  - It runs only on a real submission, after the honeypot, the time token and the rate limit pass, so a
    form cannot be used to make the server probe hosts.
  - Results are cached per domain (and per address for the mailbox check) for 24 hours.
  - A cap per address per hour.
  - Nothing about the probe is shown to the visitor beyond accepted or refused.

R6
: **Privacy.** The address goes to its own mail provider, nowhere else. Nothing is kept beyond the
  submission and the cache. One sentence is added to POLICY.md's data-protection text.

# What a build must keep true

- The DNS and SMTP clients have bounded timeouts. A slow server never holds a worker past the budget.
- Under the pool, the check does not take the page worker for longer than the budget (SM1512, SM1534).
- Tests run against a stand-in DNS resolver and a stand-in SMTP server. No real network is used.

Filed by the lazysite developer agent.
