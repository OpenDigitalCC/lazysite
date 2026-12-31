---
id: SM1722
title: "SM1722: one site's busy pool does not slow the other sites on the host"
subtitle: "A crawler kept one pooled site at its CPU quota for about an hour and every other site on the same web server took about 20 seconds a request. The owner ruled that a faulty site is slow or fails fast on its own."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - a defect reported by the sites agent on 30 December 2026 with the owner's ruling of the same day: one faulty site must not affect others; that site alone is slow, or times out and fails fast. Five things are asked. A proposed order and the decision points go to the owner before any build. Nothing is built."
raised: 2026-12-30
raised-by: "the sites agent, from an outage on a Hestia host running 0.17.23, at the owner's request, 30 December 2026"
area: pool
---

# What happened

The sites agent's note, 30 December 2026, from a Hestia host running 0.17.23. The figures are the note's. I did not repeat them.

- A crawler asked one pooled site for its list pages about 1.3 times a second for about an hour, walking every sort, filter and page combination. The list pages declared seven `query_params`, so no request was answered from the cache and each was a full render.
- That site's pool (3 workers, `CPU_QUOTA=100%`) ran at its quota throughout and was throttled for about 6.7 hours of CPU time in all.
- Every other site on the host, pooled or plain CGI, then took about 20 seconds for any request, static files included, measured on the host itself. Stopping the one pool brought them back to under a second at once.

The note's reading of the cause: each request to the busy site holds one of the web server's workers while it waits in that site's queue, the crawler adds them faster than one throttled CPU serves them, the web server's workers fill, and every site waits for a worker.

# The owner's ruling

30 December 2026: "One faulty site shouldn't impact others - that is an engine weakness that needs fixing. The problem should be isolated to the site, and either that site only is slow, or times out and fails fast."

# What the shipped files show

Read on main at 67283336c by search, not traced through a running server.

- `installers/hestia/lazysite-fcgi.tpl` and `.stpl` reach each site's pool through `proxy:unix:/run/lazysite/%domain%.sock|fcgi://localhost/` with `ProxyTimeout 150`. I found no setting in them that bounds how many of the web server's workers one site may hold.
- `tools/lazysite-pool.pl` listens with a backlog of `SOMAXCONN`. The answer 503 with `Retry-After` that I found belongs to relayed scripts (the relay cap in `lazysite-processor/front-door.pm`, which waits up to 5 seconds for a slot). I found no such answer for a page request that waits for a worker.
- `tools/pool-limits.defaults` sets `CPU_QUOTA=100%`: a site's workers share one CPU. The cap isolates CPU. It does not isolate the web server's workers, which is where the failure crossed from one site to the others.

# What was asked

1. **A saturated pool answers at once.** When a pool's queue is deeper than it can serve in a few seconds, it answers 503 with `Retry-After` and does not hold the web server's worker.
2. **One site cannot take the whole web server.** The Hestia templates and the other installers bound how many web-server workers or connections one site's pool can hold, with a short connect and queue timeout.
3. **The cache is keyed on declared parameters.** A page may declare its parameters cacheable (known names only, values from a declared or bounded set, order-independent), kept under the page's `ttl:` with a cap on variants per page. Today a request carrying a declared `query_params` name skips the cache both ways.
4. **A per-visitor pace limit before the render.** A visitor sending uncached renders faster than a set rate is refused, with an audit row.
5. **The statistics say it.** A day whose pool was throttled most of the time shows it, with the paths that cost the most CPU.

# Acceptance, from the ruling

With one site's pool saturated by uncached requests arriving faster than its quota serves them, every other site on the host keeps its normal response time (a static file and a page on two other sites, measured before and during), and the saturated site answers slowly or answers 503 with `Retry-After` within a few seconds. It never holds a web-server worker for the full proxy timeout. This holds for pooled sites and CGI sites on the same web server and for every shipped installer.

The proof needs a load, so it runs on a constrained lab machine, never on the development host.

# Proposed order

Points 1 and 2 answer the ruling directly and are proposed for before the 0.18.0 stable. Points 3, 4 and 5 reduce how often a pool is saturated and report it; they are proposed for after the stable unless the owner rules otherwise.

# Points for the owner to rule

1. Whether points 1 and 2 go before the 0.18.0 stable, as proposed.
2. For point 1, how long a request may wait for a worker before the 503. The relay cap already uses 5 seconds.
3. For point 2, whether the bound is a share of the web server's workers or a fixed number per site, and whether an operator may change it per site.
4. Whether `CPU_QUOTA=100%` stays the default (ruling 365). The note relays the owner's question of why a site's workers all share one CPU.

# What I did not check

I did not reproduce the outage. I did not read the nginx templates, the container installer or the plain Apache documents for the same weakness. Whether Apache's own settings can bound one proxy target's workers on the versions Hestia ships is unread.
