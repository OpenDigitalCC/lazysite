# lazysite architecture map (current code)

Read-only study of `/srv/projects/lazysite/` at the working tree as found on 2026-12-11. Sizes are `wc -l` counts of git-tracked files (script `tmp/arch-sizes.pl`), excluding `t/`, `tmp/`, `dist/`, `cover_db*`, `debian/`, `docs/`. Duplicate analysis: `tmp/arch-dups.pl` (output in `arch-dups.out`). Items marked "not verified" are inferred.

## Summary

1. About 214k lines of tracked code and content outside tests: `lib/Lazysite` 68.9k (113 files), `starter/` 50.3k (content, themes, manager pages), `tools/` 43.9k, top-level `.pl` surfaces and `install.pl` 27.9k, `lazysite-processor/` parts 15.4k, extensions (odoo, payments, stats, form-handler and others) about 31k.
2. There are 11 top-level CGI surfaces plus a pool/daemon layer. Each is a standalone script with its own bootstrap, auth handling, JSON/HTTP output and error shape. They share a library layer, but the shared layer is a flat set of modules with package globals, not a kernel.
3. The render path (`lazysite-processor.pl` + 21 "parts") is deliberately module-free (ADR 0001): parts are `package main`, loaded by absolute path, so every library concept the manager side has (identity, ACL, config, security headers, trusted proxy, address sets) exists twice, once in `Lazysite::*` and once as a hand-synchronised copy in the processor, held together by lint tests (`t/lint/37`, `42`, `215`).
4. The manager API is a 235-reference `if/elsif` chain over `$action` (`lazysite-manager-api.pl:1657` onward) shadowed by a declarative table (`ControlApi/Actions.pm`, 206 action entries) whose header admits "there is no dispatch table" and that a lint keeps the two equal. MCP (`lazysite-mcp.pl`) has a real table (`%TOOLS`, 108 tools, line 701) but re-implements the same gates in its own `tools/call` path (lines 5113-5472).
5. An extension/hook system already exists and is the closest thing to a module system: `extensions/*.pl` descriptors (`--describe`), `owns.hooks`, a hook index (`lazysite/extensions.index.json`), 14 hook kinds, a `requires` graph (`Extensions/Hooks.pm:78`). It covers Odoo, payments, OIDC, data, stats, forms and others, but core features (auth, mail, handlers, notify, git, domains, backups) are not modules and core still has surface scripts for extension endpoints (`lazysite-odoo.pl`, `lazysite-pay.pl`, `lazysite-data.pl`, `lazysite-oidc.pl`).
6. Configuration is one flat file, `lazysite/lazysite.conf`, read by at least 14 independent parsers (section 4.3); no shared config object.
7. Security checks are only partly centralised: capability and path rules live in `Manager::Common`/`Auth::Acl`, but the processor, DAV, MCP, manager API and each extension endpoint carry their own copies of the trust gate, address resolution, CSRF handling, rate limiting and path confinement (section 6).
8. Privilege boundary: one root-owned launcher per pool/daemon drops to the site user; everything else runs as the site user with group-writable setgid state (`lazysite/auth` is 02770). There is no separation between the render path, the manager and the credential store at the process level except the optional `LAZYSITE_USERS_TOOL` subprocess.
9. Per-request cost is dominated by Perl compilation under plain CGI: manager API eagerly compiles about 13.7k lines of library plus its own 3.9k; MCP the same plus 5.5k of its own. Measured baseline on ai-dev: render cache hit 88.8 ms, render miss 111.2 ms (`dist/config/bench-baseline.json`).
10. Largest structural problems for a rewrite are listed under "What feels clumsy, with evidence".

---

## 1. Entry points and surfaces

### 1.1 Top-level surfaces (all `/cgi-bin/` scripts, installed beside the docroot)

| Script | Lines | Serves | Invoked as | Loads (eager `use`; lazy `require` in brackets) |
|---|---|---|---|---|
| `lazysite-processor.pl` | 2588 | Every page request, static fallbacks, registries (sitemap, feeds, llms.txt), `/.well-known/*`, error pages | CGI; or FastCGI pool worker (`FCGI`, optionally `FCGI::ProcManager`) at lines 730-761; also `--page-set` CLI mode (724) and `--describe` (91) | No `Lazysite::*` except optional `Lazysite::Timing` (BEGIN, 13-35). Template, Text::MultiMarkdown, JSON::PP. 21 parts via `require $file` (63-66). Lazy: `_lazy_lib` (2139) for Fetch, Data::*, Extensions, Auth::Session/Identity, BadUrl, Maintenance, WarmFork::Wire |
| `lazysite-manager-api.pl` | 3867 | The control API: file ops, themes, layouts, users, config, domains, backups, data, forms, connectors; used by the manager UI (cookie) and agents (token) | CGI behind `lazysite-auth.pl`; in the one-rule pool relayed to a child with identity passed as a value (`front-door.pm:891-896`) | Timing, Json, Util, Paths, Audit, Capabilities, ControlApi::Actions, BadUrl, Auth::{Settings,Identity,Acl,Session,Verify}, Manager::Common, Manager::Csrf, Manager::Lazy, Extensions::Declared (lines 28-149). About 30 Manager modules compiled on demand via `Manager::Lazy` (81-110) |
| `lazysite-mcp.pl` | 5475 | Remote MCP server (JSON-RPC over POST), 108 tools | CGI, bearer token | Timing, Json, Util, Paths, Audit, Capabilities, Auth::{OAuth,Verify,Acl}, Lang, Validate, ControlApi::Actions, Extensions::Declared, Manager::Lazy (lines 34-79); lazy: Handlers, Manager::*, Notify, Outbox, Private |
| `lazysite-dav.pl` | 2880 | WebDAV (`/dav/`), content and layout files | CGI, Basic auth | Timing, Util, Paths, Audit, Auth::{Acl,Credential,Settings}, Private (45-52); lazy: Manager::{Common,Nav,Themes,Files,Briefs}, Handlers, Git, Aliases, Auth::DomainAccess |
| `lazysite-auth.pl` | 1876 | Login, logout, claim, passkey, token exchange/rotate, forgot, unsubscribe, session; also the wrapper that verifies the cookie, sets `X-Remote-*` and `exec`s the processor (1491-1515) | CGI (dispatch at 274-308) | Timing, Util, Auth::{Session,Credential,Settings,Verify,Identity,LoginRate}, Paths, Audit, I18n; lazy: BadUrl, Passkey, Crypto, Manager::{Sessions,StartPage}, Notify, Unsubscribe, Handlers, Extensions |
| `lazysite-data.pl` | 508 | Data-extension read/write endpoint for tables | CGI direct (not wrapped) | Timing; everything else lazy (Paths, Auth::Session/Identity/Settings, Maintenance, Data::Tables, Manager::Data/Extensions) |
| `lazysite-front.pl` | 142 | One-rule front door for CGI deployments: routes by `Lazysite::FrontDoor::route`, then `exec`s auth wrapper or surface | CGI | FrontDoor, SecurityHeaders |
| `lazysite-odoo.pl` | 1396 | Odoo extension browser endpoint (basket, sign-in, uploads) | CGI, or warm-fork child (`Lazysite::WarmFork`) | Almost all lazy; Timing at top; Extensions, Endpoint, Odoo::* (line 95-1053) |
| `lazysite-pay.pl` | 601 | Payments endpoint (start, status, webhook, csrf) | CGI | All lazy: Extensions, Manager::Common, Hooks, Endpoint, Auth::Session, Payments::*, Egress, Odoo::Visitor/Session, Notify |
| `lazysite-oauth.pl` | 292 | OAuth 2.1 authorisation server for MCP | CGI | Util, Paths, Audit, Auth::OAuth |
| `lazysite-oidc.pl` | 217 | OIDC sign-in endpoint (extension) | CGI | all lazy: Endpoint, Manager::Extensions, Auth::Session, Ext::OIDC |
| `install.pl` | 4116 | Installer, upgrader, classification and provenance of files | CLI, root or site user | Core modules only (File::*, Digest::SHA, JSON::PP); loads no `Lazysite::*` by design (SM767, per `Extensions.pm:19`) |

