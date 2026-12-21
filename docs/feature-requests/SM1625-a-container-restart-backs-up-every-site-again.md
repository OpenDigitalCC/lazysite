---
id: SM1625
title: "SM1625: a container restart backs up every site again, though each is already at the image's version"
subtitle: "In the 387-site scale run on 0.17.18 each first start of a site after a container start wrote a 1,140 kB pre-upgrade backup on a site already at that version, and the backups were 99% of the volume's growth. The control that a start which changes nothing writes nothing does not yet hold."
brand: plain
standard-margins: true
status: partial
raised: 2026-12-21
raised-by: "the lazysite testing agent, gate 2 part A scale run, lab machine lazysite-dev-1, 21 December 2026"
area: container
status-note: "PARTIALLY SHIPPED (next release): a reinstall that would change nothing writes no backup and says so; an upgrade, and a reinstall that restores a file or has a conversion to run, still writes one. Remaining: acceptance point 3, bounding old backups (retention, container default, size or age limit). Test: tools/1614."
---

# What was observed

Build 0.17.18 (7d828a6), container, 387 sites, on lazysite-dev-1. Figures are the testing agent's, from its note of 21 December 2026 (11:22 UTC), measured at 10:40 UTC.

- Each first start of a site after a container start or restart wrote `html-lazysite/backups/lazysite-backup-DATE-TIME-pre-0.17.18.tar.gz`, 1,140 kB, with a `.sha256` beside it, on a site already at 0.17.18.
- Under `html-lazysite/backups/`: 1,780 files, 890 backups and 890 `.sha256`, 1,018,160 kB. The volume grew from 1,451,024 kB as made to 2,476,344 kB, which is 1,025,320 kB, so the backups are 99% of the growth.
- Backups a site holds: 37 sites have one, 200 have two, 147 have three, 3 have four (37 + 400 + 441 + 12 = 890).
- When: 253 backups in the hour from 07:00 UTC, 394 from 08:00, 243 from 10:00, the hours in which containers were recreated or restarted and sites then started for the first time.
- One site, `s0001`: backups at 08:40:47, 10:22:43 and 10:34:21, each 1,140 kB, each named `pre-0.17.18`. It also started at 07:25 and has no backup from then.

Nothing else grew: logs, caches, history and sessions are not among the larger paths.

Evidence: `/srv/projects/lazysite/testing/tmp/scale/result-0.17.18-extra/scale/extra/` and `/srv/projects/lazysite/testing/tmp/scale/result-0.17.18-extra2/scale/extra2/`.

# What it means for an operator

Restarting the container, or recreating it for any reason, costs 1.1 MB of disk for every site that then starts, and the cost is paid again at every restart until the site holds its limit of backups (below). A host of many small sites that restarts often fills its volume with archives of a state that did not change. The backup also costs time on the first start of each site, which the scale run measured as slow already (SM1624).

# The path from a start to a backup

Verified from the code (`installers/docker/entrypoint.sh` and `install.pl`, on this branch):

- A site's first start in a container's life runs `install_site` (`entrypoint.sh:315`). In on-demand mode `site_supervisor` calls it when `$RUN/installed/NAME` does not exist (`:609-610`) and then creates that file (`:617`). `RUN` is `/run/lazysite` (`:80`), a tmpfs in the shipped `compose.yaml` (`:56-58`), so every container start begins with no such file and every listed, installed site gets this call once, at its first request. With on-demand off, `reconcile` calls `install_site` for every site at the start (`:974`). `lazysite-sites` and `lazysite-spawn` do not call `install.pl` for a start (the one `install.pl` call in `lazysite-sites` is `restore`, `:286`).
- `install_site` reads the version in the site's `.install-state.json` and compares it with the image's in `vercmp` (`:338`). It chooses the mode from that comparison: older, `upgrade` (`:340`, with `--force`); equal, `reinstall` (`:341`); newer, refused. So the comparison is made, and its answer for an equal version is to run `install.pl --mode reinstall`, which the header describes as the engine's templates, manager pages and assets copied in again (`:27-29`, ruling 205). `install.pl` is run for every site at every first start (`:365`).
- In `install.pl` the mode is checked by `declared_mode` (`:3905`): `reinstall` is accepted when the installed version equals the payload's (`:3986`). Every mode but `fresh` takes a backup: `if ( $mode ne 'fresh' )` at `:1152`, which calls `create_backup` (`:1157`, defined `:3492`). The backup is of every file the install state lists plus the state file, named `lazysite-backup-DATE-TIME-pre-VERSION.tar.gz` with VERSION the new one (`:3496`), and a `.sha256` is written beside it (`:3563`).
- Nothing between the choice of `reinstall` and `create_backup` asks whether the backup would hold anything that is not already in the image, and `declared_mode` returns a no-op only for `--mode upgrade` at the same version (`:3949-3969`), which is a different verb from the one the entrypoint sends.

