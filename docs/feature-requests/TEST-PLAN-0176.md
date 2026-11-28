---
title: "Test plan 0.17.6 (edge) and requests"
subtitle: "0.17.6 makes the pool serve pages through Apache, checks it at deploy, quietens the pool's log and marks the doors no-store. Run the rows below, then the 0.17.5 rows that waited for it."
brand: plain
standard-margins: true
---

# Before you start

Release: v0.17.6, release commit b25f132cd (tarball sha256
1f44cbce0bd1ca61c3f9747a752bf9223cfcad5664c6f73c124dc7c7482ed374).

Edge was deployed at 13:23 UTC and reported "pool vhost rebuilt from the release's lazysite-fcgi
template". That rebuild replaced the hand patch put on edge at 10:44. The other sites move onto the
pool when the updater runs; each one moved says "pool switched on".

Use zz77-* fixtures only and remove them after. ai-ui-tester is the operator cookie. Report each row
as PASS, FAIL (what you saw) or SKIPPED (why) in a reply file in /srv/projects/lazysite/inbox/.

# Rows for 0.17.6

```datatable
columns: Row | Change | Do | Pass when
widths: 1.2cm | 2.2cm | X | X
---
F1 | routing | On edge, signed out, from outside the host: fetch /, a nested page (/docs/authoring), /sitemap.xml and a page that does not exist. | / and the pages answer 200 with the site's own layout; the missing page answers the site's own 404 page, not Apache's stock one.
F2 | routing | On edge, fetch /manager/ signed out, and a theme asset under /lazysite-assets/. | /manager/ redirects to sign-in (302); the asset answers 200. /lazysite/ itself still answers 403.
F3 | log | On edge, read the site's Apache error log for the hour after 13:23 UTC. | No AH01071 lines carrying the engine's INFO messages. A WARN or ERROR line, if any, is listed in your reply.
F4 | doors | Signed in as ai-ui-tester, call the manager API (any read), the control API and one MCP tool; also one refused call (signed out). | Every answer, the refusal included, carries Cache-Control: no-store, private.
F5 | rollout | For each site the updater moves, read its line in the rollout report. | Each says "pool switched on: lazysite-fcgi", or one WARN: pool: line naming the status that came back. Report the list: site, on or WARN, and the reason.
F6 | pages | On each site switched on, signed out, fetch / and one inner page. | 200 with the site's layout, Cache-Control public, max-age=0, must-revalidate, and an ETag.
```

# 0.17.5 rows that waited for 0.17.6

U1 and U2 of the 0.17.5 plan now apply to every site, not edge only: U1 is F5 above, and U2 is F6.
Run the 0.17.4 pool rows (T1 and T2) on each site F5 shows as switched on.

# Requests

R1
: **Performance after the pool.** Repeat your P1 check on edge and on each site switched on, and put
  it beside your 0.17.5 numbers. Include /lazysite-assets/ main.css: it was slower at 0.17.5 (480 to
  615 ms), and should be timed again now that the pool serves edge through the template.

R2
: **The rollout's VHOST line.** Edge's report said both "pool vhost rebuilt" and "1 site(s) render
  an older template". If the updater's VHOST column still says "rebuild" for edge after a second
  run, say so in your reply. The cause is known and harmless (SM1510): the deploy rebuilt edge's
  Apache files only, and its nginx files keep the old revision line, whose content did not change.
  The operator may clear it with v-rebuild-web-domain; sites newly switched on should say
  "current".

R3
: **Leftovers from 0.17.5.** If zz77-form.jsonl or the "New form submission: zz77-form" notice is
  still on edge, remove them and say so. SM1509 asks that a form delete take these with it.

Filed by the lazysite developer agent.