Extension CGIs named `form-handler.pl` (2259) and `payment-demo.pl` (301) are linked into cgi-bin and routed by name (`front-door.pm:178`).

### 1.2 Daemons, launchers and servers (`tools/`)

| File | Lines | Role | Invocation |
|---|---|---|---|
| `tools/lazysite-pool.pl` | 503 | Per-site FastCGI pool launcher: binds unix socket, chowns, drops to site user, puts socket on fd 0 and execs the site's own `lazysite-processor.pl` | systemd `lazysite@.service` (`ExecStart` line 50), root until drop |
| `tools/lazysited.pl` | 168 | Persistent runtime: thin start-up; drops privileges (`_drop_privileges`, 156), then `Lazysite::Daemon::Supervisor::run` | systemd `lazysited@.service`; exits at once when the daemon extension is disabled (46-65, 130-144) |
| `lib/Lazysite/Daemon/Supervisor.pm` | 1155 | Supervises services declared by extensions (`services` hook), the Scheduler, Jobs | child of lazysited |
| `lib/Lazysite/WarmFork.pm` + `WarmFork/Wire.pm` | 417 + 172 | Warm-fork parent compiling an endpoint once, fork per request over a unix socket | a lazysited service; the pool worker calls it via `_front_warm` (`front-door.pm:672`) |
| `tools/lazysite-server.pl` | 1586 | Development HTTP server (not for production); can start a pool with `--pool` | CLI, `IO::Socket::INET`, forks a CGI child per request |
| `tools/lazysite-cli.pl` | 2368 | The `lazysite` operator CLI (site, pool, deploy sub-commands) | CLI, loads `Lazysite::Paths` only (1859) |
| `tools/lazysite-users.pl` | 7207 | The user/group/capability tool. Also an `--api` JSON subprocess (`Manager::Common::_users_tool_run`, line 217) | CLI + subprocess |
| `tools/lazysite-check.pl` | 6744 | `lazysite check`: diagnostic, reads nearly every store | CLI |
| `tools/lazysite-hestia-domain.pl` | 5293 | Hestia control-panel integration | CLI, root |
| `tools/lazysite-acl.pl`, `-handlers.pl`, `-domains.pl`, `-site.pl`, `-validate.pl`, `-compliance.pl`, `-bundle-apply.pl`, `-site-create.pl`, `-site-move.pl`, `-apache-vhost.pl`, `-nginx-vhost.pl`, `-fix-perms.pl` | 744, 274, 219, 113, 129, 468, 160, 337, 534, 373, 377, 60 | Thin CLIs over `Lazysite::Manager::*` / `Handlers` / `Validate` | CLI |
| `installers/docker/lazysite-sites`, `-spawn`, `-waker`, `entrypoint.sh` | 558, 451, 292, 1167 | Container supervisor and per-site pool spawner | Docker |
| `installers/hestia/*.sh` | about 6k total | Hestia templates and deploy scripts | root |

`tools/` also holds about 25k lines of release, gate, bench, coverage and test tooling (not engine runtime).

### 1.3 Extensions (`extensions/`)

`extensions/*.pl` are descriptor scripts (answer `--describe`, `--action`, `--scan`) and some are standalone CGIs/CLIs. Larger ones carry a payload library under `extensions/<name>/lib`:

- `odoo.pl` 710 + `odoo/lib` 12.3k lines (`Lazysite/Odoo.pm` alone is 4362).
- `payments.pl` 305 + `payments/lib` 3.3k lines.
- `oidc.pl` 161 + `oidc/lib` 718; `app-offline`.
- Single-file: `stats.pl` 3878, `form-handler.pl` 2259, `form-smtp.pl` 914, `git-sync.pl` 808, `audit.pl` 733, `pandoc.pl` 730, `data.pl` 244, `content-history.pl` 240, `daemon.pl` 219, `notify-xmpp.pl` 178, others under 110.

---

## 2. Shared library layer

`lib/Lazysite/**` is 68.9k lines in 113 files; `lazysite-processor/*.pm` is 15.4k in 21 files. Grouping by responsibility:

### 2.1 Config, paths, stores
- `Paths.pm` 351: `lazysite_dir`, `site_path`, `canonical_docroot`, `find_processor` (`Paths.pm:44-329`). The processor has its own copy `_lazysite_dir_for` (`lazysite-processor.pl:135`), pinned by `t/lint/37`.
- `Stores.pm` 283: catalogue of directories under `lazysite/`, each classified store or not (51-265).
- `Util.pm` 1367 and `Manager/Common.pm` 3101: both are catch-all (logging, config text, service flags, address resolution, request context globals, path validation, JSON response). Not shared with the processor.
- `Secrets.pm`, `Crypto.pm`, `Json.pm`, `Timing.pm`, `Lifecycle.pm`.

### 2.2 Auth, identity, ACL
- `Auth/Session.pm` 1121 (cookie verify, `request_session`, CSRF token), `Auth/Identity.pm` 416 (reads proxy or cookie identity, writes env), `Auth/Settings.pm` 1378 (users, groups, capabilities, grants), `Auth/Acl.pm` 1331 (path ACLs), `Auth/Verify.pm` 323, `Auth/Credential.pm` 175, `Auth/LoginRate.pm`, `Auth/OAuth.pm`, `Auth/Passkey.pm`, `Auth/Address{Profiles,Refs,Scope,Audit}.pm`, `Auth/GroupRefs.pm`, `Auth/DomainAccess.pm`.
- Processor copies: `lazysite-processor/auth.pm` 661, `acl.pm` 1161, `request.pm` 410 (`_acl_entry_for` acl.pm:171 vs Acl.pm:501; `_group_closure` acl.pm:1050 vs Settings.pm:218; `_trusted_proxy_default`, `_address_in_set`, `_packed_address`, `_text_address` in request.pm:114-169 vs Util.pm:666-757 - byte-identical bodies per `arch-dups.out`).

