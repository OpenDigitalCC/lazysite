---
id: SM1361
title: "SM1361: an instance per site: shared engine and catalogue, create from a brief, move to a domain, paging"
subtitle: "Many small instances in one container, sharing one read-only engine and one layout catalogue, each created the same way from a brief and movable as one folder to its own domain or to Hestia."
brand: plain
standard-margins: true
status: partial
raised: 2026-11-06
raised-by: "release manager (SM1350 discussion)"
area: platform
status-note: "PARTIAL: shared engine and container (0.16.9); create from a brief, move with a 301, a 160-site scale run (0.17.3); paging (0.17.10). R1 (ruling 332, each site its own Unix user) is built on n959 for 0.17.12, PENDING, its lab items open. Remaining: the shared layout catalogue, and R2's 1000-site figure (SM1516)."
---

# Proposed

- **Shared engine:** one engine release, read-only, serves every instance in the container. Each instance has only its own content and data folders.
  - Upgrading is one script, instance by instance, with each instance's upgrade steps logged.
  - A canary instance goes first.
- **Shared catalogue:** layouts and themes come from one read-only catalogue. An instance writes copies only where it changes one (a copy, as SM1354). Activation writes no per-instance mirror of an unchanged catalogue theme.
- **Front:**
  - a dedicated Caddy or nginx routes `<name>.<presales-domain>` to the instance, under one wildcard certificate;
  - no per-site virtual host;
  - the engine adds nothing to the web server's own configuration (standing rule).
- **Create from a brief:** `lazysite site-create` takes a name, layout, theme, owner account, the pages, and any wizard data to preload. It is idempotent and repeatable, and prints what it made.
- **Move to a domain:** export the instance, with its content history, accounts, data, form submissions and client room, then import it on Hestia or another host.
  - The old subdomain keeps a 301 to the new domain.
  - A dry run lists what will move.
- **Paging:** every list that grows (accounts, groups, submissions, room messages, rows, photo queue, history) pages in the manager and in the connector tools.
- **Scale test:** 2500 instances on a scratch host, measuring memory per idle instance, first-request time, upgrade time for all of them, and inode use.

# Questions for ruling

1. Container runtime: one container with many instances, or one container per instance?
   Ruled (205, 208): one container serves many site volumes.
2. Does an instance's notification email use one shared sending account, with Reply-To set per site, and a per-site rate limit?

# Built for 0.16.9 (n788)

The ruling
: Ruling 201 amends 200: Hestia sites keep their own engine, and the shared read-only
  engine is for volume-hosted sites in a container. Ruling 205 answers the design's
  questions, 208 settles the container's shape, and 210 decides that every site runs as
  www-data, with site-local extensions refused.

