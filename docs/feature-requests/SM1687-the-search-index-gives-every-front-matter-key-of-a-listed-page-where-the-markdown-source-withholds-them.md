---
id: SM1687
title: "SM1687: the search index gives every front-matter key of a listed page, where the Markdown source withholds them"
subtitle: "On the edge test site /search-index gave a listed page's payment_address and a key the tester named secretkey. The page's .md source gives five keys and no others. Any visitor can read the index."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - observed by the testing agent on the edge test site, 29 December 2026 (0.17.23). Read at this commit: the scan behind the index passes on every scalar or list key but the reserved ones and tt_*/_*, and does not apply the private list that registries use; the source gives only title, subtitle, description, date, author. Whether that is meant is the owner's."
raised: 2026-12-29
raised-by: "the lazysite testing agent, from the edge test site, 29 December 2026"
area: registries
---

# What was seen

In the results note of the edge test of 0.17.23 (29 December 2026), under observations: "`/search-index` gives every front-matter key of a listed page (`payment_address`, and a key I named `secretkey`), where the `.md` source withholds them." In the same pass (item 8) the `.md` source of a public fixture returned `title`, `subtitle`, `date` and `author`, and withheld the keys `dateline`, `authority` and `secretkey`. In item 6 the index listed a page marked `payment: required` with its title, subtitle, date and tags and `"excerpt": ""`.

# What the code at this commit shows

Read at `31ce57498`.

## What the index is

`starter/search-index.md` is a page with `api: true`, `search: false`, `ttl: 3600` and the variable `all_pages: scan:/**/*.md filter=searchable:true sort=date desc`; its body is `[% all_pages.json %]` (`starter/search-index.md:5-12`). It sets no `auth:`. It is the JSON of every object the scan produces for a page that is searchable. The page is a starter file (`dist/config/classification.json:386`), so a site that has changed its copy may differ.

## What the scan gives per page

`resolve_scan` (`lazysite-processor/registries.pm:787`), building each page's object (`:973-1000`):

- `url`, `title`, `subtitle`, `meta_desc`, `meta_title` (each defaulting to the subtitle or title), `date`, `tags`, `excerpt`, `searchable` and `path`;
- and, spread first, `%custom` from `_front_matter_custom( $meta, \%reserved )` (`:973`). `_front_matter_custom` (`registries.pm:104-115`) takes every front-matter key that is not in the reserved list, is not named `tt_*` or `_*`, and whose value is a scalar or a list; a value that is a mapping is left out.
- The reserved list (`_front_matter_reserved`, `:79-83`) is `url title subtitle date tags excerpt searchable path layout theme auth register search meta_title meta_desc`.
- The call at `:973` passes no third argument. `_front_matter_custom` skips the engine-private keys only when it is given the private list (`:94-97`: `auth_groups payment form query_params sections tt_page_var api raw content_type ttl redirect`). `scan_pages`, which feeds the sitemap, the feeds and `llms.txt`, passes it (`registries.pm:1681` and `:1787`), and so does the page renderer (`lazysite-processor/render.pm:275`). The scan behind `/search-index` does not. The comment above the private list says the scan object "is rendered for a reader the scan's gate has already admitted, is unchanged" (`registries.pm:86-92`).
- The `excerpt` is the first 500 characters of the body, with style, script and comment blocks removed, and is empty for a page marked `payment: required` (`:934-950`, SM1672).
- A page is left out when `_scan_hidden` hides it from the requester (`:865`).

## What the Markdown source gives

`_source_alternate` (`lazysite-processor/pipeline.pm:584`) builds the front matter from a fixed list, `title subtitle description date author` (`pipeline.pm:563`; SM825's three, and `date` and `author` added by SM1665). Its comment says the list is "built, not filtered" so the next key someone adds is withheld, and names what it withholds: "`auth` ... `auth_groups`, `query_params`, `tt_page_var`, `payment_address`, `form`, `api`" (`pipeline.pm:549-551`). It is served only after the page's own gates (`lazysite-processor.pl:1872`).

## The difference, exactly

The index gives, and the source withholds:

- every other front-matter key whose value is a scalar or a list, other than the reserved and `tt_*`/`_*` ones. That is `payment`, `payment_address`, `payment_amount`, `payment_currency`, `auth_groups`, `form`, `query_params`, `api`, `content_type`, `ttl`, `redirect` and `raw` when a page has them as a scalar or a list, and any key an author chose (`secretkey`, `dateline`, `authority` in the test);
- `meta_title` and `meta_desc` when the author wrote them (the source has neither), `tags`, `searchable` and `path`.

Keys that both withhold: `auth`, `layout`, `theme`, `register`, `search`, anything named `tt_*` or `_*`, and any key whose value is a mapping (`sections`, a `tt_page_var` block).

Keys both give: `title`, `subtitle`, `date`, and `author` and `description` (in the index as custom keys).

Of the source's withheld list, the index also withholds `auth` and, because they are mappings, `tt_page_var` and `sections`. It gives `auth_groups`, `payment_address`, `form`, `query_params` and `api`.

## Who can read the index

Anyone who requests `/search-index`: the page has no `auth:` and no payment key,. What a reader sees is the pages the scan does not hide from that reader (`_scan_hidden`, `registries.pm:865`) and that are searchable (`search: true`, or the site's `search_default` when the page says nothing, `registries.pm:955-967`). A page gated by `auth:`, a group or an ACL is hidden from a reader without access; a page marked `payment: required` is listed, with its title, subtitle, date and tags (SM1672). So for a page a visitor can already open, the index gives all its non-reserved keys to every visitor, where the visitor's `.md` request gives five.

# What was not read or run

- Whether the keys the index gives hold anything an operator minds: that depends on the site. Values are passed through `_scan_scalar` (quotes and template markers stripped) and no more.
- Whether a site's copy of `search-index.md` still has the starter's template.
- Whether `_scan_hidden` hides pages for a reader who is signed in as a member differently on `/search-index`: the page's answer for a signed-in reader was not traced.

# The smallest fix seen

Either of two small changes, each with a different reach:

1. Pass the private list at `registries.pm:973`, as the sitemap's scan and the renderer do. The index then withholds `auth_groups payment form query_params sections tt_page_var api raw content_type ttl redirect`. It still gives `payment_address`, `payment_amount`, `payment_currency` and any author's key (`secretkey`), because those are not on the private list. This closes some of the difference and not what the testing agent saw.
2. Make `/search-index` list a fixed set of keys. The starter's template can write the fields it means to give (`url title subtitle meta_desc date tags excerpt`, as search results use them), and a new template reaches a seeded site through SM1671's mechanism only where the copy is unchanged. Or the scan gains a mode that builds an object from a fixed list, as the source's emitter does, for the `.json` filter. This makes the index's keys equal to what the source gives; a site's own script that reads another key from the JSON would stop getting it.

# For the owner to rule

- Whether the index is meant to publish an author's own keys. The scan spreads them on purpose, so a card is self-describing (`registries.pm:966-969`), and the engine private list was ruled for the registries (P12, 12 October 2026, "Full front matter + general lists"). Whether the same ruling covers a JSON file that any visitor can fetch, or the scan is to stay whole for templates and the public JSON is to be narrower, was not found in what was read.
- Which of the two fixes, or neither.

# Related

SM825 (the source alternate's fixed list), SM1665, SM1672 (a paid page listed with no excerpt), P12, SM1669, SM1684 (the same pass).