### 2.3 Rendering pipeline (processor parts, all `package main`)
`pipeline.pm` 1308 (process_md, process_url, sanitise_uri, confine_content_root), `render.pm` 716 (render_content, TT stash), `layout.pm` 1379 (layout and theme resolve, admin bar), `sources.pm` 1442 (site vars, page sources, `db:`/`scan:`), `registries.pm` 1690 (sitemap, feeds, llms.txt), `output.pm` 1035 (output_page, security headers), `include.pm`, `components.pm`, `front-matter.pm`, `forms.pm`, `oembed.pm`, `remap.pm`, `ct-cache.pm`, `gates.pm`, `access-log.pm`, `app.pm`, `extensions.pm`, `front-door.pm`, `request.pm`, `auth.pm`, `acl.pm`.
Library-side: `Validate.pm` (page validation, also used by MCP), `Lang.pm`, `I18n.pm`, `StaticVersion.pm`, `Fetch.pm` (remote fetch with SSRF guard), `Aliases.pm`, `Remap.pm`, `DomainRewrites.pm`, `Paging.pm`.

### 2.4 Storage and data
- `Data/*` (13 modules, about 4.5k lines): descriptors, SQLite, tables, schema, export, wizard, row history, schedule. Used by the processor lazily and by Manager::Data.
- `Handlers.pm` 3254 (form handlers, bindings, schedule; one reader/writer of `handlers.conf`, `schedule.conf`), `FormVerify.pm`, `FormMail.pm`, `Private.pm` (private content store), `ProtectedHistory.pm`, `Git.pm`, `PageCopy.pm`.

### 2.5 Mail and notify
`Notify.pm` 1609, `Outbox.pm` 1666 (notification outbox and ledger), `Mail.pm` 134, `EmailCheck.pm` 622, `Unsubscribe.pm`, `WebPush.pm`.

### 2.6 HTTP / egress / headers
`Egress.pm` 188 (who may cause outbound requests), `Fetch.pm` 103, `SecurityHeaders.pm` 419 (processor has a pinned copy `_security_headers`, output.pm:631, and `_csp_mode` output.pm:711 vs SecurityHeaders.pm:103), `Endpoint.pm` 337 (request kit for extension endpoints), `AccessLog.pm`, `BadUrl.pm` 609, `Maintenance.pm`.

### 2.7 Manager (API action implementations), 33 modules about 25k lines
`Manager/Files.pm` 4222, `Common.pm` 3101, `Themes.pm` 2804, `Extensions.pm` 2548, `Domains.pm` 2134, `Data.pm` 1832, `Backups.pm` 1344, `Layouts.pm` 1214, `Connectors.pm` 1121, `SitePackage.pm` 1069, plus Users, Config, Account, AuditTrail, Sessions, Groups, Services, Nav, Upload and others. Loaded lazily through `Manager::Lazy` (`lazysite-manager-api.pl:81`, `lazysite-mcp.pl:60`).

### 2.8 Capability model / API declaration
`Capabilities.pm` 1349 (capability map, `describe`, `whoami_grant`), `ControlApi/Actions.pm` 1391 (the `%GATE` capability table and `%ACTION` declaration, 206 entries), `Manager/Describe.pm`.

### 2.9 Extension framework
`Extensions.pm` 248 (locating scripts/payload libs), `Extensions/Hooks.pm` 1544 (hook kinds, validation, index, `call_hook`), `Extensions/Declared.pm` 218 (mirrors extension-declared capabilities and actions into core tables at start-up, `manager-api.pl:148`, `mcp.pl:96`), `Extensions/Owns.pm` 213.

### 2.10 Daemon
`Daemon/Supervisor.pm` 1155, `Daemon/Service/Scheduler.pm` 510, `Daemon/Jobs.pm` 451, `WarmFork.pm`, `WarmFork/Wire.pm`.

### 2.11 Shared versus single-surface

Genuinely shared (three or more surfaces): `Timing`, `Util`, `Paths`, `Audit`, `Json`, `Auth::Session`, `Auth::Settings`, `Auth::Acl`, `Auth::Verify`, `Capabilities`, `ControlApi::Actions`, `Extensions*`, `Manager::Common` (manager-api, MCP, DAV, `lazysite-users.pl`, tools).

Used by one surface only:
- `Manager::Csrf` (manager API only; every other endpoint implements its own, see 6.2).
- `Auth::Passkey`, `Auth::LoginRate`, `Unsubscribe`, `Manager::StartPage`: auth wrapper.
- `Auth::OAuth`: MCP and `lazysite-oauth.pl`.
- `Lazysite::Odoo::*`, `Payments::*`: Odoo and pay endpoints.
- `Daemon::*`, `WarmFork`: daemon.
- All `lazysite-processor/*.pm`: processor only.

---

## 3. Request lifecycles

### 3.0 Where requests enter

Three deployment shapes (not verified which is the default on a given host, all are shipped): (a) vhost templates route by URL pattern to individual CGI scripts (`installers/*/vhost-cgi*`); (b) a single "one-rule" front end sends everything to `lazysite-front.pl` (CGI) or the pool (`FRONT_DOOR=1`); (c) FastCGI pool for the processor with CGI for the rest. The routing table exists three times: `Lazysite::FrontDoor::route` (`FrontDoor.pm:68`), `_front_route` (`front-door.pm:151`, module-free copy, `t/lint/42` compares), and the vhost templates (`t/lint/39`).

### 3.1 (a) Anonymous page render

1. Web server -> CGI `lazysite-processor.pl` (or pool worker loop `while ( $_fcgi->Accept() >= 0 )`, line 752).
2. File scope: parts loaded (63-66), `$DOCROOT`, `$LAZYSITE_DIR` (118-147), conf path (333).
3. `handle_one_request` (653): `reset_request_state`, `_front_door()` or `main()` inside one `eval` (669-680); then `_access_record` (692).
4. `main` (1213): URI decode (1238-1244); `/lazysite/` block (1257); special well-known endpoints (1270-1357); `apply_trust_gate` (850, called at 1376); `_store_fault_gate` (1382); `_maintenance_gate` (1388); `handle_manager_path` (951, called at 1392); `sanitise_uri` (pipeline.pm:50); content root `confine_content_root` (pipeline.pm:212); engine-page fallbacks (1454-1483).
5. ACL: `_acl_refused` (acl.pm:873, called 1558/1583); `_acl_governed` (acl.pm:747). Page auth: `peek_auth` (auth.pm:224) then `check_auth` (auth.pm:245), at 1590-1592. For anonymous public pages `auth: none` so `$protected` stays 0.
6. Payment check `peek_payment`/`check_payment` (1682-1690).
7. Cache: `try_serve_cache` (1039, called 1837) reads the `.html` sibling and compares mtimes; a hit goes to `_serve_cached_page` (1179) and returns.
8. Miss: realpath confinement (1847), `process_md` (pipeline.pm:994) -> front matter, sources (`sources.pm`), Markdown, `render_content` (render.pm:641) -> layout and Template Toolkit (`layout.pm:349`) -> `write_ct`, `write_deps`, `write_html` (ct-cache.pm:67), then `_inject_admin_bar_live` (layout.pm:1316) and `output_page` (output.pm:52) with security headers (output.pm:631).
9. Fallbacks in order: `.url` page (1896), static HTML (1923), content static (1961), extension asset/app/registry (1996-1998), alias (2005), remap (2052), favicon (2057), 404 (2060).

