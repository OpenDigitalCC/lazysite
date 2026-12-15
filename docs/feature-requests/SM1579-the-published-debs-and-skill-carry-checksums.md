---
id: SM1579
title: "SM1579: the published debs and the skill carry checksums"
subtitle: "download/ publishes the stable tarball with a .sha256 beside it, and the five .debs and the claude.ai skill with nothing to check them against. The build computes their sums and prints them to the terminal, where nobody downloading them can see them."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-15
raised-by: "the owner, 15 December 2026, after a site builder asked which release to pin for a Docker install checked by checksum"
area: release
---

# What happens

A stable cut fills `download/` (`tools/release.sh:1760` onwards): the tarball and `lazysite-X.Y.Z.tar.gz.sha256` (written at `:1626`), the `.deb` of each package in `debian/control`, and `lazysite-skill-X.Y.Z.zip`. The 0.17.2 set holds five debs: `common`, `apache`, `nginx`, `hestia` and `odoo`.

The build computes each deb's sum (`:1708`) and the skill's (`:1736`), and only prints them to the terminal. No file carries them, so a person installing a deb, or adding the skill to claude.ai, has nothing to verify it against.

`download/README.md` lists the files and tells the reader to verify the tarball. It leaves out `lazysite-odoo_X.Y.Z-1_all.deb`, which is in the folder.

# What is asked

1. **One checksum file for the whole set.** The build writes `SHA256SUMS` (the `sha256sum` format, one line per file: the tarball, every deb, the skill), into the build's output and into `download/` at a stable cut. It is written from the same files that are copied, after copying. `sha256sum -c SHA256SUMS` in `download/` passes.
2. **The tarball's own `.sha256` stays**, so a script that checks it today goes on working.
3. **`download/README.md`** lists every file in the folder, the odoo deb and `SHA256SUMS` among them, and shows how to verify a deb with `sha256sum -c --ignore-missing SHA256SUMS`.
4. **A test** shows the cut's `download/` holds a `SHA256SUMS` naming every other file except `README.md`, and that a changed byte in any of them fails the check; and a lint, or that test, finds a file in `download/` the README does not name.

Release tooling and the download page only; no product code changes.
