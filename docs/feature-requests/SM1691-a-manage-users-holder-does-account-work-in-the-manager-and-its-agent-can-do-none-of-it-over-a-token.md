---
id: SM1691
title: "SM1691: a holder of manage_users can do account work in the manager and its agent can do none of it over a token"
subtitle: "The sites agent relays an owner's wish to hand everyday account work (look an account up, change one account) to an agent. The control API serves the account actions to a cookie session only, and the MCP tool list has no tool that reads an account."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - relayed by the sites agent on 29 December 2026 for a site owner; the owner answered \"Yes, plan it\" on 30 December 2026. Confirmed at this commit: the account actions are served over a cookie session only, no MCP tool reads or changes one account, and no command of the account tool shows an address. A design with its decision points goes to the owner before any build. Nothing is designed."
raised: 2026-12-29
raised-by: "the sites agent, relaying a site owner, 29 December 2026"
area: manager
---

# What was asked

Relayed by the sites agent on 29 December 2026, from a news site (`example.test`). The sites agent quotes the owner as wanting "the ability to delegate user management to an agent". The owner's request and the wording of it are the sites agent's report. The owner's answer of 30 December 2026 is under the next heading.

As the sites agent describes it, the owner wants to hand everyday account work to an agent: look an account up when a member reports a sign-in problem, and make the routine single-account changes (email, display name, groups, a setup link). The agent's partner account is already in a group that holds `manage_users`. The sites agent's reading is that what stops it is the channel, not the grant.

The sites agent asked for three things:

1. **Read over the token**, for a `manage_users` holder, in the API and as an MCP tool: find an account by login, display name or email, and one account's detail (login, display name, whether an address is on file and the address, groups, `ui` and WebDAV state, disabled or expiry, last sign-in, whether a setup claim is outstanding).
2. **Write over the token**, for the same holder: set email and display name, add and remove groups, and mint a setup or reset claim, each audited with the partner named as the actor, as the manager's changes are.
3. **The account tool's command line shows an account's email**, so a host-side check needs no hand-read of the settings file.

It also set out bounds it says the owner's rules imply. They are in the points at the end, as points for the owner.

# The owner's answer

The owner answered on 30 December 2026: "Yes, plan it". A design, with its decision points, goes to the owner before any build. The answer does not settle any of the points at the end, and nothing is designed or built yet.

# What was seen

On the news site on 29 December, with the sites agent's partner token:

- `users` answered "Action not available to token clients: users. It exists, but is served only to the manager UI over a cookie session."
- `users-detail` and `users-page` answered "Unrecognised action name".
- `actions-list` over the token (channel `token`, 100 actions) offered, for accounts, only `groups-list`, `group-set`, `group-delete` and the account-import actions.
- `groups-list` gave each group's member count and never the members.
- The MCP tool list had `list_groups`, `set_group`, `delete_group` and `stage_accounts`, and no tool for a user.

The case that brought it up: a member said Forgot password told him his account was missing, and the agent could not look the account up, see whether it had an email, or see its groups. The owner ran the account tool on the host and found it has no command that shows an address. See SM1692.

No account data is in the note or in this filing.

# What the code at this commit shows

Read at `51e04c39c`. Each line below is something read in the source. Nothing was run against a site.

## Which account actions exist, and their gate and channel

