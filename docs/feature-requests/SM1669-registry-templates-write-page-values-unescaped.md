---
id: SM1669
title: "SM1669: the shipped registry templates write a page's values unescaped"
subtitle: "A page's title and description go into llms.txt as written, and a page's address goes into the sitemap as written, so a `]` can close a link and an `&` gives XML that does not parse."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - read from the code on 26 December 2026 during the review of SM1665. Both behaviours are older than SM1665 and were left unchanged there. Neither was reproduced by a run."
raised: 2026-12-26
raised-by: "the lazysite dev agent, from the review of SM1665, 26 December 2026"
area: registries
---

# Where this comes from

SM1665 added a date and an author to each `llms.txt` entry and a `<lastmod>` to each sitemap entry. The author is cleaned before it is written (`_front_matter_byline`) and the date is written through the `html` filter. The review of that change saw that the values the two templates already wrote have no such treatment. SM1665 recorded this under "Seen and left"; this filing is the work item.

Each needs someone who can already write a page of the site, or name a page file. None gives a visitor that.

# The points

1. **`llms.txt` writes `page.title` and `page.meta_desc` as they stand.** `starter/lazysite/templates/registries/llms.txt.tt` builds each entry as `- [title](address): description`. `scan_pages` in `lazysite-processor/registries.pm` passes `title` and `meta_desc` from the page's front matter with no cleaning. A title holding `](` closes the link early and supplies its own address; a `]` or `[` alone gives an entry a reader of the file may parse wrongly.
2. **The sitemap writes `page.url` into `<loc>` as it stands.** `starter/lazysite/templates/registries/sitemap.xml.tt` has `<loc>[% site_url %][% page.url %]</loc>` with no filter. A page file whose name holds `&` or `<` gives a sitemap that is not well-formed XML, and a crawler may then drop the whole file.
3. **The same template writes `l.url` and `l.lang` into the alternate link's attributes as they stand** (`href="[% l.url %]"`).

# What is asked

- 1: write the title and the description through the cleaning the author already gets (format and control characters removed, `[` and `]` removed, a length limit), or an equivalent done in `scan_pages` so that a site's own template gains it too.
- 2 and 3: write the address through the `html` filter, as `<lastmod>` is.
- A test for each, seen red.
- A site's own registry templates are kept on upgrade, so a fix made in the shipped template alone does not reach them. Say so in the changelog entry, or make the fix in the values `scan_pages` passes.

# Not checked

- Neither point was reproduced by a run.
- Whether the front-matter reader can deliver a line break inside a title or a description. If it can, a page could add a whole line to `llms.txt`.
- Whether a page address can hold `&`, `<` or `"` after the checks the engine makes on a requested path; a page file can be named so on disk.
- The other shipped registry templates (the feeds), which may write the same values.

# Related

- SM1665, SM825, SM299.
