---
id: SM1628
title: "SM1628: a page of accounts still reads the settings and group stores once per row"
subtitle: "After SM1626 the Users page heals the group store once per request, but each row's derivation still reads the stores again: 50 rows at 701 accounts took 5.74 s on the build machine, where the list of the same accounts took 0.25 s."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - users-page, users-detail and keys-list derive their rows under a per-request hold of the stores (Settings::hold_stores): groups-settings.json is opened 10 times (8 in the heal), not 409; the page takes 0.37 s, not 5.56 s (shared dev host, 23 Dec 2026). settings-get and the credential doors are unchanged. Tests: t/unit/users/1628, 1629, 1617, lint 1035."
raised: 2026-12-22
raised-by: "the lazysite dev agent, from the build of SM1626"
area: performance
---

# What happens

SM1626 (on review) makes `users-page`, `users-detail` and `keys-list` in `tools/lazysite-users.pl` heal the group store once for the request, then derive each row with `_derive_settings`, which calls `Lazysite::Auth::Verify::effective_settings` for the account. That derivation reads the settings store and the group store for each account it is asked about, so a page of 50 rows reads them 50 times.

Measured on the build machine (aidev-ctr-1) on 22 December 2026, by `t/unit/users/1617` on the SM1617/SM1626 branch at b7c4308ba, 701 accounts:

- `users-page limit=50`: 5.74 s;
- `list limit=50`: 0.25 s; `list` with no limit: 0.27 s;
- `group-settings-get`: 0.52 s.

Before SM1626 the same page took 9.2 s on ai-dev (SM1626). The figures above are from a different host; the drop is only roughly comparable.

# What it means for an operator

On a site with hundreds of accounts, the Users page takes seconds to show each page of 50, and the time follows the rows on the page. A site brought over in a migration starts at that size.

# Acceptance

1. Measure where the 5.74 s goes per row (store reads, decoding, the derivation itself) before changing anything, and record it here.
2. If the store reads dominate, a page reads each store once and derives every row from what it read, with each account's answer equal to `settings-get` for that account (SM1626's comparison is the model).
3. `t/unit/users/1617` gets a bound that holds the gain.

# What was measured

On the shared dev host (ai-dev), 23 December 2026, before any change. A probe kept outside the repository ran one `users-page` request with `limit=50` in a single process (the tool is one process per request), with counting and timing wrappers round the real readers (`read_settings`, `read_group_settings`, `_groups_membership`, `Verify::read_groups`, `read_domains`) and round `JSON::PP::decode_json`, on a scratch site of 701 accounts built as `t/unit/users/1617` builds its site (five groups, an address, a display name and a note per account). Three runs; the figures are the median run. File opens were counted separately with `strace`. The "fresh" site is read moments after it was written, as 1617 reads it; the "aged" site has its settings file dated a minute back, as a site's file is when its page is opened (the settings store's per-process memo does not hold a file younger than a second).

| For 50 rows (one request) | Calls | In the rows | Time | In the rows |
|---|---|---|---|---|
| `groups-settings.json` (read and decode) | 409 | 350 | 3.81 s | 3.26 s |
| groups file (read and parse) | 450 | 400 | 0.64 s | 0.57 s |
| groups file again, in `Verify::read_groups` | 51 | 50 | 0.075 s | 0.074 s |
| `user-settings.json`, fresh site | 150 | 150 | 0.83 s (9 decodes) | 0.83 s |
| `user-settings.json`, aged site | 150 | 150 | 0.095 s (1 decode) | 0.095 s |
| `lazysite.conf` (domains) | 150 | 150 | 0.009 s | 0.009 s |
| the page, fresh site | | | 5.56 s (runs 5.51, 5.56, 6.10) | rows 4.80 s |
| the page, aged site | | | 4.87 s (runs 4.80, 4.87, 4.91) | rows 4.10 s |

- (a) the settings store: 0.83 s on the fresh site, 0.095 s on the aged one;
- (b) the group store and the groups file: 3.26 s + 0.57 s + 0.07 s in the rows, 3.9 s of the 4.8 s the rows took (with the settings store, 4.74 s);
- (c) decoding: 3.78 s of the 3.81 s spent on `groups-settings.json` is `decode_json`, and 4.6 s of the 5.56 s of the page is decoding in all;
- (d) the derivation itself: the rows' time less everything they read is 0.06 s, about 1 ms a row (a row took 79 ms at the median);
- the rest of the page (the heal, the group view, the roles) took 0.77 s.

