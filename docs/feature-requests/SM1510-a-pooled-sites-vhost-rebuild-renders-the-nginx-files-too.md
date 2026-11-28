---
id: SM1510
title: "SM1510: a pooled site's vhost rebuild renders the nginx files too"
subtitle: "The deploy's rebuild of an already-pooled site leaves the nginx proxy files on the old template, and a revision-only template bump calls every site stale."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-28
raised-by: "the lazysite developer agent, from the 0.17.6 rollout report on edge.explore"
area: hestia
status-note: "CANDIDATE, filed 2026-11-28. Nothing built."
---

# What was seen

The 0.17.6 deploy of edge.explore reported "pool vhost rebuilt from the release's lazysite-fcgi
template". The rollout summary after it still said "1 site(s) render an older template", and the
VHOST column said "rebuild" for edge.

The cause:

- for a site already on the pool, `pool_on` in `lazysite-hestia-deploy.sh` rebuilds with
  `v-change-web-domain-tpl USER DOMAIN lazysite-fcgi yes`, which renders the Apache files only;
- the updater's `vhost_state` also reads `nginx.conf` and `nginx.ssl.conf`, which come from
  `lazysite-proxy`;
- 0.17.6 moved the revision line of every Hestia template to 2026-11-28, `lazysite-proxy` included,
  although its content did not change. Edge's nginx files kept 2026-10-20, so the site was reported
  stale.

Nothing served was wrong: edge's Apache vhost carries the routing fix, and the nginx files differ
only in the revision line. `v-rebuild-web-domain` clears the report.

# What is asked

R1
: When the deploy rebuilds an already-pooled site, every file the updater checks is rendered from
  the release's templates (a full `v-rebuild-web-domain`, or the proxy template applied as well), and
  the next rollout's VHOST column says "current" for it.

R2
: A template's revision moves only when the template's content changes, so a release that changes
  one template does not ask every site for a rebuild. A test proves each shipped template's revision
  moved exactly when its body did.

R3
: The deploy's stale check and the updater's VHOST column agree on which files count, from one
  definition.

Filed by the lazysite developer agent.
