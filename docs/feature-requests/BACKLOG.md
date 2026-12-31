---
title: "Feature-request wishlist (unscoped ideas)"
subtitle: "The ideas that have no SM filing yet. For the status of everything that does, run tools/backlog.pl"
brand: plain
---

# What this file is, and what it stopped being

SM658: this was a hand-maintained status line for every feature request,
last updated 2026-07-10, deriving status "from the CHANGELOG ... not the
per-doc text". That made it a second source of truth about 500+ documents
that each already carry their own `status:` header, and it drifted - which
is the same defect SM654 filed against the hand-kept `unlocks` map.

**The status list is gone.** It is derived now:

```
perl tools/backlog.pl          # open work
perl tools/backlog.pl --all    # everything, including the archive
perl tools/backlog.pl --json   # the same, for tooling, with a relation graph
```

What remains below is the part no filing holds: **raw ideas that have never
been scoped into an SM document.** An idea that graduates gets a filing and
leaves this list.


## Ideas - not yet scoped

Discrete items expanded from the raw wishlist; each needs its own scoping doc
before work starts.

- **Backward-compatibility freeze (stability point)** *(project decision)* - pick
  a version (e.g. 1.0) after which breaking changes require a documented migration
  path, and drive all *intended* breaking changes in BEFORE that point so the
  freeze starts clean. Breaking changes currently in flight or planned that should
  land pre-freeze: ~~the SM095 capability model (`manager_groups` -> `ui`
  capability, channel gating)~~ *(done - SM138 retired manager_groups with an
  automatic migration, 0.6.5)*, settings/label reorganisation, any auth-store or on-disk-format
  changes, the backups consolidation, and the config-schema unification (SM042).
  Deliverable of the decision: a compatibility policy (what "breaking" means, the
  deprecation window, the migration-note contract) - a good ADR. Until then,
  breaking changes are cheap; after it, they are expensive, so sequence
  accordingly.
- **WebDAV as a plugin (vs core Services)** - WebDAV publishing is currently a
  core feature (now grouped under "Services" in Site settings). Consider whether
  it belongs as an opt-in plugin instead - lazysite-dav.pl is already a separate
  entry point gated by `webdav_enabled` + the `webdav` capability, so the move is
  plausible. Trade-off: a plugin is cleaner separation and lets a headless/API-only
  deployment drop the endpoint entirely, but WebDAV is deeply wired into the
  capability model and the partner-onboarding flow, so "plugin" must not mean
  second-class. Decide: keep as core-under-Services (done), or promote to a
  first-class plugin with the same trust model.
- **Plugin packaging / separation** - split plugins from the core tree so they
  can be added, removed, or uploaded independently: a plugin becomes a
  self-describing unit installed/uploaded like a theme, rather than living in the
  core checkout. Includes documenting the plugin interface so new plugins are
  simple to implement.
- **Status page** - collect monitoring data into JSON files, render it on screen,
  and derive a current-status view (meta information) from it.
- **XMPP notifications - future slices** - SM136 shipped the core (0.6.3);
  remaining ideas: per-user recipient choice and per-event subscriptions.
- **Live-chat plugin (XMPP bot)** - an on-site chat widget backed by an XMPP bot
  (reuses the existing XMPP integration).
- **Calendar-booking plugin** - filed as [[SM1544]] (a booking request is a form handler and a standard ICS). Bookable time slots with availability, producing
  a booking record (ties to the forms + notifications stack).
- **Image optimiser (Files)** - a file-manager tool to resize images or apply
  other transforms (ImageMagick or similar backend).
- **Group-of-groups inheritance** - a group can inherit another group's
  capabilities, with recursion protection.
- **E-commerce via Odoo** - products, prices, and sales sourced from Odoo's
  e-commerce API; an on-site basket creates a sales order through that API. No
  local product/price store - Odoo is the source of truth.
- **Passkey auth extension** - WebAuthn / passkey login delivered as an auth
  plugin.
