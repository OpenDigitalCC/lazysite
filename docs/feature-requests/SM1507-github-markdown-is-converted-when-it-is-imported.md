---
id: SM1507
title: "SM1507: GitHub Markdown is converted when it is imported"
subtitle: "Pages moved from a GitHub site are rewritten once, on import, into Markdown lazysite renders the same way GitHub did, and the check warns of a list that GitHub would see and lazysite would not."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "a client report (GitHub pages migrated to lazysite render bullets wrongly), filed by the release manager's ruling 294"
area: content
status-note: "CANDIDATE, filed 2026-11-27 (ruling 294). Nothing built. Sized once the client's sample pages arrive."
---

# What was reported

A client moved a site from GitHub to lazysite; its GitHub-flavoured Markdown (GFM) renders wrongly,
mostly bullets.

# What was found

lazysite renders Markdown with Text::MultiMarkdown (lazysite-processor.pl, `use Text::MultiMarkdown`;
`convert_md` in lazysite-processor/pipeline.pm), which follows the original Markdown rules, not
GFM/CommonMark. Fenced code is already handled before the parser (`convert_fenced_code`); lists are
not touched. A sample run through the parser on 2026-11-27:

1. A list straight after a paragraph line, with no blank line, is not a list: the items join the
   paragraph as literal "- one - two". GitHub accepts it.
2. Sub-items indented two spaces are not nested (the parser needs four, or a tab); GitHub nests them.
3. A numbered list followed by a bullet list is one list: the bullets land inside the last numbered
   item, even with a blank line between.
4. Task lists (`- [ ]`, `- [x]`) show their brackets; `~~strike~~` stays as text; a bare URL is not
   a link.

# What is asked

1. **A conversion on import.** A one-off rewrite of GFM sources into Markdown lazysite renders as
   GitHub did: a blank line before a list that follows a paragraph; nested items re-indented to four
   spaces; adjacent lists of different kinds separated; task items and strikethrough written as the
   equivalent inline HTML; bare URLs as links. It runs where content enters a site in bulk (the
   site-package import, the lazysite-sites import of SM1361, and a CLI command for a folder), never on
   render. It rewrites files once, so the change is in the content history and can be reviewed and
   reverted; it reports what it changed per file.
2. **A check warning.** lazysite check (content walk) names a page with a list straight after a
   paragraph line, which renders as text - in hand-written pages too - with the fix.
3. **The renderer is unchanged.** No site's existing pages render differently. A GFM parser as a
   per-site setting is not asked (it would change how existing MultiMarkdown pages render, and adds a
   parser dependency).

# Open until the samples arrive

- Which of the four cases the client's pages hit, and whether GFM tables, footnotes or HTML blocks
  differ too.
- How the pages were moved (files copied, WebDAV, the site agent), which decides where the conversion
  must run first.
- Size: estimated S-M, to be confirmed.
