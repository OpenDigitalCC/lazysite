---
id: SM1695
title: "SM1695: the engine answers its ordinary not-found page for the engine tree"
subtitle: "When a request for the engine tree reaches the engine, the processor answers a plain 403 Forbidden. A page that does not exist answers the site's own 404 page. The owner ruled that the tree is to answer the same 404."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - found by the independent check of SM1685; ruled by the owner on 30 December 2026: \"Yes, site's 404 page\". Read at this commit: a request for the engine tree that reaches the processor answers a plain-text 403 from forbidden(); a missing page answers not_found(), the site's 404. Nothing under the tree is served either way. Nothing is built."
raised: 2026-12-30
raised-by: "the independent check of SM1685, with the owner's ruling of 30 December 2026"
area: serving
---

# What was asked

The independent check of SM1685 found that a request for the engine tree which reaches the engine is answered with a 403 and the words "403 Forbidden", and a request for a page that does not exist is answered with the site's own 404 page. The owner ruled on 30 December 2026: "Yes, site's 404 page".

So the engine is to answer the engine tree with the same themed 404 it gives any missing page. Nothing under the tree is served either way, and this changes what is shown, not what is reachable.

# What the code at this commit shows

Read at `4000b93a4`. Nothing was run.

- **The refusal.** In `lazysite-processor.pl`, the request handler tests `$uri eq $LAZYSITE_URI || index( $uri, $LAZYSITE_URI . '/' ) == 0` under the comment "Block access to lazysite system directory" and calls `forbidden()` at line 1373, then returns.
- **What `forbidden()` answers.** `lazysite-processor/output.pm:497`. It sets the access record's status to 403 if none is set and returns `output_page( "403 Forbidden\n", 'text/plain; charset=utf-8', undef, 1, '403 Forbidden' )`. The body is that one line of plain text, with no layout and no theme.
- **What a missing page answers.** `not_found($uri)` at `lazysite-processor/output.pm:1024` sets the status to 404 if none is set and resolves the 404 page through the request's content root (`_system_page_md( '404', $croot )`, then `$croot/404.html`), so it answers the site's themed 404 page. The processor already calls it for a dot path (`lazysite-processor.pl` near line 1533, SM1583).
- **When the engine is reached for the tree.** SM1685 records that the Hestia nginx and Apache templates deny the tree before the engine is asked, so a plain 403 comes from them there. The engine's own answer is reached on a web server template older than SM1685 and on Apache with `AllowEncodedSlashes NoDecode`, as the request states. I did not run either, and I did not read which spellings reach line 1373 on each.

# What is not changed by this

The test is by path only and serves nothing. Whether other callers of `forbidden()` change is not part of this request, and the filing does not read them.

# Points for the owner to rule

None are open on the code answer: it is the site's 404 page, as ruled. The change has to keep the response status 404, which `not_found` sets, and the page the visitor sees is the same one a missing page gets.

# Not checked

No request, no test, and no web server. Which spellings of the tree reach `forbidden()` on each web server. Any test that expects the 403 text from the engine (not searched). Whether the ordinary 404 page for the tree would be cached or counted differently from one for a missing page.

# Related

SM1685 (the spellings of the tree and who answers them on a real Apache and the Hestia templates; this filing was found by its independent check); SM1638 (the front door's 404 for encoded spellings on the Apache one-rule templates); SM1583 (a dot path is the site's 404).
