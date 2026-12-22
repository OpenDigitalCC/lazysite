---
id: SM1628
title: "SM1628: a page of accounts still reads the settings and group stores once per row"
subtitle: "After SM1626 the Users page heals the group store once per request, but each row's derivation still reads the stores again: 50 rows at 701 accounts took 5.74 s on the build machine, where the list of the same accounts took 0.25 s."
brand: plain
standard-margins: true
status: candidate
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

# Not asked

- No change to `settings-get` or the credential doors, which derive one account per request.
