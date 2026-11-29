---
id: SM1461
title: "SM1461: the site user a refusal names can read the store files the command it is sent to run reads"
subtitle: "The CLI's `acl` commands read user-settings.json for display names. On a host where the web server writes that file, the site user the refusal names cannot open it."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-17
raised-by: "the 0.17.0 field walk (T2.2)"
area: auth
status-note: "SHIPPED (0.17.3): BUILT ON n864: option D (ruling 272), a site's stores belong to its own group; the check names a wrong group, a web user outside it and a file the site user cannot read, and fix-perms hands the stores over. Options A, B and C were left out by the ruling."
---

# What the walk found

`acl set` then `acl remove`, run as the site user the SM1447 refusal names, logged

    [WARN] [store] cannot read user-settings.json - it exists and this process
    cannot open it ... Permission denied

so the user the refusal sends the operator to cannot read every store file the command touches.

# What is behind it

Reproduced with a user-settings.json this process cannot open: `acl list` (and the commands that
return a rule) log the warning and carry on. The read is `Settings::display_names_block`, which
`Manager::Files` adds to every rule it returns so a surface can show a person's name beside the
login. The CLI sets `AUTH_DIR` for it on purpose (SM778): `acl ... --json` has carried
`display_names` since then. So the command does use the file, and an unreadable one is answered as
the fourth state (`display_names_readable` false), not as an empty name list. That part is right.

The file is written by `Settings::_write_json_atomic`: a temp file, `secure_write_perms` to 0660,
the group set to the directory's, then a rename. It is owned by whoever wrote it. On a host where
the web server's user writes it (every manager save of an account), the file is that user's, group
the directory's, mode 0660. The directory is owned by the site user with the web group and is
setgid 2770, so the site user holds the directory but is neither the file's owner nor in its group:
it falls to the "other" bits, which are empty. `acls.json` is the site user's own because the CLI
wrote it, which is why the walk saw one readable and one not.

SM428 chose 0660 "because the CLI and the www-data CGI both write here". That holds where the CLI
user is in the web group, and fails where it only owns the directory.

`lazysite check` run as the site user reports this file only as "not readable by the CGI"; it does
not say the site user, who is told to run the commands, cannot read it.

# The decision

Who may read a store the web server wrote? The options:

A
: Mode 0664 at creation for the stores a CLI command reads (user-settings.json, groups-settings.json,
  acls.json, address-profiles.json). Protection then rests on the directory (2770 admits only the
  owner and the group), and these files hold account names, emails, comments and token lifetimes.
  A site whose `auth/` is more open than 2770 would expose them; the check would have to refuse
  that directory mode first. It needs a SECURITY.md register entry.

B
: Leave the modes at 0660 and make the site user a member of the web group. This is a host
  change (root), not the engine's; `check` would name it (the user, the group, the command).

C
: Have the CLI write what the web server owns through the web server's user, never by the site
  user. Rejected before: the CLI exists for the host where nothing is running.

Recommendation: B for the engine, with the check naming it. A is simpler for the operator but
trades a stored-secret posture for convenience, which is the release manager's to rule.

Where this stands now (rulings 310, 311, n902): on a Hestia host with a pool conf the stores' group is the pool
conf's `GROUP=` (`www-data`), setgid, the pool runs as the site user and keeps that group as its one supplementary
group, and `lazysite check` takes that as the model. Option D below is what was built for a host with no pool conf
and is kept as the record of the decision.

D
: A site's stores belong to its own group. The stores directory the engine writes (lazysite/auth,
  lazysite/forms) is owned by a per-site group, the site user's own group, setgid: directories
  2770, files 0660. The web server's user is a member of each site's group, which is host setup
  (the engine never runs usermod or sudo; the check names the command). The site user and the web
  user can both read and write, and other sites cannot. The engine's writers already create files
  0660 in the directory's group (`Settings::_write_json_atomic`: a temp file, `secure_write_perms`
  to 0660, the group of the directory), so under D the file the web user writes is in the site's
  group and the site user reads it. Nothing in the writers changes.

# The ruling

Release manager ruling 272 (2026-11-17): build option D, a new option added to this filing. B is
withdrawn: adding the site user to the shared web group gives it every site's web-group files on a
multi-site host. A and C are not built.

# What was built (n864)

- `lazysite check` (section 5d) names, with the real docroot, group and user names and the exact
  command (`lazysite check` spells the command through `Lazysite::Util::check_command`): a stores
  directory whose group is the shared web group or a group the site user is not in; a web user
  that is not in the site's group (`usermod -aG SITEGROUP WEBUSER`, an operator command); a store
  file the site user cannot read (the case in the field). It reads the web user from
  `LAZYSITE_WEB_USER` (default `www-data`). The checks that asked whether the CGI holds group
  access (traversal, write, the group of the writable directories) now accept any group the web
  user is a member of, not only the shared one, so a store in the site's group is not reported as
  a fault by them.
- `check --fix` (and so `lazysite repair` and `lazysite-fix-perms --apply`, which delegate to it)
  hands the stores to the site's group, directories 2770 and files 0660, only where the web user is
  already in that group; otherwise it moves nothing and the check names the `usermod` to run
  first, so the web server never loses a store it is writing.
- The installer and the deploy are unchanged: they provision the serving group, and the move to
  the site's group is the repair above, once the host setup is done.

# The request

R1
: Rule A, B or C.

R2
: Either way, `lazysite check` run as the site user names a store file it cannot open, the owner,
  the mode and the fix, as it does for the walks SM1447 and SM1458 cover.
