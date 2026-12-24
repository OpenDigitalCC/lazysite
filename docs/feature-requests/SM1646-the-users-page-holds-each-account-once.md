---
id: SM1646
title: "SM1646: the Users page holds each account once"
subtitle: "On a site of 683 accounts the Users page read \"More accounts loaded: 2400 of 683 shown\": pages of accounts already listed were added again, and the count grew past the total."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - the cause was the page script, not the server: two chains of next-page loads (a click while a ?user= link brought in pages) each added every page. Rows are merged by account name, a next page is not asked for while a load is out, and a list ends when an answer brings no new account. Tests: t/unit/users/1646 (the server, 683 accounts) and 1647 (the page script in node)."
raised: 2026-12-23
raised-by: "the lazysite sites agent, from the owner's report, 23 December 2026"
area: manager
---

# What was seen

On a site of 683 accounts, engine 0.17.20, the Users page showed "More accounts loaded: 2400 of 683 shown". Each "Show more accounts" added a page of accounts that were already listed, so the count grew past the total and the account wanted never appeared. (The report also asks for the account editor as a page of its own. That is not part of this filing.)

# What Phase A found

Reproduced before anything was changed, at the size of the report: 683 accounts written to the stores directly, with names of mixed shape (capitals, dots, an `@`, a digit first) and linked accounts (`created_by`, `managed_by`).

The server does not repeat. `users-page` with `limit` 50, following each `next_cursor` to the end, answers 14 times (13 pages of 50 and one of 33), every account once, in the plain string sort of the account names, `total` 683 on every answer and no `next_cursor` on the last. The same through the tool (`--api`) and through the manager door (`lazysite-manager-api.pl`, `action=users`) as the operator, as a `manage_users` holder who is not the operator, and as a delegate (`create_sub_users`), on this branch and on main (0.17.21). A cursor at or past the end (683, 684, 700, 5000) answers an empty page with no `next_cursor`. A reload's own ask (`limit` N, no cursor) is the first N of the same list. t/unit/users/1646 holds all of it, and it passes on main's code too: nothing on the server was wrong.

The page repeats. The page script (`starter/manager/users.md`) was run in node against a stand-in server that answers as the tool does at 683 accounts, with held answers released in the order the test chooses. On main's page:

- two clicks on "Show more accounts" before the first answer returns send the same cursor twice, and both answers are appended: 100 accounts are held as 150 (`usersLoaded` holds each of the second page's accounts twice);
- a `?user=` link for an account that is not in the loaded part makes `focusUserFromUrl` bring in the next page by itself (the n919 line "the account may be on a page not yet loaded - bring in the next"), and every render of an answer starts the next load. A click on "Show more accounts" while that chain is running starts a second chain: each answer of one chain renders, which starts the next load of the other, and every page is added twice. The run made 27 requests for a list of 14 pages, and the page read "more accounts shown than there are". Each further click adds another chain, and the report's 2400 is 48 pages of 50. The real site's clicks are not known; this is the path that reproduces the symptom (a count above the total, repeated accounts), and it needs no fault in the server;
- a server that ignored the cursor (the symptom as it looked) made the page add the first page again on every click and keep the button.

On this branch (SM1637 replaced the self-starting load of the `?user=` link with an ask by name), the self-starting chain is gone, and the page's request counter already dropped the older of two answers, so the two-click and reload cases did not repeat; the stuck-cursor case still did, and nothing stopped a page from being asked for twice.

# The cause

`starter/manager/users.md`: `loadUsers(cursor)` appended every answer to `usersLoaded` with `usersLoaded.concat(rows)` and took `usersTotal` from the answer, with no merge by account name, no check that a load was already out, and no end when an answer brought nothing new; on main `focusUserFromUrl` called `loadUsers(usersNext)` from inside `renderUsers`, so each answer started the next. Main (0.17.21) has all of it.

# What was changed

The page script:

- rows are merged into the held ones by account name (`mergeRows`): a name already held keeps its place and takes the fresh row, a new name goes to the end. The page never holds an account twice and the count it shows is the number of distinct accounts drawn ("Showing N of M", "More accounts loaded: N of M shown"; M is the total, or N if the list has grown past it);
- a click on "Show more accounts" while a load is out asks for nothing (`usersBusyId`), so the same cursor is never sent twice. A load that starts the list again (the first, a reload, a new find text) always goes;
- an answer for a request that is no longer the latest is dropped (SM1637's counter, kept);
- a list ends when an answer has no `next_cursor`, brings no account not already held, or names the cursor it was asked with: the page never asks again with the same cursor.

The server: no behaviour changed. The answer for a cursor at or past the end is an empty page with no `next_cursor` (held by the new test), and the list order is stated where the page is cut (`_accounts_page` in `tools/lazysite-users.pl`): the plain string sort of the account names, the same for the same store on every call, a linked account sitting where its own name puts it.

SM1637's behaviour (the find box, `?user=`) is as its tests pin it.

# From the independent review

A reviewer drove the page with scenarios of its own at 683 accounts (failures and retries, reloads, answers out of order, a server that repeats a page, accounts made and removed between pages) and removed each part of the fix in turn. No account was held twice and no cursor was asked twice. It judged the change fit to release. What it found, all left as they are:

- An account opened with `?user=` and then deleted by someone else stays drawn until a reload, so the count can read one above the total ("683 of 682 shown"). While an account is pinned that way the two count lines can differ by one.
- A server that answers a cursor with accounts the page already holds ends the list, and the rest are out of reach until a reload. A real list gets there only if a page's worth of accounts sorting before the loaded ones are made between two clicks.
- A reload asks for at most 500 accounts, as before this change, so a page with more than 500 loaded shows 500 after a change, with the button to go on.
- If an answer to "Show more accounts" never comes, the button does nothing until a reload or a new find text. A failed answer does not do this: the button stays and works.
- The guard that keeps the total at or above the rows held has no test of its own.

# Tests

- `t/unit/users/1646-the-accounts-page-moves-forward-and-ends-at-the-total`: 683 accounts; the tool and the three kinds of caller through the manager door follow `next_cursor` with `limit` 50 to the end (14 answers, every account once, in the list's order, `total` 683 on each, no `next_cursor` on the last); cursors at and past the end; a reload's ask.
- `t/unit/users/1647-the-users-page-never-holds-an-account-twice`: the page script in node; "Show more" to the end, two clicks before an answer, a reload while a "Show more" answer is out (in both orders of arrival), text typed in the find box while a load is in flight, a reload after pages were loaded, `?user=` for an account on the last page and for one not shown, "Show more" clicked while a `?user=` link is being looked for, and a server that ignores the cursor. After each, `usersLoaded` holds no account twice and no more than the total, and no line says more accounts are shown than there are.

# Not done

- The account editor as a page of its own (the second half of the report) is not built.
- The server's position cursor is unchanged: a list that changes between two pages can skip or repeat an account at the seam, as for every paged list; the page now merges by name, so a repeat at the seam is not shown twice.
