---
id: SM1559
title: "SM1559: a kept page is served while it re-renders"
subtitle: "BOOM Lab: one warm visit in ten to a kept shop page waits for an Odoo render, and a visitor during a render starts a second one (measured). A render whose Odoo read fails is kept and served empty. One render at a time, and keep the last good copy."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-09
raised-by: "odoo (BOOM Lab), inbox 2026-12-09 06:14 and 06:26 UTC (serve-the-kept-copy, and its measurement)"
area: cache
status-note: "SHIPPED (PENDING) - Ruling 375 (2026-12-11) to build. A per-page non-blocking lock: one render of a lapsed kept page, others sent the copy (hard limit kept_max_age, 3600 s). A source's failed read (failed => 1; Odoo sets it) keeps the good copy and WARNs. Tests: t/unit/processor/266, odoo/14."
---

# What was seen

- **The page.** A shop page whose render reads Odoo is kept with a ttl of 60 s.
- **The warmer.** A small warmer beside the server refreshes the page every 45 s. It ages the kept copy's mtime past the ttl, then asks for the page once.
- **The render.** On BOOM Lab's machine it takes 2–31 s, and the Odoo read dominates.
- **The measurement.** 20 warm visits on lazysite 0.17.13 (container, nginx plus the FastCGI pool, one request at a time):

```datatable
columns: Line | Median | p90 | Slowest
widths: X | 2.5cm | 2.5cm | 2.5cm
bold: 1
---
Page HTML, kept copy | 102 ms | 11.7 s | 25.7 s
A static asset, same site | 68 ms | 89 ms | -
```

- **BOOM Lab's reading.** A visitor who arrives while the warmer's render runs finds the copy stale, and waits for or starts a render of their own.

# Measured (BOOM Lab, 9 December 2026, 06:16-06:20 UTC)

A second run of 20 warm visits, one at a time, read against the site's access log (`tm` phases per request). The slow visits are exactly the renders.

```datatable
columns: Time | Warmer's render | Visitor at the same moment
widths: 2.2cm | X | X
bold: 1
---
06:17:06 | 1.9 s | rendered again itself: 2.3 s
06:18:23 | 34.2 s | (06:18:24) rendered again itself: 4.8 s
06:18:37 | 3.2 s | (06:18:38) rendered again itself: 3.3 s
```

- **The other visits.** Every other visit got the kept copy in 35-74 ms (`render` 5-22 ms).
- **What a visitor during a render does.** It does not wait for the warmer's render. It starts a full render of its own (`render` and `write` in its `tm`), so with a slow Odoo there are two backend reads at once.

# A second fault: a failed render is kept

- **What happened.** At 06:23:59 the warmer's render took 54.7 s and wrote a 4,206-byte page instead of the usual 22,793.
- **Why.** The page's Odoo read had failed. An earlier log shows the same size when Odoo was unreachable: the page variable "read nothing".
- **The effect.** That copy was kept like any other, so until the next render every visitor got the page without its data, fast.

# What is asked

1. **Measured.** Done; see above.
2. **One render per kept page at a time.** Choose one of:
   - while a kept page is being re-rendered, other requests for it get the existing kept copy at once (stale-while-revalidate), and only the request that started the render waits; or
   - an equivalent the engine prefers. For example, a way for the warmer to ask for a fresh render that replaces the kept copy without ever marking it stale.
3. **A failed read keeps the good copy.** When a render's data read fails, the previous good copy goes on being served, and the failure is logged. It is not replaced with the empty page. A page with no good copy yet renders as now.
4. **Limits kept either way:**
   - a page whose copy is older than a hard limit, or absent, still renders in the request, as now;
   - per-visitor pages (signed-in, never kept) are unchanged.

# Notes

- SM1082 lists stale-while-revalidate headers on anonymous pages as a later item. This asks for the engine's own kept copy, not a header.
- The site and the warmer are BOOM Lab's; nothing in them needs changing on lazysite's side.
