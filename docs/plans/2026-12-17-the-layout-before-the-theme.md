---
title: "The layout before the theme"
subtitle: "SM1582: how a refusal for a missing layout can say what to do, offer the install, and how the Appearance page and the getting-started text can say that a layout comes first"
brand: plain
---

# Purpose and scope

This is a design plan. It changes no code and runs no test. It answers SM1582 (`docs/feature-requests/SM1582-a-new-user-is-shown-that-a-theme-needs-its-layout-installed-first.md`), its five asks, in the filing's order (sections 3 to 7).

It also holds the code each ask touches, the build order (section 8), what is not done (section 9) and questions for the owner (section 10).

# How to read the references

- Paths are in the worktree `.claude/worktrees/wt-plan1582`, branch `claude/sm1582-a-plan-for-the-layout-before-the-theme`, at commit `d3d3a167b`. Line numbers are from that tree.
- SM1580's filing is read from branch `claude/file-sm1580-a-newcomer-finds-the-platform-and-the-release` with `git show`, not checked out.
- "Not found" means I searched and the thing is not there. "Unconfirmed" means I could not check it and say so.
- Names that do not exist yet are proposals and are marked new.
- No figure here is measured. The one number in section 4 is a proposal for the owner.

# 1. Order of work

This plan builds after SM1577 (`docs/plans/2026-12-17-the-upload-working-folder.md`). The filing says so (`SM1582...md:29`): the one-step install runs the layout install, which extracts a zip through the same working folder, and on a host whose temporary directory sits behind a link that extraction fails until SM1577's fix is in. Nothing here changes the working folder, so the two plans touch different lines, but the one-step test (section 4) needs the fix to pass on such a host.

# 2. What is there today

The refusal
: `_install_theme_from_dir` collects the declared layouts that have no `layout.tt` (`Themes.pm:2305-2309`) and returns `{ ok => 0, error => "Theme targets missing layout(s): ..." }` (`:2310-2313`). It has no `kind`, no field, no remedy. It is the only text; it is not changed by the caller.

Who reaches it
: The theme upload (`Themes.pm:2254`), the catalogue install, which installs each layout before its themes (`Layouts.pm:321-322`; its comment at `:249` names this sentence as the message a layout-less release gets), and the manifest install (`Layouts.pm:988`). Each hands the result on: the upload returns it, the catalogue puts it in a per-theme result (`{ source, %$r }`), the manifest install pushes `"$tname: $tr->{error}"` into `theme_errors` (`Layouts.pm:995`), a string, so the kind and the names are lost on that path; the layout is installed first there (`:967`), so the refusal cannot arise on it in practice, which is Unconfirmed beyond reading the code.

The installs
: `action_layout_install` takes `{ layout, theme?, all?, update?, activate? }`, reads the manifest, installs the layout package and the default theme, and never activates unless asked (`Layouts.pm:917-935`, with the SM176 note). `action_layouts_install` installs a whole release by tag (`Layouts.pm:204`). Listing: `action_layouts_manifest` (`:840`) reads the repo's `manifest.json` and marks each layout installed or not; `action_layouts_available` (`:475`) lists the installed ones.

The grants
: `manage_themes` unlocks `theme-activate`, `theme-copy`, `theme-delete`, the listings and the MCP tools including `install_theme` (`Capabilities.pm:217-231`). `manage_layouts` unlocks `layout-activate`, `layout-install`, `layout-delete`, `layouts-manifest` and the MCP tools `install_layout` and `list_layout_catalogue` (`Capabilities.pm:232-245`). The cookie gate for `theme-upload` is `manage_themes` (`Actions.pm:913`); for `layout-install` it is `manage_layouts` (`:808`). An operator passes the capability gate (`lazysite-manager-api.pl:1040-1043`, its comment). A token client has `install_theme` over MCP (`lazysite-mcp.pl:1885-1897`, cap `manage_themes`); `layout-install` is in the token map (`Actions.pm:270`); `theme-upload` is in none I read (Not found in `Actions.pm:60-100`, `:260-285`).

