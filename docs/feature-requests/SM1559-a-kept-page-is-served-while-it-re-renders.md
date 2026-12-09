---
id: SM1559
title: "SM1559: a kept page is served while it re-renders"
subtitle: "BOOM Lab: one warm visit in ten to a kept shop page waits for an Odoo render (p90 11.7 s, median 102 ms). Other visitors should get the kept copy while one request renders. Measure first."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "odoo (BOOM Lab), inbox 2026-12-09-from-odoo-serve-the-kept-copy-while-a-page-re-renders.md"
area: cache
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

- **BOOM Lab's reading, not yet proven by timestamps.** A visitor who arrives while the warmer's render runs finds the copy stale, and waits for or starts a render of their own.

# What is asked

1. **Measure first.** Confirm that the slow visits line up with re-renders: request timestamps against the page channel's render entries. BOOM Lab will rerun with per-request times.
2. **Then, one of:**
   - while a kept page is being re-rendered, other requests for it get the existing kept copy at once (stale-while-revalidate), and only the request that started the render waits; or
   - an equivalent the engine prefers. For example, a way for the warmer to ask for a fresh render that replaces the kept copy without ever marking it stale.
3. **Limits kept either way:**
   - a page whose copy is older than a hard limit, or absent, still renders in the request, as now;
   - per-visitor pages (signed-in, never kept) are unchanged.

# Notes

- SM1082 lists stale-while-revalidate headers on anonymous pages as a later item. This asks for the engine's own kept copy, not a header.
- The site and the warmer are BOOM Lab's; nothing in them needs changing on lazysite's side.
