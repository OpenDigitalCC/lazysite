---
id: SM1589
title: "SM1589: a request for a missing page costs what it did before extension site pages"
subtitle: "Since SM1587, a request that no page of the site answers asks each enabled extension that declares a site page for its path, by calling the extension's path function, before the 404. What that adds to every 404 has not been measured."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-17
raised-by: "the lazysite dev agent, from the SM1587 build review; the owner asked for it to be filed on 17 December 2026"
area: performance
status-note: "SHIPPED (next release) - a 404 ran each site-page extension's path function through the hook door every time (conf parsed, module checked). A site_pages record may now declare depends (files in lazysite/); the worker keeps the answer until the index, conf, version or those files change. Payments declares payments.conf. Test: integration/860."
---

# What happens

SM1587 added the `site_pages` hook kind. `_extension_site_page` in `lazysite-processor/extensions.pm` runs for a request no page of the site answers. For each enabled extension that declares a site page, with the page file present, it calls the extension's path function through the one hook door (`_call_extension_hook`), then compares the answer with the request's page.

The call is made on every such request, before the 404 is sent. With the payments extension on, that is every 404 on the site, including scanners asking for paths that never existed. `_extension_site_page` keeps no answer between calls; whether `Lazysite::Extensions::Hooks::call_hook` keeps one was not checked.

The cost of one call, and what it adds to a 404 under the pool and the warm fork, has not been measured.

# What is asked

1. **Measure it.** Compare the time to answer a 404 with the payments extension on and off, on the CGI path and under the pool, with the bench tooling the project already uses. Record the numbers in this filing.
2. **If the cost is more than a small fraction of a 404**, keep the answer: the path function's answer for a site does not change between configuration changes, so it can be held for the request's process and dropped when the site's configuration or the extension's state changes. Whatever holds it must follow the rules every other per-process cache follows: nothing carried between visitors (lint 269).
3. **A test** that holds what is kept: a changed setting is seen by the next request.

# Not asked

- No change to what page is served, or to who may see it.

# Order

After SM1587 lands. Point 2 only if point 1 shows the cost.

# Measured (work, not time)

The bench is not run on the build host; the cost is counted as work in one worker (t/integration/860). Without `depends`, 12 requests for a missing path made 12 trips through the hook door: 12 runs of the path function and 12 reads of `lazysite.conf` (the door parses it on every call), besides the payload checks and the function's own file read. With `depends: [payments.conf]` declared, 12 requests made 0 runs and 0 conf reads once the first answer was held. Time was not measured.
