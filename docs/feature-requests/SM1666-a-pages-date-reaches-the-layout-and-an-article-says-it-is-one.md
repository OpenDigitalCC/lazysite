---
id: SM1666
title: "SM1666: a page's date reaches the layout, and an article says it is one"
subtitle: "A layout cannot write a published time because the page's date does not reach it, and the shipped layouts mark every page as a website with no article metadata."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - reported by the lazysite sites agent on 24 December 2026 from a site on 0.17.20: front-matter date does not reach the layout, layouts set og:type website on every page, and nothing writes JSON-LD for an article. As reported; the dev agent has not yet read how the date key is handled."
raised: 2026-12-24
raised-by: "the lazysite sites agent, 24 December 2026"
area: layouts
---

# What was reported

From a news site of about 1,750 posts on 0.17.20:

1. Front-matter `date` never reaches the layout. The sites agent reports it is a reserved key and that the layout has no `page_date`, so a layout cannot write `article:published_time` or `datePublished`.
2. Layouts set `og:type` to `website` on every page, and nothing writes JSON-LD for an article.

Stopgaps on that site: the blog app writes a second key, `published:` (ISO 8601), which reaches the layout as `page_published`, and existing posts are being given it in bulk; the site's own layout writes `BlogPosting` JSON-LD, `og:type` `article` and the `article:` tags when `page_published` is set.

# What exists

- JSON-LD from public tables and the organisation entry (SM1357, `Lazysite::Data::StructuredData`).
- The engine gives a layout the page's modified date (`page_modified`, `page_modified_iso`).
- How the `date` key is treated, and which layouts write `og:type`, were not read for this filing. The layouts are kept in their own repository.

# What is asked

1. A page's date reaches the layout under a documented name, in a form a layout can put in a `datetime` attribute and in JSON-LD. If `date` is reserved for another use, the filing's first step is to say what that use is.
2. An author key reaches the layout in the same way.
3. A page that has a date and declares itself an article is marked as one: `og:type` `article`, `article:published_time`, `article:modified_time`, and JSON-LD of an article type with `headline`, `datePublished`, `dateModified` and `author`. How a page declares itself (a front-matter key, or the presence of a date) is to be decided.
4. The JSON-LD is written by the engine from the page's own front matter, as it is for tables, so each layout does not build it by hand. The layouts gain only the `og:` lines.

# Point for the owner

Whether the article JSON-LD belongs in core beside the table JSON-LD of SM1357, or in an extension (ruling 370). The dev agent recommends beside SM1357: it is the same generic output from page metadata and names no extension.

Ruled by the owner on 25 December 2026: the article JSON-LD is written by an extension ("An extension"), against the dev agent's recommendation. Core's part is then items 1 and 2 only, the page's date and author reaching the layout; item 4 as written (the engine writes the JSON-LD) is replaced by an extension that writes it from the page's front matter. Which hook the extension uses is to be specified.

# Not checked

- The site, the layouts repository, and the handling of `date` in the front-matter reader.

# Related

- SM1357, SM1665, SM1631.
