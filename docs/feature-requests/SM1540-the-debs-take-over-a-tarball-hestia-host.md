---
id: SM1540
title: "SM1540: the debs take over a tarball Hestia host"
subtitle: "One Hestia code path in Perl, a record of how a host was installed, and a takeover the deb detects; covers n945 F1 and F2."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-02
raised-by: "the n945 lab proof (F1, F2); the release manager asked for Hestia hosts to run from the debs; settled by rulings 355-358"
area: hestia
status-note: "SHIPPED (0.17.12): CANDIDATE, filed 2026-12-02 (rulings 355-358). Steps 1 (n957), 2 (n958), 3 (n960) and 4 (n961) built (PENDING); step 5, the lab proof, ran on a real Hestia 1.10.10 host on 3 December 2026 (aidev-hestia-1, debs from r01715 and r01717; tmp/lab5/RESULTS-2026-12-03.md): takeover, rollout, fresh deploy, upgrade, the on/off pair after n975, and the way back all pass."
---

# Why

The n945 lab proof found two faults in the tarball Hestia flow. F1: the deploy fails when Hestia lacks the `lazysite-app` template. F2: the deploy checks one Perl module (FCGI), so a pool that crash-loops on a missing module leaves the site on CGI with one WARN and a deploy that "succeeded". The release manager asked for Hestia hosts to run from the debs, with a path from a tarball install that the deb detects and takes over.

# What a host holds today

Both flows put the same site tree on a host: `install.pl`, run as the site user, writes the processor into `cgi-bin` and `lib`, `tools`, `extensions` beside the docroot, and the pool runs the site's own engine. The difference is all host-level.

```datatable
columns: Piece | Tarball host | Deb host
widths: 3cm | X | X
---
Pool launcher | `/usr/local/lib/lazysite/tools/lazysite-pool.pl` | `/usr/share/lazysite/tools/lazysite-pool.pl`
Units | `lazysite@`, `lazysited@` service and timer in `/etc/systemd/system` (these override the deb's) | the same units in `/usr/lib/systemd/system`; only `ExecStart` differs
Registry | five keys plus `pool=on/off`; channel default `edge` | five keys; reader drops `pool=`; `hestia-domain add` overwrites the entry; channel default `stable`
Pool conf | `CGIBIN`, `FRONT_DOOR=1`, `WORKERS=3`, user migration | no `CGIBIN`; `FRONT_DOOR=1`; no migration
Daemon conf | `ENGINE=<domain root>` (the site's own engine) | no `ENGINE`, so `/usr/share/lazysite`
Hestia templates | deploy copies `lazysite-fcgi` only; update-all copies all | operator copies by hand after every upgrade; the deb has no `lazysite-app`
Deploy behaviour | pool by default, socket and Apache probes, vhost rebuild, permission pass, `check --fix`, sysop link, restarts | `add` provisions and prints hints; cannot adopt an existing site
Dependencies | checks FCGI only | `lazysite-common` Depends Template and Text::MultiMarkdown; FCGI and ProcManager are Recommends
```

Nothing on a host records which flow installed it.

# The design

## One Hestia code path, in Perl

Ruling 355: the tarball scripts' logic is ported into `lazysite-hestia-domain` (Perl): pool by default, the socket and Apache probes, template refresh, vhost rebuild, the user and `FRONT_DOOR` migrations, the permission pass, `check --fix`, the sysop link and the restarts. Two new verbs: `deploy USER DOMAIN` (new or existing site: an existing one, from either flow, is adopted rather than refused) and `rollout` (the host-wide update-all). `add` stays as `deploy` for a new site; `remove` stays. The ported code reads the release from `/usr/share/lazysite` and the templates from `/usr/share/lazysite-hestia/templates`. Each port is held to the shell script's existing tests and its lab behaviour, step by step. The tarball scripts stay for one release cycle (ruling 357), changed only for ruling 356 and the install-origin marker, then are retired.

## How the port is done (ruling 358)

Port, do not rewrite, and test as you go.

