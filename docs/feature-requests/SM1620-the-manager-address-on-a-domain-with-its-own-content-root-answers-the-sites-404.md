---
id: SM1620
title: "SM1620: /manager/ on a domain with its own content root answers the site's 404"
subtitle: "On a multi-domain instance, the manager works at the instance's main address and answers `Page not found` at another of its domains that has a content root. Nothing says where the manager is."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-20
raised-by: "the sites agent, sites.lazysite.io on 0.17.2, 20 December 2026"
area: manager
---

# What happens

An owner opened `/manager/` at one of the instance's domains, one with its own content root (a folder under the docroot), and got the site's "Page not found". The manager's pages at the instance's main address work for the same owner. Seen on 0.17.2 and read in the code and not run signed in, on main (0.17.20 and later); the code below is unchanged in the parts that matter.

How main serves a manager path (`lazysite-processor.pl`): `handle_manager_path` (`:955`) judges the path by the host's own site variables (`manager: enabled`, the manager address rules, the sign-in) and, when it lets the request through, the request continues as a page. The page source is looked up in the host's content root: `$croot` comes from the host's `content_root` (`:1478`-`:1491`) and the source is `"$croot/$base.md"` (`:1498`). A content root holds the site's pages and not the manager's (`starter/manager/` is seeded in the docroot), so `/manager/users` there finds no file. The fallbacks that follow are the system pages (`%SYSTEM_PAGES`, `:233`, `login claim forgot logout account maintenance 402 403 404`, SM201, SM1048), the engine's `/docs` and home pages (SM1284, SM1285) and a manager page an enabled extension ships (`:1526`-`:1534`, SM1369 X6). The shipped manager pages are in none of these, so the answer is the site's 404. The manager path is also kept out of the generated static-file rewrites (`lib/Lazysite/DomainRewrites.pm:21`) and flows to the processor, so the web server does not stop it first.

No existing filing in docs/feature-requests names this behaviour or says it is intended.

# What is asked

1. Decide the behaviour: either the manager is served at every domain of the instance (which would put the operator's cookie and the manager's pages at each domain's address, a larger decision), or it lives at the instance's main address only.
2. If it lives at the main address only (the likely reading): `/manager` and `/manager/...` at another domain answer a redirect to the instance's manager address (the instance's `site_url`, same path), or a page that says where the manager lives, in place of the site's 404. The redirect is to the configured address and never to a host the request names. A domain with no content root of its own is not changed unless the decision says so.
3. Tests: a domain with its own content root and the manager enabled answers `/manager/` with the redirect (or the page) and not the 404; the main address and a domain without a content root answer as before.

# Order

Small if the answer is the redirect. It helps whoever types the address by habit.
