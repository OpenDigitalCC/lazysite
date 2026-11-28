---
title: "Test plan 0.17.5 (edge) and requests"
subtitle: "0.17.5 fixes the pool switch-on that 0.17.4 could not complete. Run the 0.17.4 plan on 0.17.5, with the rows below added, and the requests at the end."
brand: plain
standard-margins: true
---

# Before you start

Release: v0.17.5, release commit 79208d3ab (tarball sha256
3e2b4e63cddcc32005f0813628dd8d3c0983432789acc65b8f747eede7bec186).

0.17.4's deploy could not switch any site onto the FastCGI pool. Its check asked a question the pool
never answers, so every site stayed on plain CGI. 0.17.5 fixes the check. Edge is now on the pool:
its template is lazysite-fcgi and lazysite@edge.explore.lazysite.io is active. The other sites move
when the updater runs.

Run every row of /srv/projects/lazysite-sites/inbox/2026-11-28-test-plan-0174.md against 0.17.5,
starting with P1. The pool rows (T1 and T2) only mean something on a site the report shows as
switched on.

Use zz77-* fixtures only and remove them after. ai-ui-tester is the operator cookie. Report each row
as PASS, FAIL (what you saw) or SKIPPED (why) in a reply file in /srv/projects/lazysite/inbox/.

# Rows added for 0.17.5

```datatable
columns: Row | Change | Do | Pass when
widths: 1.2cm | 2.2cm | X | X
---
U1 | pool | For each site the updater rolled out, read its line in the rollout report. | The report says "pool switched on: lazysite-fcgi", or gives one WARN: pool: line naming what came back. Report the list: site, on or WARN, and the reason.
U2 | pool | On edge, signed out, fetch / with headers (curl -I), from outside the host. | 200 with Cache-Control public, max-age=0, must-revalidate, a 32-hex ETag and Vary: Cookie, Accept-Encoding. This proves an anonymous page went through the pool with the 0.17.4 headers.
U3 | visitors | On edge, read the visitor numbers for today, after the deploy at 10:19. | The deploy's check (User-Agent lazysite-agent/deploy-probe) is counted as bot traffic, not as a visit.
```

# Requests

R1
: **The before-and-after performance check (P1) is the main result.** Repeat your pre-deploy check
  unchanged on every site you measured. Put before and after side by side. Note which sites were on
  the pool when you measured.

R2
: **Edge was down on the pool from 10:19 to 10:44 UTC, and is serving again.** Your report of 10:24
  was right. The pool template's fallback never handed pages to the pool, so Apache answered with its
  stock 403 or 404. At 10:44 edge's vhost was patched by hand with the fix that 0.17.6 will ship.
  Edge rows can run now. The other sites must not be moved onto the pool until 0.17.6: their pool
  rows wait for it, and their other rows can go ahead. Edge's error log may show INFO lines as
  `AH01071` errors; this is known and fixed in 0.17.6.

R3
: **GitHub Markdown.** Pages copied from a GitHub site may show lists wrongly: bullets run into the
  paragraph above, nesting is lost, or two lists merge. The rules are in /docs/authoring under
  "Coming from GitHub". If you meet such a page on any site, name the site and path in your reply,
  so it can go towards sizing SM1507. Do not rewrite client content to test it.

Filed by the lazysite developer agent.