- **External authentication integration** - authenticate against an external
  identity provider instead of (or alongside) the built-in user store: LDAP /
  Active Directory direct bind, and OAuth 2.0 / OIDC as a *consumer* (SSO login
  where lazysite is the relying party). The driver is customers who **already run
  an auth server** and want their existing staff accounts used rather than
  provisioning separate lazysite users. Covers **both audiences**:
    - **Back-end / manager users** (operators, editors, admins) signing in to
      `/manager` through the client's IdP - so a customer's IT staff manage the
      site with their corporate SSO. This means an external identity CAN hold
      manager access: the external group/claim maps onto a lazysite group, and
      the group's capabilities (including `ui`) decide what they may do. Group
      membership stays the authorisation source of truth (SM095); the IdP just
      supplies identity + group claims.
    - **Front-end users** - site visitors authenticating for auth-protected
      content, mapped to content-only roles.
  Two integration paths, don't conflate them:
    - **Proxy-based SSO is largely already supported.** Access managers that
      front the site as a forward/auth proxy - LemonLDAP::NG, Authentik
      (forward-auth), oauth2-proxy, Authelia - just need to set the trusted
      `X-Remote-User` / `X-Remote-Groups` / `X-Remote-Email` headers that the
      existing auth-proxy trust model already consumes (see the SECURITY threat
      model: the edge must strip client-supplied copies). The work here is
      mostly a documented recipe per product + mapping the IdP's group claim onto
      lazysite groups (which carry the capabilities), not new engine code.
      Confirm the manager (`ui`) path honours proxy-supplied identity, not just
      the content path.
    - **Direct integration is the new build** - an **auth plugin** (same shape as
      the planned Passkey/WebAuthn extension) that lazysite calls itself: an LDAP
      bind against a configured directory, and an OIDC login flow (authorization
      code + PKCE) where lazysite is the client. Reuse the OAuth machinery that
      already exists for the MCP connector *as a provider* (lazysite-oauth.pl),
      but note the direction is reversed (consumer, not provider). Open
      questions: local-account provisioning / just-in-time creation on first
      external login, external-group/claim -> lazysite-group mapping (the hinge
      for both manager and content access), whether built-in and external users
      coexist (mixed mode) or external replaces the local store, and account
      lifecycle when the IdP disables a user.
- **Database plugin** - SUPERSEDED by [[SM410]] (typed data layer, audited
  2026-08-19). The sketch's per-visitor schemas (session, profile, basket) are
  what the settled boundary excludes; its TT read/write idea survives as the
  `db:` binding and `writable=` declaration with the trust direction fixed.
- **AI-filter plugin** - send data plus an instruction to an AI vendor
  (selectable vendor + dev key in settings) for form review, moderation, and
  other transform tasks.
- **Search improvements** - feed both the auto-index and a manual index; log
  failed searches to a file for review.
- **A/B (C…) testing for alternative content / themes** - serve variants of a
  page (or the active theme/layout) to different visitors and measure which
  performs better. Needs: a way to define variants (alternative `.md` bodies or
  front-matter, or an alternative theme/layout), a deterministic assignment
  (sticky per visitor - a cookie or a hash of the network-level visitor token so
  a given visitor stays on one variant), an even/weighted split, and outcome
  measurement wired to the existing visitor-stats plugin (per-variant page views,
  and ideally a goal event). Open questions: variant definition (sidecar files vs
  front-matter blocks vs a plugin), how it interacts with the HTML cache (variant
  key must be part of the cache key), and whether goals are just page-reach or
  need form/He conversion events. Content variants and theme/layout variants may
  be two phases of one feature.
- **Unified credential/grant revocation (incl. OAuth)** - "Reset credential"
  revokes an account's static bearer without disabling it, and removing the
  account from a group revokes a capability grant - both already work. Gap: an
  active OAuth-connected MCP session holds its own access token (expires ~hourly,
  refreshes), so revoking the static credential does not immediately kill an OAuth
  connector. Add a single "Revoke all access" that also invalidates the account's
  OAuth grants/refresh tokens, for a clean immediate cut-off.
