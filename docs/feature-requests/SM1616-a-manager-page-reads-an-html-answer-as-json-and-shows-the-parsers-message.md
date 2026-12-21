---
id: SM1616
title: "SM1616: a manager page that gets an HTML answer shows the parser's message, not that the request took too long"
subtitle: "When the web server answers 504 as an HTML page, every manager page that calls r.json() shows `JSON.parse: unexpected character at line 1 column 1`. It was seen on Visitor statistics, the account import and the Users page in one day, and tells the operator nothing."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - the manager layout's mgJson reads text, guards the parse and raises a plain message naming the status for a 502/504, an error page, an empty body or a sign-in page; 183 page calls (shipped and extension pages) use it; backups' package download and files' upload keep their own checks. Tests: t/unit/manager/1584, lint 1034."
raised: 2026-12-20
raised-by: "the sites agent, sites.lazysite.io on 0.17.2, 20 December 2026"
area: manager
---

# What happens

On a multi-domain instance running 0.17.2 the web server in front answers 504 Gateway Timeout as an HTML page after about 30 s. Three manager pages showed the browser's parser message in place of the result on 20 December: Visitor statistics (SM1618), the account import (SM1615) and the Users page. The message names no cause, and for a request that changes things (an import apply) it does not say the request may still be running.

The current code on main has no shared fetch helper for manager pages. Each page calls `fetch(...).then(function (r) { return r.json(); })` itself: 192 such calls in 27 files under `starter/manager/` and `extensions/*/manager/` (for example `starter/manager/accounts-import.md:64`, `:97`, `:108`, `:159`; `starter/manager/stats.md:68` and `:83`; `starter/manager/users.md:137`-`:142`; `starter/manager/groups.md:164`-`:169`). Users and Groups each define their own `apiCall`. The catch handlers print `e.message` (`stats.md:84`, `accounts-import.md` `fail('...' + e.message)`), which is the parser's text when the body is HTML. Two calls already say it in words, each on its own: the backup create (`starter/manager/backups.md:367`-`:374`, "the server stopped waiting for it. It may still finish", SM1446) and the file upload (`starter/manager/files.md:1178`). The rest read the body as JSON without looking at the status.

# What is asked

1. One helper the manager pages share for a JSON answer: it reads the status and the content type, and when the answer is not JSON it raises a message in words: the request took too long or the server refused it (with the status, for example "the server answered 504"), and, for a request that writes, that it may still be running and the operator should check before sending it again.
2. The pages use it in place of their own `r.json()` calls (the shipped manager pages and the extension manager pages), in one change or in steps with a lint that counts the pages still calling `r.json()` directly.
3. A test that feeds the helper an HTML 504 body, an HTML 502 body, an empty body and a JSON body, and checks the words for each; and a lint that fails a manager page that parses a fetch answer without the helper.

# Order

Small for the helper, medium for moving the pages. The long runs themselves are SM1615 (the import apply) and SM1618 (visitor statistics); this makes any run that outlasts the limit readable until they are done.
