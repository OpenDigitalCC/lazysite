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
status-note: "PARTIALLY SHIPPED (next release): the temp-and-rename writers, the sha-side file, orphan and cache unlinks, the failed-backup file, the retention sweep, the relinks, the declared and runtime mkdirs and the log go through _unlink_nofollow, _rename_nofollow, _symlink_nofollow and _mkdir_nofollow (tools/1644). Open: the SM1590 aside code, archive handling, the weak check under no registered root."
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
| relinks | `extensions_rename` (2296, 2331, 2332) | `rename $src, $dst`; `unlink $link`, `symlink` |
| the declared directory | `make_declared_path` (3335) | `mkdir $path` |
| the runtime paths | `create_runtime_paths` (3925) | `mkdir $path unless -d $path` |
| the log directory and file | `audit_append` (514, 524) | `mkdir $logdir`, then `sysopen` of the file by path (the last name only was `O_NOFOLLOW`) |
| the endpoint link | `link_extension_endpoints` (3594 to 3599) | `unlink`, `symlink` and `rename` of the temporary link, after one check of the cgi-bin directory |

# What was done

Three helpers beside `_put_nofollow`, which take the name through the same held directory handle (`/proc/self/fd/N`, as `_put_nofollow` and `_mkdir_nofollow` do; Perl has no `unlinkat` or `renameat`):

- `_unlink_nofollow( PATH )` unlinks a name in a directory opened with `_open_nofollow`.
- `_rename_nofollow( FROM, TO )` renames a name to a name, each in a directory so opened (one handle when they are the same directory).
- `_symlink_nofollow( TARGET, PATH )` makes a link in such a directory.

A link at the name is removed, renamed or replaced as a link, never followed. A link in a directory above is refused, named on STDERR with `_say_put_refused`, and the run goes on. The callers use `_unlink_or_refuse`, `_rename_or_refuse` and `_symlink_or_refuse`. The temp-and-rename writers and the sha-side file now write through `_put_nofollow` (the temp is made in the held directory and renamed through it, keeping the old file's mode, owner and group; a new file takes the mode and owner the caller gives). The mkdirs use `_mkdir_nofollow`, and the log is opened through the held logs directory.

# Still open

- The SM1590 page aside and back renames of the moved-page step, `restore_asides`, `remove_stale_asides` and the `aside_*` functions: another branch changes that code, so it was not edited here.
- `safe_tar_extract` and `regroup_extracted`, which act on what the archive holds: a separate design.
- `_nf_expected`'s weaker check for a path under no registered root: it holds such a path to the real path of its directory and its name only.
- `rewrite_template_calls` and `invalidate_rendered_html` find their files by a walk that does not enter a link, so a link above a file cannot be met by a plain test; the write and the unlink are held through the helpers, and a directory swapped in the window is tested on the helpers (tools/1644).

# Test

tools/1644: for each routed operation, a link at the name, a link in a directory above, and where a call comes after a check, a directory swapped for a link in the window; the file or directory outside is unchanged, the refusal is named, the run completes, and the plain case does its work.