- **Upstream lazysite relationship (federation)** - a downstream lazysite
  instance holds an account/relationship *on an upstream lazysite* (the project's
  own hosted instance), established once and then reused as a two-way channel.
  This is the substrate two features below share, so scope the relationship first:
  identity + credential for the upstream link, what it is trusted to do, and how
  it is revoked. Distinct from a partner/agent connecting to a site - here one
  lazysite is a client of another.
    - **Feedback cascade (connector -> site -> upstream).** Connectors already
      submit feedback via the MCP `submit_feedback` tool, logged locally under
      `lazysite/feedback/` (see `_submit_feedback`). Extend it into a cascade: a
      manager reviews the accumulated local feedback, packages a selection, and
      forwards it over the upstream relationship to lazysite's own feedback
      endpoint - so feedback flows agent -> site -> project. Needs: a manager
      review/curate UI over the feedback dir, a package/redact step (strip
      site-private detail), and the upstream submit (requires the relationship
      above). Default to manual submit, not automatic.
    - **Onboarding request endpoint (approval-queue plugin, default OFF).**
      Instead of an operator only *issuing* accounts, expose an **unauthenticated
      request endpoint** where an agent or a downstream lazysite can *request*
      onboarding; the request lands in a **queue** for a holder of the
      user-management capability to approve or reject. A separate api/mcp endpoint
      that serves ONLY onboarding requests (nothing else reachable pre-approval),
      shipped as an **onboarding plugin switched on/off, default off**. At
      approval the manager selects the **group** the new account joins (which
      decides its capabilities, SM095) and, for a lazysite requester, establishes
      the relationship above - after which the same channel can deliver **update
      notices** downstream (reuse the notices store). Heavy on security and
      controls: strong rate limiting + abuse protection on an anonymous endpoint,
      captcha/proof-of-work or invite token option, request expiry, a hard cap on
      the queue, no information leak about existing accounts, full audit of every
      request/approve/reject, and a clear default-off posture. Relates to the
      existing pairing-key onboarding (SM124) and multi-tenant work (SM075).