How a refusal carries a kind and fields elsewhere
: A refusal is a hash with `ok => 0`, a `kind`, often a `field`, and an `error` that says what to do. Examples in the manager: `too-large` and `blocked` in the same upload (`Themes.pm:2187`, `:2238`, `:2242`); `invalid` with `field` (`Account.pm:161`); `in-progress` with the running job as a field (`Backups.pm:987`); `bad-encoding` in the MCP upload (`lazysite-mcp.pl:4304`, `:4308`). The dispatchers write `audit_detail`, then `kind`, then `error` to the trail (`t/lint/115-a-refusal-says-what-it-refused-and-what-to-do.t:143-145`). Lint 115 holds rules for content-write refusals and a ceiling on short bare verdicts in `Files.pm` only (`:118-129`); it does not reach `Themes.pm`, so it will not fail the new refusal, and the new refusal follows its rule by choice. A success may carry a `next` sentence (`Themes.pm:2166`, `lazysite-mcp.pl:4289`).

The Appearance page
: `starter/manager/appearance.md`. The Installed card (`:17-26`), the Browse-the-repo card (`:28-38`, catalogue filled only when Refresh is clicked, `:36`), the Upload card (`:40-52`) and the repo setting (`:54-`). `loadAll` reads `themes-list-all` and `layouts-available` (`:143-176`). With no layout `renderInstalled` writes "No layouts installed - install one from the catalogue above." (`:205-208`). The catalogue is below that card, not above it. The upload card says the theme "Installs under the active layout" (`:43`); the code installs under each layout the theme names (`Themes.pm:2352-2354`). `uploadTheme` shows `d.error` and nothing else (`:457-477`). The page does not know the caller's grants; other pages ask `whoami` and read `capabilities` (`extension-config.md:190-195`, `data.md:1400-1408`). There is a node-run test of this page's script, `t/unit/manager/208-the-appearance-page-activates-on-its-own-domain.t`.

Tests that pin the sentence
: `t/unit/processor/17-theme-upload.t:165-177` (`/missing layout/i`), `t/unit/mcp/61-a-theme-installs-from-a-zip-over-mcp.t:197` (`qr/missing layout/`). The phrase "missing layout" stays in the new text.

# 3. Ask 1: the refusal says what to do

Change `Themes.pm:2310-2313` to return (names new):

kind
: `missing-layout`.

missing
: the array of names, one per layout, as the refusal's field (the filing's "missing names as a field").

error
: one sentence: `Theme targets missing layout(s): default. A layout is installed before a theme: from Setup > Appearance (Browse the repo), or with install_layout / layout-install.` The first clause is today's text, so tests 17 and 61 still match.

offered
: new. `true` when the configured repository lists every missing layout, `false` when it lists none or not all, and absent when the repository could not be read. The sentence in `error` then ends with "The repository offers it." or "The repository does not offer it; check layouts_repo." or says nothing of the repository.

next
: new. The call that follows, as other results do: for a refusal the page reads `offered`; over MCP, `install_layout layout:'default', then install_theme again`.

audit_detail
: `missing-layout: the theme targets default, which is not installed - install it from the layouts repository, then upload again`, the shape lint 115 asks of its rules.

Whether the repository offers a layout needs `action_layouts_manifest`'s read (`Layouts.pm:840-860`, one HTTP get, `:761-769`, timeout 30). Themes cannot import Layouts, since Layouts imports Themes (`Layouts.pm:20`). `Files.pm` already requires Themes at call time (`:383`, `:775`); Themes does the same with Layouts, in a new function `layouts_offered(@names)` in `Layouts.pm`, which returns a hash name to 1 or 0, or undef when the manifest is unreadable. It reads the repository only on this refusal.

The refusal needs the manifest read to be bounded: a timeout of 5 seconds is a proposal for the owner (the existing one is 30, `Layouts.pm:764`), and a failure leaves `offered` absent and the refusal otherwise complete. Section 10 asks.

Over the catalogue and manifest installs the same hash is inside a per-theme result, so `kind` and `missing` come through with no further change (`Layouts.pm:321-322`).

# 4. Ask 2: the upload can install the layout too

Recommendation: the page makes two calls, and the server offers, never installs. No new action, no change in grants.

The server
: A refusal with `offered => true` is the offer. For the page and for an agent it names the calls: `next` (above) and a field `install_with` (new): `[ { action: 'layout-install', layout: 'default' } ]`. `layout-install` installs the layout and its default theme and does not activate (`Layouts.pm:917-935`). Over MCP the same offer is the field, and the agent calls `install_layout`, then `install_theme` again. Nothing is installed by the refusal.

