---
id: SM1665
title: "SM1665: the generated sitemap carries no lastmod, and llms.txt and the source alternate carry no date or author"
subtitle: "Three gaps in what a site publishes for search engines and AI readers, found on a news site of about 1,750 posts. Each has a stopgap on that site and none in the product."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - reported by the lazysite sites agent on 24 December 2026 from a site on 0.17.20. The sitemap has no lastmod; llms.txt has no date or author and prints an internal reference; the .md alternate is reported to return the title alone. The first two are confirmed in the templates on main."
raised: 2026-12-24
raised-by: "the lazysite sites agent, 24 December 2026"
area: registries
---

# What was reported

A site was being made friendly to search and AI readers. The sites agent reports, from the site as it ran on 0.17.20:

1. The generated `sitemap.xml` lists every page with no `<lastmod>`.
2. The generated `llms.txt` lists the posts by title, with no date or author, under the heading "documentation and site pages", and prints an internal reference, "(SM825)", in the public file.
3. A page's source alternate, `/post/NAME.md`, returns `title:` only. Author and date are gone, so a reader that follows `llms.txt` to the source loses both.

Stopgaps on that site: a page at `/sitemap.xml.md` and one at `/llms.txt.md` override the generated files. The third has none.

# What the code on main shows (0e78555d0)

- `starter/lazysite/templates/registries/sitemap.xml.tt` writes `<loc>` and the language alternates for each page, and nothing else. The engine computes `page_modified_iso` for a page when it renders it (`lazysite-processor/pipeline.pm:1170`, `:1347`); whether that value is in the page list a registry template receives was not checked.
- `starter/lazysite/templates/registries/llms.txt.tt` opens with "documentation and site pages" for every site, has "(SM825)" in its text at line 6, and writes for each page its title, its source address and its `meta_desc` when the page has one. It has no date, author or grouping. The order is the order of the page list it is given; what that order is was not checked.
- The source alternate is answered in `lazysite-processor/pipeline.pm` (from line 521). What front matter it returns was not read for this filing.

# What is asked

1. `<lastmod>` in the generated sitemap, from the page's modified date, in the form the sitemap protocol asks for.
2. `llms.txt`: no internal reference in the public text; an opening line that fits a site that is not documentation; for a page with a date, the date; for a page with an author, the author; dated pages newest first.
3. The source alternate carries the front matter a reader needs to cite the page: at least title, date and author, and never a key the page's own access rules or the product treat as private. Which keys are safe to publish is the first thing to settle.

# Not checked

- The site itself: the dev agent does no work on sites. The figures above are the sites agent's.
- Whether a site's own `llms.txt.tt` already overrides the shipped one, which would give a site the second item today without a product change.
- What the page list offers a registry template beyond `url`, `title`, `meta_desc` and `alternates`.

# Also reported

- A data field named `mod` cannot be read as `p.mod` in a template, because `mod` is the template language's modulus operator; `p.item('mod')` works and the refusal was clear. Asked: one sentence on reserved words in the template documentation.

# Related

- SM1357 (JSON-LD, every public page in the sitemap, `llms.txt` on by default), SM825 (the source alternate), SM1631 and SM1639 (the machine face), SM1666, SM1667.
