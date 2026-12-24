---
id: SM1649
title: "SM1649: a page's address with a trailing slash returns 404, and an alias cannot redirect it"
subtitle: "A request for <path>/ where <path> is a page found no page and no folder index and answered 404. The alias reader drops the trailing slash from the alias and from the request, so a site had no way, from content, to send the one to the other."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-23
raised-by: "the lazysite sites agent, 23 December 2026"
area: processor
status-note: "SHIPPED (next release) - a request for <path>/ that finds no page and no folder index, where <path> is a page the engine serves, answers 301 to <path> with the query string kept (_trailing_slash_redirect, last step before the 404). A folder index, /, <path>//, a non-GET request and an unseen page answer as before. Test: t/integration/1649."
---

# What happens

A site has a page `list.md`. `/list` answers 200. `/list/` and `/list/?page=2` answer 404. The site's old address form had the slash, and on the first day a site's own analytics counted 1,080 requests to `/list/` that got a 404, from search results, old links and crawlers.

# Why an alias cannot fix it

`Lazysite::Aliases::_parse_aliases` strips a trailing slash from each alias, and `lookup` strips it from the request, and `_alias_lookup` in `lazysite-processor/remap.pm` does the same on the request side (`$req =~ s{/+\z}{}`). `aliases: ["/list/"]` on `list.md` becomes `/list`, the page itself. A folder `list/` with its own `index.md` takes `/list` away from `list.md`.

# Cause

`sanitise_uri` (`lazysite-processor/pipeline.pm:57`) reads `/list/` as the folder `list` and asks for `list/index`. Nothing answered, and the last line of `main` (`lazysite-processor.pl`, the final `not_found($uri)`) wrote the 404.

# What changed

`_trailing_slash_redirect` (`lazysite-processor/pipeline.pm`) is called once, at the end of `main`, after the alias lookup, the remap table, the registries, the static handlers and the favicon fallback, and before the 404. It answers `301` with `Location: <path>` and the query string as received when:

- the request is GET or HEAD;
- the path ends in exactly one slash after a name (not `/`, not `//x/`, not `/x//`, no empty segment, no backslash, no control character);
- the address without the slash resolves, as the engine resolves a request, to a page the engine serves: a `.md`, `.url` or static `.html` source inside the content root, or one of the engine's own pages;
- the gates that stand over that page are passed (a draft section is the public 404 and a refused address its refusal, as they are for `<path>`).

The Location is the request path percent-encoded, on the same host, built from nothing a header carries. Nothing is written: no `404.html`, no cache file.

# Where each front end hands the request over

Every front end reaches the processor with the path in `REDIRECT_URL`, or in `REQUEST_URI` when the first is empty (`main`, `lazysite-processor.pl`), so the one decision is made once, in the engine.

- Apache CGI and Hestia: `FallbackResource` sends a path that is not a file or a directory to the processor, with `REDIRECT_URL=/list/`.
- nginx and fcgiwrap: `try_files $uri @lazysite`, with `REDIRECT_URL` from `$lazysite_request_path` (the request path without the query string). `/list/` is not a file, so it reaches the engine.
- The one-rule front door and the pool: `lazysite-front.pl` reads `REDIRECT_URL`, then `REQUEST_URI`, and hands every page miss to the processor.
- The container: the same nginx block.

A front end that has a real directory `list/` on disk answers it itself (the web server's own directory handling) and is not changed.

# Order

Maintenance mode, then the manager path, then a page, then a folder index, then a static file, a registry, the alias lookup, the remap table, the favicon fallback, and last this redirect, then 404. An alias or remap rule that names `/list/` wins over it.

# From the independent review

A reviewer drove the processor with hostile paths and queries through each variable a front end sets, compared `<path>` with `<path>/` for every kind of page a visitor may not see, and removed each guard in turn. It found no open redirect, no header injection, no case where the slash reveals a page and no loop, and judged the change fit to release. From it:

- Changed: where a real folder of the name exists with no index, beside a page of the name, `<path>/` stays the 404 it was. The first build answered 301 there. A web server that sends a folder's bare name to its slash form (Apache's `DirectorySlash`) would answer `/name` with `/name/` and the engine would answer that with `/name`, without end. This was reasoned from the reviewer's observation and not run on a web server.
- Added: a test of a private-store page with no rule over it (`/unruled` and `/unruled/` both 404). The guard was right and no test held it.
- Left: the query string in the Location drops control characters and DEL only; bytes at or above 0x80 and a backslash pass as received. The Location always starts with one `/` and a name, so they steer nothing.
- Left: a miss with a trailing slash costs five more file checks than one without (92 against 87 on the reviewer's count); a miss without a slash costs nothing more.
- Left: the 301 is permanent, so a browser that has it keeps it after a folder index is added at the address.
- The fix above was made after the review and was not reviewed again.

# What was not done

- `/list//` is the folder form (`list//index`), as it is for every folder today, and stays 404.
- A page an extension serves at a path of its own (`hooks.site_pages`) is not looked for: `<path>/` for such a page is still a 404.
- A request other than GET or HEAD is not redirected.
- Nothing was added to any web server's configuration.
