---
id: SM1580
title: "SM1580: a newcomer finds the platform, the release and the first sign-in in the docs"
subtitle: "The docs do not say which platforms lazysite runs on, the Docker guide starts from a tarball it does not say where to get or how to check, and the README's first sign-in paragraph says two contradictory things. A site builder ran the tarball on macOS, patched the code by hand, and had to ask which release to pin."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-15
raised-by: "the owner, 15 December 2026, after a site builder's email about theme uploads on macOS and which release to pin for Docker"
area: docs
status-note: "SHIPPED (next release) - docs/PLATFORMS.md (run, should work and untested, not supported), README Which release and a First sign-in that agrees with setup-sysop, Docker guide from nothing to sign-in, layout and theme, POD sentence fixed. Lints t/lint/1005, 1006, 1007, 1008."
---

# What happens

A site builder moving a site onto lazysite in Docker developed on a Mac first. They ran the tarball on macOS, met a fault there (SM1577 covers what the code shows), patched the code by hand, and then asked the owner which release to pin. They had chosen the right one, 0.17.2, the current stable, checked by checksum; nothing they read told them so.

1. **No page says which platforms lazysite runs on.** The README's installation section, `docs/OPERATOR.md` and `installers/docker/README.md` do not name macOS, and do not say that Docker is the way to run lazysite on a Mac.
2. **The Docker guide starts after the download.** Its first step is `tar xzf lazysite-X.Y.Z.tar.gz` (`installers/docker/README.md:18`). It does not say that the stable release is in `download/`, that edge builds are not, or how to check the tarball's checksum before building.
3. **The README's first sign-in paragraph contradicts itself** (`README.md:119` onwards). It says `setup-sysop` issues a single-use registration link "so no password is handed over", and then, in what reads as an older text joined to it, that it "puts it in the admin group, enables the manager in `lazysite.conf`, and prints a generated password".

# What is asked

1. **A short "where lazysite runs" section**, linked from the README's installation section: Debian or Ubuntu hosts (the debs or the tarball), HestiaCP, and Docker Compose on any host Docker runs on, Docker Desktop on macOS and Windows among them. It says plainly that running the engine directly on macOS is not supported, and that Docker is the way to try it there.
2. **The Docker guide starts from nothing:** fetch the stable tarball from `download/`, check it (`sha256sum -c`, and `SHA256SUMS` once SM1579 lands), unpack, build, start, add a site, make the sysop. It says that `download/` holds the current stable release only, and that this is the one to pin.
3. **The README's first sign-in paragraph says one thing,** what `setup-sysop` does today, checked against `tools/lazysite-users.pl`.
4. **The checks that read the docs** (lint 27, 144, or a new one) still pass, and a command the new text names exists.

Documentation only; no product code changes.