Opens of each file in one request (aged site): `groups-settings.json` 409, groups file 501, `user-settings.json` 1, `lazysite.conf` 151, users 1. So the store reads and decodes were the cost, and the derivation was not: the change in the next section followed.

# What was changed

`Lazysite::Auth::Settings::hold_stores` opens a hold that lasts as long as the guard it returns. While it lives, `read_settings`, `read_group_settings`, `_groups_membership` and `Verify::read_groups` keep what a successful read returned and give it to the next ask. `users-page`, `users-detail` and `keys-list` open it after the heal, derive their rows, and let it go before the group view is built. A read that failed is not kept, so an absent, unreadable or undecodable store answers every row as before; a write through the store writers empties the hold. One hold at a time: `hold_stores` dies when one is already open, and the guard's end leaves nothing held (two guards released in opening order would leave a hold with no guard, and a write inside an inner one would leave the outer stale). `_groups_membership` and `Verify::read_groups` hand each caller its own copy of the member lists; `read_settings` and `read_group_settings` hand out the held structures themselves, as a read-only contract written at `hold_stores`: handing out a deep copy per row was measured (below) and the page took 0.80 s against 0.37 s, over the 0.7 s the page was to stay within, and `t/unit/users/1628` takes a digest of the held structures at every read under the hold and fails if a row changed one. `settings-get`, the credential doors and every other caller never open a hold, so they derive one account per request and nothing is carried from one request to the next (`t/unit/users/27` is about a settings cache that must not serve a superseded file: this is not that cache, and it is gone when the list ends). `lazysite.conf` is read as before: 0.009 s for 150 reads.

After, the same probe and site, median of three: the page takes 0.37 s on the fresh site (runs 0.36, 0.37, 0.37) and 0.36 s on the aged one; the rows took 0.15 s (0.7 ms a row at the median) instead of 4.80 s. Opens: `groups-settings.json` 10, groups file 3, `user-settings.json` 1, users 1, `lazysite.conf` 151. The opens of the three stores were counted once, with `t/lib/StoreOpenCount.pm` and the callers named at each open, in one run of `users-page limit=50` on the healed 701-account site: `groups-settings.json` 10 = 8 in the heal, 1 by the first row (held for the other 49 rows), 1 in the group view; the groups file 3 = the first row's two readers and the group view; `user-settings.json` 1 = the first row. In the 1617 test: `users-page limit=50` at 701 accounts took 0.43 s.

With deep copies handed out for every read under the hold (the same probe and site, median of three): 0.80 s on the fresh site (runs 0.79, 0.80, 0.81) and 0.80 s on the aged one (0.76, 0.80, 0.82), the rows 0.57 s, of which the settings store's 150 reads took 0.40 s; the opens were the same. With the copy kept for the member lists only: 0.37 s fresh (runs 0.37, 0.37, 0.38) and 0.36 s aged (0.36, 0.36, 0.37). The second is what ships.

Tests: `t/unit/users/1628` counts the opens at 301 and 9 accounts and for pages of 5 and 50 (with the settings file young and old, the same bounds), compares every row of the three actions with `settings-get` (an account in a group that limits it, one with its own override, one in a nested group, one in no group, one locked directly, one with no settings entry), covers an absent, an unreadable, an undecodable and a not-an-object (`[]`, `null`) store, comparing the rows, `store_readable`, `store_unreadable` and the refusal's kind and message with `settings-get`'s, and takes a digest of the held structures at each read; `t/unit/users/1629` holds that a write empties the hold and that a hold is one at a time; `t/lint/1035` holds that only the users tool opens a hold; `t/unit/users/1617` bounds the opens of the Users page's first load.

# Known limits

- A list is a snapshot taken at the first read after the heal: a change made by another process during the list is not seen in it, where before a page could mix versions of a store across its rows.
- `lazysite.conf` is still read once per row (150 reads, 0.009 s for the page).

# Not asked

- No change to `settings-get` or the credential doors, which derive one account per request.
