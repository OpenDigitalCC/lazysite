# Assessment 02: the extension system as the seed of a module system

Read-only study of `/srv/projects/lazysite` (working tree as found, 2026-12-11). Paths are relative to that root unless absolute. Counts are `wc -l` or a grep I ran; "not verified" marks inference. Scratch script: `tmp/ext02-core-names.pl` (a coarse regex count of non-comment core lines per extension name, so the figures in section 3 are indicative, not exact).

## Summary

1. A real loader and contract exist and are younger and stricter than the legacy descriptor. The seed is the SM1369 hook index: `lib/Lazysite/Extensions/Hooks.pm` (1544 lines), `Owns.pm`, `Declared.pm`, `lib/Lazysite/Extensions.pm` (248) and the processor part `lazysite-processor/extensions.pm` (497).
2. An extension is a Perl script that prints a JSON descriptor on `--describe` (`lib/Lazysite/Manager/Extensions.pm:450-454`), plus an optional payload directory `extensions/<stem>/{lib,assets,templates,manager}` (`Extensions.pm:148-177`). Enablement is a list in `lazysite.conf`.
3. Core exposes 13 live hook kinds, three more are named and refused (`Hooks.pm:78-173`). Only 4 of 20 extensions use them (odoo, payments, oidc, app-offline); the other 16 are descriptors over code that lives in core's `lib/`.
4. Two classes of extension coexist. 9 declare `contract` and are truly gated when off; 11 are "legacy" and still run whatever the list says (`Manager/Extensions.pm:182-185`). Truly-off (SM222/SM409) is half done.
5. Core still special-cases extensions by name outside the Odoo count that lint 321 polices: payments (`Daemon/Jobs.pm:393`), data (`Handlers.pm:2419`), stats (`Daemon/Jobs.pm:43-78`, `install.pl` 23 lines), `login-rate-limit` (`install.pl:1180-1206`), `app-offline` (`Manager/Config.pm`, `app.pm`). Lint 321 counts Odoo only (`t/lint/321...t:66`; ruling 136).
6. The root scripts `lazysite-odoo.pl`, `lazysite-pay.pl`, `lazysite-oidc.pl` and `lazysite-data.pl` are extension-owned endpoints that sit in core's root, declared in `owns.endpoints`. `lazysite-oauth.pl` is core's (MCP OAuth server), not an extension's.
7. Security: the loader enforces confinement, enabled-at-call, fail-closed and name-collision rules (section 7). It does not enforce egress, secrets, input validation or CSRF on an extension's own code; those are convention plus lints (351 for declared endpoints). An extension is trusted Perl running as the site user (`Hooks.pm:31-34`).
8. Performance: a disabled hook-extension costs nothing at request time beyond a stat of the index and a read of `lazysite.conf`; an enabled hook call re-reads and parses `lazysite.conf` every call and does several `stat`/`realpath` calls (`Hooks.pm:1022-1035, 1114-1163`). Legacy descriptors cost a `perl X.pl --describe` spawn each on manager list-cache misses.
9. Documentation for authors is one 24-line section of `docs/DEVELOPER.md:258-279`, ADR 0009 (status DRAFT), and code comments. There is no author guide, no schema file and no registry of hook points outside the `%KINDS` table.
10. Missing for a real module system: dependency versions between extensions, extension versioning in the contract, ordering, per-extension data migration, uninstall, an enforced permission manifest, and a generated hook reference. Section 8 lists them.

---

## 1. The loader and the contract

### 1.1 Discovery, enablement, configuration

| Step | Mechanism | Where |
|---|---|---|
| Locate a script | one resolver: dev `--extensions` dirs, then `<install root>/extensions/`, then `/usr/share/lazysite/extensions`; name must match `[A-Za-z0-9_-][A-Za-z0-9_.-]*`; links refused on the dev and shared paths | `lib/Lazysite/Extensions.pm:39-42, 119-136` |
| Registry (key to path) | scan of `extensions/*.pl`, key is `extensions/<file>.pl`; the only map from a request's name to a path (fix for an authenticated RCE, SEC-2026-07); links refused | `Manager/Extensions.pm:78-122, 198-202` |
| Shared engine | a `SHARED-ENGINE` marker in the engine root makes the engine's own extensions the only ones that run; a site's own files are refused by name (ruling 210) | `Extensions.pm:80-136`; `Manager/Extensions.pm:100-110` |
| Describe | `qx($^X <script> --describe)`, 2 s budget (30 s under Devel::Cover), result cached in `lazysite/cache/extension-list.cache` keyed by a fingerprint of the sources | `Manager/Extensions.pm:271-297, 299-425, 450-454` |
| Enabled | `extensions:` block in `lazysite.conf` (`- extensions/<file>.pl`). Four independent readers: the manager (`_enabled_map`, `:128`), the processor (`layout.pm:830`), the loader (`Hooks.pm:1022`), and `install.pl` (`conf_lists_extension`, `install.pl:1685`); `t/lint/125` holds them to one answer | as cited |
| Enable | refuses if `owns.deps`/`bins` are missing (`:490-578`, `:580-663`), refuses an invalid or unmet `requires` declaration (`:634-654`), writes conf, rebuilds the hook index, runs `on_enable` action | `Manager/Extensions.pm:580-663` |
| Disable | removes the line, rebuilds the index, runs `on_disable` (its "sanctioned last run") | `:665-717` |
| Configure | descriptor `config_file` + `config_schema` (types include text, password, email, `records`) or `config_keys`; read answers only declared keys, never a password; save refuses line breaks, keeps a blank password, runs a `validate_*` function of a `Lazysite::` module | `:1099-1145, 1313-1400` |
| Actions | descriptor `actions[]` run as `perl script --action <id> --docroot D`; only descriptor literals reach the command line; `choice` must match a declared one | `:1566-1617` |
| Hook index | `lazysite/extensions.index.json` (format 1), built from enabled descriptors on enable, disable, save and upgrade; has `extensions` (enabled; what runs) and `declared` (all installed; what is grantable) | `:738-925`; `install.pl:1226-1250` |

The descriptor is a Perl hash printed as JSON. Keys seen in the tree: `id`, `name`, `description`, `version`, `contract`, `unlisted`, `demo`, `config_file`, `config_keys`, `config_schema`, `actions`, `on_enable`, `on_disable`, `on_save`, `owns`. `owns` accepts exactly `config_keys storage endpoints capabilities deps bins requires hooks` and refuses unknown keys (`Extensions/Owns.pm:57, 82-87`).

