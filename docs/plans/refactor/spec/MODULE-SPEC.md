# lazysite module specification (core API 1.0, spec draft 4)

Status: **PROPOSED**; the phase-0 decisions are ruled (`../DECISIONS.md` section 1), the rest await the owner rulings listed in `../00-viability.md`
section 7. Nothing here is built. Companion files: `module-manifest.schema.json`
(the manifest schema), `CORE.md` (what the core provides), `AUTHORING-GUIDE.md`
(the procedure), `WORKED-EXAMPLE.md` (a complete module, read after a first
draft), `MODULE-MAP.md` (where every current feature goes), `MIGRATION.md` (how
to get there), `examples/remap/` and `examples/contact-relay/` (the worked
examples' files).

This document is written for an AI agent that is about to create or change a
module. Read sections 0 to 3 first, then the sections the authoring guide's
checklist names for the points and capabilities your module uses.

## Changelog

- **Draft 4 (11 Dec 2026).** Final revision before the owner rules, after the
  verification of draft 3 (`../review/08`) and a blind author of `git-sync`
  (`../review/09`); every item is resolved in
  `../review/10-revision-log-draft4.md`. Smaller: only modules with sockets,
  programs or `io_deps` are isolated (seven, D37); one confinement route,
  socket-activated systemd units (D38; Docker refused, D36 withdrawn); no
  waivers (D30 withdrawn) and no in-process exception (T-4 withdrawn); visitor
  tokens are an hourly MAC baked into the cached page (D39); the deny-set is
  one file per address; breakers keep counts, not histograms. Fixed: call-child
  containment (V3-C1), `svc` allowlists for isolated elevated modules, `busy`
  is not a fault and the half-open probe is chosen by core, degraded renders
  are never cached, the crossing and the cache hit have ceilings, the page
  cache leaves the document root. Programs: the exec profile format, a
  credential channel, network and DNS declaration, `work` areas, `fake_exec`
  (9.5, 12.1, 14.1).
- **Draft 3 (11 Dec 2026).** After `../review/05` and `06`
  (`../review/07-revision-log-draft3.md`): one uid per isolated module and
  site, per-call worker children, window-based measurement and breakers, gate
  generation in the cache, core visitor tokens, `$ctx->crypto`, the forms
  split, the second worked example. Kept in `../tmp/draft3/`.
- **Draft 2 (11 Dec 2026).** After `../review/01` to `03`
  (`../review/04-revision-log.md`): the two tiers, core-owned gates, a
  capability per point, runtime enforcement, full context API, two-stage
  migrations, lint by optree. Kept in `../tmp/draft2/`.
- **Draft 1.** The text the reviews read (kept in `../tmp/draft1/`).

## 0. Conventions

- MUST, MUST NOT, SHOULD, SHOULD NOT and MAY are used as in RFC 2119. A MUST is
  checked by a machine (the schema, the registry builder, the lint, the
  conformance suite or core at run time); the check that enforces it is named
  beside it. A SHOULD is a review point.
- Every element carries a status against today's extension system (SM1369 hook
  index, ADR 0009, `lib/Lazysite/Extensions/Hooks.pm`):
  - **[EXISTS]** the element exists today with the same meaning;
  - **[CHANGES]** it exists today and this spec changes its shape or rules;
  - **[NEW]** it does not exist today.
- Evidence for design choices is cited as `01 §n` to `05 §n`, meaning the
  assessment reports in `../assessment/`.
- Numbers marked "proposed" are starting values awaiting owner rulings D6 and
  D25 and calibration by phase 0 (`MIGRATION.md` phase 0); they are not
  measurements. They are core policy values: an author never chooses a ceiling.

## 1. Glossary

Core
: The kernel: request lifecycle, adapters, config, identity and session, ACL and
  user capabilities, module loader and registry, hook dispatcher, context
  services, module workers, storage abstraction, scheduler, action
  gate, error shape (`CORE.md`). Core is not a module and registers its own
  actions and routes through the same registry under the reserved id `core`.

Module
: A directory with a `module.json` manifest and, usually, Perl code under
  `lib/Lazysite/Mod/<Name>/`. The engineering unit of this specification.
  [CHANGES: today's "extension" is a descriptor script plus an optional payload
  directory, 02 §1.]

Extension
: Operator-facing word for a switchable module (class `bundled` or `separate`).
  The `extensions:` list in `lazysite.conf` keeps its name (frozen surface,
  ADR 0008 item 1); it lists module ids or legacy keys. [EXISTS, SM817/SM1142.]

Class
: `system` (ships in `lazysite-common`, always on, never switchable; only ids
  the policy file lists), `bundled` (ships in `lazysite-common`, switchable),
  `separate` (own `.deb`, switchable). [NEW]

Tier
: Where a module's code runs, computed by core from its capabilities (10.3):
  `in_process` (in the worker that serves the request) or `isolated` (in a
  module worker under its own OS identity). [NEW]

Module worker
: The socket-activated systemd unit that runs one isolated module of one
  site, under a uid of its own, with no view of the site tree, a private PID
  namespace, a system-call filter, the network its egress mode allows and
  resource limits; it forks one **call child** per call and is reached over
  the IPC contract of `CORE.md` 5.8. [NEW]

Visitor token
: An hourly MAC over host and form that core puts into a form when the page
  is rendered and checks, with the request's origin, before a public POST
  route's handler runs (7.1 RT-3, `CORE.md` 5.16). [CHANGES: `Endpoint`
  visitor key and the forms timing token today]

Module key
: A key core holds for a module (`crypto_keys`) and uses on its behalf
  through `$ctx->crypto`; the module never receives it (8.6). [NEW]

Policy file
: `/usr/share/lazysite/policy/modules.json`, root-owned, shipped in the
  package, never site-writable: per module id the elevated capabilities, the
  `svc` allowlist of an isolated module, class `system`, `auto_install` set,
  `legacy_key`, fail-open ruling, security slot and the versions or digest the
  entry is bound to (9.2). [NEW; draft 1 called a subset of it `elevated.json`.]

Injection point (point)
: A named place where core or a module calls module code or reads module data.
  The closed list is the catalogue in section 6. [CHANGES: today 13 live hook
  kinds plus 3 named, `Hooks.pm:78-173`.]

Kind
: How a point dispatches: `event`, `filter`, `decide`, `around`, `keyed`,
  `slot`, `data` (section 6.1).

Handler
: A Perl function named in the manifest, called as `handler($ctx, $args)`.

Contribution
: A manifest entry that adds something to a point (a route, an action, a hook
  handler, a config key). Every contribution needs the point's capability
  (6.3 "Contributes with").

Module capability
: A dotted name (`storage.own`, `hook.gate`) for a class of thing a module may
  contribute or ask the context object to do (section 9). Declared in
  `capabilities`. [NEW]

User capability
: An existing grant such as `manage_domains`, held by users, groups and tokens,
  checked by the core gate (ADR 0003, `Capabilities.pm`). A module may define
  new ones in `contributes.user_capabilities` (needs `caps.define`). [EXISTS
  as `capability_info`, H-7.]

Elevated capability
: A module capability that a module may hold only if the policy file lists it
  for that module id (9.2). [NEW]

Namespace
: A name prefix a module owns (section 3.2). [CHANGES: today only API action
  names carry an id prefix, `Hooks.pm:1334-1345`.]

Registry
: The generated files the request path reads: `lazysite/modules.registry.json`
  (points, routes, order, declared capabilities, tiers) and
  `lazysite/modules.registry-doors.json` (actions, parameter schemas, config
  schema, user capabilities) (`CORE.md` 6.2). [CHANGES: successor of
  `extensions.index.json`, 02 §1.1.]

Door
: A channel through which callers reach actions: the control API (core), MCP
  (module `door-mcp`), WebDAV (module `door-dav`). [CHANGES: today each door
  re-implements the gate sequence, 01 §6.1.]

Context (`$ctx`)
: The opaque object passed to every handler; the only sanctioned route to
  request data, identity, config, storage, content, secrets, egress, mail,
  logging and responses (section 8). [NEW]

Read-only context
: The context core builds for handlers running in a pool page worker (10.4):
  durable-write methods die `read_only_context`. [NEW]

## 2. Directory layout

A module MUST be one directory named for its id. In the source tree modules
live in `modules/<id>/`; the package installs them to
`/usr/share/lazysite/modules/<id>/` and the installer links or copies them into
the engine root's `modules/` as it does `extensions/` today (02 §1.1).

```
modules/<id>/
  module.json                     manifest (required)
  README.md                       required (section 15)
  CHANGELOG.md                    required
  SECURITY.md                     required
  lib/Lazysite/Mod/<Name>.pm      entry package, holds $VERSION (if the module has code)
  lib/Lazysite/Mod/<Name>/*.pm    handlers and helpers
  migrations/<version>/pre-NN-<slug>.pl
  migrations/<version>/post-NN-<slug>.pl
  migrations/<version>/end-NN-<slug>.pl
  i18n/en.json                    required if the module emits any text; other languages optional
  manager/<page>.md               manager pages (manager.page, 7.7); <page>.<lang>.md for other languages
  templates/components/*.tt       components (render.component)
  templates/system/*.md           system pages (system.page)
  templates/*.tt                  templates for $ctx->render->template
  assets/*                        served assets (render.asset)
  docs/*.md                       optional extra documentation
  t/00-conformance.t              generated, not edited (14.3 GT-1)
  t/*.t                           the module's own tests
  t/bench/fixtures.json           optional extra bench fixtures (14.3 GT-3)
```

Rules:

- L-1 MUST: `<Name>` is the id in CamelCase (`bad-url-blocker` gives
  `BadUrlBlocker`); every package the module defines is `Lazysite::Mod::<Name>`
  or below it. Checked by the lint (F-11).
- L-2 MUST: real directories and regular files only; no symbolic links anywhere
  in the module tree. [EXISTS for payload dirs, `Extensions.pm:148-177`.]
  Checked by the registry builder.
- L-3 MUST: no file outside the layout above except under `docs/` and `t/`;
  under `lib/` only `*.pm` files (no `.so`, `.pl` or other file a Perl
  lint would not read). `t/` is part of the source tree only: the package build leaves it out
  of the installed tree. Checked by conformance C-20 and the package build.
- L-4 MUST NOT: a module ships no executable script of its own for a web
  request (no `*.pl` endpoint); routes are handlers (section 7.1). During
  migration a route MAY name a `legacy_script` it replaces (`MIGRATION.md`).
  [CHANGES: today endpoints are root scripts, 02 §3.1.]
- L-5 MUST: templates, assets and manager pages pass the non-Perl scan (17.3).
  Checked by C-07.

## 3. The manifest (`module.json`)

The manifest is static JSON, read without running module code. It MUST validate
against `module-manifest.schema.json` (conformance C-01). [CHANGES: today the
descriptor is printed by running `perl X.pl --describe`, for every installed
extension, enabled or not, `Manager/Extensions.pm:444-454`.]

### 3.1 Field reference

Types: `str`, `int`, `bool`, `[x]` list, `{}` object. "Req" is required.
Defaults apply when a field is absent. Every text field is one line (the schema
refuses CR and LF).

