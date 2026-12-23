---
id: SM1632
title: "SM1632: the installer's renames, unlinks and mkdirs do not follow a planted link"
subtitle: "SM1621 put the installer's content writes through a held directory. The rename of a temp file, the unlinks of orphans, caches and old backups, the relinks, the mkdirs and the log still went by path. Run as root, a link a site user planted at the name, or a directory swapped for a link, sent them outside the site."
brand: plain
standard-margins: true
status: partial
raised: 2026-12-22
raised-by: "the lazysite dev agent, the SM1621 follow-up"
area: install
status-note: "PARTIALLY SHIPPED (next release): temp-and-rename writers, sha-side file, orphan, cache and backup unlinks, relinks, mkdirs, rmdirs, the log and the backup archive go through held-directory helpers (tools/1644). A linked cache, logs, backups or cgi-bin is now refused, said once. Open: SM1590 asides, archive extraction, extensions_rename under the weak check."
---

# What happens

SM1621 made the installer's content writes act through a directory opened without following a link (`_put_nofollow`, `_make_path_nofollow`, `_remove_tree_nofollow`). This item is the list that filing left open under "Still open after the first build". Each operation below acted on a path: as root, a link planted at the name, or in a directory above it, or a directory swapped for a link between a check and the call, sent the rename, unlink or mkdir to a file or directory outside the site. The lines are those of `install.pl` on main at 1d513962e.

| Operation | Function and line | What it did |
|---|---|---|
| rename of the temp file over the conf | `_replace_conf` (620 to 622) | `rename $tmp, $conf`, the temp made by path |
| rename of the temp file and of the old store | `convert_address_profiles_store` (1925 to 1937) | `rename $tmp, $new`, then `rename $old, "$old.converted"` |
| rename of the temp file over a page or template | `rewrite_template_calls` (2009 to 2022) | `rename $tmp, $f` |
| rename of the sha-side file | `write_backup_sha256` (4112 to 4114) | `rename $tmp, $side` |
| unlink of the orphaned manager assets | `post_install_steps` (3627, 3636) | `unlink $orphan`, `unlink $served_orphan` |
| unlink of a removed page and its cached renders | `remove_page_file` (4126, 4137, 4143) | `unlink` by path |
| the cache sweep | `invalidate_rendered_html` (2696 to 2701) | `unlink $_` for each `.html` the walk found |
| the failed-backup file | `create_backup` (4070) | `unlink $out` |
| the backup retention sweep | `apply_retention` (4380, 4383) | `unlink` of the backup and its `.sha256` |
| the declared directory | `make_declared_path` (3335) | `mkdir $path` |
| the runtime paths | `create_runtime_paths` (3925) | `mkdir $path unless -d $path` |
| the log directory and file | `audit_append` (514, 524) | `mkdir $logdir`, then `sysopen` of the file by path (the last name only was `O_NOFOLLOW`) |
| the backup archive | `create_backup` (4152) | `tar -czf $out` by path, a predictable name in a group-writable directory |
| rmdirs | `extensions_rename` (2304), `post_install_steps` (3733), `remove_page_file` (4222) | `rmdir` by path |
| the generated manifest | `_generate_manifest_to_tmp` (4679) | `/tmp/lazysite-manifest-$$.json`, a predictable name in /tmp |
| the endpoint link | `link_extension_endpoints` (3594 to 3599) | `unlink`, `symlink` and `rename` of the temporary link, after one check of the cgi-bin directory |

# What was done

Helpers beside `_put_nofollow`, which take the name through the same held directory handle (`/proc/self/fd/N`, as `_put_nofollow` and `_mkdir_nofollow` do; Perl has no `unlinkat` or `renameat`):

- `_unlink_nofollow( PATH )`, `_rmdir_nofollow( PATH )`, `_rename_nofollow( FROM, TO )` (one handle for the same directory) and `_symlink_nofollow( TARGET, PATH )`, each in a directory opened with `_open_nofollow`.
- `_unlink_or_refuse`, `_rmdir_or_refuse`, `_rename_or_refuse` and `_symlink_or_refuse` are the callers' face: 1 when done, 0 when not.

