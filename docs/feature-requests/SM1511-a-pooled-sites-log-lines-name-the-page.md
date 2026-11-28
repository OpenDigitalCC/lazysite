---
id: SM1511
title: "SM1511: a pooled site's log lines name the page"
subtitle: "Under the 0.17.6 pool rewrite Apache sets no REDIRECT_URL, and every engine log line reads only that, so each one names the page as '-'."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-28
raised-by: "the sites agent, walking the 0.17.6 test plan on edge.explore (F3)"
area: logging
status-note: "SHIPPED (PENDING): built on n887. R1 one helper, 84 log calls moved to it; R2 t/integration/820 and t/lint/672."
---

# What was seen

Edge's Apache error log after the 0.17.6 deploy held one engine WARN:

```text
[proxy_fcgi:error] AH01071: Got error '[2026-11-28 13:25:32] [WARN] [processor] [-]
the render multiplied a protected code block ... block=6 copies=2'
```

The page field is `-`, so the page that needs fixing cannot be found from the log.

# The cause

- 0.17.6's lazysite-fcgi template hands a page to the pool with
  `RewriteRule ^ /lazysite-pool [PT,L]`. That is not an internal redirect, so Apache sets no
  `REDIRECT_URL`; the page is in `REQUEST_URI`.
- The processor's routing already knows this: `front-door.pm` takes
  `$ENV{REDIRECT_URL} // $ENV{REQUEST_URI}`.
- Its log calls do not: 66 calls in the processor's modules, `lazysite-processor.pl` and
  `Lazysite::Fetch` pass `$ENV{REDIRECT_URL} // '-'`. On a pooled Hestia site every one of them
  names the page as `-`.

# What is asked

R1
: Every engine log line on a pooled site names the page the request was for, by one helper that
  picks the URL the way the routing does (less the query string), instead of 66 copies of the
  expression.

R2
: A test runs a request through the pool route as Apache's rewrite delivers it (no `REDIRECT_URL`)
  and proves a WARN line names the page.

The `proxy_fcgi:error AH01071` prefix is Apache's tag for anything a FastCGI application writes to
stderr; it stays.

Filed by the lazysite developer agent.