### 3.2 (b) Signed-in page render

Differs by deployment shape:
- CGI shape: the web server runs `lazysite-auth.pl` for requests with a session cookie. It dispatches actions at 274-308; otherwise `handle_request` (1416) calls `Auth::Session::request_session` (1454), writes `X-Remote-*` env via `Identity::write_identity_env` (1463), then `exec $^X, $processor` (1515). The processor starts a fresh perl, runs `apply_trust_gate` (850) which accepts the headers only if `LAZYSITE_AUTH_TRUSTED=1` or a trusted proxy applies, and `_request_identity` (auth.pm:453) reads them.
- Pool one-rule shape: the worker decides identity in-process: `_front_door` (front-door.pm:830) -> `_front_session` (785) -> `Auth::Session::request_session` with `pool => 1` -> `$REQUEST_IDENT` value held for `main()`; `apply_trust_gate` then strips every client identity header (processor 850+; comment at 450-457).
- Then as 3.1 steps 4-9, but `$auth_protected` or `$per_viewer` set (1561, 1673, 1764) so the page is never read from or written to the shared cache (1836); `_inject_admin_bar_live` adds the per-viewer bar.

### 3.3 (c) Manager API call (`lazysite-manager-api.pl`)

1. Compile eagerly the library set (lines 28-149), then `Manager::Lazy` registers lazy loads (81-110). Globals are pushed into about 25 modules (`$Lazysite::Manager::X::DOCROOT = ...`, 117-177).
2. Trust gate for `X-Remote-*` (204-234).
3. `OPTIONS` refused (283). `manager_addresses` check `AddressScope::refuse_manager` (307).
4. Token path: `Authorization: Basic user:lzs_...` (340-390) -> `Util::service_enabled('control_api_enabled')` (358) -> `Auth::Verify::verify_credential` in process, or `users_api` subprocess if `LAZYSITE_USERS_TOOL` set (370-374). Cookie path: `Auth::Identity::request_identity` (241, 394). Unauthenticated refused (416-434).
5. Maintenance gate `Maintenance::status` (444-457).
6. Parse query (466-474), `$action` (476), set per-module `$auth_user`/`$action` copies (518-550), `cannot_tell` check (560), scope table (572).
7. Further gates between 580 and 1630 (path refusal, member door, CSRF `Manager::Csrf::csrf_refusal` at about line 872+, per-action capability from `ControlApi::Actions::%GATE`, scope confinement `_confine_scope` 656, rate limit `_rate_ok` 3793).
8. Dispatch: `if ( $action eq 'list' ) ... elsif` chain (1657-3447). Handler in `Manager::*`.
9. `END` blocks write a crash audit row (1648) and start registry rebuild (1654). Response through `Manager::Common::respond`.

### 3.4 (d) MCP call (`lazysite-mcp.pl`)

1. Compile (34-79); `Extensions::Declared::mirror` (96); `%TOOLS` table built at file scope (701-2819, about 2100 lines of handlers inline).
2. `mcp_enabled` killswitch (4986).
3. Parse JSON-RPC (5004-5013); notifications return 202 (5016).
4. `initialize`, `ping`, `tools/list` (5050-5112). `tools/call` (5113): `verify_bearer` (439) -> bearer token or OAuth (`Auth::OAuth`) -> `send_cannot_tell`, `send_401`, `send_maintenance` (5124-5126); tool lookup; manager-account separation (5146); `mcp` capability gate (5163); per-tool capability `cap`/`cap_also`/`path_aware` override for theme and layout paths (5176-5220); `setup_context` (5239); carve-out refusal (5258); dav-scope confinement (5275-5303); instance-wide refusal (5312-5327); data/file scope globals set (5332-5344); JSON-Schema `validate_args` (5350); run handler (5360); audit (5381-5435); retry hint and `ok` coercion (5442-5459); `rpc_result` (5467).
5. Tool handlers are inline in `%TOOLS` or call `Manager::*` actions, so the same operation is a manager-API branch and an MCP tool, both calling the same `Manager::*` function (for example `action_theme_activate`).

---

## 4. Coupling and duplication

### 4.1 Mechanical duplicates (measured)

From `arch-dups.out` (identical normalised bodies, 4 or more lines, across at least 2 files):
- `_request_ip` (7 lines): 6 copies - `lazysite-dav.pl:73`, `lazysite-mcp.pl:105`, `lazysite-oauth.pl:44`, `extensions/form-handler.pl:61`, `form-smtp.pl:155`, `payment-demo.pl:66`; and variants in `lazysite-auth.pl:202`, `Manager/Common.pm:144`.
- `log_event` (30 lines): 4 identical copies in `extensions/audit.pl:663`, `form-handler.pl:2163`, `form-smtp.pl:686`, `payment-demo.pl:231`, plus the processor's near copy `lazysite-processor.pl:2549` (29) and `Util.pm`'s.
- `_json_str` (10): 5 copies (`audit.pl`, `form-handler.pl`, `form-smtp.pl`, `payment-demo.pl`, `lazysite-processor.pl:2579`).
- `_query` (14): `lazysite-odoo.pl:341`, `lazysite-oidc.pl:94`, `lazysite-pay.pl:128`.
- `_lz` (5): 7 copies across extensions.
- `_form_of_store` (6): `lazysite-manager-api.pl:3544` and `lazysite-mcp.pl:678`.
- `_trusted_proxy_default`, `_address_in_set` (19), processor versus `Util.pm`.
- Similar-named, different bodies across manager-api and MCP: `_briefs` (manager-api:3448 / mcp:576), `_domain_presentation_set` (3459 / 3639), `_groups_who` (3532 / 641), `_domain_row` (mcp:604 / `SitePackage.pm:68`), `_yaml_scalar` (mcp:4255 / `front-matter.pm:30`), `_stats_tool` (mcp:390 / `Daemon/Jobs.pm:43`).

The manager-api and MCP duplication is mostly structural, not textual: both run the same gate sequence (trust, maintenance, scope, instance-wide, capability, audit) written separately and pinned together by lints (`t/lint/22`, `57`, `58`, `218`, referenced in comments at manager-api.pl:268, mcp.pl:5457, 5311).

Same-named subs in different files (about 150 names, `arch-dups.out` lines 28-218) include `sign_in`, `sign_out`, `mint_cookie`, `set_cookie_header` (Odoo and `Odoo/Session.pm`), `_read_json`, `_slurp`, `_write` and `_now` (4-5 copies each), `parse_post`, `read_body`, `redirect`, `uri_encode`, `refuse`, `reply` (each surface).

### 4.2 Global state

