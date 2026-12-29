---
id: SM1685
title: "SM1685: encoded and doubled-slash spellings of the engine tree answer 403 behind a real Apache, where the SM1638 entry says 404"
subtitle: "On the edge test site every spelling of the engine tree is refused and no file is served. The encoded and doubled-slash ones answer 403, not the 404 the 0.17.22 entry for SM1638 gives. The Hestia templates deny the tree before the engine is asked."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - raised by the testing agent from the edge test site, 29 December 2026 (0.17.23). Read in the Hestia templates: nginx and Apache each deny /lazysite/ on the decoded path before the front door, so 403 is theirs; SM1638 measured the Apache one-rule templates, which have no such deny. Not run; nothing was served."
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

# Not checked

- Any request on a real nginx or a real Apache, from this commit or from a release.
- The edge test site's own installed templates, and which of the three Hestia web templates (`lazysite-app`, `lazysite-cgi`, `lazysite-fcgi`) its Apache uses.
- The body of the 403.

# Related

SM1638, SM1583 (the dot-path rule), SM1683 and SM1684 (the same pass).