### 1.2 What an extension must satisfy

- **Metadata.** `id` (the registry key is the file name, and the id need not equal the stem: `audit.pl` is `link-audit`, `log.pl` is `logging`; `Manager/Extensions.pm:230-235`), `name`, `description`. No `version` is validated; `app-offline.pl:47` carries `version => '0.1'` and nothing reads it (grep of `lib/` for a version check on an extension: none found; not verified for every reader).
- **`contract`.** If present, the extension executes only while listed, and defaults to off (`Manager/Extensions.pm:182-192`, ADR 0009). Absent, it runs as it always did.
- **`owns`.** Declarations consumed by platform code instead of core knowing the extension:
  - `storage`: named directories under `lazysite/`, trailing slash, no `..` (`Owns.pm:119-158`). Consumers named in ADR 0009: backup, site package. The consumer wiring was not read.
  - `capabilities`: lower-case names; core names can never be owned (`Declared.pm:66-70`).
  - `endpoints`: bare script name `*.pl` (`Owns.pm:167-174`), symlinked into cgi-bin by `install.pl:2657`.
  - `deps`: `Module` or `Module (package >= version)` (`Owns.pm:37-47`); `bins`: bare program names (`:196-201`). Checked only at enable (`Manager/Extensions.pm:490-578`).
  - `requires`: ids of other extensions; enabling is refused while one is off, and hooks do not run while one is off (`Hooks.pm:917-932, 1126-1128`). There is no version in `requires`.
  - `hooks`: section 2.
- **Payload.** Beside the descriptor in a directory named for it: `lib/`, `assets/`, `templates/components/`, `manager/*.md`, `docs/`, `t/`, `tools/` (comment at `Extensions.pm:138-146`; only `lib`, `assets`, `templates`, `manager` are used by the loader). Real directories, never links. The payload lib is **appended** to `@INC` (`Extensions.pm:171-177`), so core's modules win; a hook module must be a regular file in exactly one payload lib and nowhere else on `@INC` (`Hooks.pm:972-1016`).
- **Hook function naming.** Fully qualified `Module::Name::function`, never `main::`, `CORE::`, `UNIVERSAL::`, never `import` or `DESTROY` (`Hooks.pm:194-204`). Call convention differs per kind; there is no single signature (section 2).
- **Routes.** Three mechanisms: a CGI endpoint (`owns.endpoints` + `hooks.endpoints`), a control-API/MCP action row (`hooks.api_actions`, one door each, names must start with `<id>-` / `<id>_`; `Hooks.pm:1334-1345`), and a manager page (`hooks.panels`, served at `/manager/<id>-<name>`; `processor/extensions.pm:243-261`). Page sources and handler types add template and form surfaces.
- **Manager UI.** The Extensions page is generated from the descriptor (name, description, `config_schema`, `actions`). Extra pages are `panels`. `starter/manager/extension-config.md` draws the cards (cited in `Hooks.pm:147-148`).
- **Assets.** Declared in `hooks.assets`; served at `/assets/<id>-<file>` and an optional alias; injected into a page whose rendered markup contains the `inject_when` data attribute, before the last `</body>` (`processor/extensions.pm:318-351`). Types limited to what `%STATIC_CT` serves (`:170-175`).
- **Debian deps.** `owns.deps` names the package: `Odoo::Ops (libodoo-oom-perl >= 0.03)` (`odoo.pl:247`). Only the Odoo extension is a separate deb (`lazysite-odoo`, `debian/control:163-182`; `release-manifest.json` marks files with an extension id per SM1369 text). `debian/control` for common does not depend on any extension's modules. A core-wide SBOM gate reads `deps` (ADR 0009).
- **Lifecycle contract.** `Lazysite::Lifecycle` (137 lines) is a verdict vocabulary (`off starting on degraded inconsistent failed`, `Lifecycle.pm:52`) with `lifecycle_status` deriving a verdict from intent and observation. Its first consumer is the daemon. Extensions do not call it; `Lifecycle.pm:15-20` says the services migrate "afterwards".
- **Capabilities.** `Lazysite::Capabilities` (1349 lines) holds core's capability and action map; an extension's entries arrive by `declare_capability` from the index (`Capabilities.pm:951-977`), marked with the owning extension, and are removed by `undeclare_capabilities`. `@SECTIONS` fixes the grid sections (`:1084`).
- **Handlers.** `Lazysite::Handlers` (3254 lines) takes handler types from the index (`Handlers.pm:336-362`) and calls an extension's `parse`, `on_save`, `on_delete`, `deliver` through `call_hook` (`:404-413, 1101-1106, 1275-1286, 1479-1486, 2144-2186`).

### 1.3 The one door

`Hooks::call_hook($docroot, $id, $function, @args)` (`Hooks.pm:1114-1163`) returns `(1, @result)` or `(0, $why)`. Order: index entry exists; function is one the indexed declaration names; extension and its `requires` are on now (conf read fresh); descriptor located again and its payload lib equals the one indexed (stale-index guard); module is a file in that lib, not shadowed, not already loaded from elsewhere; lib appended to `@INC`; `require`; `can`; call inside `eval`. Failure closes (the caller picks the safe answer). The processor reaches it through `_call_extension_hook` (`processor/extensions.pm:297-305`).

---

## 2. Hook points core exposes

`%KINDS` at `Hooks.pm:78-173`. "Fires" is where the consumer is. "Used by" is from the descriptors (`hooks =>` blocks in `extensions/*.pl`).

