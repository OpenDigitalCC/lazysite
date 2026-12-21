---
id: SM1621
title: "SM1621: the installer's root writes still follow a link a site user plants"
subtitle: "Copies and writes in install.pl open their destination by path. Run as root, a link a site user planted first sends the write to a file outside the site."
brand: plain
standard-margins: true
status: partial
raised: 2026-12-20
raised-by: "the lazysite dev agent, from the review of SM1609"
area: installer
status-note: "PARTIALLY SHIPPED (next release): content writes (install_file, cgi-bin copy, nav/lazysite.conf seeds, restore and state, write_state, write_text), their parent directories and the restore-full cache removal are no-follow (tools/1040). Remain: the temp-and-rename writers, orphan/cache unlinks, relinks, declared mkdir, logs, the cgi-bin unlink/symlink, the weak check outside registered roots."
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

# Still open after the first build

The writes in the table are covered, with the directories they make and the restore-full cache removal. These other by-path operations remain, by function and line in `install.pl` as of this build:

- SM1609's temp-and-rename writers, whose rename and unlink go by path: `_replace_conf` (620-622), the address-profile conversion (1925-1930) and the template-call rewrite (2009-2015).
- The page aside and back renames of the moved-page step (1611, 1633, 1669) and the sha-side file's rename (4032-4034).
- Orphan and cache unlinks: the orphaned manager assets (3620, 3629), `remove_page_file`'s unlink (4046) and its cached renders (4057, 4063), the `File::Find` cache sweep in `invalidate_rendered_html` (2689-2694), the failed-backup file (3990) and the retention sweep (4300).
- Relinks: `extensions_rename` (2289, 2324).
- Directory creation: `make_declared_path`'s modelled `mkdir` (3327) and the runtime paths' `mkdir` (3918); `mkdir` of the log directory and the log file (514, 524).
- Archive handling: `safe_tar_extract` (3367) and `regroup_extracted` (979), which act on what the archive holds.
- `link_extension_endpoints`: its `unlink` and `rename` of the temporary link, after the one check of the cgi-bin directory (3587-3592).
- `_nf_expected`: a path under no registered root is held only to the real path of its directory and its name.

A refused write is not a failed run: the exit status is not changed by it. A `--restore-full` or an install onto a docroot whose `lazysite` (a registered tree) is a link refuses more than the write: `_open_nofollow` holds paths to the tree as the run found it (`load_install_dirs` registers it, `_nf_register_root`), so the group and mode repairs below it are refused as well. The health check at the end may then fail (exit 4) with its own named reasons, it passed in a non-root run on ai-dev and returned 4 on the build machine's image, where the named reasons were not captured; the cause is read from the code, not reproduced there.
