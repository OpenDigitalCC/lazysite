# lazysite in Docker Compose

One container serves many sites. The engine and its extensions are the image,
read-only. The sites are folders in one volume, listed in its `sites.conf`. Each
site has its own FastCGI pool and its own persistent runtime (`lazysited`), and
nginx in front routes each request by its `Host`. Built on your machine from the
release tarball - there is no registry image and nothing is pushed.

The container belongs to one operator. Each site runs as its own Unix user (a
numeric uid, made for it the first time it starts), and only the image's own
extensions run (a site's own extension file is refused, and `lazysite check`
names it). A site whose end user takes it over moves to a dedicated service:
Hestia, or a container of its own.

## Start from nothing

**What you need.** Docker with the `docker compose` command, on a Linux host.
Docker Desktop on macOS or Windows should work, and the project does not test it.
Podman is not supported: podman 5.4.2 refused the shipped `compose.yaml` at its
`/run/lazysite` tmpfs (`unknown mount option "uid=0"`).
Running the engine directly on a Mac is not supported; this container is the way
to try lazysite there (`docs/PLATFORMS.md`).

**Which release.** Take the stable release from `download/` in the lazysite
repository. That folder holds the current stable release and only that; edge and
beta builds are not in it. It is the release to pin: the tag you build is the
release (`LAZYSITE_IMAGE=lazysite:X.Y.Z`, below), with X.Y.Z the number in the
tarball's file name.

**Fetch and check it.** Put `lazysite-X.Y.Z.tar.gz` and
`lazysite-X.Y.Z.tar.gz.sha256` from `download/` in one folder, and in that folder
run:

```bash
sha256sum -c lazysite-X.Y.Z.tar.gz.sha256
```

It prints `lazysite-X.Y.Z.tar.gz: OK`. Stop if it does not.

Then unpack it and run the five commands below, the last of which makes the
first account (see First sign-in, after them).

## Build and start

```bash
# unpack the stable release you fetched and checked
tar xzf lazysite-X.Y.Z.tar.gz
cd lazysite-X.Y.Z/installers/docker
docker compose build
docker compose up -d
docker compose exec lazysite lazysite-sites add example example.com www.example.com
docker compose exec lazysite lazysite-sites sysop example NAME
```

The build context is the unpacked tarball (`compose.yaml` sets it to `../..`),
so the image holds exactly that release. The one thing pulled is the Debian
trixie base image (the release the `.deb`s target); the Debian packages the
engine needs are installed from Debian's archive.

The container serves plain HTTP on port 8080, published on loopback. TLS and
the public names are your own proxy's job: `front.conf.example` is an nginx
example that keeps `Host` and passes every site to the container. To publish
on another address or port, set `LAZYSITE_BIND` and `LAZYSITE_PORT` (shell
environment or a `.env` file beside `compose.yaml`).

| Variable | Default | Meaning |
|---|---|---|
| `LAZYSITE_IMAGE` | `lazysite:local` | The image tag. The tag is the upgrade (below). |
| `LAZYSITE_BIND` | `127.0.0.1` | The host address the port is published on. |
| `LAZYSITE_PORT` | `8080` | The host port. |
| `LAZYSITE_WORKERS` | `2` | Each site's pool size: the per-site load limit. The container's own memory limit bounds the total. |
| `LAZYSITE_RELAY_NICE` | unset | `0` to `19`: the nice value the work of a relayed request runs at (the manager, forms, signed-in pages, MCP, DAV), so each site's cached pages outrank it. Unset is `10` (the default in `tools/pool-limits.defaults`, ruling 365); `off` changes nothing. |

`LAZYSITE_CPU_QUOTA` and `LAZYSITE_MEMORY_MAX` (the per-site `CPU_QUOTA` and `MEMORY_MAX` of a Hestia pool) are ignored here when someone sets them: the container has no systemd to apply them, the pool says so in its log and `lazysite-sites check NAME` warns (the defaults, and `off`, are not warned about). Bound the container itself (`cpus` and `mem_limit`), or give a site that needs its own limit a systemd host. Worker recycling and `LAZYSITE_WORKERS` stay the per-site limits here.

