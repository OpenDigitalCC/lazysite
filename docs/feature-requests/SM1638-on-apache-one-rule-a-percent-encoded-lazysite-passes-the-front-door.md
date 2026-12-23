---
id: SM1638
title: "SM1638: on the Apache one-rule templates a percent-encoded `/lazysite/` passes the front door"
subtitle: "A request for `/%6cazysite/...` is not answered by the front door's `/lazysite/` test on the two Apache one-rule templates. The page channel refuses it afterwards with a 403. On nginx and in the container the same request gets the front door's 404. No file was served."
brand: plain
standard-margins: true
status: candidate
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

For the 403 rows the engine's access log has the path as it was sent, `"p":"/%6cazysite/<path>"`, with `"s":403,"ch":"page"`. For the plain form on the pooled template it has `"s":404,"ch":"front"`. The CGI trace of the Apache run shows the front door script was started with the request URI still encoded. So on Apache the encoded form was not answered by the front door's own test; the page channel refused it. On nginx and in the container the front door answered it.

The rows are in `docs/plans/refactor/phase0/vhost-check/apache-one-rule.*/requests.tsv` and `apache-one-rule-pool.*/requests.tsv`, form `pct-first`.

# What it means

Nothing was served: every such request ended in a 403 with a 14-byte body. The one-rule templates have no web-server rule for `/lazysite/` and rely on the engine to refuse it, and here the refusal came from a second layer and not the first. The two layers give different answers (404 and 403) to what is the same path, and which one answers depends on the web server in front.

It matters more once the page cache moves under `lazysite/cache/pages/` (refactor CORE 5.15): then the refusal of `/lazysite/` is what keeps a cached page of a gated site from being fetched directly on these templates.

# Not known

- Why the two servers differ. Likely the path the engine is handed: the check's trace shows Apache passing the raw request URI, and the nginx templates pass nginx's normalised `$uri`. I did not read the front door's code for this filing, so that is an inference from the trace.
- What the page channel does with the path between receiving it and refusing it, and whether any other encoded form reaches a different handler. The check sent `%6c`, the double-encoded `%256c`, `%2e%2e` and `%252e%252e`; none served a file.
- Whether the same holds for the other names the front door refuses.

# Acceptance

1. Establish from the code what the front door compares against its refused prefixes on each adapter, and whether an encoded form of a refused prefix can reach any handler that reads a file.
2. The front door gives one answer for a refused path however its letters are encoded, on Apache as on nginx, or the difference is recorded as intended with its reason.
3. A test asks for a refused path in encoded forms through the front door as each adapter hands it over, and pins the answer.
