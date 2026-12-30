---
id: SM1692
title: "SM1692: Forgot password gives an account with no email address the same answer as an unknown one, so its owner cannot recover it"
subtitle: "A site moved from an older one holds many accounts with no address. Forgot password answers them as it answers a name that does not exist, no link goes out, and the member believes the site has lost the account. The sites agent relays a ruling from the owner for a different answer."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - relayed by the sites agent on 29 December 2026; the owner answered \"As relayed, configurable\" on 30 December 2026: a plain no-email answer and a request form that reaches the manager, behind a site setting. Default ruled the same day, \"Off: one answer for all\". Confirmed at this commit: the reset answers a no-address account as an unknown name. Nothing is designed."
raised: 2026-12-29
raised-by: "the sites agent, relaying a site owner, 29 December 2026"
area: auth
---

# What was asked

Relayed by the sites agent on 29 December 2026, from a news site (`example.test`). The sites agent quotes the owner as ruling, on 29 December: "As there are so many, if no email is registered, that should be stated - not what the email is but just that it is an account without an email address. Then we need an action - such as to notify of their requested email, then it's a human job to validate that the account belongs to the requester."

The owner confirmed it on 30 December 2026: "As relayed, configurable". That is the plain "no email on file" answer, and a request form that reaches the manager, both behind a site setting. The owner ruled the default the same day: "Off: one answer for all". By default the reset answers the same for every account, and a site turns the plain "no email on file" answer and the request form on.

As the sites agent set it out, four things are asked:

1. **Say it.** When the identifier is a username that names an interactive, enabled account with no address on file, the reset page says so: this account has no address on file, so no link can be sent. It never shows an address. An identifier that is an email address keeps today's generic answer.
2. **Offer the next step on that answer.** A short request form with the account name, the address they want on it, and a free-text "how we can tell it is you", rate-limited like the reset itself.
3. **Route the request to people.** The request is stored and the site's account approvers (a group setting, as registrations use) are notified. The engine changes nothing on the account by itself.
4. **A human decides.** From the request an approver confirms, out of band, that the requester owns the account, then one action sets the address and sends the setup link, or declines. Both are audited with the approver named. A request for an account that has since gained an address, or that already has a request open, says so and does not stack up.

# What was seen

As the sites agent reports: the site was moved from an older one, and many member accounts arrived with no address. Its sign-in page tells former members their password did not move and to use Forgot password. For an account with no address that cannot work. `handle_forgot` answers generically (`/login?reset=1`, "If an interactive account with an email on file matches, a one-time reset link has been sent"), no link goes out, and the member is left believing the site has lost the account. One did exactly that on 29 December: the account was present, `ui` on, `email` null. The operator could see it only through `_note_no_email`'s log and audit entry, and only when the member typed the username.

No account data is in the note or in this filing.

## The trade-off the note says the owner accepts

The sites agent writes that item 1 tells a visitor that a given username exists and has no address. It says the owner accepts that: on this site the usernames of everyone who has posted or commented are already public (bylines and `/?username=` links), and leaving many real members unable to recover their accounts costs more. It adds that a site that wants today's strict non-disclosure could keep it with a setting, "if the engine prefers one", and that the owner wants it on for this site. This is relayed. I did not check the claim that the site's usernames are public.

# What the code at this commit shows

Read at `51e04c39c`. Each statement is from reading the source. Nothing was run.

## The answer, and where it is written

- `handle_forgot` (`lazysite-auth.pl:1195-1217`) reads `identifier` (or `username`, or `email`) from the form, asks the rate limiter (`:1203`), runs `_forgot_dispatch`, and redirects to `<auth_redirect>?reset=1` for every identifier (`:1215`, "generic, otherwise always"). The one exception is a store the host cannot read, which redirects to `?error=unavailable` (`:1211-1214`, ruling 206).
- The words the visitor reads are not in the CGI. The starter sign-in page shows "If an interactive account with an email on file matches, a one-time reset link has been sent." when the query has `reset` (`starter/lazysite/templates/system/login.md:37-38`). A site with its own `login.md` shows its own text.
- The page that takes the identifier is `starter/lazysite/templates/system/forgot.md`, with one field, "Username or email" (`:30-31`). The link to it shows only where SMTP is configured (`login.md:96`).

## `_note_no_email`: what it logs and audits

