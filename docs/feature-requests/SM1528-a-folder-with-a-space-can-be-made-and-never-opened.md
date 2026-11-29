---
id: SM1528
title: "SM1528: a folder with a space can be made and never opened"
subtitle: "The manager's list strips every character outside letters, digits and four marks from its path while mkdir keeps them, so a folder made as \"Alone Together\" is asked for as \"AloneTogether\"; and a confined account's page load is refused on every load."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-29
raised-by: "the sites agent, from an audit-trail read on a site"
area: manager
status-note: "SHIPPED (PENDING) on n904 (claude/n904-sm1528-folder-paths): R1 one character rule, the strip removed from list; R2 git-status skips the scope check; R3 the refusals name the cause. t/unit/manager/985, t/integration/826."
---

# What was seen

On a site, an account confined to one content folder (a `dav_scope`) used the manager's Files page
(origin `ui`) and the audit trail showed:

- mkdir `<folder>/Alone Together` ok; mkdir `<folder>/UNITED Crucible` ok.
- list `<folder>/Alone Together/` refused, repeatedly: invalid-path, "'<folder>/AloneTogether' is not a
  listable folder - list an existing folder inside the site". mkdir `<folder>/Alone Together/Images` ok.
- `git-status` on `/` refused, "denied: outside dav_scope", on every manager page load for this account,
  with no action by the user.

# Why

1. `action_list` (`lib/Lazysite/Manager/Files.pm`) ran `$dir_path =~ s{[^a-zA-Z0-9/_.-]}{}g` on its path.
   Every other files action goes through `validate_path`, which accepts the space. So the folder is made
   with its space and listed without it, and the refusal names a path the user never typed.
2. `git-status` takes no path. `_confine_scope` (`lazysite-manager-api.pl`) read the `/` an action with no
   path defaults to, and refused it for any account whose scope does not cover `/`. `files.md` and `edit.md`
   call it on every load to decide whether the per-file History control is offered.
3. The refusal for an unlistable folder said "does not exist, or it resolves outside the site tree" for
   every cause. A scope refusal on a files action said "outside your assigned scope" and nothing more.

# What was built

R1, one rule for a path's characters. `Common::path_char_fault` refuses NUL, the other control characters
and DEL, naming the character ("it contains the newline character (U+000A)"), and shows the path with it made
visible. `validate_path` asks it (so mkdir, read, save, save-binary, move, copy, delete, upload and the rest
inherit it) and `action_list` asks it; the strip is gone. A space, a parenthesis, an apostrophe, a comma, an
ampersand and an accented letter are names. Existing folders with a space list, open, rename and delete.

Survey of every place that cleans a path or a name by stripping rather than refusing:

| Where | What it strips | Done |
|---|---|---|
| `Manager/Files.pm` `action_list` | everything outside `[a-zA-Z0-9/_.-]` from the folder path | removed (R1) |
| `Manager/Files.pm` cache keys (3 places, `s{[^A-Za-z0-9._-]+}{_}g`) | a host or content-root name into a cache file name | left: not a request path; the key names a file under the cache |
| `Manager/Extensions.pm` (2 places) | `[^a-zA-Z0-9_.\/\-]` from an extension script name | left: names an installed script, matched against the registry afterwards |
| `Manager/Layouts.pm`, `Themes.pm` (about ten places) | `[^A-Za-z0-9_-]` from a layout or theme name | left: identifiers, not paths; `Themes.pm` 1928 already records that silently turning `Lumen!` into `Lumen` is the same fault and was handled there |
| `Manager/Sessions.pm`, `StartPage.pm`, `Preview.pm`, `Account.pm`, `Git.pm`, `lazysite-manager-api.pl` (user name and code strips) | account names and codes | left: not paths |
| `lazysite-mcp.pl` `_preview_page` | `..` from a page slug | left: builds a preview URL slug, not a file the tool writes or lists; not read further, named here for the release manager |
| `lazysite-dav.pl` | none that strip a path by character class | none |

R2, which of the two options. The pages do not skip the call: `GIT.enabled` also gates the per-file History
control, and a confined account that can read a page's versions should keep it. `git-status` instead answers
within the account's reach, by no longer being asked about `/`: `_confine_scope` treats it as it treats a `list`
that names no folder (nothing named, nothing to check). An unconfined account never reaches that sub, so its
answer is byte for byte what it was. A confined caller (a scope that does not reach the docroot) is answered
`enabled` alone, the one field the History control reads: no health, commit count or lock about the whole
site (`Files::action_git_status`). The operator and an account whose scope reaches the docroot are unchanged.

R3, the words. The not-listable refusal names the path as given and the cause that applies, in this order:
outside the folders this account may use (the scope is named), does not exist (and how to create it),
resolves outside the site (a symlink or a mount), is a file. A scope refusal on a manager files action says
the scope is the account's, names it, tells the account to ask the site owner, and says a whole new site is an
operator action (Domains -> Add domain). Kinds and codes are unchanged; the MCP and WebDAV scope refusals keep
their own wording.

# Tests

- `t/unit/manager/985`: mkdir, list, save, read, move, copy and delete of folders named with a space, a
  parenthesis, an apostrophe, a comma, an ampersand and an accented letter; control characters refused by name;
  the four refusal causes. Fails on main (every folder subtest, the refusal names).
- `t/integration/826`: a confined cookie account's `git-status` is answered, the scope still refuses
  `/sites/other` in the new words, a space folder is made and opened. Fails on main.

# Not changed

`t/unit/manager/157` names the old wording in a comment only; no assertion read the old text.
