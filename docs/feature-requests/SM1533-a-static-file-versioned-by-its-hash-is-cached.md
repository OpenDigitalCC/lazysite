---
id: SM1533
title: "SM1533: a static file versioned by its own hash is cached, wherever it sits"
subtitle: "On an app site every page re-checks 8 to 13 unchanged scripts and style sheets with a 304; three changes let them come from the browser's cache."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-30
raised-by: "a site project agent's field report (inbox, 2026-11-30, static caching on a dev-server site)"
area: performance
status-note: "SHIPPED (0.17.10): Built (R1-R3, ruling 339): a static file asked for with ?v= equal to its own hash is kept a year; a protected path is no-store; a site with no install state links engine assets by their own hash. t/unit/processor/265."
---

# What was seen

On an Odoo-backed app site on the dev server, every page asks again for 8 to 13 unchanged scripts and
style sheets, each answered 304. On the dev server each 304 costs 0.7 to 1.0 s, six at a time, so
about 2 s of each page load is re-checking. The page's Odoo reads start only after it. These are the
reporter's figures; they were not repeated for this filing.

The reporter's reading of `_dev_static_versioned`:

- The engine's own assets (`/assets/lazysite-chrome.js`, `/assets/lazysite-app.js` and the others on
  its list) are cacheable only when `?v=` equals the installed version. On this site the layout emits
  an empty `?v=`, so they are always `no-cache, must-revalidate`.
- `/assets/lazysite-odoo.js` (about 35 KB, on every page of an Odoo site) is not on the list.
- A site's own app files (`/<app>/assets/<file>?v=<hash>`) can never be cached. The year-long rule
  covers `/lazysite-assets/` only.

The reporter's workaround: copy each asset under the active theme's folder and link it with a hash.

# What is asked (ruling 339)

R1
: `/assets/lazysite-odoo.js` joins the assets that are cached when their `?v=` matches, as the others
  on the list are.

R2
: A static file anywhere under the docroot, asked for with `?v=` equal to the first 12 hex characters
  of the file's own SHA-256, is answered with the year-long immutable cache header that
  `/lazysite-assets/` gets today.
  - The server computes the hash and compares it with `?v=`.
  - A wrong or stale `?v=` gets the ordinary revalidating header, never the long one.
  - The rule is the same on the dev server, the CGI, the pool and the static fast paths. A path the
    access rules protect keeps its access check and gets no `public` caching.

R3
: Find why the layout emits an empty `?v=` on a dev-server site (no `.install-state.json`), and fix
  it. A dev-server site gets a stable version string, so R1's match can hold.

# What a build must keep true

- No file is cached past a change. The hash is the file's content, never its time stamp.
- The hash is not recomputed on every request. It is cached by size and time stamp, or computed when
  the file is written.
- Test: each R fails against main. A changed file with the old `?v=` gets the revalidating header.
  A protected path is never `public`.

Filed by the lazysite developer agent.