- **`users`** is one action of the control API. It has no entry in the token gate table `%GATE` (`lib/Lazysite/ControlApi/Actions.pm:75`; a read of the table finds no `users` key) and one in the action declaration with `cookie_cap => 'manage_users|create_sub_users|delegate_sub_user_creation'` (`Actions.pm:929`). Its parameter note names `list`, `users-detail` and `users-page` as sub-actions carried in the POST body, and `find` and `user` as two keys of that body (`Actions.pm:929`). So `users` is gated by capability on the cookie channel and absent from the token channel.
- **`users-detail`, `users-page`, `claim-create`, `account-approve`, `account-create`, `account-disable`, `passwd`, `token` and the rest** are not actions of the control API. They are values of `action` inside the body of a `users` call, passed to the account tool (`lib/Lazysite/Manager/Users.pm:310-560`, the tool run at `tools/lazysite-users.pl`, branches at `:576` `users-detail`, `:640` `users-page`, `:840` `account-approve`, `:851` `claim-create`). A search of `Actions.pm` for `claim-create` and `account-approve` as action keys finds none.
- **The group actions** `groups-list`, `group-set`, `group-delete` and `address-profiles` are in `%GATE` for `manage_users` (`Actions.pm:294-301`), so a token holding it reaches them. They are mirrored by the MCP tools `list_groups`, `set_group`, `delete_group` and `list_address_profiles` (`Actions.pm:752-755`, `:477`; `lazysite-mcp.pl:1451`, `:1460`, `:1475`, `:1491`).
- **The account import**: `accounts-import-stage` and `accounts-import-remove` are in `%GATE` for `manage_users` (`Actions.pm:303-305`). `accounts-import-list`, `-plan` and `-apply` are cookie-only, with reasons that name an operator's review (`Actions.pm:427-429`).
- **Approving a registration**: `form-submission-approve` is cookie-only, with the reason "it creates an account for a person nobody has met, and SM268 ruled minting credentials a human-at-a-browser act - an operator looks at the submission and decides" (`Actions.pm:710-713`). It needs `approve_accounts` or `manage_users`.
- **What a `manage_users` holder, short of the operator, may do through `users` on the cookie channel**: `action_users` refuses a body naming an account that is the operator, or a group that makes its members operators (`Users.pm:288-307`, applied at `:449`); refuses two-factor set-up, passkey add and remove, and device notices, which belong to the person (`Users.pm:376-391`); and sets `actor` for the verbs that can raise privilege (`:477`). A delegate holding `create_sub_users` without `manage_users` is held to a list of verbs (`Users.pm:425-430`, `%DELEGABLE`, which includes `claim-create`, `users-detail` and `users-page`).

## Why `users` answers "served only to the manager UI" and `users-detail` and `users-page` answer "Unrecognised"

- The token path builds the set of actions a token may call from `%GATE` (`lazysite-manager-api.pl:1332-1348`). An action not in it is refused at `:1364-1405`. If the name is in `%KNOWN_ACTION`, the answer is the "Action not available to token clients ... served only to the manager UI over a cookie session" text, with a reason where the declaration gives one (`:1374-1393`). `users` is in `%KNOWN_ACTION` (it is declared at `Actions.pm:929`), so it gets that answer. `users` has no `cookie_only_reason`, so no reason follows.
- If the name is not in `%KNOWN_ACTION`, the answer is "Unrecognised action name" (`:1395-1402`). `users-detail` and `users-page` are sub-actions of `users`, not actions, so they are not in it. The two answers are both correct for what was sent. They tell a token holder nothing about the sub-actions inside `users`.

## What the read actions return

