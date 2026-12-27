---
id: SM1665
title: "SM1665: the generated sitemap carries no lastmod, and llms.txt and the source alternate carry no date or author"
subtitle: "Three gaps in what a site publishes for search engines and AI readers, found on a news site of about 1,750 posts. Each has a stopgap on that site and none in the product."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (0.17.22): CANDIDATE - reported by the lazysite sites agent on 24 December 2026 from a site on 0.17.20. Built 26 December: the sitemap carries lastmod (the file's modified date); llms.txt shows date and author, dated pages newest first, and no internal reference. Built 27 December: the .md alternate returns date and author too."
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

# Built on 26 December 2026

Items 1 and 2 and the sentence under "Also reported" are built. Item 3 is not, and is the open question below. `status` stays `candidate`.

What was built:

- `scan_pages` (`lazysite-processor/registries.pm`) puts three fields on each page it lists: `modified_iso` (the file's modified date as `YYYY-MM-DD`, local time, the value and the clock of the page's own `page_modified_iso`), `date_iso` (the page's own `date:` when it begins `YYYY-MM-DD` with month 01-12 and day 01-31, else empty) and `author_line` (its `author:` on one line). They are named apart from any plain word so that a page's own `modified:`, `dated:` or `byline:` key still reaches a registry template unchanged; a front-matter key of one of these three names is replaced. No page is added to any list.
- `sitemap.xml.tt` writes `<lastmod>` from `modified_iso`. The date is the modified date alone, so the sitemap and the page agree; a front-matter `date:` does not change it.
- `llms.txt.tt` no longer names SM825, no longer calls every site documentation, and shows date and author after the title. `_llms_order` lists the pages with a `date_iso` first, newest first, then the rest in their order: one sort of the dated pages, in the engine as the feeds' order is, since a registry template has no sort.
- A `date:` that does not begin with a real-looking `YYYY-MM-DD` (month 01-12, day 01-31) is undated. `author:` has format characters (zero-width, bidi-override) and the square brackets removed, and line breaks, other control characters, the Unicode line and paragraph separators and any space character (a no-break space too) turned to an ordinary space, and is cut at 200 characters, so a value cannot start a second entry, be a live Markdown link or reorder the line.
- One sentence in `ai-briefing-authoring.md` on `p.item('mod')`, and a paragraph on the three fields there and in `docs/FEATURES.md`.
- Test: `t/unit/processor/1669-the-sitemap-carries-lastmod-and-llms-txt-dates-and-authors.t`.

Answers to "Not checked":

- The page list a registry template receives is `scan_pages`: it reads each `.md` once, parses its front matter once, and already carried `url`, `title`, `subtitle`, `date` (the front matter's, else the mtime), `tags`, `meta_desc`, `meta_title`, every custom front-matter key (so `author` was already there, as it was written) and `register`. Its order is the sorted file names, walking the directories as they come. The new fields cost one `stat` per page and no second read.
- A site's own `llms.txt.tt` or `sitemap.xml.tt` does override the shipped one: the engine renders the copy in the site's `lazysite/templates/registries/`, which the installer seeds once and an upgrade does not replace. A site with its own copy keeps it and sees none of this; a site with the shipped copy from an earlier release also keeps that copy, and gains the fields, not the new text.
- `<loc>` in the shipped sitemap is not XML-escaped (no filter is used for it). The new `<lastmod>` goes through `| html`; `<loc>` is left as it was and is not part of this filing.

Seen and left (before this change, and not changed here):

- `title` and `meta_desc` are written to llms.txt unsanitised: a line break or `]` in either can forge an entry or close the link.
- `<loc>` in the sitemap is unescaped, so a page file named with `&` gives malformed XML.
- An `author_line` of `0` is not shown, because the template tests it as a true value.

Open: item 3. `_source_alternate` (`lazysite-processor/pipeline.pm`) builds its front matter from an allowlist, `@SOURCE_ALTERNATE_KEYS` (`title subtitle description`, line 558), read from single-line scalars. So it returns title and subtitle where the page has them (`description` is a key the engine does not read, so a page has none), and date and author are withheld by construction. The keys a page may hold that must never be published: `auth`, `auth_groups`, `payment` and `payment_*`, `form`, `query_params`, `tt_page_var` (it can carry `${ENV}` and `url:` sources), `sections`, `api`, `raw`, `content_type`, `ttl`, `redirect`, `register`, anything named `tt_*` or `_*`, and any custom key, whose meaning the engine does not know. Adding `date` and `author` to the allowlist is the change; it needs an owner's ruling on the allowlist, since SM825's ruling of 29 September 2026 fixed it at three.

# Ruled on 27 December 2026

Ruled by the owner on item 3: `date` and `author` join the source alternate's allowlist, so it returns title, subtitle, date and author; every other key stays withheld ("Add date and author"). This changes SM825's ruling of 29 September 2026, which fixed the allowlist at three keys.

# Built on 27 December 2026: item 3

- `@SOURCE_ALTERNATE_KEYS` (`lazysite-processor/pipeline.pm`) is `title subtitle description date author`. `description` stays, as SM825 had it; the two new keys go last, so what the alternate wrote before is unchanged up to them.
- Each is read as the others are: a one-line value, its own quoting undone once, a template directive removed, written double-quoted with `"` and `\` escaped. A value written as a block (a list under `author:`) is left out.
- A key that only begins with `date` or `author` (`author_email`, `date_internal`) is withheld, as every other key is.
- Test: `t/unit/processor/1673-the-markdown-alternate-returns-date-and-author.t`, seen failing on the old list.

- From the review of this build: a key whose own line holds only a block marker (`author: |`, `date: >-`) is left out, for all five keys. It travelled as `"|"`; that was so for `title` since SM825.

Not shown: the date is written as the page has it, so a `date:` that is not a date travels as written.

Seen and left: a comment after a value on the key's line (`author: Ada # note`) travels as part of the value, as it does for `title`. An author's own backslash escapes inside a quoted value are written escaped again, not decoded.
