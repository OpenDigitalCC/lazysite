---
id: SM1637
title: "SM1637: the Users page finds one account without paging"
subtitle: "On a site of about 690 accounts, reaching one account meant pressing \"Show more accounts\" many times, and /manager/users?user=NAME opened nothing for an account beyond the loaded part."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - users-page takes find (accounts whose name contains a text, paged by limit and cursor, total the match count) and user (one account's row); the Users page has a Find an account box and asks for a ?user= account by name. Tests: t/unit/users/1637 (the action) and 1638 (the page script run in node)."
raised: 2026-12-23
raised-by: "a site report, 0.17.20"
area: manager
---

# What was seen

On a site of about 690 accounts, engine 0.17.20:

1. To reach one account in the list on `/manager/users`, "Show more accounts" had to be pressed many times. Each press adds one page of 50, and the account wanted is usually many presses away.
2. `/manager/users?user=NAME` opens the account only when it is already in the loaded part of the list. For an account further down, the link opened nothing: the page loaded the next page and looked again, one page at a time.

# What was asked

A way to reach one account without paging to it, from the page and from a link.

# What was changed

`users-page` (the users tool, reached by the manager's `users` action and the control API's) takes two more optional request fields:

- `user`: one account's name. `users` holds that account's row, built as a row of an ordinary page is (the same derivation, the same hold of the stores as SM1628 gave the page), with the page-level fields (`me`, `groups`, `store_unreadable`). A name that no page lists answers `ok` with an empty `users`, as an unlisted name does on a page; the action says nothing more about whether the name exists. `limit`, `cursor` and `find` are not read with it. A `user` that is not text is refused as `invalid`, `field` `user`.
- `find`: a text. The page covers only the accounts whose name contains it (a plain substring, any case, no pattern syntax), in the same order, with the same `limit` and `cursor` over the matching names, and `total` counting the matches. A text of more than 100 characters is refused as `invalid`, `field` `find`, worded like the paging refusals. The cursor is tied to the text: its list name carries a digest of the lower-cased text, so a cursor given for one text is refused (as `invalid`, `field` `cursor`) under another text, under none, and a plain accounts cursor is refused under a text. `Lazysite::Paging` reads list names with digits for this.

Without either field the action answers exactly as before.

The Users page (`starter/manager/users.md`):

- a "Find an account" box above the list. Typing asks the server (`find`) after a 300 ms pause, replaces the list with the matches, and "Show more accounts" pages within them. Clearing the box returns to the ordinary list. Nothing is filtered in the browser. The page trims the text before it asks; the API does not, and matches the characters sent, with no Unicode normalisation.
- a cursor goes only with the text it was issued for: the page keeps that text beside the cursor, and "Show more accounts" is hidden, and a click on it asks for nothing, from the moment the text changes until the new answer is drawn. The page's request counter moves when the text changes and with every load, so an answer that arrives after a later request was made (a "Show more" answer after the text changed, the first text's answer after the second's, a `?user=` answer after a reload) is dropped.
- a find that fails or is refused leaves no rows of the older text under the new one: the list area says so in one line of text. A reload that fails for the text already drawn leaves its rows.
- `?user=NAME` for an account not in the loaded part asks for it by name (`user`), once, and draws it at the top of the list, then opens it as a deep link does. A name that is not shown gives one plain line ("No such account is shown: NAME", set as text) and the list as usual. While the find box holds a text the account is neither asked for nor pinned; clearing the box brings it back by the ordinary ask. A malformed percent sequence in the link is no `user`.

The control API's action reference lists `find` and `user` for the `users` action (`docs/reference/control-api-actions.md`, generated).

Tests: `t/unit/users/1637-the-users-page-finds-one-account-without-paging` (at 300 accounts: `user` equals the same row of an ordinary page, on the first page and far beyond it; unlisted names; `find` matches, order, paging, `total`, the cursor tied to the text, the length limit, regex characters taken literally, case ignored; the fields empty equal no fields; the stores opened a small constant number of times for `user` and `find`, the bound of t/unit/users/1628; values that are not text, whitespace, NUL and newline, non-ASCII and upper-case non-ASCII text; `user` with a bad cursor; the account store and the group and settings stores unreadable, answered as a page answers) and `t/unit/users/1638-the-users-page-script-asks-for-find-and-user` (the page script run in node against a fake document, a fake clock and a fake manager API whose answers the test releases in the order it chooses: the requests the box and a `?user=` link make, the races above, and what is drawn).

# Changed by SM1653 (24 December 2026)

The part of this filing where `/manager/users?user=<name>` opened the account in the list's modal is replaced by SM1653: the account editor is its own page, `/manager/user?name=<name>`, and the older address redirects to it. The list no longer pins an account, asks for one by name or holds a modal; the `user` parameter of `users-page`, and the `find` box, remain. The "Known limits" below about a pinned `?user=` row no longer apply.

# Known limits

- `users-page` has no per-row scope for a caller who may ask it: the manager's own check decides who asks (a sub-user manager included), and the page lists every account for them. `user` returns a row for exactly the names an ordinary page lists and no others (an account in the settings store alone gets nothing); it adds no reach and takes none away.
- A `?user=` account shown at the top of the list is shown out of its place in the tree; its parent, if not loaded, is not drawn above it.
- The parent picker and the total do not count a pinned row.
- A `?user=` link is not asked for when the list has no rows (a find with no matches draws its line and returns before the link is read).
- A list that changes between two pages can skip or repeat an account at the seam, as for every paged list.