A link at the name is removed, renamed or replaced as a link, never followed. A link in a directory above is refused and named on STDERR with `_say_put_refused`, once per linked directory in a run. Only a refusal for a link lets the run go on: a failure that is not a link in `install_file` and `make_declared_path` still stops it, as before; `create_runtime_paths` warns and goes on, as its `mkdir` did.

- Callers that replace a file through its directory (`_replace_conf`, `rewrite_template_calls`, `convert_address_profiles_store`) use `_put_nofollow` with `skip_w`, so a read-only file is replaced as the old temp and rename did, and keep the file's mode, owner and group. `write_backup_sha256` uses `force_meta`: the sidecar is always the run's own uid and gid and 0640, also over a file already at the name.
- `create_backup` makes the archive under a new name (`O_EXCL|O_NOFOLLOW`) in the held backups directory, tar writes to that open handle (`-czf -`), and the file is renamed into place with `_rename_nofollow`; a failure removes the temporary file, and a refusal stops the backup, and so the upgrade.
- `make_declared_path` gives a group and mode only to a directory this run made (the helper says which): one that appeared in the window is told and left.
- `remove_page_file` returns whether the file is gone; its callers count `removed`, drop it from the state and print "removed" only for one that is, and say what was left. `apply_retention` says "retired" only for a backup it removed and names one it kept.
- The generated manifest is made inside a directory of the run's own (0700), not at a predictable name in /tmp.

# What an operator meets

A subtree that is a link (`lazysite/cache`, `logs`, `backups` or the cgi-bin on another volume) is refused by every operation above, where before it worked. A site user's link and a sysop's cannot be told apart here, and SM1621 already refuses a linked `lazysite`, so the refusal stands. The run says it once per directory, on STDERR, and goes on (a linked backups directory stops the upgrade, as any failed backup does). To keep such a directory on another volume, mount it at the path. UPGRADE.md says so.

Without `/proc`, a non-root run falls back to the plain path for the names it takes through a held directory and says once on STDERR `no /proc: a link above a path is not seen and paths are not held against a swap` (the check for a link above reads /proc, so it is lost with the hold); as root the helpers refuse and say why. A page whose source is removed but whose render could not be is reported as left, since the render would go on being served. The digest sidecar is the run's own, 0640, in the group the backups directory gives it, as the archive is. `_open_nofollow` needs read permission on the directory it holds.

# Ruled

The owner ruled on 23 December 2026 that the refusal of a linked `cache`, `logs`, `backups` or `cgi-bin` stays as built, with no setting for trusted links. An operator who links one of these replaces the link with a real directory or a mount before upgrading.

# Still open

- The SM1590 page aside and back renames of the moved-page step and `restore_asides` (SM1630 moved that code; its `remove_stale_asides` unlink goes through the helper).
- `safe_tar_extract` and `regroup_extracted`, which act on what the archive holds: a separate design.
- `_nf_expected`'s weaker check for a path under no registered root: it holds such a path to the real path of its directory and its name only. The renames of `extensions_rename` into and out of `<docroot>/../plugins` and `<docroot>/../extensions` are under it: those directories are outside the docroot, so a link above them is not held to a registered tree.
- `rewrite_template_calls` and `invalidate_rendered_html` find their files by a walk that does not enter a link, so a link above a file cannot be met by a plain test; the write and the unlink are held through the helpers, and a directory swapped in the window is tested on the helpers (tools/1644).

# Test

tools/1644: for each routed operation, a link at the name, a link in a directory above, and where a call comes after a check, a directory swapped for a link in the window; the file or directory outside is unchanged, the refusal is named (once for a linked directory), the run completes, and the plain case does its work. The last subtest scans install.pl and lists the by-path operations left, each with its reason.
