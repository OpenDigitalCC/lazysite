---
title: "The pay page ships with payments"
subtitle: "SM1587: how the payments extension provides the pay page, how a site gets it and loses it, what happens to a site that already has pay.md, and the tests, docs and risks"
brand: plain
---

# Purpose and scope

This is a design plan. It changes no code and runs no test. It answers the filing SM1587 (`docs/feature-requests/SM1587-the-pay-page-ships-with-payments.md`). The owner chose "ship with payments" on 15 December 2026, so that choice is settled and is not asked again.

The plan holds what happens today (section 2), the change (section 3), how a site gets and loses the page (section 4), the upgrade of sites that already have `pay.md` (section 5), the tests (section 6), the docs (section 7), the risks (section 8) and the owner's questions (section 9).

# 1. How to read the references

- Paths are in the worktree `tmp/wt-sm1587`, branch `claude/sm1587-a-plan-for-the-pay-page-with-payments`, at commit `2111ed030` (the filing's commit). Line numbers are from that tree. Every citation was read at its line.
- "Not found" means I searched and the thing is not there. "Unverified" means I did not run or read far enough to be sure, and I say so where it matters.
- Names of hooks, functions, files and tests that do not exist yet are proposals and are marked new.
- Ruling 370 (core stays small, features are extensions): its own text is not in the tree I read; its use is, as the filing states it. The plan holds to it as the filing and SM1490 apply it: core gains at most a generic hook that names no extension.

# 2. What happens today

## 2.1 The page

- `starter/pay.md` is stamped `provenance: lazysite-starter` and `starter_role: content` (`starter/pay.md:2-3`), is public (`auth: none`, `:6`), and declares `query_params` `order` and `access_token` (`:8-10`). Its form posts to `/cgi-bin/lazysite-pay.pl?start=1` (`:31`) and its script asks `/cgi-bin/lazysite-pay.pl?csrf=1` for the visitor token (`:56`). The page shows a form only when the link carries both values; otherwise it tells the visitor to ask the shop for the link again.
- The page carries no amount, currency or price. The comment at the top of the file says so and says it must not be given one (`starter/pay.md:13-23`, the rule at `:17`).

## 2.2 How a starter page is installed

- The manifest marks a file as starter content when it matches `starter_content.patterns` (`^starter/[^/]+\.md$`) and does not match `keep` (forgot, logout and the two search pages): `dist/config/classification.json:375-385`, applied by `is_starter` in `tools/build-manifest.pl:216-222` and set on the entry at `:320`.
- A file `starter/<name>.md` installs to `{DOCROOT}/<name>.md`, bucket `seed` (`dist/config/classification.json:189-191`).
- A new site gets no starter files unless `--starter` asks: `install.pl:1013-1016` sets `$NO_STARTER` for a fresh install, for `--no-starter`, and for a site whose state recorded `starter: none`. The plan then skips any starter entry the site does not already have (`install.pl:2016-2023`).
- So a site with a pay page today got it because it was provisioned with `--starter` (or predates SM1285). A site made without `--starter` has no `pay.md` today. The filing says the page "is laid on every site made with `--starter`"; that matches. `card-payments.md:329-331` says the same: "A site made without them copies `pay.md` to its own content and changes the wording".

## 2.3 How starter pages are removed

- `lazysite starter --list` and `--remove-unmodified` run `cmd_starter_pages` (`install.pl:3181-3234`; the install.pl flags are `--list-starter` and `--remove-starter`, `:296-297`). It walks the manifest entries that carry `starter` (`:3190-3191`). A page is "unmodified" when it still carries the provenance stamp (`_has_starter_provenance`, `:3237-3249`) and its bytes match the checksum the install state recorded or the one this release ships (`:3194-3197`). Everything else is "edited" and is kept (`:3198`).
- Removal deletes the `.md` and its cached renders (`remove_page_file`, `install.pl:3137-3160`).
- Note: the walk is over the manifest. A page that is no longer in the manifest is not listed and not removable by this tool. This matters in section 5.
- The test is `t/tools/281-lazysite-starter-removes-only-what-was-never-edited.t`. It provisions a site with `--starter` (`:44-48`), lists `pay.md` among the pages expected unmodified (`:63-64`), and asserts the audit line "6 page(s)" (`:109`).

## 2.4 How an extension is installed, enabled and disabled

- The descriptor `extensions/<id>.pl` installs to `{DOCROOT}/../extensions/` (`dist/config/classification.json:6-8`). The extension's `lib/` modules install beside it (`:12-14`), and its `assets/`, `templates/` and `manager/` directories install beside it (`:18-20`). Directory rows for the payments payload are at `dist/config/classification.json:816-838`; the `manager` row is `:836`. There is no `pages` directory in the pattern at `:19`.
- The payments extension is a `contract` extension, born disabled and executed only while listed (`extensions/payments.pl:12-15`, `:51-52`). "Enabled" means the extension is listed under `extensions:` in `lazysite/lazysite.conf` (`lazysite-processor/layout.pm:830-851`).
- The request path does not read descriptors. It reads `lazysite/extensions.index.json`, which is rewritten when an extension is enabled, disabled or saved, and by the upgrade (`lib/Lazysite/Manager/Extensions.pm:722-726`). The processor's `_extension_entries` returns the index entries of the extensions that are on, and of those whose required extensions are on (`lazysite-processor/extensions.pm:109-125`).

## 2.5 What an extension may provide to a site today

- Declarations are checked against `%KINDS` in `lib/Lazysite/Extensions/Hooks.pm`. A kind that is not marked `live` is refused at the index build, with a message naming its slice (`:268-272`).
- `panels` (H-8) is live: a manager page in the payload's `manager/` directory, served at `/manager/<id>-<name>` only while the extension is on and only to a holder of the page's capability (`Hooks.pm:140-150`). The processor resolves it in `_extension_page` (`lazysite-processor/extensions.pm:243-261`), after the site's own page and the engine's pages have been looked for: `lazysite-processor.pl:1517-1527`.
- `assets`, `components` and `template_vars` (H-10) are live (`Hooks.pm:163-168`).
- `system_pages` and `docs` are named and not live (`Hooks.pm:170-171`). SM1490 plans to make them live to move Odoo's sign-in page and manual out of core (`docs/feature-requests/SM1490-odoo-leaves-core-entirely.md:40`). Test `t/tools/330-an-upgrade-rebuilds-the-extension-hook-index.t:51-63` uses `system_pages` as its example of a hook this engine still refuses.
- No live hook provides a public site page at a site-chosen path. The filing says so: "No extension provides a site page today" (`SM1587...md:19`). I found no other filing that asks for it (a search of `docs/feature-requests` for `site_pages` finds only SM747 and SM1587).

## 2.6 How the processor serves a page the site does not have

The order in `lazysite-processor.pl`:

1. The site's own `<base>.md` in the content root. If it is absent, a system page (`login`, `claim`, `forgot`, `logout`, `account`, `maintenance`, `402`, `403`, `404`: `:233`) falls back to the docroot, then to `lazysite/templates/system/` (`:241-255`, `:1498-1501`).
2. Then the engine's `/docs` page or home page, only if the site has neither an `.md` nor a `.url` for the path (`:1506-1515`).
3. Then an enabled extension's manager panel (`:1517-1527`).

The path-confinement check lets an engine page or an extension panel come from outside the content root (`:1894-1896`). An engine page's render caches in the `_engine` host slot, not beside the source (`:1567-1573`), so serving it puts no `.html` file in the docroot. A site's own page always wins: each fallback runs only when the site's file is absent (`:1498`, `:1508-1509`, `:1519`).

## 2.7 What `payments_pay_page` is

- The setting `payments_pay_page`, label "The pay page a link opens", is `extensions/payments.pl:118-120`. The note gives the default `/pay`: "A path on this site, default /pay: it starts with / and has no query, fragment or space" (`:120`). The filing cites `:120` for the default; the key is at `:118` and the default is in the note at `:120`. There is no `default =>` field; the default is applied by the reader: `$cfg->{payments_pay_page} // '/pay'` (`extensions/payments/lib/Lazysite/Payments/Actions.pm:250`).
- It is listed in `owns.config_keys` (`extensions/payments.pl:138`).
- Its validator accepts any string up to 512 characters that starts with `/` and has no `?`, `#`, whitespace or control character (`extensions/payments/lib/Lazysite/Payments/Config.pm:175-180`). That is wider than the pages the processor can serve (section 8, risk 2).
- Its one reader today is the pay-link action, which hands the path to Odoo's `pay.link` (`Actions.pm:243-250`). The page itself is never told where it is; it is wherever the site put the file.
- The values live in `lazysite/payments.conf` (`Config.pm:77`).

## 2.8 Who names `pay.md` today

- Filing item 4 lists `t/unit/payments/103`, `t/tools/281`, `t/unit/processor/155` and `170`, and `t/unit/manager/420`.
- Read, they split two ways:
  - `t/unit/payments/103` copies the shipped page into a test site: `copy( "$root/starter/pay.md", "$docroot/pay.md" )` (`:33`). It follows the page.
  - `t/tools/281` lists `pay.md` as an unmodified starter page (`:63-64`) and counts six pages in the audit (`:109`). It follows the page.
  - `t/unit/processor/155` writes its own file `pay.md` with `payment: self` (`:78`); `170` writes its own with `browsing-topics: self` (`:91`); `420` writes its own `members/hr/pay.md` (`:301`, `:322`, `:327`). None of the three reads `starter/pay.md`. They use the name `pay` for a made-up page. They need no change, and the filing's item 4 is wider than it needs to be. (Checked by reading each line, not by running them.)
- Other tracked mentions that are prose and must change (section 7): `starter/lazysite/templates/docs/card-payments.md:315-331`, `docs/FEATURES.md:1153-1157`, and the earlier plan `docs/plans/2026-12-10-the-shop-uses-boom-0-62.md:58`, `:228`, `:262`, which cite `starter/pay.md` by line and describe a past state (a dated plan is not rewritten; section 7).

# 3. What the change is

## 3.1 The page moves into the payments payload

The file leaves `starter/` and lives at a new path in the extension's payload, `extensions/payments/pages/pay.md` (new directory). The front matter loses `provenance: lazysite-starter` and `starter_role: content`: the page is no longer starter content, and it must not be listed or removed by the starter tools. The body, the form, the script and the "no amount" rule do not change (filing item 2).

Adding the directory needs, in the build (this is the part most likely to be forgotten):

- a `pages` branch in the extension-file pattern at `dist/config/classification.json:19` and directory rows beside `:836` for `{DOCROOT}/../extensions/payments/pages`, so the manifest classifies the file (lint 676) and the installer lays the directory;
- the extension's own `extension` mark on the manifest entry comes from `extension_of` (`tools/build-manifest.pl:247-249`, matching `extensions/<id>/...`); I read that it matches any file under `extensions/<id>/` and did not run it. If so, a site on a package without the payments extension leaves the page out whole (`install.pl:2008` and the absent-extension rule at `:1695-1714`).

## 3.2 A new generic hook: an extension provides a site page

Core needs one way to serve a page from an extension's payload at a path on the site. Nothing in core serves one today (section 2.5). The proposal is a new live hook kind, with these properties:

- Declaration (records, like `panels`): `{ page => 'pay.md', path => 'Lazysite::Payments::Pages::pay_path' }`. `page` names a file in the payload's `pages/` directory, checked at the index build the way `check_payload_files` checks a panel's page (`Hooks.pm:877-895`: a regular file, not a link, inside the payload). `path` is a fully qualified function the extension owns, as `attrs` and `render` are for assets and template variables (`Hooks.pm:163-168`).
- `path` is called with the hook context and answers the site path the page is served at (or nothing, meaning "no page now"). The payments extension answers from its own configuration: `payments_pay_page`, default `/pay`. Core never reads `payments.conf`, never names `payments_pay_page`, and never names the extension. That keeps lint 321 (`core names no extension`), 335 and 240 untouched.
- The name. The reserved kind `system_pages` (H-10) is used by `t/tools/330` as a refused example and is meant by SM1490 for engine system pages with a different shape. Reusing it would break 330 and blur two meanings. The proposal is a new name, `site_pages`, registered in `%KINDS` beside the others (`Hooks.pm:140-171`). The name is a proposal.
- The processor side is one new function beside `_extension_page` (`lazysite-processor/extensions.pm:243-261`) and one new block beside the panel block (`lazysite-processor.pl:1517-1527`), under the same condition: no draft, no site `.md` for the path (and, as for `/docs`, no `.url`). The function calls `path` through `_call_extension_hook` ("the one door", `extensions.pm:293-305`), which checks the extension and what it requires are on, and that the function is one the index names (`extensions.pm:293-296`). The page is rendered as an engine page, cached in the `_engine` slot (`lazysite-processor.pl:1567-1573`), confined by the same widened check (`:1894-1896`, with a new `_extension_site_page_real` beside `_extension_page_real`, `extensions.pm:281-291`).
- Public by the page's own front matter (`auth: none` in the file). The hook adds no gate of its own and no capability: the page declares what it needs, as a site's page does.
- Core refuses, generically, a path that the engine owns: a system page name (`lazysite-processor.pl:233`), `/docs`, `/assets`, `/cgi-bin`, the manager path, `/` and any path with an empty or dot segment. A refused path serves nothing and is named by `lazysite check` (section 4.4). Which names to refuse beyond these is for the build to read off the processor and prove.
- Two extensions that name the same path: the first by sorted id wins (the order `_extension_entries` returns, `extensions.pm:117`), and `lazysite check` names the clash. Unverified whether `lazysite check` can see the index entries to say so; step 6 proves or drops it.

The hook is generic: any extension may provide a page. It is filed on its own, as the filing asks ("filed on its own, as ruling 370 asks", `SM1587...md:31`), with this plan as its design. SM1573 (the Cache page lists the purges an extension declares) is the form to follow: a small generic filing, built in its own slice, that a later extension feature uses.

## 3.3 What the payments extension adds

- the declaration under `owns.hooks` in `extensions/payments.pl` (next to `panels`, `:246`, and `endpoints`, `:249`);
- `extensions/payments/lib/Lazysite/Payments/Pages.pm` (new) with `pay_path`, which reads the configuration through `Lazysite::Payments::Config` (`Config.pm:77`) and answers `payments_pay_page`, or `/pay` when it is unset, and nothing when the configuration is unreadable or invalid (the page then does not appear, rather than appearing at a wrong path);
- `extensions/payments/pages/pay.md`, the moved file;
- no change to `lazysite-pay.pl` or the start route.

## 3.4 What leaves

- `starter/pay.md` is deleted (a `git mv` in the build).
- `starter/lazysite/templates/docs/card-payments.md:315-331` stops saying "the starter page" (section 7).
- No core file names `payments` or `pay`. The processor block takes a path from a function it was told to call.

# 4. How a site gets the page and loses it

## 4.1 Gets it

1. An operator turns the payments extension on (manager or `lazysite.conf`). That rewrites the hook index (`Manager/Extensions.pm:722-726`), which now carries the `site_pages` declaration and the function name.
2. The next request for the path the function answers, with no `.md` of the site's own there, is served from `extensions/payments/pages/pay.md`.
3. The default path is `/pay`. Changing `payments_pay_page` and saving the extension rebuilds the index; the function is read on the request, so the new path is served at once and the old path 404s. (Unverified: whether a render cached under the old path in the `_engine` slot is ever served; it should not be, because a page is served only after the path resolves to a source, but step 5's test proves it.)
4. A site that already has a `pay.md` of its own at that path keeps serving its own page (section 4.3).

## 4.2 Loses it

1. Turning the extension off removes it from the list `_enabled_extensions` reads (`layout.pm:830-851`) and from the index. `_extension_entries` then skips it (`extensions.pm:119`), so the path answers as any missing page: 404 (or the site's own page if it has one).
2. Nothing is deleted from the site: the page was never in the site's content root. There is no cleanup step and no `--remove-starter` involvement. That is the filing's "a site without payments has no dead page".
3. The `_engine` render slot may still hold the old render of the page. A page is read from that slot only after the source resolved (`lazysite-processor.pl:1576-1580` stats the cache path of a source that exists). I read the code up to `:1680`; I did not read to the end of the serve path, so "a disabled page is never served from a stale render" is a test (section 6, T6), not a claim.

## 4.3 An edited copy, and the site's own page

- The site's page wins, always, in the same way as for `/docs` and the home page (filing item 2; `lazysite-processor.pl:1508-1509`). The hook's block runs only when the site has no `.md` and no `.url` at the path.
- A site that wants different wording copies the shipped file to its own `pay.md` and edits it. Two things follow and the guide must say them:
  - the edited copy is the site's, is never updated by an upgrade, and keeps serving after the extension is turned off (it is an ordinary page, and its form would then post to a start route that no longer answers: the dead-page case again, now by the site's choice);
  - the form's action, its three hidden fields and the script's two routes are what the endpoint needs (`card-payments.md:329-331`, `starter/pay.md:13-23`); a copy must keep them.
- Where does an operator copy it from? Today `starter/pay.md` is laid on the site, so the file is already there to edit. After the change there is no file in the docroot to edit. Options are in question 2 (section 9). `lazysite check` should name a site page that shadows an extension's page, as it does for `/docs` (the comment at `lazysite-processor.pl:288-292` says it does for the manual).

## 4.4 What `lazysite check` says

New lines, in the extension's own checks (`checks => [...]`, `extensions/payments.pl:253`): the path the page is served at; that the site has a page of its own there (shadowing); and, when the extension is on and no pay link binding is set, nothing new (that is already the extension's own state). A generic core line names a clash between two extensions' paths. Names and wording are for the build.

# 5. Existing sites that have `pay.md`

Three kinds of site, and what the upgrade does to each. The upgrade plan treats a file that was in the installed state and is no longer in the manifest this way (`install.pl:2113-2132`): gone already is a no-op; unedited since install is removed (`:2126`, executed at `:2249-2251`, which also drops the cached render, `:3148-3160`); edited since install is kept and a warning is printed (`:2129`, `:2256-2259`).

## 5.1 Never edited, state recorded, payments on

The upgrade removes the unedited `pay.md` and its cached render, and the extension's page appears at `/pay` (or the configured path) in the same upgrade, because the upgrade rebuilds the index (`Manager/Extensions.pm:722-726`). The visitor sees the same page. Unverified in one respect: the order of the two steps inside one upgrade, so a request between them could 404. Step 7's test runs the upgrade and asks after it; it cannot prove the gap is zero. The gap is the length of the upgrade.

## 5.2 Never edited, state recorded, payments off

The upgrade removes the page. `/pay` now answers 404. That is the filing's intent (no dead page), and a visible change for a site that had the page. The page did nothing useful on a site without payments (filing, "What happens"). It may still be linked from a menu: `nav.conf` is the operator's and is not edited; the removal tool names such links (`install.pl:3226-3231`), the upgrade does not. Question 3 asks whether the upgrade should say so.

## 5.3 Edited, or no recorded state

An edited `pay.md` is kept and the upgrade warns "orphan (edited post-install, left in place)" (`install.pl:2256-2259`). It keeps serving as the site's own page. A `pay.md` that was never in the recorded state (a site whose state file was lost, or a site that copied the file by hand) is not in `$stored_files`, so the plan does not touch it (the loop is over the stored state, `:2115`). It stays, unedited or not.

## 5.4 What the tooling no longer sees

An unedited `pay.md` that survives (state lost, section 5.3) is no longer in the manifest, so `lazysite starter --list` and `--remove-unmodified` no longer list or remove it (`install.pl:3190-3198` walk the manifest). It then shadows the extension's page, byte for byte the same until the extension's page changes, and from then on is a stale copy that nothing updates. This is rare and is named as risk 5. Options (question 4): leave it, or teach the starter walk to treat a page that was starter content in an earlier release as one (needs a list of retired starter paths).

## 5.5 Sites that never had it

A site made without `--starter` never had `pay.md` (section 2.2). When it turns payments on it now gets the page. That is the one real gain: today such a site must copy the page by hand (`card-payments.md:329-331`).

# 6. Tests to add

Each is named by what it proves. Numbers are chosen at the build from numbers free on the branch (`t/unit/payments` is at 106, `t/unit/extensions` at 92 on this tree; I did not check other branches). Tests use the real processor as a child with a built index, as `t/unit/extensions/92-an-extensions-panel-is-a-manager-page-it-ships.t` does for panels. None touches a network or a real Odoo.

Hook, in `t/unit/extensions/`:

- T1 a declared site page is served at the path its function answers, from the payload, while the extension is on.
- T2 with the extension off in the conf, the path answers 404, and a name the extension does not declare answers 404.
- T3 a site's own `.md` at the path wins over the extension's page; so does the site's `.url`.
- T4 the path follows the function: a new answer serves the new path and the old path is 404.
- T5 a path the engine owns (a system page, `/docs`, `/assets`, the manager path, `/`) is refused and serves nothing from the extension; a declared page that is not a file in the payload, or is a link, is refused at the index build, naming the extension.
- T6 a render cached before the extension was turned off is not served after (the disabled-page-is-gone proof, section 4.2).
- T7 two extensions naming one path: the first by id serves, and the clash is named.
- T8 core stays clean: lints 321, 335 and 240 pass with the new block (they already exist; the new test reads core for any extension name added by this change).
- T9 the hook is declared in `%KINDS` and `t/tools/330` still refuses `system_pages` (the reserved name is untouched).

Payments, in `t/unit/payments/`:

- T10 `pay_path` answers `/pay` with nothing set, a changed `payments_pay_page` when set, and nothing when the configuration is invalid or unreadable.
- T11 the page the extension ships is the pay page `103` proves today: it names the order, posts it with the token to the start route, carries no amount, and shows no form without both values. `103` is changed to render the page at `/pay` through the hook, with payments listed, and not to copy `starter/pay.md`. Its assertions are kept as they are.
- T12 a site with payments off has no pay page; a site with payments on answers at `/pay` and, with the setting changed, at the changed path (filing item 4).
- T13 a site's own page at the pay path wins and is served after payments is off (the edited-copy case).
- T14 the shipped file carries no `provenance: lazysite-starter` stamp and no `starter_role`, so the starter tools cannot list or remove it.

Install, in `t/tools/`:

- T15 `t/tools/281` follows the change: the unmodified list loses `pay.md` (`:64`) and the audit count becomes 5 (`:109`). A provisioned `--starter` site has no `pay.md`.
- T16 an upgrade from the last release removes an unedited `pay.md` and keeps an edited one with the orphan warning (sections 5.1 and 5.3), run against a state built from the previous manifest.
- T17 the manifest classifies the new file under the payments extension and a package without that extension leaves it out whole (lint 676, and the absent-extension rule).

No change is needed to `t/unit/processor/155`, `170` or `t/unit/manager/420` (section 2.8). If the build finds one reads `starter/pay.md` after all, it follows the page.

Sabotage, as each test's own: make the processor block ignore the site's page (T3 is red); make it ignore the enabled list (T2 is red); put an amount field in the shipped page (T11 is red).

Lints held by the build, by name: 02 and 06 on each Perl file; 321, 335, 240, 391 (extension code) and 676 (new files); 09, 210 and 244 when the new filing for the hook is written; 594 if `docs/SECURITY.md` changes.

# 7. Docs to change

- `starter/lazysite/templates/docs/card-payments.md:315-331`: "The starter page `pay.md` is the page the link opens" and the paragraph that follows say the page is shipped with the starter pages and that a site made without them copies it by hand. Both change: the page comes with the payments extension, at the path `payments_pay_page` names; how to replace it with a page of the site's own (section 4.3); what happens when payments is turned off.
- `docs/FEATURES.md:1153-1157`: "(the starter page `pay.md`)" becomes the extension's page.
- `docs/DEVELOPER.md` (the hooks section, `:265` onward) and `docs/SECURITY.md` (the hook list beside H-8, about `:5009-5020`): the new hook kind, what it serves, that the site's page wins, what core refuses, and that core runs the extension's function only through the one door. The SECURITY entry follows the shape of the H-8 one.
- `UPGRADE.md`: a short entry that an existing site's unedited `pay.md` is removed by the upgrade and the page then comes from the extension (section 5), and that a site with payments off loses `/pay`. The starter section there (`UPGRADE.md:1072-1082`) says "Nothing changes on an existing site"; the entry must not contradict it.
- `CHANGELOG.md`: one entry with `(PENDING)` for the change and one for the hook (lint 199: an entry once).
- `docs/feature-requests/SM1587-the-pay-page-ships-with-payments.md`: its item 4 lists three tests that need no change (section 2.8), and its cited line for the default (`:120`) is the note; the key is `:118`. The status note is updated by the build (lints 09, 210, 244).
- A new candidate filing for the hook, with the next free `SM` number, as ruling 370 asks (`SM1587...md:31`).
- Left alone: `docs/plans/2026-12-10-the-shop-uses-boom-0-62.md` cites `starter/pay.md` by line at `:58`, `:228`, `:262`. It is a dated record of a past state and is not rewritten. `docs/compliance/*` and `CHANGELOG.md:96` mention the page and are release records.

# 8. Risks

1. A new hook is the larger half of this change. The page move is small; the hook is core code that serves a public page, resolved from a function of an extension. It is the one place the processor runs extension code to decide a request's source. The one door (`extensions.pm:293-305`) checks the function is one the index names and the module is the extension's own; a function that dies answers "no page". Cost: that function runs on every request for a path with no page of the site's, a 404 included. It reads a config file. I did not measure it. The build keeps the call off the hot path: only when an enabled extension declares the hook (the index tells), and results held for the request.
2. `payments_pay_page` accepts more than a page can be. Its validator allows `/Pay.Me`, `/a.b`, a path with a trailing slash or a 512-character path (`Config.pm:175-180`); `$base` in the processor is a content path that a page name must fit. A configured path the processor cannot serve would give a pay link (made by Odoo's `pay.link`, `Actions.pm:250`) that opens a 404. The build either narrows the validator to what the processor serves (a change in the payments extension's own config, no core change) or has core refuse such a path and `lazysite check` say so. The first is smaller. Which characters a base may hold is unverified here; step 2 reads it off the processor.
3. A hook path that collides with a system page or the manager path would let an extension claim a page the engine needs. Section 3.2 has core refuse these. The list of names is read off `lazysite-processor.pl:233`, the docs and the assets code, and proven by T5; it is a closed list, and a missing name is a hole.
4. An existing site with payments on could see a short 404 on `/pay` during an upgrade (section 5.1). It is the length of the upgrade; links staff sent that minute fail once and work again. Unverified order of the two steps.
5. A surviving unedited `pay.md` (state lost) shadows the extension's page and goes stale without a tool seeing it (section 5.4). Rare; named.
6. The page's own test, `t/unit/payments/103`, today proves the shipped page in a site made by copying. After the change it proves it through the hook; a failure of the hook and a failure of the page then look alike. T1 to T9 are what separate them.
7. `system_pages` was reserved for SM1490's use. If SM1490 builds `system_pages` first, the two hooks overlap in purpose (a page an extension ships). They differ: `system_pages` is an engine page at a fixed name, served for a feature; this hook is a page at a path the extension's own setting chooses. If the owner would rather one hook, question 5 asks.
8. Not changed and still true: a customer cannot use the link on a site with payments off. The extension is the only thing that answers `/cgi-bin/lazysite-pay.pl?start=1`; with the page gone there is nothing to open. That is the intent.

# 9. Questions for the owner

Each question has options and a recommendation. None re-asks the choice already made ("ship with payments", 15 December 2026) or the points the filing settles: that the page's content and rules do not change, and that a site's own page wins.

1. How does the page reach a site, since no hook for it exists?
   Options: (a) a new generic hook, `site_pages`, as designed in section 3.2: the extension declares a page file and a function that answers its path; (b) the extension's install step copies `pay.md` into the site's content root when it is turned on and removes it when it is turned off, with no new hook; (c) the page stays in the starter and is withheld unless payments is on (a starter flag that depends on an extension).
   Recommended: (a). Ruling 370 asks for a generic hook, and the filing says one is filed on its own. (b) puts a file the operator may edit under the extension's control and needs a "was it edited" rule on every disable, which is what `--remove-starter` is for and what the filing wants to avoid. (c) puts extension knowledge in the installer.

2. Where does an operator get a copy of the page to edit, once it is no longer laid on the site?
   Options: (a) the guide says to copy it from the extension's payload, and the manager's extension card shows the file's path; (b) a manager action "copy the pay page to this site", held by `manage_payments`, which writes `pay.md` to the content root and does nothing if one is there; (c) nothing: a site writes its own from the guide's description of the form.
   Recommended: (b) if the build can do it with the existing page-write routines; otherwise (a). (c) loses the wording that tells a site what the endpoint needs. A write action is a new action on a money extension, so I do not recommend it without your say.

3. What does the upgrade say to a site that has payments off and loses `/pay`?
   Options: (a) a line in the upgrade output and in `UPGRADE.md`; (b) the upgrade also names a `nav.conf` entry that links `/pay`; (c) the upgrade keeps the unedited copy when payments is off, and removes it only when payments is on.
   Recommended: (a). A site without payments never had a working pay page. (c) keeps the dead page the filing exists to remove.

4. A `pay.md` that survived and is unedited, with the state file lost: what happens to it?
   Options: (a) leave it (a rare, shadowing copy); (b) teach `lazysite starter --list` and `--remove-unmodified` a short list of paths that were once starter and no longer are, so such a page is found and removed; (c) the upgrade removes a page at a retired starter path when its bytes match any release's shipped bytes.
   Recommended: (a), named in `UPGRADE.md`. (b) and (c) are code for a case I cannot size: I did not find a count of sites that lost their state.

5. One hook for "an extension provides a page", or two?
   Options: (a) a new `site_pages` hook for pages at a path the extension chooses, and `system_pages` stays for SM1490's engine pages; (b) one hook, `system_pages`, made live here with both uses, with `t/tools/330` moved to another example; (c) wait for SM1490 and build this on its hook.
   Recommended: (a). SM1490 is size L and later; (c) holds a small change for a large one. (b) makes this filing change SM1490's design.

6. Which release builds it?
   Options: (a) with the hook in one release and the page move in the next, so the first can be proved on its own; (b) both in one release, as two commits.
   Recommended: (b). The hook has no user but this page, and a release that carries the hook with no consumer holds code nobody calls. The filing already says "built after 0.17.14".

# 10. The owner's decisions

The owner took the recommendation on all six questions on 17 December 2026 ("go with your recommendations on the SM1587 questions"):

1. The page reaches a site through a new generic hook, `site_pages` (section 3.2).
2. An operator gets an editable copy through a manager action, "copy the pay page to this site", held by `manage_payments`, if the build can do it with the existing page-write routines; otherwise the guide says where the file is in the extension's payload and the extension's card shows its path.
3. A site with payments off that loses `/pay` is told so in the upgrade output and in `UPGRADE.md`.
4. An unedited `pay.md` whose install state was lost is left in place, and `UPGRADE.md` names the case.
5. Two hooks: `site_pages` here; `system_pages` stays for SM1490's engine pages.
6. The hook and the page move ship in one release, as two commits.