- **The release gate on the build machine** - filed as [[SM1545]] (the gate runs on aidev-lzs-build-1; ai-dev checks the receipt and builds).
- **An Odoo binding carries a request secret** - filed as [[SM1546]] (a binding's secrets reach only perform(); a returned secret goes only to its requester; accepted 6 December 2026).
- **The docker image serves a site as shipped** - filed as [[SM1547]] (BOOM Lab's seven findings on the 0.17.13 image, with a smoke test; accepted 6 December 2026).
- **Each run records each test file's result and time** - filed as [[SM1548]] (the evidence for pruning and tiering; accepted 7 December 2026).
- **Prune the suite by unique coverage** - filed as [[SM1549]] (per-file coverage on the build machine; candidates listed for the release manager; accepted 7 December 2026).
- **A branch runs the tests its change reaches** - filed as [[SM1550]] (selected tests at handoff; the full suite nightly and at the gate; accepted 7 December 2026).
- **Fewer, truer tests where the faults are** - filed as [[SM1551]] (the target: load, soak and production-shape smoke tests on HPS; accepted 7 December 2026).
  - **Every shipped program answers when run as deployed** - filed as [[SM1554]] (SM1551 part 1: install to a scratch root, each CGI as the web server runs it, each tool in its plain form; a page, a static file and an API answer).
  - **A load and soak tier on the build machine** - filed as [[SM1555]] (SM1551 part 2: concurrent requests, TERMs, restarts and timeouts for a bounded time; lost, wrong, leaked).
  - **The deb installs and serves on a clean VM** - filed as [[SM1556]] (SM1551 part 3: a fresh lab VM, apt install, the three answers, nightly and before a cut).
  - **Faults found per CPU-hour, each month** - filed as [[SM1557]] (SM1551 part 4: per tier, from the test history and a "caught by" field in the issue record).
  - **Retire the unit tests the real boundary proves** - filed as [[SM1558]] (SM1551 part 5: area by area from the coverage ranking and the release manager's list).
- **Identity costs about 200 ms on every signed-in request** - filed as [[SM1552]] (ascenta's measurements on 0.17.13: identity on every signed-in request, static files included, and 280 ms in the Odoo endpoint outside the call).
- **An anonymous write leaves no join in any site record** - filed as [[SM1553]] (ascenta's feedback send on 0.17.13 joined to visitor, address and account from site files; reproduce with SM1395's anonymous: 1, then the access log and the timing join).
- **A kept page is served while it re-renders** - filed as [[SM1559]] (BOOM Lab, 0.17.13, measured: a visitor during a re-render starts a second render, p90 11.7 s; and a render whose Odoo read fails is kept and served empty. One render per kept page at a time, and keep the last good copy).
- **A relayed endpoint keeps the pool's PERL5LIB** - filed as [[SM1561]] (BOOM Lab, 0.17.13 container: the pool relays the Odoo endpoint as a fresh perl with the request's environment alone, so odoo_packs on PERL5LIB are lost and a site's operations are refused; the dev server passes it).
- **The ads briefs need attribution, dedup, acknowledgement values, events, a conversion connector and a per-site upload limit** - filed as [[SM1565]] (site agent, 17 November 2026: six requests D1-D6 from the ODCC and Cloudient ads briefs; D1 first-party attribution on every submission blocks their first phase; D6 the upload limit as a site setting, asked by the owner).
- **The bad-URL blocker counts a .php backup and the .kube/config probe** - filed as [[SM1566]] (0.17.3 edge walk: /wp-config.php.bak and /.kube/config never counted while /.env.bak was; main does not match the first and does match the second, whose miss on edge is unexplained).
- **The Odoo in-process path hands OOM the session's identity** - filed as [[SM1567]] (boom 0.50: a session read skips get_session_info when told who the session is; two of boom's three asks landed as n973 and n988; this one needs a ruling first, as ruling 273 stores no identity).
- **An app's static assets answer HEAD, are compressed, and can carry an import map** - filed as [[SM1568]] (BOOM Lab wall-2: HEAD on an existing asset answers 404, a 1.47 MB module is sent uncompressed, and an inline import map needs a hash or nonce under an enforced CSP).
- **The deb recommends the search index's JSON::Escape plugin** - filed as [[SM1562]] (build machine, t/smoke/02: lazysite-common does not name libtemplate-plugin-json-escape-perl, which install.pl warns about; without it /search-index answers its raw template).
- **An api: page with a template error is not answered 200** - filed as [[SM1563]] (build machine, t/smoke/02: the raw-body fallback answers an api: page 200 with a JSON content type and template source; a 500 with a short body, ordinary pages unchanged).
- **A site waiting its turn to start is started and answered under load** - filed as [[SM1569]] (t/tools/810 on both build machines, 9 December 2026: two of four sites queued behind LAZYSITE_MAX_STARTS never started in 25 s, a request to an idled site could not connect, and the test hides that connect failure as an empty answer).
- **The install guide's nginx path ends in a site the health check refuses** - filed as [[SM1570]] (SM1556's deb-smoke, clean debian:13: provision as the site user exits 4, the stores siteuser:siteuser and the CGI www-data; usermod plus `lazysite check --fix` as root made it serve).
- **The packaged vhost tools cannot find their modules** - filed as [[SM1571]] (SM1556's deb-smoke: /usr/bin/lazysite-nginx-vhost looks in /usr/lib and the system @INC, the deb puts lib in /usr/share/lazysite; Can't locate Lazysite/DomainRewrites.pm).
- **The build runs in lazysite's own image on the container host** - filed as [[SM1560]] (the suite, gate, coverage, bench and soak run inside a build image on aidev-ctr-1, built there; a new tool is a Dockerfile line, not a machine remake).
- **Retention keeps the newest snapshot taken in the same second** - filed as [[SM1564]] (build image, t/unit/manager/64: retention ordered by whole-second mtime, so snapshots of one second tied and directory order could expire the one just taken; it orders by the sub-second mtime, then the name).
- **An upgrade leaves the generated registries at the earlier release's output** - filed as [[SM1683]] (edge test of 0.17.23, 29 December 2026: the upgrade drops rendered .html and no registry output, which rebuild after four hours or a clear; four sightings beside it).
- **The public tools leave out a page named with a space and list one named with an ampersand that they refuse** - filed as [[SM1684]] (edge test of 0.17.23: search keeps an address with no whitespace, the read tool takes only letters, digits and `_ ~ . / -`).
- **Encoded and doubled-slash spellings of the engine tree answer 403 behind a real Apache** - filed as [[SM1685]] (edge test of 0.17.23: the Hestia nginx and Apache templates deny the tree before the front door; SM1638's 404 was measured on the one-rule templates).
- **The public switch and its hourly limits have no setter but the conf file** - filed as [[SM1686]] (edge test of 0.17.23: in no key list or manager page; whether the manager may set it is the owner's to rule, two positions set out).
- **The search index gives every front-matter key of a listed page where the Markdown source withholds them** - filed as [[SM1687]] (edge test of 0.17.23: the scan behind /search-index applies no private list; the source gives five keys; any visitor can read the index).
- **The Odoo endpoint's binding answers carry no Server-Timing header** - filed as [[SM1688]] (BOOM Lab rig, 0.17.19: the endpoint writes the header behind the shared gate; the basket's call phase has no oomd or in-process word).
- **An uploaded image is kept at a size fit for its use, and the original is kept** - filed as [[SM1689]] (sites agent, asked by the owner: a news site served 5.6 GB with icons stored at megabytes; the choices to settle first are listed, nothing is designed).
- **A holder of manage_users can do account work in the manager and its agent can do none of it over a token** - filed as [[SM1691]] (sites agent, relaying a site owner, to be confirmed: the account actions are served over a cookie session only, no MCP tool reads one account, and no command of the account tool shows an address; what an agent may do is the owner's to rule, nothing is designed).
- **Forgot password gives an account with no email address the same answer as an unknown one, so its owner cannot recover it** - filed as [[SM1692]] (sites agent, relaying a site owner, to be confirmed: the reset answers it as an unknown name and only the log and audit say so; the disclosure, the request and the approver's action are the owner's to rule, nothing is designed).
- **A site answers 500 while it is upgraded** - filed as [[SM1693]] (owner, 29 December 2026: a visitor saw a 500 during a per-site Hestia upgrade to 0.17.23; the deploy holds no request and shows no page while engine files are replaced one by one and the pool restarts; wait or page, the longest wait, the page and the templates are the owner's to rule).
- **A per-domain statistics request recounts the whole raw log every time, and every answer carries the 5,000-event sample** - filed as [[SM1694]] (sites agent, measured on 0.17.23: 37 to 39 s on a multi-domain instance; confirmed in the code that a domain-scoped window reads every raw log file from offset 0 with no budget and keeps nothing, and that no parameter turns the event sample off; whether the sample becomes opt-in and any retention of a per-domain store are the owner's to rule, nothing is built).
- **The engine answers its ordinary not-found page for the engine tree** - filed as [[SM1695]] (found by the independent check of SM1685, ruled by the owner on 30 December 2026, "Yes, site's 404 page": a request for the tree that reaches the processor answers a plain 403 from forbidden() and a missing page answers the site's 404; nothing is served either way, nothing is built).
- **--all names the live sites it skips** - filed as [[SM1696]] (found while building SM1682, ruled by the owner on 30 December 2026, "Name them, skip them": migrate-engine-tree --all reads the registry only and upgrade --all adds the Hestia-listed sites; neither names a live site left out; the discovery on a host without Hestia and the registering command are open, nothing is built).
- **The data endpoint filters on an indexed field and counts per value** - filed as [[SM1713]] (sites agent, measured on 0.17.23: a post's comments cost every comment read in 500-row pages, about 600 KB and 1.2 s each; field=value and a count per value, honouring where: and the read rule; ruled by the owner on 30 December 2026 to wait until after the 0.18.0 stable, kept; nothing is designed).
- **A security key is a second factor after the password** - filed as [[SM1715]] (sites agent, with the owner's "Yes, before the stable" on 30 December 2026: after a correct password the sign-in asks for a key and accepts a touch, beside TOTP; enrolment, list, remove and recovery as TOTP's; ruling 198 stands; a design with its decision points goes to the owner before the build; nothing is built).
- **The two-factor set-up component works in steps** - filed as [[SM1716]] (sites agent, relaying the owner, with "Yes, before the stable" on 30 December 2026: recovery codes only after the code is confirmed, one password box, a heading with a state-led action; the wait is SM1699; nothing is built).
- **An agent can find the tool for a task** - filed as [[SM1717]] (sites agent, at the owner's request; "Recipes and start-here now" on 30 December 2026: task-led recipes and one first step before the 0.18.0 stable; the find search, a new-for-agents list and added_in after it, kept; nothing is built).
- **The store files are decoded by a faster decoder where one is installed** - filed as [[SM1718]] (from the SM1699 investigation; agreed by the owner on 30 December 2026 for store files only and after the 0.18.0 stable: JSON::PP stays for request bodies and where no XS decoder is installed; the decoder and the proof of equal answers are unread, nothing is built).
- **A site's own feed page is counted in the statistics** - filed as [[SM1720]] (sites agent, at the owner's request, 30 December 2026: a feed served from a site page has thousands of requests a day and none in the statistics; a count per feed path with its status split, the aggregators' subscriber figures per day, and a line in the briefing; planned before the 0.18.0 stable, nothing is built).
- **One site's busy pool does not slow the other sites on the host** - filed as [[SM1722]] (sites agent, with the owner's ruling of 30 December 2026 that a faulty site is slow or fails fast on its own: a crawler held one pool at its quota and every site on the web server took about 20 s; the templates give ProxyTimeout 150 and no bound per site, and a page request waiting for a worker is never refused; five asks, the first two proposed before the 0.18.0 stable; the order and four points are the owner's to rule, nothing is built).
- **A read verb of the users tool writes the group stores without the lock** - filed as [[SM1724]] (found by reading while building SM1699: nine read verbs can reach a migration write of the group stores and hold no lock; no lost write is reproduced, nothing is built).
- **A form pattern means the same to the server as to the browser** - filed as [[SM1723]] (from the independent checks of SM1706; ruled by the owner on 30 December 2026, "Time limit now, rest later": a time limit on a pattern match in the form handler before the 0.18.0 stable; the differences of meaning between the browser's and Perl's regular expressions, for `\s`, `\w`, `\d`, `\b`, newer Unicode and surrogate pairs, after it; nothing is built).
- **check --fix does not change the mode of a symlink's target** - filed as [[SM1725]] (from the independent check of SM1698: a declared directory that is a symlink has its target's mode changed by `check --fix`; SM1698 closes it for the passkey challenge directory, the others are as before, by reading; nothing is built).


## Notes

- **Managers-create-sub-users gotcha** (was "Open"): resolved by SM095's explicit
  model - `create_sub_users` is a per-group capability, granted deliberately, not
  implied by manager membership. The Users/Groups UI makes it visible.
- The `manager_groups` config field was removed from the Config page (0.5.31):
  Manager-UI access is the `ui` channel capability on a group, and only
  `lazysite-admins` (which already has `ui`) needs it across sites. `manager_groups`
  remains a backend-only fallback in `lazysite.conf` (preserved on config save;
  set it there if ever needed) - it is just no longer edited in the UI.
- Every issue from the live Claude.ai / ChatGPT connector reviews (UTF-8,
  front-matter quotes, multi-word `select:`, fenced-div Markdown, tool discovery,
  in-channel verify, etc.) is closed as of 0.4.16.
- 0.4.54-0.4.57 (not SM-tracked): `?v=<version>` asset cache-buster; blank-editor
  fix (auth-sync injected before the real `</body>`, with regression test); nginx
  reload on deploy made opt-in (`LAZYSITE_RELOAD_NGINX`).
- 0.4.58-0.4.67 (not SM-tracked): **Appearance page** (manager "Themes" renamed;
  active layout/theme switcher moved off Config; manager nav/title naming
  standardised); **per-layout install/delete** from a manifest catalogue over the
  UI, control API and MCP (`layout-install`/`layout-delete`/`layouts-manifest`,
  `install_layout(update:true)`); **stats v2** (see SM083); **content components
  (D035)** - layout-owned `components/*.tt` invoked from Markdown via fenced
  `::: name` blocks or front-matter `sections:`, plus a `markdown` TT filter
  (bundled into the layout zip and installed on a site).
- 0.5.26-0.5.28 (not SM-tracked): the manager admin bar sits in normal flow (no
  longer overlaps a theme's sticky header); the login form is theme-token adaptive.
- New partner-build reports land in `lazysite-sites/reports/` and refresh SM080.