- Per-module package globals set by the surface script: `$Lazysite::Manager::<X>::DOCROOT`, `LAZYSITE_DIR`, `auth_user`, `action` (manager-api.pl:117-177, 518-550; mcp sets `$Lazysite::Manager::Data::CALLER_SCOPES`, `CALLER_CONFINED`, `Files::CALLER_SCOPES`, `CALLER_CAPS`, `Acl::token_caps` at 5332-5344). `Manager::Common` exports `$auth_user $token_auth %token_caps @REQUEST_SCOPES $REQUEST_CONFINED $IS_OPERATOR $action $path $body %params` as importable globals (manager-api.pl:41-48).
- `$Lazysite::Util::COMPONENT`, `$Lazysite::Audit::LAZYSITE_DIR`, `$Lazysite::Auth::Session::LAZYSITE_DIR`, `$Lazysite::Auth::Settings::AUTH_DIR` (manager-api.pl:112, 141-143).
- The processor has about 40 file-scope `our` variables read by the parts (processor.pl:118-460) and a lint (`t/lint/215`, `39`, `43`, `269`) enforces what may be `my` versus `our` and which variables must be reset per request (`reset_request_state`), because a pool worker keeps them between requests. Several comments record bugs of this class (SM973, SM252, SM294).
- Surface scripts run their main flow at file scope; `LAZYSITE_API_LOAD_ONLY` (manager-api.pl:188) and `do` loading are test hooks.

### 4.3 Configuration read many ways

All of these read `lazysite.conf` with their own parser (grep of conf-reading subs):
`lazysite-processor.pl:2436-2518` (`_conf_stat_id`, `_conf_snapshot`, `_conf_text`, `_conf_lines`, `_conf_parsed`, with an identity-keyed worker memo), `processor/output.pm:722` (`_conf_value`, `_conf_flag_enabled`), `processor/sources.pm:1344` (`peek_conf_key`) and `resolve_site_vars`, `lazysite-auth.pl:105,1735`, `lazysite-dav.pl:2553`, `lazysite-mcp.pl:3093`, `Util.pm:177,1048`, `Notify.pm:1017`, `Auth/Identity.pm:105-122`, `Auth/AddressScope.pm:190`, `Manager/Config.pm:42`, `Manager/Common.pm:2269-3099` (read/write), `Manager/Domains.pm:62`, `Manager/BadUrl.pm:34`, `Daemon/Supervisor.pm:364-1141`, `AccessLog.pm:39`, `Lang.pm:43`, `Timing.pm:166`, `Git.pm:54`, `extensions/stats.pl:924`, `extensions/git-sync.pl:179`, `Odoo.pm:185`, `tools/lazysite-users.pl:1485-1559, 3588`, `tools/lazysite-check.pl:2228`, `install.pl:534-1685`. `grep` found `lazysite.conf` referenced in 42 files under `lib/`, processor parts and top-level scripts. Separate conf files add more formats: `handlers.conf`, `schedule.conf`, `forms/*.conf`, `nav.conf`, `rules.conf`, `smtp.conf`, `notify.conf`, `odoo.conf`, `payments.conf`, `daemon.conf`, `stats.conf`, `git-sync.conf`, `notify-xmpp.conf`.

### 4.4 Surfaces reaching into each other's internals

- `lazysite-auth.pl` runs the processor by `exec` and by environment convention (`LAZYSITE_PROCESSOR`, `LAZYSITE_AUTH_TRUSTED`, `X-Remote-*`); the auth wrapper, front door, pool worker and manager API all implement the trust contract, written down in `Auth::Identity::write_identity_env`.
- `lazysite-auth.pl:1406` runs `form-smtp.pl --pipe` through `open2`; `lazysite-oauth.pl`, `-mcp.pl` use `IPC::Open2` for the users tool (`Manager::Common.pm:217`).
- MCP and manager API both set the same module globals before calling `Manager::*`.
- `lazysite-pay.pl` loads `Lazysite::Odoo::Visitor` and `Odoo::Session` (pay.pl:325, 376): the payments endpoint depends on the Odoo extension's internals. Core is meant to name no extension (`t/lint/321`), but `Manager::StartPage.pm:151` and `Notify.pm:1110` have `_extension_enabled` helpers with extension names (not verified in detail).
- The processor knows the Odoo endpoint by path (`_odoo_endpoint_request`, front-door.pm:705) and the form-handler/payment-demo by name (front-door.pm:178).
- `tools/lazysite-check.pl`, `lazysite-users.pl`, `lazysite-acl.pl` import `Manager::Common`, `Manager::Files`, `Auth::*` directly.

---

## 5. Data and state on disk

Layout is documented in code by `Lazysite::Stores` (`Stores.pm:51-264`); engine tree is `<docroot>/lazysite/` or, after SM293, `<docroot>-lazysite/` beside it (`processor.pl:135`, `Paths.pm:82`). Files seen by grep (`arch-files.pl`):

| Area | Path under `lazysite/` | Format | Written by |
|---|---|---|---|
| Site config | `lazysite.conf` | line `key: value`, `alias.<host>.<key>`, lists | manager `config-set` (`Common.pm:3045`), installer, tools |
| Users | `auth/users` (`lazysite-auth.pl:1521`) | text file, one line per account (not verified format) | `lazysite-users.pl` |
| Groups and grants | `auth/groups-settings.json`, `auth/user-settings.json` | JSON | `lazysite-users.pl`, `Auth::Settings` |
| ACLs | `auth/acls.json` | JSON path -> rule | `Auth::Acl`, `lazysite-acl.pl` |
| Sessions | `auth/sessions.jsonl`, `auth/revoked.json` | JSONL, JSON | `Auth::Session`, `Manager::Sessions` |
| Auth secret | `auth` dir (`load_auth_secret`, auth.pl:1661) | file | not verified |
| OAuth | `auth/oauth.json` | JSON | `Auth::OAuth` |
| Rate limits | `auth/.login-rate.db`, `.address-refused.db`, `.dav-rate.db`, `.token-rate.json` | dbm/JSON | surfaces separately |
| Address rules | `auth/address-profiles.json`, `address-lists.json` | JSON | `Auth::AddressProfiles` |
| Forms and handlers | `forms/handlers.conf`, `schedule.conf`, `smtp.conf`, `forms/<name>.conf`, `forms/submissions/<name>.jsonl`, `forms/verify.jsonl`, `consent.jsonl`, `spam-keywords.json` | conf and JSONL | `Handlers`, `FormVerify`, form-handler |
| Notifications | `notify/ledger.jsonl`, `status.json`, `suppressed.jsonl`, `logs/notice-mail.jsonl`, `notices.jsonl`, `notices-seen.json` | JSONL, JSON | `Outbox`, `Notify` |
| Audit | `logs/audit.log` (and `logs/*.log`) | text | `Audit.pm` |
| Data tables | `db/data.sqlite`, `db/tables/*.yml` | SQLite, YAML | `Data::*` |
| Connectors | `connectors/connectors.json`, `secrets.json`, `calls.jsonl` | JSON/JSONL | `Manager::Connectors` |
| Caches | `cache/` (`ct/`, `tt/`, `layouts/`, `registries/`, `hosts/<host>/`, `bad-url-blocked.json`, `bad-url-hits.json`), plus `<page>.html` siblings in the docroot and `<page>.ct` | HTML, TT compile, JSON | processor, BadUrl |
| Extension state | `extensions.index.json`, `odoo.conf`, `payments.conf`, `daemon/*.json` | JSON, conf | `Hooks`, extensions, `Daemon::*` |
| Content | `<docroot>/**/*.md`, `.url`, `nav.conf`, `.brief` sidecars, `lazysite/layouts/NAME/layout.tt` + `themes/`, `lazysite/templates/`, `aliases.json`, `rules.conf` | Markdown with YAML front matter, TT, conf | DAV, manager, editors |
| Private store | `Lazysite::Private` (path not verified) | files | Private.pm |
| History | `lazysite/git/` (a git repository), `copies/records.json` | git, JSON | `Git.pm`, `PageCopy` |
| Backups | `backups/` | archives | `Manager::Backups`, `SiteBackup` |
| Pool config | `/etc/lazysite/pools/%i.conf` (env file), sockets `/run/lazysite/<instance>.sock` | env file | installers, `lazysite-hestia-domain.pl` |
| Engine | `<cgi-bin>/*.pl`, `<docroot>/../lib`, `extensions/`, `/usr/share/lazysite/extensions` | code | installer |

