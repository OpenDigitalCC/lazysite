---
id: SM1519
title: "SM1519: a static file on a site with access rules is served at pool speed"
subtitle: "On a site with an ACL store, every static request goes through the auth CGI, started per request. On edge at 0.17.7 a 184-byte file takes 460 ms and a rendered page 145 ms."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-28
raised-by: "the sites agent's re-measure on edge.explore at 0.17.7 (Q2, Q3)"
area: performance
status-note: "SHIPPED (PENDING), n895: R1 and R3 built in the lazysite-fcgi Hestia templates and vhost-fcgi.conf.example (a cookie-less static goes to the pool, a cookie keeps the wrapper); t/integration/824 holds the pool's answer equal to the wrapper's anonymous one. R2's bench row not added: it needs the counters baseline re-taken."
---

# What was seen

Signed out, 10 calls each, from the sites agent's re-measure at 0.17.7:

```datatable
columns: Path | Bytes on the wire | Median ms
---
/ (rendered by the pool) | 2857 | 145
/lazysite-assets/.../main.css | 3700 | 484 to 516
/lazysite-assets/.../favicon.svg | 452 | 462
```

The time does not depend on size. It is close to what pages took at 0.17.5, before the pool
(322 to 441 ms).

# The cause

Edge has an ACL store (`lazysite/auth/acls.json`). The SM223 rules in every template send each
existing static file on such a site to `/cgi-bin/lazysite-auth.pl`, so the engine can decide
access. The template states the cost: "on a site with any ACL entry, every static request goes
through the engine". That wrapper is a CGI. It starts perl and the processor for each request, as
every page did before 0.17.6. Pages now go to the pool; static files on a site with rules still
do not.

# What is asked

R1
: A cookie-less static request on a site with an ACL store is decided and served by the pool, the
  same as a page. A request with a session cookie keeps the auth wrapper, as pages do.

R2
: A file outside every rule costs the same order as a page on such a site. The SM1508 bench
  carries a static row on a site with an ACL store.

R3
: A protected file is refused, or bounced to sign-in, exactly as now. t/integration's ACL static
  tests pass unchanged through the new route.

Filed by the lazysite developer agent.
