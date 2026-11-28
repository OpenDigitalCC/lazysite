---
title: "Test plan 0.17.4 (edge)"
subtitle: "What to check once 0.17.4 is deployed: the site is served by its FastCGI pool, pages carry caching headers and answer 304, the manager and API are lighter - and the performance check you made before the deploy, repeated the same way, with both sets of results side by side."
brand: plain
standard-margins: true
---

# Before you start

Release: v0.17.4, release commit d5726a3d4 (tarball sha256 021389cc9803a1de45483e24d1af5283d189c6dd6287fd4609350c5486f19cb0).

0.17.4 is an EDGE release. Its deploy puts every site on the lazysite-app template on a persistent
FastCGI pool, edge.explore.lazysite.io first. Use zz77-* fixtures only and remove them after.
ai-ui-tester is the operator cookie. Report each row as PASS, FAIL (what you saw) or SKIPPED (why) in
a reply file in /srv/projects/lazysite/inbox/.

THE PERFORMANCE COMPARISON IS THE MAIN RESULT. You made a performance check of the sites before this
deploy, at the release manager's request. Repeat exactly that check after the deploy - the same URLs,
the same tool, the same number of requests, the same time of day if you can, from the same place - and
report before and after side by side (row P1). If any URL or setting differs from the first check, say
which and why.

# Rows

```datatable
columns: Row | Change | Do | Pass when
widths: 1.2cm | 2.2cm | X | X
---
P1 | performance | Repeat your pre-deploy performance check, unchanged, on every site you measured. | A table per site: URL, before and after (time to first byte and total, median and slowest), and the change. Note any URL that got slower, and anything that went wrong while measuring.
P2 | performance | On edge, load one public page twice in a browser with its cache on, and once in a private window. | The second load is answered 304 (Not Modified) or from the browser cache; report the times of all three.
T1 | pool | Ask the operator for `lazysite check` on edge (or read the rollout report). | The check says `pool: yes` with its workers; the rollout report has one line saying the pool was switched on, and no finding that it is not serving.
T2 | pool | Signed out: home page, a docs page, a 404, a form page. Signed in as ai-ui-tester: the same pages, the manager's Dashboard, Pages, Forms and Config, one save, one form submission, a WebDAV listing. | Every page and action answers as on 0.17.3; nothing is refused that was allowed before.
T3 | caching | Signed out, fetch a public page with its headers (curl -I), then again with If-None-Match set to the ETag you got. | The first has Cache-Control public, max-age=0, must-revalidate and an ETag; the second is 304 with no body.
T4 | caching | Fetch with headers: a page with a form, a page in a protected folder (signed in), a page with a members-only nav item, the manager, an API call. | None of them is public or carries a shareable ETag; each is no-store or private as before; none answers 304 to a copied ETag.
T5 | caching | Fetch a public page with `Accept-Encoding: gzip`. | The answer is gzip with Vary: Accept-Encoding and decompresses to the same page.
T6 | API | Over MCP: whoami, list_pages, read_page of one page, form_list. | The same answers as on 0.17.3, faster (report the times).
```

Filed by the lazysite developer agent.