| Kind (id, slice) | Declaration | Fires at | Arguments and return | Used by |
|---|---|---|---|---|
| `identity_provider` (H-1, X4) | record: `on`, `still_valid`, `groups`, `login_option`, `banner` (functions); `renew`, `signin_page`, `grants`, `instances` | session mint/verify/renew in `Auth/Session.pm:863`; `/login` options, banner and sign-in page in `processor/extensions.pm:385-466` | `ctx={docroot,lazysite_dir,provider,instance}`; `on` 1/0, `still_valid` 'ok'/'stale', `groups` list; any failure means not signed in | odoo (`odoo.pl`), oidc (`oidc.pl:92-103`) |
| `page_sources` (H-2, X3) | list: `prefix`, `resolve`, `check`, `per_viewer`, `live`, `read_only=1` | page variable resolution `processor/sources.pm:865`; page save `Validate` (`check`) | `resolve(spec, ctx)` returns `($value)` or `(undef,$why,%detail)`; core makes the value inert. Core prefixes (`scan db json url schedule`) cannot be taken (`Hooks.pm:337`) | odoo (`odoo`, `odoo-identity`) |
| `handler_types` (H-3, X3) | map name to `label cap origins schema` + `parse on_save on_delete deliver` | Handlers (form and timer deliveries) `Handlers.pm:348-413, 2144` | origins `form`/`timer` only (`Hooks.pm:343`); `deliver(...)` must answer a hash | odoo (type `odoo`) |
| `endpoints` (H-4/H-5, X5) | list: `script`, `warm`, `preload` | front door `processor/front-door.pm:394, 459, 543` via `_warm_endpoint` (`extensions.pm:227`); lint 351 checks request-kit use | no function; `warm` hands the request to the warm-fork parent | odoo (warm), oidc, payments |
| `services` (H-5, X5) | list: `name`, `wanted`, `run`, `reason` | `Lazysite::Daemon::Supervisor` (21 lines name `daemon`; supervisor reads the index) | `wanted(docroot)` true to start (death means not wanted); `run(docroot=>)` returns exit code; name `scheduler` reserved (`Hooks.pm:866`) | odoo (`oomd`, `odoo-endpoint`) |
| `checks` (H-6, X6) | list of function names | `tools/lazysite-check.pl` `report_extension_checks` | `(docroot, lazysite_dir)` returns `[{level,text,fix}]`; a die is a WARN | odoo, oidc, payments |
| `capability_info` (H-7, X2) | map cap to `section label title grants unlocks.ui top_up_from` | `Capabilities::declare_capability` through `Declared::mirror_index` (`Declared.pm:124-161`) | metadata only; `unlocks.api/mcp` derived from gate rows | odoo, payments |
| `api_actions` (H-9, X2) | list of action rows (name, mcp twin, handler, gate, params, schema, flags) | manager API and MCP doors through `Declared::run_action` (`Declared.pm:192-216`) | `handler(\%params,\%ctx)` returns a result hash; extension off answers kind `disabled` | odoo (10 actions), payments (8) |
| `refusal_kinds` (H-9, X2) | map kind to status line | `Hooks::declared_refusal_status` for the doors | status string | odoo (30 kinds), payments |
| `panels` (H-8, X6) | list: `page`, `label`, `cap` (must be an owned capability) | processor, a `/manager/<id>-<name>` request with no docroot page: `processor.pl:1478`, `extensions.pm:243-291` | markdown page in `manager/`; served only to a holder of `cap` | odoo, payments |
| `assets` (H-10, X5) | list: `file`, `inject_when`, `alias`, `attrs` | static serve `processor.pl:1996`; injection `layout.pm:568, 698` | `attrs(ctx)` returns a hash of `data-*` | odoo, app-offline |
| `components` (H-10, X5) | list: `file` | component renderer search path `extensions.pm:471-495` | file in `templates/components/` | odoo |
| `template_vars` (H-10, X5) | list: `name`, `render` | each render, `render.pm:531`, `components.pm:179` | `render(ctx)` returns markup or a plain value; names clash with `%CORE_VARS` refused (`Hooks.pm:714-719`) | odoo (2), app-offline (1) |
| `system_pages`, `docs` (H-10), `tests` (H-12) | named only | none; a declaration is refused (`Hooks.pm:170-172, 268-273`) | not built | none |

Generic core hooks that are not in the index: `Lazysite::Timing::register_phases(@names)` (ruling 370, `lib/Lazysite/Timing.pm:27`), used by Odoo; descriptor-level `on_enable`, `on_disable`, `on_save`; descriptor `actions` run as `--action`. There are three different calling conventions for extension code (hook functions through `call_hook`; descriptor actions through a subprocess; Perl modules loaded by core through `require_payload`, `Extensions.pm:223-246`) and a fourth, the endpoint script itself.

---

## 3. The 20 extensions

Sizes are `wc -l` of the descriptor; "payload" is its payload lib. "Reaches past" is evidence from reading headers and the grep in `ext02-core-names.pl`; for the 11 legacy descriptors I did not read the implementations in full ("not verified" where I say so).

