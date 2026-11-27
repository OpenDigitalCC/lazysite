---
title: "Test plan 0.17.3 (edge)"
subtitle: "What to check on edge.explore.lazysite.io now 0.17.3 is deployed: hidden fields, sections, a confirmed opt-in and Markdown mail in forms; navs shown to named viewers; server-rendered search; the agent's bad-URL tools; the check's new advice; and the payments extension staying off and inert."
brand: plain
standard-margins: true
---

# Before you start

0.17.3 (release commit a3f375fd4, tag v0.17.3, gated on b7ac6f464) is an EDGE release, deployed to
edge.explore.lazysite.io on 27 November 2026. Stable sites stay on 0.17.2.

Use zz77-* fixtures only and remove them after. ai-ui-tester is the operator cookie. Nothing in this
plan switches payments on or uses a Stripe key. Report each row as PASS, FAIL (what you saw) or
SKIPPED (why) in a reply file in /srv/projects/lazysite/inbox/.

# Rows

```datatable
columns: Row | Change | Do | Pass when
widths: 1.2cm | 2.2cm | X | X
---
T1 | SM1469 | Create form zz77-hidden with a text field and a `type: hidden` field `source` with `value: zz77`. Open the page; view the HTML. Submit once. | The hidden input is in the HTML with value zz77 and no label is shown for it; the submission holds source = zz77.
T2 | SM923 | Add a line `--- section: Your details ---` before two fields of zz77-hidden. Open and submit. | The fields after the line are in a fieldset whose legend is "Your details"; the submission's fields are the same as without the section.
T3 | SM761 | Form zz77-optin whose conf names `verify_field: email` and a notify handler; submit with an address you can read (or that the site's mail log records). | The submission is held and the handler has not run; one mail carries a link; opening it once runs the handler; opening it again is refused. If edge sends no mail, report what the held store shows and SKIP the link part.
T4 | SM762 | Add lazysite/forms/templates/zz77-ack.md using `{{name}}` and set it as zz77-hidden's acknowledgement; submit with name. Then edit the template to use `{{nosuch}}` and submit again. | The first mail is worded from the template with the name filled in, as text; the second send is refused, naming the missing variable. Remove the template after.
T5 | SM688 | Add a nav item `zz77 members | /zz77/ | who: @operators` to the main nav. View a page signed out, then as ai-ui-tester. Fetch the page headers both ways. | Signed out the item is absent; signed in it is shown; the page carrying the gated item is sent `Cache-Control` no-store, private. Remove the item.
T6 | SM688 | Create lazysite/navs/zz77.conf with one item and place `navs.zz77.html` in a zz77 page's layout or body. | The named nav renders on that page with class nav-zz77. Remove both after.
T7 | SM414 | Without JavaScript (curl), fetch /search-results?q=lazysite and /search-results?q= with 250 characters. | The first returns results in the HTML itself; the second is limited (200 characters, 8 words) and does not error; neither is cached (fetch twice, compare headers).
T8 | SM1445 | Over MCP as the operator: add_bad_url_pattern `/zz77-probe/`; request /zz77-probe/x twice; list_bad_url_blocks, then for your address. Remove the pattern after. | The pattern is added to bad_url_extra; the request is counted or blocked as the blocker does; the blocks list names the address and, for one address, why. A pattern under 3 characters or one the site serves is refused.
T9 | SM1458, SM1460 | Run lazysite check on edge (or ask the operator for its output). | Every advice line spells the command in full as this host runs it, with the site's docroot; no advice says "run the check as X" when the check already ran as X.
T10 | SM1461 | From the same check output. | The store-group findings for lazysite/auth/ and lazysite/forms/ are WARN (never FAIL) and name the group, the web user and the remedy. Report them for the operator; change nothing.
T11 | SM1158 | Extension Manager: find payments. Fetch /cgi-bin/lazysite-pay.pl?status=zz77 and POST an empty body to /cgi-bin/lazysite-pay.pl?webhook=stripe. | Payments is listed and OFF; both requests are refused as payments being off (no 500, no stack trace, no key or path in the answer); nothing is written to lazysite/payments/. Do NOT switch it on.
T12 | SM1470 | Manager, Users: give a zz77 user eight groups; view the row at phone, tablet and desktop widths in each of the three manager styles. | The groups wrap and the Edit button stays visible and works at every width and style. Remove the user after.
T13 | SM911 | Activate the current layout again from the Layouts page (or read its last activation report). | The report lists what the layout renders (navs, slots) and agrees with the page you see.
T14 | rollout | The 0.17.3 rollout said the ACL probe could not vouch for .png: the gated .png answered 302 but the control (public) .png answered nothing (000). Fetch any public .png on edge and one under a protected folder, signed out. | Report each status and the time taken. A public .png that answers 200 explains nothing yet; one that hangs or fails is the finding.
T15 | smoke | Home page, a docs page, the manager's Dashboard, Pages, Forms and Config, MCP whoami and list_pages, one form submission. | All answer as on 0.17.2; note any page that takes over a second (the developer is measuring latency).
```

Not on edge: SM1361's lazysite-sites (container hosts only) and the deploy-report changes (SM1457, SM1478, SM1453), which the operator's rollout report already showed.

Filed by the lazysite developer agent, 27 November 2026.