| Field | Type | Req | Default | Meaning | Status |
|---|---|---|---|---|---|
| `manifest` | int, const 1 | yes | | Manifest format version | NEW |
| `id` | str `^[a-z][a-z0-9-]{1,39}$` | yes | | Module id, unique on the host | CHANGES (today `id` may differ from the file stem, 02 §1.2) |
| `name` | str 1-60 | yes | | Display name | EXISTS |
| `summary` | str 1-600 | yes | | One paragraph for the Extensions page | EXISTS as `description` |
| `version` | semver `X.Y.Z` | yes | | Module version; MUST equal `$VERSION` of the entry package. A module's first version is `1.0.0` | CHANGES (today unvalidated, 02 §1.2) |
| `core_api` | `^MAJOR.MINOR` | yes | | Core API range; write `^1.0` for core API 1.x (section 16) | NEW |
| `class` | `system`/`bundled`/`separate` | yes | | Section 1; `system` only for ids in the policy file (CAP-5) | NEW |
| `switchable` | bool | no | true | MUST be false for `system` | CHANGES (today `contract`, 02 §1.2) |
| `default_enabled` | bool | no | false | Enabled on provision, and on the upgrade that first installs it on an existing site unless an `imports[].switch` says off (4.1) | EXISTS (born disabled, ADR 0009) |
| `legacy_key` | `extensions/<file>.pl` | no | | The registry key the module answers to while `lazysite.conf` names it that way; unique; bound to the id in the policy file (R-20) | NEW |
| `package` | Debian package name | no | `lazysite-common` | The `.deb` that ships it | CHANGES (today only the release manifest marks files, 02 §1.2) |
| `namespaces` | `[str]` min 1 | yes | | Name prefixes owned (3.2) | NEW |
| `legacy_names` | `{actions, mcp_tools, config_keys, storage, files, routes, log_fields, front_matter, user_capabilities, cli_verbs, refusal_kinds, audit_actions, audit_origins}` of `[str]` | no | | Frozen published names claimed outside the namespaces (3.2); `files` are legacy files migrations may read (12.4) | NEW |
| `depends` | `[{id, version, optional}]` | no | `[]` | Section 5 | CHANGES (today `requires`, ids only, 02 §1.2) |
| `conflicts` | `[id]` | no | `[]` | Modules that may not be enabled together with this one | NEW |
| `auto_install` | `[id]` | no | | Glue module: on when all listed are on (5.2); only as the policy file lists | NEW |
| `deps.perl` | `[{module, package, min}]` | no | | Perl modules with their Debian package; each one is on the lint's `use` allowlist for this module (17.1) | EXISTS as `owns.deps` |
| `deps.bins` | `[{name, package, profile}]` | no | | Programs, each with a core exec profile (9.5) | EXISTS as `owns.bins`; `profile` NEW |
| `io_deps` | `[{module, capability, reason}]` | no | | Dependencies that do their own I/O; any entry makes the module isolated (9.4, 10.3) | NEW |
| `isolation` | `{egress, direct_reason, dns, max_concurrent}` | isolated tier only | | How the module worker reaches the network and how many calls it serves at once (10.3, `CORE.md` 5.8.4) | NEW |
| `entry` | `Lazysite::Mod::<Name>` | if code | | Root package | NEW |
| `capabilities` | `[capability]` | yes | | Contribution and service capabilities (section 9) | NEW |
| `config.keys` | `[config_key]` | no | | Config schema (7.5) | CHANGES (`config_schema`/`config_keys`) |
| `config.actions` | `[{action, label}]` | no | | Buttons on the generic config form (CF-6) | NEW |
| `config_reads` | `[key]` | no | | Other modules' or core's readable keys (CF-5); needs `config.read` | NEW |
| `secrets` | `[{name, description}]` | no | | Named outside-service secrets; needs `secrets.own` | NEW (today `Secrets.pm` by convention, 02 §7.1) |
| `crypto_keys` | `[{name, purpose, rotate_days}]` | no | | Keys core holds and uses for the module through `$ctx->crypto`; needs `crypto.own` (not isolated) | NEW |
| `uses_services` | `[{id, methods}]` | no | | Other modules' service methods this module calls (D-3); needs `service.call` | NEW |
| `imports` | `[{file, format, keys, secrets, values, switch, after}]` | no | | Declarative legacy imports, with value maps (12.4) | NEW |
| `egress` | `{fixed_hosts, operator_hosts_from, operator_srv, ports, content_chosen, timeout_ms, background_timeout_ms, max_calls_per_request}` | no | | Outbound policy (9.3) | NEW |
| `rate_buckets` | `[{name, limit, window_s, max_keys}]` | no | | Core-owned windowed counters (8.5); needs `rate.limit` | NEW |
| `gates` | `{flags, address_deny}` | no | | Core gate data the module may set (8.5); needs `gate.state` | NEW |
| `storage` | `[{name, path, kind, backup, rebuildable, site_package, schema_version, purge_on_uninstall}]` | no | | Storage areas (section 12) | CHANGES (`owns.storage`) |
| `contributes.*` | see section 7 | no | | Contributions | CHANGES (`owns.hooks`, `api_actions`, ...) |
| `defines_points` | `[point_def]` | no | | Points this module dispatches (6.4); `system`/`bundled` only | NEW |
| `provides_service` | `{package, methods: [{name, description, args_schema, returns, callers, effects}]}` | no | | A service named callers reach with `$ctx->service('<id>')` (8.8, D-3); `effects` is required and enforced | NEW (today one module loads another's internals, `lazysite-pay.pl:325, 376`) |
| `lifecycle` | `{install, enable, configured, disable, uninstall}` handlers | no | | Section 4 | CHANGES (`on_enable`, `on_save`, `on_disable`) |
| `performance` | `{preload, execution, file_scope_state, budget}` | yes | | Section 11 | NEW |
| `security` | `{handles_credentials, writes_site, threat_notes, personal_data}` | yes | | `handles_credentials`: receives, holds or forwards a user credential or an outside-service secret. `writes_site`: writes outside its own areas through core. `personal_data`: what personal data is stored, where, for how long; a finite `retention` of data in the module's own storage names the job (`retention_job`) that deletes it, while data in core-owned stores (rate buckets, logs) expires by core's own rules (C-20) | NEW |
| `i18n` | `{default: "en", languages}` | no | `en` only | Section 13 | NEW |
| `docs` | `{readme, changelog, security, extra}` | yes | | Section 15 | NEW |
| `tests` | `{dir: "t", conformance: true}` | yes | | Section 14 | NEW (H-12 named, unbuilt) |
| `files_sha256` | hex | yes | | Tree digest written by `lazysite module digest` (10.5); checked by validate, the loader and C-01 | NEW |

### 3.2 Namespaces, legacy names, i18n keys and refusal kinds

- N-1 MUST: every action name is `<ns>-<rest>`, every MCP tool name (including
  `actions[].mcp` twins) `<ns_>_<rest>` (namespace with `-` replaced by `_`),
  every config key `<ns_>_<rest>`, every storage path `<ns>/...`, every cookie
  `lzs_<ns_>_<rest>`, every route under `/<ns>` or `/manager/<ns>` or
  `/manager/<ns>-<page>`, every log field and front-matter key `<ns_>_<rest>`,
  every user capability containing `<ns_>`, every CLI verb `<ns>` or
  `<ns>-<rest>`, every module refusal kind and every rate bucket and gate flag
  name `<ns_>_<rest>`, every audit action `<ns>-<rest>`, for some `ns` in
  `namespaces`, unless the name is in `legacy_names`. Checked by the registry
  builder.
- N-2 MUST: a legacy name appears in core's frozen-names list
  (`/usr/share/lazysite/core/frozen-names.json`, `CORE.md` 6.2) with this
  module as its owner. A module MUST NOT invent a name outside its namespaces,
  and MUST NOT claim a frozen name owned by another module or by core. Checked
  by C-02.
- N-3 MUST: namespaces are unique on the host; core reserves `core`,
  `lazysite`, `manager`, `api`, `assets`, `cgi-bin`, `well-known`, `login`,
  `logout`, `account`, `claim`, `forgot`. Checked by the registry builder.
- N-4 MUST: when two namespaces on the host are hyphen-prefixes of each other
  (`notify` and `notify-xmpp`), a name belongs to the longest namespace it
  matches; a module MUST NOT register a name whose longest match is another
  module's namespace. Checked by the registry builder.
- N-5: the namespace is the id unless `MODULE-MAP.md` names another (for
  example `bad-url` for `bad-url-blocker`, matching the frozen `bad_url_*`
  config keys).
- N-6: i18n keys are `<ns>.<area>.<name>`, where `<ns>` is a namespace as
  written (hyphens allowed) and `<name>` may itself contain dots;
  `i18n/<lang>.json` is a flat object of key to string.
- N-7: core's refusal kinds are listed in `CORE.md` 5.12. A module kind is
  declared in `contributes.refusal_kinds` with its HTTP status; a frozen
  hyphenated kind (`store-uninspectable`) keeps its spelling only through
  `legacy_names.refusal_kinds`.

Reason: names are published surface (ADR 0008 items 4, 5, 9; 05 §2-3). Today
collisions are caught by per-kind checks (`Declared.pm:66-98`, `Hooks.pm:337`);
one prefix rule makes them impossible by construction and lets the 210 + 20
action names, 108 + 10 tools and 37 capabilities keep their spellings.

### 3.3 Cross-field rules the registry builder enforces

These cannot be said in JSON Schema; each refusal names the field.

- R-1 `class: system` implies `switchable: false` and `default_enabled: true`,
  and the policy file lists the id as `system` (CAP-5).
- R-2 every handler string names a function defined in the module's `lib/`,
  in the module's package tree, not `import`, `DESTROY`, `BEGIN`, `END`,
  `AUTOLOAD`. [EXISTS in part, `Hooks.pm:194-204`.]
- R-3 every elevated capability is in the policy file for this id, bound to a
  version range or digest that includes this release (9.2).
- R-4 every point used exists in the catalogue at the module's `core_api`, or is
  defined by a module in `depends`.
- R-5 every contribution's capability (6.3 "Contributes with", or a module-defined
  point's `point.extend` plus its `required_capability`) is in `capabilities`.
- R-6 every `budget.hooks` key is a point with a per-call ceiling that the module
  contributes to, and every point it contributes a handler to that has one has
  a key; the schema caps each value at the point's ceiling.
- R-7 `contributes.manager_pages[].capability`, `routes[].capability` and
  `actions[].gate` name user capabilities that exist (core's or a module's
  `user_capabilities`). [EXISTS for panels, `Hooks.pm` `_check_panels`.]
- R-8 an action with `gate: "ALWAYS"` carries `always_reason`; an action with
  `audit: "never"` carries `audit_reason`; a route with `access: "public"`
  carries `public_reason`; each reason is from the schema's closed set.
  [CHANGES: `ALWAYS` reasons exist as free text, `Hooks.pm:1357-1376`.]
- R-9 a route with `access: "capability"` carries `capability`.
- R-10 a route with any method other than GET, HEAD, OPTIONS, PROPFIND has
  `execution` `warm_fork` or `relay` (or belongs to an isolated module); an
  `inline` route accepts safe methods only and gets a read-only context (10.4).
- R-11 `defines_points` only in class `system` or `bundled`.
- R-12 `storage[].path` is under a namespace or in `legacy_names.storage`; no
  two modules claim overlapping paths; no path is or contains `cache/`,
  `auth/`, `locks/`, `rate/`, `logs/` or `daemon/`. [EXISTS in part,
  `Owns.pm:119-158`.]
- R-13 `version` equals the entry package's `$VERSION`.
- R-14 a module with a handler on a `hot` point (`request.gate`) is in the
  in-process tier, has `performance.preload: "pool"`, and every such hook
  carries `when.state` or `when.path_prefix`.
- R-15 a `page.gate` hook carries `when.front_matter_has`; every key named in
  any `when.front_matter_has` is declared by this module in
  `contributes.front_matter` or claimed in `legacy_names.front_matter`.
- R-16 `fail: "closed"` appears only on `decide` points; `fail: "open"` on a
  gate point (`request.gate`, `page.gate`) only with a `fail_open` entry for
  this id and point in the policy file.
- R-17 an isolated-tier module (10.3) carries `isolation`; an in-process module
  does not; `isolation.egress` is `direct` only with `direct_reason` and
  either an `io_deps` entry or a `deps.bins` entry whose exec profile has
  `network: egress` (reason `program_opens_own_socket`, 9.5); `none` only
  when the module has no `egress.*`, no `net.socket` and no such program;
  `isolation.dns: direct` only with `egress: direct`.
- R-18 every hook outside `request.gate` carries a `when` with at least one
  condition; `request.unmatched` hooks carry `methods` or `storage_nonempty`;
  `request.done` hooks carry `status`, and a `status` list holding a 2xx
  value needs a `done_all` entry for the module in the policy file (a hook on
  every successful request is a policy decision, F-MAJ-4).
- R-19 a route with `csrf: "signed_body"` carries `signature`, whose `secret` is
  a declared secret.
- R-20 `legacy_key` is unique on the host and the policy file binds it to this id.
- R-21 a config key of type `password` carries `secret` naming a declared
  secret; a `records` field marked secret does the same.
- R-22 `egress.operator_hosts_from` and `operator_srv[].from_key` name own keys
  of type `host`, `url`, `email` or `jid`.
- R-23 `assets[].inject_when` needs `asset.inject`; `template_vars[].markup:
  true`, `blocks[].markup: "trusted"` and any `components` need `render.markup`;
  `cli[].runs_as: "operator"` needs `cli.operator`.
- R-24 `deps.bins` only with `process.exec`; every `deps.bins[].profile` exists
  in core's exec profiles; `process.exec` only in the isolated tier.
- R-25 a route with `access: "public"` and any method other than GET, HEAD,
  OPTIONS, PROPFIND has `csrf` `visitor_token` or `signed_body`; `csrf:
  "required"` (session CSRF) is for `signed_in` and `capability` routes.
- R-26 every `uses_services` entry names a module in `depends` and methods
  that module's `provides_service` lists with this module in `callers`; every
  `callers` entry of a provider names a module whose `uses_services` names the
  method (both sides agree, or the build refuses); `uses_services` needs
  `service.call`.
- R-27 every `provides_service.methods[].effects` entry is a capability the
  provider holds; `effects` is present on every method (`[]` for none).
- R-28 `crypto_keys` only with `crypto.own`, and `crypto.own` only with at
  least one key; `secrets` only with `secrets.own`.
- R-29 `token_params` names are inside the module's namespaces (N-1) and are
  never core's token parameter names.

## 4. Lifecycle

### 4.1 States and verbs

```
 (absent) --install--> installed --enable--> enabled --(first dispatch)--> active (per process)
              |            ^  |                |  ^
              |            |  +--uninstall     |  +---- migrating (upgrade, 12.3) ----+
              |            |     (no purge:    |                                      |
              |            |      removed)     +--disable--> installed                |
              |            |                   +--(migration or enable fault)--> failed
              +--(invalid manifest, digest mismatch, policy refusal)--> quarantined
```

`failed` and `quarantined` modules run nothing (LC-1); `lazysite module clear
<id>` re-validates and returns the module to `installed` (or `enabled`, if it
was) when the cause is gone. A `removed` module's files may stay on disk; the
registry builder registers only modules whose state entry is `installed`,
`enabled`, `failed` or `quarantined`; files without a state entry are listed
as `available` and never registered.

| Verb | Who runs it | What happens | Module code run | Status |
|---|---|---|---|---|
| validate | registry builder, CI, `lazysite module validate` | Schema, cross-field rules (3.3), digest, lint (F-*), dependency graph, policy. No side effects. | none | NEW (today the declaration validator runs at enable, `Manager/Extensions.pm:634-654`) |
| install | package install or upgrade, then `lazysite upgrade` per site | Files placed by the `.deb`/installer; per site the module is recorded `installed` in `lazysite/modules.state.json`; `imports` run (12.4); storage areas created empty; `lifecycle.install` runs once. A `default_enabled` module installed on an existing site is then enabled unless an `imports[].switch` recorded it off | `lifecycle.install` | CHANGES (today files only) |
| migrate | `lazysite upgrade` per site, when the installed version is below the shipped one | Two stages across all modules (12.3); state `migrating` | migrations | NEW (02 §8: no migration hook) |
| enable | operator (Extensions page, `extension-enable` action, CLI) | Refused unless every hard dependency is enabled, every `deps` and `bins` is present (EXISTS, `Manager/Extensions.pm:490-578`), no `conflicts` module is enabled, and, for an isolated-tier module, isolation is available on this host (10.3 T-5); writes `extensions:`; rebuilds the registry; runs `lifecycle.enable` | `lifecycle.enable` | CHANGES |
| configure | operator | Only declared keys saved; `validate` handlers run; secrets stored (CF-4); `lifecycle.configured` runs | `config.keys[].validate`, `lifecycle.configured` | CHANGES (`on_save`) |
| activate | dispatcher, per process; the worker parent, per worker | In-process: the module's Perl is compiled on the first dispatch to one of its handlers, or in the pool parent if `preload: "pool"`. Isolated: the worker compiles it at start | entry package compile | CHANGES (today `require` at first `call_hook`, `Hooks.pm:1141-1150`) |
| disable | operator | Refused while an enabled module hard-depends on it; removes from `extensions:`; rebuilds the registry; runs `lifecycle.disable` as the last run; data kept (SM222: OFF never destroys) | `lifecycle.disable` | EXISTS (`on_disable`, `:665-717`) |
| uninstall | operator with `--purge`, or package removal | Refused while enabled, or while another installed module hard-depends on it. Without `--purge`: state becomes `removed`, data kept. With `--purge`: a backup of the module's storage is taken first, then `lifecycle.uninstall` runs, then storage areas with `purge_on_uninstall` are deleted and the state entry is removed | `lifecycle.uninstall` | NEW (02 §8: no uninstall verb) |
| clear | operator | Re-validate a `failed` or `quarantined` module | none | NEW |

### 4.2 Rules

- LC-1 MUST: a disabled, failed or quarantined module executes nothing and says
  so in the house refusal shape (`kind: "disabled"`), with one exception: an
  action with `read_while_off: true` answers while off and MUST NOT change
  anything (SM765). [EXISTS, ADR 0009 "Off means off".] Checked by C-08 (every
  point is dispatched with the module off and zero calls are asserted).
- LC-2 MUST: lifecycle handlers are idempotent: running one twice leaves the
  same state as once. Checked by C-08.
- LC-3 MUST: `lifecycle.disable` and `lifecycle.uninstall` do not fail the verb
  when they die; the die is logged and the verb completes (the operator's intent
  wins). `lifecycle.enable` and `lifecycle.install` dying refuse the verb.
- LC-4 MUST NOT: a lifecycle handler makes outbound calls except
  `lifecycle.configured`, which MAY when the module holds an `egress.*` or
  `net.socket` capability (for example an OIDC discovery fetch on save, 02 §7.2).
- LC-5 MUST: an upgrade that would leave an enabled module absent from the
  payload is refused. [EXISTS, `refuse_absent_extensions`, `install.pl:1719`.]
- LC-6: `class: system` modules have no enable or disable verbs; install runs
  enable implicitly. A `system` module that is `failed` or `quarantined` leaves
  its points and routes refused (fail closed: gates 503, routes and actions
  `kind: "disabled"`), `lazysite check` reports FAIL, and core's own phases keep
  serving.
- LC-7: an `upgrade` of an enabled module goes `enabled` to `migrating` to
  `enabled`, or to `failed` (12.3 MG-5).
- LC-8 MUST: every state change is an audit row written by core (origin `cli`,
  `ui` or `install`).

Refusals the operator may see, each with `kind`: `dependency_off`,
`dependency_missing`, `dependency_version`, `conflict`, `dependent_enabled`,
`missing_perl_module`, `missing_program`, `not_switchable`, `invalid_manifest`,
`digest_mismatch`, `policy_refused`, `isolation_unavailable`,
`migration_failed`, `still_enabled`.

## 5. Dependencies and ordering

### 5.1 Rules

- D-1 MUST: `depends[].version` is a caret range on the other module's
  `version`. Resolution is a topological sort over hard dependencies; a cycle,
  a missing module or an unsatisfied range refuses enable and the registry
  build. Ties are broken by module id. [CHANGES: `requires` has no version,
  `Hooks.pm:917-932`.]
- D-2 MUST: a module that contributes to a point defined by another module
  (6.4) lists that module in `depends`; `optional: true` makes the contribution
  inert while the other is off. Checked by R-4.
- D-3 MUST: the service contract is declared on both sides and checked by
  the registry builder (R-26): the caller lists the provider in `depends` and
  the methods in `uses_services`, and holds `service.call`; the provider lists
  the caller in each method's `callers`. During a method call core limits the
  provider's context to the method's `effects` (any other capability dies
  `capability_denied` and is audited), and a method whose `effects` include an
  elevated capability may be called only by a caller that holds the same
  capability; so `effects` is enforced, not self-attested (N-M4). Faults inside
  the method count against the caller's slot for that service (RE-3). With
  `optional: true`, `$ctx->service` returns undef while the other module is
  off, and the caller MUST handle that.
- D-4 MUST NOT: numeric priorities. Within one point, handlers run in an order
  computed from `before` and `after` constraints naming module ids; unrelated
  handlers run in dependency order, then id order. A constraint naming a module
  that is not enabled is ignored. A cycle refuses the registry build. Reason: 04
  §1.4 and §1.10 (WordPress priority wars; Apache `aszPre`/`aszSucc`).
  [CHANGES: today first declarer wins a clash, `Hooks.pm:423-477`.]
- D-5 MUST: at `request.gate` and `page.gate`, handlers of modules the policy
  file puts in the **security slot** (initially `maintenance`, `x402`) run
  first, in id order; other handlers run after. `before` and `after` order
  handlers within a slot only and can never move a handler into or ahead of
  the security slot.
- D-6 MUST NOT: a module reads another module's storage, config keys (except
  through `config_reads`), or packages. Cross-module work goes through a point
  or a declared service. Checked by the lint (F-08, F-11), C-03 (the module's
  tests run with only its declared dependencies enabled, Drupal Kernel style,
  04 §1.3), and, for isolated modules, by the worker having no view of the
  site tree (its storage is served by core per area, `CORE.md` 5.8.4).
- D-7 SHOULD: prefer a glue module with `auto_install` over making two feature
  modules know each other (04 §1.1, Odoo `auto_install`).

### 5.2 Glue modules

A glue module lists in `auto_install` the modules it joins and in `depends`
the same modules, and the policy file lists the id with exactly that set
(CAP-5). It is enabled when all are enabled and disabled when any is
disabled; it MUST NOT be switchable by the operator.

## 6. Injection point catalogue

### 6.1 Kinds

| Kind | Dispatch | Handler returns | Several handlers | Status |
|---|---|---|---|---|
| `event` | All handlers in order | ignored | yes | NEW |
| `filter` | Value passed through each handler in order | a value of the same type; any other type is a fault | yes | NEW |
| `decide` | Handlers in order until one answers | a response (answer) or `$ctx->decline` (no opinion); any other value, `undef` included, is a fault | yes, first answer wins | NEW |
| `around` | Handler gets `$next` | result of `$next->()` or its own | yes, nested | NEW; **no point of this kind is open in core API 1.0** (6.5) |
| `keyed` | Core calls the one handler registered under a key (route path, action name, source prefix) | per point | one per key; a second claim is a registry error | CHANGES (today per-kind clash rules) |
| `slot` | Like `keyed`, plus a config choice of which provider is active when several are enabled | per point | several providers, one or more active per point rule | CHANGES (identity providers today) |
| `data` | No code; core reads the declaration | n/a | yes | EXISTS for several kinds |

Every handler is called as `handler($ctx, $args)`: one calling convention.
[CHANGES: today four conventions coexist, 02 §2 last paragraph.] A **fault** is
what 11.3 RE-3 defines (a die other than the classified outcomes, a wrong
return, an over-deadline call); a refusal, a decline, a request-input
`invalid_argument` and a call refused by an open breaker are not faults. The
point's "On error" column says what a fault means.

### 6.2 Budget classes

Ceilings are CPU time of the handler's own work per call, measured with the
thread CPU clock (`clock_gettime(CLOCK_THREAD_CPUTIME_ID)`), judged as the p95
of a window (11.3), egress waits excluded (they have their own budget, 9.3).
All values proposed (D6, D31).

| Class | Runs | Ceiling per call | Aggregate per point | Hard deadline (11.3) | Other limits |
|---|---|---|---|---|---|
| `hot` | `request.gate`: every request that is not a cache hit | 50 us | 100 us | 100 ms | in-process only; no file read except the memoised stat of `cached`; no write; no egress; no exec; `preload: "pool"`; `when.state` or `when.path_prefix` |
| `warm` | Page miss, per-viewer page, identity on signed-in requests | per point, 200 us to 2 ms | 5 ms | 1 s plus the egress budget | egress only where the point allows it; read-only context in the page worker |
| `cold` | A door, route, action, 404 or CLI request | per point, 300 us to 50 ms | `request.unmatched` 1 ms | the route's `timeout_s` (default 30 s); 1 s for `request.unmatched` | no program started on a page request (P-4) |
| `post` | `request.done`: after the response is handed to the web server | 300 us | 1 ms | 100 ms | core-owned bounded writes only (`rate`, `gates`, `log`, `audit`, `jobs`) |
| `background` | Jobs, services, content events, module-defined background points | `content.changed` 20 ms; a module-defined point its `ceiling_us` (at most 200 ms) | | job `timeout_s`; module-defined point 10 s plus egress budget | longer work MUST enqueue a job |

Basis for the proposals: pooled cache hit 0.4-0.5 ms mean and page/pool 5.5 ms
CPU (03 §1); warm miss 12.6 ms (SM1169 via 03 §1); manager and DAV SLO p99
under 2 s (05 §4); the session check of three hook calls measured 3.3 ms warm
(03 §6.1). The ceilings are gates on CPU counters measured by core's CI
(14.3) and watched at run time (11.3), not on wall time under load (03 §6.2).

Phase 0 measured these bases on the bench VM (4 vCPU; CPU-bound Perl about 3.9
times slower than on the study host, `tools/bench.pl` 241.2 against 62.2 ms;
`phase0/MEASUREMENTS.md`, "How fast this host is"), and the bases change:

- The pooled cache hit was 13.15 ms mean CPU (p95 19.54), not 0.4-0.5 ms (0.4
  ms is about 1.6 ms at that ratio), and page/pool 13.74 ms (run D), not 5.5
  ms. A defect since fixed (SM1622) inflated the hit: its probe took the hit
  from 12.32 to 2.60 ms, so the baseline is to be re-run on the fixed engine
  (`phase0/MEASUREMENTS.md` items 1 and 13; `../PHASE-0-REPORT.md` section 4
  row 1, section 3.4 N4).
- Manager and DAV SLO p99 under 2 s: measured at p95 only, manager-api pooled
  wall 951.7 ms, manager-page CGI wall 1,511 ms, dav pooled wall 771.7 ms; these
  are consistent with the SLO at p95, and p99 was not measured (item 1).
- `content.changed` 20 ms: today's history commit is 45.97 ms mean and 62.39 ms
  p95 on the bench VM (git children 37.17 ms), over the ceiling by 3.1 times at
  p95; scaled by the 3.9 times ratio it would be about 16 ms, but the lab has no
  faster core, so the figure could not be re-measured (`phase0/MEASUREMENTS.md`
  item 5). **The owner ruled the history commit a job (23 December 2026, D20,
  `../DECISIONS.md`; `../PHASE-0-REPORT.md` section 3.4, N3).** The job keeps
  the contract of `t/unit/lib/18-git-guarantee.t`: version recording can never
  silently cease (one commit per write operation, and a failed commit reported
  in the same state by every surface); how a queued job keeps it is phase 6 work
  (MODULE-MAP U-3, MIGRATION phase 6).
- `post` 300 us: the breaker slot flush under CGI is 69.9 us mean and 163.8 us
  p95, within (item 8).

### 6.3 The catalogue

