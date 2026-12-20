# Module and plugin system patterns: comparative research

Scope: patterns to inform a lazysite redesign as a small core plus modules, where the specification must let AI agents author modules reliably. No lazysite code was read for this report.

Evidence grading: items marked **[fetched]** were confirmed against official docs in this session (Odoo module reference, Mojolicious::Plugin, VS Code activation events). Everything else is from background knowledge of the systems and is marked **[recalled]**; verify against upstream docs before quoting in a spec.

## Summary (10 lines)

1. Systems that scale to hundreds of third-party modules (Odoo, Drupal, VS Code) share one thing: a declarative manifest read before any module code runs.
2. Dependency resolution is a topological sort over declared `depends`. Order among unrelated modules is the main source of ordering bugs everywhere (WordPress priorities, Drupal module weight, Odoo load order).
3. Two injection families exist. Explicit named points (hooks, events, extension points, contributes) and override-anything (Odoo `_inherit`, xpath, monkeypatching). The first is far easier to validate and document.
4. Failures concentrate in the second family: silent override collisions, upgrade breakage when core internals move, and coupling between modules that never declared it.
5. WordPress shows what an untyped, global, priority-ordered filter bus becomes: ordering by magic numbers and hidden coupling.
6. VS Code `contributes` plus `activationEvents` is the best model of "declare data, not code, wherever possible", plus lazy activation.
7. Odoo's migrations-per-version and install/uninstall hooks are the most complete lifecycle model; Drupal's config schema is the best typed-data model.
8. For agents: closed enumerated injection points, schema-validated manifest, typed hook contracts, a generator, and conformance tests matter more than flexibility.
9. Recommended for lazysite: manifest + schema, a generated hook registry with typed contracts, event/filter hooks plus declared route/CLI/config contributions, no inheritance, a lint boundary on core internals, mandatory conformance suite.
10. Cost of that choice: some real-world needs ("change one line of core behaviour") require adding a new core hook rather than patching; this is deliberate.

---

## 1. Per-system analysis

### 1.1 Odoo modules

**Manifest [fetched].** `__manifest__.py` is a Python dict literal. Keys relevant here: `depends` (modules that load first; installing a module installs its dependencies; even `base` should be listed), `data` (files always installed or updated), `demo` (loaded only in demo mode), `assets` (bundle definitions), `auto_install` (True = install once all dependencies are present, a list = install once that subset is present, used for "glue" modules such as `sale_crm`), `version` (semver recommended), and three hooks `pre_init_hook`, `post_init_hook`, `uninstall_hook`, each naming a function in `__init__.py` taking `env`. The docs say to use hooks only when setup or cleanup is very difficult or impossible through the API.

**Dependency and order [recalled].** The registry loads modules in dependency order (topological, ties broken by name/sequence); for each module Python code is imported, then `data` files are loaded in listed order. The listed order of `data` matters: security files first, views before menus that reference them.

**Injection [recalled].**
- Model inheritance: `_inherit = 'res.partner'` adds fields and overrides methods on an existing model; the final class is built from the MRO of all modules' classes in load order. `super()` chains cooperate. `_inherits` (delegation) and `_name` + `_inherit` (copy) are variants.
- View inheritance: an XML record with `inherit_id` and `xpath` (or `position` attributes) edits another view's arch tree: before/after/inside/replace/attributes.
- Data records can reference other modules' XML ids, and `noupdate` controls whether upgrades overwrite them.
- Controllers: subclass and override routes.

