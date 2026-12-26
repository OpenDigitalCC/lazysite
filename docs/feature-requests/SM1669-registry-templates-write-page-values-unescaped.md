---
id: SM1669
title: "SM1669: the shipped registry templates write a page's values unescaped"
subtitle: "A page's title and description go into llms.txt as written, and a page's address goes into the sitemap as written, so a `]` can close a link and an `&` gives XML that does not parse."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - read from the code on 26 December 2026 during the review of SM1665. Built 26 December: llms.txt writes a cleaned title and description (title_line, desc_line); the sitemap writes its addresses through the html filter. Open: the two feed templates write title, subtitle and address unescaped into XML."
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

# Built on 26 December 2026

Points 1, 2 and 3 are built. The feeds, found under "Not checked", are not changed, and the address in llms.txt is not (below). `status` stays `candidate`.

What was built:

- `scan_pages` (`lazysite-processor/registries.pm`) puts two more fields on each page: `title_line` (the title on one line: format characters, `[` `]`, `<` `>`, backslashes and backticks removed, control, line-break and space characters one space, cut at 200 and trimmed again after the cut) and `desc_line` (the description a registry publishes, `meta_desc` else `subtitle`, with format characters, backslashes and backticks removed, control, line-break and space characters one space, cut at 500; brackets kept, since the description is outside the link). A description can therefore still hold a Markdown link of the author's own; that is accepted. One helper, `_one_line`, does the cleaning for the author as well, so `author_line` loses the same characters as `title_line`. The backslash goes because it escapes the next character (a title ending in one turned `]` into text), the backtick because it opens a code span over the link, and `<` `>` because `<http://...>` is an autolink. They come from the front matter already parsed; no page is read again. `title` and `meta_desc` are unchanged, so a site's own template reads what it read. A front-matter key named `title_line` or `desc_line` is replaced, as `author_line` is.
- `llms.txt.tt` writes `title_line` and `desc_line`. A page whose cleaned title is empty still gives `- [](address)`, as an empty title did before.
- `sitemap.xml.tt` writes `site_url` and `page.url` in `<loc>`, and `l.lang` and `l.url` in the alternate link, through `| html` (the `href` also ends in `| url_safe`, as lint 213 requires of a whole link target).
- Test: `t/unit/processor/1670-registry-templates-write-a-pages-values-cleaned-and-escaped.t`. No test in this tree uses an XML parser, so well-formedness is checked from the escaped text: every `&` begins an entity and no `<loc>` holds `<`, `>` or `"`.

Answers to "Not checked":

- The reader delivers a carriage return, vertical tab, form feed, NEL (U+0085), the Unicode line and paragraph separators and a tab inside a title, subtitle, meta_title or meta_desc (a double-quoted value, run through the real processor). It does not deliver `\n`, as it splits the front matter on it, and it does no escape processing, so `\n` typed in a value stays two characters. A viewer that treats the other breaks as a line end could therefore see a second entry.
- A page file named with `&`, `<`, `>` or `"` (or with `%` or a space) is listed; its `url` holds the characters as the file has them, with no percent-encoding anywhere before the template. So `<loc>` was not well-formed XML for those names.
- The other shipped registry templates: `feed.rss.tt` and `feed.atom.tt` write `page.title`, `page.subtitle` and `[% site_url %][% page.url %]` (`<link>`, `<guid>`, `<id>`, `href`) with no filter, and `site_url` in the channel's `<link>`, `<id>` and `href`. A `<` or `&` in a title or a file name gives a feed that does not parse. Not changed here.

Seen and left:

- `llms.txt.tt` writes `[% site_url %][% src %]` into the link's parentheses unescaped: a page file named with a space or `)` still gives an entry whose link is cut short. The address is a file name, not front matter.
- A site's own registry template is kept on upgrade, so it gains `title_line` and `desc_line` but must use them itself.