- A faithful port, function by function: each shell function (`write_registry`, `pool_answers`, `pool_wait_serving`, `pool_routes`, `pool_fail`, `refresh_template`, `pool_conf_migrate_user`, `pool_conf_front_door`, the permission pass, and the rest) becomes one Perl sub with the same name, the same inputs, the same decisions and the same output lines, and a comment naming the shell function and line it came from. Behaviour changes only where a ruling says so (356), and each such change is its own commit.
- One function at a time, each in its own commit with its test, before the next. A parity test runs the shell function and the Perl sub against the same fixture (a temp `/etc/lazysite`, a temp Hestia template tree, a stub `systemctl` and `v-*` commands on `PATH`, a stand-in FastCGI socket) and compares the files written, the commands called and the lines printed. The existing shell tests are re-pointed at the Perl verbs where they apply.
- The shell scripts stay untouched apart from 356 and the marker, so they remain the reference while the port is built.
- Each step ends with the full Hestia test set green before the next step starts; step 2 and step 3 are separate branches.

## Build order

1. Parity in the Perl tools: the registry keeps `pool=` and merges, the Hestia channel default is `edge`, the pool conf writes `CGIBIN`, the daemon conf writes `ENGINE=<domain root>`, `lazysite-hestia` Depends on FCGI and ProcManager, and the install-origin marker. (Built on n957.)
2. `deploy`: templates (F1), the dependency check and FAIL (F2, ruling 356), pool by default with the probes, the migrations, the permission pass, the verify, `check --fix`, the sysop link and the restarts. Adopting an existing site.
3. `rollout`: the update-all port.
4. The postinst takeover and the `postrm` restore.
5. The lab proof below. Then the tarball flow is deprecated in that release's notes.

## The deb knows how the host was installed

`lazysite-hestia`'s postinst writes `/var/lib/lazysite/install-origin` (`deb`, with the version). Before that it looks for a tarball install: `/usr/local/lib/lazysite/tools/lazysite-pool.pl`, or a `lazysite@.service` in `/etc/systemd/system` whose `ExecStart` names `/usr/local/lib/lazysite`. If it finds one, it records `adopted-from=tarball` and lists what it found. The tarball's deploy writes `install-origin` as `tarball` from now on, so a later deb sees it directly.

## The takeover

1. The postinst does only what cannot interrupt serving. It removes an `/etc/systemd/system` unit only when its content matches a copy the tarball shipped (by checksum, the way `install.pl` judges an unedited `smtp.conf`), then runs `daemon-reload`; an edited unit is left and named. It replaces `/usr/local/lib/lazysite/tools/lazysite-pool.pl` with a symlink to the deb's launcher. Running pools keep running the code they loaded.
2. Restarting the pools is the next `lazysite-hestia-domain rollout`, which already restarts each pool and proves it through Apache. The postinst says so in one line. One rollout after the install is the whole operator step.
3. The registry keeps `pool=`: the CLI's reader and writer carry it, `hestia-domain add` merges into an existing entry and never overwrites it, and the channel default is `edge` on Hestia as it is today.
4. The daemon conf keeps `ENGINE=<domain root>` in both flows, so the runtime runs the site's own engine, not the host payload.

## F1: templates

`deploy` copies every Hestia template it applies (`lazysite-app`, `lazysite-fcgi`, `lazysite-proxy`) before applying it, by the same revision rule update-all uses, keeping a `.bak`. `lazysite-app` joins the deb's template set. Hestia's template directory is written only by these two explicit root commands, never by a maintainer script.

## F2: dependencies and a pool that does not start

- `lazysite-hestia` Depends on `libfcgi-perl` and `libfcgi-procmanager-perl`, because on Hestia the pool is the default serving path. `lazysite-common` already Depends on Template and Text::MultiMarkdown.
- Before starting a pool, `deploy` runs the site's own processor with `perl -c` as the site user (it loads every module the processor needs) and names the first missing module and its Debian package.
- When the pool still does not answer, `deploy` reads the unit's last journal lines and quotes the cause. The site falls back to `lazysite-app` as today, so it keeps serving, but the deploy exits non-zero and the summary says FAIL, not WARN.

# Rollback

A deb host returns to the tarball flow by removing the debs (`apt remove`; the site trees are untouched) and running the tarball deploy, which reinstalls its launcher and units. The postinst keeps the units it removed under `/var/lib/lazysite/adopted/`, so `postrm` can put them back.

## Going back to the tarball (n970)

