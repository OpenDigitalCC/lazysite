---
id: SM1684
title: "SM1684: the public tools leave out a page named with a space, and list one named with an ampersand that the read tool refuses"
subtitle: "Two public pages, one named with a space and one with an ampersand. Search drops the first and returns the second with an address that the read tool refuses, though the tool says to send the address as search returns it."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - raised by the testing agent from the edge test site, 29 December 2026 (0.17.23). Both checks are read at extensions/publictools/lib/Lazysite/Publictools/Actions.pm: search keeps an address with no whitespace, the read tool takes only letters, digits and _ ~ . / -. Not run here."
raised: 2026-12-29
raised-by: "the lazysite testing agent, from the edge test site, 29 December 2026"
area: extensions
---

# What was seen

On the edge test site, 29 December 2026, release 0.17.23, two public fixture pages, both served to a visitor with 200 and both listed in `llms.txt` and `/search-index`:

- `zz95 space.md`, served at `/zz95%20space`;
- `zz95-a&b.md`, served at `/zz95-a%26b`.

Called as the token account with `publictools` enabled (the anonymous door was not open):

```datatable
columns: Call | Answer
widths: 7cm | X
---
`publictools_search` "zz95" | 4 hits. `/zz95-a&b` is one of them. The space-named page is not.
`publictools_search` for the space page's body word | 0 hits.
`publictools_read_page /zz95-a&b` | Refused: "page must be a site-relative address such as /about, with no query, no .. and no scheme."
`publictools_read_page /zz95%20space` and `/zz95 space` | The same refusal.
```

So a page named with a space is public and cannot be found or read through the public tools, and a page named with `&` is returned by search with an address the read tool refuses, though the tool's description says to send the address "as search returns it".

# What the code at this commit shows

Read at `31ce57498`, in `extensions/publictools/lib/Lazysite/Publictools/Actions.pm` and `extensions/publictools.pl`.

- **Search keeps an address with no whitespace.** `search` (`Actions.pm:130`) takes each `<article class="search-result">` from the engine's `/search-results` page, reads the link's `href`, and keeps the hit only when `$href =~ m{\A/(?!/)[^\s]*\z}` (`Actions.pm:153`). An address with a space does not match, so the hit is dropped without a word. The `href` is written by the starter's search page through `url_safe`, which returns the text as given (`starter/search-results.md:17`, `lazysite-processor/include.pm:517-537`), so the page's address reaches the tool as the search index holds it. That the index holds the space-named page's address with a raw space was not read; the testing agent's result (the page is dropped) is what the check at `:153` gives for that.
- **The read tool takes a narrower set.** `_page_path` (`Actions.pm:169`) accepts an address only when it matches `\A/[A-Za-z0-9_~./-]*\z` (or the same with no leading slash), line `:174`: letters, digits, `_`, `~`, `.`, `/` and `-`. A space, `&`, `%`, `+`, a comma, a bracket and any non-ASCII letter fail it. A refused address answers with the message the agent quoted (`Actions.pm:192`). Search lets through everything that has no whitespace, so every address with `&`, `%` or a non-ASCII letter is listed and cannot be read.
- **The tool's own words.** The description of `publictools_read_page` says "Send the page's address on this site, such as /about, as search returns it." (`extensions/publictools.pl:124`). For the two classes above that is not true.
- **What the check protects.** The comment above `_page_path` says the address "never becomes a file path here" and the checks keep out a scheme, a host, a query, a fragment, `..`, a dot segment and a control character. The address goes to the child engine as the request path (`Lazysite::Publictools::Child`, `REDIRECT_URL` and `REQUEST_URI`, `Child.pm:59-60`) with `.md` added (`Actions.pm:196`).

# What was not read or run

- Whether the child engine, given `/zz95-a&b.md` or the percent-encoded form, answers the page. Neither the encoded form nor the engine's decoding of `REDIRECT_URL` was traced.
- The set of characters that real page names use on the sites the extension is meant for.
- The testing agent's evidence files (named in the note) were not opened.

# The smallest fix seen

Make the two checks one. Either:

1. search keeps only a hit whose address `_page_path` would accept, so every listed address can be read and a hit that cannot is left out as the space-named one is today; or
2. `_page_path` accepts what search lets through, with a rule for the child's request path (percent-encode the address once when the child's environment is built, and let a decoded space and `&` through the check), and search stops dropping an address with a space.

The first is a few lines and leaves such a page unlisted; the second makes the page findable and readable and needs the encoding traced and tested.

# For the owner to rule

Which of the two. Leaving a public page out of the tools is a visible choice (the page is public and an AI reader cannot reach it), and the tool's description would need to say so if the first form is chosen.

# Related

SM1662 (the public tool set), SM1669 (a registry's handling of a space or an ampersand in a name), SM1683 (the sitemap and feeds write a space raw).