A site here runs the image's shared engine, with no cgi-bin or lib beside its docroot. The container lays a pool conf for each site (SM1629): before it starts the site's runtime and pool, the entrypoint writes `/srv/sites/.pools/NAME/NAME.conf` holding `CONTAINER=1`, `DOCROOT=`, `FRONT_DOOR=1`, `CGIBIN=`, `SOCKET=` and `WORKERS=`, the values the pool is started with, in one step. `CONTAINER=1` tells `lazysite check` that the pool is the container's (no systemd, no `USER=`, its socket in the run directory the site's user cannot see). The conf is in the volume and not in `/run/lazysite` because `/run/lazysite` is root's and the web server's group's, which a site's user is not in. Each site has its own directory (root's, the site's group's, mode 0750; the conf is 0640 in the same group) and `.pools` is mode 0711, so no site lists the others and none reads another's conf. lazysited (its `--wanted` probe too), the pool, and every command `lazysite-sites` runs as a site (`check` included) are given `LAZYSITE_POOLS_DIR` and `LAZYSITE_CHECK_POOLS` naming that site's directory when they are started; FCGI request workers do not read it, and nothing reads a conf at request time. So lazysited starts a warm-fork parent of an extension endpoint (the Odoo endpoint, the payments endpoint) for each site, and a conf laid by hand is no longer needed and is not read: the place is fixed, and a `LAZYSITE_POOLS_DIR` set on the container is ignored (`LAZYSITE_CONTAINER_POOLS` moves it, for tests only). The directories are made again at each start: what the container laid for a site no longer listed is removed then, and `lazysite-sites remove NAME` takes the site's conf with it. `lazysite-sites check NAME` runs the check from the engine root, which holds `SHARED-ENGINE`, and reports `pool engine: the shared engine`. It fails only when that engine's processor or lib is missing.

## First sign-in

The last of the five commands, `sysop`, makes the site's first account. A fresh
site has none and there is no default login. The command prints the account and
its group, then a single-use link for that person to set their own password,
which expires in 24 hours. Then:

1. **Sign in.** Open the link, set a password, and go to `https://DOMAIN/manager`
   (`DOMAIN` is the domain you gave `add`), where you sign in as that account.
   If the link is printed as a path only (`/claim?...`, marked PATH ONLY), put the
   site's address in front of it first. nginx in the container routes each request
   by its `Host`, so reach the site through your proxy under the name it was added
   with. The page sets a password over HTTPS, or from the loopback address, and
   refuses any other plain HTTP request; opening the site on `localhost` over
   plain HTTP is something the project has not checked.
2. **Install a layout.** A new site has none. Open the manager's Appearance page
   (`/manager/appearance`). In the Browse the repo card, press Refresh to load the
   catalogue, then Install beside a layout. That installs the layout and its
   default theme and does not activate it: in Installed layouts & themes, press
   Activate on the layout. The catalogue is read from the Layouts repo setting on
   the same page (`OpenDigitalCC/lazysite-layouts` unless you set another).
3. **Add a theme.** On the same page, either press Themes beside the layout in
   Browse the repo and Install beside a theme, or use Upload a theme with a
   `.zip` that has `theme.json` at its root. Then press Activate on the theme in
   Installed layouts & themes.

## The sites

`lazysite-sites` runs inside the container (`docker compose exec lazysite lazysite-sites ...`):

| Command | What it does |
|---|---|
| `add NAME DOMAIN [ALIAS...]` | lists the site and starts it (a new site is provisioned now); it then stops when idle, below. No restart. |
| `remove NAME` | stops the site and drops it from the list. Its folder is kept; delete it yourself. |
| `status` | each site's state, probed through nginx. Exits 1 when any site is not serving. |
| `restart NAME` | tries a refused or crashed site again, once you have fixed what it named |
| `always-on [NAME on\|off]` | keeps NAME running: it starts with the container and is never stopped for idleness. With no arguments, lists them. |
| `check NAME` | `lazysite check` for one site |
| `sysop NAME USER` | the site's first account: a single-use link for that person to set a password |
| `restore NAME BACKUP` | puts the site back to a backup the upgrade took (rollback, below) |
| `rollback-plan` | each site's backups, and the restore commands |
| `chown-back NAME\|--all` | the rollback to the image before this one: stops the site (held), gives its folder back to `www-data`, and leaves it held (below) |
| `create [--dry-run] NAME DOMAIN BRIEF [ALIAS...]` | adds the site, then fills it from a brief (below). Repeatable. `-` for BRIEF reads it from standard input. |
| `export [--dry-run] NAME FILE [NEWDOMAIN]` | packs the whole site into FILE (below). `-` for FILE writes the package to standard output. |
| `import [--dry-run] NAME DOMAIN FILE [ALIAS...]` | lays a package as the new site NAME and starts it. `-` for FILE reads it from standard input. `--dry-run` works for a site that does not exist yet. |
| `move NAME NEWDOMAIN` | the site's main host becomes NEWDOMAIN; the old host answers 301 |
| `redirects`, `redirect-remove HOST` | the hosts that answer 301, and stopping one |

A fresh site has **no accounts**, by design: `sysop` makes the first.

### One volume, a folder per site

| Path in `lazysite-sites` (mounted at `/srv/sites`) | Holds |
|---|---|
| `sites.conf` | one line per site: `NAME DOMAIN [ALIAS...]`. Aliases share the site. Root's, with `always-on.conf`, `redirects.conf` and `uids.conf`. |
| `uids.conf` | one line per site: `NAME UID`. A site's uid, from 20000 to 59999, its gid the same. Kept for ever: a removed site's line stays, so its uid is never given to another and is its own again if it comes back. Back it up with the volume; do not edit it. |
| `NAME/html` | the site's docroot: its pages and assets, and the manager's pages and assets, copied in at every start |
| `NAME/html-lazysite` | its settings, accounts, stores, keys, logs, backups and install state, and the engine's templates, copied in at every start |
| `NAME/html-lazysite-private` | its protected content |

Nothing of the engine is copied into a site: every site runs the image's.

## Creating a site from a brief

A brief is one JSON file that says what a new site is. Every key is optional, and a key
the tool does not know is refused, so a typo is never ignored:

```json
{ "site_name": "Cafe Roma",
  "layout": "LAYOUT", "theme": "THEME",
  "owner": "jo",
  "pages": [ { "path": "index.md", "content": "---\ntitle: Home\n---\nHello.\n" },
             { "path": "menu.md", "file": "pages/menu.md" } ],
  "data": { "hours": [ { "day": "Mon", "opens": "08:00" } ] } }
```

```bash
docker compose exec -T lazysite lazysite-sites create cafe cafe.pre.example.com - < cafe.json
```

(`docker compose cp` into this container fails with "container rootfs is marked read-only". A brief goes in
on standard input, as above, with `-T`.)

`create` adds the site (as `add` does) and applies the brief, then prints what it `made` and
what it `kept`. Running it again changes nothing: the same name, the active layout, an owner
account that exists (no second claim link), a page with the same bytes and a table that has
rows are all `kept`. A page that exists with different bytes is a conflict, and the run is
refused, naming every one, before anything is written: it never overwrites a page an owner
may have edited. The same refusal covers a layout or theme the site lacks, a table the site
does not declare, a page path outside the site, and a page the validator refuses. A row the
table refuses undoes the rows this run had added. `owner` makes a sysop account with a
single-use link, as `sysop` does. `file` is a path inside the brief's folder, so a brief on standard input has none: its pages are
`content`. `--dry-run` lists what would be made.

A new site has no layouts installed. A brief that names one needs it copied in: mount a
read-only folder of layouts (`LAYOUT/layout.json`, `LAYOUT/layout.tt`, `LAYOUT/themes/THEME/`
and so on) at `/srv/catalogue` (or set `LAZYSITE_CATALOGUE`), and `create` copies the named
layout from it. The site's copy is its own; the catalogue is never written. A brief that names a
layout nobody has installed is refused and says so. A site made for a brief that is then refused
is left added: fix the brief and run `create` again, or `remove` it.

## Moving a site

A site is one folder, so a move is one package. `export` stops the site while it is read,
and lets it go again:

```bash
docker compose exec -T lazysite lazysite-sites export --dry-run cafe -
docker compose exec -T lazysite lazysite-sites export cafe - > cafe.tar.gz
```

The package is written to standard output (`-` for FILE), so it lands in a file on the machine
that runs `docker compose`; what the tool says goes to standard error. Use `-T`, and redirect
standard output: the command refuses a terminal. The package is staged as the site's own user in a
private directory in the container's `/tmp` (made by `mktemp -d`, mode 0700), and removed at the end, on an
interrupt too. `/tmp` is memory: a stream over `LAZYSITE_STAGE_MAX_BYTES` (default 1073741824) is refused
and removed. (`docker compose cp` does not
carry it: out of the container it reports a file in `/tmp` as not found, and into it, as read-only.)

The package holds the pages, the content history, the accounts with their secrets, the data
tables, the form submissions, the private store and the settings; the render cache and the
backups are left out. It is as secret as the site itself: keep it as you keep the volume.
The dry run lists the size of each tree and what the site carries. `export` refuses, and
writes nothing, for a tree that holds a symlink, or an install state that cannot be read
(`lazysite-sites check NAME` names it). A FILE that is a path in the container is written, and read by `import`, as the site's own user:
name a path that user can write (`/tmp` is), and one it can read.

To a domain of its own, in the same container: `lazysite-sites move cafe cafe.example.com`.
The site's main host becomes the new one (also in its `site_name` and `site_url`, where they
name the old host), and the old host answers `301` to `https://cafe.example.com` (the new
address is https because TLS is your proxy's job). The change is made with the site held and
started again; when the site does not serve on the new host, the list, the redirects and the
conf are put back and the command says so. `redirects.conf`, beside `sites.conf`, holds one
`OLDHOST NEWHOST` line per redirect; `redirects` lists them and `redirect-remove HOST` ends one.
A host that redirects cannot be given to another site.

To another host, or to Hestia: `export cafe /tmp/cafe.tar.gz cafe.example.com` writes the package
and then takes the site out of this container, its hosts answering `301` to the new domain. Its
folder is kept here. The package is the file `export` wrote to standard output, as above; then lay it:

- on another container, in its folder: `docker compose exec -T lazysite lazysite-sites import cafe cafe.example.com - < cafe.tar.gz`.
  The name and host must be new. `import --dry-run cafe cafe.example.com -` (with `< cafe.tar.gz`, and `-T`) lists what
  would be laid, for a site that does not exist yet. The site is brought to the image like any
  other at its first start; a package newer than the image is refused;
- on Hestia: provision an empty site (`lazysite provision`), run
  `perl tools/lazysite-site-move.pl import --docroot DOCROOT --package FILE --domain cafe.example.com`
  as the site's user, then `lazysite check --docroot DOCROOT --fix`. The import lays the three
  trees (the docroot, the engine tree and the private store, wherever the target keeps them),
  renames the old host in the site's conf, and keeps what the provisioned site held beside it as
  `DOCROOT.before-import-STAMP`.

An import refuses, with the target as it was, when the package is newer than the engine, does not
match its digest (`FILE.sha256`), holds a link or a file outside its three trees, or is not a site
package, or when the target already has accounts or a content history. A swap that fails half way
puts back what it moved. `--dry-run` lists what would be laid.

## A site starts on its first request

A site that is installed is not started with the container. It is `idle`: it costs disk only, and
the container answers as soon as it is up, with no per-site reinstall to wait for. One small process
(`lazysite-waker`) holds each idle site's socket. The first request is held there while one instance
starts, and is answered when it is up. Concurrent first requests to one site start one instance.

| Setting | Default | Meaning |
|---|---|---|
| `LAZYSITE_IDLE_SECONDS` | `900` | A site with no request for this long has its pool stopped (ruling 333). |
| `LAZYSITE_MAX_STARTS` | `4` | Sites starting at once; the rest wait their turn. |
| `LAZYSITE_WAKE_BUDGET` | `60` | Seconds a first request is held; after that it is answered `503` with `Retry-After: 5`. |
| `LAZYSITE_WAKE_PENDING` | `64` | Requests held per site; more are answered `503` at once. |
| `LAZYSITE_ON_DEMAND` | `1` | `0` starts every listed site with the container, as the 0.17.9 image did. |

A cold start is the pool start, and at the site's first start since the container started, its
install (about 5.2 s, SM1361). A start after the site went idle does not install again.

Always-on: `lazysite-sites always-on NAME on` keeps NAME running (a shop is never a cold start). The flag
is a line in `always-on.conf` beside `sites.conf`; only whoever can run `lazysite-sites` in the container
sets it, and a site's own conf cannot.

A site's runtime (`lazysited`: the scheduled jobs and the notices) is stopped with its pool only when the
site's daemon extension is off. A site with the extension on keeps its runtime when the pool stops, so a
scheduled job on an idle site still runs; that site costs the runtime's two processes, about 10 MB, and
not the pool's.

`status` shows an idle site as `idle` and does not probe it: a request would start it.

### Sizing

From the SM1361 scale run (4 vCPU, 8 GiB, up to 160 sites):

| | Measured | Extrapolated to 2500 |
|---|---|---|
| A running site (pool) | about 43 MB, 5 processes, 251 inodes, 3.4 MB of disk | about 107 GB, 12,500 processes |
| An idle site (this release) | disk only: 3.4 MB and 251 inodes | 8.5 GB of disk |
| 160 running sites | 6.87 GB, 809 processes | |
| Reinstall of 160 sites at a container start (before this release) | about 5.2 s each, 827 s, later sites 503 | about 3.6 hours |
| First request to a stopped site | the pool start, plus the install the first time since the container started | |
| A site's first start after the upgrade to its own uid (`www-data` before) | one walk of its folder: modes, then a chown of each file (about 250 files for a small site). Not measured: the 1000-site run on the lab (SM1516) measures it. | |

Memory is bounded by the sites that have had a request in the last idle time, plus the always-on sites,
plus the runtimes of sites with the daemon extension on. Set a memory limit on the container: a visitor's
first request starts a site, so a crawl over many hostnames raises the running set (docs/SECURITY.md).

## Starts, upgrades and rollback

At the first start of each site in this container's life (its first request, or the container's start for
an always-on site), the site is brought to the image on its own, decided by its own install state:

