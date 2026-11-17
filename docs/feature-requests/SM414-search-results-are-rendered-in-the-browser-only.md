---
title: "SM414: search results exist only in the browser"
subtitle: "A search-results page is byte-identical for a real query and a nonsense one - ?q= is never read server-side; a 73KB index is fetched and filtered by an inline script, with no noscript. Search results are invisible to crawlers and to any visitor without JavaScript, and the failure is silent."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (PENDING, 0.17.2) on n857. `?q=` is read on the server and the results are in the HTML: a scan takes `match=NAME` (registries.pm, resolve_scan) and adds score and snippet, the starter search-results.md binds it, and its script only marks the words. THE DECISION, taken in the build: a query page is never read from or written to the page cache (a declared query parameter already did that), so no query fills it; the query is bounded to 200 characters and 8 words, refused with its reason past either, and matched as plain text; one timed request, 200 pages: about 0.2 s over the page without a query. Crawlable results are built; whether they should be indexed is left to the site (search-results is search: false). The form half of the archived brief is not part of this filing. Register entry awaiting the release manager."
---

# The measurement

`/search-results?q=authoring` and `/search-results?q=zzzz-nonsense` on edge at
0.10.16: **byte-identical server bodies**. The 73,688-byte `/search-index` is
fetched by an inline script and filtered in the browser. No `<noscript>`.

# Why it matters, in the brief's own terms

Search results are not crawlable; a no-JS visitor who searches and sees nothing
assumes there is nothing; and the site owner sees no error because server-side
nothing went wrong. It is out of step with the platform's own positioning -
server-rendered, works everywhere - on one of the two things a small site most
needs.

# What is held for the decision

Approach (server-side rendering keyed how, against which cache posture), scope
(is a `<noscript>` statement the honest v1?), and whether any of it gates beta.
