---
id: SM1642
title: "SM1642: the manager redirect at another domain works with the site address as installed"
subtitle: "On a site installed with a domain, the base site_url is a template, `${REQUEST_SCHEME}://<domain>`, and the redirect SM1620 ruled read only a literal address, so on a site as installed it never acted."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-23
raised-by: "the lazysite testing agent, edge test of 0.17.21, 23 December 2026"
area: manager
status-note: "SHIPPED (next release) - the manager redirect of SM1620 now reads the installed site_url, `${REQUEST_SCHEME}://<host>`: the host is the literal one from the conf, the scheme is the one a page's `${REQUEST_SCHEME}` gets (interpolate_env). Any other `${...}` in the value is refused as before. install.pl is unchanged. Test: t/integration/997."
---

# What happened

On a site in the 0.17.21 container with a second domain added through `domain-add` (its own content root), and `lazysite.conf` as the installer wrote it, requests at the second domain were not redirected to the main address:

| Request | As installed | With `site_url: http://<main>` written out |
|---|---|---|
| GET `/manager`, no session | 302 `/login?next=%2Fmanager` | 302 `http://<main>/manager` |
| GET `/manager`, signed in | 302 `/manager/` | 302 `http://<main>/manager` |
| GET `/manager/users?x=1`, signed in | 404 | 302 `http://<main>/manager/users?x=1` |
| HEAD `/manager`, no session | 302 `/login?next=%2Fmanager` | 302 `http://<main>/manager` |

# Cause

`_manager_home_url` in `lazysite-processor.pl` took the main address from the base `site_url:` only when it was a literal `http://` or `https://` origin, and by its own comment never used a `${...}` value. `install.pl` writes `site_url: ${REQUEST_SCHEME}://<domain>` on every install given a domain. On a site as installed the redirect therefore had no main address and never acted.

# What was changed

`_manager_home_url` accepts exactly one more form: `${REQUEST_SCHEME}://<literal host>[:port][/...]`. The host stays the literal one from the conf, so the redirect target's host never comes from the request. Only the scheme is filled in, by `interpolate_env`, the rule the processor applies to a page's `${REQUEST_SCHEME}` (the web server's `REQUEST_SCHEME`; a forwarded-scheme header is not read). The filled-in scheme must be exactly `http` or `https` before it is joined to the rest; any other value gives no redirect. That check keeps the host literal: the independent review showed that without it a `REQUEST_SCHEME` of `http://other.example/?` read as an origin, with the conf's host as its path. No shipped front end sets `REQUEST_SCHEME` from a client value, but a local proxy recipe could. With the check, a wrong scheme sends the operator to the right host on http or https and nowhere else. A `${...}` anywhere else in the value, `${REQUEST_SCHEME}` anywhere but as the whole scheme, and a host that is not literal are refused as before, and the request falls through. A site_url that names the request's own host still gives no redirect. The function's comment was rewritten to say this.

Tests in `t/integration/997` hold the installed form against the four requests above (path and query kept, http and https by the request's scheme), the refused forms, forged `Host`, forwarded-host and forwarded-scheme headers, a `REQUEST_SCHEME` that carries a host, and the same-address guard.

# Known limits

- Behind a proxy that ends TLS and passes plain http, the redirect goes to `http://<main>`, as every `${REQUEST_SCHEME}` link on such a site does, and the front's own redirect to https follows. A POST to `/manager/...` at an alias is answered 308 and so is replayed once over http before that. Sign-in (`/login`) is outside this path.
- An account that may set `site_url` (`manage_config`) chooses where the redirect goes. That was so with the literal form.
- The second commit (the scheme check) was not reviewed again.

# What was not done

`install.pl` still writes the form it wrote. The other readers of the base `site_url` were not changed.