| Extension (file, lines) | Contract | What it does | Hooks | Reaches past the contract, or core special-cases it |
|---|---|---|---|---|
| `odoo.pl` (710) + payload 11,077 lines (about 50 modules), assets 1,054 lines JS | yes | Odoo connection and bindings: sources, handler type, sign-in provider, endpoint, resident `oomd`, basket | 11 kinds: capability_info, api_actions, refusal_kinds, page_sources, handler_types, assets, components, template_vars, identity_provider, endpoints (warm), checks, panels, services | The model case after SM1369 (ruling 55). Lint 321 allow-list (13 files): `front-door.pm` 6 (`_odoo_endpoint_request`, `_front_odoo`, `front-door.pm:705-717`; `processor.pl:673-674`), `Auth/GroupRefs.pm` 7 (`odoo.conf`, `odoo_group_map` at `:211-228`), `starter/lazysite/templates/system/odoo-signin.md`, installer vhost templates (4), bench/ext-compat/vendor-oom tools (about 107 lines), `starter/manager/config.md` 2. Debian: its own package. Tests live in core `t/unit/odoo` (136 files) |
| `payments.pl` (305) + payload 3,111 | yes | card payments via a provider, hand-off to Odoo | capability_info, api_actions (8), refusal_kinds, panels, endpoints, checks | `Daemon/Jobs.pm:388-403` and `Daemon/Service/Scheduler.pm:159`: core hardcodes a scheduler job `payments_handoff` that calls `call_hook(..., 'payments', 'Lazysite::Payments::Actions::handoff_run')` (guarded, but core names the extension and function). Depends in practice on Odoo (`Payments/Oom.pm`) without `requires => ['odoo']` (not verified from the descriptor; `requires` appears only in `app-offline.pl:53`) |
| `oidc.pl` (161) + payload 718 | yes | OpenID Connect sign-in, several issuers (`instances`) | identity_provider (grants=1, instances=1), endpoints, checks | None found in core by name (regex count 3 lines, both in tools). Uses core's session mint through H-1 |
| `app-offline.pl` (65) + payload 28 + `kit.js` 414 | yes | offline kit for an installed app; `requires => ['odoo']` | assets, template_vars | Core names it: `Manager/Config.pm` (9 lines), `processor/app.pm` (4), `processor.pl` (1), `starter/manager/config.md` (1): an app-offline setting is core config (not read in full) |
| `data.pl` (244) | yes | SQLite/YAML data tables; endpoint `lazysite-data.pl`; caps `manage_data`, `write_data`; storage `lazysite/db/`; deps DBI, DBD::SQLite, YAML::PP | none (no `hooks` block) | The implementation is core: `lib/Lazysite/Data/*.pm` (13 modules, about 5,700 lines), `Manager/Data.pm` (1832), `lazysite-data.pl` (508). Core capability and action tables hold `manage_data` and `write_data` literally (`ControlApi/Actions.pm` 60 matching lines, `lazysite-mcp.pl` 28). `Handlers.pm:2419` calls `Manager::Extensions::extension_enabled('extensions/data.pl')`. `processor/sources.pm` and `layout.pm` name `db:` sources. Its endpoint is not under hooks, so lint 351 does not check it (not verified that it uses the kit; `Lazysite::Endpoint` has no `lazysite-data.pl` user in my grep) |
| `daemon.pl` (219) | yes | the scheduler/daemon (cap `run_jobs`, storage `lazysite/daemon/`) | none | Core owns the daemon: `Daemon/Supervisor.pm` (1155), `Jobs.pm` (451), `Service/*`. `Supervisor.pm:58` hardcodes `$EXTENSION = 'extensions/daemon.pl'`. Lifecycle contract's first consumer |
| `briefs.pl` (102) | yes | briefs (cap, `lazysite/briefs.conf`) | none | `Manager/Briefs.pm` (378) plus the word appears on about 198 core lines across 26 files (regex counts the common word, so inflated): `lazysite-mcp.pl` (24), `lazysite-manager-api.pl` (18), `tools/lazysite-users.pl`, `tools/lazysite-site-create.pl`, `starter/manager/files.md`. Capability described in `Capabilities.pm:417-439` as "declared by briefs" but hand-written there (not verified whether mirrored) |
| `remap.pl` (78) | yes | per-domain prefix redirects; storage `lazysite/remap/` | none | Logic in core: `lib/Lazysite/Remap.pm` (195), `Manager/Remap.pm` (122), a marked copy in the render path `lazysite-processor/remap.pm` (151, held equal by lint 129), `starter/manager/remap.md` (35 lines), `lazysite-manager-api.pl` (5), `ControlApi/Actions.pm` (4). Gated by the registry read (SM222 L0, text in `remap.pl:9-11`) |
| `login-rate-limit.pl` (57) | yes | login rate limiter; dep `DB_File` | none | Logic in core `Auth/LoginRate.pm` (169); named in `lazysite-auth.pl` (6), `Manager/Account.pm` (5), `tools/lazysite-check.pl` (4), `install.pl:1180-1206` (switches it on at upgrade). The decision register records that making it optional lets a site turn off its own brute-force protection (`docs/decision-register.md:44-66`) |
| `stats.pl` (3878; largest) | legacy | visitor stats, rollups, trails | none | `install.pl` names stats on 23 lines; `Daemon/Jobs.pm:33-85` runs `stats.pl` by script path (a core job); `lazysite-mcp.pl` (5), `Manager/Services.pm` (4), `Manager/StartPage.pm` (2), `starter/manager/stats.md` (15), `tools/bench.pl` (4). Its own descriptor is the only one that reads the docroot at `--describe` (`Manager/Extensions.pm:285-296`) |
| `form-handler.pl` (2259) | legacy | form submission CGI/handlers | none | Core handler machinery is `Lazysite::Handlers` (3254) and `processor/forms.pm` (1131); named in `front-door.pm`, `FrontDoor.pm`, `forms.pm`, `install.pl` (1 line each) |
| `form-smtp.pl` (914) | legacy | SMTP transport, config `lazysite/forms/smtp.conf` | none | `Handlers.pm:2471-2476, 2773, 2885, 2962` locate the script and shell out; `Notify.pm`, `Mail.pm`, `Outbox.pm`, `lazysite-auth.pl`, `install.pl`, `Manager/Users.pm` all name it (18 lines, 12 files). Core depends on it as "the site's one transport" (`Handlers.pm:2728`) |
| `git-sync.pl` (808) | legacy | git pull/push of content | none | core `Lazysite::Git` (758); `tools/lazysite-check.pl` (5) |
| `content-history.pl` (240) | legacy | content history on git | none (its `enable`/`disable` actions via `on_enable`) | `Lazysite::Git` health, `Capabilities.pm:824` and `ControlApi/Actions.pm` name it; 13 lines in 10 files; `Git.pm` is the model for `Lifecycle` verdicts |
| `audit.pl` (733, id `link-audit`) | legacy | link audit report | none | none found by name |
| `bad-url-blocker.pl` (101) | legacy | blocks scanner URLs; keys in `lazysite.conf` | none | logic in core `BadUrl.pm` (609), `Manager/BadUrl.pm` (132); named on 69 lines in 12 files including `lazysite-auth.pl` (6), `front-door.pm` (6), `lazysite-mcp.pl` (8), `lazysite-server.pl` (5) |
| `notify-xmpp.pl` (178) | legacy | XMPP notification; deps Net::XMPP, Net::DNS | none | the XMPP code is in core `Lazysite/Notify.pm` (1609 lines; 76 XMPP lines); `starter/manager/handlers.md` |
| `pandoc.pl` (730) | legacy | PDF via `md-to-pdf`; bin dep; storage `lazysite/brands/` | none | one core line (`Manager/PagePdf.pm`); `Manager/PagePdf.pm` and MCP call the extension script (`Extensions.pm:3-11` lists the PDF render among former ad hoc finders) |
| `log.pl` (80, id `logging`, unlisted) | legacy | log level/format keys, stored in `lazysite.conf` | none | none by name; keys live in core config |
| `payment-demo.pl` (301) | legacy | demo payment helper (`demo`, `unlisted`) | none | named in `402.md`, `front-door.pm`, `install.pl`, `FrontDoor.pm` |

