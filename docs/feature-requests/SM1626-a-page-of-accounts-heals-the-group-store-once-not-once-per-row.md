---
id: SM1626
title: "SM1626: a page of accounts heals the group store once, not once per row"
subtitle: "The Users page's first load (users-page, limit 50) took 8 to 9 s at 71 accounts and at 701. Each row's settings were derived through a call that ran the heal pass again."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - users-page, users-detail and keys-list heal the group store once per request and derive each account without healing (_derive_settings). Answers unchanged (checked once against the tool before); the heal ran 51 times for 50 rows, now once. Tests: t/unit/users/1626. settings-get, one account, unchanged."
raised: 2026-12-22
raised-by: "the SM1617 test, which timed the Users page's first load at migration size"
area: users
---

# What happens

`tools/lazysite-users.pl` heals the group store (`_ensure_groups_seeded`: the adoptions of a release, the manager group's top-up, the backfills) before it reads a group. `users-page` and `users-detail` call it once for the request, then derive each row with `effective_settings($u)`, a wrapper that calls `_ensure_groups_seeded()` again before `Lazysite::Auth::Verify::effective_settings`. The heal pass is a full pass over the group store each time. `cmd_keys_list` does the same per listed account.

The SM1617 test timed the Users page's first load: 9.2 s at 701 accounts and 8.5 s at 71, for 50 rows, so the cost followed the rows on the page, not the account count. Counting the pass at `_ensure_groups_seeded_run` gave 51 for a page of 50.

`users-detail` with `fields` (P4) already reads without deriving. The per-account derivation is the part this filing concerns.

On 22 December 2026 the answers of `users-page` were compared once, on a store from before the layer roles (a store the heal changes, so the first read adopts roles), between the tool before this change (commit 73cddfd24) and the changed tool. The decoded answers were equal, and so were the group settings, the adoption record and the memberships written afterwards. It is a one-off check, not a test: a test against a frozen tool would fail on every later intended change to `users-page`.

# What is asked

1. Heal once for the request, then derive each account without healing, in `users-page`, `users-detail` and `cmd_keys_list`. The answers are unchanged: the heal is idempotent and nothing between two accounts of one request writes the group store.
2. A test that the answers are what `settings-get` gives each account (created_by chains, scope ceilings, `scope_independent`, `managed_by`, `disabled`), a test that counts the heal passes of a request, including on a store the heal changes.

# Not asked

- No change to `settings-get`, the credential doors or `Verify::effective_settings`.
- The derivation itself still reads the settings and group stores per account; what that costs is a separate measurement.
