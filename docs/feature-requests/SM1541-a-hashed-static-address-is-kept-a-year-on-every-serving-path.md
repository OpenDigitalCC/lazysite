---
id: SM1541
title: "SM1541: a ?v=<hash> static address is kept a year on every serving path"
subtitle: "A site on a pool measured no-cache, must-revalidate on /<app>/assets/<file>?v=<hash>. The rule is built (SM1533); the trace says which engine, which path, and which paths a web server answers."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-02
raised-by: "the OOM agent's report (inbox, 2026-12-02), from a site on a pool at v0.17.9-25"
area: performance
status-note: "SHIPPED (0.17.12): BUILT on claude/n963-sm1541-hashed-asset-cache (for the release after 0.17.11, pending). The rule was already in 0.17.10 (SM1533); this filing is the trace of every path, a test through real nginx, Apache and a pool worker, and the hash kept by the file's full identity. t/integration/845, t/unit/lib/330."
---

# What was seen

The BOOM Lab's installer stamps every app asset address with the first 12 hex characters of the
file's SHA-256: `/<app>/assets/<file>?v=<hash>`. The dev server answers one with `Cache-Control:
public, max-age=31536000, immutable`. A site on a pool, on engine `v0.17.9-25-g17314cadd`, got
`no-cache, must-revalidate` for the same addresses, about 2 s a page on a busy host, and copied
files under `/lazysite-assets/<layout>/` to get the long cache.

The report's reading was that `hash_matches` has one user, the dev server. On `main` that is not
so: the processor asks it for every static it answers (SM1533, shipped in 0.17.10).

# The trace

Question asked of every path: what answers `GET /<app>/assets/<file>?v=<hash>` for a file that
exists under the docroot, and what `Cache-Control` does it send? Each row is observed through the
shipped vhost text, rendered and run, in `t/integration/845` (a real nginx and a real Apache in
front of a real pool worker running the front door), not read from the code alone.

```datatable
columns: Path | Who answers | Cache-Control, matching ?v= | Evidence
---
Engine before 0.17.10 (the report's v0.17.9-25) | the processor | no-cache, must-revalidate | git: SM1533 (233a23dd) is in v0.17.10 and v0.17.11 and is not an ancestor of 17314cadd
Pool worker, front door (one-rule vhosts, the container's nginx) | the processor, as a page | public, max-age=31536000, immutable | t/integration/845, pool worker
nginx vhost-one-rule-pool.conf.example (the container's block is made from it) | the pool, every request | immutable | t/integration/845, real nginx
nginx vhost-fcgi.conf.example, site with lazysite/auth/acls.json | the pool (SM223 error_page 418 to @lazysite) | immutable | t/integration/845, real nginx
nginx vhost-fcgi.conf.example and vhost-cgi.conf.example, site with NO acls.json | nginx, try_files | none from the engine: nginx's own validators | t/integration/845, real nginx
Apache installers/hestia/lazysite-fcgi.tpl, site with acls.json | the pool, through the rewrite | immutable | t/integration/845, real Apache
Apache lazysite-fcgi.tpl, site with NO acls.json | Apache, directly | none from the engine: Apache's own validators | t/integration/845, real Apache
Apache lazysite-app.tpl and lazysite-cgi.tpl, site with acls.json | the auth wrapper, which runs the processor | immutable (same code as the pool) | t/unit/processor/265 runs the processor itself; SM223 rule read in the template
Hestia lazysite-proxy.tpl, site with acls.json | nginx hands the request to Apache, then as above | immutable | t/integration/42 holds the hand-over; SM223 rule read
Hestia lazysite-proxy.tpl, site with NO acls.json | nginx, which sends expires max (ten years) for its extension list | ten-year, for every address | the template (expires max)
dev server | tools/lazysite-server.pl _dev_static_versioned | immutable | t/tools/779
```

## What the trace found

Which engine answered.
: The site's engine predates SM1533. On `v0.17.10` and later the processor answers a matching
  `?v=` with the immutable header on every path that reaches it. Upgrading the site is the whole
  remedy for the processor paths.

Why the processor answered at all.
: `install.pl` lays `lazysite/auth/acls.json` on every site it installs (0660, empty until
  something is protected). Every vhost's SM223 rule sends a static file to the engine when that
  file exists, so on an installed site the engine answers every static, a stylesheet with a
  `?v=` included. That is why a pooled site measured the engine's header and not the web
  server's.

A site with no acls.json.
: Only a site nobody installed lacks the store. The web server answers its files itself. The
  processor does not serve a docroot static for such a site (it serves one only for a content
  root or when the store exists, `lazysite-processor.pl`, the SM223 gate), so on the one-rule
  vhosts such a request is a 404. That is unchanged by this filing and named in its gaps.

# The decision for a path a web server answers

A web server cannot compare `?v=` with the file's SHA-256. nginx's `try_files` and Apache's
direct file serving send their own validators and, unless the operator has set a lifetime, no
`Cache-Control` at all. Two ways to give them the rule were weighed:

Route `?v=` statics through the engine in the generated vhost.
: Refused. Every page links several such files, so the common path would pay a pool request for
  each file the first time a browser asks, where the web server answers from the page cache,
  with `sendfile`. That is the cost SM1519 removed. It would also be a second place that decides
  what a protected file is.

Document the path.
: Chosen. The path is one with no `acls.json`: nothing is installed and nothing can be
  protected, so there is no access-control reason for the engine to answer, and the web server's
  own caching applies. An operator who wants a year there sets it in the web server for their
  static location (nginx `expires 1y;`, Apache `ExpiresDefault "access plus 1 year"` with
  mod_expires); lazysite adds nothing to nginx or Apache for its own pages to work, and no
  shipped vhost changes. On an installed site the long header comes from the engine and needs
  no rule.

# Access control

A file the access rules protect, or an address limit governs, never gets `public` whatever its
`?v=` is. `_static_cache_control` (processor/pipeline.pm) refuses first (`no-store, private` for
an address limit, `no-store` for an ACL-governed file) and only then asks whether the address is
versioned. `t/integration/845` asks a protected file with a matching `?v=` and without one, on
the pool, behind nginx and behind Apache: not served to a visitor with no identity, and no
`public`, `immutable` or `max-age=31536000` in the answer.

# What was built

R1, the hash is kept by the file's whole identity (lib/Lazysite/StaticVersion.pm).
: SM1533 kept it by (size, mtime in whole seconds, inode). A second write of the same size
  inside one second left that key unchanged, so the old hash was taken for the new bytes and an
  address that no longer named the file was kept a year. It is now kept as the pooled worker
  keeps its parsed conf (SM1512 R3, `_conf_snapshot`): device, inode, size, mtime and ctime at the
  clock's own resolution; a file stamped in the last quarter second (two where there is no
  Time::HiRes) is not kept, in memory or in `lazysite/cache/static-hash.json`, so its stamp cannot
  yet tell two writes apart. An entry in the old four-element format is recomputed. t/unit/lib/330.

R2, the trace as a test (t/integration/845).
: A matching `?v=` is immutable; a stale one and none keep `no-cache, must-revalidate`; a
  protected file is never public; a changed file's old address is revalidated and its new one is
  kept; each on the pool, behind nginx (vhost-one-rule-pool, vhost-fcgi) and behind Apache
  (lazysite-fcgi.tpl); and, on a site with no acls.json, nginx's and Apache's own answer carries
  no engine header and no `immutable`. Against a processor whose `_static_hash_matches` returns 0
  four of the nine subtests fail.

R3, the documents.
: The layouts guide's Cache section says which paths the engine answers and that no copy under
  `/lazysite-assets/` is needed for a long cache; `docs/architecture/performance.md` says what
  the hash is kept by.

# Not built

- No shipped vhost changed, so no generated-text test is added.
- A site with no `acls.json` on a one-rule vhost answers 404 for a docroot static (see the trace).
  Installed sites always have the store; the case is a hand-made site and is not changed here.

Filed by the lazysite developer agent.