**Migrations [verified: https://www.odoo.com/documentation/18.0/developer/reference/upgrades/upgrade_scripts.html].** Scripts live in `$module/migrations/$version/` (or `$module/upgrades/$version/` from Odoo 13), where `$version` is the full module version including the Odoo major (example in the docs: `17.0.2.0`). The filename prefix sets the phase: `pre-` (before the module is loaded), `post-` (after the module and its dependencies are loaded and updated), `end-` (after all modules have been loaded and updated for that version; the earlier draft omitted this third phase). Within a phase files run in lexical order (`pre-10-x.py` before `pre-20-y.py`). They run only on module update, for a version directory above the installed version and not above the target. That the ORM adds columns automatically on `-u` remains **[recalled]**.

**Enable/disable/uninstall [recalled].** Install, upgrade, uninstall are first-class states stored in `ir.module.module`. Uninstall removes records created through XML ids; the `uninstall_hook` handles the rest. Uninstall is notoriously incomplete when other modules extended the removed one's models.

**Isolation.** None at runtime: all modules share one process, one registry, and can override anything. Isolation is by convention only.

**Testing [recalled].** `TransactionCase`, `HttpCase`, tours; tests run per module with its dependencies installed. Tests are optional and not a gate on module acceptance.

**Failure modes [recalled, widely reported].**
- Two modules overriding the same method with an incompatible `super()` pattern; result depends on load order, which depends on dependency graph shape.
- XPath breakage when an upstream view changes between versions; fails at install time or, worse, silently matches a different node.
- Every major version breaks many third-party modules; the OCA maintains migration tooling because of it.
- Uninstalling a module that others extended leaves orphaned columns or views.
- Hidden coupling: a module reads fields added by a module it does not depend on.

**Take-away.** Powerful, and the manifest + lifecycle model is worth copying. Override-anything inheritance is the wrong default for agent authorship (see section 3).

### 1.2 Mojolicious plugins and hooks

**Manifest [fetched, partially].** None. A plugin is a class (`Mojolicious::Plugin::Name`) with `sub register ($self, $app, $conf)`. Loaded imperatively with `$app->plugin('Name', \%conf)` or from config. Configuration is a plain hash validated by the plugin's own code.

**Dependencies/order [recalled].** None declared. Order is the call order of `->plugin(...)`. A plugin that needs another calls `$app->plugin(...)` itself, or checks for a helper at runtime.

**Injection [recalled].**
- Helpers: `$app->helper(name => sub {...})`, namespaced by dots (`foo.bar`), available in controllers and templates. Collisions: later registration wins silently.
- Routes: `$app->routes->get(...)`, conditions, shortcuts; plugins can add routes, and `$app->routes->add_condition`/`add_shortcut` extend the router.
- Hooks (named, closed set) **[verified: https://docs.mojolicious.org/Mojolicious, HOOKS]**: eleven hooks, in this order: `before_command($command,$args)`, `before_server_start($server,$app)`, `after_build_tx($tx,$app)`, `around_dispatch($next,$c)`, `before_dispatch($c)`, `after_static($c)`, `before_routes($c)`, `around_action($next,$c,$action,$last)`, `before_render($c,$args)`, `after_render($c,$output,$format)`, `after_dispatch($c)`. Each has a fixed, documented argument list (a typed-by-documentation contract). `around_*` hooks take a `$next` callback, which is the middleware pattern with an explicit chain. Correction to the earlier draft: it listed `before_server_start` twice and omitted `before_command` and `after_static`. The docs fetched do not state the run order of several handlers on one hook; only `after_dispatch` is documented as "emitted in reverse order after a response has been generated". The earlier claim that handlers run in registration order and `around_*` in reverse is therefore **not verified**; the spec should not rely on it.
- Renderer/validation/type extensions via `$app->renderer->add_handler`, `$app->types->type`.

**Data/migrations.** Out of scope for the framework; plugins such as Minion bring their own migration helper (Mojo::Pg::Migrations is the pattern: versioned SQL strings with `-- 1 up` / `-- 1 down` sections).

**Enable/disable.** Remove the `plugin` line. No state.

**Isolation.** None; one app object.

**Testing.** `Test::Mojo` gives in-process request tests; plugins are tested by building a minimal app and calling `plugin`.

**Failure modes [recalled].** Hook registration order bugs (an `around_dispatch` that must wrap another); helper name collisions overwriting silently; plugins that stash state in `$app->defaults` or `$app->config` with undeclared keys.

**Take-away.** A small closed hook set and a uniform `register($app, $conf)` entry point is exactly the right size for a Perl core. It lacks a manifest, dependency declaration, and lifecycle, which lazysite should add.

### 1.3 Drupal

**Manifest [recalled].** `<module>.info.yml` (name, type, core_version_requirement, dependencies as `project:module`, package, `configure` route). Companion files by convention: `.module` (procedural hooks), `.services.yml` (service container definitions, including tagged `event_subscriber` services), `.routing.yml`, `.permissions.yml`, `.links.menu.yml`, `config/install/*.yml`, `config/schema/*.schema.yml`, `.install` (install/uninstall hooks, `hook_update_N`, `hook_schema`).

**Dependencies/order.** `dependencies` in info.yml, resolved at install **[recalled]**. Hook order **[verified: https://www.drupal.org/docs/develop/creating-modules/understanding-hooks]**: implementations run by module weight, lower first (negatives allowed); equal weights run alphabetically by module machine name; Drupal 11.2+ adds an order parameter to reorder implementations (details not read). From Drupal 11.1 hooks are implemented as methods tagged `#[Hook]` in a class in the module's `Hook` namespace; before 11.0 they are magic-named functions. The earlier draft's `#[ReorderHook]` name is **not verified**. Event subscriber numeric priority is **[recalled]**; that docs page does not compare hooks and events.

**Injection [recalled].**
- Hooks: functions named `<module>_<hook>`, discovered by naming convention, with documented signatures in `*.api.php`. Alter hooks (`hook_form_alter`, `hook_entity_info_alter`) mutate a structure by reference.
- Event subscribers: Symfony EventDispatcher; typed event objects, priorities.
- Services: DI container; a module can decorate or replace a service by id (`decorates:`), or alter the container through a service provider.
- Plugins (annotation/attribute discovery): blocks, field types, with plugin managers defining the contract. This is a typed, enumerated extension-point pattern.
- Config: config entities with schema; config sync across environments.

**Migrations [recalled].** `hook_update_N` (sequential integer, run once, recorded in `system.schema`), `hook_post_update_NAME`, `hook_install`, `hook_uninstall`, `hook_schema` for tables. Config schema (verified in part: https://www.drupal.org/docs/drupal-apis/configuration-api/configuration-schemametadata) is a "Kwalify inspired schema/metadata language for configuration YAML files", used to identify translatable strings, to require the right properties on config entities, to typecast values to their expected types, and, in PHPUnit tests, to fail on schema errors when the schema is missing or invalid. The docs page does not describe it as a general runtime validator, so "validation" here means test-time enforcement and typecasting. `hook_update_N` semantics remain **[recalled]**; the fetched hooks page does not mention it.

**Enable/disable/uninstall.** Enable (install) and uninstall are separate; Drupal removed "disable". Uninstall refuses while other modules depend on it or content exists for its entity types.

**Isolation.** None; one PHP process.

**Testing [recalled].** Unit, Kernel (minimal bootstrap with chosen modules), Functional (browser) test tiers. Kernel tests are what let a module be tested with only its declared dependencies enabled, which also exposes undeclared coupling.

**Failure modes [recalled].** Hook ordering by weight; a decade of procedural hooks mixing with OOP events and plugins (three mechanisms for similar things; authors choose inconsistently); `hook_update_N` that depends on code which changes later; hard-to-trace alter chains; config sync conflicts.

**Take-away.** Best model for: typed contracts via `*.api.php`/plugin managers, config schema, Kernel-level tests with explicit enabled-module lists, uninstall that refuses when unsafe. Worst lesson: offering three overlapping mechanisms.

### 1.4 WordPress actions and filters

**Manifest [recalled].** A comment header in the main plugin file (Plugin Name, Version, Requires at least, Requires PHP, Requires Plugins since 6.5). Weak, free text, not schema-validated.

**Dependencies/order [recalled].** No declared dependencies until 6.5's `Requires Plugins` header (install-time only). Hook order: integer priority (default 10), then registration order. Plugin load order is alphabetical by directory unless `mu-plugins`.

**Injection.** `add_action($tag, $cb, $priority, $accepted_args)` for events, `add_filter` for value transformation, `remove_action`/`remove_filter` to undo another's registration, `apply_filters`/`do_action` as the call sites. Hook names are strings; there is no registry, and arguments are untyped positional.

**Migrations.** None provided. Plugins roll their own with `register_activation_hook`, version in options, `dbDelta`. `register_uninstall_hook` or `uninstall.php`.

**Isolation.** None; everything global, including globals.

**Testing.** WP_UnitTestCase; community-maintained, not enforced.

**Why it becomes messy [recalled, broadly documented].**
- Priority magic numbers: authors choose 9, 11, 99, 9999, PHP_INT_MAX to win; order wars.
- Untyped filters: any plugin can change type or return null; downstream breaks far away.
- `remove_filter` on another plugin's closure is impossible; on a method it needs the object instance. Coupling to implementation.
- Hooks are discoverable only by grepping `do_action(` strings; names drift, docs are by hand.
- No dependency graph, so plugin A silently relies on plugin B's hook output.
- Activation state in options table with no migration framework: upgrade code paths are untested.

**Take-away.** The anti-pattern list. Specifically: string hook names with no registry, global untyped filters, user-chosen priorities, no dependency declaration.

### 1.5 Perl ecosystem

- **Role::Tiny [verified: https://metacpan.org/pod/Role::Tiny].** `requires` "declares a list of methods that must be defined to compose role"; an unimplemented required method makes role application "fail loudly". If several roles are applied in a single `with`, clashing provided methods raise an exception unless the class provides the method; applying roles in separate `with` statements resolves the clash in favour of one, which the docs treat as a smell. Correction: the earlier draft said "compile-time errors"; the docs describe errors at role application (run time, at `with`), not compile time. Modifiers (`around`/`before`/`after`) come from Class::Method::Modifiers, which the role must also depend on.
- **Moose/Moo roles [recalled].** Roles compose behaviour into classes; conflicts between two roles giving the same method are errors, unlike inheritance where the last wins. Method modifiers (`before`, `after`, `around`) allow wrapping. Good: composition conflicts are loud. Cost: modifiers on core methods reintroduce Odoo-style override coupling. Role::Tiny is the lightweight option without Moose's load cost.
- **Module::Pluggable [recalled].** Discovers modules under a namespace by scanning `@INC`; `search_path`, `require`, `only`/`except`. Discovery by convention, no manifest, no ordering beyond alphabetical, and discovery depends on `@INC` contents (surprising in deployment). Fine as the mechanism for finding module directories, not as the contract.
- **Plack middleware [recalled].** `Plack::Middleware` subclasses wrap a PSGI `$app`; `builder { enable ... }` defines order explicitly; conditional enabling via `enable_if`. Order is the stack order and is explicit in one place. Contract is the PSGI env/response triple, which is a tiny, stable, typed-by-convention interface. Failure mode: order bugs (auth before session), and `$env` becomes a dumping ground for undeclared keys (`psgix.*`, `plack.*` namespacing is the mitigation).
- **Dancer2 plugins [recalled].** `Dancer2::Plugin` with `plugin_keywords`, `plugin_hooks` (a plugin declares its own hooks), `has` attributes with Moo, per-plugin config under `plugins:` in config file. Plugin keywords add DSL words to apps; hook declarations by plugins let plugins extend each other through named points. Mild collisions on keyword names.
- **Mojolicious** covered above.

**Take-away.** Plack's explicit single place for ordering and Dancer2's "plugins declare their own hook names" are both worth borrowing. Role conflict detection is a useful lint model.

### 1.6 Backstage plugins

**Manifest [recalled].** `package.json` with a `backstage` block (role such as `frontend-plugin`, `backend-plugin`, `backend-plugin-module`, `plugin-id`, `pluginPackages`). The new backend system uses `createBackendPlugin({ pluginId, register(env) { env.registerInit({ deps: { logger: coreServices.logger }, async init({ logger }) {...} }) } })`.

**Dependencies/order.** Extension points **[verified: https://backstage.io/docs/backend-system/architecture/extension-points/]**: the plugin defines one with `createExtensionPoint` (a type and an ID) and registers an implementation with `registerExtensionPoint` in its `register` callback; the docs recommend exporting extension points from a node-library package so modules need no direct dependency on the plugin. A module declares a dependency on the extension point it wants; extension points are accessible only to modules that extend that same plugin; "all modules that extend our plugin will be completely initialized before our plugin gets initialized", so the plugin can read what modules added. Typed `coreServices.*` refs in `registerInit({ deps })` and topological initialisation from `deps` are **[recalled]**: the page shows `deps: { database: coreServices.database }` but does not explain the semantics. The `package.json` `backstage` block is **[recalled]**.

**Isolation.** Per-plugin DB (separate database or schema), per-plugin config namespace, permission framework. Frontend plugins declare routes and APIs.

**Failure modes [recalled].** Migration from the legacy system broke many plugins; wiring boilerplate; version skew between `@backstage/*` packages.

**Take-away.** Closest to what we want: plugin versus module-of-plugin distinction, typed extension points owned by the extended plugin, dependency injection via declared service refs (no reaching into globals), per-plugin database namespace.

### 1.7 VS Code extension manifest

**Manifest [fetched, partly].** `package.json` with `contributes` (commands, menus, configuration, languages, views, keybindings, etc.), `activationEvents` (e.g. `onLanguage:<id>`, `onCommand:<id>`, `workspaceContains:<glob>`, `onStartupFinished`, `*`), `engines.vscode`, `extensionDependencies`, `extensionPack`, `capabilities` (untrusted workspace, virtual workspace support).

**Key facts [fetched].** `activate()` is called once, when one of the declared events fires. Since 1.74 contributed languages, commands, views, custom editors and authentication providers no longer need matching activation events: declaring the contribution is enough. The docs say it is best practice to activate only when a user needs the extension, prefer several narrow events to `*`, and use `onStartupFinished` rather than `*` where startup is needed.

**Injection.** Almost everything is declarative `contributes` data; code is loaded lazily and registers handlers by id (`commands.registerCommand('id', fn)`). The host knows what an extension offers without running it, so the manifest can be checked, searched and shown in a marketplace.

**Isolation.** Extension host runs in a separate process; extensions crash without taking the editor down. API is a versioned, typed (`vscode.d.ts`) surface; engine compatibility declared via `engines.vscode`.

**Failure modes [recalled].** Activation-time cost across many extensions; `*` abuse; extensions interfering via shared settings/keybinding conflicts; API proposals churn.

**Take-away.** Declare contributions as data validated against a JSON schema; code is just handlers bound by id; lazy loading; declared engine compatibility; capabilities declaration.

### 1.8 Caddy modules

**Manifest [verified: https://caddyserver.com/docs/extending-caddy].** None as a file: a Go package calls `caddy.RegisterModule(...)` in `init()`; the type implements `CaddyModule()` returning a `caddy.ModuleInfo` with an `ID` (namespace plus snake_case name, e.g. `foo.bar.module_name`) and a `New` constructor. Compiled in with `xcaddy` is **[recalled]**.

**Injection and lifecycle [verified, same page].** A host module loads guest modules in a namespace; guests implement the namespace's Go interface and the host type-asserts the returned `interface{}`. Lifecycle, in order: `New` instantiates; JSON config is decoded into the instance; `Provision()` (if `caddy.Provisioner`) sets defaults and loads child modules; `Validate()` (if `caddy.Validator`) runs after `Provision()` and "should be a read-only function"; `Cleanup()` (if `caddy.CleanerUpper`) runs when the module is no longer needed. Old and new instances can overlap during config changes. Correction to the earlier draft and to recommendation 9: `Validate` runs after `Provision`, so Caddy does not give "validate before any side effects"; `Validate` is read-only, but provisioning has already happened. A lazysite design that wants side-effect-free validation must add a separate pre-provision `validate_config` step.

**Order.** The order of handlers in the route is the order in the config; no implicit global order. (Caddyfile directive order is a fixed, documented list, plus `order` override: a known pain point when the order matters for custom directives.)

**Isolation.** None at runtime (in-process); static type checking is the safety net.

**Failure modes [recalled].** Must rebuild the binary to add a module; Caddyfile directive ordering confusion.

**Take-away.** Module IDs in dotted namespaces; `Provision`/`Validate`/`Cleanup` lifecycle split (validate config without side effects); typed host-defined interfaces; ordering is explicit in config.

### 1.9 Hugo and Eleventy

- **Hugo modules [recalled].** Go-modules-based; a site imports modules that mount directories onto the virtual file system (`mounts: source, target`); later imports override earlier ones by path (layering). Conflicts resolved by "first match in mount order wins". Content-and-template composition, not code hooks. Failure mode: template shadowing by path, and silent override when two modules provide the same file.
- **Eleventy plugins [recalled].** A plugin is a function `(eleventyConfig, options)` called from `eleventy.config.js`, using a fixed config API (`addFilter`, `addShortcode`, `addCollection`, `addTransform`, events such as `eleventy.before`/`eleventy.after`). Close to Mojolicious. No manifest, order is call order, name collisions of filters win last silently. `eleventyConfig.versionCheck()` declares compatible Eleventy versions.

**Take-away.** Mount/overlay for static assets (templates, themes) with explicit precedence is easier to reason about than code override; version-check declaration is cheap.

### 1.10 nginx and Apache module phases

- **Apache ordering [verified: https://httpd.apache.org/docs/2.4/developer/hooks.html].** `ap_hook_x(fn, aszPre, aszSucc, order)`: `order` is `APR_HOOK_FIRST`, `APR_HOOK_MIDDLE` or `APR_HOOK_LAST` (modules sharing a value may run in any order relative to each other; the values are spaced so `APR_HOOK_FIRST-2` is possible); `APR_HOOK_REALLY_FIRST/LAST` are reserved for the hook exporter. `aszPre` is a NULL-terminated array of module names that must run before this module, `aszSucc` those that must run after. The docs do not use the words predecessors/successors, and state the sort is stable. So Apache gives coarse bucket plus named before/after constraints, and no numeric priority between modules.
- **nginx [recalled].** Request processing passes through fixed phases (post-read, server-rewrite, find-config, rewrite, access, try-files, content, log). A module registers a handler in a phase at config time (`ngx_http_module_t` postconfiguration). Filters form a chain (header filter, body filter) whose order is the link order at compile time. Modules are mostly compiled in (dynamic modules exist but must match the binary version exactly).
- **Apache httpd [recalled].** Hooks registered via `ap_hook_*` with `APR_HOOK_FIRST/MIDDLE/LAST` and explicit `aszPre`/`aszSucc` arrays (names of modules that must run before or after). `LoadModule` order in config. Phases: post_read_request, translate_name, check_access, check_authn, check_authz, type_checker, fixups, handler, log_transaction.

**Take-away.** A fixed phase list gives every module a defined place; ordering inside a phase is declarative (`before`/`after` names, Apache) rather than numeric. This is the best answer to priority wars: coarse phase plus relative constraints, with a hard error on cycles.

---

## 2. Comparison table

| System | Manifest | Deps/order | Injection | Migration | Uninstall | Isolation | Main failure |
|---|---|---|---|---|---|---|---|
| Odoo | `__manifest__.py` dict | `depends`, topo order | `_inherit`, xpath, hooks | per-version scripts | hook + record cleanup | none | override collisions, upgrade breakage |
| Mojolicious | none | call order | helpers, routes, closed hook set | none | remove line | none | silent helper collision |
| Drupal | `.info.yml` | `dependencies`, weight | hooks, events, services, plugins | `hook_update_N`, schema | refuses if in use | none | three mechanisms, weights |
| WordPress | comment header | none (alpha) | string actions/filters, priorities | none | uninstall hook | none | priority wars, hidden coupling |
| Plack | none | explicit builder order | middleware | n/a | n/a | none | order bugs, `$env` dumping |
| Dancer2 | config `plugins:` | load order | keywords, plugin-declared hooks | n/a | n/a | none | keyword collisions |
| Backstage | `package.json` block | typed DI graph | extension points, modules | per-plugin DB migrations | remove package | per-plugin DB | wiring boilerplate, version skew |
| VS Code | `package.json` | `extensionDependencies` | `contributes` + activation events | n/a | uninstall | separate process | `*` activation, conflicts |
| Caddy | Go registration | config order | namespaced interfaces | n/a | `Cleanup` | none | rebuild required |
| Hugo | `config` imports | mount order | file overlay | n/a | remove import | none | silent shadowing |
| nginx/Apache | build/config | phases + before/after | phase handlers, filter chains | n/a | n/a | none | order, binary compat |

### 2.1 Security and performance by system (all **[recalled]** unless marked)

Common baseline: with the exception of VS Code (separate process, no sandbox between extensions) and Backstage (per-plugin DB and a permission framework), in-process module systems give a bad module the full privileges of the host process: read secrets, write any file, open sockets, patch any function, exhaust CPU or memory, or crash the process. "Security" in these systems is mostly trust in the installer plus review, not enforcement.

| System | Permission / capability declaration | Sandboxing / least privilege | Input validation | Review / signing | What a bad module can do | Load-time cost and laziness | Per-request overhead | Budgets / profiling / caching contract |
|---|---|---|---|---|---|---|---|---|
| Odoo | Model access rules (`ir.model.access.csv`) and record rules declared in `data`; these govern users, not the module itself | None; module code is full Python in the server | ORM param binding; module-defined | Odoo Apps store review; OCA review; no code signing in the loader | Anything: raw SQL, `sudo()` bypasses access rules, read DB credentials, os access | Whole module Python imported and registry built at start; heavy (seconds to minutes with many modules); no lazy load | Each `_inherit` override adds a `super()` frame; deep chains slow hot methods | `--log-level`, profiler (`profiler` in 16+); ORM cache (`ormcache`) decorators with explicit invalidation |
| Mojolicious | None | None | Mojolicious::Validator, but opt-in per route | CPAN indexing, no signing of plugins | Anything; helpers and hooks can read every request | Plugin loaded at startup, eager | Each hook is a callback emit on every request in the subscribed phase; `around_*` nests closures | No budget; Devel::NYTProf externally; no cache contract |
| Drupal | `.permissions.yml` (user permissions), route `_permission` requirements; module itself unrestricted | None; `restrict access: true` marks dangerous user permissions | Form API, typed config schema, render sanitisation (`Xss::filter`); strong culture | Drupal Security Team advisories, covered-project status, composer package signatures not enforced by core | Anything: PHP, DB, file access; hooks alter every form | Hook implementations discovered and cached in a container/hook cache; container rebuilt on enable; modules loaded eagerly but services lazy (lazy services) | Hook dispatch is cached lookup; `hook_module_implements_alter` costs at rebuild only; events add dispatcher overhead per event | Render cache with cache tags, contexts and max-age: an explicit caching contract on every render array; Webprofiler; no per-hook budget |
| WordPress | None (roles/capabilities govern users only) | None | `sanitize_*`, `esc_*`, nonces: by convention, frequently omitted | Plugin directory review, malware scans; no signing | Anything incl. filesystem write, remote code; a leading source of site compromises via vulnerable plugins | All active plugins `require`d on every request (no lazy loading); a major cost driver | Every `apply_filters` iterates all callbacks; thousands of hook calls per page | Query Monitor profiles per hook; object cache and transients by convention, no contract |
| Plack / Dancer2 | None | None | Per-app | CPAN | Anything; middleware sees every request and response, including cookies and tokens | Middleware stack built once at start | One closure call per middleware per request; ordering visible | Plack::Middleware::Debug / NYTProf; no budgets |
| Backstage | Permission framework (policies, per-plugin permissions); service refs act as declared dependencies; plugins get only services they request | Per-plugin DB namespace; still same Node process, so no hard isolation | Zod/OpenAPI schemas in newer plugins | npm provenance/audit; no plugin signing in the framework | Anything in-process; plugin DB separation limits accidental, not malicious access | Backend plugins initialised in dependency order at start | Each plugin has its own router; middleware per plugin | Metrics via OpenTelemetry; caching service provided as a core service |
| VS Code **[activation events fetched]** | `capabilities` (untrusted workspace and virtual workspace support) declared in manifest; Workspace Trust restricts what runs in untrusted folders | Separate extension-host process, so a crash or hang does not take down the editor; still full user privileges (fs, network, spawn); no per-extension sandbox | Settings schema (JSON Schema) for `contributes.configuration` | Marketplace publisher verification, malware scanning, optional signature verification of VSIX | Read and write any user file, exfiltrate, run commands | Lazy: `activate()` only when a declared activation event fires; `*` discouraged; `onStartupFinished` avoids slowing startup **[fetched]** | Contribution lookup is data, no code runs until needed | Built-in "Running Extensions" view shows activation time; startup performance profiling; extensions can be reported as slow |
| Caddy | None in-process | None; Go compiled in; `xcaddy` builds are the trust boundary | `Validate()` hook plus JSON decoding into typed structs | Go module checksum database, build-time choice of modules | Anything in-process | Compiled in; `Provision` at config load; no lazy | Direct function calls via interfaces, very low | Metrics module (Prometheus); profiling via pprof |
| Hugo / Eleventy | None | None; Eleventy plugins are arbitrary Node, Hugo modules are templates/data (Go templates are sandboxed-ish, no fs write) | n/a | Go module checksums (Hugo); npm | Eleventy: arbitrary code at build time; Hugo: content/template injection | Build-time only | Build-time only; no request path | `hugo --templateMetrics`; Eleventy benchmark option |
| nginx / Apache | `LoadModule`/build-time only; Apache per-directory directives restrict who can configure | Process user privileges; Apache `suexec`; seccomp optional | Per-module parsing | Distribution packages; dynamic modules must match binary version | A C module can corrupt memory and crash or compromise all workers | Loaded at start; nginx modules compiled in or dynamic | Phase handlers run on every request in their phase; filter chain cost per byte; designed to be O(handlers) with tiny constant | Per-phase accounting via tools (`perf`, access-log timings); no declared budgets |

Observations that matter for the spec:

- **Nobody enforces least privilege on in-process modules.** What exists is declaration for *users* (Odoo access CSV, Drupal permissions) rather than for *modules*. VS Code's `capabilities` and Backstage's service dependencies are the nearest to module-level declaration, and neither is a sandbox. In Perl there is no practical in-process sandbox (`Safe` is documented as unsafe for untrusted code), so enforcement is declaration, static lint, runtime audit hooks on the context object, and conformance tests. Real isolation would need a separate process.
- **Performance failures are about eager loading and per-request fan-out.** WordPress loads everything every request and calls every filter callback; VS Code's lazy activation and Drupal's cached hook maps and cache tags are the successful responses. Only Drupal has an explicit caching contract on outputs; only VS Code surfaces per-extension activation cost to users.
- **No system has declared per-hook latency budgets.** This is a gap and an opportunity: a spec for agent-authored modules can add budgets because the registry already enumerates every hook.

---

## 3. What makes a module system reliably authorable by AI agents

The failure profile of an agent author differs from a human's. An agent has no tacit knowledge, reads docs at the start of a task, and tends to produce plausible code that matches the *shape* of examples. It does not reliably notice what it has not been told about. Each point below is a way to move correctness from "agent remembers" to "machine checks".

1. **Declarative manifest validated by a schema.** Everything the host needs to know before running code (id, version, core compatibility, dependencies, contributed routes/hooks/config/permissions) lives in one file with a JSON Schema. The agent's first feedback is a validator error with a path and a message, not a runtime stack trace. VS Code, Drupal and Odoo all show manifest-first working at scale.
2. **Closed, enumerated, documented injection points, with the registry generated from code.** The list of hooks is a data structure in core (name, phase, signature, return contract, ordering semantics, example). Docs, JSON Schema enumerations, the generator and the lint all derive from it, so they cannot drift. WordPress is the counter-example: names are grep-only strings.
3. **Typed contracts per hook.** Each hook declares input and output shape (a schema, or a Perl structure definition checked at dispatch in dev/test mode). Filters must return the declared type; violations fail loudly in test mode. This stops "returns undef, breaks something three modules later".
4. **Module skeleton/generator.** A command creates the directory with manifest, one handler stub per chosen hook, a test file and a README stub. Agents extend a correct skeleton far more reliably than they write from scratch; this is also the mechanism by which conventions are enforced without the agent having to remember them.
5. **Conformance tests every module must pass.** A shared suite, run against any module directory: manifest validates; dependencies resolvable and acyclic; declared hooks exist and handlers have matching signatures; no undeclared hooks used; load/enable/disable/uninstall round-trips leave no residue; handlers do not touch forbidden namespaces. Drupal Kernel tests with an explicit enabled-module list are the closest precedent.
6. **Small modules, one responsibility.** A module that fits in an agent's context entirely (manifest, handlers, tests) can be reviewed and regenerated whole. Odoo's `auto_install` "glue module" pattern gives a way to express cross-module features without making either module know the other.
7. **Explicit capability/permission declarations.** The manifest lists what the module may do (read config keys, write to named storage, register routes under a prefix, call network, spawn processes). The host enforces or at least audits. This is also what makes review of agent-written modules tractable: the reviewer reads a short list, not all the code. Backstage service refs and VS Code `capabilities` are precedents.
8. **No reaching into core internals, enforced by lint.** The module API is a defined set of Perl packages (the "public surface"). A static check (PPI-based or a simple `use`/fully-qualified-call scan) fails any module that calls a package outside the surface. Without enforcement agents will happily call whatever function they see in grepped core code, which recreates Odoo-style coupling and breaks on the next core refactor.
9. **Examples per hook.** Every registry entry carries a worked example that is itself a test (doc-test). Agents copy examples; making them executable guarantees they are correct and current.
10. **Golden tests.** For modules that transform output (content processing, rendering, API responses), record expected output as files and diff. Agents can update goldens deliberately but a changed golden shows in review. Also use golden tests of the *registry* itself, so adding or changing a hook shows as a reviewable diff of the generated reference.

11. **Security made enforceable (all modules).**
    - Declared capabilities in the manifest (network hosts, filesystem roots, shell/exec, secrets by name, DB namespace, routes by prefix, permissions defined and required). Checked at load: a capability not declared is not granted through the context object; the loader refuses a manifest requesting capabilities outside a configured site allowlist.
    - The context object is the only path to I/O (file, HTTP, DB, mail, exec), so every capability use is checked and loggable. Lint rejects direct `open`, `system`, backticks, `LWP`/`HTTP::Tiny`, `eval` of strings, `require` of computed names, `local %ENV` writes, and `no strict`/`no warnings` in modules unless the capability is declared.
    - Mandatory security conformance tests: routes require a declared permission or are explicitly `public: true`; every state-changing route enforces CSRF/method rules defined by core; inputs pass the declared schema (hostile-input fixtures: path traversal, oversized body, header injection, markup injection, SQL metacharacters); output escaping goldens; no secrets in logs (a canary secret is injected during tests and must not appear in captured logs or responses); uninstall removes declared data.
    - Provenance: manifest carries a content hash of the module tree; the loader can pin hashes for production. Signing infrastructure is a decision for the owner (see open points).
    - Honest limit: in-process Perl cannot contain a malicious module. The spec must state the trust model (modules are trusted code from reviewed sources) so agents and reviewers do not assume a sandbox.
12. **Performance made enforceable (all modules).**
    - Lazy activation declared in the manifest, VS Code style: a module lists the routes, hook names, content types or CLI commands that activate it; its Perl is not `require`d until one fires. Manifest-only data (routes, config schema) is read at start without loading code.
    - Per-hook latency budgets in the hook registry (for example a tight budget for per-request pipeline filters, a looser one for background events). Budget values are a design choice and are not derived here. Dev/test mode measures each handler and fails the conformance run if the budget is exceeded on the module's own fixtures; production mode samples and logs breaches rather than aborting.
    - Bench in the module test kit: a standard `bench` target that runs each hook handler N times on the golden fixtures and reports mean/p95 and allocations (Perl: `Benchmark`/`Time::HiRes`), and compares against a stored baseline so regression shows in review. Must be cheap to run on a shared dev host.
    - Declared caching contract per hook that produces output (Drupal cache tags/max-age model): the module states what the output depends on (keys, content mtimes, config) and when it is invalidated; core caches accordingly, and a test varies each declared key and asserts output changes, and that undeclared variation does not.
    - Lint against slow patterns in hot hooks: blocking network or shell calls in per-request filters, unbounded loops over the full content tree, regex compiled per call, reading files without the context cache. Hot-path hooks are flagged in the registry so the lint knows where it applies.
    - Dispatch cost is reduced structurally: the handler list per hook is resolved once at start from manifests (sorted, constraint-checked), so per-request dispatch is an array iteration with no discovery, and a hook with zero handlers costs one empty-array check.

### 3.1 Explicit injection points versus "override anything"

| Criterion | Explicit points (hooks/events/contributes) | Override anything (`_inherit`, xpath, monkeypatch, `around` on core methods) |
|---|---|---|
| Discoverability for an agent | Finite list; agent reads it all | Unbounded; agent must read core to know what can be changed |
| Validation | Manifest and signature checkable statically | Only by running the whole system |
| Collision detection | Two handlers at one point: ordering rule applies; detectable | Two overrides of one method: last one wins or chain depends on `super()` discipline |
| Upgrade stability | Hook contract is versioned; core internals free to move | Any internal change can break any module |
| Expressiveness | Limited to what core anticipated | Unlimited |
| Failure type | "No hook for what I need" (a visible, early stop) | Plausible code that works until it silently does not |
| Review | Short, declared surface | Must understand core to judge effect |

Weighing: for agents the dominant risk is silent wrongness, not missing expressiveness. A missing hook produces an explicit gap which a human decides to fill by adding a hook to core (small, typed, documented, reviewed); an override produces working-looking code that couples to internals. Recommendation: explicit points only, with a defined route for requesting new ones, and a small number of *replaceable service slots* (see below) for the cases where whole-behaviour replacement is legitimate. Do not provide method-level inheritance or modifiers on core packages.

The Odoo features worth keeping despite this are not the inheritance: they are the manifest, `depends`/`auto_install`, hooks, per-version migrations, and `noupdate`-style data ownership rules.

---

## 4. Recommended pattern set for lazysite (Perl)

Reasons and costs given for each. Names are proposals.

1. **`module.yml` (or `.json`) manifest with a JSON Schema in core.** Fields: `id` (dotted, namespaced), `version`, `core` (compatible range), `depends` (ids with ranges), `auto_install`, `provides` (service slots), `contributes` (routes, hooks, config schema, permissions, CLI commands, content types), `capabilities`, `migrations` directory, `tests`. Reason: agents get immediate validated feedback; the host reads it without loading code (VS Code, Drupal). Cost: a schema to maintain and evolve; version it.
2. **Topological load with deterministic tiebreak (id order), cycles and missing deps are hard errors.** Reason: removes load-order ambiguity (Odoo, Drupal weights). Cost: modules must declare real dependencies (which is the point; conformance Kernel-style tests catch undeclared ones by enabling only declared deps).
3. **Fixed phases plus relative `before`/`after` constraints, never numeric priority.** Request pipeline phases (e.g. read, route, authn, authz, content, render, respond, log) modelled on Apache/nginx and Plack's explicit stack. Reason: ends priority wars (WordPress). Cost: cycle detection and a phase list that must be designed carefully once.
4. **Hook registry generated from code: one Perl data file per hook (name, kind event/filter, phase, argument and return schema, example), with docs, JSON Schema enums, generator stubs and lint derived from it.** Kinds: *event* (fire-and-forget, errors isolated and logged), *filter* (value in, same-typed value out, validated in test mode), *around* (Plack/Mojolicious-style `$next`, only in pipeline phases). Reason: the closed enumerated typed point set is the core of agent reliability. Cost: core authors must register every new point; that is intended friction.
5. **Contribution slots as data, not code.** Routes (with prefix ownership), config keys (with schema, Drupal-style), permissions, CLI/manager UI entries, content-type definitions are declared in the manifest; code only supplies handlers bound by id (VS Code). Reason: static checking, collision detection at load time (two modules claiming the same route is a startup error, not a runtime surprise). Cost: some dynamic registrations need an escape hatch hook.
6. **Replaceable service slots (Backstage/Caddy-style) instead of inheritance.** Core defines a handful of named interfaces (storage, auth provider, mailer, payment gateway, renderer); a module declares `provides: auth.provider/oidc`; configuration chooses which is active; required methods are checked at load (Role::Tiny `requires` as the contract). Reason: covers the legitimate whole-behaviour replacement need (auth, payments, Odoo integration) without method overriding. Cost: interface design effort up front.
7. **Perl contract mechanism: Role::Tiny (or plain interface checks) for slot interfaces; no `around` modifiers on core packages; module code receives a context object (`$ctx`) as the only handle on core.** Reason: the context object is the "public surface" that lint can enforce; roles give compile-time conflict errors. Cost: a context API must be designed and held stable; `$ctx` must not become a god object (keep it as a small set of named services, Backstage-style `deps`).
8. **Lint boundary on core internals.** Static scan (PPI or regex-level) rejecting calls into non-public core packages and direct `%ENV`/filesystem access outside declared capabilities; run in the conformance suite and CI. Reason: only enforcement works on agent output. Cost: false positives in odd Perl idioms; needs an allowlist and maintenance.
9. **Lifecycle: `install`, `enable`, `disable`, `upgrade`, `uninstall`, with per-version migration scripts (`migrations/<version>/up.pl`, optional `down`), recorded module state and version in core storage.** `validate` and `provision` split (Caddy) so config checks have no side effects. Migration phases borrow Odoo's verified `pre`/`post`/`end` split with lexical ordering within a phase. Uninstall refuses if dependents are enabled (Drupal, **[recalled]**) and must remove all declared data. Because Caddy's `Validate` runs after `Provision` (verified), lazysite needs its own side-effect-free `validate_config` step before provisioning. Reason: Odoo/Drupal lifecycle experience; testable round trips. Cost: migration discipline and a state store.
10. **Conformance suite (`prove`-based, shipped by core) run over any module directory**, covering manifest schema, dependency resolution, hook signature, forbidden-package lint, lifecycle round trip, and doc-tested hook examples; plus golden-file helpers for rendering modules. Reason: the single biggest lever for agent output quality; gives an unambiguous "done" criterion. Cost: suite must be fast and stay in sync with the registry (derive it from the registry).
11. **Generator (`lazysite module new <id> --hooks a,b`) producing manifest, stubs, tests and a short module README.** Reason: agents start from a passing skeleton. Cost: templates to maintain; test the generator itself in CI.
12. **Small module rule and `auto_install` glue modules.** Guideline in the spec: one responsibility, a size budget (estimate: a handful of handlers; the exact limit is a design choice, not derived here), cross-feature integration through glue modules that depend on both. Reason: keeps a module within one agent context and avoids hidden coupling. Cost: more modules and more manifests.
13. **Capability declarations, audited at load and surfaced in the manager UI.** Network, filesystem paths, shell, secrets, DB namespace. Enforcement in Perl is advisory in-process (no real sandbox); real isolation would need a separate process, which is out of scope unless the owner wants untrusted third-party modules. Reason: reviewability for agent-written modules. Cost: advisory only; say so in the spec so nobody assumes a sandbox.
14. **Dev-mode runtime checks**: filter return-type validation, hook-name typos fail fast, per-handler timing and error isolation for events. Reason: converts silent errors into test failures. Cost: small overhead, off in production.
15. **Security gate in the conformance suite and loader**: capability declaration checked at load against a site allowlist; context object as sole I/O path (audit log of capability use); unsafe-pattern lint; hostile-input and canary-secret tests; permission-or-explicit-public on every route; manifest tree hash recorded (pin optional). Reason: converts the trust model into checks an agent can run and a reviewer can read. Cost: advisory only in-process; allowlist and lint maintenance; hostile fixtures need curating.
16. **Performance gate**: lazy activation events in the manifest (modules load on first matching route/hook/command), handler lists resolved once at start, per-hook latency budgets in the registry (values to be set by the owner), a `bench` target in the module test kit with stored baselines, declared and tested cache dependencies for output-producing hooks, and a slow-pattern lint on hot hooks. Reason: WordPress shows the cost of eager load plus unbounded filter fan-out; VS Code and Drupal show the remedies. Cost: activation-event bookkeeping, benchmark fixtures, and noise in timing tests on a shared, thermally limited host (use relative comparisons to a baseline, not absolute thresholds, and run single-threaded at low priority).
17. **Do not adopt**: Odoo-style `_inherit`/xpath override, WordPress-style string-named untyped filters with numeric priority, Module::Pluggable-style discovery as the contract (use it, if at all, only to locate module directories), Drupal-style multiple overlapping mechanisms. Reason: each is a documented source of the failure modes in section 1.

### Open points for the owner (not decided here)

- Signing and provenance policy (hash pinning only, or signed modules), and the numeric latency budgets per hook.
- Whether any module may ever be untrusted (changes how far capability enforcement must go).
- Manifest format: YAML is friendlier to write but needs a parser dependency; JSON has the strongest schema tooling. Not verified which parsers lazysite already ships.
- How the existing features (forms, payments, WebDAV, MCP, Odoo integration) map to slots versus modules: that depends on the code study in the other assessment reports.

## Sources and verification status

Verified against official docs (fetched):
- Odoo 18 module reference: https://www.odoo.com/documentation/18.0/developer/reference/backend/module.html
- Odoo 18 upgrade scripts: https://www.odoo.com/documentation/18.0/developer/reference/upgrades/upgrade_scripts.html
- Mojolicious::Plugin: https://docs.mojolicious.org/Mojolicious/Plugin
- Mojolicious hooks: https://docs.mojolicious.org/Mojolicious
- VS Code activation events: https://code.visualstudio.com/api/references/activation-events
- Backstage extension points: https://backstage.io/docs/backend-system/architecture/extension-points/
- Caddy extending: https://caddyserver.com/docs/extending-caddy
- Apache hooks: https://httpd.apache.org/docs/2.4/developer/hooks.html
- Role::Tiny: https://metacpan.org/pod/Role::Tiny
- Drupal hooks: https://www.drupal.org/docs/develop/creating-modules/understanding-hooks
- Drupal config schema: https://www.drupal.org/docs/drupal-apis/configuration-api/configuration-schemametadata

Still **[recalled]** (no primary-source check): Odoo `_inherit`/xpath details, registry load tie-breaks, ORM auto-columns; Drupal `.info.yml` keys, `hook_update_N`, event priorities, uninstall refusal; Backstage `registerInit` deps semantics and `package.json` block; WordPress, Plack, Dancer2, Hugo, Eleventy, nginx; all security and performance table cells in section 2.1; Module::Pluggable.
