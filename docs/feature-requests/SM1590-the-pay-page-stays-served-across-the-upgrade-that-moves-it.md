---
id: SM1590
title: "SM1590: the pay page stays served across the upgrade that moves it into the payments extension"
subtitle: "SM1587 moves the pay page from the starter into the payments extension, and an upgrade removes a site's unedited starter copy. Whether a site's /pay goes unanswered at any point during that upgrade has not been checked."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-17
raised-by: "the lazysite dev agent, from the SM1587 build review; the owner asked for it to be filed on 17 December 2026"
area: payments
status-note: "SHIPPED (next release) - install.pl removed the unedited pay.md before the hook index was rebuilt, so /pay answered 404 between. It now removes it after, only if the installed processor serves the page without it; else it stays, as with an older pool. Aside for ms, up to 60 s if hung; a killed run is restored next upgrade. Test: tools/998."
---

# What happens

Before SM1587, the pay page was a starter file copied into each site. SM1587 ships it in the payments extension (`extensions/payments/pages/pay.md`), served through the `site_pages` hook when the site has no page of its own at that path. An upgrade removes a site's starter copy when it was never edited, and says where it went (`t/tools/997`).

`/pay` is answered by the extension only when the extension's payload is installed, the extension is on for the site, and its path function answers. The upgrade's steps were not checked for an order in which the starter copy is gone and one of those three is not yet true. A visitor following a pay link in that window would get the site's 404.

# What is asked

1. **Check the order.** Read the upgrade path for a site with payments on: the deb upgrade, the tarball upgrade and the Docker image upgrade. Say, for each, whether the starter copy is removed before or after the new payload is in place and on.
2. **If any path has a window**, remove the starter copy only once the extension answers `/pay` for that site, or leave it in place and let the upgrade's next run remove it.
3. **A test**, through the upgrade rig: a site with payments on and an unedited pay page answers `/pay` at every step of the upgrade.

# Not asked

- No change to an edited pay page: it stays, as SM1587 decided.

# Order

After SM1587 lands.