- **One account.** `users-page` takes `user` (one account's name) and answers that account's row and none other, with `sub_users` (`tools/lazysite-users.pl:1387-1397`, `:640-700`). A name no page lists answers an empty list.
- **A short find page.** `users-page` also takes `find`: a plain substring of the account NAME, any case, at most 100 characters, paged with `limit` and `cursor` (`tools/lazysite-users.pl:1398-1410`). It matches the login only: `index( lc $_, $needle )` runs over the account names. It does not match a display name or an address. So the sites agent's request to find by display name or email is not what `find` does today.
- **The row.** Each row is the account's effective settings (`Lazysite::Auth::Verify::effective_settings`, `lib/Lazysite/Auth/Verify.pm:180-267`). It holds the groups, `ui`, `disabled`, `expires_at`, `display_name`, `comment`, `claim_pending` and `claim_purpose` (`:243-257`), `created_by`, `managed_by`, `email` (`:266`) and `phone` (`:267`). I found no last sign-in key in that file. A search of `Verify.pm` for `last_login`, `last_sign`, `last_seen` and `last_used` finds nothing. Whether the engine records a last sign-in anywhere else was not searched.
- **Whole-list paths.** `users-detail` with no `fields` returns every account's derived settings, with an address, unless paged (`tools/lazysite-users.pl:598-613`). `users-detail` with `fields: ["email"]` returns every account's address, which the registration approval uses to check that an address is not taken (`:576-597`; `lib/Lazysite/Manager/Extensions.pm:2432`). `users-page` also returns `groups` whole (`:703`, `_group_settings_view()`); whether that view lists members was not read.
- **`groups-list`** counts the accounts directly in each group: `members => scalar( grep { $accounts->{$_} } @members )` (`lib/Lazysite/Manager/Groups.pm:149-154`). It gives a number, as the sites agent saw.

## What the MCP tool list offers for accounts

The tools defined at the top level of `lazysite-mcp.pl` that touch accounts are `list_groups` (`:1451`), `set_group` (`:1460`), `delete_group` (`:1475`), `list_address_profiles` (`:1491`), `stage_accounts` (`:1501`, "Creates nothing: the operator reviews a dry run in the manager and applies it") and `display_names` (`:848`). `display_names` takes logins the caller already holds and answers each one's display name, and says it is not a listing of accounts. No tool reads or changes one account's address, groups or state. This is from a scan of the names of the tool definitions at four-space indent, not from a call to `tools/list`.

## What the audit records as the actor for a token call

For a token the dispatcher sets `$auth_user` to the account the credential verified for (`lazysite-manager-api.pl:384`), and for a cookie to the request's signed-in user (`:394`). The audit row is written with `audit_log( $auth_user, $aud_action, $aud_target, _request_ip(), status, ( $token_auth ? 'api' : 'ui' ), $detail )` (`:3438-3441`). So a token call that is audited names the token's account as the actor and `api` as the origin, and the manager's names its account and `ui`. `users` is declared `audited => 1` (`Actions.pm:929`), and the reads of the account store are skipped by `%uskip` (`lazysite-manager-api.pl:1516-1518`: `list`, `users-detail`, `users-page`, `groups` among others), so reads of accounts are not in the trail and changes are. Because no token reaches `users` today, no such row exists for it.

## Why the account actions are cookie-only: what I found

I looked for a ruling that says why and found these. The filing states them as the present control. It does not judge them.

- **SM268**, in the words of SM673: "SM268 ruled that minting credentials is a human-at-a-browser operation, which is why `manage_users` and `create_sub_users` are manager-UI-only" (`docs/feature-requests/SM673-a-visitor-can-ask-for-an-account-and-an-operator-approves-it.md:40-42`; again at `:165`). I did not find the ruling itself in the SM268 review file, which lists the finding H8 for `claim-create` and other verbs reaching privilege (`docs/feature-requests/archive/SM268-security-review-2026-08.md:84`). The ruling is read here at second hand.
- **SM1053** repeats it: "Account creation is cookie-only by design (SM268), and the partner did not ask to lift it" (`docs/feature-requests/SM1053-a-partner-stages-accounts-and-the-operator-applies.md:17`). That filing's build gave a token the `manage_users` stage and remove actions and kept review and apply cookie-only.
- **SM991**'s table lists the `users` verbs `key-revoke`, `token-rotate`, `claim-create`, `account-disable` and `passwd` under "operator rule" for a caller who is not the operator (`docs/feature-requests/SM991-manage-users-passed-every-gate-on-the-manager.md:155`). That is a rule for the manager's cookie path.
- The declaration reasons on `form-submission-approve` and the import apply say the same (`Actions.pm:427`, `:712`).
- **SM918** is cited in the declarations for the member's own account and bell being kept off the token door (`Actions.pm:958-966`). That is the member's own state, not an operator's reading of another's.
- **docs/SECURITY.md** line 44 says `manage_users` "is user and group management and nothing more" and the operator's group and account are the operator's (SM991). Line 467 says the session and key actions are "`manage_users`-gated, cookie-only (not in the token `%need` set)". I found no row in `docs/SECURITY.md` that says why the `users` action in particular is cookie-only for reads.

So the cookie-only channel of `users` is a present control that rests on SM268, and the group and staging actions are the parts SM1050 and SM1053 opened to a token within a grant. No ruling I read decides whether a read of one account, or a single-account write, should be a token action. That has not been put to the owner.

## The command line

In `tools/lazysite-users.pl`:

- `list` prints each login and, in brackets, its display name (`cmd_list`, `:1455-1500`; the print is `:1492-1496`). No address.
- `settings USERNAME` prints `webdav:`, `ui:` and `confined to:` (`cmd_settings`, `:2248-2260`). No address.
- `set USERNAME email VALUE` writes the address (`:2389-2400`) and prints `Set email for 'USERNAME'.` (`:2464`), without the value.

No command shows an account's address. This is the same finding as the sites agent's. One route to it exists that is not a named command: the tool's `--api` mode, which the manager runs as a child and which takes one JSON object on stdin (`Users.pm:326-328`, `:523`), answers `users-detail` with `email` in each row. I read it and did not run it.

## What I could not confirm

- The sites agent's counts and answers (100 actions on the token channel, the exact wording seen on the live site). I did not call a site.
- Whether the Users page's "Generate setup link" mails the link or returns it, and what `claim-create` returns beyond `ok` and the claim (`tools/lazysite-users.pl:851-856`, `cmd_claim_create` at `:3159`). Not traced.
- A last sign-in time anywhere in the engine's account records.
- The rules the sites agent says the owner holds ("member lists and emails are private"). The owner's answer of 30 December 2026 is to plan the request; it does not restate those rules.

# Points for the owner to rule

These are the points the note raises. They are listed, not answered.

1. **Whether an agent holding `manage_users` may do account work over a token at all**, given the present control above. If it may, which of the sub-actions of `users` are meant, since a token has none of them today.
2. **Read and write as separate grants.** The note asks that an operator be able to give a support agent the read and not the write, "two capabilities, or a read-only flag on the grant". Today `manage_users` is one capability for both.
3. **What a read answers.** The note prefers one account, or a short `find` page, to a whole-list export. It lists the fields it wants, among them the address, whether an address is on file, groups, state, last sign-in and whether a claim is outstanding. Which of those a token may see, whether the address itself or only whether one is on file, and by what the lookup matches (login only, as `find` does today, or display name and address), are for the owner. The note gives the owner's standing rule as "member lists and emails are private: the agent reads them to answer a support question and does not publish or store them". That rule is relayed by the sites agent, not read in the repository.
4. **What stays with a person.** The note says membership of the operator group and minting tokens for other accounts should stay with a person. Which other verbs stay: account removal, disabling, the password, two-factor reset, the groups an agent may add an account to.
5. **Whether an agent may mint a setup or reset claim.** The note lists it among the writes. A claim is a credential for an account (SM268's ground), and the present rule bounds who may mint one by an operator test. Whether a token may mint one for any account, for accounts it manages, or never, is the owner's.
6. **Who is the actor.** The note asks that the partner be named as the actor, as the manager's changes are. The audit already names the token's account for token calls (above). Whether an account change by an agent should also be told to the person, or held for a person to confirm, is not in the note.
7. **The command line.** Whether `settings` or a `show` command prints the address, since the tool's output is read by a person on the host. The note's request is a small one and stands apart from the rest.

# Not checked

A live call to any site; the MCP `tools/list` answer as a client sees it; a last sign-in time anywhere in the engine; what the Users page does when it generates a setup link; the SM268 ruling at its source.

# Related

SM1692 (the same day: Forgot password for an account with no address, whose approver step is the kind of work an agent would prepare); SM268 (minting a credential is a human-at-a-browser act); SM991 (the operator's rule for the verbs of `users`); SM1050 (groups through a token); SM1053 (staging accounts through a token, the apply cookie-only); SM979 (`approve_accounts`); SM1637 (the `users-page` `find` and `user` keys); SM1659 (a reset for an account with no address, in the log).
