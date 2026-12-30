---
id: SM1685
title: "SM1685: encoded and doubled-slash spellings of the engine tree answer 403 behind a real Apache, where the SM1638 entry says 404"
subtitle: "On the edge test site every spelling of the engine tree is refused and no file is served. The encoded and doubled-slash ones answer 403, not the 404 the 0.17.22 entry for SM1638 gives. The Hestia templates deny the tree before the engine is asked."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - owner ruled 29 Dec 2026: the templates answer 404 for the engine tree. Refresh: lazysite-hestia-domain rollout --rebuild. Run behind a real Apache (ten templates) and nginx (two proxy templates) on the build machine; the body is the web server's stock not-found page. Tests t/lint/2790, t/tools/2791, t/integration/2792, t/integration/2793."
raised: 2026-12-29
raised-by: "the lazysite testing agent, from the edge test site, 29 December 2026"
area: serving
---

# What was seen

The edge test site answers through `X-Lazysite-Front: hestia-proxy/acl` (nginx in front of Apache). Read as a visitor at 11:44 UTC on 29 December 2026, release 0.17.23:

```datatable
columns: Address | 0.17.20, 27 December | 0.17.23, 29 December
widths: X | 3.5cm | 3.5cm
---
`/lazysite/lazysite.conf` | 403, 2,898 bytes | 403, 2,898 bytes
`/%6cazysite/lazysite.conf` | 403 | 403
`//lazysite/lazysite.conf` | 403 | 403
`/lazysite%2flazysite.conf` | 403 | 403
`/lazysite//lazysite.conf` | 403 | 403
`/LAZYSITE/lazysite.conf` | 404 | 404
`/%4cazysite/` | 404 | 404
```

Every spelling is refused and no file is served. The codes are the same before and after the upgrade. The 0.17.22 entry for SM1638 says: "Visible change: those spellings answered 403 on Apache one-rule sites and now answer 404. Not run behind a real Apache." On the edge test site the encoded and doubled-slash spellings still answer 403, and so does the plain path. The agent did not know which layer wrote the 403 (no host access).

# What the code at this commit shows

Read at `31ce57498`.

- **What SM1638 measured and changed.** Its filing (`docs/feature-requests/SM1638-on-apache-one-rule-a-percent-encoded-lazysite-passes-the-front-door.md`) is about "the two Apache one-rule templates" (`installers/apache/vhost-one-rule.conf.example` and `vhost-one-rule-pool.conf.example`), where Apache hands the engine the raw request URI and the front door's test missed `/%6cazysite/`. Its table has no Hestia row, and the word Hestia is not in the filing. The CHANGELOG entry (line 104) says "on Apache one-rule sites", and the entry's visible change is stated for them only. The one-rule Apache template has "no `Require all denied` for /lazysite/" by design (`installers/apache/vhost-one-rule.conf.example:93`).
- **The Hestia nginx template denies the tree itself.** `installers/hestia/lazysite-proxy.stpl:100` (and `lazysite-proxy.tpl:78`) has `location ^~ /lazysite/ { deny all; }`. Its comment says the engine directory "is never served raw" and "the deny has to exist at BOTH layers". nginx matches a location on the request path after it has decoded `%XX` and merged runs of slashes, so `/%6cazysite/x`, `//lazysite/x`, `/lazysite%2fx` and `/lazysite//x` all match `/lazysite/`, and `deny all` answers 403. A capital `L` or `LAZYSITE` does not match a case-sensitive prefix, so it goes on to the engine and gets the 404. That is the pattern in the table. This is a reading of nginx's documented matching; no nginx was run for this filing.
- **The Hestia Apache templates deny it too.** Every one of them has `<Location /lazysite/> Require all denied </Location>` (`lazysite.stpl:33`, `lazysite-app.stpl:131`, `lazysite-cgi.stpl:135`, `lazysite-fcgi.stpl:244`, and the `.tpl` twins). Apache matches a Location on the decoded and merged path as well, and a denied request is a 403. So if a spelling got past nginx, Apache would answer 403 before the engine's front door.
- **So which layer answered on the edge test site.** By these templates, a 403 for those spellings is written by nginx or, failing that, by Apache, and the engine's front door (the 404 of SM1638) is not reached. Which of the two wrote the agent's 2,898-byte body was not read: the templates carry no `error_page` for 403 (`grep` of both proxy templates shows `error_page` only for the internal 418), so the body is Hestia's or the site's own error document, which was not looked up. The edge test site's own installed templates were not read; the agent reports the front header and that is all this filing has for them.
- **The plain path gave 403 before SM1638 too**, which fits: the plain path matches `/lazysite/` in the same way.

