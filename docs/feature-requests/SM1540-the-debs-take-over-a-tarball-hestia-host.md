---
id: SM1540
title: "SM1540: the debs take over a tarball Hestia host"
subtitle: "One Hestia code path in Perl, a record of how a host was installed, and a takeover the deb detects; covers n945 F1 and F2."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-02
raised-by: "the n945 lab proof (F1, F2); the release manager asked for Hestia hosts to run from the debs; settled by rulings 355-358"
area: hestia
status-note: "CANDIDATE, filed 2026-12-02 (rulings 355-358). Steps 1 (n957) and 2 (n958) built (PENDING); steps 3-5 not built."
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

# Rulings

These are settled.

- 355: the logic is ported into `lazysite-hestia-domain`.
- 356: a pool that does not start makes the deploy exit non-zero with FAIL, naming the cause; the site keeps serving on `lazysite-app`.
- 357: the tarball Hestia flow stays one release cycle after the takeover ships, then the debs are the only supported way.
- 358: port, do not rewrite, and test as you go.

Filed by the lazysite developer agent.
