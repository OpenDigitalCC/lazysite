---
id: SM1650
title: "SM1650: the cached not-found page carries the first visitor's address"
subtitle: "The not-found page is rendered once and kept as 404.html, and a layout builds its breadcrumb from the request path, so every later 404 shows the breadcrumb of whichever missing address was rendered first."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-23
raised-by: "the lazysite sites agent, 23 December 2026"
area: processor
status-note: "SHIPPED (next release) - not_found renders the kept 404 page at its own address (/404, no query string, no visitor address), so request_uri, page_url, a menu's current item and client_ip are the same for every missing address. A render made for one visitor by address no longer replaces a stale kept file. A fresh kept file is still read, never rendered. Test: t/integration/1650."
---

# What happens

On a site whose layout shows a breadcrumb, opening a missing address showed the breadcrumb of an earlier visitor's missing address (a path ending in `.html`, from an old site). Every later 404 showed the same wrong path until the kept page was renewed.

# Cause

`not_found` (`lazysite-processor/output.pm`) reads `404.html` while it is fresh and otherwise renders `404.md` through `process_md`, which keeps the render as `404.html`. A render reads the request from the environment, in `_request_path` (`lazysite-processor/layout.pm`: `REDIRECT_URL`, else `REQUEST_URI`, query and fragment removed). That value is `request_uri`, `page_url` and `page_url_raw` in the layout's variables, and the mark of the current item in a menu (`navs.<name>.html`, and `request_uri == item.url` in a layout's own loop). The first missing address was therefore in the kept file for everyone. SM355 removed the canonical link, which was one place the path went in; the layout's own use of the variables was left.

# What changed

The kept page is rendered at its own address. In `not_found`, a render made because the kept file is absent or stale runs with `REDIRECT_URL` and `REQUEST_URI` set to `/404`, `QUERY_STRING` empty and `$NEUTRAL_RENDER` set (which `render.pm` reads to give `client_ip` as empty), all in a `local` scope that ends with the render. The breadcrumb, `request_uri`, `page_url`, `page_url_raw`, a menu's current item and `client_ip` then read the same for every missing address, and so does the answer to the visitor who caused the render.

Reproduced first (`t/integration/1650`, before the change): a site layout printing those variables, `/first-missing-AAA` then `/second-missing-BBB`; the second answer and the kept file both held `/first-missing-AAA` in the breadcrumb, `request_uri`, `page_url`, `page_url_raw` and the marked menu item, and the first visitor's address in `client_ip`.

A render that belongs to one visitor (a template that asked the visitor's address through `visitor.in_profile`) is kept out of the file by `process_md`, but `not_found` wrote its result back to a stale file it found there, to keep the robots tag in it, so the visitor's render replaced the kept one. It no longer does.

The common path is unchanged: a 404 that finds the kept file fresh reads it and renders nothing, and the file is rewritten only when its content differs.

# Request-derived variables, and what the kept file holds for each

- `request_uri`, `page_url`, `page_url_raw`, a menu's current item: `/404` and the configured host.
- `query.*`, `params.*`: empty (the render is given no query).
- `page_source`: the not-found page's own source.
- `client_ip`: empty (it held the first visitor's address before).
- `auth_user`, `auth_name`, `auth_email`, `auth_groups`, `auth_required_groups`: empty in the kept file, and the test holds it free of the user a trusted identity header names.
- `visitor.in_profile`, `visitor.in_any_profile`: a template that calls them makes the render that visitor's, and it is never written to the kept file.
- the canonical link: removed by SM355; the robots tag is added.

# From the independent review

A reviewer made misses for different addresses from visitors with different client addresses, queries, cookies, forwarded headers, hosts and a signed-in identity, with a layout printing every request-derived variable it could find. Neither the kept file nor a later answer held anything of an earlier request. It judged the change fit to release. Noted and left:

- Under a persistent worker, the theme-preview context and the render-by-address flag are reset on the found-page path only, as before this change. By reading, a miss that follows a manager's theme preview in the same worker could render the preview layout into the kept file. It was not run under a pool, and it is not caused by this change.
- The tests set one of the three request variables the kept render neutralises; removing the other two is not noticed by them.

# What was not done

- A layout cannot show the missing address on the 404 page. A layout that needs it would have to be rendered per request, which is a cost on the path a scanner sweep uses.
- A second host that shares the docroot's `404.html` and has its own site settings is not examined here.
