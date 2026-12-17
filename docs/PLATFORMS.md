# Where lazysite runs

This page says what the project has run, what it expects to work and has not
run, and what it does not support. It is the one page the README, the install
guide and the implementor guide point to.

## Pick one

| Way | For | Guide |
| --- | --- | --- |
| Debian host, from the debs | A server you run as root: install the packages, then provision a site per domain as the site's own user. | `download/README.md` (in the repository), `starter/lazysite/templates/docs/install.md` |
| A Linux host, from the tarball | No packages, or no root to install them: run the same verbs out of the unpacked tree. | `starter/lazysite/templates/docs/install.md` ("From an unpacked tarball") |
| HestiaCP | A Hestia host: one deploy command per domain. | `installers/hestia/INSTALL-RUNBOOK.md` |
| Docker Compose | One container serving many sites, built on your machine from the release tarball. | `installers/docker/README.md` |

## What the project has run

- **Docker Compose on a Linux host.** The project's Docker smoke builds the
  image from the tree, starts it with the shipped `installers/docker/compose.yaml`
  and one site, and fetches a page and a static file through nginx. It runs on
  the build machine's rootless Docker, which is a Linux host
  (`docs/development.md`, "The docker smoke").
- **Debian.** The container is built on `debian:trixie-slim`, which the
  Dockerfile names as the release the debs target
  (`installers/docker/Dockerfile`). The debs are `Architecture: all` and depend
  on `perl`, `libtemplate-perl` and `libtext-multimarkdown-perl`
  (`debian/control`).
- **HestiaCP.** The deploy script, the runbook and the web templates are in
  `installers/hestia/`. Neither the runbook nor the Hestia package names the
  HestiaCP versions it has been run on, so this page names none.
- **The development server**, `perl tools/lazysite-server.pl`, on Linux hosts.

## Should work, and the project does not test it

- **Ubuntu.** Ubuntu should work, and the project does not test it.
- **Docker Desktop on macOS or Windows.** Docker Desktop should work, and the
  project does not test it.

## Not supported

Running the engine directly on macOS or Windows is not supported. That includes
the development server: `perl tools/lazysite-server.pl` is for Linux hosts. To
try lazysite on a Mac or on Windows, run it in Docker (`installers/docker/README.md`).

## What each way needs

- **Perl, Template Toolkit and MultiMarkdown.** The engine's hard dependencies
  are `perl`, `libtemplate-perl` and `libtext-multimarkdown-perl`
  (`debian/control`). The rest, with the Debian package for each and its purpose,
  is in `docs/reference/host-dependencies.md`.
- **A web server with CGI**, for the debs, the tarball and Hestia: Apache or
  nginx, through the `lazysite-apache` and `lazysite-nginx` glue packages
  (`docs/IMPLEMENTOR.md`). The built-in server needs none and is for development.
- **Docker with the `docker compose` command**, for the container.
- **Root to install a package, and the site's own user for the site.**
  `lazysite provision`, `upgrade` and `reinstall` run as the site's user and
  refuse root (`README.md`, Installation). The Docker container belongs to one
  operator; a site whose end user takes it over moves to Hestia or a container
  of its own (`installers/docker/README.md`).

## Which release to take

Take the stable release from `download/` in the repository. That folder holds the
current stable release and only that; edge and beta builds are not in it. It is
the release to install and, for Docker, the one to pin
(`download/README.md`). A clone of the repository is the development tip: newer
than the stable release, and not for production.
