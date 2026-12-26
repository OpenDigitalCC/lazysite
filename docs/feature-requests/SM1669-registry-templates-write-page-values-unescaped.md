---
id: SM1669
title: "SM1669: the shipped registry templates write a page's values unescaped"
subtitle: "A page's title and description go into llms.txt as written, and a page's address goes into the sitemap as written, so a `]` can close a link and an `&` gives XML that does not parse."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - llms.txt writes a cleaned title and description (title_line, desc_line); the sitemap and both feeds write every page value and address through the html filter; the feeds' titles, subtitles and dates also lose the control characters XML forbids (title_xml, subtitle_xml); an llms.txt link is written percent-encoded (src_link). Tests: t/unit/processor/1670, 1671 and 1672."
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

# Built on 26 December 2026: the feeds

The feeds, the last item under "Not checked", are built. Every point of the filing is now built, so `status` is `shipped`. What remains is the address in an llms.txt link ("Seen and left"), which is not a point of the filing.

What each feed wrote, and what it writes now (every value is escaped with `| html`; neither template has a CDATA section, so `]]>` in a value becomes `]]&gt;` and cannot close one):

- `site_name` (channel title, RSS description): was unfiltered, now `html`.
- `site_url` (channel link, the self link's href, Atom `<id>`, both `href`s, each item's link and guid or id): was unfiltered, now `html`; the Atom whole-target `href="[% site_url | html | url_safe %]"`, as lint 213 requires.
- `page.url` (item link, guid, id, href): was unfiltered, now `html`.
- `page.title` and `page.subtitle`: were unfiltered; the feeds now write `page.title_xml` and `page.subtitle_xml` through `html`.
- `page.date` and `feed_updated` (pubDate, updated, lastBuildDate): the formatted date is plain ASCII; a date the engine cannot format is passed through as written, so it is now written through `html` and, in the feed only, loses the forbidden control characters. The dates, the order and the pages listed are unchanged.
- Tags and author are not written by either feed.

The decision on control characters: `title_line` and `desc_line` are not used. They drop brackets, backslashes and backticks from a title (and flatten line breaks), which a feed does not need, and `desc_line` takes `meta_desc` before `subtitle` while the feeds write the subtitle. `scan_pages` gains `title_xml` and `subtitle_xml` beside them (`_xml_text`, from the front matter already parsed: it removes exactly U+0000-U+0008, U+000B, U+000C, U+000E-U+001F, the surrogates U+D800-U+DFFF, U+FFFE, U+FFFF and every code point above U+10FFFF, and nothing else; the surrogates matter because the page reader's lax `:utf8` layer turns the bytes ED A0 80 into U+D800, and the class is a regex range that raises no `surrogate` or `non_unicode` warning). The feed date a page gives that the engine cannot format goes through the same helper. `title`, `subtitle`, `meta_desc`, `title_line` and `desc_line` are unchanged, so a site's own feed template still reads the raw title. A site with its own feed template, or one seeded from an earlier release, keeps it and must apply the filters (and may use the two new fields) itself.

Test: `t/unit/processor/1671-the-feeds-write-a-pages-values-escaped.t`, for both feeds, seen red before the change.

`site_name` and `site_url` come from the operator's `lazysite.conf`, not from a page: the feeds write them escaped (`html`) and not cleaned of forbidden control characters.

Seen and left: a page file whose own name holds a control character gives an address that is not text XML allows; the address is the file's name and the page is not reachable by it.

# Built on 26 December 2026: the address in an llms.txt link

The first item under "Seen and left" is built.

- `scan_pages` puts one more field on each page: `src_link` (`_src_link`), the address of the page's Markdown source, `<folder>/index.md` for an index page and `<url>.md` for any other, with every byte outside letters, digits and `-._~/:!$'*+,;=@` written as `%XX`. A name outside ASCII is written as the `%XX` of its UTF-8 bytes, so the address is ASCII. It is set after the page's own keys, so a page's own `src_link:` key does not replace it.
- The starter `llms.txt.tt` writes `[% site_url %][% page.src_link %]`. It built the same address from `page.url` in the template before, as the file is named.
- `url` is unchanged, so the sitemap, the feeds and a site's own templates read what they read before. A site with its own `llms.txt.tt` keeps it and may use the field.

Test: `t/unit/processor/1672-llms-txt-links-a-page-file-named-with-a-space-or-bracket.t`, seen red before the change. It asks the engine for each address, percent-decoded as a web server does, and gets the page's Markdown.

Not shown: a request through a web server. The test decodes the address itself; no web server was started.

Seen and left: a page file named with `<`, `>`, `"`, `'` or a backslash is listed in `llms.txt`, the sitemap and the feeds, and the engine answers no request for it (`sanitise_uri` refuses those characters). The entry is whole and leads to a 404. `site_url` is the operator's own setting and is written as set.
