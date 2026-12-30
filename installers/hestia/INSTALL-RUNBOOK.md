# lazysite on HestiaCP — install runbook (packaged flow)

Status: current (SM139 increment 4; the tarball one-command flow, SM1427).

## From a tarball: one command

On a Hestia host that has the release tarball and no packages, a new site is one
command, run as root from the unpacked release. The domain exists in Hestia
already (`v-add-web-domain <user> <domain>`, or the panel):

```bash
sudo bash installers/hestia/lazysite-hestia-deploy.sh <user> <domain> --sysop <name>
```

That installs the site as the Hestia user (never as root), applies the
`lazysite-app` web template and, when Hestia has it, the `lazysite-proxy` nginx
template; sets `site_url: https://<domain>`; sets the permissions the web server
needs; writes the registry entry `/etc/lazysite/sites.d/<domain>`
(`policy=manual`, `channel=edge`, or the one given with `--channel`, never over an
existing entry); runs the health check; and, because `--sysop` was given, makes
`<name>` the first operator and prints their single-use claim link as a full
`https://<domain>/claim?...` URL. It ends with one summary: the site, the manager,
the claim link, the registry entry and the front-end probe.

If Hestia does not have the proxy template yet, the deploy says so and names the
two commands that copy it in and apply it (the tarball ships
`installers/hestia/lazysite-proxy.tpl` and `.stpl`). Without `--sysop` the site is
deployed with no accounts, which is a whole state, and the summary gives the line
to rerun with a name. Rerunning on a site that already has accounts does what
`setup-sysop` does there: adds `<name>` as an operator and issues a new link
(clearing the password of an account of that name until its link is followed).

Do not run `lazysite-cli.pl provision` as the site user for this: that user is
not in `www-data`, so the paths it creates carry no web-server group and the site
answers 500. The one command above runs the install as the user and the
permission pass as root. A site already installed that way, or by `provision`,
is repaired by the same command, or by a root
`perl tools/lazysite-cli.pl repair --docroot <docroot>`.

## From the debs: one command

With `lazysite-common` and `lazysite-hestia` installed, the same one command is
`lazysite-hestia-domain deploy` (SM1540), run as root:

```bash
lazysite-hestia-domain deploy <user> <domain> --sysop <name>
```

