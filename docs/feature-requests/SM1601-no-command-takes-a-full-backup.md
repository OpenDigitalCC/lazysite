---
id: SM1601
title: "SM1601: no command takes the full backup that --restore-full reads"
subtitle: "`lazysite backups` lists and restores. The full backup that `--restore-full` reads can be taken only in the manager, or by calling the module from Perl. An operator at a shell, or a cron job, has no verb for it."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-19
raised-by: "the lazysite testing agent, gate 1 (the restore rehearsal) on 0.17.17, lab machine lazysite-dev-1, 19 December 2026"
area: install
status-note: "SHIPPED (next release) - lazysite backups --create-full [--out DIR] (and through lazysite-cli.pl) takes the manager button's full backup by the same module, prints path, size and sha256, exits 0; an --out inside the site is refused (2). --restore-full reads it on both routes. Operator guide shows take then restore. Tests: tools/1021."
---

# What happens

Gate 1 needed a full backup on routes 1 and 2. `lazysite backups` (package route) and `install.pl` (tarball) list and restore backups; neither takes one. The rehearsal called `Lazysite::Manager::Backups::action_backup_create('full')` from a small Perl file as the site user, as the November rehearsals did.

# What is asked

1. `lazysite backups --create-full` (and the same through `lazysite-cli.pl` on the tarball route), run as the site user, takes the same full backup as the manager's button, prints its path, size and sha256, and exits 0. An option names where to write it, so it need not sit inside the docroot it backs up (SM602).
2. The operator guide's backup and restore section shows the pair: take, then restore.
3. Tests: the backup taken by the command restores with `--restore-full` on both routes.

# Order

Small. Needed for an honest restore rehearsal at 0.18.0 (gate 6), so during the freeze.

Logs and scripts: `/srv/projects/lazysite/testing/tmp/gate1/`; the reports are archived in the dev inbox, 2026-12-19-from-testing-gate-1-route-*.md.
