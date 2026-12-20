---
id: SM1600
title: "SM1600: a restore onto a new domain leaves site_name and site_url naming the old host"
subtitle: "`--restore-full ... --domain NEW` appends `domain: NEW` to lazysite.conf and leaves `site_name` and `site_url` naming the old host. `lazysite-sites move` in the container renames them; the restore does not."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-19
raised-by: "the lazysite testing agent, gate 1 (the restore rehearsal) on 0.17.17, lab machine lazysite-dev-1, 19 December 2026"
area: install
status-note: "SHIPPED (next release) - --restore-full --domain NEW runs the verb lazysite-sites move runs (site-move.pl rehost; as root, after ownership is aligned, as the docroot's owner, uid dropped incl. saved uid): site_name and site_url naming the old host become NEW, others are left, and the restore says what changed. One implementation, both routes. Tests: tools/1020."
---

# What happens

On both the package route and the tarball route of gate 1, after `--restore-full BACKUP --domain g1deb-restored.test` (and `g2tar-restored.test`), `lazysite.conf` held:

- `site_name: g1deb.test`
- `site_url: ${REQUEST_SCHEME}://g1deb.test`
- a new last line `domain: g1deb-restored.test`

`lazysite-sites move` (container README) rewrites `site_name` and `site_url` where they name the old host.

# What is asked

1. A restore with `--domain` that differs from the backup's domain rewrites `site_name` and `site_url` where they name the old host, as the container's move does, and says what it rewrote. A value that does not name the old host is left alone.
2. One implementation for both: the restore and `lazysite-sites move` use the same helper.
3. Tests for both routes.

# Order

A fix; small.

Logs and scripts: `/srv/projects/lazysite/testing/tmp/gate1/`; the reports are archived in the dev inbox, 2026-12-19-from-testing-gate-1-route-*.md.
