---
id: SM1577
title: "SM1577: a theme or layout upload works in a temporary folder another user can name first"
subtitle: "The theme upload and the two layout installs work in /tmp/lazysite-<kind>-<pid>, a name fixed by the process id, made with make_path, which accepts a folder that is already there. On a host with other local users one of them can make that folder first. The folder ignores TMPDIR, and its clean-up accepts only paths under /tmp."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-15
raised-by: "the owner, 15 December 2026, from a site builder's report about theme uploads on macOS; the code read on main"
area: manager
---

# What happens

Three manager actions unpack an archive in a working folder whose name is fixed:

- the theme upload: `/tmp/lazysite-theme-$$` (`lib/Lazysite/Manager/Themes.pm:2193`);
- the layout catalogue actions: `/tmp/lazysite-layouts-$$` (`lib/Lazysite/Manager/Layouts.pm:147`);
- the layout manifest install: `/tmp/lazysite-layout-install-$$` (`lib/Lazysite/Manager/Layouts.pm:955`).

Each is made with `make_path`, which succeeds when the folder already exists, whoever owns it. The archive is then written into it and unpacked there, and the installed files are copied from it.

The name depends only on the process id. On a host where other local users can write to `/tmp`, such as a Hestia host with several accounts, any of them can make the folder first, or a link with that name, and the upload is written into a folder that user controls.

The folders are always under `/tmp`. `TMPDIR` is not read.

The clean-up removes a folder only when its path matches `^/tmp/lazysite-theme-\d+$` (`Themes.pm:2451`) or `^/tmp/lazysite-(?:layouts|layout-install)-\d+$` (`Layouts.pm:420`). A working folder anywhere else, which the first point asks for, is never removed.

# What the report said, and what the code shows

The report said a theme upload fails on macOS because `/tmp` is a link to `/private/tmp` and the upload is checked against the resolved path (`Themes.pm`, line 2149 in 0.17.2). In 0.17.2 and 0.16.1, that line only checks that `realpath` gives an answer, and it gives one on macOS. So the `/tmp` link does not account for the failure. Its cause is not known; the error text from the Mac would show it. This filing is not about that failure.

# What is asked

1. **Each of the three working folders is made new, under the temporary directory the process is given.** For example `File::Temp::tempdir( 'lazysite-theme-XXXXXX', DIR => File::Spec->tmpdir )`: the name is not predictable, the folder is created by this call or the call fails, and `TMPDIR` is honoured.
2. **The clean-up removes only the folder this call created**, by the path it was handed, and not by a pattern on `/tmp`.
3. **A test for each action shows that a folder already sitting at the old name is neither used nor removed,** and that the working folder is gone after both a success and a refusal.

Ruling 370 holds: this is a change inside the manager's own upload code, with no new hook.