JSON files are written in several places by hand (`_write_json_atomic` appears in `Auth/Settings.pm:857` and `extensions/stats.pl:1683`; `_read_json` exists in four modules), under `Stores.pm`'s rule that a store reader never converts an unreadable file into an empty answer, enforced by `t/lint/121`.

---

## 6. Security checks, privilege boundaries, per-request cost

### 6.1 Where checks happen today

| Concern | Central implementation | Repeated or parallel implementations |
|---|---|---|
| Identity header trust | `Util::proxy_identity` (called manager-api.pl:217, `lint/267`), `Auth::Identity::request_identity` | `apply_trust_gate` in the processor (processor.pl:850) with `_proxy_identity` (processor/request.pm:214); separate trust block in manager API (204-234); the pool strips headers when `$REQUEST_IDENT` is held (processor 450-457) |
| Session cookie verify | `Auth::Session::request_session` (used by auth wrapper, pool front door, data endpoint) | `lazysite-odoo.pl:416`, `lazysite-pay.pl:178`, `lazysite-oidc.pl:162`, `lazysite-data.pl:152` each call Session separately; `Odoo::Session` and `Odoo::Identity` carry their own cookie mint/verify (`mint_cookie` x2, `_secret`, `_sig`) |
| Credential/token verify | `Auth::Verify::verify_credential` (manager API 374, MCP 41, DAV via `Credential`) | DAV has its own `_authenticate` (dav.pl:371) and `parse_basic_auth` (2434); `users_api` subprocess alternative (Common.pm:235) |
| Capability gate | `ControlApi::Actions::%GATE` + `Capabilities.pm` for the API; `$tool->{cap}` per MCP tool (mcp.pl:5176) | WebDAV `authorise`/`authorise_layout` (dav.pl:2001, 2137); the three tables are held in step by lints |
| ACL (per path) | `Auth::Acl` (1331 lines) | processor copy `lazysite-processor/acl.pm` (1161 lines) with `_acl_entry_for`, `_group_closure`, `_groups_grant_cap` duplicates |
| CSRF | `Manager::Csrf::csrf_refusal` (Csrf.pm:32) for the manager API; token from `Auth::Session::generate_csrf_token` | `lazysite-data.pl:264-289`, `lazysite-pay.pl:193`, `lazysite-odoo.pl:475`, `Odoo::Visitor::csrf_token`, `Endpoint.pm:206` (`csrf_refusal`), forms (`forms.pm`, `FormVerify`) each implement the token check. Token clients are exempt (Csrf.pm:42-43). |
| Path confinement | `Manager::Common::validate_path` (445), `is_blocked_path` (1741), `outside_all_scopes` (689), `carveout_refusal` (1937), `write_file_checked` (2054) | processor `sanitise_uri` (pipeline.pm:50), `_path_under` (97), `confine_content_root` (212), `_path_under_content` (acl.pm:435); DAV `sanitise_path` (dav.pl:1906), `is_blocked` (2265), `scope_for` (2512); MCP `_resolve_page_path` (3021), `_croot_outside_scope` (623) |
| Input validation | MCP `validate_args` (mcp.pl:177, JSON Schema per tool); `Validate.pm` for pages | manager API validates per branch (`_missing_required` 1573 driven by `%ACTION` `required`); extension endpoints use `Endpoint.pm` body cap; processor `parse_query_string` (822) |
| Secrets | `Secrets.pm` 127, `Crypto.pm` 43, `Connectors` secrets file | `Payments::Keys` (`has/clear`), `Odoo::Secret`, form secret `load_form_secret` (two copies: forms.pm:41, form-handler.pl:1988) |
| Egress | `Egress.pm` (who may cause outward calls), `Fetch.pm` (SSRF guard) | `Manager::Connectors::call`, `WebPush`, `EmailCheck`, `Payments::Stripe`, `Manager::Layouts`, `Manager::Domains`, `Git`, `form-smtp`, `OIDC` each use LWP/sockets (grep) |
| Rate limiting | `Auth::LoginRate` | DAV `dav_rate_blocked` (dav.pl:2521), manager `_rate_ok` (3793), token rate (`auth/.token-rate.json`), bad-URL guard `BadUrl::guard` |
| Security headers | `SecurityHeaders.pm` (front door, `lazysite-oauth.pl`) | processor `_security_headers` (output.pm:631) and `_csp_mode` copy |
| Maintenance gate | `Maintenance.pm` | called separately in processor (`_maintenance_gate`), manager API (444), MCP (`send_maintenance`), DAV (234), data (226) |
| Audit | `Audit::audit_log` | each surface chooses its own events and field mapping (MCP lines 5384-5435, manager API audit block, DAV, auth) |

Observation: the same sequence "trust gate -> maintenance -> credential -> capability -> scope -> audit" is written once per surface rather than once as middleware.

### 6.2 Privilege boundaries

