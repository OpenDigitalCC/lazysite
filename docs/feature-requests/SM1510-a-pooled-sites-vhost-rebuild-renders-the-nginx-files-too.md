---
id: SM1510
title: "SM1510: a pooled site's vhost rebuild renders the nginx files too"
subtitle: "The deploy's rebuild of an already-pooled site leaves the nginx proxy files on the old template, and a revision-only template bump calls every site stale."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-28
raised-by: "the lazysite developer agent, from the 0.17.6 rollout report on edge.explore"
area: hestia
status-note: "SHIPPED (0.17.7): BUILT (PENDING, n888, 0.17.7): R1 v-rebuild-web-domain when the vhost is stale, also after the first switch; R3 one definition in lazysite-hestia-vhost.sh; R2 t/lint/135 per template, both directions, from 0.17.6; revisions not restored. t/tools/790, 793."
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

# What was built (n888, branch claude/n888-pool-vhost-rebuild)

The claims were checked against the code first: `pool_on` rebuilt an already-pooled site with
`v-change-web-domain-tpl ... lazysite-fcgi yes`; `pool_vhost_stale` read the two Apache files
against lazysite-fcgi's revision; `vhost_state` read all four files against one revision; the
column chose lazysite-fcgi's revision for a pooled site (from the pre-rollout `_POOLED` list) and
the summary loop passed the app template's to every site. All as filed.

R1
: A pooled site with a stale vhost is rebuilt with `v-rebuild-web-domain USER DOMAIN yes`, Hestia's
  own full rebuild. The site is already on `lazysite-fcgi`, so no template change is needed and the
  rebuild renders the Apache and the nginx files from the templates Hestia holds. The first switch to
  the pool (`v-change-web-domain-tpl`, Apache files only) now ends with the same stale check and the
  same rebuild, so a site coming from `lazysite-app` ends current too. `pool_routes` still follows.

R3
: `installers/hestia/lazysite-hestia-vhost.sh` (sourced by both scripts) holds `lzs_vhost_verdict`:
  the Apache files are read against the web template's revision, the nginx files (only when they carry
  the lazysite marker) against lazysite-proxy's. The deploy's `pool_vhost_stale` and the updater's
  `vhost_state` both call it. `vhost_state U D` picks the web revision from Hestia's registry (is the
  domain on `lazysite-fcgi` now), and the column and the summary line both call it with no revision of
  their own, so a site the rollout put on the pool is judged by what it now is.

R2
: Decision: the revisions 0.17.6 moved are NOT restored to 2026-10-20. Every site needs the
  lazysite-fcgi change anyway, and a rebuild renders from Hestia's installed copies, which the 0.17.6
  updater already refreshed to 2026-11-28 (a copy that is not older than the release's is kept): a
  restored proxy revision would make those sites' nginx files read as different from the template
  for ever, or force the check to compare by order. The test starts from 0.17.6. `t/lint/135` now
  holds each template's revision to its content in both directions against the latest tag (changed
  body, same revision; same body, moved revision) and holds the plain and SSL file of a template to
  one revision. The old assertion that all ten carry the same value is gone: a release that changes
  one template moves one revision.

Tests: t/tools/790 (stub Hestia: full rebuild for old nginx files, none for a current vhost, a
refused rebuild, the first switch), t/tools/793 (one verdict from both judges across a matrix, with
distinct revisions per template), t/tools/71 (VHOST column), t/lint/135.