Finding: of 20 extensions, 4 are genuine modules (own payload, own hooks), 5 contract extensions are a switch over core code (data, daemon, briefs, remap, login-rate-limit), and 11 legacy ones are a switch plus a CLI over core code. The word "extension" currently covers three kinds of thing.

### 3.1 Root scripts

| Script | Lines | Owner | Evidence |
|---|---|---|---|
| `lazysite-odoo.pl` | 1396 | Odoo extension | `owns.endpoints` at `odoo.pl:233`; `hooks.endpoints` warm at `:491`; named in core by `front-door.pm:705-717` |
| `lazysite-pay.pl` | 601 | payments | `payments.pl:149, 249` |
| `lazysite-oidc.pl` | 217 | oidc | `oidc.pl:91, 105`; header says "the OIDC extension's own" |
| `lazysite-data.pl` | 508 | data | `data.pl:126` (`owns.endpoints`) |
| `lazysite-oauth.pl` | 292 | core (MCP OAuth 2.1 server; header names `Lazysite::Auth::OAuth`) | no extension declares it; it only appears in coverage tools |

So four root scripts are extension-owned surfaces living in core's root; `install.pl` symlinks them into cgi-bin (`install.pl:2657`) and the release manifest marks them with the extension id. `t/lint/321` excludes a declared endpoint from "core" (`:101-115`). The location is a packaging detail, not a contract fact; the contract allows an endpoint only as a bare `lazysite-<name>.pl` in the engine root (`Hooks.pm:837`, `Owns.pm:173`), so an extension cannot ship an endpoint inside its own payload directory today.

---

## 4. Features in core that are extension-shaped

Evidence is from files measured above; the test is that the code is gated by an extension switch already, or is a single bounded feature with its own config.

| Feature | Core files | Why it fits |
|---|---|---|
| Data tables | `lib/Lazysite/Data/*` (13 modules), `Manager/Data.pm` 1832, `lazysite-data.pl` 508, `ControlApi/Actions.pm` literal rows | `data.pl` already declares caps, storage, endpoint, deps; cannot ship its actions because they are literals in core (`Actions.pm` 60 lines). Hook kinds `api_actions` and `capability_info` already exist for this |
| Remap | `Remap.pm`, `Manager/Remap.pm`, `processor/remap.pm`, `starter/manager/remap.md` | `remap.pl:9-11`: "switched off it does nothing". Needs a render-path hook (a "no page and no alias matched" hook) that does not exist; core keeps a marked copy of the parser (`Remap.pm:25-26`) |
| Bad URL blocker | `BadUrl.pm`, `Manager/BadUrl.pm`, references in auth, front door, MCP, server | one bounded feature, config keys in `lazysite.conf` |
| Briefs | `Manager/Briefs.pm`, manager page, MCP, DAV, site-create | has its own capability and conf file |
| XMPP notifications | `Notify.pm` 76 XMPP lines | a notification channel; the `deliver` handler-type hook is the same shape |
| Git / content history / git-sync | `Lazysite/Git.pm` 758 | `content-history` is an extension that core's capabilities and MCP name |
| Link audit, stats, pandoc/PDF | `stats.pl` is already self-contained at 3,878 lines | stats still needs core to run it (`Jobs.pm`), install to name it, and the access log to feed it |
| x402 page payment | `processor/gates.pm` (`peek_payment`, `check_payment`, `serve_402`; about 29 lines) and `processor.pl:1680-1706` | page front-matter `payment: required`, a separate feature from the payments extension (names collide); extension-shaped as a "page gate" hook (the code is written as a gate in a part file) |
| Daemon / scheduler | `Daemon/*` | `daemon.pl` is a descriptor; core runs the daemon. The scheduler job list is partly hardcoded (`Scheduler.pm:159`) |
| Login rate limit | `Auth/LoginRate.pm` 169 | a decision register entry says it should not be disableable (`decision-register.md:44-66`): this is a ruling that conflicts with "everything optional is a module" |
| Form SMTP, form handler | `Handlers.pm` (3254), `forms.pm` | core cannot send mail without `form-smtp.pl` (`Handlers.pm:2471`); a "transport" hook is the missing generic |
| WebDAV (2880 lines), MCP (5475), control API, OAuth | root `lazysite-dav.pl`, `lazysite-mcp.pl`, `lazysite-oauth.pl`, `Auth/OAuth.pm` | SM222 names these as services to be migrated "one per SM" to the lifecycle contract (`Lifecycle.pm:17-20`); they are not extensions today. Whether they should become modules is a coordinator question; not assessed in detail |

Sizes for scale: the root scripts and processor parts total 49,398 lines (`wc -l` over the files listed in my first count, which included the extensions' descriptors' neighbours); I did not measure `lib/` as a whole.

---

## 5. What the docs rule

Sources: `docs/adr/0009-plugin-contract.md`, `docs/feature-requests/SM1369-extension-hooks.md`, `SM817`, `SM1142`, `SM222`, `docs/DEVELOPER.md:258-279`, `docs/decision-register.md`. The ruling numbers are quoted from those files; I could not find the ruling register itself (`ruling 370` appears in `CHANGELOG.md:80`, `SM1544`, `SM1565`, `docs/plans/2026-12-10-the-shop-uses-boom-0-62.md:18`, `Timing.pm:27`).