The shared engine
: The image carries the engine and its extensions, read-only, and marks itself with
  `SHARED-ENGINE` at the engine root. `install.pl --engine shared` (the marker's default)
  lays a site with no engine copy. On that engine only the image's own extensions run.

The container
: Ruling 208 shapes it:
  - the sites are folders in one volume, listed in `sites.conf`;
  - each site has its own pool (worker cap) and its own runtime;
  - nginx in front serves plain HTTP behind the operator's TLS;
  - `lazysite-sites` adds and removes a site without a restart.
: Each start brings each site to the image, and an image older than a site's state
  refuses that site, printing the restore command. A failed or damaged site answers 503
  and is named, and the container is unhealthy only when nginx or its supervisor is down.
  A one-site canary is a second container.
: A site whose end user takes it over moves to a dedicated service: Hestia, or a
  container of its own.

Tests
: `t/tools/391`, `t/tools/393`, `t/tools/210`, `t/unit/extensions/130`, `t/lint/392`. The
  real container walk is a by-hand step (ruling 204).

Not built yet
: Paging, and the shared layout catalogue (see n858 below).

# Built on n858 for 0.17.3

Create from a brief
: `lazysite-sites create NAME DOMAIN BRIEF` adds the site and runs `tools/lazysite-site-create.pl`
  (also usable on a host: `--docroot D --brief FILE`). The brief is one JSON file: `site_name`,
  `layout`, `theme`, `owner`, `pages` (content or a file) and `data` (rows for a declared
  table). Idempotent and repeatable: what is as the brief says is `kept`; the owner gets one
  claim link; a page with other bytes is a conflict and the run is refused before a write. It
  prints what it made. One choice to rule on is below (the layout).

Move to a domain
: One package, `tools/lazysite-site-move.pl`: `export` (pages, content history, accounts,
  data, submissions, the private store, settings; not the cache or backups) and `import`
  (a new site, or a fresh one; every check before a write; a failed swap is put back).
  `lazysite-sites export` holds the site while it reads it; `import` lays it as a new site on a
  domain; `move` renames the main host in the same container with the old host answering 301
  from `redirects.conf`, and puts everything back when the site does not serve; `export` with
  a new domain hands the site over (out of `sites.conf`, its hosts 301 to it). On Hestia the
  import lays the same package over a provisioned empty site. Why a package of our own and not
  the manager's full backup: that backup tars the docroot, and on the container's layout (the
  engine tree beside the docroot) it does not carry the accounts.

Questions for the release manager
: 1. The layout: a fresh site has none installed, and the shared read-only catalogue (this
  filing's "Shared catalogue") is not built. A brief copies a named layout from a catalogue
  folder it is given (`/srv/catalogue`). Is a folder the catalogue, or should it be built as a
  shared layer under every site?
: 2. A move's 301 points at `https://`. Right behind the operator's TLS?
: 3. Paging (the filing's "Paging") is not built; ruling 205 said only if small, and the lists
  are in the manager and the connector tools.

Tests
: `t/tools/730` (the package), `t/tools/731` (the brief), `t/tools/732` (the container verbs
  against the real entrypoint).

# Scale run on the HPS lab (n858, 2026-11-17)

Ruling 263: run it on a throwaway lab VM, never on the dev host. VM `lazysite-scale-20261117`
(podman-host flavour, 4 vCPU, 8 GiB, 60 GB root, `prov`), the real image built from this branch
with the Dockerfile as it is, run with one pool worker per site (`LAZYSITE_WORKERS=1`), rootless
podman, the read-only root and no capabilities. The VM was destroyed afterwards (`destroy
--forget`). The 8 GiB VM's memory, not the 2500 of the filing, set the size: sites were made one
at a time with `lazysite-sites create` from a one-page brief until 1.3 GiB were left, which was
160 sites. The 2500 below are extrapolated from the straight line the measurements make
(memory, processes and inodes were linear to the last point); they are not measured.

| Sites | Container memory | Processes | Inodes (volume) | Disk (volume) |
|---|---|---|---|---|
| 0 | 5 MB | 9 | 47,999 | 4 KB |
| 10 | 431 MB | 59 | 50,513 | 34 MB |
| 40 | 1.71 GB | 209 | 58,046 | 137 MB |
| 100 | 4.29 GB | 509 | 73,112 | 343 MB |
| 160 | 6.87 GB | 809 | 88,175 | 549 MB |

Per idle site (the slope from 10 to 160): 42.8 MB of memory, 5 processes (counted in the
container), 251 inodes, 3.4 MB of disk. The first 47,999 inodes are the
volume's file system, not a site.

First request
: About 30 ms for the first request a site answers (the page renders and is cached), 7 ms for
  the second, at every size from 1 to 160 sites: it did not grow with the number of sites.

Making a site
: `create` took 6.2 s for the first site and 6.2 to 6.9 s for every one after it, up to 160. It
  is the install (`install.pl --mode provision`), serial, and is flat in the number of sites.

Upgrade path
: A new image takes every site through `install.pl` at the container's start, one after the
  other. Measured with a restart on the same version (a reinstall, the cheaper path; a version
  upgrade also takes a backup, as the reinstall did here): 827 s for 160 sites, 5.2 s a site,
  during which the later sites answer 503. Linear, that is 3.6 hours for 2500.

Move
: `export` 7.0 s, `import` 7.7 s (including the site's start), `move` 6.4 s, on a 160-site
  container. Through the real nginx (a small container, as the test uses stubs for nginx): the old
  host answers `301` to `https://NEW/some/page?x=1` at once, the new host `200`, another site
  `200`.

What it means
: 2500 sites at one worker each is about 107 GB of memory and 12,500 processes on one host, and
  a restart of 3.6 hours with the sites unavailable in turn. Memory per idle site is what bounds
  the container: each site holds its own pool, so the filing's "shared engine"
  saves disk and install time but not the process cost. Ways down are not built: a pool that is
  started on the first request and stopped when idle, and the container's start installing in
  parallel or only when the version changed. These are the release manager's to rule on. Two
  things to know about the run: the Dockerfile's `apt-get` needs https through the lab's
  CONNECT-only proxy, so the build used a copy of it with the apt sources switched to https
  (nothing in the repository changed); and a container started from inside a systemd-run unit
  died with that unit, which cost one run and is why the second took the container's start
  outside it.

# Ruling 332 (2026-11-30): the remaining work

Ruling 332 adopts the gap review's recommendations (`docs/review/0.17.9-gap/`). Two change the remaining
work.

R1
: **Each site in the shared container runs as its own Unix user** (review item 4; dimension 6, F6.2).
  Ruling 210 had every process run as `www-data`, so that the only separation between sites was the
  engine's confinement of a request to its docroot (`docs/architecture/security.md:1601`;
  `docs/SECURITY.md:5823`; `installers/docker/entrypoint.sh:57`). With hundreds to thousands of sites kept
  by their owners, an operating-system boundary backs that confinement. The threat model and the
  register entry are updated when R1 is built.

R2
: **Sizing figures go into `installers/docker/README.md`** (review item 10; dimension 7, F7.3): the
  idle cost of a site (42.8 MB, 5 processes, 251 inodes, 3.4 MB of disk), the restart time (5.2 s a
  site, 827 s at 160 sites, with later sites answering 503), and the figure from the 1000-site run when
  it exists. The README's start text is rewritten when SM1477 ships.

The scale run's size is 1000 sites on the HPS lab (see SM1516). Its budgets come from this filing's
figures.

# R1 built (n959, 2026-12-02): each site in the shared container runs as its own Unix user

Rulings 359-362 settle the design; this is what was built, in the order it was built, each step with
the tests that failed before it. Branch `claude/n959-sm1361-site-users`, on the 0.17.12 integration
branch. Nothing here needed Docker or root; what does is listed under the lab.

Ruling 362: the uid
: A site's uid is a number from `/srv/sites/uids.conf` (`NAME UID` a line), 20000-59999, gid = uid, no
  passwd entry, never reused (a removed site's line stays, so its uid stays retired and is its own again
  if the site comes back). `lazysite-spawn uid NAME` allocates it under a lock, and refuses a line it
  cannot read rather than guess. `lazysite-pool.pl` (`USER=`) and `lazysited.pl` (`--user`) take
  `uid:gid` beside a name, never root by uid or by gid. t/tools/860, t/unit/daemon/18.

Ruling 359: the web server
: nginx and the waker run as `lazysite-front`, uid and gid 19000, made in the Dockerfile; each site's socket
  is the site's uid's, group `lazysite-front`, 0660, and no site joins that group. The pool's drop keeps the
  site's own group alone in the container (`KEEP_SOCKET_GROUP=0`, a new pool setting whose default is ruling
  311's two groups, as on Hestia): a pool that kept the socket's group would be in the group of every
  site's socket, and could connect to every other site's pool. t/tools/861, t/unit/daemon/18.

Ruling 360: the spawner
: `installers/docker/lazysite-spawn`, one small root program, and the supervisor that goes through it:
  `prepare` (a site's uid and folder, 2770, the uid's, no world bit; a folder that was `www-data`'s is
  given to the uid by one walk, modes first, the trees one after another and the folder last, never
  through a symbolic link), `run` (a command as the site's uid, its own group only), `pool` and `daemon`
  (the program as root, told its identity, so that it binds and drops itself, and refused for a name with
  no uid), `front` (nginx, the waker), `init` (the volume's own files are root's). Compose:
  `cap_drop: ALL`, `cap_add: SETUID, SETGID, CHOWN, FOWNER`, `no-new-privileges`, `read_only`; no
  `DAC_OVERRIDE`. t/tools/861, 862, 210; t/lint/673 (no pool or runtime starts without a uid; the drop is
  never given root), t/lint/563 (`setpriv`, from util-linux).

Ruling 361: migration and rollback
: A `www-data` site moves lazily, at its first start after the upgrade, once: `.owner-migrated` (the uid)
  and `.pre-r1-owner` are written last, as new files that follow no link the site left; a folder that holds
  the first is not walked again. Every installed site starts idle (no uid, no chown) until its first
  request. `lazysite-sites chown-back NAME|--all` stops the sites, holds them, gives each folder back to
  `www-data` and takes the markers away. t/tools/864.

What the plan had wrong or did not decide
: The plan read `lazysite-check.pl` as taking a group by name; it takes a name only, so install.pl's health
  check held every path of a uid-and-gid site to "group -1" until it read digits as a number (t/tools/863).
  The plan did not say that the supervisor, as root without `DAC_OVERRIDE`, cannot read inside a 2770 folder:
  it reads a site only through the site's group (as root in that group, for the walk), and reads nothing
  inside one otherwise. Where it needed to know whether a site was installed (reconcile at the container's
  start) it now keeps a file of its own, `/srv/sites/.installed/NAME`, and uses the site's install state
  only while the folder is still `www-data`'s. The plan's "socket group, 0660" would have put every pool
  in every other pool's socket group; see ruling 359 above. The `docker exec` user is the compose file's
  (root, in the web server's group), so `lazysite-sites` is run as it is; whether it can enter as root
  under `cap_drop: ALL` is a lab question.

Not built, named in the threat model as residual risk (docs/SECURITY.md, the SM1361 R1 entry)
: Quotas (CPU, memory, inodes), per-site `/tmp`, network namespaces, user-namespace remapping.

The lab (HPS; not proven here, not claimed)
: Real separation (a site's pool cannot read another's tree, nor `uids.conf`); the capability set the
  container really has (and that `docker exec` enters as root with it); numeric uids on a read-only root;
  nginx and the waker reaching each socket through the group; uids kept across an image rebuild; a real
  `www-data` container migrated, and rolled back; the walk's time at scale (SM1516); what `git`, mail and
  the Odoo extension do with no passwd entry; the real drop (`setpriv`, and the pool's own drop to a numeric
  uid, which a test without root cannot run).

R2
: The sizing figures are in `installers/docker/README.md` (Sizing): the idle cost of a site (about 43 MB, 5
  processes, 251 inodes, 3.4 MB of disk), the restart time (5.2 s a site, 827 s at 160 sites, later sites
  503), as SM1477 wrote them; this adds the row for the walk at a site's first start after the upgrade,
  not measured. The figure from the 1000-site run is not there: that run is SM1516.
