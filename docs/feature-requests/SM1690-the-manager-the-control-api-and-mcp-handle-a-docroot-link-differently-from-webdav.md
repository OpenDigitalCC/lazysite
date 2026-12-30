---
id: SM1690
title: "SM1690: the manager, the control API and MCP handle a docroot symlink differently from WebDAV"
subtitle: "WebDAV confines a docroot link and rules it by the file it leads to. The manager, the control API and MCP follow it out of the docroot, read it, act on its target and ask no rule on its own name. Filed with no code, as a separate door."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-29
raised-by: "an independent verification of SM1680, through the lazysite dev agent"
area: manager
status-note: "Candidate, no code. The manager, the control API and MCP follow a docroot link to a folder outside it, read a link to a file outside it, delete or move the TARGET of a link (leaving it dangling and moving its rule), write through a live link, and ask no rule keyed on the link's own name. WebDAV does none of these. The same on 31ce57498."
---

# What was reported

By the verifications of SM1679 and SM1680, with symlinks in the docroot. The manager, the
control API and MCP's file tools (they share the manager's path validation):

- (a) follow a link to a FOLDER outside the docroot: read, write, delete, move and copy
  `away/x.txt`, a file outside the docroot, and `acl-set` on such a path copies the file
  into the private store. WebDAV refuses every verb (`resolve_under_docroot` checks that
  the real path of the parent lies inside the docroot and answers 403). The builder did not
  reproduce this one and wrote no test for it.
- (b) read a link to a single FILE outside the docroot. Seen by the check; the same on
  31ce57498. WebDAV refuses a leaf link whose target is outside the docroot.
- (c) delete, move and rename of a link act on the TARGET and leave the link dangling,
  forgetting or moving the target's rule. Seen by the check; the same on 31ce57498. WebDAV
  acts on the link (SM1680: DELETE removes the link, MOVE moves the link).
- (d) a save writes through a live link to its target (a dangling link is replaced by the
  saved file). WebDAV refuses a PUT at a link (SM1679).
- (e) a rule keyed on the link's own name is not asked: the rule of the target alone decides
  (`acl-set` on a link keys the target; a hand-written key on the link's name governs
  nothing on these doors). WebDAV asks both (SM1680). The same on 31ce57498.

# Why it is a separate filing

It is a different door from the two filings that found it. WebDAV keeps its confinement in
its own resolver; the manager's path validation is another function, which the manager, the
control API and MCP share. Whether to refuse a docroot link as WebDAV does, or to allow
named linked folders and rule them, is a decision about the manager's confinement, not a
change inside either filing.

# Not done

No code. Nothing in SM1679 or SM1680 changes it. Items (b) to (e) were seen by the
check, and the builder wrote no test for them; (a) the builder did not reproduce.

# Docs

- `docs/SECURITY.md`: the rows for SM1679 and SM1680 name it in their residual risk.