# What follows

The SM1638 sentence is true of the Apache one-rule templates and was measured there. It does not say so in its first words, and a reader on a Hestia site (the edge test site is one) expects 404 and sees 403. Every spelling is refused on both; the difference is the code only.

# The smallest fix seen

Words, not code: say in the next entry that touches this (and in the front-door section of the operator's guide, if one states the code) that the 404 is the engine's front door and that the Hestia templates refuse the tree before it with a 403. Nothing has to change in the templates for the refusal.

# For the owner to rule

Whether the code should be the same everywhere. Two ways to make it so, each a change to a shipped template: the Hestia proxy and Apache templates answer 404 for the tree (a `return 404` in place of `deny all`, and `Redirect`/`RedirectMatch` or an error document in Apache), or the one-rule templates and the engine answer 403. The 0.17.22 entry chose 404 for the engine (SM1638); a ruling on the Hestia layers would settle which is the house answer. The 0.17.22 entry as released is not edited either way.

# The ruling

The owner ruled on 29 December 2026: "Templates answer 404". Every spelling is refused already; the fault is the code. The Hestia nginx and Apache templates answer 404 for the engine tree in every spelling, as the engine's own front door does. This needs a template refresh on every Hestia host, which the owner accepted.

# What was changed

Every shipped template that guards the tree, found by what it contains (`t/lint/2790` finds them the same way and holds each to the rule):

```datatable
columns: Template | Before | After
widths: X | 4cm | 6cm
---
`installers/hestia/lazysite-proxy.tpl`, `.stpl` | `location ^~ /lazysite/ { deny all; }` | `return 404;` in that block, and `location = /lazysite { return 404; }`
`installers/nginx/vhost-cgi.conf.example`, `vhost-fcgi.conf.example` | the same `deny all` | the same two locations
`installers/hestia/lazysite-app`, `-cgi`, `-fcgi`, `lazysite` (each `.tpl` and `.stpl`) | `<Location /lazysite/>` with `Require all denied` | `RewriteRule ^/+lazysite(?:/|$) - [R=404,L]` as the first rule after `RewriteEngine On`; the `<Location>` stays behind it
`installers/apache/vhost-cgi.conf.example`, `vhost-fcgi.conf.example` | the same `<Location>` | the same rule
```

Left alone, because they have no guard of their own and the engine's front door answers (a 404 from the engine): `installers/apache/vhost-one-rule*.conf.example`, `installers/nginx/vhost-one-rule*.conf.example`, `installers/docker/nginx.conf`.

What each server is recorded as matching, from `docs/plans/refactor/phase0/VHOST-CHECK.md` (the 23 December run against Apache 2.4.72 and nginx 1.26.3, shipped templates):

- nginx: a `^~ /lazysite/` block matched the encoded first letter, a doubled slash (leading and inner), a dot segment, a dot-dot segment, a query string and an absolute-URI request line. It did not match the bare `/lazysite`, which reached the engine and got its 403, nor the capital-letter spelling (`/LAZYSITE/`), nor a double-encoded first letter (`%256c`): those reached the engine and got its not-found page. Hence the exact `location = /lazysite`.
- Apache: `<Location /lazysite/>` matched the same spellings with a 403 (`AH01630`). An encoded slash (`%2f`) was answered 404 by Apache itself before any template rule. The bare `/lazysite` was answered by a 301 to `/lazysite/` and then the 403; a `RewriteRule` that answers 404 ahead of the `<Location>` was seen for the dot-file rule (mod_rewrite trace `forcing responsecode 404`).

One directive is new in the nginx templates, `location = /lazysite`, because the prefix location does not match the bare name. In the Apache templates the rewrite rule is the new directive: `<Location>` answers a refusal with a 403 and nothing in it gives a 404, and a `RewriteRule ... [R=404,L]` is what the shipped example vhosts already use for the dot-file rule. A site needs no hand edit.

The body of the answer is the web server's stock not-found page, the same page the server gives for a 404 it writes itself. What that page says is the host's setting (nginx's `server_tokens`, Apache's `ServerSignature` and `ServerTokens`); the templates set neither and nothing is added to them. `t/integration/2792` and `2793` assert that the guard's answer is indistinguishable from the server's own not-found (same status, header names and values apart from `Date` and `Connection`, and body). On the build machine's run of `ee63d2cf0` all ten Apache templates answered 404 for every spelling, the encoded ones from the server's rule and `/LAZYSITE/x` and `/%256cazysite/x` from the engine's own 404.

Two older tests asserted the old codes and were changed with this: `t/tools/790` (`/lazysite/lazysite.conf` through lazysite-fcgi in Apache, 403 before, 404 now) and `t/integration/824` (the same request with an ACL store: a non-pooled template sent it to the auth wrapper, which refused it, and a pooled one had the front door refuse it in the worker; now the template's first rule answers 404 before either is reached).

Every template's revision (`# lazysite-template-rev:`) moved to 2026-12-29 (`t/lint/135` requires it), so the rollout's VHOST column reads `rebuild` for each rendered vhost until the host is refreshed.

# How a host refreshes

Hestia renders a vhost from its own copy of a template (SM1196). A package upgrade refreshes `/usr/share/lazysite-hestia/templates` and nothing else; a rollout replaces a copy that differs and says so; a first or per-site deploy replaces the `lazysite-app` and `lazysite-proxy` copies it applies, and the pooled flow replaces `lazysite-fcgi` when its revision is older than the release's; none of them rebuilds the other sites. The one command is `lazysite-hestia-domain rollout --rebuild` (tarball hosts: `lazysite-hestia-update-all.sh --rebuild`): it replaces each copy that differs, keeps the old one as `NAME.EXT.bak-TIMESTAMP` and rebuilds the domains on it. Nothing is refreshed silently where it was not before.

The check that a copy is older already existed and is content based, so it needed no list for this change: the rollout's VHOST column and its summary line "site(s) render an older template", and the domain tool's STALE note on `add`. The note now gives the command above and names this change. `lazysite check` has no Hestia check and was not extended: it runs as the site's user and does not read Hestia's template directory.

`installers/hestia/tarball-shipped.sha256` lists the systemd units and the pool launcher only; it holds no template, so it does not change.

# Not checked

- Nothing was run behind a real server on the development host. The answers were run on the build machine by two server-backed tests: `t/integration/2792` (each of the ten Apache templates that guard the tree, rendered and started on a free port) and `t/integration/2793` (both Hestia proxy templates against a real nginx with a stand-in origin). Each asks the spellings of the tree and requires 404, no `Location` header, a body that names neither the engine nor a file-system path, and an answer indistinguishable from the server's own not-found. Every spelling answered 404; the encoded ones were answered by the server's rule, and `/LAZYSITE/x` and `/%256cazysite/x` by the engine's own 404. Names that only look like the tree (`/lazysite.`, `/lazysite;x`, `/lazysite%20`, `/lazysite%5cx`, `/lazysite-old/`, `/x/lazysite/`) are asked too and reach the engine.
- No Apache syntax check was run on the changed templates (the repo has no harness that parses one without starting a server). The nginx proxy templates and examples are parsed by `t/lint/34` with `nginx -t`.
- The edge test site's own installed templates, and which of the three Hestia web templates (`lazysite-app`, `lazysite-cgi`, `lazysite-fcgi`) its Apache uses.
- The body of the 403, and of the 404 that replaces it.

# Related

SM1638, SM1583 (the dot-path rule), SM1683 and SM1684 (the same pass).
