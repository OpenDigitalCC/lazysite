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

Two things differ by design. Move under another account was a select of the loaded rows; the page holds one account, so it is a named field with suggestions from `users-page` `find`, and "Make top level" (operator only) is its own button. The server still refuses an unknown parent and a cycle. And the account's sub-accounts are listed as links to their pages.

After a save the page reads that one account again and shows it. After a delete it goes to the list; after a rename it goes to the page of the new name. A name no account has says so and links back to the list; a refused read shows the server's words and no account data.

## The list

A row's Edit, and the match under the find box (an exact name in any case, or a sole match), are links to the account page. `/manager/users?user=NAME` redirects in the page script to it, so older links still work; the audit, sessions and groups pages link to the new address. Removed from the list: the sheet, the editor and its actions, `withPinned`, the one-account fetch, the pinned row and its note. SM1646's paging is as it was.

## What each caller sees

The server decides, as it did. The page shows the same controls the sheet showed: the operator and a `manage_users` holder see all of them (the page cannot tell them apart, as before); a delegate (`create_sub_users`) sees them without the operator-only ones (scope independence, scope ceiling, make top level). t/unit/users/1653 measures the handlers drawn for each of the three, and t/unit/users/1654 asks the server through the manager door at 683 accounts as each.

# Not done

- A delegate can read any account's row with `user`, as through the list before: SM1637 records that `users-page` has no per-row scope. The server was not changed here.
- Lists of sub-accounts of a very large account are not paged.

# Tests

- `t/unit/users/1653-the-account-editor-is-its-own-page`: the page and the list in node. Open by name asks for the one account and nothing else; names with `@`, dots, capitals, a plus and encoded spaces; every control's request against those of the sheet; the fresh read after a save; an older answer dropped; delete and rename go where they should; a missing account; a refused read; the three callers; the parent suggestions; the list's links, the redirect and the find match.
- `t/unit/users/1654-the-account-page-reads-one-account-through-the-manager-door`: 683 accounts, the operator, a `manage_users` holder and a delegate: one row, `me`, groups, `sub_users`, no paging fields; an unlisted name; a caller with no right is refused.
