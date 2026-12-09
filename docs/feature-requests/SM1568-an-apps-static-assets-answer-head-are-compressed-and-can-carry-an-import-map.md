---
id: SM1568
title: "SM1568: an app's static assets answer HEAD, are compressed, and can carry an import map"
subtitle: "From BOOM Lab's wall-2 build (a 3D view loading about 2.2 MB of three.js ES modules from an app's assets/vendor/): a HEAD for an existing asset answers 404 while GET answers 200, no asset is compressed, and the page's inline import map would need a hash or nonce once the CSP is enforced."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "BOOM Lab (wall-2), inbox 2026-12-03-boomlab-assets-head-gzip-importmap.md; filed on the owner's instruction of 9 December 2026"
area: processor
---

# What happens

- **Content type: fine.** `.js` under `assets/` is served as `text/javascript; charset=utf-8`, which module scripts need.
- **HEAD answers 404.** A `HEAD` for an existing asset answers 404, with the 4 kB HTML page, while `GET` answers 200. Probes that use `curl -I` read a false 404. This was already on lazysite's parked list as "the HEAD 404 on app assets".
- **No compression.** A request with `Accept-Encoding: gzip` for a 1.47 MB `.js` returns 1,474,799 bytes. Gzip or brotli would cut the 3D view's first load from 2.2 MB to roughly a quarter. SM1498 compresses pages, not static assets.
- **An inline import map.**
  - `three` is imported by bare name by `OrbitControls.js`, so the page needs an import map.
  - Browsers accept no external import map, so the page injects an inline `<script type="importmap">` at run time.
  - The site's CSP is report-only today (`script-src 'self' 'sha256-...'`). If it is enforced, the inline map needs a hash or a nonce.

# What is asked

1. **HEAD.** A `HEAD` for any static the processor serves answers as its `GET` would, with the same status and headers and no body. Tests: an app asset, a docroot static and a missing file.
2. **Compression of static assets.**
   - Text types (`.js`, `.css`, `.json`, `.svg`, `.html`) above a size floor are sent compressed when the request accepts it, with `Vary: Accept-Encoding`.
   - An ETag or cache validator stays correct per encoding.
   - Prefer a precompressed copy kept beside the file or in the cache over compressing on every request.
3. **An import map under an enforced CSP.** One of:
   - the layout can carry an app's import map, so its hash is known;
   - or an app's page can be given the request's nonce.

   Ruling 370 applies: the generic hook in core, the rest in the app or an extension.