`apt remove` puts the tarball's launcher and units back and restarts nothing (proved in the lab, step 5). It does not re-lay the tarball's code into the sites: that would downgrade them and restart every pool inside a package script. The sites keep the package's last code, which is fine (ruling 364). For an operator who wants the tarball's version back there is one command, which the postrm prints after a restore that left nothing behind and never runs: `cd /opt/lazysite-0.17.11 && bash installers/hestia/lazysite-hestia-update-all.sh /opt/lazysite-0.17.11`, with the newest release folder under `/opt/lazysite-*` that holds the updater; when it finds none it says so and names what to look for. t/tools/892.

Why a site the deb deployed is "not in scope (untouched)" for that updater, in the lab: `lazysite-hestia-update-all.sh` runs `install.pl --channel-check` for each candidate (line 1424) and puts a site in `OUT_OF_SCOPE` when it exits 3 (line 1435); `install.pl` exits 3 when `channel_refuses` is true (`return $got < $need`, line 494): the site's `update_channel` is the least maturity it accepts and the release's `channel` is below it. A site is a candidate either way (it was listed); it is only out of scope. Both deploys leave the conf at the `update_channel: stable` that `install.pl` seeds unless `--channel` is given (`set_site_channel` returns at once with no channel, in the script, line 196, and in `lazysite-hestia-domain`), and write `channel=edge` only in the registry, so the two leave the same thing behind. The two tarball sites were moved to `edge` by hand in the proof (p3c) so they would take the 0.17.99 edge build; `fresh.lab.test` was not, so it stayed `stable` and refused the edge 0.17.11. That is the channel rules working as written, and a tarball-deployed site left on `stable` is out of scope in the same way. Reported, not changed (ruling 364).

## Deploy and remove are an on/off pair, repeatable (n975)

