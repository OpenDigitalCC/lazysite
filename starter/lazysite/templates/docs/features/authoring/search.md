---
title: Search
subtitle: Make pages searchable and answer a search on the server.
tags:
  - authoring
  - api
---

## Search

A search is answered by the server: `/search-results?q=term` carries its
results in the HTML, so a visitor without JavaScript and a search engine
read them too. Pages opt in or out of search via front matter. A JSON
index of the pages (`api: true` + `scan:`) is also published at
`/search-index`, for anything that wants the list itself.

### Opt in or out

By default all pages are searchable (when `search_default: true` in
`lazysite.conf`). Exclude a page:

    ---
    title: Draft Post
    search: false
    ---

Include a page explicitly (useful when site default is false):

    ---
    title: Published Post
    search: true
    ---

### Site-wide default

Set in `lazysite/lazysite.conf`:

    search_default: true

When not set, defaults to `true` (pages are searchable).

### Search index page

Create `public_html/search-index.md`. The `/**/*.md` pattern
recursively scans all subdirectories:

    ---
    title: Search Index
    api: true
    content_type: application/json; charset=utf-8
    search: false
    ttl: 3600
    tt_page_var:
      all_pages: scan:/**/*.md filter=searchable:true sort=date desc
    ---
    [% USE JSON.Escape %]
    [% all_pages.json %]

Requires `libtemplate-plugin-json-escape-perl` (Debian/Ubuntu).

### Search results page

Create `public_html/search-results.md` with `query_params: [q]` and a
scan that carries `match=q`:

    ---
    title: Search Results
    search: false
    query_params:
      - q
    tt_page_var:
      results: scan:/**/*.md filter=searchable:true match=q
    ---
    [% FOREACH r IN results %]
    <h2><a href="[% r.url | url_safe %]">[% r.title | html %]</a></h2>
    <p>[% r.snippet | html %]</p>
    [% END %]

The starter site includes the complete page: weighted scoring, a
snippet around the first match, tags, and a short script that marks the
search words in the results (the results do not need it). The search
box in the site bar or view template submits to
`/search-results?q=term`. See
[Filtered scan](/docs/features/authoring/filtered-scan) for `match=`.

### Limits and the page cache

A query is limited to 200 characters and 8 words; past either, the page
says the search was not run (`results_refused`). It reads at most
`scan_limit` pages (200 by default) and returns the best 20. Each query
is rendered fresh and is never written to the page cache, so no number of
different queries can fill it; the page without a query is cached as
before. A search costs about the same as a `scan:` of the same pages
(about 0.2 seconds for 200 pages on the build host), so a busy site
should keep `scan_limit` as low as its content allows.

### Browser caching

The `ttl: 3600` on the search index controls both server-side cache
lifetime and the browser `Cache-Control: public, max-age=3600`
header. The browser caches the JSON for up to one hour.

### Notes

- Each page's first 500 characters of raw body are what is searched and
  where the snippet comes from; Markdown syntax is stripped first
- Title matches score highest (10), subtitle (5), tags (4), headings
  (3), body (1)
- The search index and search results pages should set `search: false`
  to exclude themselves from the index
- See [Filtered scan](/docs/features/authoring/filtered-scan) for
  advanced index filtering
