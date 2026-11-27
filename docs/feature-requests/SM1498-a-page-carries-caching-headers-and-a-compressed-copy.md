---
id: SM1498
title: "SM1498: a page carries caching headers and a compressed copy"
subtitle: "An anonymous page is public with max-age 0 and revalidation, has a strong ETag and Last-Modified, answers 304 cheaply, and is sent gzip from a copy written with the cache; a static is kept a year only at a versioned URL."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-27
raised-by: "the release manager (ruling 290), from the n876 performance survey, plan row 2"
area: performance
status-note: "SHIPPED (PENDING): built on n880. Public Cache-Control, ETag, Last-Modified, 304 from a sidecar, gzip copy, versioned statics immutable, dev server alike. t/unit/processor/259-262, t/tools/779, t/integration/810."
---

# What was asked

Ruling 290: anonymous pages are sent with `max-age=0` and revalidation. The n876 survey (plan row 2) found
that a repeat view of a page cost a whole request, with the whole body, because the engine sent no
validator and compressed nothing. Build it in the engine, for every serving path - CGI, the pool, the
pooled front door and the dev server - and change no nginx configuration (nothing is added to nginx).

# What the headers were before

Captured from main (7be369403) through the dev server, on a throwaway site (tmp/n880-headers-before.out):

| Response | Cache-Control | Validators | Encoding |
|---|---|---|---|
| anonymous page (miss and hit) | `no-cache, must-revalidate` | none | none |
| the same, to a client that sends `Accept-Encoding: gzip` | `no-cache, must-revalidate` | none | none |
| the same, signed in (a manager: the admin bar is in it) | `no-cache, must-revalidate` | none | none |
| a page with a form | `no-store, private` | none | none |
| the dev server's own static (`/assets/lazysite-chrome.css`) | none at all | none | none |
| the engine's static (the ACL-store case) | `no-cache, must-revalidate` | weak ETag, Last-Modified, 304 (SM388, SM1120) | none |

So the n876 survey was right that pages had no validator and no compression, and wrong that the only
header was `no-store`: it is `no-cache, must-revalidate` (and `no-store, private` for what is per
viewer), and the engine's static serve already had a weak ETag, Last-Modified and a 304.

# What is built

1. **A public page.** A page the shared cache holds, sent as it is cached to a request that carries no
   identity, is `Cache-Control: public, max-age=0, must-revalidate` (a page with a `ttl:` keeps
   `public, max-age=<ttl>`), with a strong `ETag` (the first 128 bits of the sha256 of the bytes sent)
   and `Last-Modified`, and `Vary: Cookie, Accept-Encoding`. A request with `If-None-Match` (primary, weak
   comparison, `*` too) or else `If-Modified-Since` that names this version is answered `304 Not Modified`
   with the validators, the cache rule and the security headers (not the CSP, which hashes a body a 304
   does not carry), and no body.
2. **Cheaply.** The validators come from a sidecar the cache writer leaves for each page it writes, in
   `lazysite/cache/enc/<sha256 of the cache path>`: one line (the cache file's inode, mtime and size, the
   sha256 of its bytes, the gzip length) then the gzip copy. A conditional request reads that one line,
   checks it still describes the cache file in front of it, and answers 304 without reading the page
   and without rendering it, when the request has no identity. A sidecar that does not describe the file
   (replaced, hand-edited, torn, absent) is ignored and the page is sent as it was before there was one.
3. **What may not be shared** keeps the header it had (the gate is one place, `_anon_cacheable_request`
   and the `$public` test in `output_page`): anything signed in, anything the ACL governs, `auth:`,
   payment, a draft or a preview, a page with a form token or a gated nav item (SM688), a page rendered
   for this request alone (`nocache:`, a declared query, a form outcome), the maintenance page, a
   request with the engine's session cookies or an `Authorization` header, and every method but GET and
   HEAD. The manager and every API run their own code and never reach the public branch. A page that
   cannot be the same bytes twice (a form token or a nav gate in the cached HTML) is given no sidecar.
4. **Compression.** When the client lists `gzip` with a non-zero q, a cached page is sent from the
   sidecar's gzip copy, with `Content-Encoding: gzip`, `Content-Length` and its own ETag (`"<digest>-gz"`),
   never for a response that is not shared, and only when the copy is smaller (a page under 256
   bytes has none). It is written once with the cache entry (`IO::Compress::Gzip`, core, loaded only on
   the write; minimal header so the bytes are the same every time). The sidecar is in the engine's
   cache directory, not beside the page: a `.gz` in the docroot is a file a front end serves by name.
5. **Statics.** An engine-served static is `public, max-age=31536000, immutable` only where its URL is
   versioned and the engine can check the token: `/lazysite-assets/<layout>[/<theme>]/...?v=<the mirror's
   `.fingerprint`>` or `?v=<the file's own 12-hex content hash>`, and the engine's own
   `/assets/lazysite-chrome.css`, `-chrome.js`, `-data.js`, `-account.js`, `-app.js` with `?v=<the
   installed version>`. Anything else - no token, another token, any other path - keeps
   `no-cache, must-revalidate` (max-age 0) with its ETag, as before; an ACL-governed or address-limited
   file stays `no-store`; `asset_max_age` still dials the unversioned ones. The dev server's own static
   serve (it hands files over before the engine sees them) now sends a weak ETag and Last-Modified,
   answers 304 and follows the same rules (t/tools/779 holds its copy of the rule to the engine's).

# Which assets are versioned today

- `/assets/lazysite-chrome.css`, `/assets/lazysite-chrome.js` (every layout links `?v=[% lazysite_version %]`),
  `/assets/lazysite-app.js`, `/assets/lazysite-data.js` and `/assets/lazysite-account.js` (each injected
  with `?v=<version>`): versioned by the engine version.
- `/lazysite-assets/<layout>/<theme>/theme-tokens.css`: linked `?v=<content hash>` by the engine: versioned.
- `/lazysite-assets/<layout>/<theme>/main.css` and the theme's other files: versioned for a layout that
  links `?v=[% theme_version %]` (SM830, the mirror's fingerprint). A layout that links the file bare
  is not, and revalidates.
- The manager's own assets (`/manager/assets/...?v=`) are served by the manager's gate, not by this
  path, and are unchanged.
- A site's own files under `/assets/` and everywhere else are never versioned by the engine.

# Front ends: do they compress twice?

No template in the tree turns compression on (`installers/nginx`, `apache`, `hestia`, `docker`), and
nothing is added to any. nginx's gzip filter and Apache's `mod_deflate` both leave a response that
already carries a `Content-Encoding` alone; t/integration/810 drives nginx with `gzip on` in front of
the dev server and finds exactly one layer. Apache is not installed on the build host and was not run.
A front end that serves statics itself (the stock nginx fast path on a site with no ACL store) never
asks the engine, so the engine's immutable rule does not apply to what it serves.

# Register

docs/SECURITY.md, 2026-11-27, SM1498: drafted, awaiting the release manager's confirmation. It names what
can be shared and what cannot, and the test for each.

# Not done

- Statics are not compressed (the ask was a cached page).
- `max-age` for a page is 0 with revalidation, as ruled; there is no per-site default to raise it (a
  page's own `ttl:` still does).
- The sidecar directory is swept with the host caches (`clear_host_cache`); a sidecar whose page was
  removed by hand stays as an inert file until the next sweep.
