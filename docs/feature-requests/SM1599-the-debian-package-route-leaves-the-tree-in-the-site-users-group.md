---
id: SM1599
title: "SM1599: the Debian package route leaves a provisioned or restored tree in the site user's group, and the restored site answers 500"
subtitle: "On the package route, `lazysite provision` and `lazysite backups --restore-full` both leave every store in the site user's own group. The check fails 21 times, the CGI cannot read the auth secret, and the restored site answers 500. The READMEs say no adjustment is needed. The tarball route passes only because its parent folder was setgid to the serving group, a precondition no document names."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-19
raised-by: "the lazysite testing agent, gate 1 (the restore rehearsal) on 0.17.17, lab machine lazysite-dev-1, 19 December 2026"
area: install
status-note: "SHIPPED (next release) - provision and --restore-full give everything they lay the serving group and g+s on directories, whatever the parent; a site user outside the group is refused first with the usermod command. lazysite-assets remedy names its path. READMEs and guide updated. Tests: tools/1009, 1010."
---

# What happens

Route 1 of gate 1: `lazysite-common` and `lazysite-nginx` 0.17.17 with Debian's nginx and fcgiwrap, site user `g1site` (primary group `g1site`), site folder owned `g1site:g1site` 755.

- `sudo -u g1site -H lazysite provision ... --domain g1deb.test` returned 4: 21 failures, every store with group `g1site` where the check expects `www-data`.
- `lazysite check --fix` as the site user changed nothing and printed two root `chown -R g1site:www-data` commands. After them one failure stayed: "lazysite-assets group is g1site, expected www-data", whose printed remedy is the `chown` already run. In that state pages render, and the processor logs "cannot write cache tempfile ... Permission denied".
- What cleared it: `usermod -aG www-data g1site` and `chown -R g1site:www-data` on the whole docroot.
- The restore (`lazysite backups --restore-full ... --domain g1deb-restored.test`, `docs/OPERATOR.md` line 802), run with `g1site` already in `www-data`, left the whole tree `g1site:g1site` again: rc 4, and `GET /` 500 with "cannot read the auth secret ... Permission denied unix_user=www-data".

Route 2 (the tarball, `install.pl --mode provision ... --serving-group www-data`) passed provision and restore with 0 failures. Its parent folder was `g2site:www-data` mode 2775. So the installer does not set the group itself; the tree takes it from a setgid parent.

`debian/README.Debian` says of this route that "every file in the site tree carries the right ownership from the start - no chown-after repair pass", and `lazysite-nginx.README.Debian` that "the provisioned group/setgid layout needs no adjustment". Neither names a precondition. The operator guide says the restore "is the whole procedure ... the site then serves and passes `lazysite check`".

# What is asked

1. **The installer sets the serving group itself** on provision and on `--restore-full`, on both routes, whatever the parent folder's group and mode: every directory and store it lays gets the serving group (`--serving-group`, defaulting on the package route to the web server's group) and the setgid bit where the check expects it. Where the installer runs as the site user and the site user is not in the serving group, it stops before laying anything and says the one root command that fixes it (`usermod -aG`), rather than finishing with 21 failures.
2. **The check's remedy for `lazysite-assets`** names a command that clears it (the asset mirror is outside `public_html/lazysite`).
3. **The docs** (both READMEs, the operator guide's restore section) say what the installer needs of the site user, and stop claiming no adjustment is needed unless item 1 makes that true.
4. **Tests:** provision and restore under a non-setgid parent owned by the site user's own group end with 0 failures and a serving site; the pre-flight refusal when the site user is outside the serving group.

# Order

A fix, and a gate-6 blocker for 0.18.0: the restore rehearsal fails on the package route until it lands.

Logs and scripts: `/srv/projects/lazysite/testing/tmp/gate1/`; the reports are archived in the dev inbox, 2026-12-19-from-testing-gate-1-route-*.md.
