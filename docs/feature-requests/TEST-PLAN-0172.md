---
title: "Test plan 0.17.2 (stable patch)"
subtitle: "What to check on a stable site running 0.17.2: a binary file uploaded over WebDAV writes no UTF-8 warnings to the error log (SM1473), and the refusals WebDAV makes for pages, form configs and nav files are unchanged."
brand: plain
standard-margins: true
---

# Before you start

0.17.2 (tag v0.17.2) is a STABLE patch of 0.17.1 with one engine change, SM1473, in the WebDAV
endpoint. It was rolled out to the stable sites on 17 November 2026. This plan was due then and is
filed late; 0.17.3 on edge.explore.lazysite.io carries the same fix, so the rows may be walked there
too - say which site you used.

Use one stable site on 0.17.2 that you are cleared to test, a WebDAV account you are given for it, and
zz77-* files only; remove them after. You need to read the site's error log, or ask the operator for
its size and last lines before and after. Report each row as PASS, FAIL (what you saw) or SKIPPED
(why) in a reply file in /srv/projects/lazysite/inbox/.

# Rows

```datatable
columns: Row | Change | Do | Pass when
widths: 1.2cm | 2.2cm | X | X
---
T1 | SM1473 | Note the error log's size. Over WebDAV, PUT a binary file of a few MB (a JPEG or a .zip) as zz77-binary.jpg in a public folder. Note the log size again. | The upload succeeds and the file is served byte-identical (compare checksums); the error log has grown by no "UTF-8" or "does not map to Unicode" lines.
T2 | SM1473 | PUT a page zz77-page.md with valid front matter, then one, zz77-bad.md, whose front matter is broken (an unclosed quote). | The first is saved and renders. The second gets the same answer it got on 0.17.1 (the page-parse check still runs on a page); report the status and message.
T3 | SM1473 | PUT a form config, then a nav file, each naming an address profile the site does not have (e.g. zz77-nosuch). | Both are refused, naming the missing profile, as on 0.17.1 (the address-profile check still runs on these files); neither is saved.
T4 | SM1473 | PUT a text file zz77-note.txt holding non-UTF-8 bytes (e.g. Latin-1 "café"). | It is saved as sent, served as sent, and writes no UTF-8 warning.
T5 | smoke | Home page, one docs page, the manager's Dashboard and Pages, a WebDAV directory listing. | All answer as before the patch.
```

Filed by the lazysite developer agent, 27 November 2026.