For one Hestia domain, `lazysite-hestia-domain deploy` turns lazysite on and `remove` turns it off, as often as wanted (ruling 364). `remove` leaves the docroot alone, so its engine stays, and leaves a record that it took lazysite off: `/var/lib/lazysite/removed/DOMAIN` (0644; `removed=<UTC time>`, `prior_template=`, `prior_proxy=`, `owner=`). A site deployed before the registry existed has an engine and no entry too, so the entry alone cannot tell the two apart: a deploy that finds an install marker, no entry (`/etc/lazysite/sites.d/DOMAIN`) and that record puts the domain back on; with no record it is deployed as it always was, with no template switch and no entry. The put-back says `DOMAIN: lazysite was removed from it (the engine is in the docroot, no registry entry), so it is put back on` and does what a first deploy does: it notes the web and proxy templates the domain has (the ones `remove` put back, so the same pair again), writes the entry (owner, the channel from the site's own conf unless `--channel` is given, the pool as the options say), switches the Hestia templates and prepares and starts the pool. The docroot's content and the site's own engine are kept (the install runs as an upgrade), and the record is deleted once the entry is written. A domain that has an entry is deployed as before: its templates are left alone. The tarball script does the same (t/tools/912, both flows through the parity harness, and deploy, remove, deploy, remove on one domain).

The lab finding that led to it (3 December 2026, Hestia 1.10.10, debs from r01715): on `onoff.lab.test` the second `deploy` after a `remove` printed `48 ok, 4 warning(s), 0 failure(s)`, `pool: no (plain CGI)` and `registry: none for this site`, and left the domain on `default` / `caching`, with no entry and no pool.

# Proof

On the HPS lab machine: a tarball host from 0.17.11 with one CGI site and one pooled site; install the debs; check the record, the units and the symlink; run `lazysite-hestia-domain rollout`; both sites serve, the pool runs the deb's launcher, `lazysite check` is clean. Then a fresh deb host: one `deploy` with no hand-copied templates (F1), and a host missing ProcManager, where `deploy` names it (F2).

# Step 2 built (n958)

`lazysite-hestia-domain deploy USER DOMAIN [--sysop NAME] [--channel C] [--pool on|off]` is built on the n957 branch, as a port of `lazysite-hestia-deploy.sh` by the method of ruling 358.

- **The options and statuses are the script's.** `--sysop`, `--channel`, `--pool` (each as a word or `NAME=VALUE`, anywhere among the positionals), and its environment (`LAZYSITE_FORCE_SECURITY`, `LAZYSITE_APPLY_TEMPLATE`, `LAZYSITE_STARTER`, `LAZYSITE_RELOAD_NGINX`); exit 0, 1, 2, 4, 5 as the script's, and 6 (below). The script's third positional, `STAGE_DIR`, is the package's release: `/usr/share/lazysite`, `LAZYSITE_RELEASE_DIR` for tests; a third word is a usage error. A new site is installed; an existing one from either flow is adopted and upgraded, its registry entry, `pool=` key, marker and pool conf kept and migrated as the script does.
- **The method.** `t/lib/DeployParity.pm` builds one fixture (a temp `/etc/lazysite`, a stand-in Hestia, a site under a Hestia-shaped path, `systemctl`, `sudo`, `curl`, `a2enmod`, `journalctl`, `perl` and the `v-*` commands as logging stubs, a stand-in FastCGI server) and runs a shell function of the script (`LAZYSITE_DEPLOY_FUNCTIONS_ONLY=1` makes it sourceable) and the Perl sub of the same name against it, comparing the files left (mode and content), the host commands in order, stdout, stderr, the status and the globals. Where the deb must differ the test declares it as a named substitution on the shell side, and a declaration that does not occur fails. The whole script is run by a copy with seven declared substitutions of host paths, and the whole verb as itself. `runuser` and `apache2ctl` are not stubbed: the script calls neither. Four things cannot run in the fixture as they run on a host, and each test that needs one says which it stands in: setup-sysop (it mints a random token, so a stand-in tool prints what the test scripts), install.pl's exit 3 and 4 and its `--channel-check` (stand-ins), the site's health check (it needs root to make the `www-data` group right; a stand-in where a run is to be serviceable, the real one otherwise), and `pool_wait_serving`'s retries (their number follows the clock, so repeated calls count once).
- **Where the deb differs, by design.** The package ships the launcher and the `lazysite@` and `lazysited@` units, so the deploy checks the pool's unit is there (naming `lazysite-common` when it is not) and installs none of them, and never tells systemd of a unit it changed. The conf headers name the flow (`deb flow`). The marker says `origin=deb` and the deploy says it wrote it. The default vhost directory follows `LAZYSITE_HESTIA_HOME`. The CLI is `lazysite` on `PATH`, else `perl RELEASE/tools/lazysite-cli.pl`.
- **F1.** Before it applies `lazysite-app` (a first deploy) or `lazysite-proxy` the deploy copies the template into Hestia by the updater's rule (`refresh_template`: a missing template is installed, one that differs is replaced and the old copy kept as `.bak-STAMP`) and stops with a FAILURE line when it cannot (no template directory, a file the release lacks, a backup or a write that fails). `lazysite-fcgi` keeps its own older copy step (`pool_install_templates`), which runs before the pool is switched on and keeps a copy of a newer revision, so it is not the updater's rule; it was left as the script has it. `debian/lazysite-hestia.install` ships `lazysite-app.{tpl,stpl,sh}` and `lazysite-fcgi.sh`, which the package lacked. The tarball script is not changed for F1: its `install-hestia.sh` puts the templates there.
- **F2 (ruling 356), in the deb's deploy and in the tarball script alike.** Before a pool is started, `sudo -u USER perl -c cgi-bin/lazysite-processor.pl` compiles the site's own processor; the first missing module is named with its Debian package (by the Debian convention, with `libwww-perl` and `libdbd-sqlite3-perl` for the two that do not follow it), and any other compile error is quoted by its first line. When the pool does not answer, the unit's last ten journal lines are quoted under the FAIL line. The line is `FAIL: pool:` (it was `WARN:`), the summary gets a `pool: FAIL - why` line, the site stays on `lazysite-app` and keeps serving, and the deploy ends with **exit 6**, which wins over a failed first operator's 1. The updater (step 3) reports any status it does not know as `FAILED (status N)`. Status 6 is new: none of 0, 1, 2, 4 and 5 said "installed, serving, and the pool is not". The tarball script is the same change; ruling 357 keeps it one cycle.
- **What the port found.** One fault in step 1: the marker writer died where the script is silent when the directory could not be made (fixed, with a test). Three quirks of the script, kept because the port is faithful and named here so a later ruling can end them: its argument checks are made by `grep` on each line, so a USER or DOMAIN with a second line that is plain passes; the stale-vhost verdict judges "an nginx file" by `*/nginx*` on the whole path, so a vhost directory under a path with a component that begins `nginx` has its Apache files judged as nginx ones; and `pool_conf_front_door` appends `FRONT_DOOR=1` with a bare `printf`, so a conf whose last line has no newline gets it on the end of that line. And in the harness: the site's extension cache lists its keys in whatever order a process's hash gives them, so two runs of the same deploy differ there (the harness canonicalises that file, the time of the install and the cache's mtimes).
- **Tests.** `t/tools/870` the harness; `871`-`874` the functions (site steps, pool registry, pool probes, pool conf and switch); `875` the arguments; `876`-`878` the whole runs (a new site, an existing site and the early exits, the host steps); `879` F1 (it fails on the tool before it in four of five groups); `880` ruling 356 (it fails on the tool and script as they were, in every group). The Hestia test set (`t/tools` files naming hestia, deploy, pool or registry, and the parity tests) is green.

# Step 3 built (n960)

`lazysite-hestia-domain rollout [options]` is built on the n960 branch, as a port of `lazysite-hestia-update-all.sh` by the method of ruling 358: the smallest functions-only guard first (`LAZYSITE_UPDATE_FUNCTIONS_ONLY`, no change in behaviour), then one Perl sub per shell function, named as the function is, in the script's order, each with a parity test against the same fixture; the verb last.

- **The options and statuses are the script's.** `--list`, `--verbose` (`-v`), `--templates`, `--rebuild`, `--rebuild-exposed`, `--proxy`, `--reapply-acls`, `--reapply-acls-dry-run` and `--force-security`; the table, the summary and the findings, line for line; exit 0 (every site updated, nothing found), 1 (the rollout failed: a site's install, a proxy move or a template refresh; a retry is meaningful), 2 (it succeeded and the fleet has findings, or a site is installed and not serviceable; a human is needed; also a mistake in the invocation), 3 (the proxy template is not staged). A site whose deploy ends with status 6 (ruling 356) is read as the script reads it: `FAILED (status 6)`.
- **The release and the templates are the package's.** The release is `/usr/share/lazysite` (`LAZYSITE_RELEASE_DIR`) and Hestia's copies come from `/usr/share/lazysite-hestia/templates` (`LAZYSITE_TEMPLATE_SRC`); the script's `STAGE_DIR` positional is gone, so a word that is not an option is a usage error where the script takes it for the release's directory.
- **The per-site deploy is `cmd_deploy`, in a child process.** Where the script runs `lazysite-hestia-deploy.sh`, the verb runs the step 2 port through `run_quiet`, so its exits are its status and its output is what `run_quiet` captures. The whole-run tests declare what that shows (below).
- **Where the deb differs, by design, each declared in a test and each failing when it does not occur.** No `STAGE_DIR`. The script's three refusals (no deploy script, no vhost library, no lister under STAGE) are one: no `install.pl`. The hint after the excluded domains names `rollout --list`, where the script names its lister, which the deb does not ship (the lister's `--plain` listing is ported as `hestia_list`, and the vhost verdict and the findings programs, which the script runs as `perl -e` text, are subs). Hestia's template directories are the tool's (`LAZYSITE_HESTIA_TEMPLATES`), the home base `LAZYSITE_HESTIA_HOME`, and the release's template revisions are read from the template directory. The per-site deploy differs as step 2 declares: the install-origin marker (`origin=deb`, and a deploy that prints its whole output says it wrote it), the runtime units (the package ships them, so no `daemon-reload`), the conf headers (`deb flow`), the `$0` text, and the line that says how to rerun the deploy (the verb, not the script). Globs sort bytewise. The messages of the findings programs are not held to perl's `-e` text.
- **What cannot run in the fixture, and what stands in.** The release's CLI verbs (`sites --registered`, `repair`, `probe`, `check`) are scripted stand-ins, so the real repair and probe, which need a served site, are not run; `install.pl --mode` and `--verify` and `--channel-check` are stand-ins (the sites are made, not installed); the site's health check and the FastCGI pool are the harness's stand-ins; `sudo`, `systemctl`, `curl` and the `v-*` Hestia commands are logging stubs; the root check is replaced in the verb (the real one is tested by a non-root run, where both refuse with exit 1). `set -e` semantics of the script are not reproduced, and neither is the locale's collation of a glob. A real rollout on a real host is step 5.
- **Tests.** `t/tools/881`-`885` the functions, in the script's order (the site reads, the templates, the report, the findings, the probes and the lister), each branch against the shell function; `t/tools/886`-`889` the whole runs: the arguments and what ends a run early; the table (every kind of candidate: a CGI site, a pooled site, a site its channel refuses, an excluded domain, an orphaned template domain (SM1537) and a stale vhost); a run (a CGI site, a pooled site, a deploy that fails with status 6, an orphan, a stale vhost with `--rebuild`); the options and each exit status (the template refresh, `--proxy`, `--rebuild-exposed`, the access rules, `--verbose`). The sections of the script that are not functions (the arguments, the discovery, the scope, the table, the template refresh, the proxy move, the rebuild, the deploy loop, the access rules, the health phase, the summary and the verdict) are subs of the tool and are held by the whole-run tests, since the script has no function to run them against. `t/tools/870` holds the harness and the guard.
- **What the port found.** The script's `table_row` dies with an unbound variable on fewer than seven arguments (the sub does not, and the quirk is noted at it); `ver_of` of an empty file is `?`; bash words a missing command with the script's path and line, which the verb has no text for (declared in the `run_quiet` test; the status 127 is the same).