| ID | Ruling | Constraint on a new design |
|---|---|---|
| ADR 0009 (draft, 2026-08-19) | exemplar-first; `owns` declaration; "disabled means off" for opted-in extensions; capabilities walk the same lint parity points; out-of-tree install deferred until a signing story exists | keep or explicitly replace `owns`; any "upload an extension" design needs signing (ADR text lines 78-81) |
| SM409 | `contract` descriptors are gated and default off; legacy descriptors are untouched "until each one's migration SM"; a `read: 1` action answers while off (SM765) | a rewrite must say what happens to the 11 legacy extensions |
| SM222 | uniform lifecycle: "off means off", enable/disable for intent, start/stop for availability, verdict vocabulary, "reports; does not manage"; `governed_by` capability for a switch (audit trail); OFF never destroys | truly-off was designed as SM222; only L0 (registry read before work) and the daemon consumer are built |
| SM817 / SM1142 | "plugin" renamed to "extension"; one `extensions:` registry key; directory renamed to `extensions/` (`t/lint/125` guards the two readers) | vocabulary is `extension`, key `extensions:` |
| Ruling 55 (2026-11-04), SM1369 | "the odoo elements to be in the extension and not in core ... generic hooks ... could also enable other extensions" | the hook-index design is the direction of travel |
| Rulings 135, 136, 143, 188, 205 | Odoo file move before X2; lint counts Odoo names only; the Odoo deb carries the extension (no `--with odoo` flag; tests stay in `t/`); Depends on `libodoo-oom-perl` | other extensions' names are not policed |
| Ruling 71, 178, 186, 192 | an extension's capability may be topped up from a core one (`manage_odoo` from `manage_connectors`); an extension's handler type may be gated by its own capability; OIDC groups may grant capabilities (Odoo's may not); a handler capability opens the handler door | capability inheritance between core and extension is a ruled mechanism (`top_up_from`) |
| Rulings 200-202, 210 | shared read-only engine image; each deb/Hestia host has its own copy; in a shared engine only the image's own extensions run, a site's extension files are refused | any "install a module from a site" feature conflicts with ruling 210 |
| Ruling 214 | a `records` section in an extension's settings (repeating named records, secret fields never read back) | config schema vocabulary is part of the contract |
| Ruling 370 | "core stays small, features are extensions, core gains only a generic hook" (`docs/plans/2026-12-10-the-shop-uses-boom-0-62.md:18`; `SM1544`: a booking feature "an extension") | the new-feature rule; `Timing::register_phases` is its first generic hook |
| Ruling 336 etc. (basket) | feature-specific; not contract | not relevant |
| Decision register | the login rate limiter must not be a switchable extension (`decision-register.md:44-66`); the register has no open row about extensions | a conflict a module design must either honour or overturn |
| Architecture docs | ADR 0001 keeps the render path free of the `Lazysite::` tree (referred to at `processor/extensions.pm:46-54`); `docs/architecture/performance.md`, `render-path-separation.md` | the processor part is "a part of the processor, not a module"; hooks reached from the render path load lazily (`_lazy_lib`). I did not read these architecture files in full |
| `t/lint/321` | core line count naming an extension may only shrink; "core names no extension" is a lint | the existing guard the new design should keep or generalise |

There is no author-facing guide: `docs/DEVELOPER.md:258-279` is the only section that tells a developer how to declare hooks. `docs/manager-ui-guide/40-extension-manager.md` is operator-facing. `docs/reference/` has no extension reference. Code comments in `Hooks.pm` are the real specification.

---

## 6. How extensions are tested, and how isolated they are

- **Layout.** `t/` has `unit/ integration/ journey/ lint/ smoke/ tiers/ tools/ lib/ vendor/`. Extension tests are by area under `t/unit/`: `extensions` (61 files: stats, git-sync, content-history, pandoc, link-audit, plus the hook tests 70-92, 130, 170, 200, 381, 612), `odoo` (136 files), `payments` (31), `data`, `daemon`, `notify`. `t/tools` (364 files) and `t/lint` (234 files) hold packaging and cross-cutting rules. I counted directory entries only; I did not run anything.
- **Contract tests.** `t/unit/extensions/70` (declaration validator), `71` (index and loader; only an enabled extension's own code runs), `72` (capabilities and actions), `73` (handler types), `75` (`require_payload`), `76` (assets and variables), `79` (page sources), `80` (identity provider), `90` (request kit), `91` (warm endpoint), `92` (panels) are a fixture-based test of the loader with a fake extension tree (`TestHelper` around `t/lib/TestHelper.pm:603-639, 757-766`).
- **Lints.** 76 (a mirrored capability has one owner), 125 (registry has one meaning), 263 and 306 (one rule finds engine lib; one resolver names the directory), 321, 335 (core `lib/` holds no extension module), 351 (declared endpoints use the request kit), 391 and 392 (the Odoo package; the shared marker).
- **Isolation.** Tests of the Odoo extension live in core `t/`, and `TestHelper` appends each payload lib to `@INC` in the test process (SM1369 text, "Kept in place"). Odoo tests use a pinned OOM snapshot in `t/vendor/oom` (`DEVELOPER.md:281-309`). The payload directories have no `t/` of their own today (`extensions/odoo/` has `assets lib manager templates`). A payload cannot be tested without core's `t/lib`; core cannot be gated without extension tests (the "core-alone gate job" is future work per SM1369 text). `H-12` (tests) is declared and refused.
- **What this means for authors.** An agent writing a module has no template extension, no fixture helper documented for authors, and no way to run only that module's tests (`t/unit/<name>` is a convention, not a declaration).

---

## 7. Security and performance (the owner's added requirement)

"L" = enforced by the loader or core regardless of what the extension author does. "A" = left to the author, usually backed by a lint.

### 7.1 The loader

Security controls:

| Control | Enforced by | Where |
|---|---|---|
| Names and paths: plain file names only; payload dir and lib must be real directories; links refused; `@INC` append only | L | `Extensions.pm:39-42, 148-177`; `Hooks.pm:1141-1146` |
| Hook module must be the extension's own and not shadow or be shadowed by core or system modules | L | `Hooks.pm:972-1016, 1143-1145` |
| Only a function the extension's indexed declaration names can be called; no `main::`/`CORE::` | L | `Hooks.pm:194-204, 1121-1122` |
| Enabled and `requires` checked at every call, read fresh from conf | L | `Hooks.pm:1124-1128` |
| Fail closed: load failure or die returns `(0, why)`, never throws | L | `Hooks.pm:1148-1161` |
| Declaration validated before indexing; a bad one is not enabled and is named | L | `Manager/Extensions.pm:634-654, 765-794` |
| A request names an extension only by registry key, never a path | L | `Manager/Extensions.pm:78-122, 198-202` |
| Command-line arguments of an action are descriptor literals only | L | `:1597-1612` |
| Cannot shadow core: capability, action, tool, refusal kind, core asset names, core layout variables, core source prefixes, core system pages, core handler types | L | `Declared.pm:66-98`; `Hooks.pm:337, 511, 712-719, 385` |
| Capability gate for an extension's actions (a row must carry a `gate`, or `ALWAYS` with a stated reason); cookie and token gate must match | L | `Hooks.pm:1357-1376` |
| Extension settings: only declared keys read or saved, passwords never read back, no line breaks, email one address, validator restricted to `Lazysite::..::validate_*` | L | `Manager/Extensions.pm:1110-1135, 1345-1399` |
| Manager-API verbs require `manage_config` on the cookie path | L | `ControlApi/Actions.pm:845-850` |
| Storage declarations confined to `lazysite/<name>/` | L (declaration check) | `Owns.pm:119-158`; whether backup and package consume it was not verified |
| Shared engine refuses site extensions | L | `Extensions.pm:80-136` |
| Endpoint request kit: body cap before read, CSRF/visitor token checked before the extension's code, signed-webhook exception, visitor key minted in core | A for using the kit; L-by-lint for declared endpoints (351) | `Lazysite/Endpoint.pm:1-70`; the lint's rule is in the header, not read in full |
| Egress policy (mode `scheduled`/`authenticated`/`public`, caps, refusal wording) | A: used by odoo, payments (`Stripe.pm`), `lazysite-pay.pl`, core `Notify`, `Handlers`, `Connectors`; no loader rule forces an outbound call through it | `Lazysite/Egress.pm:1-60`; grep of `Lazysite::Egress` users |
| SSRF guard for content-chosen destinations | A: `Lazysite::Fetch` is used by core (`Files`, `Connectors`, `processor.pl`, `WebPush`), not by any extension payload (grep: no `Lazysite::Fetch` under `extensions/`) | `Fetch.pm` |
| Secrets store | A: `Lazysite::Secrets` is used by oidc, odoo (`Odoo/Secret.pm`), payments (`Keys.pm`), `Manager/Extensions.pm:1189` for `records` secrets fields | grep |
| Audit line per call with the extension id as origin | L for control-API rows (`audit` in core); A for endpoints (`Endpoint.pm` header says audit is core's already) | not verified in detail |
| Input validation of an extension's own payloads (handlers' fields, page-source specs) | partly L: handler schema field types are core's (`Hooks.pm:399-414`), values the extension returns are escaped by core (`sources.pm`, `extensions.pm:340`); free-form code inside hooks is A | as cited |

What an extension can do to the host: anything the site user can. `Hooks.pm:31-34`: "An extension is Perl running as the site user. In process these rules are a contract, not a sandbox". Descriptors are executed by `perl X.pl --describe` for every file in the registry, enabled or not (`Manager/Extensions.pm:450-454`, comment at `:444-449`: "deliberately ungated"). Legacy extensions run actions whether enabled or not (`:184`). There is no capability declaration for filesystem, network, process or `qx` use: `owns.storage`, `bins` and `deps` are declarative inputs to checks, not a runtime permission set. Out-of-tree installation is refused by ADR 0009 until signing exists.

Performance costs:

| Cost | Detail | Where |
|---|---|---|
| Disabled, hook-using extension | its entry is absent from the index (`extensions.pm:119`); no payload code loads; per request cost is the `stat` of the index and of `lazysite.conf` (memoised on file identity, `:74-125`) | `processor/extensions.pm:74-125` |
| Disabled, legacy extension | nothing at request time beyond the conf read; its core-resident code is compiled or not as core decides (not verified per module) | n/a |
| Manager list on cache miss | up to 20 `perl X.pl --describe` spawns, 2 s each; cache fingerprint avoids them (SM1520) | `Manager/Extensions.pm:310-318, 366-373` |
| Enabled, render path | every page: `_extension_entries` (memoised), `_inject_extension_assets` string scan per declared asset (`layout.pm:568, 698`), `_extension_template_vars` builds closures each render but calls an extension only when a template names the variable (`extensions.pm:359-374`) | as cited |
| Static asset | iterated over entries; the whole file read into memory per request (`extensions.pm:181-188`) | as cited |
| Every hook call | `read_index` stat; `enabled_keys` opens and parses `lazysite.conf` each time ("never cached", `Hooks.pm:1018-1035`); `Cwd::realpath`, `locate`, `payload_lib` stats; `_shadowed` scans `@INC` with `-e` and `abs_path` (`:972-982`); first call `require`. Not memoised per request | `Hooks.pm:1114-1163` |
| Index decode | about 60 KB, JSON::PP took about 65 ms per process that did not hold it; `Cpanel::JSON::XS` about 1 ms (SM1552 comment) | `Hooks.pm:1044-1064` |
| Identity provider session | `still_valid`/`groups` run through `call_hook` for each request carrying a provider session (`Auth/Session.pm:863`); the index decode cost above is what SM1552 names as a provider session's extra time | as cited |
| Page sources | a source `resolve` runs at render time and may call the network (Odoo); `per_viewer` and `live` make the page uncacheable for others (`SM1369` text on X3; `sources.pm:865`) | as cited |
| Capability mirror | `Auth::Settings::caps_for` and group reads call `Hooks::mirror` (stat of the index; reload on change) (`Auth/Settings.pm:125`); the full mirror (`Declared::mirror`) loads `Capabilities` and `ControlApi::Actions` in the doors only; lint 269 keeps it out of pooled workers | `Hooks.pm:1473-1480`, `Declared.pm` header |
| Pool preload | `Lazysite::Extensions` joins the pooled workers' preload list (SM1369 X7 text) and a warm endpoint's `preload` lists modules the warm-fork parent compiles (`Hooks.pm:119-120`) | as cited |
| Blocking I/O on the request path | an endpoint or page source that talks to Odoo, a payment provider or an OIDC issuer blocks the request; the only mitigation is per-extension: Odoo uses a resident daemon `oomd` and a warm-fork endpoint; payments' hand-off runs by a scheduled job every 5 minutes (`payments.pl` comment, `Jobs.pm:388`). Not enforced by the loader: no timeout or budget is declared in the contract. Egress caps count calls, not time | as cited; timeouts inside each extension not verified |

### 7.2 Per extension

| Extension | Security controls in place (evidence) | Performance profile |
|---|---|---|
| odoo | caps `manage_odoo`, `settle_odoo_writes` with `top_up_from`; Egress; request kit and visitor cookie (SM747 CU); `Odoo/Secret.pm`; refusal kinds; every action gated or `ALWAYS` with the binding deciding (`odoo.pl:271-420`); the `odoo` source output made inert by core | heaviest: 11k-line payload, warm-fork endpoint, resident `oomd`, per-viewer pages uncached; `preload` list of OOM modules |
| payments | `manage_payments`; Egress in `Stripe.pm`; `Keys.pm` secrets; signed-webhook body through the kit; lint 351 | outbound calls per payment; scheduler job every 5 min |
| oidc | secrets via `Secrets`; request kit; core signs and verifies the session, a provider never sees the key (`Hooks.pm:479-485`); `grants=1` lets groups carry capabilities (ruling 186) | discovery fetch at save and on Refresh; redirect flow; per-request `still_valid` for its sessions. Whether its fetches use the SSRF guard: no `Lazysite::Fetch` use found in its payload (not verified how it fetches) |
| app-offline | no server code of note (28 lines); client JS 414 lines; `requires odoo`; the write guard sends a queued change once (test 78) | injected only when the page carries its data attribute |
| data | caps `manage_data`, `write_data`; reads gated (published tables) per `lazysite-data.pl` header (SM476); writes in core `Data::*` | SQLite; endpoint is a CGI per request |
| daemon | cap `run_jobs`; core supervisor | resident |
| remap | operator-only (`manage_domains`), destination never from the request (`Remap.pm:12-16`) | marked copy parser in the render path (151 lines) read when enabled |
| login-rate-limit | brute-force control; counter in `DB_File` | a counter file write on login attempts |
| briefs, bad-url-blocker, stats, form-handler, form-smtp, git-sync, content-history, audit, notify-xmpp, pandoc, log, payment-demo | the descriptor says what it owns; the controls live in core code or in the script, not read in detail (**not verified**). `form-smtp` password fields are never read back (`Manager/Extensions.pm:1133-1135`); `pandoc` is a spawned `md-to-pdf` (`bins`) | stats at 3,878 lines runs as a subprocess from the daemon and the manager; others not measured |

---

## 8. Gaps between this and a real module system

| Area | State today | Gap |
|---|---|---|
| Dependency declaration | `deps` (Perl modules with an optional package and minimum version), `bins`, `requires` (extension ids, no version); `Manager/Extensions.pm:490-578`, `Hooks.pm:917-932`. payments does not declare Odoo although it needs it (not verified) | no version range between extensions; no `conflicts`, `provides` or core-version requirement (an extension cannot say "needs hook kind X"); checked at enable only, not at upgrade |
| Versioning | `version` appears in one descriptor; the index has `format => 1` (`Hooks.pm:1081`) and the hook vocabulary has no version | no module version, no contract version, no compatibility rule; a change to a hook shape breaks silently or is refused as a stale index |
| Ordering | extensions are ordered by id in indexes; the first declarer wins a clash and the later is dropped (`cross_problems`, `Hooks.pm:423-477`; `extensions.pm:359-374`) | no priority or before/after; several providers cannot chain (identity providers each run; assets and variables are first-wins) |
| Isolation | in-process Perl as site user; confinement of module paths; no sandbox (`Hooks.pm:31-34`) | no permission manifest; no per-extension resource budget or timeout; one extension's dying hook is contained but its memory, CPU and blocking are not |
| Data and schema migration | `owns.storage` names directories; ADR 0009 lists "migrations" among the clauses the data extension should exercise, but no migration hook exists (`%KINDS` has none) | no per-extension schema version, no up/down migration, no upgrade step beyond `install.pl` core steps (`login-rate-limit-on` is a hand-written one-off at `install.pl:1180-1206`) |
| Upgrade | the index is rebuilt on upgrade (`install.pl:1226-1250`); an extension absent from the payload while on refuses the upgrade (`refuse_absent_extensions`, `install.pl:1719`); a stale index is detected at the call (`Hooks.pm:1136`) | no per-extension upgrade hook, no changelog contract, no rollback |
| Uninstall | `owns.storage` is declared; `on_disable` is the "last run"; OFF never destroys (SM222) | no uninstall verb and no data removal contract; the site package excludes extensions (`Capabilities.pm:855`) |
| Truly off | 9 of 20 gated; 11 legacy run while listed off; core-resident code of each is present regardless | finish SM409/SM818 for the 11; decide per feature whether code is in core or the module |
| Registry of injection points | `%KINDS` in `Hooks.pm`, with `live` flags; `docs` and `system_pages` and `tests` named but unbuilt | no generated reference; no machine-readable schema (JSON Schema) for descriptors; `t/lint/76` and the SM1369 text are the only index |
| Injection points core lacks | cannot hook: render path "no page matched" (remap), page gate (x402), scheduler job (payments is hardcoded in `Scheduler.pm:159`), notification channel, mail transport, config keys, MCP tools beyond actions, CLI subcommands, backup participation | each is currently a core special-case |
| One calling convention | hook functions, descriptor `--action` subprocesses, endpoint scripts, `require_payload` | four conventions for extension code |
| Documentation for authors | 24-line `DEVELOPER.md` section; ADR 0009 DRAFT; operator guide | no author guide, template, example extension, or checklist; the only complete specification is the validator code, which an agent can read but not rely on; the `payment-demo` and `remap` descriptors are the shortest examples |
| Test isolation | tests live in core `t/` with a pinned snapshot of the external Odoo library | no per-module `t/` run, no "core without extension" gate job (SM1369: future) |
| Packaging | one extension is a deb; the others ship in common | no per-module package or manifest declaration of files besides the release manifest's `extension:` marker |
| Core size | core names extensions in about 13 allow-listed Odoo files plus the other names in section 3; the logic of at least 10 extensions is in core `lib/` | until implementation moves into payloads, "off" saves little and the descriptor remains a facade |

Files cited most: `/srv/projects/lazysite/lib/Lazysite/Extensions/Hooks.pm`, `/srv/projects/lazysite/lib/Lazysite/Extensions.pm`, `/srv/projects/lazysite/lib/Lazysite/Manager/Extensions.pm`, `/srv/projects/lazysite/lazysite-processor/extensions.pm`, `/srv/projects/lazysite/lib/Lazysite/Extensions/Declared.pm`, `/srv/projects/lazysite/t/lint/321-core-names-no-extension.t`, `/srv/projects/lazysite/docs/feature-requests/SM1369-extension-hooks.md`, `/srv/projects/lazysite/docs/adr/0009-plugin-contract.md`.
