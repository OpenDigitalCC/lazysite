---
id: SM1621
title: "SM1621: the installer's root writes still follow a link a site user plants"
subtitle: "Copies and writes in install.pl open their destination by path. Run as root, a link a site user planted first sends the write to a file outside the site."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-20
raised-by: "the lazysite dev agent, from the review of SM1609"
area: installer
status-note: "SHIPPED (next release) - every content write in install.pl (install_file, the cgi-bin copy fallback, the nav.conf and lazysite.conf seeds, restore and its state file, write_state, write_text) goes through _put_nofollow: checked directory, O_EXCL|O_NOFOLLOW temp, rename. A link at or above the destination is refused and named; the run goes on. Test: tools/1040."
---

# What happens

SM1609 made every `chown` and `chmod` in `install.pl` act on a handle opened without following links. The writes that put content in place are not covered. This predates SM1609. Each opens its destination by path, so when the installer runs as root and a site user can write in the directory, a link planted at the destination (or a link in a directory above it) before the write sends root's write to a file outside the site.

| Where (install.pl) | What it does | Why a link gets through |
|---|---|---|
| `install_file`, `File::Copy::copy( $src, $dest )` (about line 3274) | copies an engine or seed file | `_refuse_symlink` is a check before the copy, not part of it |
| the cgi-bin extension refresh (about lines 3413 and 3419) | `unlink`, then `copy` when `symlink` fails | the link is planted between the two |
| the nav.conf seed (about line 3493) | `copy` when `-f $src && !-f $dst` | a dangling link passes `!-f`, and the copy writes through it |
| the lazysite.conf seed (about line 3537) | `copy` of the example | the same |
| `cmd_restore` (about lines 4059 to 4071) | `unlink`, then `copy` for each restored file and the state file | the link is planted between the two |
| `write_state` (about line 4318) and `write_text` (about line 4513) | `open '>:raw'` on the path | `open` follows a link |
| all of the above | | a link in a directory above the destination is followed by every one of them |

# The scenario

A site user owns a directory the installer writes in (the docroot, `lazysite/`, a store). Before an install, upgrade or restore run as root, the user plants a link at a destination the installer will write: `lazysite/nav.conf` to a file root can write. Root's write then replaces or extends that file.

# What is asked

1. Write each destination through a checked directory handle: open the directory no-follow and check it is the real path expected, create the destination `O_CREAT|O_EXCL|O_NOFOLLOW` under a temporary name in that directory, and rename it into place. Or do the write as the site's owner, as SM1600 does for the rename of a restored site, so the kernel's permission check stands in for the check.
2. A test per row: a link planted at the destination, and one in a directory above it, and the file outside left unchanged.
3. `-f`/`-l` checks before a write stop being the guard.

# Order

After SM1609 ships; the temp file and handle helpers it adds (`_tmp_excl`, `_open_nofollow`) are the base.
