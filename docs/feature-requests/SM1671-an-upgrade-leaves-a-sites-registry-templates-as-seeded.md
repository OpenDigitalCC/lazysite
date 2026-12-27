---
id: SM1671
title: "SM1671: a registry template the installer has no record of stays at an earlier release's text"
subtitle: "An upgrade replaces a registry template the installer laid and the site has not changed. A copy it has no record of is kept for good, and the release notes say every seeded copy is kept."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - raised by the testing agent from the edge site on 27 December 2026. Corrected the same day: install.pl replaces a recorded, unchanged registry template on upgrade, so the first reading (no upgrade ever replaces one) was wrong. Built 27 December: a copy that is byte for byte an earlier shipped template is replaced with or without a record, with a test. Open: lazysite check does not report a differing template."
raised: 2026-12-27
raised-by: "the lazysite testing agent, from the edge site, 27 December 2026"
area: installers
---

# What was seen

On 27 December 2026 the edge site, on 0.17.20, served an `llms.txt` with the text of an earlier release ("(SM825)", "documentation and site pages") and a sitemap with no `<lastmod>`. The testing agent read the changelog entries for SM1665 and SM1669, which say a site seeded from an earlier release keeps its template, and concluded that the upgrade to 0.17.22 would change neither file on edge.

# Correction, 27 December 2026

This filing first said that a registry template is laid only when the site has none, so no upgrade replaces one. That was read from `installers/hestia/install-hestia.sh` (lines 119-126), the older hand-run hook, without reading the installer an upgrade runs. It was wrong. What follows replaces it.

The four registry templates last changed before 0.17.22 on 7 November 2026 (56b6ec7f7). So the older text on edge at 0.17.20 is what that release's own template writes, and shows nothing about what an upgrade does.

# What the code on main shows (db75a9223)

`dist/config/classification.json` (lines 157-162) puts `starter/lazysite/templates/registries/*` in the `seed` bucket. `compute_plan` in `install.pl` decides, for each file that is not engine code:

- its bytes equal a listed earlier shipped version (`_old_shipped_sha`, lines 2527-2533): replaced. The list holds one file, `smtp.conf.example`, and no registry template (lines 2584-2596);
- the site's `lazysite/.install-state.json` has no entry for it and the file is on disk: kept, and the release's checksum is recorded as its baseline (lines 2598-2616);
- it has an entry and the file's checksum equals the entry: replaced by the release's file (lines 2632-2642);
- it has an entry and the checksum differs: kept (lines 2643-2664).

`installers/hestia/install-hestia.sh` lays a template only when the site has none and writes no state entry.

So:

1. A site whose templates `install.pl` laid, and which has not changed them, receives the release's templates on upgrade. SM1665 and SM1669 reach it.
2. A site that changed a template keeps it. That is intended.
3. A site whose templates were laid by something that wrote no state entry (the older Hestia hook, a hand copy) keeps them at the first upgrade, whatever their text. After it the baseline is the release's checksum, the file differs from it, and every later upgrade keeps it too. Such a copy stays at an earlier release's text for good, though nobody changed it.

# What is asked

1. A test that names a registry template: provision, change the shipped template, upgrade, and see the site's copy replaced; a changed copy kept; a copy with no state entry kept. No test does this today (`t/tools/03-install-pl.t` covers seed files in general).
2. Case 3 is closed: the checksums of every shipped version of the four templates join `_old_shipped_sha`, so a copy that is byte for byte an earlier release's is replaced whether or not it has a state entry. The versions come from `git log --follow` of each template.
3. `lazysite check` reports a registry template that differs from the release's own, so an operator can see that a site writes its registries from an older or a changed template.
4. The release notes are corrected. The 0.17.22 entries for SM1665 and SM1669, and `UPGRADE.md` (line 703), say a site seeded from an earlier release keeps its template. That holds only for a changed copy or one with no state entry.

# Built on 27 December 2026: asks 1, 2 and 4

- `_old_shipped_sha` in `install.pl` gains the four templates: ten checksums, every version a release shipped before 0.17.22 (`llms.txt.tt` four, the other three two each), taken from `git log --follow` of each file. The three intermediate versions of 26 December 2026 were never in a release and are not listed.
- The ten files are fixtures under `t/fixtures/registry-templates-shipped/NAME/`, each named by its sha256.
- Test `t/tools/1671-an-upgrade-replaces-a-registry-template-left-at-an-earlier-text.t`, by the real `install.pl`: the list and the fixtures are one set and the shipped template is not in it; each of the ten with no state entry is replaced, keeps its mode and is named in the summary; the same with the entry an older install wrote and with a baseline a preserve moved; a changed copy is kept with or without an entry; a missing template is laid. On the installer before the change 24 of its 79 checks fail (the list, the copies with no entry, the moved baseline); the copies with an older install's entry were already replaced.
- `UPGRADE.md` and a new changelog entry say what is replaced and what is kept. The 0.17.22 entries are left as released.
- A site that kept an earlier shipped template on purpose, byte for byte, loses it at the next upgrade, reinstall or provision: the installer cannot tell it from an untouched copy (ruling 354, n953). The summary names the file. One changed line keeps it.
- When a template changes again, the version it replaces must join the list. Nothing enforces that yet.

Not built: ask 3, the `lazysite check` report.

# Not shown

- An upgrade on a real host. Test 1671 runs the real installer on a scratch site.
- How the edge site's templates were laid, and whether its state file has entries for them. The testing agent's pass after the upgrade to 0.17.22 will show whether the four registries change.
- How many sites were first laid by the older hook.

# Until this is built

If an upgraded site still writes its registries from an earlier text and has not changed its templates, an operator copies the four files from the release's `starter/lazysite/templates/registries/` over the site's own.

# Related

- SM1665, SM1669 (the template changes), n953 (the list of earlier shipped versions), SM1357 (the registries).
