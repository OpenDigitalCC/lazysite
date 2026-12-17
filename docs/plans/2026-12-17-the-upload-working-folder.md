---
title: "The upload working folder"
subtitle: "SM1577: how the three archive actions make, extract into and clean up a working folder today, and one helper that makes it new, extracts into its resolved path and removes only what it made"
brand: plain
---

# Purpose and scope

This is a design plan. It changes no code and runs no test. It answers SM1577 (`docs/feature-requests/SM1577-a-theme-or-layout-upload-works-in-a-temporary-folder-another-user-can-name-first.md`), asks 1, 1a, 2 and 3.

It holds:

- the three working folders as they are today (section 2);
- one shared helper or three local changes (section 3);
- extraction and clean-up, with every refusal return (sections 4 and 5);
- the tests that exist and the tests to add (sections 6 and 7);
- build steps (section 8) and questions for the owner (section 9).

# How to read the references

- Paths are in the worktree `.claude/worktrees/wt-plan1577`, branch `claude/sm1577-a-plan-for-the-upload-working-folder`, at commit `cf9751de8`. Line numbers are from that tree.
- "Not found" means I searched and the thing is not there. "Unconfirmed" means I could not check it and say so.
- Names that do not exist yet are proposals and are marked new.
- No figure here is measured. The Archive::Zip refusal is the filing's own finding (RI-003), not repeated here.

# 1. What the filing asks

SM1577 (`:37-44`)
: Ask 1: each folder is made new under the temporary directory the process is given. Ask 1a: each archive is extracted into the resolved path of its folder, in all three places. Ask 2: clean-up removes only the folder this call created. Ask 3: a test per action shows a folder at the old name is neither used nor removed, and the folder is gone after success and after a refusal.

Ruling 370
: Manager code only, no new hook. Its own text is not in the tree I read; the filing applies it (`:44`).

# 2. The three working folders today

| | Theme upload | Catalogue actions | Manifest install |
|---|---|---|---|
| Made at | `Themes.pm:2193-2194` | `Layouts.pm:147-148` | `Layouts.pm:955-956` |
| Name | `/tmp/lazysite-theme-$$` | `/tmp/lazysite-layouts-$$` | `/tmp/lazysite-layout-install-$$` |
| Made with | `make_path`, which succeeds on a folder already there | the same | the same |
| Archive written | `upload.zip` (`:2196-2200`) | `release.zip` (`:154-157`) | `pkg.zip` per package (`_download_extract`, `Layouts.pm:772-795`) |
| Extracted into | `$tmp_dir/extracted` (`:2202-2203`), unresolved path (`:2249`) | `$tmp_dir/extracted` (`:159-160`), unresolved (`:175`) | `$tmp_dir/layout` and `$tmp_dir/theme-NAME` (`:960`, `:979`), unresolved (`:792`) |
| Cleaned by | `_cleanup_tmp` (`Themes.pm:2449-2452`), pattern `^/tmp/lazysite-theme-\d+$` | `_cleanup_tmp_layouts` (`Layouts.pm:417-421`), pattern `^/tmp/lazysite-(?:layouts\|layout-install)-\d+$` | the same |

Facts that shape the design.

1. `TMPDIR` is read nowhere in the three (the paths are literal).
2. The theme upload computes `realpath` of the extract folder (`Themes.pm:2205`), tests it for undef (`:2206-2209`) and then does not use it: `extractTree` is given `"$extract_dir/"` (`:2249`). The two layout places never resolve.
3. `_cleanup_tmp` has one caller, the theme upload (`Themes.pm:2198`-`2255`). `_cleanup_tmp_layouts` is called from `Layouts.pm:150`, `:222`, `:329`, `:470`, `:962`, `:968`, `:999`.
4. The catalogue folder is made by `_fetch_release_zip` (`Layouts.pm:120`). On success it hands the folder to its caller, which owns clean-up (`:118-119`, `:199-200`). Its two callers are `action_layouts_install` (`:209`) and `action_layouts_release_contents` (`:427`).
5. Layouts depends one way on Themes (`Layouts.pm:19-22`). Both already load `Lazysite::Manager::Common` (`Themes.pm:22`, `Layouts.pm:17`).
6. `File::Temp` is in the SBOM (`dist/config/sbom-deps.json:140`) and used inline by the manager (`Upload.pm:671`, `Domains.pm:796`).

