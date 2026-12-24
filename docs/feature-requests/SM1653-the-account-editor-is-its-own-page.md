---
id: SM1653
title: "SM1653: the account editor is its own page"
subtitle: "The account editor was a sheet over the Users list, fed from the rows the list had loaded. It is a page of its own now, /manager/user?name=NAME, and reads the one account from the server."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - the editor is starter/manager/user.md at /manager/user?name=NAME, not in the menu, reading one account (users-page with user, and sub_users). The list's Edit and the find match are links; ?user= redirects. The modal and the pinned-account code are gone. Tests: t/unit/users/1653 (the page in node) and 1654 (the server, 683 accounts)."
raised: 2026-12-23
raised-by: "the owner, relayed by the lazysite sites agent and confirmed to the dev agent, 23 December 2026"
area: manager
---

# What was asked

The account editor is its own page, not a modal over the list. It loads directly from its URL and reads the one account from the server. The "Find an account" box stays, and a match opens the account page. This replaces the part of SM1637 where `?user=<name>` opened the account in the list's modal.

# What was built

The address is `/manager/user?name=<name>`. A query form needs nothing in the web server and no new routing rule in the core; a path form (`/manager/user/<name>`) would need both, so the query form was kept. The name is carried through `encodeURIComponent`, so an `@`, a dot, a capital and an encoded space or no-break space all arrive as they were typed. A `+` in the address is a plus, as account names may hold one (the old `?user=` reader turned it into a space).

The page is `starter/manager/user.md` (`auth: manager`, `query_params: name`, not in the menu). The code both pages need (the groups and who is asking, the capability labels, the account address, the channel services) is `starter/lazysite/manager/assets/manager-users.js`, loaded by both pages as the manager's assets are (`/manager/assets/`, as the editor page loads its CodeMirror files). The editor's code was moved, not copied: `accountSettingsHtml` and every control's function are in `user.md` and no longer in `users.md`.

## What the page asks for when it opens

Three requests: one `users-page` with `user` (the account, the groups and who is asking), one `channel-services` read, and the start-page control's own read. It sends no `limit` and no `cursor`. On a site of 683 accounts the page asks for exactly one account; t/unit/users/1653 pins the three.

`users-page` with `user` also answers `sub_users`, the names of the accounts directly under that account (`managed_by`, else `created_by`; an explicit empty `managed_by` means top level), read inside the same hold of the stores that builds the row. No other read gave the children, and the list is no longer there to count them from.

## Controls

Everything the sheet did is on the page, and each sends the request the sheet sent: display name, type, note, email, phone, start page, groups and roles, the capability grid and scope ceiling, password, setup link, expiry, passkeys, two-factor, disable and enable, rename, delete, and move under another account. The requests of 30 controls were recorded from the sheet before it was moved and are held in t/unit/users/1653 as data; the new page sends the same ones.

Two things differ by design. Move under another account was a select of the loaded rows; the page holds one account, so it is a `<select>` built by `mgPrincipalSelect()` (SM305) and filled by one `list` the first time it is focused (see "From the full lint run"), and "Make top level" (operator only) is its own button. The server still refuses an unknown parent and a cycle. And the account's sub-accounts are listed as links to their pages.

After a save the page reads that one account again and shows it, without destroying what was on screen (see "From the independent review"). After a delete it goes to the list; after a rename it goes to the page of the name the server answers, which can differ from the text typed (see the same section). A name no account has says so and links back to the list; a refused read shows the server's words and no account data.

## The list

A row's Edit, and the match under the find box (an exact name in any case, or a sole match), are links to the account page. `/manager/users?user=NAME` redirects in the page script to it, so older links still work; the audit, sessions and groups pages link to the new address. Removed from the list: the sheet, the editor and its actions, `withPinned`, the one-account fetch, the pinned row and its note. SM1646's paging is as it was.

## What each caller sees

The server decides, as it did. The page shows the same controls the sheet showed: the operator and a `manage_users` holder see all of them (the page cannot tell them apart, as before); a delegate (`create_sub_users`) sees them without the operator-only ones (scope independence, scope ceiling, make top level). t/unit/users/1653 measures the handlers drawn for each of the three, and t/unit/users/1654 asks the server through the manager door at 683 accounts as each.