`_note_no_email` (`lazysite-auth.pl:1450-1460`, SM1659) returns at once for an identifier that holds `@` (`:1452`). Otherwise it strips the identifier to `[a-zA-Z0-9_.-]`, returns unless that name exists in the user store, and returns if the account is disabled or not interactive (`:1453-1456`). For an account that passes, it writes one WARN log line, "forgot-password: no reset sent, the account has no email address", with the address of the request, and one audit row, action `forgot`, status `fail`, "no reset could be sent - the account has no email address", origin `ui` (`:1457-1458`). The visitor's answer is unchanged. SM1659's filing records this as built, with tests `t/unit/auth/1659` and `1660`, and `lazysite check` counts accounts with no password and no address.

## How many places decide "no email on file"

Three, all in `lazysite-auth.pl`, which I read:

- `_resolve_account` (`:1410-1442`). For a username it returns nothing unless the account's `email` value is true (`:1440`), so an address of `0` is none. For an identifier with `@` it returns the first account whose address matches, ignoring case (`:1430-1436`), so an account with no address can never match an address.
- `_forgot_dispatch` with SMTP configured (`:1250-1253`): `unless ( $user && $email )` calls `_note_no_email` and returns.
- `_forgot_dispatch` with no SMTP configured (`:1227-1246`): `_resolve_account` returns nothing for an account with no address, so `$user` is empty and the `elsif ( !$user )` branch calls `_note_no_email` (`:1242-1244`). With no SMTP, an account that has an address gets a bell and the operators' channel notice instead (`:1230-1241`).

`lazysite check` makes a fourth count, of accounts with no password and no address, in `tools/lazysite-check.pl` (per the SM1659 filing; that file was not read for this filing).

## How registrations notify approvers today

I found no setting named for account approvers. What I read:

- A registration form is an ordinary form. Its submission is stored, and nobody is mailed by default (`lib/Lazysite/Notify.pm:462-465`, ruling 158, SM1412). People are mailed only through a notify handler the form names. A handler's recipients may name a group, and each member account of it is mailed at the address on its account (SM1413, `lib/Lazysite/Outbox.pm:45`, `:137`; `docs/feature-requests/SM1413-a-notify-handler-can-name-a-group.md`). A group member with no address gets no mail and is counted as `no_address` (`Outbox.pm:735`).
- So "the site's account approvers (a group setting, as registrations use)" in the note is, in the code I read, a notify handler whose recipients are a group. Whether it is the setting the sites agent means I could not confirm.
- A separate group mechanism decides which groups an approved registrant joins (the flag "add anonymous user registrations to this group", `starter/lazysite/templates/docs/auth.md:315-317`). That is not about notification.
- The capability `approve_accounts` lets a group's members see the Submissions of forms that declare `account_email:` and approve them (`lib/Lazysite/ControlApi/Actions.pm:705-713`, SM979).
- A reset that cannot be sent because no SMTP is configured raises a notice to the operators for an account that exists and has an address (`lazysite-auth.pl:1230-1241`, `Lazysite::Notify::notify`, type `reset-request`). No such notice is raised for an account with no address.

## What an approver's action does today

`action_form_submission_approve` (`lib/Lazysite/Manager/Extensions.pm:2370`) takes a stored submission of a form that declares `account_email:`. It reads the address from the stored row, derives the username as the address's local part, and refuses, creating nothing and changing nothing, when an account of that name exists in any letter case (`:2443`) or another account already records the address (`:2449`). Otherwise it creates a new account with no password through the account tool's `account-approve`, places it in the registration groups, records the address, and mints a claim (`:2452-2470`). It is cookie-only, needs `approve_accounts` or `manage_users`, and its reason is SM268's (`Actions.pm:710-713`).

So the action the note asks for in item 4, which sets the address on an existing account and sends it a setup link, is not what this action does. It would refuse a request naming an existing account. The other pieces exist separately. The account tool can set an address (`tools/lazysite-users.pl:2389-2400`, `set USERNAME email VALUE`) and mint a claim for an existing account (`claim-create`, `:851`, `cmd_claim_create` at `:3159`). Both are reached through `users` on the manager's cookie channel (SM1691). Whether the Users page offers them together, and whether a link is mailed or only shown, I did not trace.

## The reset's rate limits

