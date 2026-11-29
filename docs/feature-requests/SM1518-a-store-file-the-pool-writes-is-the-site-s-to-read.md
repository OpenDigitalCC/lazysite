---
id: SM1518
title: "SM1518: a store file the pool writes is the site's to read, and no one else's"
subtitle: "On edge at 0.17.7 the pool left the heal stamp in www-data's group, where the site user cannot read it, and a form submission file world-readable."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-28
raised-by: "the 0.17.7 rollout's check on edge.explore, and the sites agent walking the 0.17.7 test plan (G4)"
area: permissions
status-note: "SHIPPED (0.17.8): CANDIDATE: R1 built on n894 (heal stamp takes the directory's group); R2 and R3 wait on the host facts (tmp/hestia-sm1518-diag.sh)."
---

# What was seen

The 0.17.7 rollout's check on edge:

```text
[ warn ] lazysite/auth/groups-healed (0660, www-data:www-data) cannot be read by the site user ispadmin
```

During the 0.17.7 test plan the site owner's listing of lazysite/forms/ showed:

```text
-rw-r--r-- www-data www-data 118 submissions/zz78-kept.jsonl
```

The submission file was 0644. The `.rules` file beside it was 0640. The check's line "nothing in
lazysite/auth/ or lazysite/forms/ is world-readable" ran before the file existed.

# What is known

- `write_heal_stamp` (`lib/Lazysite/Auth/Verify.pm`, SM1497, 0.17.4) writes a temp file,
  chmods it 0660 and renames it. Unlike every other store write, it does not call
  `Lazysite::Util::secure_write_perms`, which gives a file its directory's group. Whatever
  writes the stamp keeps its own group.
- Since 0.17.6 the engine's anonymous traffic runs in the pool (`lazysite@.service`, run as the
  web server's user). The unit sets no `UMask=`, so the pool runs under systemd's default
  umask of 0022. A store file the pool creates with a bare open is created 0644.

# What is not known yet

These are read on the host by `tmp/hestia-sm1518-diag.sh`:

- the group and setgid bit of lazysite/auth and lazysite/forms/submissions on edge;
- whether ispadmin is in www-data's group, or www-data in the site's group;
- the umask the pool's workers run with.

If those directories are setgid to the site's group, a file created in them already takes that
group, and the www-data group on both files means they are not.

# What is asked

R1
: The heal stamp takes its directory's group, as every store write does. Built on n894; its test
  (t/unit/auth/77) fails on the old code.

R2
: The pool creates store files 0660 or narrower. Either the unit carries `UMask=0007`, or the
  pool sets the umask when it starts, as the CGI path's writers set their mode explicitly. A test
  proves that a form submission written by a pool worker is not world-readable.

R3
: The check's world-readable line holds for files written after it ran: `lazysite check --fix`
  repairs a 0644 store file, and the line names one when it finds it.

Filed by the lazysite developer agent.
