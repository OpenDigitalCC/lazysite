---
id: SM1680
title: "SM1680: a doubled slash or a dot segment reaches a file under a key other than its rule's"
subtitle: "An access rule is looked up under the path as the request spelt it. A spelling the file system reads as the same file got past the rule: an excluded writer was let through, and a held-back file was written public."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-29
raised-by: "an independent verification of SM1679, through the lazysite dev agent"
area: acl
status-note: "SHIPPED (next release): WebDAV refuses a doubled slash or . segment (400); the rule key comes from the real folder, and on WebDAV a link to a file is ruled by its own name and the file's; the store is read with canonical keys (merged restrictively, conflicts kept); lazysite check names them. t/unit/dav/43, 46, 47; manager 2700, 2702, 2706."
---

# What was seen

With a rule on `pub/bp.txt` (`draft`, `write: dav`):

- a caller the rule excludes was refused (403) on `PUT /pub/bp.txt`;
- the same caller's `PUT /pub//bp.txt` and `PUT /pub/./bp.txt` answered 201 and wrote the
  file in the docroot, public;
- the permitted account's own `PUT /pub/./h.txt`, with a draft rule on `pub/h.txt`, wrote
  the file public as well.

# Cause

The rule is keyed `pub/bp.txt`. `sanitise_path` in `lazysite-dav.pl` strips leading and
trailing slashes and refuses `..`, but kept a doubled slash and a `.` segment, so the rule
lookup and the placement decision (`placement_for`, which sends a held-back path to the
private store) asked about `pub//bp.txt`, found no rule, and the file system reached
`pub/bp.txt` all the same. Confirmed on 31ce57498 (the parent of
the SM1679 branch) by t/unit/dav/43 and t/unit/manager/2700.

The manager's file actions derive their key from the resolved path, which collapses a `.`
segment and a doubled slash where the folder exists, but kept the tail below the nearest
existing folder as spelt. Measured on 31ce57498, a doubled slash got through there: an
excluded caller's save and MCP `write_file` to `pub//bp.txt` was accepted, a new held-back
file saved to `pub//h.txt` landed public, and `acl-set` of `pub//keyed.txt` stored the key
`pub//keyed.txt`. A `.` segment and a leading `./` were already collapsed.

# The doors, and what each did with each spelling

On 31ce57498. "Canonical" means the same answer as the plain path. Case and a trailing dot
name a different file on this file system (`PUB/bp.txt` and `bp.txt.` are not `bp.txt`), so
no spelling of them reaches the rule's file at any door; that is by reasoning, not tested
against each door.

- **WebDAV** (every verb; the Destination of COPY and MOVE passes through the same
  `sanitise_path`). Doubled slash and `.` segment: reached the file under another key, for
  write and for read. Leading slashes and a trailing slash: stripped, canonical. Encoded
  form: the web server decodes PATH_INFO, and the Destination is decoded before
  `sanitise_path`, so `%2e` arrives as `.` and is caught like it.
- **The manager's file actions, the control API and MCP's file tools** (all through
  `Manager::Common::validate_path`). Doubled slash: reached the file under another key.
  `.` segment and leading `./`: canonical already. Leading slashes and a trailing slash:
  canonical. `acl-set` and `acl-get`: keyed by what `validate_path` returns, so a doubled
  slash minted a second key.
- **The engine's own page lookup, for reads.** `/pub//pg`, `/pub/./pg`, `/./pub/pg`,
  `//pub/pg`, `/pub/pg/`, `/pub//pg.md` and `/pub/./pg.md` are not served to the public
  (not 200, no bytes). No change; t/unit/manager/2700 holds it.

# What is changed

One point per door, where the path is made canonical, before the rule is looked up and
before any file is touched.

- **WebDAV refuses.** `sanitise_path` returns undef for a `.` segment or an empty segment
  (a doubled slash), as it has for `..`, so the answer is 400. The door's own behaviour for
  `..` is the refusal, and a client that sends such a path has made a mistake a refusal
  tells it about; leading and trailing slashes, which are the same path, still work.
- **The manager makes the path canonical.** `validate_path` collapses doubled slashes and
  drops `.` segments first (a trailing slash is kept for the code that drops it). Its
  callers send `./x` and `a//b` often enough that refusing would break working clients, and
  its own design is to derive a canonical key; this was the one gap in it. `..` is still
  refused.

## A symlink to a folder that holds a rule (found by the second check)

A symlink in the docroot to a folder with a rule is a second spelling of that folder on
the DAV door: with `lnk -> pub` and a rule on `pub/bp.txt`, the excluded caller's
`PUT /lnk/bp.txt` answered 201 and wrote `pub/bp.txt` public while the held-back original
stayed in the store, a permitted caller's `PUT /lnk/h.txt` landed public, and COPY with a
Destination through the link did the same: the rule was looked up as `lnk/bp.txt`. The
manager, the control API and MCP were safe, because they derive the key from the real
path. The DAV door now does too: `Lazysite::Auth::Acl::real_rel_key` returns the canonical
spelling with the parent folder resolved through its nearest existing ancestor, and the
door applies it to the path and to the Destination before authorisation, so the rule of
the real file governs however the request reaches it. It lives in the module the door and
the manager already load (`Acl`), not in the render path. The name itself is kept as spelt:
a link AT the name is refused by SM1679's leaf check, not mapped to another file's rule. A
parent whose real location is outside the docroot is returned unchanged, and the DAV door
refuses it as it did (WebDAV only). The manager, the control API and MCP do not refuse a
docroot link to a folder outside the docroot, and handle docroot links differently from
WebDAV in other ways; the same on 31ce57498, a separate door, filed as SM1690 (candidate,
no code).

## A symlink to a single file (found by the third check)