# From the independent review

Two findings made the first commit unfit to release. Both are fixed in a second commit.

1. A successful rename could land on "There is no account named ...". The page went to the page of the text typed, and the tool keeps only `[a-zA-Z0-9_.-]` of it (`cmd_rename`, `tools/lazysite-users.pl` line 1141): `Robert@Example.org` became `RobertExample.org`, `Jo Bloggs` became `JoBloggs`, and the answer was only `{ok, message}`. Now the rename answer carries `user`, the name the account now has (`cmd_rename` returns it; also for a rename to the account's own name), and the page goes to `/manager/user?name=<that name>`. When it differs from the text, the page of the new name says on arrival (the text typed is passed in `sessionStorage`, not in the address: see "From the second review") "Renamed to X. An account name keeps only letters, digits, ., _ and -, so the other characters of Y were dropped." Which characters a rename accepts is not changed. Held by t/unit/users/1653 (the fake server drops the characters as the real one does; the navigation for six names; the arrival message) and 1654 (through the manager door: `user` for a name with `@`, a space and a `+`, the account there under the new name and not the old, a name with nothing left refused with no `user`).

2. Every save redrew the whole editor. After Save note, email, phone, expiry, a group tick, a passkey wipe, a 2FA reset or a password, the editor's HTML was set again, which destroyed a credential shown once, a setup link, a 2FA box, a pairing code, and any text typed in another field and not saved. The sheet did not redraw after note, email, phone, expiry or a group tick. After a save the page still reads the one account again (the ruling), but there is one redraw (`renderAccount`, `starter/manager/user.md`) and it carries across what the person had. The choice was to redraw and carry, not to update parts in place: the redraw builds the whole editor from the fresh read, so nothing the read changed can be missed, and then puts back (a) the once-shown panels, moved as the same nodes: `cred-` (a credential), `setup-` (a setup link) and `onb-` (the connect panel and its pairing code, which holds the connect code `cc-`); (b) the text typed in any text field and not saved, except the field just saved, which shows what the server holds; (c) which `details` were open, the focused field with its caret, and the scroll position. (The first version also carried an `mfa-` panel holding a 2FA secret; nothing on this page ever fills it, so the second review removed it from the carried list.) A fresh read that fails after a save leaves the editor as it is: the problem is a message, and "Saved." is said whether or not the read worked. A failure before the editor is on screen (the page was opened) is still the problem line. Held by t/unit/users/1653, which parses the editor's HTML into nodes in its stand-in page so a carried node can be seen: a credential, then a note save, a group tick, an email, a phone, an expiry and a passkey wipe, each leaves the credential's text and node in place; the same for the setup link and the pairing code; typed text, focus, scroll, an open `details`; a failed, a never-answered and an empty re-read.

Also pinned, as the review found no test of them: the confirm before removing an account's last group that grants the manager interface (declined: nothing is sent and the box is put back; accepted: group-remove then the read; with a second such group, or a group that grants nothing of the kind: no question), and the heading's escaping of an account name that is markup.

The test of the server side (1654) can be pointed at a sabotaged copy of the tool with the environment variable `SM1654_TOOL` (the session helper sets `LAZYSITE_USERS_TOOL` itself on every call, so that one cannot be used). Last round it was shown red by breaking the real `tools/lazysite-users.pl` in place, running the test, restoring and comparing with `cmp`. This round the breaks were made in a scratch copy (a `tools/` directory with `lib` linked to the repository's) and passed through `SM1654_TOOL`.

## Corrections to the first commit's records

- Lint 108 (inline styles): across the two pages they went from 27 to 28; the ceilings were moved, not raised: `users.md` 8 and `user.md` 20, the sum unchanged at 28. Lint 109 (undeclared controls): `users.md` 2 and `user.md` 31, against 36 before.
- Move under another account is a select of account names, read when it is first used. The server refuses a name that is no account ("New parent 'X' not found"), the account itself ("Cannot reassign an account to itself") and a name inside the account's own sub-tree ("(cycle)") (`cmd_account_reassign`, `tools/lazysite-users.pl` line 2686).

## Account names: what create accepts and what rename keeps

Nothing in the tool admits an `@` or a `+` in an account name when one is made, and a rename drops them. The sets, with the line that decides each:

- `add` (`cmd_add`, line 1114 through `_username_fault`, line 1080): `[a-zA-Z0-9_.-]`; any other character is refused ("nothing was created").
- A sub-account made by a delegate (`cmd_account_create`, line 2527): `[a-zA-Z0-9_.-]`; any other character is stripped, not refused.
- `rename` (`cmd_rename`, line 1141): `[a-zA-Z0-9_.-]`; any other character is stripped, not refused.
- A reference to an account in `created_by` (line 6664) is checked against `[A-Za-z0-9._@-]` (no `+`).
- The sign-in cookie field keeps `[A-Za-z0-9._@+-]` and percent-encodes the rest (`lib/Lazysite/Auth/Session.pm` lines 743, 773, 790), and `lib/Lazysite/Git.pm` line 127 keeps `[A-Za-z0-9_.@-]`.

So the characters a name may hold are `.`, `_` and `-` with letters and digits for create and rename alike; `@` and `+` appear in the other three places (a reference, the cookie, the git identity). Accounts with an `@` in the name exist on the sites that reported this and were not made by the paths above (the test fixtures here write the stores directly). That the other places admit what create refuses, and that a rename strips where `add` refuses, is a difference for the coordinator to file; it is recorded here and not changed.

## A delegate's reassign under another delegate's account (recorded, not changed)

A delegate (`create_sub_users`) moving its own sub-account under another delegate's account is answered ok. Probed through the manager door on this branch and on `1d513962e` (the merge base with main, before SM1628), with the same script: `dele1` and `dele2` both hold `create_sub_users`; `dele1` makes `kid1` (`managed_by` and `created_by` `dele1`); then, as `dele1`, the request `{"action":"account-reassign","username":"kid1","to":"dele2"}`. Answer on both: `{"ok":true,"message":"Account reassigned","store_readable":true}`; afterwards `kid1` has `managed_by` `dele2` and `created_by` `dele1`. `cmd_account_reassign` (line 2698) authorises the actor against the account moved (`_authorise_manage`) and not against the new parent; it refuses only an unknown parent, itself and a cycle. Not changed here.

# Not done

- A delegate can read any account's row with `user`, as through the list before: SM1637 records that `users-page` has no per-row scope. The server was not changed here.
- Lists of sub-accounts of a very large account are not paged.
## From the second review

1. A once-shown panel was carried after what it showed was dead. One helper, `clearOnceShown(user, prefixes)` (`starter/manager/user.md`), empties and hides the panels named; it is used by every clear below and by the 2FA clears. Every action against the panels: password saved clears `cred-` (a refused one leaves it); a setup link with reset clears `cred-` (the reset revokes the credential), one without leaves it; cancel setup link clears `setup-` (refused leaves it); disable clears `cred-`, `setup-` and `onb-`; enable clears nothing; generate credential and a new pairing code replace their own panels; 2FA cancel and reset clear `mfa-`; a group tick, a type change, expiry, wipe passkeys, a note, email, phone, display name, move under, scope and permissions leave all of them. Rename and delete leave the page. Held by t/unit/users/1653 (credential then password; setup link then cancel; credential, setup link and pairing code then disable; enable; each seen red).
2. The `mfa-` panel is never filled on this page: the only writers are the clears in `cancel2fa` and `disable2fa` (the secret is shown on the person's own /account page). It is out of the carried list `ONCE_SHOWN`; the empty element stays in the markup. The test that filled it by hand is gone; the test now holds the list and that `'mfa-'` appears only in clears.
3. The rename message came from the address (`?typed=`), so a crafted address announced a rename that never happened. The `typed` parameter is gone, from the page and from `query_params`. A rename whose answered name equals the present name stays on the page and says in the rename line that nothing changed and why. Otherwise `{to, typed}` is put in `sessionStorage` under one key and the page of the new name reads and removes it, and shows the message only when `to` is the name in the address and `typed` differs from it, cut to 80 characters. When storage is unavailable or throws the page navigates without a message.
4. After a save whose re-read failed the held settings were stale, and `connectAs` decided from them. A failed re-read now sets a flag; `connectAs` (the only reader of held `account.settings` that decides an action; the others draw from the account at the next redraw) reads the account again first, goes on only when that worked and otherwise says so and does nothing. `connectAs`'s own group-add is followed by the same re-read as every save.
5. Text typed into a field while its own save was out was lost. The save functions pass the text sent to the redraw; the saved field takes the server's value only when its text is still the text sent, otherwise the newer text is kept unsaved. A value the server changed (a trimmed note) shows the server's value.

Left as they are: the earlier of two quick saves loses its "Saved." line when the later redraw comes; `cmd_rename` answers ok for old equal to new on a missing account (old behaviour, before the existence check; leaks nothing).

## From the third review

Verdict of the independent review of the "Move under" picker: fit to release, no defect in the code, no injection route. It found three gaps in the test, each now closed and seen red in t/unit/users/1653:

1. The test never fired the select's `onfocus`: it matched the prefix of the attribute and called `loadParents('bob')` itself, so `JSON.stringify(user)` changed to a bare `user` (the attribute `loadParents(bob)`, which throws on focus) left it green. It now takes the attribute from the markup the page generates, un-escapes it as a browser does and evaluates it in the page's scope, for a plain name and for one carrying a quote, markup and an ampersand, and expects `loadParents` to be called with that name.
2. Nothing aimed at the escaping of the `onfocus` attribute in `mgPrincipalSelect` (`starter/lazysite/manager/layout.tt`): removing `esc()` was caught by chance in an unrelated subtest. The attribute of a name carrying `"` and `<` is now asserted to hold `&quot;` and `&lt;` and no raw quote or angle bracket.
3. The guard against a second ask while one is out (`parentLoading`) was untested. A scenario focuses twice while `list` is pending and expects one request.

## From the full lint run

t/lint/47 (SM305: a principal is named in a `<select>` from `mgPrincipalSelect()`, never a datalist) refused the "Move under" datalist. No exemption was added. "Move under" is now `mgPrincipalSelect({ only: 'users' })`. The helper makes no request: it builds from the lists a page gives `mgSetPrincipals`. The page draws the select with only its empty option, and the first time it is focused (`onfocus` runs `loadParents`) asks once, `list` (names only, no paging, no settings), shows "Loading..." meanwhile, sets the names (the account itself left out, no groups) and fills the options. A read that fails puts the empty option back and says so in the server's words, and the next focus asks again. The choice made stays through a redraw, and the names are not asked for again. Opening the page still makes its three requests. The server still refuses an unknown parent and a cycle, and its words are shown. The operator-only "Make top level" button stays. The `find` suggestions for the parent and their code are gone.

One change to the shared picker (`starter/lazysite/manager/layout.tt`): `mgPrincipalSelect` takes an `onfocus` option, written as `onchange` is, so a page can fill a select when it is first used. Any page may use it.

Size: `list` at 683 accounts through the manager door, for the operator, a `manage_users` holder and a delegate, is 28003 bytes in under a second (t/unit/users/1654). It is not scoped per caller, as `users-page` is not (SM1637): a delegate was offered every account name here, and SM1656 changed that: the account's own read answers a delegate the accounts it may move it under, and the server refuses a move outside its sub-tree.

# Tests

- `t/unit/users/1653-the-account-editor-is-its-own-page`: the page and the list in node. Open by name asks for the one account and nothing else; names with `@`, dots, capitals, a plus and encoded spaces; every control's request against those of the sheet; the fresh read after a save; an older answer dropped; delete and rename go where they should; a missing account; a refused read; the three callers; the parent select (not asked for on open, one `list` on first focus, no account itself, no group, a failed fill, the refusals shown); the list's links, the redirect and the find match.
- `t/unit/users/1654-the-account-page-reads-one-account-through-the-manager-door`: 683 accounts, the operator, a `manage_users` holder and a delegate: one row, `me`, groups, `sub_users`, no paging fields; an unlisted name; a caller with no right is refused.