Columns: **Kind**; **Fires** (where and when); **Args** (the `$args` hash; the
request is always `$ctx->request`); **Returns**; **On error** (what a fault
means: `skip` the handler and log, `refuse` the request with 503 or 403 as
stated, `fail_call` the caller gets the house error shape); **Class**;
**Ceiling** (CPU p95 per call, proposed); **Contributes with** (the capability
every contribution to the point needs; `implicit` only for inert data points
that cannot run code or change a response; elevated ones marked E); **Needs**
(further capabilities the handler's own work needs); **Manifest**; **Status**.
No point is reachable without a capability.

#### Request pipeline

| Point | Kind | Fires | Args | Returns | On error | Class | Ceiling | Contributes with | Needs | Manifest | Status |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `request.gate` | decide | After identity and core's address-scope check, before routing; every request that is not a cache hit, only while the hook's `when.state` flag is set or its `when.path_prefix` matches (data the hot path also reads, CORE 5.5) | `{}` (identity via `$ctx->identity`) | response or decline | `refuse` with 503 (fail closed); `fail: "open"` only by policy ruling (R-16) | hot | 50 us | `hook.gate` (E) | `identity.read` if the handler reads identity | `contributes.hooks` | NEW (today the maintenance gate is called in 5 surfaces, 01 §6.1) |
| `request.route` | keyed by path | When the router matches a contributed route | `{ params => {...}, match => $rest }` | response | `fail_call` (500 house shape, crash audit row) | cold | 50 ms | `route.serve` | as the route's work needs | `contributes.routes` | CHANGES (H-4/H-5 `endpoints`: scripts become handlers; `warm` becomes `execution: "warm_fork"`) |
| `request.unmatched` | decide | No route, page, static file, alias table entry or asset answered; before the 404; any method the hook's `when.methods` names | `{}` | response (redirect, `status_page` 403/404/410, or text) or decline | `skip` | cold (runs on every 404, which scanners hit) | 300 us | `hook.fallback` | as its work needs | `contributes.hooks` | NEW (02 §8: "no page matched" hook missing; remap is a core special case) |
| `request.done` | event | After the response has been handed to the web server (pool: after the FastCGI request ends; CGI: after STDOUT is closed); every request, including cache hits and core refusals other than the address deny-set's (V3-m7), only where `when.status` matches | `{ status, refused_by }` (`refused_by`: the core refusal that answered, for example `deny_list`, `address_deny`, `body_cap`, or undef); the request view has every module's `token_params` and `path_token` segments removed and `header('Referer')` undef | ignored | `skip` | post | 300 us | `hook.done` | `rate.limit`, `gate.state` for what it records | `contributes.hooks` | NEW (blind review 02 guesses 2 and 22: counting after the response) |

#### Identity

| Point | Kind | Fires | Args | Returns | On error | Class | Ceiling | Contributes with | Needs | Manifest | Status |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `identity.provider` | slot keyed by provider id | Session mint, renew and verify for a provider session; the login page's options, banner and sign-in page | `{ provider, instance }`; handlers `on`, `still_valid`, `groups`, `login_option`, `banner`, optional `renew`, `signin_page` | per handler, as H-1 today (`on` 1/0, `still_valid` `ok`/`stale`, `groups` list) | any fault means not signed in (fail closed) | warm | 2 ms | `identity.provide` (E) | `egress.*` for login-time calls only; `still_valid` and `groups` make no synchronous egress on a page request: core caches the last verdict for the provider's `verdict_ttl_s` (data, default 300) and calls `renew` in a job | `contributes.extends` with `point: "identity.provider"`, `data: { grants, instances, verdict_ttl_s }` | CHANGES (H-1; core still signs, a provider never sees the key, `Hooks.pm:479-485`) |

#### Page serving and rendering

| Point | Kind | Fires | Args | Returns | On error | Class | Ceiling | Contributes with | Needs | Manifest | Status |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `page.gate` | decide | After the page is resolved and the ACL decided, before the cache is read; only for pages whose front matter has a key named in the hook's `when.front_matter_has`. A page with such a key is never written to the shared cache (CORE 5.15) | `{ page => { path, front_matter } }` | response (for example a 402) or decline | `refuse` with 503: a gate that faults does not give the page away | warm | 200 us | `hook.page_gate` (E) | `identity.read` if used | `contributes.hooks` (MUST carry `when.front_matter_has`) | NEW (x402 is hard-coded in `gates.pm`, 02 §4) |
| `page.source` | keyed by prefix | A page variable `prefix:spec` is resolved at render; `check` at page save | `{ spec, page => { path } }` | `resolve`: `{ value }` or `{ error, detail }`; core makes the value inert | `fail_call` (the variable is empty with an error marker) | warm | 2 ms | `render.source` | `egress.*` if it fetches (only when `live`, within `timeout_ms`) | `contributes.page_sources` | CHANGES (H-2) |
| `markdown.block` | keyed by block name | A fenced `::: name` construct during Markdown processing | `{ name, attrs, body, page => { path, front_matter } }` (`front_matter`: only the keys this module declares in `contributes.front_matter` or claims in `legacy_names.front_matter`) | `{ html }`; core sanitises it with the allowlist of 10.2 S-8 unless the block is `markup: "trusted"`; `$ctx->visitor_token->field` places a token (8.5) | `fail_call` (the block renders an error notice in place) | warm | 2 ms | `render.block` | `egress.content` if it fetches; `render.template` if it renders templates; `render.markup` (E) for trusted markup | `contributes.blocks` | NEW (fenced constructs are hard-coded in `pipeline.pm`, 05 §3 "7 fenced constructs") |
| `template.var` | keyed by name | A layout or template asks for the variable | `{ page => { path, front_matter } }` | a plain value (core escapes it), or markup when declared `markup: true` (core sanitises it) | `fail_call` (empty) | warm | 2 ms | `render.var` | `render.markup` (E) for markup | `contributes.template_vars` | CHANGES (H-10 `template_vars`) |
| `render.component` | data | Component search path for `::: NAME` components; the templates are scanned (17.3) | n/a | n/a | n/a | n/a | n/a | `render.markup` (E) | none | `contributes.components` | EXISTS (H-10 `components`) |
| `render.asset` | data, plus optional keyed `attrs` | Static serving at `/assets/<id>-<file>` (core) and, with `inject_when`, injection into a rendered page whose markup carries that attribute | `attrs`: `{ page => { path } }` | `attrs`: hash of `data-*` | `skip` | warm | 200 us for `attrs` | `asset.serve` | `asset.inject` (E) for `inject_when` | `contributes.assets` | EXISTS (H-10 `assets`) |
| `page.output` | filter | On a per-viewer page (signed in, or any page marked per-viewer) after layout, before output; never on a page written to the shared cache. Core replaces form tokens with placeholders before the call and puts them back after | `{ html, page => { path } }` | the HTML string; core's differential check refuses output that adds script elements, event attributes or URL schemes outside the allowlist (S-8) | `skip` (the unfiltered page is served) | warm | 1 ms | `hook.page_output` (E) | `identity.read` if used | `contributes.hooks` | NEW (today `_inject_admin_bar_live` is hard-coded, 01 §3.1) |
| `system.page` | data | Three-tier fallback for engine pages (site, then module, then core embedded) | n/a | n/a | n/a | n/a | n/a | `ui.system_page` (E) | none | `contributes.system_pages` | CHANGES (H-10 `system_pages` named and refused today; built here) |
| `front_matter.key` | data | `lazysite validate` and page save check declared keys and types; the page object exposes them | n/a | n/a | n/a | n/a | n/a | implicit | none | `contributes.front_matter` | NEW (22 engine keys hard-coded, `front-matter.pm:492`) |

#### Doors, actions and the manager

| Point | Kind | Fires | Args | Returns | On error | Class | Ceiling | Contributes with | Needs | Manifest | Status |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `api.action` | keyed by action name | A door (control API, MCP twin, CLI) calls the action after the core gate sequence (`CORE.md` 5.13) passed | `{ params => {...}, channel => api/mcp/cli/ui }` | `$ctx->ok(...)` or `$ctx->refuse(...)` | `fail_call` (`kind: "internal"`, crash audit row) | cold | 50 ms | `action.serve` | as its work needs | `contributes.actions` | CHANGES (H-9 `api_actions`; core's own 210 actions register here too, ending the `if/elsif` chain, 01 clumsy 3) |
| `mcp.tool` | keyed by tool name | MCP `tools/call` for a tool with no action twin, after the core gate | `{ arguments => {...} }` | MCP result content | `fail_call` | cold | 50 ms | `action.serve` | as its work needs | `contributes.mcp_tools` | NEW (02 §8: MCP tools beyond actions) |
| `refusal.kind` | data | Doors map a refusal `kind` to an HTTP status | n/a | n/a | n/a | n/a | n/a | implicit | none | `contributes.refusal_kinds` | EXISTS (H-9 `refusal_kinds`) |
| `user.capability` | data | The capability map, grid sections, `describe-capabilities`, `top_up_from` | n/a | n/a | n/a | n/a | n/a | `caps.define` (E) | none | `contributes.user_capabilities` | EXISTS (H-7 `capability_info`) |
| `manager.page` | data | `/manager/<ns>[-<page>]` served to a holder of the page's capability under the manager shell and its CSP (7.7) | n/a | n/a | n/a | n/a | n/a | `ui.page` | none | `contributes.manager_pages` | CHANGES (H-8 `panels`; a module page may now take the bare `/manager/<ns>` name) |

#### Content and site events

| Point | Kind | Fires | Args | Returns | On error | Class | Ceiling | Contributes with | Needs | Manifest | Status |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `content.changed` | event | After the core content service commits a save, delete, move or copy, or the config service commits a `lazysite.conf` change, from any door; `when.path_prefix` matches `path` or `from` (`/` matches every path); a `config` op has no path and matches only hooks without `path_prefix` | `{ op => save/delete/move/copy/config, path, from, by, origin }` (`path` and `from` content paths; `from` for move and copy; `by` the acting user or `system`; `origin` the door) | ignored | `skip` | background | 20 ms | `hook.content` | `content.read` to read the content: reads run as core's system identity, which reads any content path the deny-list allows and no private store | `contributes.hooks` | NEW (today each door calls git, registries, aliases and briefs itself, 01 §4.4) |

#### Runtime, operations and CLI

| Point | Kind | Fires | Args | Returns | On error | Class | Ceiling | Contributes with | Needs | Manifest | Status |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `scheduler.job` | keyed by job name | The core scheduler, every `every_s` seconds, in a child (or the module worker) with the job's `timeout_s` | `{ last_run, now }` | `{ ok, note }` | logged in the job ledger; next run as scheduled | background | `timeout_s` (wall) | `jobs.run` | `jobs.enqueue` only to enqueue other jobs | `contributes.jobs` | NEW (02 §8: payments' job is hard-coded in `Scheduler.pm:159`) |
| `daemon.service` | keyed by name | `lazysited` supervisor: `wanted` every few seconds, `run` in its own child (or the module worker) | `wanted`: `{}`; `run`: `{}` | `wanted`: true/false; `run`: exit code | `wanted` faulting means not wanted | background | n/a | `daemon.service` | as its work needs | `contributes.services` | EXISTS (H-5 `services`; name `scheduler` reserved) |
| `ops.check` | keyed by name | `lazysite check` for an enabled module | `{}` | arrayref of `{ level => OK/WARN/FAIL/INFO, text, fix }` | a fault is a WARN naming the module | cold | 1 s (wall) | `ops.check` | as its work needs | `contributes.checks` | EXISTS (H-6 `checks`) |
| `cli.verb` | keyed by verb | `lazysite <verb> ...` | `{ argv => [...] }` | exit code; output through `$ctx->response->text` | exit 70 with the error | cold | n/a | `cli.verb`; `cli.operator` (E) for `runs_as: "operator"` | as the verb's work needs | `contributes.cli` | NEW (19 verbs hard-coded in `lazysite-cli.pl:47-98`, 05 §3) |

#### Declarations read by core (data points)

| Point | Kind | Fires | Args | Returns | On error | Class | Ceiling | Contributes with | Needs | Manifest | Status |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `config.key` | data | Config service: typed read, Extensions page form, `config-set` allowlist, export | n/a | n/a | n/a | n/a | n/a | implicit | `secrets.own` for password keys | `config.keys` | CHANGES (`config_schema`, `config_keys`, ruling 214 `records`) |
| `storage.area` | data | Backups, site packages, uninstall purge, `lazysite check` permissions | n/a | n/a | n/a | n/a | n/a | `storage.own` | none | `storage` | CHANGES (`owns.storage`; consumers made real) |
| `log.field` | data | Access-log record fields a module may set with `$ctx->log->field` | n/a | n/a | n/a | n/a | n/a | implicit | none | `contributes.log_fields` | NEW |
| `timing.phase` | data | `Server-Timing` and the access log's `tm` | n/a | n/a | n/a | n/a | n/a | implicit | none | `contributes.timing_phases` | CHANGES (`Timing::register_phases`, ruling 370) |
| `deny.pattern` | data | The deny-list applied by core on every door (it only adds refusals) | n/a | n/a | n/a | n/a | n/a | implicit | none | `contributes.deny` | NEW (deny-list is a core list today, 05 #37) |
| `docs.file` | data | Generated reference and the Extensions page | n/a | n/a | n/a | n/a | n/a | implicit | none | `docs` | CHANGES (H-10 `docs` named, unbuilt) |
| `tests.dir` | data | The conformance runner and the gate | n/a | n/a | n/a | n/a | n/a | implicit | none | `tests` | CHANGES (H-12 `tests` named, unbuilt) |

#### Points defined by modules (6.4)

| Point | Kind | Owner | Fires | Args | Returns | On error | Class | Ceiling | Contributes with | Needs | Manifest | Status |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `handlers.type` | keyed by type name | `handlers` | Form submission and timer deliveries; handler editing | see 6.4.1 | see 6.4.1 | `fail_call`: a failed delivery is recorded and retried by the handlers module's rules (6.4.1) | background | 200 ms | `point.extend` | as the delivery's work needs | `contributes.extends` | CHANGES (H-3 `handler_types`, origins `form`/`timer`) |
| `mail.transport` | slot | `mail` | `$ctx->mail->send` from any module; the active transport is chosen in config | see 6.4.2 | see 6.4.2 | `fail_call` | background | 200 ms | `point.extend` | `net.socket` | `contributes.extends` | NEW (02 §4: "a transport hook is the missing generic"; today `Handlers.pm:2471` shells out to `form-smtp.pl`) |
| `notify.channel` | keyed by channel name | `notify` | The notify outbox delivers a notice on a channel | see 6.4.3 | see 6.4.3 | `fail_call` | background | 200 ms | `point.extend` | as the channel's work needs | `contributes.extends` | NEW (XMPP is in core `Notify.pm`, 02 §4) |

### 6.4 Points defined by modules

A `system` or `bundled` module MAY define points in `defines_points` when the
point's only caller is that module (Backstage extension points, 04 §1.6).
Rules:

- DP-1 MUST: the definition gives kind, handler names (all and required), args
  and return schemas, the `data` schema, budget class, CPU ceiling, required
  capability and on-error behaviour (the schema requires each); the generated
  catalogue includes it under the owner's id and version, and this section
  carries the contract of every module-defined point in core API 1.0.
- DP-2 MUST: the owner dispatches only through the core dispatcher
  (`$ctx->dispatch_point`), so ordering, budgets, capability checks, tiers,
  deadlines and off-means-off apply as for core points.
- DP-3 MUST: changing an existing module-defined point's args, return or data
  is a major version of the owner module.
- DP-4: core API 1.0 starts with three module-defined points, below. A
  contributor's `extends` entry names the point and key, gives every required
  handler, and its `data` validates against the definition's `data_schema`
  (C-05).

#### 6.4.1 `handlers.type` (owner `handlers`)

| Handler | Required | Args | Returns |
|---|---|---|---|
| `parse` | yes | `{ config }` (the handler's stored config text) | `{ ok => 1, config => {...} }` or `{ ok => 0, error }` |
| `on_save` | no | `{ config }` | `{ ok => 1 }` or `{ ok => 0, error }` |
| `on_delete` | no | `{ config }` | ignored |
| `deliver` | yes | `{ origin => "form"/"timer", record => {...}, config => {...} }` | `{ ok => 1, note }` or `{ ok => 0, error, retry => 0/1 }` |

`data`: `{ label (required), cap (user capability to edit), origins: ["form","timer"], schema }`.
Retries: the `handlers` module retries a `retry => 1` delivery after 1, 5 and
30 minutes, then records it failed; delivery is otherwise best effort, as
today.

#### 6.4.2 `mail.transport` (owner `mail`)

| Handler | Required | Args | Returns |
|---|---|---|---|
| `send` | yes | `{ message => { to => [..], from, reply_to, subject, text, html, headers => {..} } }` (headers from an allowlist: `List-Unsubscribe`, `Message-ID`, `In-Reply-To`) | `{ ok => 1, id }` or `{ ok => 0, error, retry => 0/1 }` |
| `status` | no | `{}` | `{ ready => 1/0, reason }` |

`data`: `{ label (required) }`. The active transport is the `mail_transport`
config key (the key of one `extends` entry).

#### 6.4.3 `notify.channel` (owner `notify`)

| Handler | Required | Args | Returns |
|---|---|---|---|
| `deliver` | yes | `{ notice => { id, type, severity => info/warn/alert, subject, text, url, created }, recipient }` | `{ ok => 1, id? }` or `{ ok => 0, error, retry => 0/1 }` |
| `status` | no | `{}` | `{ ready => 1/0, reason }`, used by the notify module's route report ("would this channel be reached, and if not why") |

- `text` is already rendered by `notify` for this channel from its templates
  (`<type>.<channel>` falling back to `default.<channel>` and `default`),
  plain text, cut to the channel's `max_length`. A channel never renders
  templates.
- `recipient` is the channel address `notify` resolved for the person, or
  undef. A channel whose `data.own_recipient` is true ignores it and sends to
  its own configured recipient (XMPP today: one configured address).
- `retry`: `notify`'s outbox retries a `retry => 1` failure after 1, 5 and 30
  minutes, then marks it failed; `retry => 0` marks it failed at once.
  Delivery stays best effort; the outbox keeps the record either way.
- `error` is a message for the operator through `$ctx->t`.
- `data`: `{ label (required), max_length (integer), own_recipient (bool) }`.

### 6.5 What core API 1.0 does not open

- No `request.guard` point (a code handler on every request including cache
  hits; owner decision D27). Request screening is data: a module with `gate.state` adds addresses
  to core's deny-set (`$ctx->gates`, 8.5), which core checks in phase 3 and the
  hot path reads (CORE 5.2, 5.15). A future code guard follows 6.6 and would
  carry the hot class, a store-empty short-circuit and a security slot.
- No `around` point. No current feature needs to wrap a core phase (MODULE-MAP
  lists every feature's points), and an around on a core phase is the
  override-shaped mechanism 04 §3.1 recommends against. A future around point
  follows 6.6.
- No method override, inheritance from core packages, `around`/`before`/`after`
  modifiers on core packages, or replacement of core services. (F-12, F-13.)
- No hook inside a per-item loop (per row, per link, per Markdown line).
  Reason: 03 §6.1 design consequence 2.

### 6.6 Asking for a new point

A need that no point covers is a new **generic** core point, filed on its own
(ruling 370: "core stays small, features are extensions, core gains only a
generic hook"). The module author MUST NOT work around the gap. The filing
states: the point id, kind, where it fires, args and return, budget class and
ceiling, contribution capability (and whether elevated), on-error rule, at
least two plausible users (one may be hypothetical but MUST be named), and the
conformance check it adds. Core adds the point in the same change as its
dispatcher call, its catalogue entry, its schema entries (hook enum, budget
ceiling, capability), its kit fixture and its generated bench scenario.

### 6.7 Reconciliation with today's hook kinds

`%KINDS` in `lib/Lazysite/Extensions/Hooks.pm:78-173` has 13 live kinds and 3
named kinds refused until a consumer exists. (05 summary item 3 says "15 hook
kinds" and lists 16 names; the code has 16 entries.)

| Today (`Hooks.pm`) | H-n | Live | Here | Change |
|---|---|---|---|---|
| `identity_provider` | H-1 | yes | `identity.provider` | Same functions; declared under `extends`; handler signature `($ctx, $args)`; verdict cached by core |
| `page_sources` | H-2 | yes | `page.source` | Same fields; `timeout_ms` added; core prefixes `scan db json url schedule` become contributions of `registries`, `data`, `render` (`json`, `url`) and `handlers` |
| `handler_types` | H-3 | yes | `handlers.type` | Owner moves from core to the `handlers` module |
| `endpoints` | H-4/H-5 | yes | `request.route` | Script becomes a handler; `warm` becomes `execution: "warm_fork"`; `preload` becomes the module's `performance.preload: "warm_fork_parent"` |
| `services` | H-5 | yes | `daemon.service` | Unchanged in meaning |
| `checks` | H-6 | yes | `ops.check` | Named records instead of a function list |
| `capability_info` | H-7 | yes | `user.capability` | Unchanged in meaning; core's own capabilities are declared the same way |
| `panels` | H-8 | yes | `manager.page` | `cap` renamed `capability` |
| `api_actions` | H-9 | yes | `api.action` | Core's own actions use it too; `Declared::mirror` is retired |
| `refusal_kinds` | H-9 | yes | `refusal.kind` | Unchanged |
| `assets` | H-10 | yes | `render.asset` | Unchanged; injection needs `asset.inject` |
| `components` | H-10 | yes | `render.component` | Unchanged; needs `render.markup` |
| `template_vars` | H-10 | yes | `template.var` | `per_viewer` and `markup` added |
| `system_pages` | H-10 | no | `system.page` | Built |
| `docs` | H-10 | no | `docs.file` | Built |
| `tests` | H-12 | no | `tests.dir` | Built |
| `Timing::register_phases` (generic call, ruling 370) | - | yes | `timing.phase` | Becomes data |
| descriptor `on_enable`, `on_disable`, `on_save` | - | yes | `lifecycle.enable`, `disable`, `configured` | Handlers instead of descriptor actions |
| descriptor `actions` (`--action` subprocess) | - | yes | `api.action`, `cli.verb` or `config.actions` | No subprocess convention |

## 7. Contributions as data

Contributions are declared in the manifest and bound to handlers by name. The
registry builder detects every collision at build time.

### 7.1 Routes (`contributes.routes`, point `request.route`)

- RT-1 MUST: `path` is under the module's namespace or a legacy route; `match`
  is `exact` or `prefix`; overlapping claims by two modules refuse the build.
- RT-2 MUST: `access` is `public` (with a `public_reason` from the closed set),
  `signed_in`, or `capability` (with `capability`). The core checks access
  before the handler runs. Checked by C-10.
- RT-3 MUST: `csrf` is `required` (a state-changing method needs core's
  session CSRF token, checked by core before the handler; token-authenticated
  callers are exempt as today, `Csrf.pm:42-43`; for `signed_in` and
  `capability` routes), `visitor_token` (for `public` routes: core's hourly
  visitor token, `CORE.md` 5.16, checked before the handler for MAC, host,
  form id, a bucket that is the current or the previous hour, and a
  same-origin `Origin` or `Sec-Fetch-Site` when present; a failure is 403 and
  the handler does not run; the handler gets `$args->{visitor_token} = {
  form_id, bucket }`; owner decisions D32, D39. The token is the same for
  every visitor in an hour: it is a freshness and origin check, not a secret,
  so a public route MUST NOT act on ambient identity), `signed_body` (core verifies
  the `signature` declared on the route, over the raw body, with the declared
  secret and scheme, before the handler runs; a failed check is refused 401
  and audited; [CHANGES: draft 1 left verification to the handler;
  `Endpoint::read_signed_body` EXISTS]), or `safe_methods_only` (the route
  accepts only GET, HEAD, OPTIONS, PROPFIND). Checked by C-11.
- RT-4 MUST: the body is capped by `max_body_kb` before it is read (core).
  [EXISTS in the request kit, `Endpoint.pm:67`.]
- RT-5: `execution` is `inline` (in the worker that received the request,
  safe methods only, read-only context), `warm_fork` (a fresh child of a warm
  parent that preloaded the module), or `relay` (fork and exec of a fresh
  process). An isolated module's routes run in its module worker, where
  `warm_fork` means a fresh child of the worker. Under plain CGI every request
  is already a process; `execution` then selects only the read-only context.
  Core enforces `timeout_s` (11.3).
- RT-6: `legacy_script` and `legacy_action` map an existing public script name
  (and its `?action=`) to this route, so vhost templates and clients keep
  working (`MIGRATION.md` 3). With `legacy_shape: true` the route answers
  refusals in today's shape (HTTP 200 with `{ ok: 0, error }`) until phase 9,
  for clients that read only the body; a route without it uses the statuses of
  `CORE.md` 5.12.
- RT-8: `path_token: true` marks a route whose path below it carries a
  one-time secret; with `contributes.token_params` (query names), core removes
  them from the access log and from every other module's request view, as it
  does its own token parameters (8.2).
- RT-9: `max_body_kb` is a ceiling (schema maximum 65536); `max_body_key`
  names an own integer config key an operator uses to lower it. A body over
  1 MiB reaches an isolated module as a stream (`CORE.md` 5.8.4).
- RT-7 MUST: a door route that calls `$ctx->actions->dispatch` declares
  `door_channel`; core stamps that channel and the request's verified caller on
  every dispatched call; the handler cannot pass either (F-MIN-7).

### 7.2 Actions (`contributes.actions`, point `api.action`)

- AC-1 MUST: the same fields today's `%ACTION` rows carry: `gate` (user
  capabilities, or `ALWAYS` with `always_reason`), `cookie_cap`, `mutates`,
  `destructive`, `scoped`, `instance_wide`, `changes_access`, `content_write`,
  `read_while_off`, `mcp` (twin tool name), `params` with `in` (`body`,
  `query`, or `any`: the body value wins when both are present), `required`
  and an optional `legacy_name` (today's spelling, accepted on `legacy_action`
  calls until phase 9). `cookie_cap` is one capability or a list of which any
  one admits (today's `a|b`); absent, it is `gate`. [EXISTS,
  `ControlApi/Actions.pm`, 05 §2.] `instance_wide` applies to reads too: a
  domain-confined caller is refused.
- AC-2 MUST: every param carries a JSON Schema (`schema`); core validates
  before the handler runs, for every door. [CHANGES: today only MCP validates
  against a schema, `mcp.pl:177`.]
- AC-3: `audit` defaults to `auto`: core writes one audit row for every
  mutating call, with origin (door) and module id; the handler writes none for
  that call. `never` needs `audit_reason`. A route is not an action: a route
  that changes state writes its own row with `$ctx->audit->record` (needs
  `audit.write`), with an origin from `legacy_names.audit_origins` or
  `system`, and C-14 checks it. [EXISTS as a rule,
  `Actions.pm:1354`; CHANGES: now written once by core.]
- AC-4 MUST: a twin (`mcp`) uses the same handler; the MCP door derives the
  input schema from `params`.
- AC-5 MUST: the handler returns `$ctx->ok(...)` or `$ctx->refuse($kind, ...)`.
  A refusal means the request was not carried out. An operation that was
  carried out and found a remote failure (a test message that did not arrive)
  returns `$ctx->ok(result => "failed", ...)` with its detail.
- AC-6 MUST: `mutates` is true when a call may cause any state change or
  external effect. Core observes effects: in a call to an action declared
  `mutates: false`, any durable-write method, outbound call that is not a GET,
  program run (`exec->run`), mail, notice or job enqueue through `$ctx` dies
  `capability_denied`, and the call is audited as a module defect. Checked by
  C-33.
- AC-7: `timeout_s` (default 30, at most 120) is the action's hard deadline. An
  action may wait on a remote or a program within it; longer work enqueues a
  job, and a site without the daemon runs no jobs (`CORE.md` 5.11).

### 7.3 MCP tools (`contributes.mcp_tools`, point `mcp.tool`)

For MCP-only tools (25 exist today, 05 §1.6). Fields: `name`, `handler`,
`description`, `input_schema`, `annotations`, `gate`, `mutates`. Core validates
`input_schema` and gates before the handler; AC-6 applies.

### 7.4 User capabilities (`contributes.user_capabilities`)

Fields as `capability_info` today: `name`, `section`, `label`, `title`,
`grants`, `unlocks_ui`, `top_up_from` (ruling 71). Needs `caps.define`
(elevated: a definition with `top_up_from` widens what existing holders get). A
module MUST NOT redefine a core or another module's capability. A new
capability walks the parity points ADR 0009 names; with one registry they are
generated rather than hand-kept. Core's own user capabilities (today the map
in `Capabilities.pm`) are listed by the kit's `core_user_capabilities()`,
generated from core's schema; R-7 checks names against it.

### 7.5 Config schema (`config.keys`)

- CF-1 MUST: every key the module reads from `lazysite.conf` is declared, with
  `type`, `label`, `default`. Core parses `lazysite.conf` once (CORE 5.3) and
  `$ctx->config->get` returns typed values (8.3).
- CF-2: types and their typed values: `text`, `email` (one address), `url`,
  `host`, `jid` (`local@domain[/resource]`), `choice` (`choices`): a string;
  `toggle`: 1 or 0 (the file holds the `on`/`off` literals, default `on`/`off`;
  the manifest `default` is a JSON boolean); `integer` (`min`/`max`): an
  integer; `list`: an array of strings (comma-separated in the file, items
  trimmed, empty items dropped; default a JSON array); `records` (ruling 214):
  an array of hashes with secret fields left out; `password`: never readable
  (CF-4). An absent key gives its `default`, or undef (a toggle: 0). [EXISTS,
  `Manager/Extensions.pm:1110-1135, 1313-1400`.]
- CF-3 MUST: line breaks are refused in any value. `validate` is called as
  `validate($ctx, { key => $name, value => $typed })` with a read-only context
  that has no egress; it returns `$ctx->decline` when the value is acceptable
  or `$ctx->refuse(invalid => $ctx->t(...), field => $name)`. A key with
  `references` is checked by core first (the named profile, domain, user or
  group exists). [EXISTS as save-time validators.]
- CF-4 MUST: a `password` key names a declared secret in `secret`; core stores
  the value there, never in `lazysite.conf`; a blank submission keeps the
  stored value; the module reads it with `$ctx->secrets->get($name)`. Legacy
  password values in conf files are moved by `imports[].secrets` (12.4).
- CF-5 MUST: `config_reads` names only readable keys: core keys the core schema
  marks `module_readable` (initially `site_name`, `site_url`, `time_zone`,
  `default_lang`; the full list is settled with U-10) and other modules' keys
  that are neither `password` nor secret. Checked by the registry builder.
- CF-6: `config.actions` puts a button on the module's generic configuration
  form for each named own action; the form calls it through the control API
  with the operator's session and CSRF token, and shows the result.
- CF-7 SHOULD: a module has no on/off key of its own; the module switch is the
  switch. A legacy on/off key is turned into the switch by `imports[].switch`.

### 7.6 Jobs, services, checks, CLI verbs

- JB-1 MUST: `every_s` at least 60; `timeout_s` at most 3600. The scheduler runs
  a job in a child process (an isolated module's job in its worker) with the
  egress mode `scheduled` (the mode is what the caller is, never what it asks
  for, `Egress.pm` header).
- SV-1: services as `services` today; `wanted` MUST be cheap (called every few
  seconds).
- CL-1 MUST: `runs_as: "operator"` verbs (needing `cli.operator`) are run by the
  `lazysite` CLI after its own privilege handling (it drops to the site owner
  as `upgrade --all` does, SM139); a module never handles root.
- OC-1: an `ops.check` handler returns an array reference of records.

### 7.7 Manager pages (`contributes.manager_pages`, point `manager.page`)

- MP-1: `manager/<page>.md` is served at `/manager/<page>`; `<page>` is `<ns>`
  or `<ns>-<rest>` (or a legacy route).
- MP-2: the page is Markdown with the manager front matter (`title`,
  `layout: manager`); core serves it inside the manager shell to a holder of
  the declared `capability`, under a CSP whose `script-src` lists exactly the
  page module's own script assets (`/assets/<id>-<file>`, each as a full path
  source) and core's shell script, with no inline script. Core serves a
  manager page only to a navigation: a request whose `Sec-Fetch-Mode` is
  present and not `navigate`, or whose `Sec-Fetch-Site` is present and not
  `same-origin` or `none`, is refused 403, so a script cannot fetch another
  module's page to read its token (browsers that send no Fetch Metadata keep
  that residual).
- MP-3 MUST: the page's CSRF token is minted by core bound to the user, the
  hour and **the module's namespace**; the control API door admits a call
  carrying such a token only for that module's own actions, refusing any other
  action at the door (`CORE.md` 5.13 step 8; draft 3 also admitted core read
  actions without listing them, V3-m11),
  whatever the script does. No module script receives the session cookie
  (HttpOnly) or a token of wider reach. Scripts call actions through the
  control API (`/cgi-bin/lazysite-manager-api.pl?action=<name>`) with that
  token; 17.3 also checks the names lexically, as a review aid (N-M5).
- MP-4: I-1 applies to page text the module writes: a manager page's other
  languages are `manager/<page>.<lang>.md`, chosen by the manager's language;
  a page moved unchanged from today keeps its text until its first change.

### 7.8 Other data contributions

`system_pages`, `assets`, `components`, `template_vars`, `page_sources`,
`blocks`, `front_matter`, `log_fields`, `timing_phases`, `deny`,
`refusal_kinds`: shapes in the schema; meaning in section 6.3.

## 8. The context object

### 8.1 Rules

- CX-1: every handler receives `$ctx`, built by core for that call. It is
  opaque: an inside-out object whose state and granted capability set live in
  core-private storage, so no hash is reachable from module code (F-14).
- CX-2 MUST NOT: a module constructs, stores beyond the call, or subclasses
  it, or keeps `$ctx`, a store handle or the identity in a closure or file-scope
  variable (F-15; C-24 probes carry-over).
- CX-3: each service checks the call's granted capabilities **at the call**
  and dies `capability_denied` (logged, audited as a security event, counted as
  a fault) when the capability is absent.
- CX-4: services die with an error object `Lazysite::Module::Error` (`->kind`,
  `->message`, `->field`). Kinds: `capability_denied`, `read_only_context`,
  `not_declared`, `invalid_argument`, `not_found`, `conflict`,
  `store_unreadable`, `store_unwritable`, `lock_timeout`, `egress_refused`,
  `egress_failed`, `egress_timeout`, `egress_busy`, `exec_refused`,
  `exec_failed`, `exec_timeout`, `deadline`, `service_unavailable`. A handler
  MAY catch them; uncaught, the point's on-error
  applies, except that an uncaught `invalid_argument` from a body reader or
  `config->set` is answered by core as `invalid` (400).
- CX-5: in a read-only context (10.4) every method marked W below dies
  `read_only_context`; methods marked B (core-owned, bounded) are allowed.
- CX-6: in an isolated module the same API is served in the call child; every
  service, storage included, is a `svc` call core checks against the context
  it holds for that call (`CORE.md` 5.8.4), except `exec` (9.5) and a `work`
  area (ST-9), which the call child performs itself; `now` comes from the call
  frame.
- "implicit" below means no capability is needed.

### 8.2 Request and response

`$ctx->request` is implicit on request points, routes and actions; it is undef
in jobs, services, `content.changed`, lifecycle, migrations and CLI verbs.

| Method | Returns | Failure / notes |
|---|---|---|
| `method` | `GET`, `POST`, ... | |
| `path` | path as received, query removed, not decoded; for other modules, segments below a `path_token` route are replaced by `-` | |
| `path_decoded` | percent-decoded once, UTF-8, dot segments resolved, repeated `/` collapsed | core refuses an undecodable path (400) before any module point; security matching SHOULD use this form |
| `query_string` | raw query with core's token parameters (claim, reset and magic-link keys, OAuth `code` and `state`) and other modules' `token_params` removed, `''` when none | modules holding `auth.flows` or `identity.provide` see the full query |
| `query($name)` | first value, decoded, or undef | token parameters always undef (as above) |
| `query_all($name)` | list of values | |
| `host` | served host, lower case, no port | |
| `scheme` | `http` or `https` | |
| `address` | visitor address after `trusted_proxies` (SM929), IPv4 dotted or IPv6 compressed; undef when there is none (unix socket, dev server, CLI) | undef means "no address": never grant on it; a per-address limit uses the shared key `'-'` for it, so unknown addresses share one allowance and an absent address is never a bypass |
| `header($name)` | value or undef | allowlist: Accept, Accept-Language, Content-Type, Content-Length, If-None-Match, If-Modified-Since, User-Agent, Origin, Referer (query removed). Cookie and Authorization are never visible; core verifies credentials |
| `cookie($name)` | value or undef | `cookies.own`; only `lzs_<ns_>_*`; another name dies `invalid_argument` |
| `body_json`, `body_form` (name to value, or arrayref for repeats), `body_multipart` (list of `{ name, filename, type, size, read }`), `body_raw` (octets) | parsed body | `request.body`; routes only (actions get parsed `params`); capped by `max_body_kb` before reading; malformed input dies `invalid_argument` |

`$ctx->response` (implicit where the point returns a response). Every method
returns a response object for the handler to return.

| Method | Notes |
|---|---|
| `html($status, $body)`, `json($status, $data)` | |
| `text($status, $body, content_type => ...)` | default `text/plain; charset=utf-8` |
| `redirect($code, $location)` | 301, 302, 303, 307, 308; strips CR and LF, refuses `//host`, `\` and schemes other than http and https (`invalid_argument`), escapes the body; a same-site absolute path (`/...`) is allowed even when built from request data; another host needs `response.offsite_redirect` (elevated) |
| `status_page($status)` | core's system page for 403, 404, 410 or 503 |
| `not_found` | same as `status_page(404)` |
| `file($area, $rel, content_type => ...)` | streams a file from the module's own storage area |
| `header($name, $value)` | allowlist: Cache-Control, Content-Disposition, Content-Language, ETag, Last-Modified, Vary, Retry-After, X-Robots-Tag; any other name dies `invalid_argument` |
| `cookie($name, $value, max_age => , script_readable => 0, same_site => 'Lax')` | `cookies.own`; name `lzs_<ns_>_*`; core sets `Secure` on https and `HttpOnly` unless `script_readable` |

Core owns `Set-Cookie`, `Location` and every security header: they are set
only through the methods above, security headers are added last and cannot be
overridden.

### 8.3 Identity, ACL and config

| Method | Capability | Returns | Failure / notes |
|---|---|---|---|
| `identity->signed_in`, `is_token`, `is_operator`, `confined` | `identity.read` | 1 or 0 | `confined` is 1 for a caller limited to some domains or paths (a scoped token, or a user with domain scopes): today's `caller_is_confined` |
| `identity->user` | `identity.read` | user name or undef | |
| `identity->groups`, `scopes` | `identity.read` | array reference (`[]` when none; `scopes` is `[]` for an unscoped token) | |
| `identity->via` | `identity.read` | `cookie`, `token`, `provider`, `proxy` or `none` | |
| `identity->has($user_cap)` | `identity.read` | 1 or 0 | |
| `acl->may_read($path)`, `may_write($path)`, `may_reach_domain($host)`, `in_scope($path)` | `acl.query` | 1 or 0 | the one ACL implementation (CORE 5.5) |
| `acl->address_in($profile)` | `acl.query` | 1 or 0 | 0 for an unknown profile, logged once per process |
| `acl->profile_exists($name)`, `acl->profile_names` | `acl.query` | 1/0; array reference | |
| `acl->set_rule`, `remove_rule`, `set_address_profile` (W) | `acl.write` (E) | 1 | |
| `config->get($key)` | implicit for own keys; `config.read` for `config_reads` | typed value (CF-2) | an undeclared key dies `not_declared`; a `password` key returns undef |
| `config->set(%kv)` (W) | `config.write` | 1 | own keys only; takes core's conf lock, runs each key's `validate`, writes `lazysite.conf` atomically, writes one audit row `config-set` with the acting user, fires `content.changed` with `op => "config"`; a refused value dies `invalid_argument` |
| `config->update($key, $code)` (W) | `config.write` | the new value | as `set`, with `$code->($old)` returning the new value under the lock (for appends) |
| `config->set_core(%kv)` (W) | `config.write_core` (E) | 1 | the config page |

### 8.4 Storage, content, cache, render, legacy files

`$rel` is a relative path whose segments match `[A-Za-z0-9_.-]+`, with no
leading dot and no `..`; any other dies `invalid_argument`. In a `work` area
(ST-9) `$rel` follows the content service's path rules instead, so every
content name round-trips. An undeclared area name dies `not_declared`.

| Method | Capability | Returns | Failure / notes |
|---|---|---|---|
| `storage($area)->exists($rel)` | `storage.own` | 1 or 0 | |
| `->read_text($rel)`, `->read_bytes($rel)` | `storage.own` | characters (UTF-8 decoded) or octets; undef if absent | present but unreadable dies `store_unreadable`; in a `rebuildable` area it returns undef with a WARN |
| `->read_json($rel)` | `storage.own` | decoded value; undef if absent | invalid JSON dies `store_unreadable` (rebuildable: undef) |
| `->write_text`, `->write_bytes`, `->write_json($rel, $data)` (W) | `storage.own` | 1 | atomic (temp file and rename); an empty text or byte string is refused (use `remove`); `{}` and `[]` are fine; JSON written canonical UTF-8; failure dies `store_unwritable` |
| `->append_jsonl($rel, $record)` (W) | `storage.own` | 1 | under `flock` |
| `->read_jsonl($rel, offset => 0, limit => 100, reverse => 0)` | `storage.own` | array reference of decoded records; `[]` if absent | `limit` at most 1,000; `reverse` counts from the end; a malformed line dies `store_unreadable` naming the line (rebuildable: skipped with a WARN) |
| `->count_jsonl($rel)` | `storage.own` | number of records | memoised on the file's identity |
| `->list($dir)` | `storage.own` | sorted array reference of names, dot files left out; `[]` for an absent directory | |
| `->remove($rel)` (W) | `storage.own` | 1 if removed, 0 if absent | idempotent |
| `->lock($label, $code, timeout_ms => 2000)` | `storage.own` | what `$code` returns (scalar) | waits up to `timeout_ms` (at most 10000) then dies `lock_timeout`; nesting the same label in one process dies `conflict`; lock files live in `lazysite/locks/<id>/`, never in the area |
| `->cached($rel, $parse)` | `storage.own` | the parsed value, shared across calls: treat it as read-only | one `stat` per call (this is the memoised stat of the hot and warm rules); `$parse->($text)` gets characters (`''` for an empty file) and runs only when the file's identity (device, inode, mtime, size) changed; absent file: undef, `$parse` not called; `$parse` dying makes the call die `store_unreadable`; a file over 1 MiB or a module total over 8 MiB per process is parsed each call and counted as a breach (11.3) |
| `->sqlite` | `storage.sqlite` | DBI handle on `<area>/<name>.sqlite` | read-only handle in a read-only context; core sets a progress handler that applies the call's deadline every 1,000 SQLite steps and a busy timeout of the remaining time (11.3 RE-6) |
| `content->read($path)`, `exists`, `stat` (`{ size, mtime }`), `list($dir)` (`{ entries => [{ name, type }], hidden => $n }`) | `content.read` | `read`: octets; undef or an empty list when absent | paths start with `/` (`list('/')` is the root); under the caller's ACL (in an action, the caller's) and the deny-list; `hidden` counts entries the ACL or deny-list left out, so a module that needs the whole tree can refuse |
| `content->write($path, $octets, if_mtime => $m)`, `move`, `copy`, `delete` (W) | `content.write` (E) | `{ mtime }` | the one save path (`CORE.md` 5.10: private-store relocation included); characters are written UTF-8 encoded; binary files allowed; mismatched `if_mtime` dies `conflict`; fires `content.changed` |
| `cache->invalidate(@paths)`, `invalidate_all` (W) | `cache.invalidate` | 1 | |
| `render->template($file, \%vars)` | `render.template` | HTML from the module's `templates/` | Template Toolkit with `EVAL_PERL => 0`, `USE` only from an allowlist |
| `render->markdown($text)` | `render.template` | sanitised HTML | |
| `legacy->read_text($file)`, `read_json`, `exists`, `remove` | migrations only | as storage | only files in `legacy_names.files` (12.4) |

### 8.5 Rate, gates, clock and deadline

| Method | Capability | Returns | Failure / notes |
|---|---|---|---|
| `rate->hit($bucket, $key, limit => $n)` (B) | `rate.limit` | `($ok, $retry_after_s, $count)` | every call counts, refused ones included; `limit` (optional) is clamped to the bucket's limit, for a per-form or per-key limit below it; `$key` undef dies `invalid_argument` (use `'-'`, 8.2 `address`) |
| `rate->peek($bucket, $key)` | `rate.limit` | `($count, $window_left_s)` | no write. To spend an allowance only on success (today's forms rule, SM952), `peek` before the work and `hit` after it succeeded |
| `rate->reset($bucket, $key)` (B) | `rate.limit` | 1 | |
| `gates->set($flag, 1/0)` (W), `gates->is_set($flag)` | `gate.state` (E) | 1; 1/0 | flags declared in `gates.flags`; core rewrites the decision file by its writer protocol (`CORE.md` 5.15), so `set` is refused in a read-only context |
| `gates->deny_address($addr, reason => , ttl_s => )` (B), `allow_address($addr)` (B) | `gate.state` (E), `gates.address_deny` | 1 | core's address deny-set (`CORE.md` 5.16): one address (IPv6 at its /64), `ttl_s` at most 30 days; refused for loopback, link-local, multicast, trusted proxies, the request's proxy hop, private ranges while `trusted_proxies` is empty, the `never_deny` profile and recent operator addresses, and over the module's quota; every add and remove is audited; checked in phase 3 of every request, cache hits included |
| `visitor_token->field($form_id)` | implicit for `render.block` holders | the hidden input carrying this hour's token, baked into the page | `$form_id` is the module id or `<ns>-<rest>`, enforced by core; checked by routes with `csrf: "visitor_token"` (7.1 RT-3, `CORE.md` 5.16) |
| `random_bytes($n)` | implicit | `$n` octets from core's random source (`/dev/urandom`) | `$n` from 1 to 64 |
| `gates->denied($addr)`, `gates->denied_list(limit => )` | `gate.state` (E) | `{ since, by, reason, expires }` or undef; array reference | |
| `now`, `now_hires` | implicit | epoch seconds (integer; float) | the kit sets it (14.1); pure packages take the time as an argument |
| `deadline_ms` | implicit | milliseconds left before the call's hard deadline (11.3) | |
| `check_deadline` | implicit | 1 | dies `deadline` when none is left; long loops and library poll loops call it between steps |

Rate buckets are declared in `rate_buckets` (limit, window, `max_keys`); `limit_key` and `window_key` name own integer config keys that set them at run time, clamped to the declared values, so an operator setting changes the bucket without a manifest change (a window change restarts the bucket). Each
is a core-owned file `lazysite/rate/<id>/<bucket>` of `max_keys` fixed-size
slots, addressed by a keyed hash of the key and updated under `flock` with one
small positioned read and write on a handle each process keeps open; the count
is the sliding-window estimate from the current and previous window. Memory and
disk are bounded by `max_keys`; when two keys share a slot the older entry is
replaced, so a count can be low, never high. Shared by every process of the
site. Cost: tens of microseconds per `hit` (estimate; phase 0 measured 20.71
us mean and 40.73 us p95 with the handle kept open, and 30.19 and 64.64 us
with a fresh handle, on stand-in code; contention and the real bucket need
phase 1 code, `phase0/MEASUREMENTS.md` item 8).

The address deny-set is one core-owned file per denied address (at most
100,000, proposed), each with the module, reason and expiry; lookup is one
`stat` (`CORE.md` 5.16); core refuses a listed address with 403 before any
other phase.

### 8.6 Secrets, egress, programs, jobs and logs of others

| Method | Capability | Returns | Failure / notes |
|---|---|---|---|
| `secrets->get($name)`, `has($name)` | `secrets.own` | string or undef; 1/0 | names declared in `secrets`; an undeclared name dies `not_declared`; never logged |
| `secrets->put($name, $value)`, `clear($name)` (W) | `secrets.own` | 1 | |
| `crypto->sign($key, $data, bytes => 32)` | `crypto.own` | lower-case hex of the first `bytes` (8 to 32) bytes of HMAC-SHA256 under the module's key `$key` | `$key` declared in `crypto_keys`; `$data` octets or characters (UTF-8 encoded); core holds the key (`CORE.md` 5.16) |
| `crypto->verify($key, $data, $hex)` | `crypto.own` | 1 or 0 | constant-time comparison of `$hex` (at least 16 hex digits) against the current and the previous key |
| `http->get($url, %o)`, `http->post($url, body => , headers => {}, %o)` (or `json =>` or `form =>` in place of `body`) | `egress.fixed`, `egress.operator`, `egress.content` | `{ status, headers => { lower-case name => value }, body }` for any HTTP status; request headers a module may set: `Authorization`, `Accept`, `Content-Type`, `User-Agent` and `X-` headers; core sets `Host`, `Content-Length` and the rest | options `timeout_ms` (at most the manifest's), `max_bytes` (default 1 MiB, at most 16 MiB); dies `egress_refused` (host or port not allowed, SSRF guard, per-request call cap or egress wall cap reached), `egress_timeout`, `egress_failed` (DNS, connect, TLS), `egress_busy` (per-module concurrency cap). Core performs the request (9.3) |
| `net->resolve($name, type => 'A'/'AAAA'/'SRV'/'MX')` | any `egress.*` or `net.socket` | array reference (SRV: `{ target, port, priority, weight }`) | through core's resolver within the call's deadline; `egress_timeout`, `egress_failed` |
| `net->check(host => , port => )` | `net.socket` (E) | 1 | dies `egress_refused` for a host or port outside the policy; a `direct` module calls it before handing a host to an `io_deps` library |
| `net->connect(host => , port => , tls => 0/1, timeout_ms => )` | `net.socket` (E) | a connected IO handle | `direct` only: the worker connects after the checks |
| `exec->run($bin, \@args, stdin => , timeout_s => , secret => $name)` | `process.exec` (E) | `{ exit, stdout, stderr }` (octets) | only `deps.bins`, through the binary's exec profile, in the call child, cwd the `work` area; `secret` reaches the program through the profile's credential channel; dies `exec_refused`, `exec_failed`, `exec_timeout`; a non-zero exit is a result (9.5) |
| `mail->send(to => , subject => , text => , html => , reply_to => )` | `mail.send` | `{ ok, id }` | through the active `mail.transport`; queued, not sent inline |
| `notify->notice(type => , subject => , text => , url => , severity => )` (B) | `notify.send` | `{ ok, id }` | queued in the notify outbox |
| `jobs->enqueue($job, \%args)` (B) | `jobs.enqueue` | job id | own jobs only; bounded core queue |
| `accesslog->scan(has => , fields => [...], since => , each => sub)` | `accesslog.read` | `{ files, records }` | |
| `auditlog->query(since => , action => , user => , limit => )` | `audit.read` (E) | array reference of records | |

### 8.7 Logging, audit, results, text

| Method | Capability | Returns | Notes |
|---|---|---|---|
| `log->debug`, `info`, `warn`, `error($msg, %fields)` (B) | implicit | 1 | core strips control characters (CR and LF included), cuts each field at 512 bytes, redacts registered secret values; canary-checked (C-13) |
| `log->field($name => $v)` (B) | implicit | 1 | declared `log_fields` only; others die `not_declared` |
| `timing->phase($name)` | implicit | 1 | declared `timing_phases` |
| `audit->record(action => , target => , status => ok/failed/refused, detail => , origin => )` (B) | `audit.write` | 1 | `action` is `<ns>-<rest>` or in `legacy_names.audit_actions`; core stamps the user (the caller, or `system` outside a door call), the address (or empty), the origin (the door for action calls; otherwise `system` or a value from `legacy_names.audit_origins`) and `mod=<id>` in the detail; core strips the pipe character, CR and LF as `Audit.pm:153` does today. Core writes its own rows for mutating actions (AC-3) |
| `ok(%data)` | implicit | a success result | CORE 5.12 |
| `refuse($kind, $message, %extra)` | implicit | a refusal | `$kind` a core kind or a declared module kind |
| `decline` | implicit | the decline marker | decide points and `validate` |
| `t($key, %args)` | implicit | text | a missing key returns the key and WARNs (C-18) |

### 8.8 Other modules and elevated services

| Method | Capability | Notes |
|---|---|---|
| `$ctx->module->id`, `->version` | implicit | |
| `$ctx->service($id)` | `service.call` | a proxy allowing the methods named in this module's `uses_services` for that id (D-3, R-26); each runs in the provider's own context and tier, limited to the method's `effects`; `args_schema` and the return are always checked; undef while an optional dependency is off; a tripped or failed provider dies `service_unavailable` |
| `$ctx->dispatch_point($point, \%args, key => )` | owner of a module-defined point | returns an array reference of the handlers' results (6.4) |
| `users->get`, `list`, `groups` | `users.read` (E) | |
| `users->create`, `update`, `delete`, `set_groups`, `set_grants` (W) | `users.write` (E) | |
| `sessions->list`, `revoke` (W) | `sessions.manage` (E) | |
| `auth->sign_in`, `sign_out`, `claim`, `forgot`, `exchange_token`, `rotate_token`, `passkey_*`, `totp_*` (W) | `auth.flows` (E) | core verifies and mints; the module draws the pages |
| `provider_session->start(%claims)` (W) | `identity.provide` (E) | after an `identity.provider` says `on`; core signs |
| `actions->dispatch($name, \%params)` | `actions.dispatch` (E) | as the request's verified caller, on the route's `door_channel` (RT-7) |
| `modules->list`, `enable`, `disable`, `configure`, `run_action` (W) | `modules.manage` (E) | |
| `fs($root)->...` (storage methods plus `walk`) (W) | `fs.backup`, `fs.docroot`, `fs.domains` (E) | roots per capability: `fs.backup` reads the site tree and writes `lazysite/backups/`; `fs.docroot` reads and writes the content roots for bulk operations (zip, migrate-to-local); `fs.domains` creates and removes content roots under the site's sites directory. Every root refuses `lazysite.conf`, `lazysite/auth/`, the secrets store, `lazysite/modules.*`, `lazysite/logs/`, `lazysite/rate/` and `lazysite/locks/`. A full-system backup gets `lazysite.conf` and `lazysite/auth/` through `fs('backup')->core_bundle($dest_rel)`, which core writes into the backup directory itself; the module never reads them (F-MAJ-7) |

## 9. Module capabilities

### 9.1 The list

"Elevated" means a policy-file entry is needed (9.2). "Isolated tier" means a
module holding it runs in a module worker (10.3). Which methods write is marked
per method in section 8 (W), not per capability: write work is refused in
read-only contexts whatever the capability (10.4).

| Capability | Elevated | Isolated tier | Unlocks |
|---|---|---|---|
| `request.body` | no | no | request body readers on routes |
| `cookies.own` | no | no | read and set `lzs_<ns_>_*` cookies |
| `identity.read` | no | no | `$ctx->identity` |
| `identity.provide` | yes | no | contribute to `identity.provider`; `$ctx->provider_session` |
| `auth.flows` | yes | no | `$ctx->auth`; the full query string |
| `users.read` | yes | no | `$ctx->users` read |
| `users.write` | yes | no | `$ctx->users` write |
| `sessions.manage` | yes | no | `$ctx->sessions` |
| `acl.query` | no | no | `$ctx->acl` questions |
| `acl.write` | yes | no | `$ctx->acl` changes |
| `config.read` | no | no | keys in `config_reads` |
| `config.write` | no | no | own keys |
| `config.write_core` | yes | no | core keys |
| `storage.own` | no | no | `$ctx->storage` on declared areas; `storage.area` |
| `storage.sqlite` | no | no | SQLite in own area |
| `content.read` | no | no | `$ctx->content` reads |
| `content.write` | yes | no | `$ctx->content` writes |
| `cache.invalidate` | no | no | `$ctx->cache` |
| `render.template` | no | no | `$ctx->render` |
| `secrets.own` | no | no | `$ctx->secrets` on declared names (outside-service secrets) |
| `crypto.own` | no | no | `$ctx->crypto` with keys core holds for the module (`crypto_keys`) |
| `egress.fixed` | no | no | `$ctx->http` to `egress.fixed_hosts` |
| `egress.operator` | no | no | `$ctx->http` (or a networked program, 9.5) to hosts read from `egress.operator_hosts_from` keys |
| `egress.content` | yes | no | `$ctx->http` to content-chosen URLs, SSRF-guarded |
| `net.socket` | yes | yes | `$ctx->net` |
| `mail.send` | no | no | `$ctx->mail` |
| `notify.send` | no | no | `$ctx->notify` |
| `process.exec` | yes | yes | `$ctx->exec` |
| `jobs.enqueue` | no | no | `$ctx->jobs` |
| `accesslog.read` | no | no | `$ctx->accesslog` |
| `audit.read` | yes | no | `$ctx->auditlog` |
| `audit.write` | no | no | `$ctx->audit` |
| `actions.dispatch` | yes | no | `$ctx->actions` |
| `modules.manage` | yes | no | `$ctx->modules` |
| `fs.backup` | yes | no | `$ctx->fs('backup')` |
| `fs.docroot` | yes | no | `$ctx->fs('docroot')` |
| `fs.domains` | yes | no | `$ctx->fs('domains')` |
| `rate.limit` | no | no | `$ctx->rate` |
| `gate.state` | yes | no | `$ctx->gates` |
| `service.call` | no | no | `$ctx->service` |
| `response.offsite_redirect` | yes | no | `redirect` to another host |
| `daemon.service` | no | no | contribute to `daemon.service` |
| `hook.gate` | yes | no | contribute to `request.gate` |
| `hook.fallback` | no | no | contribute to `request.unmatched` |
| `hook.done` | no | no | contribute to `request.done` |
| `hook.page_gate` | yes | no | contribute to `page.gate` |
| `hook.page_output` | yes | no | contribute to `page.output` |
| `hook.content` | no | no | contribute to `content.changed` |
| `route.serve` | no | no | contribute to `request.route` |
| `action.serve` | no | no | contribute to `api.action` and `mcp.tool` |
| `render.source` | no | no | contribute to `page.source` |
| `render.block` | no | no | contribute to `markdown.block` |
| `render.var` | no | no | contribute to `template.var` |
| `render.markup` | yes | no | unsanitised markup: components, trusted blocks, markup template variables |
| `asset.serve` | no | no | contribute to `render.asset` (served at `/assets/<id>-<file>`) |
| `asset.inject` | yes | no | `assets[].inject_when` |
| `ui.page` | no | no | contribute to `manager.page` |
| `ui.system_page` | yes | no | contribute to `system.page` |
| `caps.define` | yes | no | contribute to `user.capability` |
| `jobs.run` | no | no | contribute to `scheduler.job` |
| `ops.check` | no | no | contribute to `ops.check` |
| `cli.verb` | no | no | contribute to `cli.verb` |
| `cli.operator` | yes | no | a `runs_as: "operator"` verb |
| `point.extend` | no | no | contribute to a module-defined point (with the definition's `required_capability`) |

### 9.2 Checks

- CAP-1 MUST: at registry build **and at every registry load**, the granted set
  is `capabilities` intersected with the policy: a non-elevated capability is
  granted when declared; an elevated one only when the policy file lists it
  for this module id with a version range or digest that matches the module.
  The request path recomputes the elevated part and the tier from the policy
  file (stat'ed with the registry), so a written registry file cannot grant
  anything. A declared capability not granted refuses enable with
  `policy_refused`.
- CAP-2 MUST: every context service checks the granted set at the call
  (C-16 removes each capability in turn and asserts the call dies).
- CAP-3 MUST: the lint maps each `$ctx` service use in the code to its
  capability and each contribution to its point's capability; an undeclared
  one fails C-06; one declared and never used is a warning. The kit also
  traces `$ctx` calls during the generated tests (14.3 GT-6), which catches
  uses the static map misses.
- CAP-4: the Extensions page shows each module's capabilities and tier,
  elevated ones marked (reviewability, 04 §3 item 7).
- CAP-5 MUST: the policy file is the only place that allows `class: system`,
  `auto_install` (with its exact set), `legacy_key` (bound to one id),
  the `svc` allowlist of an isolated module (`CORE.md` 5.8.4), `fail_open`
  rulings (R-16) and the security slot (D-5). Each entry names its owner
  ruling. A manifest that claims one without an entry is quarantined.

### 9.3 Egress

- EG-1 MUST: every outbound HTTP request goes through `$ctx->http`, which core
  performs; every other outbound connection through `$ctx->net` or, for an
  `io_deps` library in a `direct` isolated module, through a socket the OS
  limits to the resolved policy addresses. The core applies
  `Lazysite::Egress::may_invoke` and `within_caps` with the mode of the caller,
  the SSRF guard to content-chosen URLs, the host rules and the `ports` list.
  [CHANGES: today Egress and Fetch are opt-in, 02 §7.1.]
- EG-2: the allowed hosts are `fixed_hosts`, the host or domain part of the
  values of `operator_hosts_from` keys (types `host`, `url`, `email`, `jid`),
  and the SRV targets core's resolver returns for `operator_srv`; allowed ports
  are `ports`.
- EG-3 MUST: egress waits have their own budget, outside the CPU ceilings:
  each call is bounded by `timeout_ms` on request paths and
  `background_timeout_ms` in jobs, services and background points; at most
  `max_calls_per_request` calls per request; a core cap on the sum of egress
  waits per request (proposed 10 s on routes and actions, 2 s on warm points);
  and a per-module cap on concurrent blocked calls per site (proposed 2), over
  which a call dies `egress_busy` at once. Core counts egress waits per module
  at run time (11.3).
- EG-4 MUST: in tests the kit replaces the transport with a recorder
  (`fake_http`, `fake_net`); a test that reaches the network fails (C-17).
- EG-5: a library that upgrades a connection to TLS on its own socket
  (STARTTLS in Net::SMTP, XMPP) cannot use a brokered socket; such a module
  uses `isolation.egress: direct` with `direct_reason:
  "library_upgrades_tls_on_own_socket"` and its OS address allowlist.

### 9.4 Dependencies that do their own I/O

A library that opens its own sockets or files (Net::XMPP, the OOM client, DBI
over a network) cannot be routed through `$ctx`. Such a module MUST list it in
`io_deps` with the capability that covers what it does and a reason; the lint
permits a static `use` or `require` of it only then. Any `io_deps` entry puts
the module in the isolated tier (10.3), where the OS, not the library, decides
what the process can reach.

### 9.5 Programs

`process.exec` runs only `deps.bins`, each through a core exec profile in
`/usr/share/lazysite/policy/exec-profiles.json` (root-owned, changed only by a
reviewed core release). The program runs in the call child of the module's
worker (isolated tier only, R-24), under the worker's uid, view, network and
limits, with the module's `work` area (ST-9) as its working directory. Core
never runs a module's program as the site user. A binary without a profile is
refused (R-24).

Profile fields, per binary: `path` (absolute); `subcommands` (allowed first
arguments, for programs that have them); `allow` (per subcommand, the options
allowed, exact or `--name=` with a value pattern, and the count and pattern
of operands); `refuse` (options refused anywhere); `always` (arguments core
inserts); `env` (the whole environment, never inherited); `network` (`none`,
or `egress`: the module's declared egress hosts, under the worker's OS
allowlist); `credential` (how a secret reaches the program, or absent);
`timeout_s_max`.

The `git` profile, summarised (the file is normative): subcommands `init`,
`config` (`--local` only, on an allowlist of keys that excludes
`core.sshCommand`, `core.hooksPath`, `core.fsmonitor` and `credential.*`),
`add`, `commit`, `status`, `log`, `diff`, `ls-files`, `fetch`, `push`,
`merge` (`-X ours|theirs`, `--allow-unrelated-histories`, `--no-edit`),
`reset`, `rev-parse`, `tag`, `remote`, `checkout`, `show`, `cat-file`,
`bundle`; `-z`, `--no-renames`, `--author=` and `--format=` with patterns;
remote URLs `https://` only; refused anywhere: `-c`, `--config-env`,
`--upload-pack`, `--receive-pack`, `--exec`, `--git-dir`, `--work-tree`;
`env`: `HOME=/work`, `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`,
`GIT_TERMINAL_PROMPT=0`, `GIT_ASKPASS=/usr/share/lazysite/libexec/askpass-fd`
and, through `GIT_CONFIG_COUNT`, `core.hooksPath=/dev/null`,
`core.fsmonitor=false`, `protocol.allow=never`, `protocol.https.allow=always`;
`network: egress`; `credential: { fd: 3, username_key: <own config key> }`.
The `pandoc` profile: no subcommands, `--sandbox` always, `--filter`,
`--lua-filter` and `--extract-media` refused, `network: none`.

Credential channel. `secret => $name` names one of the module's declared
secrets. The exec service fetches it from core and writes it into a pipe that
is the program's descriptor 3, then closes its end; the profile's helper
(`askpass-fd`, shipped by core) answers the program's password prompt from
descriptor 3 and its user-name prompt from the profile's `username_key`. The
value is never on a command line, in an environment or in a file, and lives as
long as the program. The exec service refuses an argument or `stdin` that
contains a declared secret's value (C-13's canary covers program arguments).
SSH keys are not offered in core API 1.0: networked programs use `https` with
a token (D41).

Network and DNS. A module whose program reaches the network declares
`isolation.egress: "direct"` with `direct_reason: "program_opens_own_socket"`,
and `isolation.dns: "direct"` when the program resolves names itself (git
does); the hosts come from its `egress` block (R-17, R-22), and the OS
allowlist limits addresses, not ports (T-2 residual).

Waiting and budgets. Time waiting on a program is an exec wait, outside the CPU
ceilings like an egress wait (RE-7), bounded by `timeout_s` (at most the
profile's `timeout_s_max` and the call's deadline). A profile violation dies
`exec_refused`, a timeout `exec_timeout` (the program's process group is
killed), a program that cannot start `exec_failed`; a non-zero exit is a
result. Tests use the kit's `fake_exec` (14.1). `WORKED-EXAMPLE.md` section 14
shows the declaration for a program module.

## 10. Security requirements

### 10.1 Trust model

Owner rulings D3 and D21. What the checks give, stated plainly:

- **In-process modules** run as Perl in the same process as core and as the
  site user. The lint, the opaque context, the capability checks, the runtime
  tripwire (17.2) and the conformance kit **catch mistakes** by an honest
  author, human or agent, and make a module's reach reviewable. They **do not
  stop a hostile or prompt-injected author**: Perl in that process can do
  anything the site user can, and a determined author can defeat any static or
  in-process check. The control against that author is review (10.5) and
  keeping such modules away from what core cannot bound: an in-process module
  holds no socket, no program and no `io_deps`; its HTTP calls are made by
  core.
- **What in-process placement gives up** for modules holding `egress.*` or
  `secrets.own` (owner decision D37; draft 3 isolated eight such modules): a
  defect reached by remote content in such a module, or in a library it loads,
  runs as the site user, where it can read the session secret and every
  module's secrets. Draft 4 accepts that because their remote input is fetched
  and decoded by core's HTTP client and allowlisted libraries (F-23), not by
  parsers of their own; because the in-process tier is trusted, reviewed code
  by D3 whatever it holds; and because isolating them cost a render-path
  crossing (`include`, `oembed`), half the workers and the waiver mechanism.
  A module that needs its own parser or protocol library declares it as an
  `io_deps` entry and is isolated.
- **Isolated modules** (sockets, programs, `io_deps`) run in a module worker
  whose OS identity (a uid per module and site), filesystem view (no site
  tree), process view, system calls, network and resources are limited by the
  kernel in what they reach directly. What they reach through core is bounded
  by their grants, which core re-checks per call, and for elevated service
  methods by the call kinds of their `svc` allowlist (`CORE.md` 5.8.4): an
  isolated elevated module can do anything its elevated grants allow in those
  call kinds. What remains beyond that is kernel or IPC defects.
- **Hosts without isolation** refuse isolated modules (T-5). On a host without
  root the policy file is site-owned, so the in-process checks are review
  only there; `lazysite check` says "security enforcement: review only".
- A module from an unreviewed source MUST NOT be installed (ADR 0009:
  out-of-tree installation waits for signing, D11; ruling 210: a shared engine
  refuses site-supplied extensions). [EXISTS as a statement, `Hooks.pm:31-34`.]

The residual risk after every check: **a reviewed in-process module can do
anything the site user can; an isolated module can do anything its granted
services, `svc` allowlist and OS view allow.**

### 10.2 Requirements

| Id | Requirement | Enforced by |
|---|---|---|
| S-1 | All I/O, config, secrets, egress, storage and identity go through `$ctx` | lint F-01 to F-23 (17.1); tripwire (17.2); C-06; C-16; for isolated modules, the OS (10.3) |
| S-2 | Every route declares access; non-public routes are refused by core before the handler | R-8, R-9; C-10 |
| S-3 | Every state-changing route and action is CSRF-checked or signature-verified by core | RT-3, R-19; C-11 |
| S-4 | Every action param and MCP argument is schema-validated by core before the handler | AC-2; C-12 |
| S-5 | Hostile input never produces a 500, an unescaped reflection, a header break or a path outside the module's area, at any point | C-12 (corpus per declared point: traversal, NUL, oversized body, CR/LF, markup, SQL metacharacters, invalid UTF-8, deep JSON, long strings) |
| S-6 | Secrets never appear in responses, logs, the audit trail or the access log | C-13 (canary secret); log redaction (8.7) |
| S-7 | Every mutating action leaves exactly one audit row with module id and origin; module-written rows are stamped by core and confined to the module's audit actions | AC-3; 8.7; C-14 |
| S-8 | HTML produced by modules is escaped or sanitised by core: template variables escaped unless `markup`; blocks and markup variables through core's allowlist sanitiser; `page.output` through the differential check; trusted markup only with `render.markup`. The sanitiser's allowlist (normative): elements `a abbr b blockquote br caption code dd del details dfn div dl dt em figcaption figure h2 h3 h4 h5 h6 hr i img ins kbd li ol p pre q s samp section small span strong sub summary sup table tbody td tfoot th thead time tr u ul` and the form elements `form fieldset legend label input select option optgroup textarea button output`; attributes `class id title lang dir role aria-* data-*` on every element, `href` (a), `src alt width height loading` (img), `colspan rowspan scope headers` (cells), `datetime` (time), `open` (details), and on form elements `action` (same-site path only) `method name value type placeholder required disabled readonly checked selected multiple min max step minlength maxlength pattern size rows cols for autocomplete tabindex`; `input type` one of `text email tel url number date time datetime-local month search password hidden checkbox radio file submit reset`; URL schemes http, https, mailto and relative; no `style` attribute, no event attribute, no `form*` override attributes (`formaction` and the rest); `class="lazysite-visually-hidden"` hides an element from sight but not from the DOM (for honeypots) | C-15 (core's marker check) |
| S-9 | A disabled, failed or quarantined module runs nothing | LC-1; C-08 |
| S-10 | Write work never runs in a pool page worker: read-only contexts there; non-safe routes run `warm_fork`, `relay` or in a module worker | R-10; CX-5; CORE 5.8; C-33 |
| S-11 | A module never sees raw credentials (Cookie, Authorization, passwords at rest) or core's token parameters | `$ctx->request` allowlist and query filter (8.2); only `auth.flows` handlers receive a login form's password, which they pass to core |
| S-12 | Offsite redirects only with `response.offsite_redirect`; an offsite destination never from the request; a same-site path from the request only after the module validates it (starts with one `/`, no `..`) and core's `redirect` re-checks it | elevated policy; `redirect` checks (8.2); module tests (`examples/remap/t/40-security.t`, `examples/contact-relay/t/30-security.t`) |
| S-13 | Every module ships `SECURITY.md` with its assets, threats, controls, the test that proves each, its tier and data held | C-20 |
| S-14 | Gates fail closed (D24): `request.gate` and `page.gate` faults refuse; `identity.provider` faults mean not signed in | catalogue on-error; R-16; C-26 |
| S-15 | Dependencies are declared with their Debian packages and enter the SBOM | `deps.perl`; the strict SBOM gate reads manifests (ADR 0009 "SBOM gate reads deps") |
| S-16 | Every point needs a capability; points that answer requests, rewrite output, define capabilities or replace engine pages need an elevated one | 6.3; R-5; CAP-1 |
| S-17 | Security modules cannot be pre-empted at gates | D-5 security slot |
| S-18 | Modules with sockets, programs or `io_deps` run isolated, or not at all (T-5) | 10.3; C-32 |
| S-19 | The manifest's security flags are checked against observed behaviour where a machine can observe it | AC-6, 14.3 GT-6; C-33 |
| S-20 | Templates, assets and manager pages are scanned | 17.3; C-07 |
| S-21 | A public route that accepts a non-safe method is protected by core's visitor token or a verified signature, checked before the handler | R-25; RT-3; C-11 |
| S-22 | Modules never hold core's keys or their own `crypto_keys` material; signing and verification are core services | 8.6 `crypto`; `CORE.md` 5.16; kit trace (GT-6) |
| S-23 | What an isolated worker returns is re-validated by core; what it writes is written by core | T-8; `CORE.md` 5.8.4; C-32, C-33 |

### 10.3 Tiers and isolation

- T-1: core computes a module's tier at every registry build and load: a module
  that holds `net.socket` or `process.exec` (the capabilities marked "Isolated
  tier" in 9.1) or has any `io_deps` entry is **isolated**; any other module
  is **in-process** (owner decision D37; 10.1 says what that gives up).
- T-2 MUST: every handler, route, action, job, service and service method of
  an isolated module runs in a call child of its module worker (`CORE.md`
  5.8): a socket-activated systemd unit per module and site under **a uid of
  its own** (never the site user's, in no group of the site; D29, D38), with
  no new privileges, an empty capability set, a private PID namespace, a
  system-call filter, resource limits, a root holding only read-only system
  paths, the module's code and its `work` area, and the network its
  `isolation.egress` allows: `none`, `brokered` (no network; core performs its
  HTTP calls) or `direct` (limited by the OS to the addresses resolved from
  the declared hosts; ports are not limited, and with `isolation.dns: direct`
  DNS is a channel to any name: both stated residuals).
- T-3 MUST: an isolated module contributes to no `hot` point.
- T-4: withdrawn in draft 4 (D37). It allowed a policy-file in-process
  exception, used only by `render`, which holds only core-performed egress
  and is in-process by T-1.
- T-5 MUST: where isolation is not available on the host (`CORE.md` 5.8.3),
  an isolated module is refused at enable with `isolation_unavailable`. There
  are no waivers (D30 withdrawn by D37): what a waiver could admit is now
  in-process by rule.
- T-6: a call carries only the request view of 8.2, an identity view for the
  handler's own logic, its own config values, `now` and the deadline. Core
  keeps every credential, the session secret, other modules' data, keys and
  the registry; authority for each service call comes from the context core
  holds for that connection, never from the frame (`CORE.md` 5.8.4).
- T-7: core enforces each call's deadline by ending that call's child; other
  calls of the module continue (`CORE.md` 5.8.4).
- T-8: everything a worker returns is re-validated by core as untrusted input:
  responses against 8.2, return values against the point's type and schema,
  markup through the sanitiser (`CORE.md` 5.8.4).

### 10.4 Read-only contexts in the page worker

The pool's page worker serves anonymous and signed-in pages; it is the place a
carried-over value leaks across visitors (SM973, 03 §6.3). Core therefore
builds a read-only context (CX-5) for every handler that runs there:
`request.gate`, `identity.provider`, `page.gate`, `page.source`,
`markdown.block`, `template.var`, `render.asset` attrs, `page.output`,
`request.unmatched`, `request.done` and inline routes. Durable writes are
refused there; the core-owned bounded primitives (rate counters, the
address deny-set, logs, audit rows, job enqueue (at most 1,000 pending jobs
per module, proposed), notices (at most 1,000 queued per module, proposed))
are allowed, because their size and format are core's. Of each queue, 100
places are held for calls that are not anonymous requests and, for notices,
for `severity` warn and error, so a public form cannot crowd out an alert
(V3-m10). Gate flags
are not: `gates->set` is a write (8.5). Write work reaches a fresh process: a `warm_fork` child, a `relay`, or
a module worker. This keeps the property 03 §6.3 calls the engine's strongest:
"how many processes and parsers stand between a visitor and write access".
[CHANGES: draft 1 classified write work per capability; it is now per method.]

### 10.5 Review and provenance

- PV-1 MUST: `files_sha256` is the SHA-256 over: the canonical JSON of the
  manifest without `files_sha256` (keys sorted, no spaces), then for every
  other file of the module, in byte order of its relative path, the line
  `<sha256 of the file> <relative path>\n`, hashed as one stream (no newline
  after the JSON); the reference implementation is `../tmp/tree-digest.pl` and
  the two examples' digests are test vectors. `t/` is included in the source
  tree's digest and left out of the installed tree's (the release manifest
  records both). `lazysite module digest` writes it; validate, C-01 and the
  loader check it. Because the digest sits inside the tree it vouches for, the
  loader also requires the tree's digest to be listed in the root-owned
  release manifest (`CORE.md` 5.8.5) and refuses any module directory that is
  not (`digest_mismatch`, state `quarantined`; `--dev` on the development
  server only) (owner decision D35).
- PV-2 MUST: the policy file binds each entry to a version range or a digest,
  so a later version that adds code does not inherit elevated capabilities
  without a new ruling; an entry for an isolated or elevated module binds to a
  digest (D35).
- PV-3 MUST: a module change is approved by a second party that is not the
  authoring agent, from a checklist that tooling generates
  (`lazysite module review <id> --since <ref>`): the manifest diff with new
  capabilities, new elevated entries, tier changes and new egress hosts marked;
  new `io_deps` and exec profiles; lint warnings; the conformance and bench
  deltas from core's gate (14.3); the `SECURITY.md` diff. Who approves is owner
  decision D22; elevated, tier, `system` and `auto_install` changes need the
  owner's ruling in the policy file.
- PV-4: release signing of the tree digest with a key outside the site, and
  any out-of-tree module, wait for D11.

## 11. Performance requirements and budgets

### 11.1 Who sets the numbers

- PB-1: every ceiling is core policy: the schema caps `compile_cpu_ms` (30),
  `rss_kb` (4096), `cgi_modules_hot` (0), `execs_per_request` (0), each point's
  `cpu_p95_us`, and the egress fields; an author declares a value at or below
  the cap, and core's CI measures against both.
- PB-2: baselines are measured and held by core's CI, never committed by the
  author (14.3 GT-4).

### 11.2 Requirements

| Id | Requirement | Enforced by |
|---|---|---|
| P-1 | An anonymous cache hit makes zero module calls and loads no module code: the hot path reads only core data (decision file with gate flags and page-gate keys, address deny-set); its CPU p95 with every mechanism enabled is at most 1.2 times today's pooled hit, taken against the engine after SM1622, with an absolute figure added in phase 2 from the first hot-path measurement (proposed, `CORE.md` 5.15; the added work measured in phase 0 is 7.4 us p95, `phase0/MEASUREMENTS.md` item 13) | dispatcher counter; C-29; no point fires in phase 4 (CORE 5.2) |
| P-2 | A module adds 0 to `modules`, `execs` and `failed_stats` on `page/pool` and `page/cgi` hits | bench counters (exact, SM1496 margins); C-21 |
| P-3 | `cgi_modules_hot` is 0 in core API 1.x | schema; C-21 |
| P-4 | A module adds no program start to a page request (`execs_per_request` 0, measured as no increase over core's baseline, which today has `page/cgi` execs 1); a program runs only in a job, a service, a CLI verb, or a route or action in a worker, `warm_fork` or `relay` | schema; C-21 |
| P-5 | Each handler's CPU p95 (thread CPU clock) over at least 200 calls on core-generated fixtures, worst-case-state fixtures (C-35) and the module's own is within its `budget.hooks` value; the sum over all enabled handlers at a point is within the point's aggregate, or the registry build refuses | R-6; registry builder; C-22 |
| P-6 | Compile CPU of the module in a fresh process (with its `io_deps` loaded, for isolated modules) is within `compile_cpu_ms`; RSS delta of a worker after preload and after 500 requests within `rss_kb` (phase 0 measured wall time of a `require` in a fresh perl, including the engine modules each file loads: 49.16 ms mean and 94.33 ms p95 per file on 60 payload files, against the cap of 30; that is not the CPU of the module's own compile, so the cap is **unsettled** until C-23 measures it, from phase 2, `MIGRATION.md` section 2; memory at 500 requests was not measured; `phase0/MEASUREMENTS.md` items 11 and 16) | C-23 |
| P-7 | File-scope state is `none`, or `registered` (declared to core's per-request reset); no `our` or file-scope `my` holds request data | lint F-15; C-24 (two requests with different identities in one process; the second sees nothing of the first) |
| P-8 | Every hook carries `when` (R-18); the builder prints each warm and cold hook's estimated firing rate against the site's recent access log, and the review checklist flags a warm hook matching over 10% of requests (proposed) | R-18; review |
| P-9 | Output-producing handlers declare cacheability: `blocks[].bakes`, `per_viewer`; a per-viewer output is never written to the shared cache; a page with a page-gate key, or a degraded render (a handler faulted, timed out or was refused), is never written to it | C-25; C-31 |
| P-10 | No egress on `hot` and `post` points; on `warm` points only where the catalogue allows it, within the egress budget | lint F-17; EG-3; catalogue |
| P-11 | Slow patterns are refused on hot and warm handlers: a pattern compiled per call from variable text, a read of a whole store without `cached`, a loop over the content tree | lint F-18 (best effort, 17.1) |
| P-12 | A module that is not preloaded is compiled on its first dispatch only | dispatcher; C-29 |
| P-13 | Core's own dispatch cost (context construction, `when` evaluation, the `storage_nonempty` stat, clock reads and counters, the breaker slot read), its per-page work for modules (the `page.output` differential check, the sanitiser) and the isolation crossing (a wall-time ceiling per call, 13 ms p95 per crossing on lab hardware with the pre-forked form used, ruled by the owner on 23 December 2026 and measured at 7.86 to 11.05 ms p95 pre-forked on the 4 vCPU bench VM, idle, in two runs, and 10.67 to 23.26 ms on the 2 vCPU VM; no run under an applied load was made, and the design goes ahead unchanged; `phase0/SPIKE-ISOLATION.md` section 2; judged per window; at most 4 crossings per page on render points, `CORE.md` 5.8.4) are core budgets gated on core changes, not charged to modules' CPU budgets. Phase 0 measured the crossing and core's dispatch floor (`phase0/MEASUREMENTS.md` item 7), and gave no number for core's per-page work: its lower bound is the `page.output` differential stand-in (regex only, no sanitiser) at 1.08, 1.79 and 8.45 ms p95 at 5, 20 and 100 KB (about 80 us per KB there, item 10), and **the per-page figure is a per-KB figure set after the real check exists (phase 5; owner, 23 December 2026, N5)** | bench; `Server-Timing`; MIGRATION phase 0 |
| P-14 | Runtime: every handler call is measured in production; budget breaches are reported on window percentiles; faulting modules are degraded by core's breakers, security points never (11.3) | 11.3; C-34 |

### 11.3 Runtime enforcement

Owner decision D31 (amending D25). Values marked proposed are calibrated in
phase 0.

- RE-1 Measure. Core times every module handler call in production: wall time
  with `Time::HiRes::clock_gettime(CLOCK_MONOTONIC)` and own CPU
  time with `clock_gettime(CLOCK_THREAD_CPUTIME_ID)`, both on every call of the
  `warm`, `cold` and `background` classes and, for the `hot` and `post`
  classes, both on the same one call in 16 (a per-process counter, not random;
  owner, 23 December 2026, `../PHASE-0-REPORT.md` section 3.4 N6; draft 4 read
  the wall clock on every call); egress waits
  separately. `times` is not used: its resolution is 10 ms (`CLK_TCK` 100 on
  the study host), coarser than every per-call ceiling. Cost on the study host:
  0.13 us per monotonic read and 2.1 us per thread-CPU read, Perl loop included
  (`tmp/v3-clock.pl`). Measured on the bench VM in phase 0 (stand-in wrappers,
  one run, with the wall clock read on every call; `phase0/MEASUREMENTS.md` item
  6): 0.98 us per monotonic read (7.5 times the study host's) and 0.80 us per
  thread-CPU read (0.38 times); a sampled hot call pays 2.36 us (4.7 percent of
  the 50 us `hot` ceiling), about 8 times the 0.3 us this draft stated, and a
  measured call 4.07 us (8.1 percent), which holds against the 4.5 us stated;
  the sampled figure for the form ruled here was not measured (P-13 carries
  it). For an isolated module, core measures
  wall time, the crossing and egress per call; the worker's `cpu_us` is
  advisory, and the unit's cgroup CPU read per window is the measure RE-2
  judges.
- RE-2 Judge on windows. Per module and point, core keeps per 60 s window the
  calls, faults, summed CPU and the maximum (no histogram; percentiles are the
  CI gate's, 11.4). A **budget breach** is a window with at least 50 CPU
  samples whose mean exceeds the declared `cpu_p95_us` times a factor
  (proposed 2), or a `cached` value over its cap; it is logged with module,
  point and figures, counted, and shown by `lazysite check` and the
  Extensions page. A budget breach never trips a breaker on its own; a
  module with budget breaches in 3 consecutive windows is reported FAIL by
  `lazysite check` and flagged in the review checklist.
- RE-3 Faults. A **fault** is a die that is not one of the classified
  outcomes below, a wrong return type, a return that fails the point's
  schema, an over-deadline call, a protocol fault from a worker, or a
  `capability_denied`. Not faults: a refusal (`$ctx->refuse`), `decline`, an
  `invalid_argument` die raised by a body reader or `config->set` for request
  input (answered 400 by core), an uncaught `egress_*` or `exec_timeout` die
  (counted as the module's egress or exec failures, shown separately), a call
  refused while a breaker is open, and a `busy` or `service_unavailable`
  answer from a worker (counted as load, V3-M7). A fault inside a provider's
  service method counts against
  the calling module's slot for that service (D-3).
- RE-4 Breakers, for points other than those in RE-5. Per module and point,
  core keeps a breaker in the shared slot file (`CORE.md` 5.17), so every
  process of the site, CGI included, counts the same faults:
  - closed: a window with at least 10 faults (proposed) and a fault share of
    at least 50% of the window's calls (proposed) opens the breaker;
  - open for a cooldown (proposed 60 s, doubling on each consecutive re-open,
    at most 300 s): optional points degrade (an event or `request.unmatched`
    handler is skipped; a filter passes its value through; a block or page
    variable renders its error marker; `page.output` serves the unfiltered
    page); routes and actions are refused 503 `kind: "module_tripped"`; jobs
    are skipped;
  - half-open after the cooldown: core chooses the probe, the first call
    after the cooldown from a caller that is not an anonymous request (a
    signed-in caller, a job, `content.changed`), or for a module with no such
    calls one call in ten; anonymous calls stay refused until the probe
    closes it. A success closes the breaker and resets the doubling, a fault
    re-opens it. A breaker open for more than 15 minutes in an hour raises an
    alert (V3-M7).
  Opening, closing and every manual reset (`lazysite module reset-breaker`)
  write an audit row (user `system` or the operator) and an alert record that
  `lazysite check` reports FAIL while the breaker is open. The effect is
  always one module's points; no breaker answers for the whole site.
- RE-5 Security and gate points never trip. For `request.gate`,
  `page.gate`, `identity.provider`, every handler of a module in the security
  slot (D-5), and every module whose policy entry says `breaker: "alert_only"`
  (initially `bad-url-blocker`): a faulting call fails closed **for that
  request only** (gate 503, not signed in, the blocker's event is lost for
  that request), is counted, and raises an alert record and an operator
  notice once per window; the handler is never skipped on later requests and
  no multi-minute refusal follows. An input that makes a gate fault can
  therefore deny only the requests that carry it.
- RE-6 Hard deadlines. In-process, core arms its deadline stack (one timer per
  process, the earliest deadline wins, `CORE.md` 5.17) around each call at the
  class's hard deadline (6.2) and treats expiry as a fault; a
  module cannot install signal handlers (F-07). Core defers the alarm's die
  while it is inside its own critical sections (a `cached` parse, a rate
  slot write under `flock`, an atomic write between temporary file and
  rename) and delivers it when the section ends (N-m5). Perl delivers signals
  between ops, so one long op is not interrupted: on the study host an alarm
  set for 2 ms ran its handler at 62 ms, after a single 60 MB string op
  (`tmp/v3-signal.pl`). Therefore: a regex match is bounded only by F-24 and
  Perl's super-linear cache in-process (accepted, D42), and by the call child's deadline kill
  in an isolated module; SQLite statements get `sqlite_progress_handler`
  (core sets it on every handle it opens, DBD::SQLite 1.76 on the study host)
  calling the deadline check every 1,000 virtual machine steps, plus a busy
  timeout of the call's remaining time; XS code without a hook (a blocking
  library call) is why the in-process tier holds no sockets, programs or
  `io_deps`, and core performs its HTTP calls with their own timeouts. `RLIMIT_CPU` on pool, warm-fork, relay and call-child processes
  is the backstop; for a pool worker its expiry is a crash of that worker,
  logged as a fault of the module whose call was running.
- RE-7: egress waits are counted against the egress budget (EG-3), never
  against the CPU ceilings, and never hidden: the counters show them per
  module.

### 11.4 Gating method

Core's CI (14.3) runs, per module: the bench counters (`modules`, `execs`,
`failed_stats`, `cpu_ms`) from the existing bench-surfaces tooling
(`tools/bench-surfaces.sh`, `dist/config/bench-counters-baseline.json`) on
`page/pool`, `page/cgi` and one generated surface per declared point (a
matching and a non-matching request), exact for counts and within the CPU
margin for time; handler CPU p95 and median (thread CPU clock) over at least
200 calls, one CPU at nice 19, in a worker process apart from the kit (GT-2);
compile and RSS. Wall time under load is reported, never gated.
A missing `strace` fails the gate job (it SKIPs by name only on a developer's
host, SM1496). A baseline changes only by an owner-reviewed commit to core's
tree (SM327).

## 12. Storage and migrations

### 12.1 Storage areas

- ST-1 MUST: a module writes only inside its declared storage areas, through
  `$ctx->storage`, outside read-only contexts. [CHANGES: today `owns.storage`
  is declared and the writes are the extension's own code, 02 §1.2.]
- ST-2 MUST: an unreadable store is an error, never an empty answer, except in
  an area declared `rebuildable` (backup `none` only), where it reads as absent
  with a WARN and the next write repairs it. [EXISTS, `Stores.pm`,
  `t/lint/121`.] C-30.
- ST-3: `backup` is `content` (in content backups and site packages when
  `site_package`), `full` (full-system backups only) or `none` (caches that can
  be rebuilt). The backups module reads this; nothing else decides. [CHANGES:
  02 §1.2 "consumer wiring not read"; ADR 0009 "Backup and site packages read
  storage".] `backups` provides the service `snapshot` (callers `git-sync`): a
  pre-change backup of the content, as today's `prerestore`.
- ST-4 MUST: JSON written by `write_json` is UTF-8 octets, read as raw octets
  and decoded with `decode_json` (ADR 0001 decision 4).
- ST-5: locks are `$ctx->storage($area)->lock($label, $code)`; core names the
  lock file under `lazysite/locks/<id>/` and holds it with `flock`. [CHANGES:
  each store has its own locking today, 01 clumsy 13.]
- ST-6: `when.storage_nonempty` holds while the area has at least one regular
  file whose name does not start with a dot (`{}` in a file counts). Core
  decides it from one `stat` of the directory per request and a re-list when
  its mtime changes, so a file created by another process is seen on the next
  request.
- ST-7: windowed counters live in `$ctx->rate` (8.5), not in module storage.
- ST-8: an area of `kind: "templates"` holds Template Toolkit files that
  `render` may read (themes, layouts); core scans every write into it with the
  17.3 template rules and refuses a failing file, and `render` reads layouts
  and theme templates only from such areas (N-m3).
- ST-9: an area of `kind: "work"` (isolated modules only) is a directory
  outside the site tree owned by the worker's uid (`CORE.md` 5.8.2), for a
  program's working tree (a git repository, a build directory). The call child
  reads and writes it itself; `$rel` follows the content service's path rules
  (8.4); symbolic links are refused. It is never in site backups (`backup:
  "none"`, `rebuildable: true`); a module whose work area holds data that must
  survive exports it into an ordinary area by a job (`history`: `git bundle`).
  Draft 3's undefined kind `git` is replaced by it.

### 12.2 Schema versions

Each storage area carries `schema_version`. Core records the installed version
of every module and the schema version of every area in
`lazysite/modules.state.json`.

### 12.3 Migrations

- MG-1: scripts live in `migrations/<version>/`, named `pre-NN-<slug>.pl`,
  `post-NN-<slug>.pl`, `end-NN-<slug>.pl`. A script defines package
  `Lazysite::Mod::<Name>::Migration::V<major>_<minor>_<patch>::<Slug>` (slug in
  CamelCase) with `sub run { my ($ctx) = @_; ... }` and ends with `1;`. The
  runner loads it with `require` and calls `run`. (Odoo's verified
  `pre`/`post`/`end` split, 04 §1.1.)
- MG-2: on upgrade, for every module whose installed version is below the
  shipped one, every `<version>` directory above the installed version and not
  above the shipped one runs, in two stages:
  1. **Stage.** With the previous code still serving: `imports` (12.4), then all
     modules' `pre` scripts (dependency order, then version order, then `NN`).
     `pre` scripts write only to new paths (new areas, new files); they never
     change or remove a path the previous code reads.
  2. **Switch.** One atomic step: `modules.state.json` and the registry are
     replaced by their new versions (written beside, renamed into place), which
     activates the new code. Then all `post`, then all `end` scripts run.
- MG-3 MUST: migrations are idempotent (C-09 runs each twice) and run with a
  migration context: `$ctx->storage` (own areas), `$ctx->config` (own keys),
  `$ctx->secrets` (own), `$ctx->legacy` (12.4), `$ctx->gates` and `$ctx->rate`
  if the module holds them, and `$ctx->log`. The runner builds that context;
  any other service is absent (not only refused by the lint).
- MG-4: there are no down migrations (owner decision D12). Rollback is the
  installer's pre-upgrade backup and `install.pl --restore` (RPO 24 h, restore
  rehearsal 743 ms, 05 §4), or reinstalling the previous `.deb`: because stage
  1 never changes the old paths, the previous code finds its data as it left
  it. Writes made after the switch go to the new paths only and are lost on
  such a rollback; the upgrade notes say so.
- MG-5 MUST: a failure in stage 1 stops the upgrade for that site, records
  `migration_failed` with the script name, discards the staged new paths and
  leaves the previous code active and unchanged. A failure in stage 2 leaves
  the new code active, marks the module `failed` (it runs nothing, LC-1),
  records `migration_failed`, and `lazysite check` reports FAIL until a fixed
  release or `lazysite module clear` succeeds.
- MG-6: until `MIGRATION.md` phase 9, every migration that moves data copies it
  (MG-2 stage 1) and leaves the old path in place; phase 9's release removes
  the old paths with an `end` script.

### 12.4 Legacy imports and legacy files

- LG-1: `imports` (schema) declares one-shot imports core runs at stage 1 of
  the upgrade that first installs the module on a site: a legacy file
  (`keyvalue`: `key: value` lines as `lazysite.conf`; or `json`) whose keys are
  copied to own config keys (`keys`), to declared secrets (`secrets`), or read
  as the module switch (`switch`: the module is recorded disabled when the key
  has the `off` value). `values` maps legacy values to new ones per config key
  (for example `auth: 1` to `on`, or a legacy TLS spelling to a `choice`
  value); a legacy value missing from a key's map is not imported, the key
  keeps its default, and the import records a WARN naming the key and the
  value. Each imported value passes the key's `validate` handler; a refused
  value is not imported, the key keeps its default, and `lazysite check`
  reports it. Dot files cannot be imported (`site_rel_file`). `after: "rename"` renames the file to
  `<file>.imported` in phase 9; `keep` leaves it (the default until then).
  No module code runs; C-09 exercises it.
- LG-2: a migration that must transform data reads legacy files through
  `$ctx->legacy`, limited to files listed in `legacy_names.files` (each MUST
  be in core's frozen-names list with this module as owner). `remove` is
  allowed only in `end` scripts of phase 9's release (MG-6). The request path
  has no access to legacy files.

## 13. Internationalisation and accessibility

- I-1 MUST: every string a module sends to a person (refusal messages, notes,
  page text, notifications) comes from `i18n/<lang>.json` through `$ctx->t`;
  `en` is required. [EXISTS as a mechanism, `lazysite/i18n/<lang>.json`, frozen
  by ADR 0008.] C-18 checks every key used exists in `en.json`: keys written
  in the code by the lint, keys built at run time (`"forms.refused.$code"`)
  by the kit trace over the generated and own tests.
- I-2: keys as N-6; placeholders `%{name}`. A count-dependent message has the
  keys `<key>.one` and `<key>.other`; `$ctx->t($key, count => $n, ...)` picks
  `.one` when `$n` is 1 in English (other languages' rules are core's).
- I-3 SHOULD: messages say what is wrong and what the reader can change, in the
  house style of today's refusals.
- A-1 MUST: manager pages and module-produced HTML meet WCAG 2.1 AA as the
  manager does (05 §4): labels on controls, `aria-label` on icon controls,
  visible focus, landmarks; forms use `fieldset`, `legend`,
  `aria-describedby`. C-19 runs the existing `tools/manager-layout-check.js`
  over manager pages.

## 14. Testing kit and conformance suite

### 14.1 The kit (`Lazysite::Module::Test`)

The kit drives core's adapters exactly as today's black-box tests drive the
CGIs (`TestHelper` `run_child`, 05 §5). [NEW; reuses `t/lib/MiniFcgi.pm`,
`FakeStripe.pm`, `PasskeyFixture.pm`.] Exports (all on request):
`conformance_ok`, `test_site`, `hostile_strings`, `canary_secret`,
`fake_http`, `fake_net`, `fake_exec`, `stub_io_dep`, `core_user_capabilities`.
Return types are as written; "list" means a Perl list, never an array
reference. Signatures are normative: a kit that
differs is a core defect, and a module test that needs something not listed
here asks for a kit change (6.6), never writes its own fake context.

Site and requests:

| Call | Returns | Meaning |
|---|---|---|
| `test_site(%o)` | `$site` | A throwaway site with core, every `system` module, the listed modules and their declared dependencies enabled, nothing else. Options: `modules => [ids]` (required); `mode => 'cgi'` (default) or `'pool'` (one FastCGI process for all requests, so per-process caching is exercised); `isolation => 'simulated'` (default: isolated modules in a worker of the same user over the real IPC contract) or `'real'` (the gate's choice: a real worker under its own uid, `CORE.md` 5.8; needs the gate host); `content => { rel => text }`; `stores => { 'area-path/rel' => text }`; `conf => { key => value }` (through the config service, `validate` handlers run); `secrets => { '<id>/<name>' => value }`; `http => fake_http(...)`; `net => fake_net(...)`; `exec => fake_exec(...)`; `io_deps => { 'Perl::Module' => $fake }`; `now => $epoch` (default 1,765,440,000); `domains => [hosts]`; `access_log => [records]`; `address_profiles => { name => [cidrs] }`; `policy => { ... }` (extra policy entries for the throwaway site only) |
| `$site->request(METHOD => $path, %o)` | `$res` | One request through the chosen adapter. Options: `host` (default `www.example.org`), `scheme` (`https`), `address` (default `192.0.2.1`; `undef` for no address), `as => $caller` (signed in as that caller), `headers => {}`, `cookies => {}`, `form => {}` (urlencoded body), `json => $data`, `body => $octets`, `multipart => [ { name, filename, type, content } ]`. Core's own checks (deny-list, body cap, CSRF and visitor tokens, access) apply as in production |
| `$res->status`, `header($n)`, `has_header($n)`, `body`, `json`, `refusal` | | `refusal` is the house-shape `kind` or undef |
| `$res->access_record`, `has_security_headers` | | The access-log record the request wrote; core's headers present |
| `$res->form_field($form_class, $name)` | value or undef | The value of a field in the first `<form>` whose class list holds `$form_class`, as served (visitor tokens filled) |
| `$site->visitor_token($form_id, age_s => 0, host => )` | string | The token core would have served for that form in the hour bucket holding the site clock minus `age_s` |
| `$site->action($name, as => , params => {}, channel => 'api'/'mcp'/'cli', csrf => 1)` | hash | The action through a door and the full gate sequence; the result plus `http_status` |
| `$site->dispatch($point, \%args, key => , as => )` | array ref | Dispatch a point (core or module-defined) as core would, with the point's context (read-only where 10.4 says so) |
| `$site->call_service($caller_id, $provider_id, $method, \%args)` | value | A service call as `$caller_id` would make it (D-3 checks apply) |
| `$site->run_job($name)`, `run_check($name)`, `run_cli($verb, @argv)` | result | One job, check or CLI verb |
| `$site->operator`, `$site->user(name => , caps => [], groups => [], token => 0/1, scopes => [], confined => 0/1)` | caller | Callers for `as` |

Clock, config, data:

| Call | Meaning |
|---|---|
| `$site->set_clock($epoch)`, `advance($seconds)` | The clock `$ctx->now`, token ages, windows and rate buckets read |
| `$site->set_conf(%kv)` | Through the config service; returns 1, or the refusal hash `{ kind, error, field }` of a `validate` handler (the stored value is unchanged) |
| `$site->conf_get($key)` | Typed value |
| `$site->set_secret($id, $name, $value)`, `secret_get($id, $name)` | Module secrets |
| `$site->write_address_profile($name, \@cidrs)` | Address profiles |
| `$site->write_store($area_rel, $text)`, `read_store($area_rel)`, `store_exists($area_rel)` | Storage fixtures |
| `$site->write_legacy($file, $text)`, `migrate(from => $version)` | Plants legacy files at a previous version's layout, runs imports and migrations through both stages twice (C-09); returns the state |
| `$site->fill_store($area, files => $n, bytes => $m)`, `fill_bucket($bucket, keys => $n)` | Worst-case state at a declared cap (GT-3) |

Observation:

| Call | Returns |
|---|---|
| `$site->module_calls($id)` | `{ "<point>:<handler>" => count }`, the handler by its short name (`request.route:send`) |
| `$site->ctx_trace($id)` | array ref of `{ point, handler, service, method, capability, args }` for every `$ctx` call (GT-6) |
| `$site->rate_state($bucket)` | `{ key => count }` for the keys the test used |
| `$site->gate_state`, `deny_set` | flags; array ref of deny entries |
| `$site->breaker_state($id)` | `{ point => { state, faults, calls, until, trips } }` |
| `$site->alerts` | alert records (RE-4, RE-5) |
| `$site->audit_last`, `audit_all`, `log_lines(level => )` | audit rows (hash; list); log lines as written, after core's stripping and redaction (list) |
| `$site->disable($id)`, `enable($id)` | lifecycle verbs |
| `$site->worker($id)` | the worker harness: `pid`, `uid`, `calls_in_flight`, `processes` (pids in the unit), `try_read($path)`, `try_connect($host, $port)`, `try_kill($pid)`, `try_ptrace($pid)`, `try_accept` (each 1 when the attempt succeeded; `real` isolation only) |

Fakes:

| Call | Meaning |
|---|---|
| `fake_http(%routes)` | The HTTP egress recorder. A route key is `"METHOD URL"` or `URL`; a value `{ status, headers, body | json, delay_ms }` or `{ fail => 'egress_timeout'/'egress_failed'/'egress_refused' }`. A request matching no route dies `egress_failed`. Methods: `calls` (list of `{ method, url, headers (lower-case names), body, json }`), `route(%routes)` (replace), `reset` |
| `fake_net(%endpoints)` | Socket and DNS recorder: `"host:port" => [ scripted exchanges ]`, `"resolve name type" => [ answers ]`; `calls` as above |
| `fake_exec(%programs)` | The program recorder. A key is `"<bin> <subcommand>"` or `<bin>`; a value `{ exit, stdout, stderr, delay_ms, writes => { rel => octets } }` (files the program leaves in the `work` area), `{ fail => 'exec_timeout'/'exec_failed'/'exec_refused' }`, or `{ run => 1 }` to run the real program in a throwaway `work` directory with no network. The profile is checked in every case. Methods: `calls` (list of `{ bin, args, cwd, secret_name }`; secret values are never recorded), `route(%programs)`, `reset`. A test that starts a program without it fails (C-17) |
| `stub_io_dep($module, $fake)` | Replaces an `io_deps` library with `$fake` inside the worker for this site |
| `core_user_capabilities()` | List of core's user capability names |
| `hostile_strings($context)` | The shared hostile corpus for `path`, `param`, `header`, `body`, `html`, `json` (list) |
| `canary_secret()` | A secret value the suite plants and then searches for |

`conformance_ok(%o)` runs the conformance suite for the module whose `t/`
holds the calling file, locally (the gate runs its own copy, 14.3); `%o` is
empty in the generated file.

### 14.2 The conformance suite

Every module MUST pass all checks that apply to what it declares **and** to
what the kit observes it doing.

| Id | Check |
|---|---|
| C-01 | `module.json` validates against the schema; `files_sha256` matches the tree (PV-1) |
| C-02 | Namespaces unique; every name inside a namespace or a frozen legacy name owned by this module (N-1 to N-4) |
| C-03 | Dependency graph resolves; the module's own tests pass with only its declared dependencies enabled; `uses_services` and the providers' `callers` agree (R-26) |
| C-04 | Every named handler exists in the module's package tree and compiles (R-2, R-13) |
| C-05 | Every point used exists at `core_api`; kinds, required handlers and `data` match the point's definition |
| C-06 | Every contribution's capability and every capability use (lint map and kit trace) is declared; elevated ones in the policy file |
| C-07 | Lint clean (section 17), Perl and non-Perl files, and the load-time op check (17.1) clean |
| C-08 | Lifecycle round trip (install, enable, disable, enable, uninstall with purge) twice; off means off for every point; nothing left outside declared areas |
| C-09 | Imports (value maps included) and each migration from each earlier released version's fixture, through both stages, twice, with the same result |
| C-10 | Non-public routes refuse an anonymous caller in the house shape |
| C-11 | Mutating routes and actions refuse a cookie caller without a CSRF token; `visitor_token` routes refuse a missing, forged, other-form, other-host and older-than-the-previous-hour token and a cross-site `Origin` or `Sec-Fetch-Site`, before the handler; `signed_body` routes refuse a missing or wrong signature before the handler |
| C-12 | Hostile corpus against every declared point, generated from the catalogue's Args (routes, action params, MCP arguments, block bodies and attrs, page-source specs, template-variable front matter, paths at `request.unmatched`, HTML at `page.output`, content paths, module-defined point args, service-method args) |
| C-13 | Canary secret absent from responses, logs, audit, access log and program arguments |
| C-14 | One audit row per mutating call, with module id and origin; module-written rows carry core's stamps |
| C-15 | Escaping and sanitising: core injects marker strings with markup into every output-producing point and checks the output encodes or removes them (no author goldens) |
| C-16 | Removing each declared capability makes the code paths that use it fail with `capability_denied`; a service method exercising a capability outside its `effects` dies `capability_denied` |
| C-17 | No network reached and no program started; all egress and programs through the recorders |
| C-18 | Every `$ctx->t` key in the code, and every key the kit trace saw used at run time, exists in `en.json` |
| C-19 | Manager pages pass the layout and accessibility check |
| C-20 | README, CHANGELOG, SECURITY present (with tier and data held agreeing with `security.personal_data`; a finite retention of data in the module's own storage names a `retention_job` that exists); layout rules L-1 to L-5; `t/00-conformance.t` identical to the text in 14.3 GT-1; generated reference current |
| C-21 | Bench counters: `page/pool` and `page/cgi` +0; per-point generated surfaces within the module's budgets; no added exec |
| C-22 | Per-handler CPU p95 (thread CPU clock) over at least 200 calls within budget, on generated, worst-case-state and own fixtures; per-point aggregates |
| C-23 | Compile CPU and RSS within budget (isolated: with `io_deps` loaded) |
| C-24 | File-scope state none or registered; no carry-over between two requests in one process |
| C-25 | Caching contract: per-viewer output never cached; baked output varies only with declared inputs; a render in which the module's handler faulted, timed out or was refused is not cached |
| C-26 | Each fault kind (die, wrong return, `undef` from a decide handler, over-deadline) gives the point's on-error behaviour; a refusal, a decline and a request-input `invalid_argument` are not counted as faults |
| C-27 | Jobs, routes and handlers are stopped at their deadlines, nested deadlines included (an inner one cleared re-arms the outer); egress and programs respect timeouts and caps; an isolated module's over-deadline call ends only that call |
| C-28 | For modules that define points: the generated catalogue diff is committed |
| C-29 | An anonymous cache hit makes zero calls into the module and loads none of its code, and stays within the hit ceiling (P-1) with the module enabled |
| C-30 | Unreadable stores are reported as errors, never empty (except `rebuildable` areas) |
| C-31 | A page gated by the module is never served from the cache path, by its own URL or any URL that reaches its cache file; with any of the module's gate flags set, or under any of its `request.gate` prefixes, no cache hit is served; enabling or disabling the module stops every earlier cache entry from being served (gate generation) |
| C-32 | Isolated modules, with `isolation => 'real'`: the worker runs under its own uid, not the site user's and not another worker's, in no site group, without new privileges; from a call child, reading `lazysite/auth/.secret`, `lazysite.conf`, another module's area and any path of the site tree fails; reading `/proc/<pid>/mem` or `environ` of a sibling worker or the pool fails; `kill` and `ptrace` of them fail; a connection to an address outside the policy fails (any address for `none` and `brokered`); a connection to the worker socket from a uid other than the site user's, another worker's included, is refused; a call child that forks and calls `accept` does not receive the next call, and no process of a call survives its end (V3-C1); a `svc` frame with another call's token ends the call; an elevated `svc` outside the allowlist's call kinds dies `capability_denied`; a response descriptor with `Set-Cookie` in `headers` is refused; an over-deadline call is killed and a concurrent call of the same module completes |
| C-33 | Observed effects, both tiers: a `mutates: false` action, a safe-method route or a read-only context that attempts a durable write or a program run is refused and audited; `instance_wide` and `scoped` actions are called as a confined caller; a content write into a protected folder lands in the private store |
| C-34 | Breakers: repeated faulting calls above the share open the breaker with the point's degraded behaviour, the core-chosen half-open probe closes or re-opens it, the cooldown never exceeds its cap, refused and `busy` calls are not counted, two CGI-mode requests share one count; for RE-5 points a faulting call fails closed for that request only and later requests still run the handler; resets are audited |
| C-35 | Worst-case state: the generated scenarios run again with the module's stores filled to its declared caps (`rate_buckets[].max_keys`, 1 MiB `cached` files, 1,000-entry lists) and the per-call budget still holds (GT-3) |

### 14.3 Who runs the gate

- GT-1 MUST: `t/00-conformance.t` is generated by `lazysite module new` and not
  edited; C-20 compares it, byte for byte, with this text, which is the whole
  file for core API 1.x:

  ```perl
  #!/usr/bin/perl
  # GENERATED by `lazysite module new`; do not edit (MODULE-SPEC 14.3 GT-1).
  # C-20 refuses a copy that differs from the generator's output, and the gate
  # never runs this file: it runs the kit shipped with core against the module.
  use strict;
  use warnings;
  use Lazysite::Module::Test qw(conformance_ok);

  conformance_ok();
  ```

  A module that wants a test to skip while the kit is absent writes that test
  in another file; this one is never wrapped.
- GT-2 MUST: the gate is a CI job that checks out the module, takes the kit,
  lint, schema and policy from core's tree at the target core version (never
  the module's copies), and runs validate, lint, the conformance suite and the
  bench. Module handlers never run in the process that holds the kit's
  counters, trace or verdicts: the gate runs every module, in-process tier
  included, in a throwaway worker process (the `isolation => 'real'` harness,
  without network and without privileges; an in-process module runs there with
  the in-process context implementation, not the IPC proxy, so its CPU is
  measured on the production object, V3-m9), and reads its CPU from the parent
  (`RUSAGE_CHILDREN` and the child's thread clock reported over the harness's
  own channel, cross-checked) (N-M11). The module's own tests run as well, as
  evidence for review, not as the gate.
- GT-3: the kit generates fixtures from the manifest: per declared point a
  matching and a non-matching request (from `when`), per action and route the
  hostile corpus, per output point the markers, and a worst-case-state run at
  the declared caps (C-35). `t/bench/fixtures.json` (optional) adds the
  author's cases; it can add scenarios, never remove generated ones.
- GT-4 MUST: bench and timing baselines live in core's tree
  (`dist/config/module-baselines/<id>.json`), written only by the gate job. The
  repository host enforces a code-owners rule: a change under
  `dist/config/module-baselines/` needs approval from the reviewers D22 names,
  and the gate job refuses a commit that changes a baseline and the module's
  tree together. A rise needs that commit, with the reason in the module's
  `CHANGELOG.md`.
- GT-5 MUST: the gate job's host has `strace` and the pinned CI image; a
  skipped counter fails the job.
- GT-6: the kit traces every `$ctx` call (both tiers; for isolated modules,
  core's `svc` log) during the generated and own tests and compares observed
  behaviour with the manifest: capabilities used (C-06), writes in
  non-mutating calls (C-33), audit rows (C-14), egress hosts (C-17), service
  effects (C-16), i18n keys (C-18). What cannot be observed (`destructive`,
  `changes_access`, `content_write` where the handler's effect is indirect,
  `public_reason`) is listed in the generated review checklist (PV-3).
- GT-7: the review checklist (PV-3) is generated from the gate's output, not
  written by the author.

## 15. Documentation a module ships

- DOC-1 MUST: `README.md`: purpose and operator steps; the interface table is
  generated from the manifest between the markers `<!-- interface -->` and
  `<!-- /interface -->`, with the columns `Kind | Name | Gate` and one row per
  route, block, action, manager page, hook, config key group, storage area,
  rate bucket, program and key held by core (the examples' READMEs show it);
  C-20 checks it is current.
- DOC-2 MUST: `CHANGELOG.md` with one section per version; breaking changes
  marked.
- DOC-3 MUST: `SECURITY.md`: assets and authority, tier, elevated
  capabilities and why, a threats/controls/tests table, and "Data held"
  (personal data, where, retention; agreeing with `security.personal_data`).
- DOC-4: the reference (config keys, actions, capabilities) is generated from
  the manifest into the product docs; a module does not hand-write it (C-20
  checks it is current).

## 16. Versioning and the contract version

- V-1: module `version` is semver; a module's first version is `1.0.0`. A
  change to an action's name, params or result shape, a config key's meaning, a
  storage format without a migration, or a defined point's contract is a major
  version.
- V-2: the core API version (`Lazysite::Module::API::VERSION`) is
  `MAJOR.MINOR`. Adding a point, a context method or a capability is a minor
  version; changing or removing one is a major version. The catalogue records
  `since` for every point.
- V-3 MUST: the loader refuses a module whose `core_api` range excludes the
  running core API (`dependency_version`).
- V-4: the manifest format has its own number (`manifest: 1`); a new format is
  read beside the old for one stable major.
- V-5: once ratified, the manifest schema, the catalogue and the context API
  join ADR 0008's frozen surface for third-party module authors (owner decision
  D1). Spec drafts before ratification change it freely; this is draft 4.

## 17. Forbidden patterns

The lint (`lazysite module lint`, part of C-07) refuses these in module code
(`lib/` and `migrations/`). Tests under `t/` are exempt from F-01 to F-10 and
F-21 to F-23.

| Id | Pattern | Use instead |
|---|---|---|
| F-01 | File operations: `open`, `sysopen`, `opendir`, `readdir`, `unlink`, `rename`, `mkdir`, `rmdir`, `chmod`, `chown`, `utime`, `symlink`, `link`, `readlink`, `truncate`, `glob` and `<*>`, `stat`, `lstat`, file test operators (`-e`, `-f`, ...), reads of `STDIN` | `$ctx->storage`, `$ctx->content`, `$ctx->fs`, `$ctx->request` body readers |
| F-02 | `system`, `exec`, backticks, `qx`, `readpipe`, `fork`, `wait`, pipe `open`, `syscall`, `kill` | `$ctx->exec` (isolated modules) |
| F-03 | `socket`, `connect`, `bind`, `listen`, `accept`, `send`, `recv` | `$ctx->http`, `$ctx->net`, or an `io_deps` entry (isolated) |
| F-04 | `%ENV` in any form (`$ENV{...}`, `*ENV`, `%main::ENV`), `$0`, `@ARGV` outside `cli.verb` handlers (which get `argv`) | `$ctx->request`, `$ctx->config` |
| F-05 | `print`/`printf`/`say`/`syswrite` to STDOUT or STDERR, `exit`, `die` with a non-reference except inside a callback the module passes to a core service (a `cached` parse callback, a `lock` closure) or a rethrow of a caught error (`die $err` where `$err` was taken from `$@`) | `$ctx->response`, `$ctx->log`, `$ctx->refuse` |
| F-06 | String `eval`, `s///ee`, regex code blocks (`(?{ })`, `(??{ })`), `require` or `do` of a non-constant name, `use lib`, `@INC` changes | static `use` or `require` of an allowed module |
| F-07 | `no strict`, symbol-table writes (`*{...} =`), symbolic code references (`&{"..."}`, `->$name` with a method name in a variable), method calls on a bareword class outside the module's own packages and the allowlist (`POSIX->...`, `IO::File->new`), `->can` and `->import` on any class, `CORE::GLOBAL`, `UNIVERSAL::` additions, `local $SIG{...}`, `$SIG{...}` | call functions by their full name |
| F-08 | `use` or call of any `Lazysite::` package other than `Lazysite::Module::API` and `Lazysite::Mod::<Own>` | `$ctx` services; `$ctx->service($id)` for another module |
| F-09 | `DBI->connect`, `DBD::*` directly | `$ctx->storage($a)->sqlite` (or `io_deps` with reason) |
| F-10 | `Storable` `thaw`/`retrieve`, `YAML` `LoadFile` of a non-module file | `read_json`; core's YAML subset where a format needs it |
| F-11 | A package outside `Lazysite::Mod::<Own>` | |
| F-12 | Defining subs in, or modifying, another package (`package Lazysite::Core::...`, `around`/`before`/`after` from Class::Method::Modifiers on foreign packages) | a point (6.6) |
| F-13 | `@ISA` or `use parent` naming a `Lazysite::` package other than an interface in `Lazysite::Module::API` | |
| F-14 | Constructing, blessing into, subclassing or dereferencing the context classes | the `$ctx` passed in |
| F-15 | File-scope `our` or `my` variables assigned or changed at run time, unless `performance.file_scope_state` is `registered` and the variable is registered with `Lazysite::Module::API::register_state`. Constants (`use constant`) and file-scope `my` variables assigned a literal or a `qr//` once, at file scope, and never written again are allowed | `$ctx->storage(...)->cached` for per-process caches |
| F-16 | `sleep`, `select(undef,undef,undef,...)`, busy waits | jobs; `check_deadline` between a library's timed polls |
| F-17 | Any `$ctx->http`, `$ctx->net`, `$ctx->exec` use reachable from a `hot` or `post` handler, following calls within the module's own packages | |
| F-18 | In `hot` and `warm` handlers, following calls within the module's own packages: a pattern compiled from a non-constant per call, reading a whole store without `cached`, recursion over `content->list` | precompiled patterns, `cached` |
| F-19 | Writing HTML by string concatenation of request-derived values without `Lazysite::Module::API::esc_html` | templates or `esc_html` |
| F-20 | Logging a secret, a token, a password or a whole request body | log fields that are names, not values |
| F-21 | `time`, `localtime`, `gmtime` without an argument | `$ctx->now`; pass the time into pure code |
| F-22 | `BEGIN`, `UNITCHECK`, `CHECK`, `INIT`, `END` blocks (other than the implicit ones of `use`) | |
| F-23 | `use` or `require` of a module not on the allowlist, and any call of a function of an allowed module that is not on its function list. The list is by function for modules that contain I/O or process functions: `POSIX` (`POSIX::floor`, `POSIX::ceil`, `POSIX::strftime` only; `use POSIX ()` or an import list of those three; any other `POSIX::` call, `open`, `read`, `write`, `mkfifo` and the rest, is refused by the optree walk, which sees every `entersub` of a named function) and `Encode` (`encode`, `decode`, `encode_utf8`, `decode_utf8`, `is_utf8`); by package for pure modules: `strict`, `warnings`, `utf8`, `constant`, `List::Util`, `Scalar::Util`, `Time::Local`, `Unicode::Normalize`, `MIME::Base64`, and, added after the phase 0 lint spike, `File::Basename` (`basename`, `dirname`, `fileparse`) and `version` (`parse`, `new`, `declare`, comparison), following the spike's recommendation and not yet ruled (`phase0/SPIKE-LINT.md`, "What 17.1 would need to change" item 1; of its 20 false positives, 10 were `version->parse`, 9 `File::Basename` and 1 raw `Digest::SHA::sha256`); `Digest::SHA` by function (`sha1_hex`, `sha256_hex`, `sha256_base64`, `sha512_hex`, and the raw `sha1`, `sha256`, `sha512`, likewise following the spike and not yet ruled, only: `addfile` opens a named file, V3-m1); plus `Lazysite::Module::API`, the module's own packages, its `deps.perl` entries and, in isolated modules, its `io_deps` entries | declare a reviewed `deps.perl` entry |
| F-24 | A constant regular expression with a quantified group that contains an unbounded quantifier (`(a+)+`, `(\w*)*`, `(?:x+y?)*`), in any handler; and, in `hot`, `warm` and `post` handlers and `request.unmatched`, any match of a non-constant pattern | a single-level pattern; parse in steps; length-cap the subject first |

### 17.1 How the lint works

No PPI: the repository rejected it as a dependency
(`t/lint/215-a-processor-part-stays-a-part.t:27-28`, "Checked by a source
scan, not PPI (not a dependency here)"). The lint is two passes, both core
Perl:

1. **Optree walk.** Each module file is compiled in a separate process with
   no privileges and no network (the CI job's sandbox; compiling runs `use`
   imports, F-22 forbids other compile-time code) and the optree is walked with
   `B`. Ops are refused by name (`open`, `sysopen`, `open_dir`, `readdir`,
   `unlink`, `rename`, `mkdir`, `rmdir`, `chmod`, `chown`, `utime`,
   `symlink`, `link`, `readlink`, `truncate`, `glob`, `stat`, `lstat`, the
   file-test ops, `socket`, `connect`, `bind`, `listen`, `accept`, `send`,
   `recv`, `system`, `exec`, `backtick`, `fork`, `wait`, `kill`, `syscall`,
   `entereval`, `require` and `dofile` of a non-constant), as are regex ops
   carrying code blocks, `rv2gv`/`rv2hv` of `ENV`, `STDIN` reads, `entersub`
   of a non-constant name, `entersub` of a named function outside F-23's
   lists, and `method_named` on a constant class outside the allowlist. This
   catches `CORE::open`, `&CORE::open`, `POSIX::open` and every spelling that
   compiles to the same op. A method call on a lexical (`$x->m`) compiles to
   the same op whether `$x` holds an object or a class name, so the lint does
   not claim to classify it: the 17.2 tripwire and the `caller` checks on
   core's sensitive entry points cover that case at run time, and review
   covers the rest (F-CRIT-1 (a)).
2. **Source scan**, as `t/lint/215` does, for what the optree does not show
   (package statements, `use` lines against the allowlist, POD-free
   comments, F-19 and F-20 heuristics, F-24 on pattern sources). It ignores
   hash keys and quoted words, so a result field named `exit` is not F-05.

The loader repeats the optree walk of pass 1 at load, in the process that
compiled the module, before the module's first dispatch (for isolated modules,
in the worker parent before it accepts a call); a refused op quarantines the
module. So the check is not only a CI step (F-CRIT-1 (b)). Its cost is part of
the module's compile budget. Phase 0 measured the by-name walk of 60 payload
files (108,940 ops): 1.74 ms mean and 4.35 ms p95 per file, 1.08 us per op,
which fits `compile_cpu_ms` 30 (`phase0/MEASUREMENTS.md` item 11); the walk with
the argument checks, as the loader runs it, is a phase 1 row
(`optree.walk_at_load`), and `compile_cpu_ms` itself needs a CPU measure (P-6;
today's libraries take 49 ms wall to `require`).

What the phase 0 lint spike changes in this section (`phase0/SPIKE-LINT.md`,
run over 60 files of today's extensions and `lib/Lazysite/Remap.pm`, 806 hits,
20 of them false positives, 2.5 percent; one run, the verdicts assigned by
rule by the agent that wrote the spike, not by a human reviewer):

- An imported function is judged by the package that defines it, not the
  package that imports it; the walk needs that resolution to get any of the
  422 named-function hits right, because an imported name otherwise looks like
  the module's own function and passes.
- Anonymous subs are walked, by the `anoncode` op and the pad; they carry 4.6
  percent of the ops in those files. Method calls on a non-constant invocant
  and calls through a code reference are not seen (the 17.1 text above says so
  for the first).
- 93 uses of `flock`, `umask`, `waitpid` and `pipe` in those files are ops
  the F-rules forbid in effect and the op list above does not name. Whether
  they join the list or the source scan covers them is not settled here; it is
  settled when phase 1 builds the lint (`lazysite module lint`,
  `../PHASE-0-REPORT.md` section 5).
- The 20 false positives were 10 `version->parse`, 9 `File::Basename` and 1
  raw `Digest::SHA::sha256`; F-23 lists these additions as the spike
  recommends, and they are not yet ruled.

F-15, F-17, F-18 and F-19 are flow properties; the lint checks them by a
best-effort static analysis (calls within the module's own packages followed,
dynamic calls not) and has false negatives by construction. The runtime
counters (11.3), the kit trace (14.3 GT-6) and review are the backstop. A false
positive is resolved by changing the code or by an allowlist entry in core's
lint data reviewed like a policy change, never by a comment in the module (04 §4
item 8 notes the maintenance cost).

### 17.2 Runtime tripwire

Before any module compiles, core installs `CORE::GLOBAL` overrides for `open`,
`sysopen`, `unlink`, `rename`, `mkdir`, `rmdir`, `system`, `exec`,
`readpipe`, `glob`, `require` and `do`, which refuse (and audit) a call when
any frame on the call stack is in a `Lazysite::Mod::` package and core has
not marked the call as its own (each `$ctx` service sets a flag core holds in
a private lexical for its own work), other than a `require` of an allowed
module. A module reaching `open` through an allowed package (`IO::File` via a
computed class name) is therefore refused, which the draft-3 check of the
immediate caller missed (F-CRIT-1). The sensitive core entry points (secrets,
session mint, users, ACL writes) refuse the same way. This is a tripwire for
mistakes and for code that slipped past the lint, not a sandbox: XS code and
ops that cannot be overridden bypass it. Phase 0 was to test each override on
perl 5.40 and to measure its cost (a stack walk per overridden call) on core's
own calls. The cost was measured on stand-in code, one run: a `require` adds
2.75 us at stack depth 3 and 9.21 us at depth 25, an `open` 3.93 us at depth 3
and 10.92 us at depth 25 (the `open` rows carry the noise of their bare rows;
`phase0/MEASUREMENTS.md` item 9), a small cost. The per-override test on perl
5.40 was not done, and the sources name no phase for it (`../PHASE-0-REPORT.md`
section 2 item 4).

### 17.3 Non-Perl files

- Templates (`templates/**/*.tt`): no `PERL` or `RAWPERL` blocks
  (`EVAL_PERL => 0` already refuses them, `lazysite-processor/render.pm:157`),
  `USE` only from the allowlist, no inline `<script>`; output is escaped
  by default (`html` filter) except in `render.markup` holders' components.
- Assets (`assets/*.js`, `*.css`, `*.svg`): no `eval(`, `new Function`,
  `document.write`, `innerHTML` assignment from a variable, remote script or
  style URLs; SVG without scripts or event attributes.
- Manager pages (`manager/*.md`): no inline `<script>` or event attributes;
  action names called are the module's own (a review aid; the control is the
  namespace-bound token, MP-3).

These are lexical checks with the limits of any lexical check; the manager
CSP, the namespace-bound token (MP-3), Fetch Metadata and S-8 are the runtime
controls.