It takes the options of the tarball script (`--sysop`, `--channel`, `--pool on|off`),
does what it does, and adopts a site the tarball flow installed instead of refusing
it. It runs from `/usr/share/lazysite` and copies the Hestia templates it applies
(`lazysite-app`, `lazysite-proxy`) into Hestia itself, keeping the old copy of one that
differs as `.bak-STAMP`, so the copy in "One-off host setup" below is not needed for
them. A pool that does not start (a perl module the site's processor lacks is named
with its Debian package, or the unit's last journal lines are quoted) leaves the site
on `lazysite-app`, serving, and ends the deploy with a `FAIL: pool:` line and exit 6.

### A host the tarball flow installed (SM1540)

Installing `lazysite-common` and `lazysite-hestia` over a tarball host takes it over
without interrupting it. The postinst (`lazysite-hestia-domain takeover`) records the
host in `/var/lib/lazysite/install-origin` (`origin=deb`, `version=` the installed version, `adopted-from=tarball`, `adopted-version=` the version it found, what it
found), keeps each unit in `/etc/systemd/system` and the launcher in
`/usr/local/lib/lazysite/tools` that is an unedited copy of one a release shipped under
`/var/lib/lazysite/adopted`, removes the unit or links the launcher to the package's, and
runs one `daemon-reload`. An edited file stays and is named. Nothing is stopped or
restarted: the one step left is `lazysite-hestia-domain rollout`, which moves each pool
to the package's launcher and units and proves it. An upgrade of the package changes
nothing.

Rollback: `apt remove lazysite-hestia` puts the kept files back, byte for byte, and
the marker as it was; a file put at one of those paths since is left and named, and
`apt purge` keeps `/var/lib/lazysite/adopted` until everything in it is restored. Then
run the tarball deploy if the host is to stay on the tarball flow. (The tarball's own
updater, run on a taken-over host, reinstalls its units and launcher and so undoes the
takeover.)

#### Going back to the tarball

`apt remove lazysite-hestia` does this much: it puts the tarball's launcher and units
back and restarts nothing (the pools move to them the next time each is restarted).
It does not lay the tarball's code into the sites. The sites keep the code they have,
which is the package's last, and that is fine: it is not a fault and needs no step. A
removal that restored everything prints this and runs nothing.

An operator who wants the tarball's version in the sites runs the tarball's updater from
its release folder, once. This downgrades the sites and restarts each pool, which is why
the removal does not do it:

```
cd /opt/lazysite-0.17.11 && bash installers/hestia/lazysite-hestia-update-all.sh /opt/lazysite-0.17.11
```

The removal names the release folder it finds under `/opt/lazysite-*` (the newest one that
holds the updater); when it finds none it says so and names what to look for. The updater
works by each site's own `update_channel`: a site on a channel that refuses the release's
(a `stable` site and an `edge` build) is listed `not in scope (untouched)` and keeps its
code, as it does on a host that was only ever on the tarball.

The rest of this runbook is the **packaged** flow. lazysite on Hestia can also be
installed from the **debs** — `lazysite-common` (engine payload + `lazysite` CLI)
and `lazysite-hestia` (web templates + `lazysite-hestia-domain`). The
hand-run scripts `install-hestia.sh` and the `lazysite-app` template are
**superseded** by the packages; `lazysite-hestia-deploy.sh` and
`lazysite-hestia-update-all.sh` are the tarball flow above and stay current —
see the appendix. On a deb host `lazysite-hestia-domain deploy` replaces the
first and `lazysite-hestia-domain rollout` the second (the same options, table,
summary and exit statuses; the release is `/usr/share/lazysite`, so there is no
`STAGE_DIR`).

## Model

- The **debs** own the host payload (`/usr/share/lazysite`), the CLI,
  the site registry (`/etc/lazysite/sites.d/`), the FastCGI pool
  machinery (`lazysite@.service`, `/etc/lazysite/pools/`) and the
  Hestia web templates. Installing/upgrading a deb never touches a
  site tree.
- The Hestia **web template** owns the Apache vhost (routing, header
  strips, the `/lazysite/` refusal, which answers 404 as the engine's own
  front door does, SM1685). Two patterns ship:
  - `lazysite-cgi` — plain CGI; every page request routes through the
    cookie-auth wrapper via `FallbackResource`. Zero extra moving
    parts.
  - `lazysite-fcgi` — every dynamic request proxies to a persistent
    per-domain FastCGI pool (`lazysite@<domain>`, socket
    `/run/lazysite/<domain>.sock`, ~150x faster on cache hits): pages, the
    auth wrapper's requests, forms, the manager API, MCP and `/dav`
    (SM1534, ruling 341). Apache serves static files and runs no CGI, so
    every store file is written by the site user. The pool conf must say
    `FRONT_DOOR=1` (the deploy and `lazysite-hestia-domain add --fcgi` write
    it); the pool's front door decides which surface a request is and wraps
    what needs the auth wrapper in the worker, see
    `docs/architecture/performance.md`.
- `lazysite-hestia-domain` (root-run, from `lazysite-hestia`) owns
  **per-domain onboarding**: it prepares the panel-specific layout as
  root, then **drops to the panel user** for provisioning — no root
  writes into site trees (SM139), so ownership is correct by
  construction and no chown-after repair pass exists in this flow.

## One-off host setup

Prereqs: Hestia with `WEB_SYSTEM=apache2` (php-fpm backend, nginx
proxy in front). lazysite requires the apache2 backend — a nginx-only
domain cannot route `/cgi-bin/` or `/dav`.

1. Install the packages (from `dist/ (in the lazysite checkout)` or the apt
   repo once published):

   ```bash
   apt install ./lazysite-common_<ver>_all.deb ./lazysite-hestia_<ver>_all.deb
   ```

2. Copy the web templates into Hestia's template dir. Hestia scans
   `$WEBTPL/$WEB_SYSTEM/$WEB_BACKEND/` — i.e.
   `/usr/local/hestia/data/templates/web/apache2/php-fpm/`, NOT
   `.../apache2/`; one level too high and the template never appears
   in `v-list-web-templates`:

   ```bash
   cp /usr/share/lazysite-hestia/templates/lazysite-cgi.?tpl \
      /usr/share/lazysite-hestia/templates/lazysite-fcgi.?tpl \
      /usr/local/hestia/data/templates/web/apache2/php-fpm/
   ```

3. Copy the **nginx proxy** template into Hestia's other template
   directory. This is a second layer, not a variant of step 2:

   ```bash
   cp /usr/share/lazysite-hestia/templates/lazysite-proxy.?tpl \
      /usr/local/hestia/data/templates/web/nginx/
   ```

   SM283. The path here is nginx → Apache, and everything lazysite
   enforces lives in the Apache half. Hestia's stock proxy answers a
   fixed list of static **extensions** off the docroot, so a request
   for a `.png`, `.pdf`, `.txt` or `.zip` inside a protected section
   is served before Apache is involved and no access rule can reach
   it — the section gates its pages and publishes its files. Deciding
   this by extension cannot be made safe: any list is a list of the
   types that happen to be protected. `lazysite-proxy` hands those
   requests back to Apache whenever the site has an ACL store, and
   changes nothing for a site without one.

4. Enable the Apache modules the templates use, then restart:

   ```bash
   a2enmod headers rewrite        # both patterns
   a2enmod proxy proxy_fcgi       # lazysite-fcgi only
   a2enmod include                # only for overlaid SSI (.shtml) sites
   systemctl restart apache2
   ```

## Per-domain onboarding (4 steps)

1. Create the web domain in Hestia as usual (panel or
   `v-add-web-domain <user> <domain>`).

2. Provision (as root — it drops to the panel user for every
   site-tree write):

   ```bash
   lazysite-hestia-domain add <user> <domain>           # plain CGI
   lazysite-hestia-domain add <user> <domain> --fcgi    # FastCGI pool
   ```

   `--channel edge|stable` and `--policy auto|manual` pass through to
   `lazysite provision`; the channel is `edge` unless given, as the
   tarball deploy has it, and an existing registry entry is merged into,
   so its `pool=` is kept. With `--fcgi` it also writes
   `/etc/lazysite/pools/<domain>.conf` and runs
   `systemctl enable --now lazysite@<domain>`.

3. Apply the matching template (rebuilds the vhost):

   ```bash
   v-change-web-domain-tpl <user> <domain> lazysite-cgi yes    # or lazysite-fcgi
   ```

4. Apply the proxy template, so the front end respects the same
   access rules:

   ```bash
   v-change-web-domain-proxy-tpl <user> <domain> lazysite-proxy
   ```

   Confirm which front end answered, with no credentials and from
   anywhere:

   ```bash
   curl -sI https://<domain>/ | grep -i x-lazysite-front
   # X-Lazysite-Front: hestia-proxy/acl
   ```

   No header means the domain is still on a stock proxy template.
   That header exists because SM283 had no observable: three rebuilds
   and a template install all produced byte-identical responses,
   because none of them touched this layer.

5. **After every upgrade, Hestia's copies of the templates must follow
   the release** (SM1196). Hestia renders a vhost from its own copy of
   a template, and the copy in steps 2 and 3 is a one-off: upgrading
   the package refreshes `/usr/share/lazysite-hestia/templates` and
   nothing else, so every rebuild re-renders the old template (edge,
   2026-10-19: the installed `lazysite-proxy` predated SM929 and the
   vhost still passed the client's `X-Forwarded-For` through). The
   packages deliberately do not write into `/usr/local/hestia`. Either
   run `lazysite-hestia-update-all.sh --rebuild` from the release (on a deb host,
   `lazysite-hestia-domain rollout --rebuild`; it
   compares every lazysite template in Hestia's directories with the
   release's, replaces one that differs, keeps the old copy beside it
   as `NAME.EXT.bak-TIMESTAMP`, rebuilds the domains on it, and fails
   loudly when it cannot write), or repeat the `cp` of steps 2 and 3
   and `v-rebuild-web-domain <user> <domain>` by hand.
   `lazysite-hestia-domain` reports a copy that differs as STALE, and the
   note names the one command: `lazysite-hestia-domain rollout --rebuild`.
   The release that moves the engine tree's refusal from a 403 to a 404 in
   every spelling (SM1685, in both the nginx proxy template and the Apache
   web templates) needs this once; until it is run, the rollout's VHOST
   column reads `rebuild` for each site. Probe:

   ```bash
   grep -n "X-Forwarded-For" /usr/local/hestia/data/templates/web/nginx/lazysite-proxy.*tpl
   # must match in lazysite-proxy.tpl and lazysite-proxy.stpl
   ```

   and a request sent with `X-Forwarded-For: 192.0.2.55` must not be
   seen by the site as 192.0.2.55.

First-run site steps (unchanged from the tarball era):

- Set the manager password:
  `sudo -u <user> lazysite users --docroot <docroot> setup-sysop --user <name>`
  (prints a generated password once; the seeded `manager` account is
  otherwise empty-password = localhost-only).
- WebDAV publishing needs BOTH gates on: `webdav_enabled: yes` in
  `lazysite/lazysite.conf` (site gate, default off → `/dav` is 404)
  and `set <user> webdav on` per user.
- Delete Hestia's placeholder `index.html` from the docroot if it
  shadows the markdown homepage (nginx serves `.html` statically).

Health check any time: `lazysite check --docroot <docroot>` (add
`--fix` to repair; `--check-dav https://<domain>` distinguishes a
routing 404 from the expected 401 challenge on `/dav/`).

## Critical invariant: FallbackResource → the auth wrapper

Both shipped templates encode the contract that pages route through
`lazysite-auth.pl` (the cookie becomes `X-Remote-User` before the
processor runs) and that the real `/cgi-bin/*.pl` endpoints are
fronted by the same wrapper via mod_rewrite. Pointing
`FallbackResource` straight at the processor makes every login
silently ineffective (`/manager/` redirect loop). If you fork a
template, keep those lines — they are commented in place, and
`t/tools/30-hestia-pkg.t` guards the shipped copies.

In the `lazysite-fcgi` template the same contract holds differently:
every request that is not a static file reaches the pool socket, and its
front door (`FRONT_DOOR=1`) decides who the request is. A session cookie is
checked in the worker, which holds the answer as a value and trusts no identity
header or sentinel a request carries; a request for the manager API is relayed
to the API with the contract written from that value; Apache still unsets the
`X-Remote-*` headers before anything. No CGI is run by Apache (SM1534).

## Upgrades

- **Engine/host**: upgrade the debs (`apt install ...` / apt repo).
  This refreshes `/usr/share/lazysite` only — no site is touched.
- **Sites**: `lazysite upgrade --all` (as root; drops to each owner).
  Per-site `update_policy: manual` (default) sites are skipped, and
  each site's `update_channel` gates which payloads it accepts;
  `--force` overrides both, `--force-security` overrides both
  fleet-wide but only for a payload whose manifest declares
  `"security_critical": true`. `lazysite sites` lists the fleet.
- **The pool on a tarball host (n881)**: on by default. The deploy and the updater
  put every site on the `lazysite-app` template on the FastCGI pool: launcher and
  unit installed from the release, pool conf written, `lazysite-fcgi` template
  installed into Hestia, the pool started and checked, and only then the template
  changed. No step to run. A pool that does not start leaves the site on
  `lazysite-app`, serving, with one `FAIL: pool:` line that names the cause (a perl
  module the site's processor lacks, with its Debian package, or the unit's last
  journal lines), and the deploy ends with exit 6 (SM1540, ruling 356). To opt one
  site out, and back in:

  ```bash
  lazysite-hestia-deploy.sh <user> <domain> --pool off
  lazysite-hestia-deploy.sh <user> <domain> --pool on
  ```

  The choice is the `pool=` key in `/etc/lazysite/sites.d/<domain>`, so every
  later upgrade keeps it. A vhost rebuild (`v-rebuild-web-domain`) keeps the
  template; `lazysite check` shows `pool: yes`.
  **The pool runs as the site's own user** (rulings 310 and 311), as `lazysite-hestia-domain add
  --fcgi` writes it: a new pool conf says `USER=<site user>` and `GROUP=www-data`. The launcher
  drops to that user, keeps the user's primary group and adds the conf's `GROUP` (`www-data`)
  as its one supplementary group, no more. The stores (`lazysite/auth`, `lazysite/forms`) stay
  `<site user>:www-data`, directories `2770` setgid, files `0660`, so every store file is in
  group `www-data` and both the pool (the user and `www-data`) and the web server's CGI
  wrapper (`www-data`) read and write it. A pool conf an earlier deploy wrote with
  `USER=www-data` is moved to the site user by the next deploy or rollout (the permission pass
  already hands the stores to `<site user>:www-data`; the pool is restarted); a conf with any
  other `USER=` is an operator's choice and is left alone. A second run changes nothing.
  `lazysite check` names a store path owned by anyone other than the site user or the pool's
  user (www-data included: the wrapper creates store files as www-data, and they are named until `--fix` hands them to the site user), or not in the conf's group, and `--fix` repairs it.
  **0.17.11 (SM1534, ruling 341): every dynamic request is the pool's.** The `lazysite-fcgi`
  template's revision moves (`2026-11-30`), so the rollout's VHOST column says `rebuild` for
  every pooled site; the deploy rebuilds it as it does for any new revision. In order: the deploy
  adds `FRONT_DOOR=1` to the pool conf and restarts the pool (a front door answers pages as the old
  pool did, so the old vhost is served meanwhile), then rebuilds the vhost, then asks Apache for `/`.
  The store files written before this (by the form handler, the manager API and MCP, as `www-data`)
  stay `www-data`'s: run `lazysite check --docroot <docroot> --fix` once, as root, to hand them to the
  site user. After that `lazysite check` names a store file owned by `www-data` only when something
  has really written it as `www-data`. A form post, a manager call or an MCP call that arrives while
  the pool's relay cap is reached is answered `503` with `Retry-After`; raise `WORKERS=` in the pool
  conf for a site that takes many at once.
  **Limits per site (SM1512 R2, on by default: ruling 365).** `CPU_QUOTA=150%`, `MEMORY_MAX=768M` and
  `RELAY_NICE=10` (0-19) in `/etc/lazysite/pools/<domain>.conf` are optional; unset is the default in
  `tools/pool-limits.defaults` (`100%`, `768M`, `10`), and `off` is no limit for that site. The deploy (this
  script, or `lazysite-hestia-domain deploy` on the deb) refuses a bad value by name, says in one line when
  defaults apply, and writes `/etc/systemd/system/lazysite@<domain>.service.d/50-limits.conf` (`CPUQuota=`,
  `MemoryMax=`, `MemoryHigh=` at 90% and `MemorySwapMax=0`: no swap) for that
  site only, then `systemctl daemon-reload`; with both limits off it removes that file. The limit takes effect
  when the pool next restarts (the deploy restarts it). `RELAY_NICE` lowers the priority of the work a
  relayed request runs, never of the worker that answers cached pages. The container ignores
  `CPU_QUOTA` and `MEMORY_MAX`. `lazysite check` has a `pool limits:` line, warns when the drop-in and
  the conf differ, and reads the pool's cgroup to WARN when the pool was killed at, or throttled by, a limit.
  The tarball flow installs `pool-limits.defaults` beside the launcher.
  A site already on the pool whose rendered vhost is older than the release's templates (the
  Apache files or the lazysite nginx files) is rebuilt by the deploy with
  `v-rebuild-web-domain <user> <domain> yes` - `v-change-web-domain-tpl` renders the Apache files
  only - and the next rollout's VHOST column says `current` for it.
- **Pools**: a pool picks up upgraded site code on restart, and the Hestia
  deploy **now does that for you** (N141-05) - `lazysite@<domain>` is restarted
  whenever it is running, beside the runtime restart. Until 0.14.1 this line was
  the only place the restart appeared anywhere, as an instruction to remember,
  and a pooled site went on serving the OLD ENGINE after an upgrade reported
  success. It surfaced as two sites reporting `generator lazysite 0.13.13` on a
  0.14.0 engine - on a freshly rendered 404, so not a cache. The version was
  honest; the worker really was that old.
  On a host the deploy script does not run, it is still yours:
  `systemctl restart lazysite@<domain>` after upgrading that site.
- **Front end (SM283)**: a package upgrade **cannot** deliver this
  one. The layer at fault is nginx, and no Hestia proxy template
  shipped before 0.10.7, so an existing domain keeps serving gated
  statics until it is moved onto `lazysite-proxy` explicitly. For the
  whole host at once:

  ```bash
  lazysite-hestia-list.sh                          # who is affected
  lazysite-hestia-update-all.sh --proxy            # stage + apply, rebuilds vhosts
  ```

  `lazysite-hestia-list.sh` flags a domain with an ACL store on a
  stock proxy as `ACL-BYPASSED-BY-PROXY(SM283)` — that one is exposed
  now — and shows the rest with their current proxy template, which
  is the gap before anyone protects a folder. This is the same shape
  as SM248: correct engine code made unreachable by front-end
  routing, and therefore fixed by deployment configuration rather
  than by code that ships in the payload.

## Taking a domain off lazysite

```bash
lazysite-hestia-domain remove <domain>
```

`remove` takes the domain off lazysite completely (n970): it stops the pool and
the runtime, deregisters the site, and puts the domain back on the Hestia web
template (and the nginx proxy template) it had before its first deploy. The
first deploy recorded them in the site's registry entry,
`/etc/lazysite/sites.d/<domain>`, as `prior_template=` and `prior_proxy=`; a
later deploy never replaces a recorded value, and a domain that was already on a
lazysite template at its first deploy records none. `remove` sets them back with
Hestia's own commands and prints what it ran:

```
v-change-web-domain-tpl       <user> <domain> <template> yes
v-change-web-domain-proxy-tpl <user> <domain> <template>
```

With nothing recorded (a site deployed before this was kept) `remove` changes no
template, says so, and names the command; `default` is the usual choice:

```bash
v-change-web-domain-tpl <user> <domain> default yes
```

If a Hestia command fails, `remove` says which, prints the command to run by
hand, and finishes the rest of the removal. It never deletes the docroot: the
lazysite files left in place are inert without the template.

## Appendix: legacy hand-run flow (superseded)

Until 0.7.1 the Hestia story was hand-run from an unpacked tarball:
`lazysite-hestia-deploy.sh USER DOMAIN STAGE` per site (template +
install as the user + permission sweep), `lazysite-hestia-update-all.sh`
for fleet updates, and the `lazysite-app` `.tpl/.stpl/.sh` template
trio. They remain the way to run a site from a tarball (see the first
section: since 0.16.10 the deploy finishes a new site, first operator
included). A host with the debs uses the packaged flow, which has no
chown-after pass at all (SM139).

For the old runbook text (the full manual procedure, the
`--domain` minimal-conf trap, the permissions model, the WebDAV/davfs2
tuning notes and the 2026-06-22 field validation), see this file's
git history: `git log --follow -p -- installers/hestia/INSTALL-RUNBOOK.md`
(last hand-run revision: the tree at tag `v0.7.1`).