# 3. One helper or three local changes

Recommendation: one helper.

The three places repeat the same four steps (make, write, extract, remove) and the filing's four asks apply to each in the same words. Three local changes would repeat the same call and the same clean-up rule three times, and the pattern guards (`Themes.pm:2451`, `Layouts.pm:420`) would be replaced three times. One helper is one place to test the symbolic-link case.

Where: `lib/Lazysite/Manager/Common.pm`, the module both files already load. It is manager code, so ruling 370 holds, and there is no hook. Names (new, proposals):

`make_working_dir($kind)` (new)
: Calls `File::Temp::tempdir( "lazysite-$kind-XXXXXX", DIR => File::Spec->tmpdir )`. The folder is created by this call or the call fails (mode 0700). It then resolves the path with `realpath` and returns the resolved path, or undef. It records the resolved path in a file-scoped hash of folders this process made.

`remove_working_dir($path)` (new)
: Removes `$path` with `File::Path::remove_tree` only if `$path` is a key in that hash, then deletes the key. Any other path is left alone and nothing is said. No pattern on `/tmp`.

Returning the resolved path means every path built under it is already resolved, so ask 1a is met once, for all three, and `$extract_real` in `Themes.pm:2205` is no longer needed. That is also the only form that works on a temporary directory behind a link (the filing's macOS `/tmp` and `/var`, `:35`).

The three call sites keep their own `rm -rf` replaced by `remove_working_dir`. `_cleanup_tmp` and `_cleanup_tmp_layouts` are removed (section 6 names the test that pins the second).

# 4. Extraction into the resolved path

- Theme upload: `Themes.pm:2193-2194` becomes `make_working_dir('theme')`, with a refusal when it returns undef (a new return, section 5). `:2202` builds `extracted` under the resolved path, so `:2249` extracts through a path with no link in it. Lines `:2205-2209` go.
- Catalogue: `Layouts.pm:147-148` becomes `make_working_dir('layouts')` and `:159-160` and `:175` follow without further change.
- Manifest install: `Layouts.pm:955-956` becomes `make_working_dir('layout-install')`. `_download_extract` (`:772`) is handed `"$tmp_dir/layout"`, built under the resolved folder, so `:792` is fixed by its caller. Its own `make_path` (`:777`) stays.
- Unconfirmed: that Archive::Zip's refusal covers only a link in the destination path and no other component (the filing reproduced it on ai-dev, `:33`). The test in section 7 proves the fix on this host's Archive::Zip.

# 5. Clean-up by the created path, on every return

The rule: the call removes the path `make_working_dir` returned to it, once, on every exit.

Recommended shape: the action makes the folder, calls an inner sub that does the work and returns its result, and removes the folder once after it returns, inside an `eval` that rethrows. One exit means no return can forget. Today each return calls the cleaner by hand, and an exception in `_install_theme_from_dir` (`Themes.pm:2254`) is not caught, so the folder would stay. That is a leak I found, not one the filing names.

Returns after the folder exists, as found:

Theme upload (`Themes.pm`)
: `:2198` cannot write the upload; `:2208` cannot resolve (goes with `:2205`); `:2214` cannot read the zip; `:2222` absolute path; `:2226` zip slip; `:2238` symbolic link (kind `blocked`); `:2242` dangerous file type (kind `blocked`); `:2251` extraction failed; `:2256` the result of `_install_theme_from_dir`, success or refusal. Refusals before the folder (`:2178`, `:2186`) need nothing.

Catalogue (`_fetch_release_zip`, `Layouts.pm`)
: through `$fail` (`:149-153`): `:155` cannot write, `:163` cannot read, `:169` absolute, `:170` slip, `:174` extraction failed, `:181` cannot read extracted dir, `:188` unexpected shape, `:198` no `layouts/`. Refusals before the folder (`:126`, `:132`, `:135`, `:139-141`, `:144`) need nothing. On `ok:1` the caller removes: `action_layouts_install` at `:222` (cannot read layouts dir) and `:329` (end, before its own "no layouts" refusal at `:334-335`); `action_layouts_release_contents` at `:470`.

Manifest install (`action_layout_install`)
: `:962` layout download or extract failed; `:968` layout install failed; `:999` after the themes (theme errors are returned in the result, not as a refusal). Refusals before the folder (`:932`, `:935`, `:938`, `:948`, `:953`) need nothing.

For the two Layouts actions the same inner-sub shape applies. `_fetch_release_zip` is the exception: it hands a live folder to its caller on success (a fact kept, `:118-119`). There the `$fail` closure and the two callers stay as they are, each calling `remove_working_dir`. The `eval` shape is built in the two callers.

# 6. The tests that exist

The grep of `t/` for the actions and cleaners finds:

`t/unit/manager/104-a-layout-install-cleans-up-after-itself.t`
: Changes. It builds `/tmp/lazysite-layouts-$$` and `/tmp/lazysite-layout-install-$$` (`:30-31`). Its first two subtests test the pattern guard (`:34-53`); the guard goes, so they are replaced by the registry test of section 7. Its third (`:55-87`) looks for downloads under `"$install_dir/"` (`:70`); it changes to read the folder the call made (set `TMPDIR` to a folder the test owns and look under it). It also holds `plan skip_all` for a missing Archive::Zip (`:56-57`), against the suite's rule that a test that cannot do its work fails (lint 912); it is removed when the file is touched.

`t/unit/manager/06-layouts-browser.t`
: Unchanged in intent. It drives `action_layouts_install`, `action_layouts_release_contents` and refusals through a stubbed LWP (`:16-30`, `:292`, `:632`). They are the regression net for the catalogue path. No `/tmp/lazysite-` name is read there (grep).

`t/integration/336-the-managers-theme-upload-refuses-what-every-other-way-in-does.t`
: Unchanged. It drives `theme-upload` through the manager (`:70-73`): an ordinary install, a link, a dangerous file, an over-limit archive. It is the regression net for the theme path.

`t/unit/processor/17-theme-upload.t`
: Unchanged. It drives `theme-upload` through the manager API: a good zip, a zip slip, no `layouts[]`, a missing layout, no `theme.json` (`:103-184`). It is the third regression net for the theme path. It reads no working-folder name (grep).

`t/unit/mcp/61-a-theme-installs-from-a-zip-over-mcp.t`
: Unchanged. Install, refusals (`:182-205`), no mirror for a refusal.

`t/lint/15`, `23`, `87`, `265`, `t/integration/114`, `t/unit/lib/18-git-guarantee.t`
: They name the actions. Not read in full; Unconfirmed whether lint 15 (write-guard parity) classes a new function in Common as a writer. Run it in build step 1.

Not found: any existing test through a temporary directory reached by a symbolic link, and any test of a pre-made folder at the old name.

# 7. New tests (proposals)

Per SM1549 a fix extends an existing file. Layouts subtests go in 104; the theme subtests go in 336 (its server runs `action_theme_upload` for real, `:70-73`) or in a new unit file only if 336 cannot set `TMPDIR` for its server (Unconfirmed; step 3 settles it).

The helper (in 104)
: Subtests for `make_working_dir` and `remove_working_dir`: two calls give two different names; a folder pre-made at a name the call would have taken is not the one returned (the name is not predictable, so the test pre-makes the old name instead); the returned path is its own `realpath`; `remove_working_dir` on a path it did not make removes nothing and a pre-made `lazysite-theme-NNN` beside it survives.

Ask 1a: a temporary directory reached by a link
: Each of the three actions runs with `TMPDIR` set to a symbolic link to a real folder the test made. The archive is a real zip (the theme with `theme.json` and `assets/main.css`; the layouts through the LWP stub of 06; the manifest install through a stubbed `_http_get` that returns real zip bytes). The assertion is `ok:1` and the installed file is there. These tests are given the real `_download_extract` and `extractTree`, not the stub 104 uses today (`:63-70`). Sabotage: put the unresolved path back at the `extractTree` call; the test must fail with "Extraction failed" on this host's Archive::Zip.

Ask 3: a pre-made folder at the old name
: With `TMPDIR` unset, the test makes `/tmp/lazysite-theme-$$` (and the two layout names) with a marker file, and a second case where the old name is a symbolic link to a decoy folder. After the action the marker and the decoy are untouched, no `upload.zip` or `release.zip` is in them, and the call succeeded. The folders are removed by the test's `END`.

Ask 3: gone after success and after each refusal
: A table of refusals per action (the list in section 5), each leaving `TMPDIR`'s folder with no `lazysite-*` entry. The theme refusals are made by archives: a link, a dangerous type, a slip entry, an unreadable zip, a theme with no `theme.json` (the last is the `_install_theme_from_dir` return). The layouts refusals are made by stubbed responses: a zip with a slip entry, a zip with no wrapper, a zip with no `layouts/`. One case dies inside `_install_theme_from_dir` (stubbed to `die`) and the folder is still removed.

Ask 2: only the created path
: The registry test above, plus a case where the action is handed a hostile `TMPDIR` containing `lazysite-theme-1`: the call removes its own folder and leaves `lazysite-theme-1`.

Lints touched: a new function in Common for 02 and 06; no new file, so 676 and 209 do not apply (File::Temp is already in the SBOM). 118: the tests use `site_tempdir`, not a bare `tempdir`, where they build a docroot.

# 8. Build steps, in order

1. Add `make_working_dir` and `remove_working_dir` to `Common.pm`, with the registry. Run lint 15 and 87 for the new names. Write the helper's subtests and run them.
2. Change the theme upload (`Themes.pm:2170-2257`) to the helper with the one-exit shape; delete `_cleanup_tmp` (`:2449`). Add the theme tests of section 7; run 336, 17 and 61.
3. Change `_fetch_release_zip` and its two callers; run 06 and the new catalogue cases.
4. Change `action_layout_install` and `_download_extract`'s caller; delete `_cleanup_tmp_layouts` (`Layouts.pm:417`). Rewrite 104's subtests; run it.
5. Run the sabotage of ask 1a on one action; restore.
6. Update `docs` only where they name `/tmp/lazysite-*` (grep before; Not searched here). CHANGELOG entry with `(PENDING)`.
7. Lints 02 and 06 on the changed Perl; 912 and 118 on the changed tests; 09, 210 and 244 on the filing's status note.

# 9. What this does not do

- It does not read an error text out of Archive::Zip into the refusal. "Extraction failed" stays (`Themes.pm:2251`, `Layouts.pm:174`).
- It does not sweep folders left by an old process or an old release.
- It adds no hook and touches no extension.

# 10. Questions for the owner

1. One helper in `Common.pm` (recommended) or three local changes?
2. `File::Spec->tmpdir` for the base, which reads `TMPDIR` and falls back to `/tmp` (recommended)?
3. Remove the pattern guards entirely and trust the registry (recommended), or keep the pattern as a second check?
4. Name Archive::Zip's reason in the "Extraction failed" refusal? Recommended: no, a separate filing, so this one stays a safety fix.
5. A sweep of stray `/tmp/lazysite-*` folders left by past releases? Recommended: no, and say in the release note that they may be removed by hand.
6. Release: with SM1582, after 0.17.14, as the filing says (`:29`)? Recommended: yes, the one edge release.

# 11. The owner's decisions

The owner took the recommendation on all six questions on 17 December 2026 ("go with your recommendations on all the plan questions"):

1. One helper in `Common.pm`, not three local changes.
2. The base is `File::Spec->tmpdir` (it reads `TMPDIR` and falls back to `/tmp`).
3. The pattern guards are removed, and the registry is trusted.
4. The "Extraction failed" refusal does not name Archive::Zip's reason here; that is a separate filing, so this one stays a safety fix.
5. No sweep of stray `/tmp/lazysite-*` folders from past releases; the release note says they may be removed by hand.
6. It ships with SM1582, after 0.17.14, in the one edge release.
