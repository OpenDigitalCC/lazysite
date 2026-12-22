---
id: SM1617
title: "SM1617: no test loads the accounts and groups lists at the size a migration brings"
subtitle: "The Users page of 0.17.2 failed to load at 682 imported accounts. Paging came in 0.17.10 (SM1361); the tests that hold it use a handful of accounts, so the load time at several hundred is not held by any test."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - t/unit/users/1617 generates 700 accounts and five groups and times the pages first-load calls (users-page limit 50, group-settings-get, list) within 30 s, each answering a page with next_cursor and total. Test only; no runtime change."
raised: 2026-12-20
raised-by: "the sites agent, sites.lazysite.io on 0.17.2, 20 December 2026"
area: tests
---

# What happens

On a multi-domain instance running 0.17.2, `/manager/users` reported "Failed to load users" with the browser's parse message after 682 accounts were imported; the web server in front answers 504 as an HTML page after about 30 s, which is the likely cause. The operator asked for pagination.

Pagination is already built on main: n919 (SM1361), commit 145f092d7, first in 0.17.10. The accounts list takes `limit` and `cursor` (`users`, `users-detail`, `users-page`, and `groups-list`), and the Users page loads a page at a time with a show-more button (`starter/manager/users.md:161`-`:264`, `users-page` asked with `limit`, `:206`). This is not a request to build it again, or to backport it. The Groups page does not use the paging parameters (`starter/manager/groups.md:187`, `apiCall({ action: 'list' })`).

What no test holds is the size. The paging tests use 8 accounts (`t/unit/users/117-*.t`) or a few rows (`t/unit/manager/986-every-list-that-grows-pages.t`, `t/integration/827-*.t`). The one test that generates several hundred accounts, `t/unit/users/50-the-address-check-reads-one-field.t`, is about the approval's address check (SM983: 700 accounts, 26.7 s down to 0.27 s) and does not load the lists. The page's first load asks for `max(USERS_PAGE, accounts already shown)` accounts, capped at 500 (`users.md:206`), so what a first load costs at 700 accounts is read nowhere.

# What is asked

1. A test that generates about 700 accounts (with a handful of groups and the settings an imported account has) and loads the Users page's API call (`users-page` with its first-load limit) and the Groups page's API call (`list` or `groups-list`), each within a stated time bound, and that the answer carries `next_cursor` and `total` when there are more than a page. The bound is set from a measurement on the gate's own machine, not a guess, and the test records the measured figure.
2. If the measurement shows the first page of `users-page` growing with the accounts (the per-account settings derivation, as `users-detail` did before SM983), file that as its own finding with the figure.
3. The sites agent's own check, on a live site at about 700 accounts on a release with paging, is a separate confirmation and is not a condition of this filing.

# Order

Small. A test only; the paging code is not changed by this filing.