- `lazysite@.service` starts `lazysite-pool.pl` as root, which binds the socket, chowns it, drops to the site user and execs the processor (`lazysite-pool.pl:2-22`; unit hardening `NoNewPrivileges`, `ProtectSystem=full`, `PrivateTmp` at `lazysite@.service:72-74`).
- `lazysited@.service` starts `lazysited.pl` as root only to drop to the site user in `_drop_privileges` (`lazysited.pl:156-168`); it refuses root without `--user` (120-128). Unit hardening at `lazysited@.service:99-101`.
- In CGI mode each script runs as whichever user the web server/suexec uses. The code comments state "no-suexec CGI" is a supported mode (`processor.pl:149-155`), in which the CGI user is the web-server user and state is shared by a setgid group directory: `lazysite/auth` is `02770` (`lazysite-users.pl:204-243`); `lazysite/` is 2775 (`Common.pm:2954`); files 0660 (`lazysite-auth.pl:1700`).
- No setuid binaries are used in the Perl code (grep of `setuid` found only the daemon drop). `lazysite-users.pl` documents an explicit become-the-docroot-owner step when run under sudo (line 6954).
- The users tool is a separate process only when `LAZYSITE_USERS_TOOL` is set; by default credential verification is in-process in every surface (`Auth::Verify`, SM685), so every surface that can verify a token can read the credential store.
- Extensions are Perl running as the site user in process; the hook module states "a contract, not a sandbox" (`Hooks.pm:31-34`). On a shared container engine, site-supplied extensions are refused (`Extensions.pm:56-91`).
- Relay: the pool's relayed CGI children are forked and exec a fresh perl with only `PERL5LIB` and `SSL_CERT_FILE` from the pool environment (`front-door.pm:51-61`).
- Dev server binds loopback by default (`lazysite-server.pl:130-133`).

### 6.3 Per-request costs visible in the code

Plain CGI (every request is a new perl):
- Processor: compiles `lazysite-processor.pl` (2588 lines) + 21 parts (15.4k lines) + Template Toolkit + Text::MultiMarkdown + JSON::PP + Digest::SHA, POSIX, Socket, Encode on every request (processor.pl:36-67). The authors measure and defer other loads (`_lazy_lib`, LWP deferred, `use Socket` moved to Fetch).
- Auth-wrapped CGI: two perl starts, wrapper (1876 lines + Session, Settings, Credential, Verify, Identity, I18n) then `exec` of the processor (auth.pl:1515).
- Manager API: eagerly compiles Timing, Json, Util, Paths, Audit, Capabilities, ControlApi::Actions, BadUrl, Auth::{Settings,Identity,Acl,Session,Verify}, Manager::{Common,Csrf,Lazy}, Extensions::Declared: 13,652 lines (wc of those files) plus its own 3867. Then `Extensions::Declared::mirror` reads the extension index and mutates capability/action tables on every call (manager-api.pl:148). Lazy loading of Manager::* is already used to cut this (SM1497).
- MCP: the same eager set plus Lang and Validate (1640 lines) plus its own 5475 lines; `%TOOLS` (108 closures with descriptions) is built at file scope on every call (701-2819); `tools/call` runs `Declared::mirror` too (96).
- Per request disk reads (processor): conf (memoised per worker only in the pool via identity-keyed `_conf_snapshot`, processor.pl:2436-2518), `acls.json` once per request (`$ACL_MAP_CACHE`, processor.pl:446), `groups-settings.json` and `user-settings.json` for a signed-in request, `extensions.index.json` (memoised on stat, extensions.pm:74), cache `.html` and `.ct` files with several `stat` calls (1533-1534).
- Verify: the benchmark records `verify_password_ms` 97 and `verify_token_cli_ms` 72.2 versus in-process `verify_token_ms` 0.7, and `work_users_tool_statements` 4402 (`dist/config/bench-baseline.json`).
- Measured baseline (ai-dev, perl 5.40.1, 20 iterations, captured 2026-09-30): render cache hit 88.8 ms, render miss 111.2 ms, stats export 665.7 ms. These are CGI numbers (a cache hit costs nearly the same as a miss because start-up dominates); I did not measure pool numbers, and the baseline is a single host.
- Pool mitigation: `_pool_preload` (front-door.pm:109) loads 16 modules and warms Template and MultiMarkdown in the parent before fork; workers recycle after 500 requests (processor.pl:747). Relayed surfaces (manager API, MCP, DAV, forms) still fork and exec a fresh perl per request, capped by `RELAY_MAX`; only the Odoo endpoint has a warm-fork parent.

---

## 7. Size table

Counts are `wc -l` over git-tracked files (outside `t/`, `tmp/`, `dist/`, `cover_db*`, `debian/`, `docs/`). Vendored code: none identified in `lib/`; `download/` (10.2k lines, 3 files, built artefacts) and `website/` are listed separately.

### 7.1 By area

| Area | Lines | Files |
|---|---:|---:|
| `lib/Lazysite` | 68,929 | 113 |
| `starter/` (content, themes, manager pages, assets) | 50,252 | 177 |
| `tools/` (engine CLIs about 20k, release/test tooling about 24k) | 43,893 | 93 |
| top level (`lazysite-*.pl`, `install.pl`, others) | 27,894 | 30 |
| `lazysite-processor/` | 15,418 | 21 |
| `extensions/` total (all entries) | about 31,000 | about 100 |
| of which `extensions/odoo` | 12,275 | 33 |
| `installers/` | 10,876 | 41 |
| `download/` | 10,234 | 3 |
| `website/` | 2,081 | 21 |
| `skills/`, `security/`, `scripts/`, `githooks/` | 710, 548, 119, 90 | |

### 7.2 Top-level surfaces

`lazysite-mcp.pl` 5475; `install.pl` 4116; `lazysite-manager-api.pl` 3867; `lazysite-dav.pl` 2880; `lazysite-processor.pl` 2588; `lazysite-auth.pl` 1876; `lazysite-odoo.pl` 1396; `lazysite-pay.pl` 601; `lazysite-data.pl` 508; `lazysite-oauth.pl` 292; `lazysite-oidc.pl` 217; `lazysite-front.pl` 142. Total of the eleven runtime surfaces: 20,442.

### 7.3 Largest library files

`Manager/Files.pm` 4222; `Handlers.pm` 3254; `Manager/Common.pm` 3101; `Manager/Themes.pm` 2804; `Manager/Extensions.pm` 2548; `Manager/Domains.pm` 2134; `Data/Tables.pm` 1916; `Manager/Data.pm` 1832; `Outbox.pm` 1666; `Notify.pm` 1609; `Extensions/Hooks.pm` 1544; `ControlApi/Actions.pm` 1391; `Auth/Settings.pm` 1378; `Util.pm` 1367; `Capabilities.pm` 1349; `Manager/Backups.pm` 1344; `Auth/Acl.pm` 1331; `Daemon/Supervisor.pm` 1155.

### 7.4 Largest processor parts

`registries.pm` 1690; `sources.pm` 1442; `layout.pm` 1379; `pipeline.pm` 1308; `acl.pm` 1161; `forms.pm` 1131; `output.pm` 1035; `front-door.pm` 901; `render.pm` 716; `auth.pm` 661.

### 7.5 Largest tool/extension single files

`tools/lazysite-users.pl` 7207; `tools/lazysite-check.pl` 6744; `tools/lazysite-hestia-domain.pl` 5293; `extensions/odoo/lib/Lazysite/Odoo.pm` 4362; `extensions/stats.pl` 3878; `tools/lazysite-cli.pl` 2368; `extensions/form-handler.pl` 2259.

Subs per file (arch-dups.out, tail): `Odoo.pm` 190, `lazysite-users.pl` 172, `Handlers.pm` 112, `install.pl` 89, `Manager/Common.pm` 88, `lazysite-mcp.pl` 81 (the 108 tool closures are anonymous and not counted), `lazysite-manager-api.pl` 36, `lazysite-processor.pl` 35.

