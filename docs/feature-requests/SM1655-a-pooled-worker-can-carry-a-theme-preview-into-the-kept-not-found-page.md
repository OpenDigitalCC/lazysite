---
id: SM1655
title: "SM1655: a pooled worker can carry a theme preview into the kept not-found page"
subtitle: "The preview override is cleared at the start of a found page only. A miss that follows a manager's theme preview in the same worker reads the override that was left."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - found by reading, by the independent reviewer of SM1650 (24 December 2026). The preview context is reset on the found-page path and nowhere else, so a not-found render in the same pooled worker may use the previewed layout and theme and keep it as 404.html. Not run under a pool. Not specified or built."
raised: 2026-12-24
raised-by: "the independent reviewer of SM1650, through the lazysite dev agent, 24 December 2026"
area: processor
---

# What the code does

- `%PREVIEW_CONTEXT` holds the layout and theme a manager is previewing. It is cleared and set in `main` on the path of a page that was found (`lazysite-processor.pl:1902` to `:1905`).
- The render reads it for every render, and it wins over the site's own layout and theme (`lazysite-processor/render.pm:281`).
- A request that ends in the not-found page does not pass line 1902. In a pooled worker, which serves many requests in one process, the hash still holds what the last found page left.
- The not-found page is rendered once and kept as `404.html`, then served to every later miss while it is fresh (`not_found` in `lazysite-processor/output.pm`).

So, by reading: a manager previews a theme, the same worker next serves a miss when no fresh `404.html` exists, and the kept not-found page is rendered in the previewed layout and theme. Every visitor's miss then shows it until the file is renewed.

`$RENDER_BY_ADDRESS` is reset on the same line and has the same shape. Left set, it only stops a page being kept, which is the safe direction.

# What is not known

- It was not run. No pooled worker was driven through a preview and then a miss.
- Whether the per-request reset the pool makes between visitors (`reset_request_state`, and what lint 269 holds) clears the hash by another route. The reviewer read that it does not.
- Whether a preview request can end in a way that leaves the hash set at all (a preview is itself a found page, and the next found page clears it).

# What is asked

1. Reproduce it or rule it out: a test that serves, in one process, a preview request and then a miss, and reads the kept `404.html`.
2. If it holds: the preview context and the render-by-address flag are cleared where every other per-request state is cleared, before any path can render, and lint 269's table names them.

# Not asked

No change to how a preview is authorised or shown.
