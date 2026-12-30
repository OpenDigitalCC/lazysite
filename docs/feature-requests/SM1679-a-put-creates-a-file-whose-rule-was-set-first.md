---
id: SM1679
title: "SM1679: a PUT creates a file whose access rule was set before it existed"
subtitle: "A rule that holds a path back, set on a path with no file, made the PUT answer 409 for a folder that exists. The folder is now found in either tree, and the store's copy of it is made on the write."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-28
raised-by: "an editor of a live site, through the lazysite dev agent"
area: webdav
status-note: "SHIPPED (next release): a PUT under a rule set first lands in the private store (parent chain made by a walk that follows no link); a link at the name is refused by every verb in both trees (a PUT through an in-docroot link, 204 before, is 403); manager saves and moves refuse a link in the store; temp files open O_EXCL, O_NOFOLLOW. t/unit/dav/41, 44, 45."
---

# What was seen

The way to stage a page so that it is never public is to set a rule that holds a path
back (`{"draft": true}`, or a read list) on a path that has no file, then PUT the file
over WebDAV. It worked on 0.14.4. On the current engine:

- `acl-set` of `news/zz-probe.txt` with `draft` was accepted;
- `PUT /news/zz-probe.txt` answered 409 "Parent collection missing";
- `MKCOL /news` answered 405 (it exists);
- `PUT /news/zz-probe-2.txt`, with no rule, answered 201.

Editing a staged file that already had a file worked. Only creating a file under a rule
set beforehand failed. The reporter also found no call that removes a rule for a path
with no file.

# Cause

[[SM981]] (commit a6106bec6, 11 October 2026, "Land where save would") sends a NEW path
that a relocating rule governs (a read list or `draft`, its own, its stem's or a
folder's) to the private store, whatever the trees say (`Private::resolve_for_write`).
`resolve_under_docroot` in `lazysite-dav.pl` then asked whether the parent folder exists
in that tree. A site's folders are in the docroot, and the store holds a folder only
once something has been moved into it, so the answer was no and `do_put` returned 409.
A path whose folder the store already held, or that had a file already, never reached
that answer. The same test sits in MKCOL, the destination of COPY and MOVE, and the
creation of an empty file by LOCK.

Nothing in a later filing refuses this on purpose. [[SM981]] states the opposite: a PUT
into a held-back folder "lands there".

# What is changed

- `Private::public_parent_dir` says whether the parent folder of a path is a directory in
  the docroot. That side is confined to the docroot (the real path of the parent must lie
  inside it, so a link that leaves the docroot answers no), and a `.`, `..` or empty
  segment answers no.
- `resolve_under_docroot` answers `parent_ok` when the store lacks the parent and the
  docroot has it, and marks the answer `make_parent`. A parent that is in neither tree is
  still missing, so the 409 stays the real check.
- `Private::ensure_private_parent` makes the store's chain, with the store's own
  permissions. PUT, MKCOL, COPY, MOVE and LOCK-create call it just before they write, so
  the file is written into the store from the first byte and is at no moment in the
  docroot.
- **The store side is confined by a walk, not by the docroot test.** The first version
  called `_mkpath`, which is `make_path`, and `make_path` follows a link already in the
  chain. An independent check planted `news` in the store as a link to another directory:
  the PUT answered 201 and the file was written there, a link at a deeper segment did the
  same, and a dangling link answered 500. Before this filing every such request answered
  409. `Private::safe_mkpath` now makes the chain one segment at a time with `lstat`, as the
  installer does (SM268 H5, `_refuse_symlink`): a link or a file at any segment is refused,
  each missing folder is made with the store's permissions, and the real path of the
  folder must lie inside the real store root before anything is written. The refusal is a
  fixed 403 and writes nothing. `Private::move_in` had the same make-then-check order and
  uses the same walk. A link standing at the very name a LOCK would create is refused too.
- **One leaf check, for every verb.** The first version refused a link at the name only
  for LOCK. COPY onto a dangling link wrote outside (`-e` is false for a dangling link, so
  the old destination was not removed and `File::Copy` opened through it), MKCOL answered
  500, and a collection COPY died with no status. `_leaf_link_refusal` is now the one
  check, on the name as the request spelt it (`resolve_under_docroot` returns it as
  `leaf`): PUT, MKCOL, the destination of COPY and MOVE, files and collections, and
  LOCK-create, in both trees. A link there, dangling or not, answers the fixed 403 and
  writes nothing.
  **A behaviour change, stated:** a PUT through an ordinary in-docroot link to a file
  (`flnk -> pub/file.txt`, nothing dangling, nothing outside) answered 204 on 31ce57498
  and wrote the TARGET, leaving the link in place. It answers 403 now, and the file is
  not written. A client that edits a file through a link must PUT the real name.
- **One walk for every writer in the store.** `Private::_mkpath` sends a folder inside the
  store to `safe_mkpath`, so `move_in`, `_merge_in` (which made folders through a link
  when `acl-set` met a folder held in both trees) and the other movers use it; the
  manager's `_mkpath_checked`, which save, mkdir, copy and move call, walks a store folder
  whether or not it exists (a link in an existing chain led a save to `outside/dd/new.txt`
  with the answer ok); `move_in` and `move_out` refuse a link at the destination name; the
  manager's copy refuses one at its destination name. The manager's text save, binary
  save and move refuse a link, dangling or not, at the name they would write in the store
  (`_store_leaf_link_refusal`): `-e` is false for a dangling link, so they took the name as
  free and replaced the link. In the docroot they are as they were: a DANGLING link there
  is replaced by the saved file, and a save at a LIVE link writes through it to its target
  (found by the fourth check; the same on main). MCP runs the same functions.
  Not routed through the walk: the backup restore, site packages, the protected-history
  store, handlers, `lazysite-bundle-apply.pl` and `lazysite-site-create.pl` still use
  `make_path` on a store path (listed in the build report; see
  Seen and left). The writers that are routed, and the test that covers each, are in the
  build report.
- **The temp files.** The PUT's temp file is opened `O_CREAT|O_EXCL|O_NOFOLLOW`, and a
  link already at the temp name is removed first, so a link planted there is not written
  through. The rule store's `acls.json.tmp.<pid>` and the manager's `<name>.<pid>.tmp`
  (the text save in `write_file_checked` and the binary save) are opened the same way.
- The authorisation of the caller is untouched: a caller the rule does not let write is
  refused as before.

# Removing a rule for a path with no file

`acl-remove` (the control API action, the CLI's `acl remove`, MCP `remove_permissions`
from [[SM1263]]) already does this. It deletes the
entry by its key and moves nothing when no file is there. It is tested for a path with
no file; no new action is added. WebDAV has no verb for a rule, by design.

# Tests

t/unit/dav/41: the four-line sequence; a draft rule at the docroot and one and two levels
down; a groups rule and a read list; an address rule; a folder rule with MKCOL then PUT;
a true missing parent (with and without a rule) still 409 and nothing created; a caller
who may not write refused; an anonymous read of a staged page and of a staged file
refused straight after the PUT, after an authorised render, and absent from the sitemap;
`acl-remove` of a rule with no file; an address rule is asserted to answer 201 inside its
profile and 403 outside it (it relocates nothing, so the file is in the docroot).
t/unit/dav/44: a link at the first, a middle and the last segment of the chain, a dangling
link, and a link into another site's tree, each for PUT, MKCOL, COPY, MOVE and LOCK; the
answer is 403 and nothing is made outside the store. t/unit/lib/1695: `public_parent_dir`
(including `..`, `.`, an empty segment and a link out of the docroot), `safe_mkpath` and
`move_in` for the same placements and for a file where a folder belongs.
t/unit/dav/45: a link at the name, in the docroot (dangling, to a file outside, to a file
inside) and in the store, for PUT, MKCOL, LOCK, COPY and MOVE, files and collections.
t/unit/manager/2701: the manager's save, mkdir, copy and move through a store folder
that is a link, a copy onto a link at the name, and `acl-set` on a folder held in both
trees (`_merge_in`).
t/unit/manager/2707: the manager's and MCP's save, move and copy onto a dangling and a
live link in the store, and `acl-set` over a link in the store.
t/unit/manager/2708: a link (live and dangling) planted at the temp name of the rule
store, the manager's text save and its binary save is removed, never followed.

# Built on 28 December 2026

On the branch `claude/sm1679-a-put-creates-a-file-whose-access-rule-was-set-first`.

# Seen and left

- A PUT that is refused after the store's folder was made (a body too large, a refused
  page) leaves that empty folder in the store. It is outside the document root, serves
  nothing, and the next write into it uses it.