| The site's state | What happens |
|---|---|
| none | provisioned: a fresh site, seeded with its first domain |
| older than the image | upgraded (`install.pl --mode upgrade --force`: you chose the image, so the site's update channel does not veto it; recorded in its audit log). A backup is taken first. |
| at the image's version | reinstalled: the engine's templates, manager pages and assets are copied in again |
| **newer than the image** | **refused**: an older engine is never run on newer state. The log prints the restore command, and the site answers 503. The other sites serve. |

**Upgrade.** Take the new stable release from `download/` and check it as above,
then build it under a new tag
(`LAZYSITE_IMAGE=lazysite:X.Y.Z docker compose build`), set `LAZYSITE_IMAGE`
to it in `.env`, then run `docker compose up -d`. Every site moves with the image, at its next start.

**Each site's uid.** A site that was `www-data`'s (every site before this image) is moved to
its own uid at its first start after the upgrade, once, and not before it is served: the
container starts the site, and its folder (`/srv/sites/NAME`) is walked, its modes are
made 2770 with nothing for the world, and each file is given to the new uid. It then holds
two files, `.owner-migrated` (the uid) and `.pre-r1-owner` (whose it was). A site that
has the first is not walked again; a start after that changes nothing. The upgrade itself
is the same one command. A site whose folder is neither its uid's nor `www-data`'s is
refused, with nothing changed.

**Canary.** A one-site canary needs a second container: a second compose
project, its own volume holding that one site, on the new tag. Once it has run
well, move the main container's tag.

**Rollback.** The old tag runs a site only once the site is restored to the
backup its upgrade took. `lazysite-sites rollback-plan` lists each site's
backups. For each upgraded site run `lazysite-sites restore NAME BACKUP`, then
set the old tag and run `docker compose up -d`. A site left unrestored is
refused by the old image, and is named.

**Rolling back from the uid image.** The image before this one runs every site as `www-data`
and cannot read a folder that belongs to a uid it does not know. So, before you set the old
tag, run `lazysite-sites chown-back --all` (or `NAME`): it stops each site and leaves it held
(this image would move the folder again as soon as the site started), gives its folder back
to `www-data`, and takes the two markers away. Then restore each site's backup as above, set
the old tag, and `docker compose up -d`. To go forward again instead, `lazysite-sites
restart NAME` lets a held site go. `uids.conf` is kept, so a site has the same uid the next
time. Modes are not put back to what the old image made: a folder stays 2770, which the old
image's `www-data` (its owner) reads and writes.

## Content history

The image carries `git`, so a site can record a version of every change. It is
off in a new site, and in a site moved from an older recipe. To turn it on
(this also takes the first snapshot of the site):

```bash
docker compose exec lazysite perl /usr/share/lazysite/extensions/content-history.pl \
    --docroot /srv/sites/example/html --action enable
```

Ticking **Content history** on the manager's Extensions page does the same.
`docker compose exec lazysite lazysite-sites check example` then reports the
content-history lines as `ok`. A site that has `git_history: enabled` in its
`lazysite.conf` but no history behind it (it was enabled where `git` was
missing) is reported `inconsistent` by the extension's Status; the same
command repairs it.

## Moving a site from the 0.16.1 recipe

The 0.16.1 recipe kept one site in three volumes. These steps copy them into a
folder of the new volume. Nothing writes to the old volumes: they stay as they
are until you remove them, and are the way back. The steps use the site name
`example` and the host names `example.com` and `www.example.com`; use your own.

1. Find the old volumes and note what the old site is called. The project name
   is `lazysite` (the `name:` line of `compose.yaml`), so the volumes are
   `lazysite_lazysite-docroot`, `lazysite_lazysite-settings` and
   `lazysite_lazysite-private`; a project started with `-p` or
   `COMPOSE_PROJECT_NAME` has that name in place of the first `lazysite`. In the
   old recipe's folder, while its container is still running:

   ```bash
   docker volume ls --filter name=lazysite
   docker compose exec lazysite grep -E '^(site_name|site_url):' /srv/lazysite/html/lazysite/lazysite.conf
   ```

2. Unpack the new release and build its image under its own tag, so the old
   image stays:

   ```bash
   tar xzf lazysite-X.Y.Z.tar.gz
   cd lazysite-X.Y.Z/installers/docker
   echo 'LAZYSITE_IMAGE=lazysite:X.Y.Z' > .env
   docker compose build
   ```

3. Stop the old container and remove it, keeping its volumes. In the old
   recipe's folder (never with `-v`, which deletes the volumes):

   ```bash
   docker compose down
   ```

4. Create the new volume. In the new folder, `docker compose create` makes the
   container, not started, and the volume `lazysite_lazysite-sites`, which the
   copy needs to exist:

   ```bash
   docker compose create
   ```

5. Copy the three old volumes into the folder `example` of the new volume,
   running as `www-data` (`--user www-data`: this image's own user is root, and
   a folder that root owns is refused). `www-data` owns what it extracts, which
   is what the site's first start expects: the container moves it to the site's
   own uid then. `tar -p` keeps every file's mode. The docroot's own `lazysite/`
   (where the settings volume was mounted) is left out, because the settings
   go to `example/html-lazysite`:

   ```bash
   docker run --rm --entrypoint bash \
       -v lazysite_lazysite-docroot:/old/docroot:ro \
       -v lazysite_lazysite-settings:/old/settings:ro \
       -v lazysite_lazysite-private:/old/private:ro \
       -v lazysite_lazysite-sites:/srv/sites \
       lazysite:X.Y.Z -c '
           set -eo pipefail
           mkdir -p /srv/sites/example/html /srv/sites/example/html-lazysite /srv/sites/example/html-lazysite-private
           tar -C /old/docroot --exclude=./lazysite -cf - . | tar -C /srv/sites/example/html -xpf -
           tar -C /old/settings -cf - . | tar -C /srv/sites/example/html-lazysite -xpf -
           tar -C /old/private -cf - . | tar -C /srv/sites/example/html-lazysite-private -xpf -
       '
   ```

6. Set the site's name in the copied `lazysite.conf`. The old recipe wrote
   `site_name` and `site_url` from `LAZYSITE_DOMAIN` when it first started, and
   neither the copy nor the upgrade changes them. Make them name the site's
   main host, the first one you give `lazysite-sites add` in step 7 (leave
   `site_url` alone if it is already right, for example an `https://` one you
   set yourself):

   ```bash
   docker run --rm --entrypoint sed \
       -v lazysite_lazysite-sites:/srv/sites \
       lazysite:X.Y.Z -i \
       -e 's#^site_name:.*#site_name: example.com#' \
       -e 's#^site_url:.*#site_url: ${REQUEST_SCHEME}://example.com#' \
       /srv/sites/example/html-lazysite/lazysite.conf
   ```

7. Start the new container and add the site. `add` takes the folder name, then
   every host name the site answers to: the first is the main one (the name
   `lazysite-sites status` probes), the rest are aliases of the same site. They
   are the names your proxy forwards in `Host`. The site's install state is
   older than the image, so it is upgraded as it starts, and a backup is taken
   first (`example/html-lazysite/backups/lazysite-backup-*-pre-X.Y.Z.tar.gz`):

   ```bash
   docker compose up -d
   docker compose exec lazysite lazysite-sites add example example.com www.example.com
   docker compose exec lazysite lazysite-sites status
   ```

   `status` exits 0 and shows `example` as `serving`.

8. Turn on content history, which the old image could not run (see Content
   history above), and check it:

   ```bash
   docker compose exec lazysite perl /usr/share/lazysite/extensions/content-history.pl \
       --docroot /srv/sites/example/html --action enable
   docker compose exec lazysite lazysite-sites check example
   ```

   The check's content-history lines read `ok`. Saves are recorded from now on.

When the site has run well, remove the three old volumes
(`docker volume rm lazysite_lazysite-docroot lazysite_lazysite-settings lazysite_lazysite-private`).
Until then, the way back is `docker compose down`, the old recipe's folder and
`docker compose up -d`.

## Faults, health and logs

A site whose install fails, whose state is damaged, or whose health check names
a failure is **refused**. It is not started and it answers 503, while the other
sites serve. `lazysite-sites status` and the log name the fault and the command
to look further (`lazysite-sites check NAME`). Repair it, then run
`lazysite-sites restart NAME`.

A site reads `starting` until its pool accepts connections and nginx serves its
block, and only then reads `serving`. `add`, `restart` and `restore` wait for
that, or for `refused` with the reason: a pool that does not accept within 60
seconds is refused. Each such wait has a limit, so none can hang.

A site's pool that dies is restarted for that site alone, with a backoff. After
five crashes in ten minutes the site is left `crashed` (503) until
`restart NAME`.

A site's runtime (`lazysited`) can refuse to start because a service state file
in `NAME/html-lazysite/daemon/` cannot be read. That runtime is not restarted: a
restart cannot repair a file. The site still serves pages. `status` shows it as
`runtime-down` and names the directory. Repair the file, then run `restart NAME`.

Each reload tests nginx's configuration first. If nginx refuses it, the log
gives nginx's reason, and `status` names it on its first line and exits 1. nginx
keeps serving the last configuration it loaded.

The container refuses to start when it cannot write its run directory,
`/run/lazysite`, and the log names the path. Keep the `tmpfs` lines in
`compose.yaml` as they are: compose mounts a bare entry root-owned with no
write for the web server's group, which the waker and nginx need
(`uid=0,gid=19000,mode=2770`).

The container reports healthy only once nginx has loaded a server block for every site in
`sites.conf`: until then /lazysite-health answers 503 (inside the image's 120 s start period it
counts against nothing), so a load balancer or monitor that trusts it never sends traffic to a
listed site that would answer 404. A site that fails to start is refused with its own 503 block, is
named in the log, and does not hold health back. If nginx never accepts the configuration, the
container stays unhealthy, where it used to report healthy and answer 404. At very large site counts
a first pass longer than the image's 120 s start period counts against the health check's retries.

Once ready, the container is unhealthy, and exits, only when nginx or its supervisor is
down. One bad site never marks it unhealthy: watch `lazysite-sites status`
(exit 1) for that. nginx's error log goes to the container's stderr, and its access log
is a file under `/tmp/nginx/log` that the supervisor, which is root, carries to the container's stdout
(`docker compose logs`): Docker's stdout and stderr are root's, mode 0600, and nginx runs as the web server's
user, so it opens neither by path (that failed both its logs and the `nginx -t` of every reload). The file is
emptied when it passes 8 MiB (it is in memory). Each site's own logs are in `NAME/html-lazysite/logs/`.

`lazysited` exits at once while a site's `daemon` extension is off. It is tried
again every five minutes (as `lazysited@.timer` does), so switching the
extension on in the manager is picked up.

A runtime that fails soon after it starts is tried again after a delay that doubles, from
`LAZYSITE_DAEMON_FAIL_WAIT` (5 seconds) up to `LAZYSITE_DAEMON_RETRY` (300), and starts again from the
first delay after it has run for `LAZYSITE_DAEMON_LONG_RUN` seconds (60) or `lazysite-sites restart NAME`.
Each is a positive whole number of seconds; anything else is named in the log and the default is used.

## Security

Each site runs as its own Unix user: a numeric uid from `uids.conf` (20000 to 59999, the
gid the same, no entry in the passwd file: the root filesystem is read-only), made the
first time the site starts and kept for ever. A site's folder is that uid's, mode 2770,
with nothing for the world; its pool, its runtime, and everything it runs (the installer,
the check, an export, an import) are that uid and no other group. So a flaw that gives
code execution in one site's pool does not reach another site's stores, accounts, keys or
secrets, nor the root-owned `sites.conf`, `always-on.conf`, `redirects.conf` and `uids.conf`.
nginx and the waker run as one more user, `lazysite-front` (uid and gid 19000); a site's
socket is its uid's, in that group, 0660, and no site joins that group.

One process is root: the supervisor, and `lazysite-spawn`, which it goes through for
everything that touches a site. It starts each pool and runtime as root so that they bind
their socket and drop themselves to the site's uid; it gives a site its folder; it runs a
site's own code as the site. The container keeps four capabilities for it (`SETUID`,
`SETGID`, `CHOWN`, `FOWNER`; each is named with its reason in `compose.yaml`), and no `DAC_OVERRIDE`, so root
reads a site's folder only through the site's own group and reads nothing inside it. It has no `KILL` and no
`DAC_READ_SEARCH` (SM1547), because the code does without them: root signals another user's process by
becoming that user first (`lazysite-spawn front` or `run`, which `SETUID` allows), the waker leaves files in
the run directory for the supervisor to read and signals nobody, and a pool looks at its docroot after it has
dropped to its site's uid. A capability is added to `compose.yaml` only with a comment on its line that gives
its reason (`t/tools/210`). The root filesystem is read-only,
`no-new-privileges` is set, and the engine is root-owned in the image. Run
`docker compose exec lazysite lazysite-sites ...` as the compose file's user (root); it is
the same program.

