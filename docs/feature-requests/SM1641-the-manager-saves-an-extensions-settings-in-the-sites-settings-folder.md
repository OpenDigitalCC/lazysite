---
id: SM1641
title: "SM1641: the manager saves an extension's settings in the site's settings folder"
subtitle: "On a site whose settings folder is beside the docroot, extension-save answered ok and wrote the settings into a new folder inside the docroot, which nothing reads; the file the extension reads was untouched."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - extension-save and its reads resolve config_file through Lazysite::Paths::site_path, so the settings folder beside the docroot is the one written. A save removes a stray settings *.conf left inside the docroot (not the same file, not through a link, never lazysite.conf) and says so in the audit row; lazysite-check names the folder. Tests: unit/manager/1641."
raised: 2026-12-23
raised-by: "the lazysite testing agent, edge test of 0.17.21, 23 December 2026"
area: manager
---

# What happened

On a site in the 0.17.21 container, whose settings folder is beside the docroot (`<site>/html-lazysite/`, docroot `<site>/html/`):

- `extension-save` for Form SMTP answered `ok` with the changed keys, and the audit row said so.
- The save made a new directory `<docroot>/lazysite/forms/` inside the docroot and wrote `smtp.conf` there (mode 0660) with a lock file.
- The file the installer laid and the mailer reads, `<settings folder>/forms/smtp.conf`, was untouched. The manager reported the settings saved and the mailer went on with the installed file.
- A second save answered `changed: []`, because the manager read its own copy back.
- `GET /lazysite/forms/smtp.conf` answered 404, so the stray copy was not served in that check. With a password saved, it would hold the password inside the docroot.

# Cause

`action_extension_save` wrote `"$DOCROOT/$config_file"` and the read side (`action_extension_read`, and the repeating-section read and prepare steps) built the same form. A descriptor's `config_file` is site-relative and begins `lazysite/`, written when the settings folder could only be inside the docroot. On a site whose settings folder is inside the docroot the two paths are the same file, which is why no test saw it. `t/lint/37` scanned for the literal `<docroot>/lazysite`; the word held in a descriptor field was invisible to it.

# Reach

Every extension that declares a `config_file`: Form SMTP, AI forms, Briefs, Data tables, Odoo, OpenID Connect, Payments, Persistent runtime, Remote sync (git-sync), Visitor Stats, Pandoc (Branded PDF creation) and XMPP notifications, each `lazysite/<name>.conf`; and Logging and the Bad-URL auto-blocker, whose `config_file` is `lazysite/lazysite.conf`, the site's own file. On a beside-the-docroot site a save of any of them wrote into `<docroot>/lazysite/` and the extension went on with its own file. The Bad-URL auto-blocker wrote a second `lazysite.conf` there, not the site's.

Every shipped descriptor's `config_file` is empty or begins `lazysite/`. No other shape is declared.

# What was changed

- One resolver in `lib/Lazysite/Manager/Extensions.pm`, `_extension_conf_path`: a `config_file` beginning `lazysite/` is that path under the settings folder as `Lazysite::Paths::site_path` resolves it for this docroot (as `nav_file` is, SM850); any other name stays under the docroot, as before; a name that climbs out with `..` is refused. The read, the repeating-section read, the repeating-section prepare and the write all go through it.
- A stray copy from an earlier save: on the next successful save of that extension, where the settings folder is not the in-docroot one, a regular file at `<docroot>/<config_file>` is removed with its lock file, and the folders that leaves empty up to but not including the docroot. Only when the two paths are different files by real path. The stray copy is not read and not merged: what an operator typed into it was never in effect. The save's audit row says what was removed (the path, no content).
- `lazysite-check` reports a `<docroot>/lazysite/` that holds only settings files and their locks on a site with its settings folder beside the docroot: it names the path, shows no content, and says to save the extension again or delete the folder. A stray `<docroot>/lazysite/` with anything else in it is reported as before, as an engine tree in both places.
- `t/lint/37` flags a path built as a docroot variable joined to a descriptor field by name (`config_file`, `conf_file`, `store_file`).

# What an operator who saved settings on an affected site should do

Settings saved in the manager on a site whose settings folder is beside the docroot did not take effect. Save them again after upgrading: the save writes the settings folder's file and removes the stray copy. Check that no password-bearing file is left in `<docroot>/lazysite/` (`lazysite-check` names it).

# What was not done

- The stray copy is not read or merged, so a value typed only into it is lost, by design.
- The stray `<docroot>/lazysite/lazysite.conf` is never deleted: on a half-migrated site it is probably the old site conf. `lazysite-check` reports that folder as an engine tree in both places and the operator decides.
- Other manager code that builds `"$DOCROOT/..."` from content-relative values (backups, themes, files, site packages, briefs' orphan check) was read and is about the content tree, not the settings folder; none was changed.

# From the independent review

Fixed in the fix round:

- F1: the stray's removal followed a linked parent folder. Every component of its path below the docroot must now be a real folder (checked with lstat), and the parent's real path must sit under the docroot's, before any file or folder is removed; otherwise nothing is removed and the audit note says the copy was left because a folder on its path is a link.
- F2: only a settings file is removed: a name ending `.conf` that does not start with a dot.
- F3: a stray `lazysite/lazysite.conf` is never removed; `lazysite-check` gives a stray folder holding a `lazysite.conf` the engine-tree-in-both-places finding.
- F4: the auto-blocker and Logging save the site's `lazysite.conf` through the site-settings writer, so one lock covers the read, the change and the write, and the change is recorded in the settings history.
- F5: nothing is removed unless the real file exists.

What stays: the lint 37 shape still misses a docroot path built in ways it does not name; the fix round is not reviewed again unless the coordinator says so.