- `handle_forgot` asks `check_login_rate( $ip )` before it does anything (`lazysite-auth.pl:1203`). It is the same counter as sign-in: 5 attempts per 300 seconds per request address (`lib/Lazysite/Auth/LoginRate.pm:27-28`, `:155-156`). When it is over, the visitor waits `$LOGIN_DELAY` seconds and gets the generic answer (`:1206`, `:1215`).
- The limiter is the "login rate limit" extension. With it switched off, nothing is counted and every request is allowed, with a warning in the log (`LoginRate.pm:77-82`).
- A mail send has its own bound, `mail.per_hour`, through `Lazysite::Notify::send_mail` (`lazysite-auth.pl:1462-1467`, SM1619).
- There is no limit I found on a stored request, because no request is stored today.

## What SECURITY.md says today about the reset's non-disclosure

- The forgot-password answer is generic: `docs/SECURITY.md` records, in the SM1659 assessment, "The reset's answer is unchanged" and that the new log and audit rows are written "only when a visitor asks for a reset by that username, so a visitor can cause such a row for an existing, enabled, interactive account (and none for an unknown name)" (line 9126 onward, "threat delta").
- The ruling 206 row says the forgot-password answer "says only that the host is unavailable, the same for every identifier" for an unreadable store (`docs/SECURITY.md:5757-5775`).
- The operator's guide says: "The response is identical whether or not an account matched - it never reveals whether an account or email exists", and "The answer is the same whether or not an account exists, so the form cannot be used to find out who has one" (`starter/lazysite/templates/docs/auth.md:291-293`, `:339-341`).
- The same assessment lists, as residual risk, that a reset for an account with an address takes visibly longer than one for an unknown account, so a visitor can already tell those apart by time (SM1661, candidate, `docs/feature-requests/SM1661-a-reset-for-an-account-with-an-email-takes-longer-than-one-for-an-unknown-account.md`).

So today's control is a documented, tested non-disclosure of whether a username or an address matches an account, with one timing difference already filed. The note's item 1 would change that for a username that names an account with no address.

## What I could not confirm

- That the site's usernames are public, or how many accounts have no address.
- That the setting the note calls "a group setting, as registrations use" is the notify handler's group recipients.
- How the Users page presents set-address and setup-link together.
- Whether a stored request has a place to live (the forms pipeline, an account notice) or what the engine would hold for it. Not asked of the code.

# Points for the owner to rule

These come from the note and from what the code shows. They are listed, not answered.

1. **The disclosure.** Whether the reset page says, for a username that names an interactive, enabled account with no address, that it has none, and so confirms that the username exists. The note relays the owner's acceptance for one site. The note says the owner wants it on for this site. The owner's answer of 30 December 2026 makes it a site setting, and the default is ruled: off, "one answer for all", which is today's behaviour.
2. **What an address identifier does.** The note keeps the generic answer for an identifier that is an address. Whether that stands.
3. **The request form.** Which fields (the note names the account name, the address wanted, and a free-text "how we can tell it is you"), their limits, whether the address wanted is checked or confirmed by mail, and the rate limits (the note says "like the reset itself", which is the shared 5 in 300 seconds above, with its extension switched on).
4. **Who is notified.** The note says the site's account approvers, "a group setting, as registrations use". Which group, set where, and by which channel (mail, the bell, a notice); and what an approver is told, bearing in mind that the request holds an address a stranger typed.
5. **What the approver's one action does.** The note asks for one action that sets the address on the existing account and sends the setup link, or declines, each audited with the approver named. Today the approve action creates new accounts and refuses an existing one, so this is a different action. Which capability it needs (`approve_accounts`, `manage_users`, or another), whether an agent may prepare it (the note's pointer to SM1691) and a person confirm, and whether a setup link goes to the address the requester typed or to one the approver chose.
6. **A second request, or an account that has since gained an address.** The note says the engine should say so and not stack requests. What it says, to whom, and for how long a request stays open.
7. **Whether the engine should do more than the note asks.** Nothing in the note covers an expired request, a request for a disabled account, or what the visitor sees after sending one. Those are left to the owner to raise.

# Not checked

A live call; the Users page's own flow; the stored form of a request; `tools/lazysite-check.pl`; the claim that the site's usernames are public.

# Related

SM1691 (the same day: delegating account work to an agent over a token; the approver step in item 4 is the work an agent might prepare and a person confirm, and the account tool has no command that shows an address); SM1659 (the sign-in error text, `_note_no_email` and the check's count); SM1661 (a reset for an account with an address takes longer than one for an unknown name); SM1413 (a notify handler's recipients may name a group); SM979 (`approve_accounts`); SM673 (a visitor asks for an account and an operator approves it).
