---
id: SM1676
title: "SM1676: the redirect after a refused form post could be sent to a value a browser reads as another host"
subtitle: "The form handler answered a post made without JavaScript with a redirect to the page the post named, and checked only that it began with one slash, not two, and held no line break. A browser reads a backslash after the slash as a second slash, and strips a tab from a URL wherever it stands."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - found on 28 December 2026 while verifying SM1673, and long-standing: the check is as old as SM415. The handler refuses `_page` for a redirect when it holds a backslash or any control character (C0, DEL); the answer is then the one for no page at all. The confirmation link's own path is held to the same."
raised: 2026-12-28
raised-by: "the lazysite dev agent, from the verifier's read of SM1673"
area: forms
---

# What was seen

A post to `extensions/form-handler.pl` made without JavaScript (a browser that does not ask for JSON) is answered with `303 See Other` and `Location: <_page>?form=...&outcome=...`, a refusal included, so that the page can show the outcome. `_page` is a field of the post. It was accepted when it began with one `/`, did not begin with two, held no CR or LF and was at most 500 characters.

A browser reads `/\evil.example` as `//evil.example`, a URL to another host, and strips a tab or a newline from a URL wherever it stands, so a `_page` of a slash, a tab and `/evil.example` is the same. The handler answered either with `Location: /\evil.example?...`. A form post that a visitor is led to make (a page of someone else's with a form that posts to this site's handler, with that `_page`) was therefore answered by sending the visitor's browser on to the address named. The handler reads no identity and the redirect carries no data of the visitor's, so the harm is the redirect itself: a link on this site's address that ends at another.

This is long-standing behaviour of the handler (the check was written for SM415). It is not changed by SM1673, which found it.

# What is changed

`_page` is refused for a redirect when it holds a backslash or any control character (C0, or DEL). The redirect is then not made: the answer is the JSON answer the handler gives when a post names no page, as it already does for a value it refuses (two slashes, a scheme, a line break). The path the confirmation link sends a visitor to after a confirmed request (`verify_done` in the form's configuration) was already refused for a backslash or any space; it is now refused for a control character as well.

`t/unit/forms/1692` posts each case and holds that no `Location` is sent: a backslash after the slash and further in, a tab between the slashes and after the first, a vertical tab, an escape, a NUL and a DEL; and that the plain path, a path with a space, and the values refused before (two slashes, a line break, no leading slash, a scheme) behave as they did. It also runs the handler's own sub for the confirmation link's path on a plain path and on control characters, a backslash, a space and two slashes. It fails on the code before the change at the first backslash.

# Seen and left

- A value with a `#` or a `?` in it makes the outcome part of the fragment or the query of the visitor's own page, not another host; it is left.
- The answer for a refused value is the JSON answer, which a browser shows as text; the form's own page then does not show the outcome banner. That is what a post naming no page has always had.
- A character above U+007F in the value is written as UTF-8 in the header, as it was.

# Related

- SM415: the redirect back, and its check.
- SM1673, whose verification found this.
