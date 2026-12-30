---
id: SM1681
title: "SM1681: a rule on a path with a non-ASCII character leaves a store no door can read"
subtitle: "acl-set on a path holding an accented letter wrote acls.json in a form that does not decode as UTF-8, and every door then refused every path. The store now keeps names as UTF-8 text, and a write that would not decode is refused before it is made."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-29
raised-by: "an independent verification of SM1680, through the lazysite dev agent"
area: acl
status-note: "SHIPPED (next release): rule keys are held as the UTF-8 bytes of the name, as a request and the file system spell it, and written as UTF-8 text; a key that is not valid UTF-8 refuses the write before the file is touched. A store already damaged is still refused by every door (ruling 206). t/unit/manager/2703."
---

# What was seen

`acl-set` on `pub/caf%C3%A9.txt` (an e-acute) wrote an `acls.json` that did not decode as
UTF-8. After that the WebDAV door refused every path with "acls.json does not decode as a
JSON object", the manager refused every read, and the next `acl-set` was refused too,
because saving would have replaced every rule in a store that cannot be read.

# Reproduced

On main 31ce57498, `t/unit/manager/2703` fails (four of its five subtests): after rules on
the accented path and on another path, the file holds the single byte 0xE9 where the name
needs the two bytes 0xC3 0xA9, `decode_json` dies on it, and WebDAV answers 403 to the
account the rule names.

# Cause

Two encodings met in one store. The store is read with `decode_json`, which turns the file
into characters (the key becomes the one character U+00E9). A request's path, and a name on
the file system, are bytes (0xC3 0xA9). `save_acls` printed the encoder's characters to a
file handle with no encoding, so every character above 0x7F came out as one Latin-1 byte
(0xE9), which is not UTF-8. The damage therefore came at the first write after a read, and
a key written from a request's bytes also never equalled the same name read back, so even
before the damage a rule on such a path matched nothing.

# What changed

- A rule key is held in memory as the UTF-8 bytes of the name (`canonical_acl_key`, which
  every door and the processor's copy already apply to each key as the store is read), so
  the key a request builds, the key read from the file and the name on the file system are
  one string.
- **Every lookup and every rule write asks for that one key** (found by the third check).
  The first version encoded the keys as the store was read but left the lookups asking with
  the path as the caller held it, and a door that holds a path as CHARACTERS (MCP's JSON, a
  control-API JSON body) asked for a key the store does not hold, so the rule did not apply.
  `_acl_norm`, which every lookup and every rule write in the module and the manager passes
  through, now returns `canonical_acl_key` of the path (a character string becomes its UTF-8
  bytes; doubled slashes and dot segments go), and so do the processor's two lookups
  (`_acl_entry_for`, `_address_chain`) with their own copy and WebDAV's `_dav_acl_key`. The
  callers are listed in the build report. `Lazysite::Manager::Common::validate_path` already
  canonicalises (SM1680), so some paths reached the key that way. The hole at the doors was
  real on 00833af00 and is closed here. It needs a draft rule (the file lives ONLY in the
  private store) on a name in a docroot folder that exists, with no same-name copy in the
  docroot. My first t/unit/manager/2704 passed on 00833af00 and I reported the hole as not
  reproduced; that was wrong. Its `listed` pass left same-name copies in the docroot, which
  shielded the `draft` pass. 2704 now clears them for the draft pass. On an archive of
  00833af00, 10 of its 40 subtests fail: for each of the five names, the MCP file tools (an
  excluded caller reads, writes, copies, moves and deletes the draft file) and `acl-set` in a
  JSON body. The control API with the path in the query, WebDAV and the engine's page read
  were not red. All 40 pass on the branch. t/unit/lib/2705 asks each lookup and each write
  function directly and is red on the parent too.
- `save_acls` writes UTF-8 text (the keys decoded for the encoder, which writes UTF-8). A key
  that is not valid UTF-8 makes it return 0 and log a WARN before the temp file is opened; the
  store is left as it was. The values (owners, account and group names) are written as UTF-8
  text as well, where they had been written one byte per character; that was not tested, only
  the keys are. `acl-set` on a path that is not valid UTF-8 answers "The path is not valid
  UTF-8, so no rule can be stored for it" and writes nothing.
- A store that is already damaged: every door refuses, none opens (ruling 206). Seen in
  `t/unit/manager/2703`: WebDAV answers a non-200 and serves nothing, the manager's `read`
  is refused, and `acl-set` is refused ("saving a rule would replace every rule in it"). The
  engine's own render path and `lazysite check` refuse and name it by the same existing
  code (`t/tools/126`, `t/tools/411`); neither was changed. A damaged file is repaired from
  the command line, as before: this change does not rewrite it.

# Tests

- t/unit/lib/2705: for each of five names (an accented letter composed and decomposed, CJK, an
  emoji, a combining sequence) and each spelling (characters, bytes, a leading slash, a doubled
  slash, a dot segment), `_acl_allows`, `_acl_denied` and `gating_for` find the rule, and
  `save_acls`, `rekey_path` and `forget_path` write and remove under the one key.
- t/unit/manager/2704: the same five names under a read and write list and under a draft rule
  (the file in the private store only, no same-name docroot copy, the folder present): the MCP file tools, the control API's file actions with the
  path in the query and in a JSON body, WebDAV and an engine page read, for an excluded and a
  permitted caller.
- t/unit/manager/2703: a rule on the accented path and on another leaves a store that
  decodes with the key as the file system's name; the rule governs the file on the manager
  and on WebDAV (excluded and permitted account); `acl-get` and `acl-remove` find it; a
  non-UTF-8 key is refused by `save_acls` with the store unchanged; a damaged store is
  refused by every door.

# Seen and left

- `Data::Access` asks `_acl_allows` and `Manager::Data` calls `load_acls` and `_acl_norm`, so both
  read the canonical key; `DomainRewrites` and `FrontDoor` only test that `acls.json` exists.
  None was measured with a non-ASCII table name.
- A character string in the Latin-1 range that was never flagged as characters (`"caf\xE9"` made
  from a byte read in some code path) cannot be told from the byte 0xE9, so it is taken as the
  byte. JSON decoding flags non-ASCII strings, so MCP and the control API's bodies are not
  affected.
- A store written by an earlier version with a non-ASCII key, if it decodes, holds the name
  as UTF-8 text and is read as the same bytes now; one that does not decode is the damaged
  store above.
- Account and group names that are not ASCII were not exercised beyond being written as
  text (untested).

# Docs

- `docs/SECURITY.md` has a row: any account that may set a rule (a manager with `acl-set`)
  could, by choosing such a path, leave every WebDAV path refused until the store was
  repaired from the command line.