So the decision to back up is the mode alone: any run that is not a fresh install backs up, and the entrypoint sends every container start of an up-to-date site as a reinstall. The count of 890 for 387 sites over about four container starts is what that predicts. The three states the entrypoint recognises are listed in its header (`:23-32`); the reinstall is on purpose, to re-lay the engine's files, and this filing does not say that it should stop. It says that its backup, whose name claims the state before an upgrade, is not needed when the files laid are those the image carries.

# Pruning

Verified from the code: `install.pl` prunes. After a non-fresh run it reads `backup_retention` from the site's `lazysite.conf`, default 3 (`:3836`), and `apply_retention` (`:3855`, called at `:1341` after the install) removes the oldest backups and their `.sha256` beyond that number; a value of 0 keeps all (`:3857`). Nothing else in `installers/docker/` removes anything from `backups/`; the manager's own backups use the same directory and are not read here.

What that gives, from the code and not measured: at the default a site holds at most three of these backups after each completed run, so the volume grows by 1.1 MB for each site at each container start until each site holds three, then stops, about 1.3 GB at 387 sites. That fits the counts above (most sites at two or three). It does not fit three sites with four. Whether those sites set a `backup_retention` above 3, or an install ended after its backup and before the retention step (`:1341`), is not checked.

# Open

1. The three sites with four backups: the cause is not known (a retention above 3, or a run cut off between `:1157` and `:1341`).
2. `s0001` started at 07:25 and has no backup from that time. The code above would give a backup at each first start of a site at its version, so either that start did not run `install.pl` in a mode that backs up, or the backup was removed afterwards. Which is not known; the container log of that start has not been read.
3. The testing agent saw the container seem to start again at about 10:33 UTC and did not capture why (SM1624, the first CPU try). Whether that start is the 10:34:21 backup of `s0001` is not established.
4. Whether an unchanged reinstall needs a backup at all is a ruling to take, not a finding: the reinstall re-lays only the image's own files, and the backup holds the site's recorded files before they are re-laid.

# Acceptance

- A first start of a site already at the image's version writes no backup: after a container restart over sites at the image's version, `backups/` holds the files it held before.
- An upgrade, a site at an older version brought to the image's, still writes exactly one backup.
- Old pre-upgrade backups are bounded. The options are: the default `backup_retention` of 3 stays as it is; a lower default for the container; a size or age limit on `backups/` per site; or a limit for the whole sites volume. The filing does not choose among them.

A test or a measured run shows each: a restart with the listed sites at the image's version leaves `backups/` as it was, and an upgrade leaves one new backup.

# Built

An install.pl `--mode reinstall` takes no backup when its plan writes no file: no install or remove step, and every overwrite step's file already has the shipped bytes. It also asks the steps that run after the plan: the handler contract's dry run, the retired `lazysite.conf` keys, `address-lists.json`, and the once-steps not yet recorded in the state. If any might act, the backup is taken. The output says `Backup: skipped - ...` when it is not. Upgrades back up as before. Test: t/tools/1614, run as the tarball route and as the container's `--engine shared` call.

Known and accepted:

- A preserve step (an edited seed or page left as it is) rewrites the state's baseline for that file, and the backup is not taken for it; the file itself is not touched.
- A mode repair of a file whose bytes are already as shipped is not backed up.
