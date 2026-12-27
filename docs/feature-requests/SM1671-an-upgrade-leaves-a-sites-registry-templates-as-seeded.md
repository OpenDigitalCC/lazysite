---
id: SM1671
title: "SM1671: an upgrade leaves a site's registry templates as they were seeded"
subtitle: "A registry template is laid only when the site has none, so a site seeded from an earlier release never receives a later release's changes to `llms.txt`, the sitemap or the feeds."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - seen by the testing agent on the edge site on 27 December 2026 before the upgrade to 0.17.22, and confirmed in the Hestia installer by the dev agent. SM1665 and SM1669 change the four starter registry templates; an upgraded site keeps its older copies and shows none of it. The other installers were not read."
raised: 2026-12-27
raised-by: "the lazysite testing agent, from the edge site, 27 December 2026"
area: installers
---

# What was seen

On 27 December 2026 the edge site, on 0.17.20, served an `llms.txt` with the text of an earlier release ("(SM825)", "documentation and site pages") and a sitemap with no `<lastmod>`. The testing agent read the changelog entries for SM1665 and SM1669, which say a site with its own template keeps it, and concluded that the upgrade to 0.17.22 would change neither file on edge.

# What the code on main shows (db75a9223)

- `installers/hestia/install-hestia.sh` (lines 119-126) lays each `starter/lazysite/templates/registries/*.tt` into the site's `lazysite/templates/registries/` only when no file of that name is there.
- So a registry template is the site's own from the first install, whether or not anyone has changed it. Nothing records that a copy is the unchanged seed of an earlier release.
- SM1665 (`<lastmod>`, dates and authors in `llms.txt`) and SM1669 (cleaned titles and descriptions, escaped addresses, the feeds' escaping, `src_link`) change `llms.txt.tt`, `sitemap.xml.tt`, `feed.rss.tt` and `feed.atom.tt`. The engine sets the new page fields on every site; a template seeded earlier does not write them.

The effect: on an upgraded site the faults SM1669 closes stay open (a title can close an `llms.txt` link, an `&` in a file name gives a sitemap or a feed that does not parse), and SM1665's dates do not show.

# What is asked

1. An upgrade replaces a registry template the site has not changed with the release's own. A template the site has changed is kept, and the upgrade says so and names it.
2. To tell the two apart, the installer needs to know what each earlier release seeded: a list of the checksums of every shipped version of each template, or a record written at install time of what was laid. Which of the two is the design question.
3. `lazysite check` reports a registry template that differs from the release's own, so an operator can see that a site writes its registries from an older or a changed template.

# Not checked

- The Debian packages, the generic installer and the container: whether they seed registry templates the same way was not read.
- Whether the installer's existing record of the pages it lays (SM1630) can carry the templates.
- The edge site after the upgrade.

# Until this is built

An operator who wants the 0.17.22 registries on an upgraded site copies the four files from the release's `starter/lazysite/templates/registries/` over the site's own, when the site has not changed them.

# Related

- SM1665, SM1669 (the template changes), SM1630 (the installer puts back a page it left aside), SM1357 (the registries).