What the sites still share, so the container is still one operator's: CPU, memory and inodes
(a site's workers are capped, and nothing else is: no quota), `/tmp`, the container's
network, and the kernel (no user-namespace remapping, no per-site `/tmp` or network
namespace). The engine's trust headers are cleared in each vhost, as in the other templates.
Behind your proxy, set each site's `trusted_proxies` (the note in `docs/OPERATOR.md`).

A tool that asks the system for a site's user by name (`git` and mail, and the Odoo
extension, may) finds none: there is no passwd entry. Each site's `HOME` is its folder. Whether
each of them works that way is a check for the first container run, not one made without it.

Odoo: the image carries the Odoo extension, but not OOM (`libodoo-oom-perl` is
not in Debian's archive). A site that switches Odoo on is told the package is
missing.

## The smoke test

`bash tools/docker-smoke.sh` (a checkout; the file is not in the tarball) builds the image from the tree, starts it
with this `compose.yaml` unchanged and one site, fetches a page and a static file through nginx in the container,
checks each answers 200 with the expected body, then removes the container, its volume and the image it made.
Its last line is `docker smoke: PASS` or `docker smoke: FAIL <why>`, and it exits 0 or 1. It uses `$DOCKER_HOST`
when it is set (the build machine runs rootless Docker), refuses on a shared host (`LAZYSITE_SHARED_HOSTS`,
`ai-dev` by default) before it calls docker, and is run by the build machine's `build-run` after the suite, never
in the monthly tier, where Docker is present.

## Removing it

`docker compose down` keeps the volume, and every site with it.
`docker compose down -v` deletes it. Back up first with the archive below, or
with a package per site (`export`, in Moving a site).

## Backing up and restoring the volume

The archive is of the whole volume: every site, `sites.conf`, `uids.conf`, and the
files that name them. Run it from the folder that holds `compose.yaml`, and keep it
as you keep the volume (it holds every site's accounts and keys):

```bash
docker run --rm -v lazysite_lazysite-sites:/v -v "$PWD":/b debian:trixie-slim tar czpf /b/sites.tgz --numeric-owner -C /v .
```

Restore is the same command read the other way. In the same folder, with `sites.tgz` in it,
and the container stopped (`docker compose down`, never with `-v`):

```bash
docker compose create
docker run --rm -v lazysite_lazysite-sites:/v -v "$PWD":/b debian:trixie-slim tar xzpf /b/sites.tgz --numeric-owner -C /v
docker compose up -d
```

`docker compose create` makes the volume when it is not there (a machine that lost it, or a
new one) and starts nothing. Restore into an empty volume: the archive is laid over what is
there and does not remove what it does not hold, so to put a volume back to the archive,
remove it first (`docker volume rm lazysite_lazysite-sites`, which deletes its sites), then
run the three commands. `--numeric-owner` and `-p` give every file back its uid, gid and mode,
which are each site's own. Each site starts again at its first request.
`docker compose exec lazysite lazysite-sites status` lists them.

A site's manager full backup (the download on its Backups page) is not restored inside the
container: `install.pl --restore-full` lays the engine's entry points into a `cgi-bin` beside the
docroot (`--cgibin`), and a site here runs the image's shared, read-only engine. The container's
backups of a site are the package (`export`, above, restored by `import`) and the volume
archive. `lazysite-sites restore NAME BACKUP` is for the backup an upgrade took (Rollback).