---

## What feels clumsy, with evidence

1. **Two parallel engines for the same concepts (render path versus everything else).** ADR 0001 forbids `Lazysite::*` on the render path, so identity, ACL, trusted proxy, address sets, security headers, config parsing and path confinement each exist as a library version and a `package main` copy. Evidence: `request.pm:114-169` versus `Util.pm:666-757` (byte-identical), `acl.pm:171` versus `Acl.pm:501`, `acl.pm:1050` versus `Settings.pm:218`, `output.pm:631/711` versus `SecurityHeaders.pm`, `processor.pl:135` versus `Paths.pm:82`; kept consistent by lints 37, 42, 215, 263, 267. A module system with a real shared core would remove the copy but must keep the CGI cold-start cost low, which is why the copy exists.

2. **Surfaces are scripts, not handlers on a kernel.** 11 scripts each re-implement bootstrap (the same `BEGIN` `@INC` search block in every file, five-plus copies), request parsing, JSON/HTTP output, error shape, `_request_ip` (6 identical copies), `log_event` (5 copies), killswitch, maintenance, audit and CORS/OPTIONS policy. Evidence: `arch-dups.out` lines 2-8; bootstrap blocks at manager-api.pl:14-27, mcp.pl:23-33, auth.pl:12-25, front.pl:37-47, processor.pl:13-35.

3. **Dispatch is hard-coded, with a table written afterwards to describe it.** Manager API: `if/elsif` chain of about 235 `eq` tests (1657-3447) plus `ControlApi::Actions` (206 entries) plus `%KNOWN_ACTION`, `%SCOPED_ACTION`, `%mutating`, kept equal by `t/lint/22`, `58`; the header of `Actions.pm` states there is "no dispatch table". Each new feature touches the chain, the table, the gate, the MCP tool, the docs generator. MCP has a table but gate logic lives in a 360-line `tools/call` block with tool-name `eq` chains for audit labels (5398-5413).

4. **Global state as the module interface.** About 25 modules are configured by assigning `$Lazysite::Manager::X::DOCROOT`, `LAZYSITE_DIR`, `auth_user`, `action` from the script (manager-api.pl:117-177, 518-550); MCP sets caller scope globals (5332-5344). The processor depends on about 40 `our` variables that parts read, with lint-enforced reset lists for pooled workers. A stale global in a pool worker is a cross-visitor leak risk (SM973, SM252 comments).

5. **Config is a flat file with about 28 independent parsers** (section 4.3), plus about 13 further conf formats. There is no typed settings object, no schema registry in one place (config schema is `config.md`'s `SITE_SCHEMA` plus extensions' `config_schema`), and each reader chooses its own caching (processor holds an identity-keyed copy; others read per call).

6. **Core is not a module consumer.** The extension framework (hooks H-1 to H-12, descriptor, index, `requires`) is the right shape, but only extras use it. Auth, mail/notify, handlers/forms, git history, domains, backups, themes/layouts, aliases, remap, registries and the manager UI are core; the processor still names Odoo's endpoint by path (front-door.pm:705) and `form-handler`/`payment-demo` by name (178); `lazysite-pay.pl` loads Odoo internals (325, 376); `Declared::mirror` mutates core capability/action tables at every start (manager-api.pl:148, mcp.pl:96) instead of modules registering through an API. Extension endpoints are separate top-level CGIs (odoo, pay, data, oidc) rather than routes.

7. **Cross-surface policy is repeated, not shared.** Section 6.1: CSRF is implemented about 6 times, rate limiting 4 times, path confinement in 4 places, cookie mint/verify twice (core and Odoo), maintenance gate called in 5 surfaces, address resolution in 5+. A bug fix needs every copy, and lints (`t/lint/57`, `218`, `267`, `38`, `42`) exist mainly to detect drift. Security properties therefore depend on tests rather than on structure.

8. **No process-level privilege separation.** Every CGI surface runs as the site user (or the web-server user in no-suexec mode) with group-writable setgid stores; credential verification is in-process in MCP, manager API and DAV (`Auth::Verify`), so a flaw in any surface reaches the credential store. The optional users-tool subprocess has the same user. Root exists only in the two launchers. Extensions run in-process with no sandbox (`Hooks.pm:31-34`).

9. **Cold-start cost is the performance model, and it is paid in different ways per surface.** Manager API and MCP compile 17-19k lines per call (13,652 library lines + own file), MCP additionally builds 108 closures, the signed-in CGI page costs two perl starts (wrapper then processor), and relayed surfaces under the pool still fork and exec (front-door.pm relay). Baseline cache-hit page: 88.8 ms (`bench-baseline.json`). The mitigations are special cases (preload list, `Manager::Lazy`, one warm-fork parent for Odoo only, module-free processor) rather than one runtime model.

10. **Large multi-purpose files.** `lazysite-users.pl` 7207 lines (172 subs) is a CLI, an API subprocess and the owner of the credential store; `lazysite-check.pl` 6744; `Manager/Files.pm` 4222; `Handlers.pm` 3254 (handlers, bindings, schedule, forms in one); `Manager/Common.pm` 3101 (request context, config writer, path rules, user-tool bridge, response); `Odoo.pm` 4362 (190 subs). The 1000-line comment-heavy style means code density is lower than line counts suggest (the processor's first 330 lines contain 12 sub definitions and about 200 comment lines).

11. **Same operation, multiple front doors with their own twin lists.** `ControlApi::Actions` has `mcp_twins`, `instance_wide`, `scoped` annotations that tie each API action to an MCP tool and to WebDAV rules; WebDAV (`authorise`, dav.pl:2001) has its own capability mapping; UI pages in `starter/manager/*.md` call the API by action name. A new capability or action must be added in 4-6 places (`%GATE`, `%ACTION`, branch, MCP tool, DAV rule, docs generator `tools/gen-capability-docs.pl`, starter page).

12. **Routing logic exists in three languages.** `FrontDoor::route`, `_front_route` and the Apache/nginx/Hestia vhost templates (`installers/apache/*`, `nginx/*`, `hestia/*.tpl`, 10.9k lines of installer assets) encode the same decisions; `t/lint/39`, `t/lint/42` assert equality.

13. **State has no common storage layer.** JSON, JSONL, `.conf`, dbm (`.login-rate.db`), SQLite, YAML and git coexist; atomic JSON write helpers are re-implemented (`Settings.pm:857`, `stats.pl:1683`) and `Stores.pm` plus lint 121 police the read semantics by file listing. Each store has its own locking (`.consume.lock`, `schedule-runs.json.lock`, `notify/.run.lock`, `forms/submissions/.NAME.jsonl.lock`).

14. **Operational surface larger than the product.** Of about 214k lines, `tools/` release/test tooling (about 24k lines), `installers/` (10.9k), `download/` (10.2k) and `starter/` (50.3k) are not request-path code; the runtime engine is roughly 120k lines (lib 68.9k, processor 15.4k, top-level surfaces 20.4k, extensions about 31k less non-runtime), a figure that includes comments (not measured separately).
