---
id: SM1598
title: "SM1598: a page whose tt_page_var holds only plain values is rendered again on every request"
subtitle: "The front matter's tt_page_var block marks a page as having sources; a render that read none writes no dependency record; and the cache-hit path takes a missing record as unproven. So such a page is never served from cache."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-19
raised-by: "the lazysite sites agent, from a client site on 0.17.10; the code path read again on main 2e2be335c"
area: processor
status-note: "SHIPPED (next release) - a render that asked no source or include now writes an empty dependency record, read as \"no sources\"; so a plain tt_page_var page is served from cache. A source asked and not found, url:, or a ${VAR} still writes none and re-renders. Test: integration/861."
---

# What happens

A page with a `tt_page_var:` block whose values are all plain strings (no `json:`, `scan:`, `url:` or `db:` source) is rendered on every request. Two requests seconds apart get the same ETag, but `Last-Modified` is each request's own time, and the cached `.html` beside the page is never served. On the client site, warm, from ai-dev, a page without `ttl:` took 764-814 ms against 674-710 ms for the same kind of page with `ttl: 300`.

# Why, by reading main (2e2be335c)

- `lazysite-processor/auth.pm:149` sets `tt_deps` when the front matter has a `tt_page_var:` line, whatever the block holds.
- `write_deps` (`lazysite-processor/sources.pm:347`) writes no record when the render read nothing, and unlinks an old one (`:352-355`).
- `try_serve_cache` asks `deps_fresh` (`sources.pm:383`) because `tt_deps` is set, and `deps_fresh` returns 0 when the record cannot be opened (`:386`).

So "the render read nothing" and "the record is missing" are the same state on disk, and the first is treated as unproven for good. `ttl:` avoids it because the ttl branch does not read the record; that is the workaround the site now uses.

# What is asked

1. **A render that read nothing says so.** `write_deps` writes a record that means "read nothing" (an empty file, or a marker line) instead of writing nothing, when the page declared `tt_page_var:` and its render resolved no source. `deps_fresh` returns 1 for it. A missing or unreadable record stays unproven, as now.
2. **The other two cases keep working.** SM888 A2: an `::: include` in the body is covered by "a record already exists"; check that an include still lands in the record and still invalidates the page. A `url:` source still writes `!` and is never served from cache. A page that stops declaring sources still has its record removed.
3. **Tests:** a page with plain `tt_page_var:` values is served from cache on the second request (same `Last-Modified`); editing the page re-renders it; a page whose block gains a `json:` source records it and is invalidated when the file changes; the include and `url:` cases unchanged.

# Not asked

- No change to `ttl:` or to the per-viewer and gated pages' cache treatment.

# Order

A fix (a page that should be cached is not), so it may land during the feature freeze. Serving and cache code: its run takes all of `t/integration` and `t/unit/processor`.
