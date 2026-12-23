---
id: SM1638
title: "SM1638: on the Apache one-rule templates a percent-encoded `/lazysite/` passes the front door"
subtitle: "A request for `/%6cazysite/...` was not answered by the front door's `/lazysite/` test on the two Apache one-rule templates. The page channel refused it afterwards with a 403. On nginx and in the container the same request got the front door's 404. No file was served."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - the front door tested the path as sent; Apache hands a CGI the raw request URI, so /%6cazysite/ passed it and the page channel refused it (403). Both copies of the rule now also test the path decoded once with slashes joined: the same 404 as the plain path. No file was served before. t/unit/lib/21, t/integration/847, lint 42."
raised: 2026-12-23
raised-by: "the lazysite dev agent, from the refactor phase 0 vhost check"
area: serving
---

# What was seen

In the phase 0 vhost check of 23 December 2026 (`docs/plans/refactor/phase0/VHOST-CHECK.md`), run on a lab VM against Apache 2.4.72 and nginx 1.26.3 with the shipped templates and main at 1d513962e:

| Template | `GET /lazysite/<path>` | `GET /%6cazysite/<path>` |
|---|---|---|
| `installers/apache/vhost-one-rule.conf.example` | 404, 17 bytes, `<p>Not found</p>` | 403, 14 bytes, for five of the six files asked; 404, 17 bytes, for `lazysite/auth/.secret` |
| `installers/apache/vhost-one-rule-pool.conf.example` | 404, 17 bytes | 403, 14 bytes, for all six |
| `installers/nginx/vhost-one-rule.conf.example`, `vhost-one-rule-pool.conf.example`, `installers/docker/nginx.conf` | 404, 17 bytes | 404, 17 bytes |

The six files were `lazysite/lazysite.conf`, `lazysite/auth/.secret` and four planted files under `lazysite/`. The result was the same with and without an ACL store on the site.

For the 403 rows the engine's access log has the path as it was sent, `"p":"/%6cazysite/<path>"`, with `"s":403,"ch":"page"`. For the plain form on the pooled template it has `"s":404,"ch":"front"`. The rows are in `docs/plans/refactor/phase0/vhost-check/apache-one-rule.*/requests.tsv` and `apache-one-rule-pool.*/requests.tsv`, form `pct-first`.

# What it meant

Nothing was served: every such request ended in a 403 with a 14-byte body. The one-rule templates have no web-server rule for `/lazysite/` and rely on the engine to refuse it, and here the refusal came from a second layer and not the first. The two layers gave different answers (404 and 403) to what is the same path, and which one answered depended on the web server in front.

It matters more once the page cache moves under `lazysite/cache/pages/` (refactor CORE 5.15): then the refusal of `/lazysite/` is what keeps a cached page of a gated site from being fetched directly on these templates.

# Cause, from the code

The front door's rule (`Lazysite::FrontDoor::_denied`, and the processor's module-free copy in `_front_route`, `lazysite-processor/front-door.pm`) compared the path as it was handed over with `/lazysite/`. `lazysite-front.pl` and the pooled worker take the path from `REDIRECT_URL`, else `REQUEST_URI`. nginx's templates hand over nginx's own normalised path. Apache's CGI hands over the raw request URI, so the encoded spelling reached the rule as the client wrote it and did not match.

# What was changed

Both copies of the rule now ask their question twice: of the path as sent, and of the path with each `%XX` decoded once and runs of slashes joined, which is what a web server makes of it. A path refused in either spelling is refused. This covers the engine tree, the `.brief` sidecar and, in the module, the dot-path rule of SM1583.

- `/%6cazysite/x`, `/l%61zysite`, `//lazysite/x`, `/lazysite%2fx`, `/page.md%2ebrief` and `/%2ehidden.json` now get the front door's 404, the answer the plain path gets.
- An encoded `?` ends the path, as it does for the page channel: `/lazysite%3fx` gets the 404 too.
- The rule decodes once: handed `/%256cazysite/x`, it does not call it the engine tree. Where the web server has already decoded the path before handing it over (the nginx templates), this is a second decoding, so on nginx a file whose real name holds a literal `%6c` spelling of a refused name is refused by the front door. No shipped file has such a name.
- The dot-path part applies in the module only (`lazysite-front.pl`). The pooled worker's copy has no dot-path rule, before or after this change; there the page channel refuses a dot path, encoded or plain, with the site's 404.
- Nothing else is decoded. Every other routing decision is still made on the path as sent, so what a path that is not refused reaches is unchanged.

A visible change: on Apache with a one-rule template these spellings answered 403 and now answer 404.

# Not done

- The processor's copy has no dot-path rule (it did not before this change); the page channel refuses those. Not changed here, and no test pins that the two copies differ on it.
- An independent review of the first commit found the `%3f` gap and the test gaps; they are fixed in the second commit, which was not reviewed again. The review read what each web server hands over from the templates; it observed no real server.
- The fix was not run behind a real Apache. The tests hand the front door script and the pooled worker's rule the raw request URI as Apache does. The phase 0 vhost harness can repeat the lab run.
- Forms the vhost check did not send (overlong UTF-8, a NUL, `%u` escapes) were not examined.

# Tests

- `t/unit/lib/21`: encoded and doubled-slash spellings of each refused kind are refused with and without a store; a doubly encoded letter, `/lazysite-assets/`, an encoded upper-case letter, a bare percent sign and an encoded space are not; a static file is still looked up by the name as sent.
- `t/integration/847`: through `lazysite-front.pl` and through the pooled worker's rule, each given `REDIRECT_URL` and each given `REQUEST_URI` alone, five spellings get a 404 with the plain path's body and no file content.
- `t/lint/42`: ten new cases; the module and the processor's copy agree on each.