A link in the docroot to ONE governed file (`flnk -> pub/bp.txt`, a rule that leaves the file
in the docroot) was ruled by the rule of its own name only, while the request resolved to the
real file. The excluded caller got GET 200 with the content, DELETE 204 that removed the
governed TARGET (the resolved path of a link is its target's, and `unlink` took that), and MOVE
and COPY as source 201 that moved or copied it to a public name. The same for a link to a page
file and for a chain of two. Now, on WebDAV and for every verb, a link at the name is ruled by
the rule of its own name AND by the rule of every file it leads to, hop by hop down to the real file
(`_link_governor_keys`, each key authorised as the request path is): the request is refused if
any of them refuses, which is the more restrictive of the rules (the same outcome the merge
gives for two rules on one key: a caller must be let in by each). The scope check runs for each
key too, so a link to a file outside the caller's scope is refused. A link whose target is
outside the docroot is refused as before. DELETE of a link removes the link and never the
target (before: it unlinked the resolved path, the target); MOVE of a link moves the link;
COPY of a link copies the file's bytes under the file's rule and the link's. A link AT a
name that a verb would create or write (PUT, MKCOL, a COPY or MOVE destination, LOCK-create)
is refused whatever the rules say (SM1679).

This holds on WebDAV only. On the manager, the control API, MCP and the engine's page read,
a rule keyed only on the link's own name (a hand-written key; `acl-set` on a link keys the
target) is not asked: the target's rule alone decides. The same on main; see SM1690.

## Rules already stored under a non-canonical key

The old manager stored `acl-set pub//keyed.txt` under that key, which governed nothing, so
the file it was set on was open: the excluded caller read it through the manager and DAV
and overwrote it by PUT (204), `acl-get` found no rule under either spelling, and
`acl-remove pub//keyed.txt` answered ok and left the key. A site upgraded with such a key
must not lose protection silently, so the store is read canonically.

- Every key is made canonical in memory on load (`Acl::canonical_acl_key`: doubled slashes,
  `.` segments and leading slashes dropped; a trailing slash is KEPT, because a key ending in
  a slash is a prefix (section) rule, a different key from the file of the same stem; a key of
  only root spellings is left alone),
  in the module (`load_acls`, `_acl_map_or_state`) and in the processor's own copy
  (`lazysite-processor/acl.pm`, which has its own reader), so an old key governs its file
  again on every door, anonymous reads included.
- Where two stored keys become one, the more restrictive outcome applies
  (`Acl::canonical_acl_map`): `draft` if either has it; each allow list (`read`, `write`,
  `addresses`) is the intersection of the lists given, a single list stands, no list leaves
  it open; `addresses_deny` is the union; `history` is kept if either keeps it; owners must
  agree (an empty owner takes the other's). Where none exists (two lists with nobody in
  common, two different owners) the key becomes a rule nobody satisfies (a draft whose owner,
  readers and writers are `!rule-conflict`, a name no account can hold), so the path is
  refused to every caller. The conflict stays: the next write of the store puts the two stored
  rules back, each under its stored spelling, instead of the marker (which had replaced them
  and removed the `lazysite check` line), until an operator removes or resets the key; every
  other key is written canonical.
- The next write of the store writes canonical keys, because every writer loads, changes and
  saves the in-memory map. `acl-remove` takes the rule under any stored spelling for the
  same reason: it removes the canonical key the stored ones were read as.
- `lazysite check` names every stored key that is not canonical (WARN, with the key it is
  read as) and every pair with no common outcome (FAIL).
- The other readers of `acls.json` were looked at: `Data::Access` and `Manager::Data` call
  `load_acls` (so they read canonical keys), and `DomainRewrites` and `FrontDoor` only test
  that the file exists.

# Tests

- t/unit/dav/47: a link to a file, to a page file and a chain of two, and a rule on the
  link's own name, for GET, HEAD, PROPFIND, DELETE, MOVE and COPY as source, LOCK, PUT and a
  COPY onto the link; excluded and permitted callers; a link outside the docroot.
- t/unit/manager/2706: a conflicting pair is kept through later writes and the check line
  stays; removal and reset clear it.
- t/unit/dav/46: the symlinked folder, for write, read, DELETE, COPY and the Destination,
  excluded and permitted callers, and a link that leaves the docroot (still refused).
- t/unit/manager/2702: an orphaned rule on the manager, DAV and the engine's reads, `acl-get`,
  `acl-remove`, the canonical rewrite, each merge and the conflict, and the `lazysite check`
  lines.
- t/unit/dav/43: write, read, DELETE, MKCOL and the Destination of COPY and MOVE under a
  doubled slash, a dot segment, a leading dot segment and three slashes; a held-back file
  the permitted account writes under a dot segment is not written anywhere; the canonical
  spelling, leading slashes and a trailing slash behave as before. Fails on 31ce57498.
- t/unit/manager/2700: the control API's save and read, `acl-set` and `acl-get`, MCP
  `write_file` and `read_file`, and the engine's reads, under each spelling, with the
  canonical spelling as a control. Fails on 31ce57498 for the doubled slash.

# Built on 29 December 2026

On the branch `claude/sm1679-a-put-creates-a-file-whose-access-rule-was-set-first`, after
SM1679.

# Seen and left

- A fresh `acl-set` over a path whose stored rules are in conflict stores the marker's owner
  (`!rule-conflict`) and `draft true` in the new rule. Only the admin can then read or remove
  a conflict pair. Seen, not changed.
- A rule keyed on a link's own name does not govern the manager, the control API, MCP or the
  engine (above). Seen, not changed; SM1690.
- The rule's key and the file system's name for a file agree only while the file system is
  case-sensitive. A case-insensitive file system under the docroot would make `PUB/bp.txt`
  reach the file under another key. Not measured; none is supported.