- A signed-in caller a rule excludes sees the held-back name in a PROPFIND listing of its
  folder (Depth 1). Measured on 31ce57498, before this filing, and on the commit that
  introduced the fix: the same. It shows the caller the name AND the size of a governed
  file and of a link to it. It is not changed here.
- A store folder the engine cannot write (mode 0500) answers a PUT with 500 through the
  write-failure path; left.
- Other temp-file writes are left as they were: `Backups`, `Connectors`, `Upload`,
  `Extensions`, `Themes`, `Notices`, `PageCopy`, the manager's lock file and the other
  `<name>.tmp.<pid>` writers open a pid-named temp with a plain open. The DAV lock records
  and `Private::_move_one`'s copy are in the engine tree or guarded by the leaf check.
- The manager, the control API and MCP handle a symlink in the docroot differently from
  WebDAV: they follow a link to a folder outside the docroot, read a link to a file
  outside it, delete, move and rename act on the target of a link, a save writes through a
  live link, and a rule on the link's own name is not asked. The same on main. A separate
  door; filed as SM1690 (candidate, no code).
- The manager's refusal of a link at the name covers the private store only; in the
  docroot a dangling link is replaced by a saved file and a live link is written through,
  as before.
- The manager's upload makes no folder: it needs an existing target folder and checks its
  real path.
- No manual page describes staging a draft over WebDAV, so none is changed.
- `docs/SECURITY.md` has a row for this filing: a request can now cause folders to be made
  in the private store (by a caller who may write the path, mirroring folders the docroot
  holds), the link walk above, and the empty folders a refused PUT leaves. Who may read or
  write a path is decided as before.
