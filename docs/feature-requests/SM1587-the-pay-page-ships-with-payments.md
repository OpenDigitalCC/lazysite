---
id: SM1587
title: "SM1587: the pay page ships with the payments extension, not with every site"
subtitle: "starter/pay.md, the page a staff payment link opens, is laid on every new site as starter content, though it works only with the payments extension. It moves to the payments extension, which provides it at the page payments_pay_page names when the extension is turned on. A site without payments has no dead page."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-17
raised-by: "the owner, 15 December 2026, choosing 'Ship with payments' for starter/pay.md"
area: extensions
status-note: "DECIDED (2026-12-17) - the owner took the plan's six recommendations: a generic site_pages hook; a manage_payments action copies the page to the site (else the guide names its path); the upgrade says when /pay goes; a stateless unedited copy is left; system_pages stays for SM1490; hook and page move in one release. Plan: docs/plans/2026-12-17-the-pay-page-ships-with-payments.md."
---

# What happens

`starter/pay.md` (SM1480 decision 5) is classed `starter_role: content` and laid on every site made with `--starter`. It posts the link's order and access token to `/cgi-bin/lazysite-pay.pl?start=1`, which answers only when the payments extension is on. On a site without payments the page is laid, reachable at `/pay`, and does nothing useful.

The payments extension already names the page: its `payments_pay_page` setting (default `/pay`, `extensions/payments.pl:120`), which `card-payments.md` documents as where staff links point.

No extension provides a site page today; extensions add manager pages, endpoints and hooks.

# What is asked

1. **`starter/pay.md` leaves the starter.** A new site gets no pay page unless payments is turned on.
2. **The payments extension provides the page** at the path `payments_pay_page` names, with the same content and the same rules: no amount, currency or price on the page, the order and token sent to the start route and nothing else of the link. A site may still replace it with a page of its own at that path, and the site's page wins.
3. **Existing sites keep what they have.** A site's edited `pay.md` stays. An unedited starter copy is treated as the starter treats any unedited starter page (`t/tools/281`).
4. **The tests that name `pay.md`** (`t/unit/payments/103`, `t/tools/281`, `t/unit/processor/155` and `170`, `t/unit/manager/420`) follow the page to its new home. New tests show:
   - a site without payments has no pay page;
   - a site with payments answers at `payments_pay_page`, at the default and at a changed path;
   - a site's own page at that path wins.

How the extension provides the page is the build's choice. If it needs a core hook, the hook is generic (any extension may provide a page), and is filed on its own, as ruling 370 asks.

Built after 0.17.14.
