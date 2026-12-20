---
id: SM1602
title: "SM1602: the container's restore and move steps: no restore for the volume archive, docker compose cp cannot carry a package, import --dry-run refuses a new site"
subtitle: "In gate 1 the container came back serving by both restores, but three documented steps failed on the way: the README gives the volume archive command and no restore, `docker compose cp` cannot carry a site package out of or into the container, and `lazysite-sites import --dry-run` refuses on a new site."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-19
raised-by: "the lazysite testing agent, gate 1 (the restore rehearsal) on 0.17.17, lab machine lazysite-dev-1, 19 December 2026"
area: install
status-note: "SHIPPED (next release) - the README gives the volume restore as the archive's inverse; export NAME - and import NAME DOMAIN - (and create ... -) carry a package or brief on standard output and input; import --dry-run works on a new site (as the web server's user). The full backup is not restorable in the container; the README says so. Tests: tools/1015."
---

# What happens

Route 3 of gate 1: the shipped 0.17.17 tarball's `installers/docker`, Docker 26.1.5 with compose 2.26.1, the shipped `compose.yaml` unchanged. Both restores brought the site back serving, with the canary page, the account and the version intact: the volume archive in 16.5 s, a site package (import) in 12.2 s.

1. **No restore for the volume archive.** The README's "Removing it" section gives `docker run --rm -v lazysite_lazysite-sites:/v -v "$PWD":/b debian:trixie-slim tar czf /b/sites.tgz -C /v .` and no way back. What worked: `docker compose create`, then the same `docker run` with `tar xzf /b/sites.tgz -C /v`, then `docker compose up -d`.
2. **`docker compose cp` cannot carry a package.** "Moving a site" exports to `/tmp/cafe.tar.gz` and says to carry it with `docker compose cp`. Out: "Could not find the file /tmp/g3.tar.gz in container" (`/tmp` is the compose file's tmpfs). In: "container rootfs is marked read-only". What worked: `docker compose exec -T -u 20000:20000 lazysite cat FILE > file` out, and the reverse in.
3. **`lazysite-sites import --dry-run` refuses on a new site:** "lazysite-site-move: refusing to run as root: the trees would be made root's. Run it as the site's user." A new site has no user yet. The real import, run the same way, succeeds.
4. **`lazysite-sites restore NAME BACKUP`** takes an upgrade backup (`install.pl --restore`); nothing restores a site's manager full backup inside the container.
5. For information: podman 5.4.2 refuses the shipped `compose.yaml` ("unknown mount option "uid=0"") from the `/run/lazysite` tmpfs. The README asks for Docker.

# What is asked

1. A documented, tested restore of the volume archive (a `lazysite-sites` verb, or the three commands in the README).
2. A way to carry a package that works with the shipped compose file: export to a path that is on a mounted volume or printed to stdout (`lazysite-sites export NAME -` and `import NAME DOMAIN -`), and the README updated.
3. `import --dry-run` works on a new site, as the real import does.
4. A site's manager full backup can be restored inside the container, or the README says how.
5. The README says podman is not supported by the shipped compose file, or the tmpfs option is made portable.
6. Tests for 1 to 4 in the container test tier.

# Order

A fix, and a gate-6 item for 0.18.0: the container restore must follow the README alone.

Logs and scripts: `/srv/projects/lazysite/testing/tmp/gate1/`; the reports are archived in the dev inbox, 2026-12-19-from-testing-gate-1-route-*.md.