# Step 4 built (n961)

`lazysite-hestia-domain takeover` (the postinst's verb) and `debian/lazysite-hestia.postrm` (the restore) are built on the n961 branch.

- **Detection and the record.** A tarball install is `/usr/local/lib/lazysite/tools/lazysite-pool.pl` (a regular file, or a link that is not to the deb's launcher), or a `lazysite@.service`, `lazysited@.service` or `lazysited@.timer` in `/etc/systemd/system` that names `/usr/local/lib/lazysite` or is a copy a release shipped. The filing said "whose `ExecStart` names"; the runtime units (`lazysited@`) are the same file in both flows and name only `/usr/share/lazysite`, so a copy a release shipped counts too, or a CGI host with a runtime and no pool would not be seen. On one, the other of the three units in the directory is found as well, to be named when edited. The marker becomes `origin=deb`, `version=` (the installed version, followed on every configure, n968), `adopted-from=tarball`, `adopted-version=` (the version at takeover, written once, n968) and one `found=PATH` line per file found: the one place the marker is rewritten over an existing one. The marker it replaces is kept in `adopted/` and the restore puts it back. A host with none gets `origin=deb` from the step 1 writer, as before.
- **The takeover.** Only by sha256, and only against the list of what the releases shipped: a unit is copied to `adopted/NAME`, checked, written into `adopted/manifest` (`KIND|NAME|PATH|SHA256|LINK`), then removed; the launcher is copied, checked, manifested, then replaced by a link (made beside it and renamed over it, so there is no moment with no launcher). One `systemctl daemon-reload` when a unit went; nothing else is run (a test reads the verb's source for any other `systemctl` word). The launcher is left, named, when the package's launcher is not there to link to. The run says what it did in `==> takeover:` lines and ends with one line that the pools and runtimes move to the package's launcher and units at the next `rollout`. A second configure finds nothing it can take, finds an edited file already recorded, and prints and changes nothing; a file the tarball updater put back is taken again.
- **The list.** `installers/hestia/tarball-shipped.sha256` (shipped as `/usr/share/lazysite-hestia/tarball-shipped.sha256`), made by `tools/gen-tarball-shipped.pl` from the release tags: SHA256, NAME, the versions that held that content. It covers 160 versions (every tag from 0.7.2, where the launcher began, to 0.17.11; the units from 0.13.2 and 0.17.4) in 19 distinct copies, and the working tree's launcher as `unreleased` (it changed in n959). A regeneration after the tag names the tag. `t/lint/674` fails when any of the four files at the working tree is not in it, when a line is malformed, or when the package does not ship it.
- **The restore is in postrm, in POSIX shell.** postrm runs after the package's files are gone, so it cannot call the Perl verb. prerm could, but it does not run on the purge of an already removed package, so a restore that left something could never be finished by the purge, and a removal that fails after prerm would leave the units already back. The restore puts a kept file back only on a free path, on the link the takeover made, or where the same bytes already are; anything else is named and left with its kept copy, and the manifest keeps its line. The marker goes back last, only when everything else has, and only when it still says `adopted-from=tarball`. `purge` removes `adopted/` only when the manifest is empty.
- **Named, not fixed.** The tarball updater (`lazysite-hestia-deploy.sh`'s `pool_prepare` and the runtime section) run on a host the deb has taken over reinstalls the units into `/etc/systemd/system` and the launcher over the link (their copies differ from what is there), which undoes the takeover; the next `deb` upgrade takes them again. Ruling 357 keeps the tarball scripts one release cycle and they are not changed here.
- **Tests.** `t/tools/890` (a tarball host made from the checkout's own files, a second run, a unit of v0.17.4, a launcher alone, runtime units alone, a previous marker, the real root check), `891` (an edited unit, an edited launcher, everything edited, a host with no tarball install, the refusals and no systemd), `892` (the postrm), `893` (the generator on a scratch repository and the mutation check: one byte of a unit changed, and both `t/lint/674` and the takeover notice), `t/lint/674`. `t/lib/TakeoverHost.pm` is the fixture; `systemctl` is a logging stub and every path has its environment override.
- **What only the lab proves.** A real `dpkg -i` over a real tarball host: that dpkg runs the postinst after `lazysite-common` is configured and the deb's launcher is there, a real `daemon-reload` and a real `rollout` that moves the pools, `apt remove` and `apt purge` through dpkg (including its own removal of the emptied `adopted/`), and the tarball updater's effect on a taken-over host.

# Lab proof (step 5)

Run on 2 December 2026 (17:40 to 18:41 UTC) on a real Hestia host: Debian 13.8, Hestia 1.10.10, Apache with php-fpm behind nginx, in the HPS lab (tenant `aidev`); the machine was destroyed afterwards. Logs: `tmp/lab5/p1.log` to `p5.log`.

- **Tarball host.** A 0.17.11 tarball install with one CGI site (pool off) and one pooled site: both 200, the units and the launcher in `/etc/systemd/system` and `/usr/local/lib/lazysite/tools`.
- **Takeover at deb install.** The launcher and the three units are kept in `/var/lib/lazysite/adopted` with the manifest; the launcher is a link to the package's; the units are removed; `install-origin` is written. Nothing was stopped or restarted: the pool kept its process ID, and a request every 0.2 s during the install got no answer other than 200. A second takeover changes nothing.
- **Upgrade of a taken-over host.** 0.10.8-1 to 0.10.8-2: no takeover messages, the same pool process ID.
- **Rollout.** Both sites 0.17.11 to 0.17.99, updated; the pool restarted onto `/usr/lib/systemd/system/lazysite@.service` and the package's launcher; `lazysite check` 0 failures on both.
- **F1.** With `lazysite-app` and `lazysite-fcgi` removed from Hestia, the package's deploy laid them itself; the new site serves 200 on `lazysite-fcgi`.
- **F2 (ruling 356).** `Text::MultiMarkdown` hidden: the deploy says `pool: FAIL` naming the package and exits 6; the site serves 200 on `lazysite-app`. With the module back, the pool comes back.
- **`apt remove`.** The launcher and the three units are restored byte for byte to the tarball's copies; `install-origin` and `adopted/` are removed; the pools restart onto the tarball's launcher; all three sites 200; the tarball updater still runs (0.17.99 to 0.17.11, updated).

Found, and fixed on this branch (n968):

- **`install-origin` kept `version=0.17.11` after the upgrade to 0.17.99.** `version=` is now the installed version, rewritten on every configure by `lazysite-hestia-domain takeover` (the postinst's verb) with every other line kept. A new `adopted-version=` holds the version at takeover, written once by the takeover and never changed; a marker from before gains it on the first configure, from the `version=` it finds. The tarball flow's writer and the Perl port write `version=` as before, and the deploy parity tests hold both. No code read `version=` as the takeover's version; the only reader of the marker's content, the postrm, reads `adopted-from=tarball` and is unchanged (t/tools/892, 901).
- **The routing check and ACL probe said "the site root did not answer" when the name did not resolve on the host.** The lab names (`*.lab.test`) did not resolve there; the sites were serving (`curl --resolve` to the host's own address got 200). `lazysite-check`, which both flows run, now says `the site's name does not resolve from this host (NAME), so the probe could not reach it; it was not tried at an address`, in the routing check and in the ACL probe's finding. No address is tried; a name that resolves but does not answer keeps the old messages (t/tools/900).

# Rulings

These are settled.

- 355: the logic is ported into `lazysite-hestia-domain`.
- 356: a pool that does not start makes the deploy exit non-zero with FAIL, naming the cause; the site keeps serving on `lazysite-app`.
- 357: the tarball Hestia flow stays one release cycle after the takeover ships, then the debs are the only supported way.
- 358: port, do not rewrite, and test as you go.

Filed by the lazysite developer agent.