The page (`appearance.md`, `uploadTheme` `:457-477`)
: When `d.kind === 'missing-layout'` and `d.offered`:

- a caller whose `capabilities` (from `whoami`, as `data.md:1403-1407` does) hold `manage_layouts`: a confirm (as `installLayout` uses `mgConfirm`, `:564-566`) naming the layouts and saying it installs each with its default theme and activates nothing; on yes it posts `layout-install` per layout, then posts the held file again to `theme-upload`;
- a caller without it: the refusal's text, plus "Ask someone who holds manage_layouts to install it." The server's own gate (`Actions.pm:808`) still refuses a call without the grant; the page's check is a courtesy and not the control.
- `offered` false or absent: the refusal's text only.

The file is held in the click handler's closure (`e.target.result`, `:462-464`), so it is posted again without asking for the file.

Why two calls: one new server action would need `manage_themes` and `manage_layouts` checked inside one request. The gate for each is on the action name (`Actions.pm:808`, `:913`); a combined action has no entry that fits both. Two calls keep each grant where it already is. The cost is a half-done state if the second call fails: the layout is installed and the theme is not. That state is the one the user would have reached by hand, and the page says so.

Tests for the half-done case are in section 7.

Operator and `whoami`
: Whether `whoami` reports `manage_layouts` for an operator, who passes the gate without holding it, is Unconfirmed (`Users.pm:100-125` reports the grant from the account's settings). If it does not, the operator would see the "ask someone" text on a page whose call would succeed. Step 4 of section 8 reads this first. The recommended page rule is: show the confirm to an operator and to a holder.

# 5. Ask 3: the Appearance page shows the state first

In `starter/manager/appearance.md`:

1. When `layouts-available` returns none, `loadAll` (`:143-176`) shows a note at the top of the page, above the Installed card, in the page's note style (`mg-note mg-note-info`, as `:22`): "This site has no layout yet. Install a layout from Browse the repo below, then add themes." It loads the catalogue itself, so the user is not asked to click Refresh (`:36`). With a layout installed the note is not drawn.
2. The empty text in `renderInstalled` (`:205-208`) says "below", and not "above" as it does now.
3. The Upload card says which layouts a theme may target: "Installed layouts: a, b." or "none installed yet". `loadAll` already holds the list (`:155`). The sentence "Installs under the active layout" (`:43`) is replaced by "Installs under each layout its theme.json names; every one must be installed."
4. With no layout installed, the Upload button is disabled and says why. This is a proposal (section 10): the refusal teaches either way, but an upload with no layout always fails.

Not found: any other page that tells a new user a layout comes first. `starter/lazysite/templates/docs/features/configuration/themes.md` and `layouts.md` were not read for order and are Unconfirmed.

# 6. Ask 4: the getting-started text says it in order

SM1580's filing (read with `git show`) asks the Docker guide to start from nothing and end with the sysop (`SM1580...md`, ask 2). SM1582 asks that its last steps add: sign in, install a layout (Setup > Appearance, Browse the repo), then add a theme.

- The Docker guide, `installers/docker/README.md`, which SM1580 rewrites. This plan adds its two sentences to SM1580's text; it does not write SM1580's quick start. Build after SM1580's branch lands, or hand the two sentences to its builder (section 10).
- The agent recipe `install-theme` (`Capabilities.pm:788-795`, rendered in `docs/reference/quickstarts.md:12-17`) names only the WebDAV put and `activate_theme`; it has no layout step. A first step "call install_layout, if no layout is installed" goes in that table, and the rendered file is regenerated by whatever builds it (Unconfirmed which tool; read `docs/reference/quickstarts.md`'s header).
- The "Setup > Appearance" path is the filing's wording; the menu's own label was not checked (Unconfirmed).

# 7. Ask 5: tests (proposals)

A fix extends an existing file (SM1549). New cases:

The refusal: `t/unit/processor/17-theme-upload.t` (extends case 4, `:165-177`)
: A theme naming `not-installed`: `kind` is `missing-layout`; `missing` is `['not-installed']`; the text carries the remedy; `offered` is absent when no repository is reachable (the default in the test).

Repository has it, and does not: same file, with `Layouts::_http_get` replaced by a stand-in returning a manifest (the stub pattern of `t/unit/manager/06-layouts-browser.t:16-30`, and of 104)
: `offered` is `true` for a layout in the manifest, `false` for one not in it, absent when the stand-in fails; each with the sentence it should carry.

MCP: `t/unit/mcp/61-a-theme-installs-from-a-zip-over-mcp.t` (extends `:197`)
: `install_theme` of a theme for a missing layout returns the `kind`, `missing`, `install_with`, and installs nothing (no mirror, as `:203`).

One-step install, both grants
: A page-script test in the style of `208` (node, stubbed fetch): the refusal with `offered`, `whoami` with `manage_layouts`: the page posts `layout-install` and then `theme-upload` with the same bytes, in that order. With a stand-in repository and a real zip, an integration case on 336's server (`t/integration/336...t`) installs the layout and then the theme and finds both on disk. On a host with a linked temporary directory it passes only after SM1577.

Without `manage_layouts`
: The page shows the "ask someone" sentence and posts nothing; and the API, called directly by a caller without the grant, is refused by its gate (`Actions.pm:808`).

The half-done case
: `layout-install` succeeds, the second `theme-upload` is refused (a bad zip): the page says the layout is installed and the theme is not.

Empty state
: Page script, no layout: the top note is drawn, the catalogue is requested, the upload button is disabled, the empty text says "below". With one layout: no note, the upload card names it.

Lints on the changes: 02 and 06 for Perl, 912 for the tests, and the page lints that name `appearance.md` (24, 108, 109). Lint 115's second rule is a ceiling on `Files.pm` only (`:118-129`); the new refusal needs no change to it.

# 8. Build steps, in order

0. SM1577 is built and landed first (section 1).
1. Add `layouts_offered` to `Layouts.pm` with the bounded read; its test with a stand-in repository.
2. Change the refusal at `Themes.pm:2310-2313`; extend tests 17 and 61. Read how the manifest install reads the theme errors (`Layouts.pm:988`, `:995`) and keep it intact.
3. Add `install_with` and `next`, and the MCP test.
4. Read what `whoami` returns for an operator (`Users.pm:100-125`); settle the page's rule for the confirm.
5. The page: the confirm and two calls, the empty-state note, the upload card's text, the button state. Extend a page-script test beside 208.
6. The Docker guide sentences and the `install-theme` recipe (after SM1580's text exists).
7. CHANGELOG entry with `(PENDING)`; lints 02, 06 on the Perl, 912 on the tests, 24, 108 and 109 on the page.

# 9. What this does not do

- It adds no hook and no new action; both installs keep their grants.
- It does not install a layout without the user's confirmation, on any surface.
- It does not make `theme-upload` available to a token client; MCP `install_theme` already is.
- It does not change which layouts a theme may target, or the activation rule (SM176: installing never activates).
- It does not write SM1580's quick start.

# 10. Questions for the owner

1. The page makes two calls and the server only offers (recommended), or one new server action that installs the layout and the theme in one request?
2. May the refusal read the repository's manifest to say whether it offers the layout (recommended: yes, one read on this refusal only, a proposed 5 second timeout, and the refusal is complete when it fails)? Or should the page alone do it, from `layouts-manifest`, which it can already call?
3. Disable the Upload button when no layout is installed (recommended), or leave it enabled and let the refusal teach?
4. Should an operator be shown the one-step offer whether or not `whoami` lists `manage_layouts` (recommended: yes)?
5. Who adds the two sentences to the Docker guide: this plan's builder after SM1580 lands, or SM1580's builder now (recommended: SM1580's builder, from this plan's section 6)?
6. Release: with SM1577, after 0.17.14, as the filing says (recommended: yes).

# 11. The owner's decisions

The owner took the recommendation on all six questions on 17 December 2026 ("go with your recommendations on all the plan questions"):

1. The page makes the two calls and the server only offers; no new server action installs the layout and the theme in one request.
2. The refusal may read the repository's manifest to say whether it offers the layout: one read, on this refusal only, with a 5 second timeout, and the refusal is complete when the read fails.
3. The Upload button is disabled while no layout is installed.
4. An operator is shown the one-step offer whether or not `whoami` lists `manage_layouts`.
5. SM1580's builder adds the two sentences to the Docker guide, from this plan's section 6.
6. It ships with SM1577, after 0.17.14.
