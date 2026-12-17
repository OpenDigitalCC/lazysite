---
id: SM1577
title: "SM1577: a theme or layout upload works in a temporary folder another user can name first"
subtitle: "The theme upload and the two layout installs work in /tmp/lazysite-<kind>-<pid>, a name fixed by the process id, made with make_path, which accepts a folder that is already there; another local user can make it first. They extract through the unresolved path, which Archive::Zip refuses when it holds a link, so on macOS every upload says Extraction failed."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-15
raised-by: "the owner, 15 December 2026, from a site builder's report about theme uploads on macOS; the code read on main"
area: manager
status-note: "SHIPPED (next release) - Common::make_working_dir (new folder under File::Spec->tmpdir, resolved path, 0700) and remove_working_dir (only a folder this process made) serve the theme upload, catalogue actions and manifest install; removed once on every exit. Tests: t/unit/manager/104."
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

# Why a theme upload fails on macOS (RI-003)

The first report put the failure down to a check against the resolved path; the code makes no such comparison (0.17.2 line 2149 only checks that `realpath` answers). The reporter's follow-up of 15 December 2026 gave the real cause.

The manager said "Extraction failed": `extractTree` did not return `AZ_OK` (`Themes.pm:2249`). Archive::Zip 1.68 (Apple's system Perl 5.34; Debian 13 has the same version, and the refusal was reproduced on ai-dev on 15 December 2026: through a linked directory `extractTree` returns 2, into the resolved one 0) refuses to extract through a path that has a symbolic link in it: "Could not extract /tmp/lazysite-theme-23687/extracted/theme.json safely: /tmp is an existing symbolic link" (`_extractionNameIsSafe`). On macOS `/tmp` is a link to `/private/tmp`. The same zip extracted under the home directory worked. The code resolves the folder (`$extract_real`) and then extracts into the unresolved one.

The same call is at `Layouts.pm:175` (the catalogue) and `Layouts.pm:792` (the manifest install's packages). Moving to `File::Spec->tmpdir` alone does not cure it: on macOS that is under `/var/folders`, and `/var` is a link to `/private/var`. Any host whose temporary directory sits under a link fails the same way.

# What is asked

1. **Each of the three working folders is made new, under the temporary directory the process is given.** For example `File::Temp::tempdir( 'lazysite-theme-XXXXXX', DIR => File::Spec->tmpdir )`: the name is not predictable, the folder is created by this call or the call fails, and `TMPDIR` is honoured.
1a. **Each archive is extracted into the resolved path of its working folder** (`realpath`, as `$extract_real` already computes in the theme upload), in all three places, so a temporary directory under a symbolic link (macOS `/tmp` and `/var`) works. A test extracts through a temporary directory reached by a link.
2. **The clean-up removes only the folder this call created**, by the path it was handed, and not by a pattern on `/tmp`.
3. **A test for each action shows that a folder already sitting at the old name is neither used nor removed,** and that the working folder is gone after both a success and a refusal.

Ruling 370 holds: this is a change inside the manager's own upload code, with no new hook.
