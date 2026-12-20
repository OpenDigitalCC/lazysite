# 05 - Feature-parity inventory and inherited constraints

Study of `/srv/projects/lazysite` at VERSION 0.17.13 (NEXT_VERSION 0.17.14, 12 PENDING-stamped
changelog items under "Unreleased"). Read-only; nothing was run. Counts are measured from the tree
by scratch scripts in `tmp/inv-*.pl`; where a figure is a heuristic
or an inference the text says so.

## Summary

1. The runtime is about 131,300 lines of Perl: 11 root CGIs 19,842 + 20 processor "parts" 15,418 +
   `lib/` 68,929 (113 `.pm`) + extensions 27,097 (20 `.pl` + 42 `.pm`). Tools add 27,625
   (`tools/lazysite-*.pl`) and `install.pl` 4,116. Tests add 2,123 `.t` files / 289,587 lines.
2. The parity checklist below has 12 CGI entry points, 20 bundled extensions, 210 control-API
   actions (+20 declared by the Odoo and payments extensions), 108 core MCP tools (+10 declared by
   Odoo), 37 capabilities (33 action + 4 channel), 19 CLI verbs, 7 man pages, 5 `.deb` packages.
3. A module system already exists and is live: `--describe` descriptors, `owns`, an extension index
   (`lazysite/extensions.index.json`), and 15 hook kinds declared in `%KINDS`
   (`lib/Lazysite/Extensions/Hooks.pm`: identity_provider, page_sources, handler_types, endpoints,
   services, checks, capability_info, panels, api_actions, refusal_kinds, assets, components,
   template_vars, system_pages, docs, tests; 13 carry `live => 1`, the rest are named but refused
   until a consumer exists). The rewrite question is therefore "finish the contract that ADR 0009 started", not
   "invent one".
4. The born-deprecated `plugin-*` aliases no longer exist. They were removed in 0.16.4 (SM1142,
   `UPGRADE.md:1063-1066`). `Actions.pm` has no `plugin-*` key and no code refers to the spelling.
   The only live rename refusals are four address-list names (`Actions.pm:1332-1337`). The
   compatibility burden is therefore the 6 refused spellings, not aliases that answer.
5. The frozen public surface is already written down in ADR 0008 (nine surfaces; Status: **Proposed**,
   not Accepted). Internal Perl module layout, cache formats, log formats other than the audit
   trail, manager markup and starter content are explicitly outside it.
6. Black-box parity tests exist in volume: the suites drive the CGIs as subprocesses (CGI env + stdin
   to stdout). Heuristically about 1,600 of 2,123 files spawn a process; about 830 (39%) also
   `use`/`require Lazysite::*` and are tied to current internals.
7. The processor is not a clean "small core": it is 20 files sharing one file scope through `our`
   (`lazysite-processor.pl:111-120`; `t/lint/215`), and the processor deliberately takes no project
   modules on its render path (`FEATURES.md:55-58`). A new core inherits that single-file-deployable
   constraint unless the owner rules it out.
8. Obligations a rewrite inherits: CRA Art. 13 posture (SBOM strict gate, CVD policy, 5-year support
   from 0.7.0 to 2031-07-10), RELIABILITY SLOs (99.9% page, 99.5% manager/DAV, RTO 4 h, RPO 24 h),
   WCAG 2.1 AA target, near-core-Perl dependency policy (69 declared modules, 40 non-core, only 2
   hard `Depends`).
9. Stale documentation found while reading (each cited below): FEATURES.md says "fourteen bundled
   units" (there are 20), "a Docker target is a placeholder" (a Docker deployment exists since
   0.16.1, `IMPLEMENTOR.md:70`), and the checked-in `release-manifest.json` is stamped 0.15.4.
   A parity checklist must be taken from code and tests, not from FEATURES.md alone.

---

## 1. Feature inventory

Legend. **Where** is the file(s) and rough line count. **Class** is my judgement:
**Core** = a request cannot be answered correctly without it; **Mod** = module-shaped (can be absent
without breaking page serving); **Core/Mod** = needed by the product but separable. **Tests** are
directories under `/srv/projects/lazysite/t/` (file counts in section 5). **Target** is a proposed
module name for the rewrite.

### 1.1 Content rendering

| # | Feature | Where (lines) | Class | Tests | Target module |
|---|---|---|---|---|---|
| 1 | URL to source resolution (`.md`, `.url`, cached `.html`, dir needs `index.md`, no autoindex) | `lazysite-processor/request.pm` 410, `sources.pm` 1442, `front-door.pm` 901 | Core | unit/processor, integration/01,02 | core.request |
| 2 | Front-matter parser (hand-rolled YAML subset; 22 engine keys at `front-matter.pm:492`, plus arbitrary keys and lists exposed as page vars; TT-directive stripping) | `front-matter.pm` 545 | Core | unit/processor, integration/17-frontmatter-xss | core.frontmatter |
| 3 | Markdown pipeline (forms, `:::` divs, includes, code fences, oEmbed, MultiMarkdown, TT, layout, link fix-ups) | `pipeline.pm` 1308, `render.pm` 716, `output.pm` 1035 | Core | unit/processor, unit/render, integration/01,07,08 | core.render |
| 4 | `::: include` (local/remote, `ttl=`, recursion-safe) | `include.pm` 584 | Core/Mod | integration/103,104 | render.include |
| 5 | `::: oembed` baked into cache | `oembed.pm` 141 | Mod | unit/processor | render.oembed |
| 6 | `::: qr` and built-in components (`components/*.tt`, 9 shipped: `qr` + 8 account panels) | `components.pm` 189, `starter/lazysite/templates/components/` | Mod | integration/07-content-components | render.components |
| 7 | Layouts and themes (D013: `layouts/NAME/layout.tt`, `themes/THEME/theme.json`, `--theme-*` CSS vars, embedded fallback layout, remote layout/theme fetch) | `layout.pm` 1379, `lib/Manager/Layouts.pm` 1214, `Themes.pm` 2804 | Core (render) / Mod (manage) | integration/23, unit/manager | render.layout, manage.themes |
| 8 | Registries (`sitemap.xml`, `llms.txt`, `feed.rss`, `feed.atom`, custom; TTL 4 h, stampede lock, newest-first, `feed_items`) and `scan:` | `registries.pm` 1690, `starter/.../templates/registries/` 4 files | Mod | integration/04,22,102,105 | content.registries |
| 9 | Search index (`search`, `search-index.md`, `search-results.md`) | starter pages + `registries.pm` | Mod | integration/04-search-index | content.search |
| 10 | Remote content: `.url` pages, `url:` and `scan:` variables, `${ENV}` interpolation, `query_params`, `[% client_ip %]` | `sources.pm`, `lib/Fetch.pm` 103, `lib/Util.pm` 1367 | Core/Mod | integration/10,20 | content.remote |
| 11 | SSRF guard on every outbound fetch | `lib/Fetch.pm`, `lib/Egress.pm` 188 | Core (security) | unit/lib | core.egress |
| 12 | Page aliases (`aliases:` 301, `aliases_temp:` 302) and per-domain remap | `lib/Aliases.pm` 378, `lib/Remap.pm` 195, `remap.pm` 151, `extensions/remap.pl` 78 | Mod | integration/16, unit/manager | content.aliases |
| 13 | Raw/API pages (`raw`, `api`, `content_type`; script-capable type downgraded to `text/plain`) | `output.pm`, ADR 0006 | Core | integration/27-raw-content-type | core.render |
| 14 | Engine system pages (login, claim, forgot, account, home, logout, 402, 403, 404, maintenance, odoo-signin: 11) with three-tier fallback | `starter/lazysite/templates/system/` | Core | integration/207, smoke/01 | core.system-pages |
| 15 | Language sets (`lang`, `lang_group`, `hreflang`, `[% languages %]`, `[% t %]`, `lazysite/i18n/<lang>.json`, `lang-status`) | `lib/Lang.pm` 224, `lib/I18n.pm`, `Manager/Config.pm` 641 | Mod | integration/19,21,22,23,24,26 | i18n |
| 16 | Maintenance mode | `lib/Maintenance.pm` 259 | Mod | unit/lib (`MaintenanceRig.pm`) | ops.maintenance |
| 17 | PDF of a page via pandoc | `extensions/pandoc.pl` 730, `Manager/PagePdf.pm` | Mod | integration/122, unit/extensions | ext.pandoc |
| 18 | Installable app shell / offline kit (PWA) | `extensions/app-offline.pl` 65 + `extensions/app-offline/` | Mod | unit/extensions (4 `*-harness.js` in `t/lib`) | ext.app-offline |
| 19 | Static site generation | `tools/build-static.sh` | Mod | unit/tools | tool.static |

### 1.2 Caching and the request loop

| # | Feature | Where | Class | Tests | Target |
|---|---|---|---|---|---|
| 20 | Atomic HTML cache, zero-byte refusal, realpath guard, `ttl`, `nocache`, per-host copies, content-type cache, TT compile cache with retry, `LAZYSITE_CACHE_DIR`, `LAZYSITE_NOCACHE` | `ct-cache.pm` 160, `render.pm`, `output.pm` | Core | integration/02,13-layout-compile-cache,13-write-failure,25-conf-cache-invalidation | core.cache |
| 21 | Cache invalidation on conf/nav/ACL/table-stamp change | `Manager/Common.pm` 3101, `Data/Tables.pm` | Core | integration/25, 236 | core.cache |
| 22 | Dual-mode processor: CGI and persistent FastCGI loop (`handle_one_request`, prefork, recycle at 500) | `lazysite-processor.pl`, `lazysite-processor/app.pm` 569 | Core | integration/15-fcgi-runtime, 110, 288, 291, 292 | core.runtime |
| 23 | Front door: route decision as a pure function, matching vhost order | `lib/FrontDoor.pm` 172, `lazysite-front.pl` 142, `front-door.pm` 901 | Core | t/lint/39, integration/81,96,824 | core.frontdoor |
| 24 | Request timing phases | `lib/Timing.pm` 226 | Mod | integration/287 | ops.timing |

### 1.3 Access control, auth, sessions

| # | Feature | Where | Class | Tests | Target |
|---|---|---|---|---|---|
| 25 | Auth wrapper CGI; trusted `X-Remote-*` header contract; trust gate; proxy-trust options (`auth_proxy_trusted`, `trusted_proxies`) | `lazysite-auth.pl` 1876, `lazysite-processor/gates.pm` 397, `auth.pm` 661 | Core | unit/auth(57), integration/03,106,263-265, lint/13,38 | auth.core |
| 26 | Signed-cookie sessions, session registry (`sessions.jsonl`), revocation (`revoked.json`), HMAC secret rotation | `lib/Auth/Session.pm` 1121, `Manager/Sessions.pm` 482 | Core | unit/auth, integration/131,187, 243 | auth.session |
| 27 | Credentials: salted iterated SHA-256 (100,000), `lzs_` tokens, claim links, pairing keys, forgot-password | `lib/Auth/Credential.pm`, `Verify.pm`, `tools/lazysite-users.pl` 7207 | Core | unit/users(75), unit/auth | auth.credential |
| 28 | TOTP 2FA and recovery codes | `Auth/*`, `lazysite-users.pl` | Mod | unit/auth, unit/users | auth.totp |
| 29 | Passkeys (WebAuthn: ECDSA, Ed25519, RSA via CryptX) | `lib/Auth/Passkey.pm`, `lib/Crypto.pm` 43 | Mod | unit/auth, `t/lib/PasskeyFixture.pm` | auth.passkey |
| 30 | Web push to the installed app | `lib/WebPush.pm` 134 | Mod | unit/notify | notify.webpush |
| 31 | OAuth 2.1 server for AI web connectors (RFC 9728, 8414, 7591, PKCE S256, connect codes) | `lazysite-oauth.pl` 292, `lib/Auth/OAuth.pm` | Mod | unit/oauth(5), unit/mcp | auth.oauth |
| 32 | OIDC sign-in with an outside provider and its groups | `lazysite-oidc.pl` 217, `extensions/oidc.pl` 161, `extensions/oidc/lib` | Mod | unit/extensions | ext.oidc |
| 33 | Capability model: 4 channels (`ui`, `webdav`, `api`, `mcp`) x 33 actions; per-group grants; one resolver | `lib/Capabilities.pm` 1349, `Auth/Settings.pm` 1378 | Core | unit/auth, lint (parity series) | auth.capabilities |
| 34 | Per-path ACLs (`acls.json`), owner/read/write/draft/gated, address limits, history for a protected folder; private store outside docroot | `lib/Auth/Acl.pm` 1331, `lazysite-processor/acl.pm` 1161, `lib/Private.pm` 612, `ProtectedHistory.pm` 265 | Core | integration/06,110,124,236-241, lint/31 | access.acl |
| 35 | Address profiles (IP allow/deny for pages, groups, manager, sign-in) | `lib/Auth/Address*.pm` (5 files), `Manager/AddressProfiles.pm` | Mod | integration/144,145,280,281,285,286 | access.address |
| 36 | Domain-scoped access (domain-owned groups, confined callers) | `lib/Auth/DomainAccess.pm`, `Manager/Domains.pm` 2134 | Mod | integration/111,112,114-117,150,200,221 | access.domains |
| 37 | Deny-list (secrets, `*.pl`, `lazysite/` subtree) on every surface | `lib/Util.pm`, `Stores.pm` 283 | Core | integration/06-deny-consistency | core.deny |
| 38 | Service killswitches (`mcp_enabled`, `oauth_enabled`, `control_api_enabled`, `token_exchange_enabled`, `webdav_enabled`; default off) | `Manager/Services.pm`, `Config.pm` | Core | integration/28-service-killswitches | core.services |
| 39 | Sub-user delegation, account import (staged by partner, applied by operator), account page | `Manager/Users.pm` 653, `AccountImport.pm` 510, `Account.pm` 613 | Mod | unit/account(10), integration/212,253-256 | accounts |
| 40 | x402 payment gating (`payment: required`, `402.md`) and demo | `lazysite-processor/gates.pm`, `extensions/payment-demo.pl` 301 | Mod | unit/payments | pay.x402 |

### 1.4 Security hardening and rate limits

| # | Feature | Where | Class | Tests | Target |
|---|---|---|---|---|---|
| 41 | Security headers as data (nosniff, SAMEORIGIN, Referrer-Policy, `Vary: Cookie`, COOP, permissions policy with `permissions_policy_allow`) | `lib/SecurityHeaders.pm` 419 | Core | lint, unit/lib | core.headers |
| 42 | Bad-URL auto-blocker (count scanner probes per IP; block at 10 per 3600 s; list/unblock; audited) | `lib/BadUrl.pm` 609, `extensions/bad-url-blocker.pl` 101, `Manager/BadUrl.pm` | Mod | integration/14-bad-url-blocker | sec.badurl |
| 43 | Login rate limit (DB_File), form rate limit, upload limit, DAV per-IP limiter, control-API token bucket (burst 200, 20/s, 429 + `Retry-After`) | `lib/Auth/LoginRate.pm`, `extensions/login-rate-limit.pl` 57, `lazysite-dav.pl`, `manager-api.pl` | Core/Mod | unit/auth, unit/dav, integration | sec.ratelimit |
| 44 | CSRF (HMAC over user + hour bucket; method-keyed) | `Manager/Csrf.pm` | Core | lint/unit/manager | core.csrf |
| 45 | Request-body caps at the front door (64 MiB, `front_max_body_mb`) | `front-door.pm` | Core | integration | core.frontdoor |
| 46 | Single definition of request address (`trusted_proxies`, rightmost untrusted XFF hop) | `lib/Util.pm` | Core | integration/264,265,272 | core.address |

### 1.5 Manager UI (26 pages) and control API

| # | Feature | Where | Class | Tests | Target |
|---|---|---|---|---|---|
| 47 | Manager pages, all lazysite `.md` pages on a non-themeable layout calling the API via `fetch`: accounts-import, address-profiles, appearance, audit, backups, cache, config, connectors, data, domains, edit, extension-config, extensions, files, groups, handlers, index, nav, remap, sessions, stats, style-guide, submission, submissions, themes, users (26) plus extension pages (`extensions/odoo/manager`, `extensions/payments/manager`) | `starter/manager/` (39 files incl. assets), `lib/Manager/*` 34 files | Mod (UI) over Core (actions) | unit/manager(370), `tools/manager-layout-check.js` | manager.ui |
| 48 | Control API CGI: 210 core actions, cookie or Basic `user:lzs_token`, per-token capability gate, `actions-list`, `whoami` | `lazysite-manager-api.pl` 3867, `lib/ControlApi/Actions.pm` 1391 | Core | unit/manager, integration, lint/58 | api.control |
| 49 | File ops, locks (shared with DAV), mtime conflict, move re-keys ACL, copy, migrate-to-local, zip, upload, download | `Manager/Files.pm` 4222, `Upload.pm` 696, `PageCopy.pm` 431 | Core | unit/manager, integration/05,129 | files |
| 50 | Page validation (`validate_page`, `lazysite validate`) | `lib/Validate.pm` 1139, `tools/lazysite-validate.pl` | Mod | unit/lib | content.validate |
| 51 | Briefs (authoring sidecars `.brief`, `manage_briefs`) | `extensions/briefs.pl` 102, `Manager/Briefs.pm` | Mod | integration/05-brief-sidecar | ext.briefs |
| 52 | Nav editor (`nav.conf`) | `Manager/Nav.pm` 488 | Mod | unit/manager | manage.nav |
| 53 | Backups: content, full-system, site packages; restore; cross-domain restore | `Manager/Backups.pm` 1344, `SiteBackup.pm` 530, `SitePackage.pm` 1069 | Core/Mod | unit/manager, journey/06, integration | ops.backup |
| 54 | Config page, config-set allowlist (41 keys) | `Manager/Config.pm`, `starter/manager/config.md`; `lint/18` pins parity | Core | lint/18 | manage.config |
| 55 | Extension manager (enable/disable, config forms, actions) | `Manager/Extensions.pm` 2548, `lib/Extensions.pm`, `Extensions/*` | Core (the module system) | unit/extensions(61) | core.modules |
| 56 | Domains admin, pre-DNS preview, domain-check (SSRF-guarded), aliases, `lang_group` | `Manager/Domains.pm` 2134, `lib/DomainRewrites.pm` 220 | Mod | integration/16,17,18,172 | multisite |
| 57 | Notifications bell and notices | `lib/Notify.pm` 1609, `Manager/Notices.pm` | Mod | unit/notify(14) | notify.core |
| 58 | Audit trail writer and viewer (pipe-delimited, frozen) | `lib/Audit.pm` 206, `extensions/audit.pl` 733, `Manager/AuditTrail.pm` 629 | Core | integration/133, unit/manager | core.audit |

### 1.6 MCP server

`lazysite-mcp.pl` 5,475 lines. JSON-RPC 2.0 over Streamable HTTP, protocol `2025-11-25`, GET refused with
405, `tools/list` filtered to the caller's grant, per-tool annotations, 401 with `data.reason`.

* **108 core tools** in `%TOOLS` (`lazysite-mcp.pl:701-2745`, counted by script). 83 are twins of
  control-API actions (`mcp =>` key in `Actions.pm`, counted 79 single-line + 4 multi-line entries).
  25 exist only in MCP: `audit_site copy_file create_form create_page create_theme delete_file
  delete_page describe_capabilities install_theme invalidate_cache list_files move_file page_status
  preview_page read_file read_page rename_page replace_text search_files submit_feedback theme_tokens
  upload_file validate_page whoami write_file`.
* **+10 declared by the Odoo extension** (`odoo_status odoo_calls odoo_secret_set odoo_secret_clear
  odoo_bindings odoo_run odoo_confirm odoo_resume odoo_unknown_runs odoo_dismiss`,
  `extensions/odoo.pl:312-399`), added at load from the declared-action mirror
  (`lazysite-mcp.pl:2755-2775`). Payments declares 9 actions and no MCP twin.
* Tests: unit/mcp (60), integration/171, 256, 118, 119. Target: `transport.mcp`, a thin front-end
  over the action registry (the design FEATURES.md Part I states). Class: Mod.

### 1.7 WebDAV, forms, mail, data apps, payments, Odoo, notifications

| # | Feature | Where | Class | Tests | Target |
|---|---|---|---|---|---|
| 59 | WebDAV class 1+2 at `/dav` (own Basic auth, `dav_scope`, ACLs, deny-list, locks shared with manager, `lzs:sha256`) | `lazysite-dav.pl` 2880 | Mod | unit/dav(33), journey/05, integration/261,262 | transport.dav |
| 60 | Forms: `::: form` grammar, server-enforced rules sidecar, HMAC time token, honeypot, wizard steps and sections, double opt-in | `lazysite-processor/forms.pm` 1131, `extensions/form-handler.pl` 2259, `lib/FormVerify.pm` 230 | Mod | unit/forms(58), journey/03, integration/289 | forms |
| 61 | Handlers (`smtp`, `file`, `table`, `connector`, `odoo`, `notify`) and schedule | `lib/Handlers.pm` 3254, `Manager/Connectors.pm` 1121, `tools/lazysite-handlers.pl` 274 | Mod | integration/100,195,206,210, unit/forms | handlers |
| 62 | SMTP delivery, SMTP validate action, mail templates, email check (DNS/mailbox) | `extensions/form-smtp.pl` 914, `lib/FormMail.pm` 158, `EmailCheck.pm` 622, `Mail.pm` 134 | Mod | unit/forms, unit/extensions | mail |
| 63 | Notification outbox, one-click unsubscribe, XMPP delivery | `lib/Outbox.pm` 1666, `Unsubscribe.pm` 169, `extensions/notify-xmpp.pl` 178 | Mod | unit/notify, integration/247,248,260 | notify.* |
| 64 | Data tables: YAML descriptors, SQLite, typed fields, bindings `db:`, change stamps, safety export on drop, wizards, row history, CSV, domain scoping | `lib/Data/*` 15 files, `Manager/Data.pm` 1832, `lazysite-data.pl` 508, `extensions/data.pl` 244 | Mod | unit/data(57), integration/115,127 | ext.data |
| 65 | Payments (Stripe hosted page, signed webhook, attempt records, hand-off to Odoo) | `lazysite-pay.pl` 601, `extensions/payments.pl` 305, `extensions/payments/lib` 10 files | Mod | unit/payments(31), `t/lib/FakeStripe.pm` | ext.payments |
| 66 | Odoo: named operations via OOM, bindings, plans, visitor key, basket, session credential | `lazysite-odoo.pl` 1396, `extensions/odoo.pl` 710, `extensions/odoo/lib` 29 files, `lib/WarmFork.pm` 417 | Mod | unit/odoo(136), integration/170-174, `ext-compat.sh` | ext.odoo |

### 1.8 History, git-sync, stats, logs

| # | Feature | Where | Class | Tests | Target |
|---|---|---|---|---|---|
| 67 | Content history in git at `lazysite/git/`, restore through the save path | `lib/Git.pm` 758, `extensions/content-history.pl` 240 | Mod | `t/unit/lib/18-git-guarantee.t`, unit/extensions | ext.history |
| 68 | git-sync to a private remote (push, pull, keep mine/theirs, GIT_ASKPASS) | `extensions/git-sync.pl` 808 | Mod | unit/extensions | ext.git-sync |
| 69 | First-party access log (JSONL, anonymised), `AccessLog.pm` for non-processor surfaces | `lazysite-processor/access-log.pm` 351, `lib/AccessLog.pm` 118 | Core | integration/14-access-log | core.accesslog |
| 70 | Visitor analytics: day/month rollups, trails, classes (`unattributed`, `no_agent`, `scanner`), `analyse_visitors` | `extensions/stats.pl` 3878 | Mod | unit/extensions, integration/134 | ext.stats |
| 71 | Log forwarding to syslog, log levels | `extensions/log.pl` 80, `lib/Util.pm` | Mod | unit/lib | ext.log |
| 72 | Link audit of a docroot | `extensions/audit.pl` (see 58) | Mod | unit/extensions | ext.linkaudit |

### 1.9 Runtime services, installer, vhost generators, CLI

| # | Feature | Where | Class | Tests | Target |
|---|---|---|---|---|---|
| 73 | `lazysited` daemon: supervisor, timer, scheduler, jobs | `tools/lazysited.pl`, `lib/Daemon/*` 4 files, `extensions/daemon.pl` 219 | Mod | unit/daemon(22) | ext.daemon |
| 74 | Per-site FastCGI pool (`lazysite-pool.pl` 503, `lazysite@.service`), pool limits (`tools/pool-limits.defaults`) | `tools/lazysite-pool.pl`, `debian/lazysite@.service` | Mod | integration/15, tools (pool: 21 files) | runtime.pool |
| 75 | Warm-fork parent for the Odoo endpoint | `lib/WarmFork.pm`, `WarmFork/Wire.pm` | Mod | unit/odoo | runtime.warmfork |
| 76 | Installer: manifest-driven, classification buckets (`code` 336, `seed` 21 in the stale 0.15.4 manifest), upgrade-aware, backup before change, `--restore`, `--restore-full`, channels `edge<beta<stable<certified`, `--force`, `--force-security` | `install.pl` 4116, `tools/build-manifest.pl`, `dist/config/classification.json` | Core (ops) | tools(364), journey/01,06, smoke | install |
| 77 | Site create/move/registry (`/etc/lazysite/sites.d/`) | `tools/lazysite-site-create.pl` 337, `lazysite-site-move.pl` 534, `lazysite-site.pl` 113 | Mod | tools (site-move: 2) | ops.site |
| 78 | nginx vhost generator (`add`/`remove`) | `tools/lazysite-nginx-vhost.pl` 377, `installers/nginx` | Mod | t/tools/31-webserver-glue | gen.nginx |
| 79 | Apache vhost generator | `tools/lazysite-apache-vhost.pl` 373, `installers/apache` 4 templates | Mod | t/tools/31 | gen.apache |
| 80 | Hestia domain integrator (`add`/`remove`/`list`, root-run, drops to panel user) | `tools/lazysite-hestia-domain.pl` 5293, `installers/hestia` | Mod | tools (hestia: 14 files), t/tools/30-hestia-pkg | gen.hestia |
| 81 | Docker image and compose (per-site user, waker, spawn) | `installers/docker/` | Mod | tools (docker: 2), `tools/docker-smoke.sh` | gen.docker |
| 82 | Health/permissions doctor `lazysite check` (`--fix`, `--check-acl URL`, `--dependencies`) | `tools/lazysite-check.pl` 6744 | Core (ops) | tools (check: 62 files) | ops.check |
| 83 | Dev server (`--auto-index`, `--pool`, no-cache default) | `tools/lazysite-server.pl` 1586 | Mod | unit/tools | tool.devserver |
| 84 | Offline bundle apply, ACL CLI, compliance CLI, domains CLI, fix-perms | `tools/lazysite-bundle-apply.pl` 160, `lazysite-acl.pl` 744, `lazysite-compliance.pl` 468, `lazysite-domains.pl` 219, `lazysite-fix-perms.pl` 60 | Mod | tools | tool.* |

Core-versus-module tally from the table (my classification): about 20 rows Core, about 55 Mod.
That split is a judgement; the code already agrees on much of it, because 20 features ship as
`extensions/*.pl` today.

### 1.10 Bundled extensions (20 `.pl` in `extensions/`)

`app-offline`, `audit`, `bad-url-blocker`, `briefs`, `content-history`, `daemon`, `data`,
`form-handler`, `form-smtp`, `git-sync`, `log`, `login-rate-limit`, `notify-xmpp`, `odoo`, `oidc`,
`pandoc`, `payment-demo`, `payments`, `remap`, `stats`. Four have a payload tree
(`app-offline/`, `odoo/`, `oidc/`, `payments/`; 42 `.pm`, 14,934 lines). FEATURES.md and
`docs/reference/control-api-actions.md:10` say "fourteen bundled units"; the tree has 20.

---

## 2. Control API actions (210) and MCP tools (108 + 10)

Counted by script from `lib/Lazysite/ControlApi/Actions.pm` (`%ACTION`, lines 420-989; 203 one-line
entries + 7 multi-line entries at 493, 686, 704, 761, 821, 830, 844). `t/lint/58` re-extracts the
dispatcher in `lazysite-manager-api.pl` and fails on any difference, so the table is the
authority.

Flags (single-line entries only, so a floor): mutating 116, with a cookie capability 127,
cookie-only (a human at a browser) 25, destructive 20, instance-wide 29, scoped 27, self (`me-*`) 19,
changes-access 6, content-write 10, with an MCP twin 83 (all 210 incl. multi-line).

Families by prefix, largest first: `data-*` 28, `me-*` 19, `form-*` 13, `site-*` 8,
`layout(s)-*` 10, `connector-*` 6, `domain(s)-*` 7, `extension-*` 6, `git-*` 6, `accounts-*` 5,
`backup-*` 5, `page-*` 5, `theme(s)-*` 7, `bad-url-*` 4, `preview-*` 4, then the remainder in families of 1 to 3.
Extension-declared on top: payments 9 (`payments-*`), Odoo 11 (`odoo-*`; 10 with an MCP twin).

Published-name consequences for a rewrite: 210 + 20 action names, 108 + 10 tool names, 33 capability
names, with the `cookie_cap`, `mcp`, `mutates`, `destructive`, `scoped` metadata, `params` (name,
`in`, `required`) and the audit rule ("audited when it mutates, with listed exceptions",
`Actions.pm:1354`). `actions-list` and `describe_capabilities` return this table at runtime, so
clients can discover it; any change shows up to agents immediately.

Compatibility history to carry:

* `plugin-list/-read/-save/-action/-enable/-disable` and `?plugin=`: **refused since 0.16.4**; no
  alias exists to keep (`UPGRADE.md:1063-1066`; grep of `lib/` and the CGIs for `plugin-` returns
  nothing). Audit rows written before 0.16.4 stay `plugin-*`; log filters must match both
  (`UPGRADE.md:1067-1072`).
* `address-lists`, `address-list-set`, `address-list-delete`, `list_address_lists`: refused with a
  message naming the new name (`Actions.pm:1332-1346`; used at `lazysite-manager-api.pl:1395,3078`
  and `lazysite-mcp.pl:5130`).
* Older renames with no alias: `/manager/plugins`, `/manager/plugin-config` (now `/manager/extensions`,
  `/manager/extension-config`).

---

## 3. Published interfaces that must stay compatible or get a migration path

ADR 0008 (`docs/adr/0008-stable-compatibility-freeze.md`, **Status: Proposed**) lists nine frozen
surfaces, "additive only within a stable major". Its explicit non-contract list is the room a
rewrite has: internal Perl module layout, cache formats and locations, log formats other than the
audit trail, manager HTML/CSS/JS internals, starter content and shipped layouts, English chrome
wording (the `i18n/<lang>.json` mechanism is frozen). Note ADR 0008 predates the extension
contract; its list does not name extension descriptors (`--describe`, `owns`, hooks), which a
third-party extension would also depend on.

| Interface | Count | Source and note |
|---|---|---|
| Public CGI entry points | 12 | `lazysite-{processor,auth,manager-api,mcp,dav,oauth,oidc,data,pay,odoo,front}.pl` plus the form handler (`extensions/form-handler.pl`) |
| Front-end contract | 7 numbered duties | `docs/reference/webserver-wiring.md:62-135` (serve files directly; misses to the processor via the auth wrapper or to the pool; `/cgi-bin/*.pl` as CGI, `/dav` to `lazysite-dav.pl`; strip trust headers (recommended); deny `/lazysite/` and hand 29 source extensions to the engine; `DOCUMENT_ROOT` and `REDIRECT_URL`; hand existing files to the wrapper once an ACL store exists). Pinned by `t/lint/31,39,131`, `t/integration/81,96,824` |
| Source types handed to the engine | 29 | `md url brief bak swp swo orig old tmp conf ini env pem key pl pm cgi fcgi phtml php php3 php4 php5 phps phar htaccess htpasswd` (webserver-wiring:78-90; counted: 29) |
| URL scheme | fixed paths | `/<page>` (and `/page.md` rendered as `/page`), `/index`, `/lazysite/*` denied, `/manager/*` (26 pages), `/login /claim /forgot /account /logout` and `402/403/404` system routes (11 templates), `/dav`, `/cgi-bin/lazysite-*.pl`, `/sitemap.xml /llms.txt /robots.txt? /feed.rss /feed.atom` (registries), OAuth discovery under `/.well-known/` (not verified in detail), `/assets`, `lazysite-assets/` theme mirror, `?v=` hash (SM1533) |
| Manager API actions | 210 core + 20 declared | section 2 |
| MCP tools | 108 core + 10 declared | section 2 |
| Capabilities | 33 action + 4 channel = 37 | `docs/reference/capability-map.md` (33 rows counted by script) |
| `lazysite.conf` keys | not enumerated; 41 settable through `config-set` | allowlist at `Manager/Config.pm:~318-334`; the conf is a flat `key: value` file with block lists (`extensions:`); the processor, auth, DAV and extensions each read their own keys, so the full set is spread over code (not verified as a single list) |
| Other conf files | 10+ | `lazysite/lazysite.conf`, `nav.conf`, `forms/<name>.conf`, `handlers.conf`, `smtp.conf`, `schedule.conf`, `notify.conf`, `payments.conf`, `odoo.conf`, `stats.conf`, `git-sync.conf`, `notify-xmpp.conf`, `auth/{users,groups,groups-settings.json,user-settings.json,acls.json,sessions.jsonl,revoked.json,.secret}`, `/etc/lazysite/sites.d/*`, `/etc/lazysite/pools/*.conf`, `/etc/lazysite/daemon/*.conf` |
| On-disk site layout | per site | `OPERATOR.md:8-25`: docroot, sibling cgi-bin, `../lib`, `../extensions`, `../tools`, `lazysite/` (auth, cache, logs, forms, layouts, templates, manager, db, stats, git, backups, locks, payments, odoo, extensions.index.json, .install-state.json). Engine tree may be moved beside the docroot (SM293: "OUTSIDE WINS", `lazysite-processor.pl:~120`) |
| Front-matter keys | 22 engine keys + free keys | `front-matter.pm:492-496` (`auth auth_groups payment form register tt_page_var sections query_params layout theme title subtitle meta_title meta_desc date search api raw content_type ttl redirect lang`) plus `tags`, `aliases`, `aliases_temp`, `nocache`, `translated_from`, `payment_*`; any other `key: value` or list is exposed to the layout |
| Fenced constructs | 7 | `::: classname`, `::: include`, `::: oembed`, `::: form`, `::: qr`, `::: NAME` components, ` ```lang ` |
| Layout contract | named | `page_title`, `site_name`, `content`, `nav`, `theme_assets`, `theme_css`, `languages`, `t`, `page_lang`, `_raw` twins and the `json` filter (ADR 0008 item 3; FEATURES.md:199-214); layout.json `tokens` and `requires` |
| Registries | 4 shipped (+ custom) | sitemap.xml, llms.txt, feed.rss, feed.atom; `templates/registries/NAME.tt` |
| Extension contract | descriptors | `--describe` JSON (`config`, `actions`, `api_actions`, `owns`: config_keys, storage, endpoints, capabilities, deps, hooks, requires); 15 hook kinds in `%KINDS` (`Extensions/Hooks.pm`), 13 marked live |
| `lazysite` CLI verbs | 19 | `provision upgrade reinstall backups starter channel policy sites check repair probe users acl handlers validate migrate-engine-tree dev demo version` (`tools/lazysite-cli.pl:47-98`), plus `help`; `upgrade --all` and its `--force`/`--force-security` |
| Other CLI commands | 20 `tools/lazysite-*.pl` | acl, apache-vhost, bundle-apply, check, cli, compliance, domains, fix-perms, handlers, hestia-domain, lazysited, nginx-vhost, pool, review-verify, server, site-create, site-move, site, users, validate; `install.pl` (`--mode provision|upgrade|reinstall`, `--restore`, `--restore-full`, `--channel`, `--dry-run`, `--channel-check` exit codes) |
| Man pages | 7 | `lazysite`, `lazysite-check`, `lazysite-users`, `lazysite-install` (common), `lazysite-hestia-domain`, `lazysite-apache-vhost`, `lazysite-nginx-vhost` (`debian/*.manpages`, generated by `tools/gen-manpages.pl`). The `lazysite-odoo` deb ships none |
| `.deb` packages | 5 | `lazysite-common`, `lazysite-hestia`, `lazysite-apache`, `lazysite-nginx`, `lazysite-odoo` (`debian/control:12,66,97,127,161`); all `Architecture: all`. `Depends` in common: `perl`, `libtemplate-perl`, `libtext-multimarkdown-perl` only |
| Systemd units | 2 families | `lazysite@.service` (pool), `lazysited@<domain>.timer` |
| Audit record | frozen | `ts | user | action | target | ip | status | origin [| detail]`; origins `ui api dav mcp cli install` (FEATURES.md:626-640). Frozen by ADR 0008 as a compliance surface |
| Release artefacts | 4 | `lazysite-<ver>.tar.gz` (+ `.sha256`), `lazysite-*_<ver>-1_all.deb` x5, `lazysite-skill-<ver>.zip`, `release-manifest.json` + `sbom.json` |
| Environment variables | not counted | `LAZYSITE_CACHE_DIR`, `LAZYSITE_NOCACHE`, `LAZYSITE_FCGI_WORKERS`, `LAZYSITE_FCGI_MAX_REQUESTS`, `LAZYSITE_PROCESSOR`, `LAZYSITE_AUTH_TRUSTED`, `LAZYSITE_EXTENSION_DIRS`, `LAZYSITE_LOG_LEVEL`, `LAZYSITE_LOG_FORMAT`, `LAZYSITE_DEV_SERVER`, `FRONT_DOOR` |

Migration facts already on record that a rewrite must keep honouring: the in-place `plugins/` to
`extensions/` move (0.16.4), the engine tree moving outside the docroot (SM293, both layouts
work), legacy 3-field cookies and unsalted hashes (auto-rehash), `manager_groups` conf retired
(SM138), and the 0.9.0 breaking posture change (remote surfaces default off).

---

## 4. Non-functional constraints a rewrite inherits

**Security (`SECURITY.md`, `docs/SECURITY.md` 8,556 lines).**
* Coordinated disclosure through GitHub private advisories; acknowledge in 48 h, fix timeline in 7
  days for critical (SECURITY.md:14-30).
* STRIDE and ASVS L1 threat model, 13 trust boundaries; a "significant-change assessment" register
  (`docs/SECURITY.md:221`) means any change to a trust boundary needs a dated entry.
* Fail-closed on secrets and CSPRNG; fail-open on availability auxiliaries (FEATURES.md:62-64). Hard
  invariants: trust gate on every surface that reads a trust header (`t/lint/38`); credential check
  before any state gate (no enumeration oracle); single-use hashed secrets under lock; constant-time
  compares; atomic, zero-byte-refusing, realpath-guarded writes; `EVAL_PERL => 0`; SSRF guard on
  every outbound fetch; deny-list on reads and writes; no directory listing; protected content
  moved out of the docroot.
* ADR 0007 / 0011: penetration test deferred and renewed; not a blocker but recorded.

**Reliability (`docs/RELIABILITY.md`).** Page serve 99.9% monthly (about 43 min budget), manager and
DAV 99.5% with p99 under 2 s (about 3 h 40 min); RTO 4 h; RPO 24 h content and auth/config, 0 for
code. Evidence mapped to tests: `integration/13-write-failure.t` (disk-full torn writes),
`13-layout-compile-cache.t`, die-guard 500 in the processor. Restore rehearsal is required once per
stable cycle and the latest (2026-11-11, 0.16.12) restored in 743 ms with one command
(`install.pl --restore-full`). Availability is measured from the first-party access log, so that log
is itself a contract. Open item recorded there: backups are written inside the docroot they protect
(SM602).

**Accessibility (`docs/ACCESSIBILITY.md`).** Target WCAG 2.1 AA for the manager UI and default
theme; contrast computed (`docs/reference/manager-colour-contrast.md`), visible focus, landmarks,
`aria-label` on icon controls. Unverified and listed as such: assistive-technology testing, modal
and palette focus trap, `prefers-reduced-motion`, WCAG 2.2. Forms emit `<fieldset>`, `<legend>`,
`aria-describedby`.

**Compliance (`docs/POLICY.md`, `docs/DECLARATION-OF-CONFORMITY.md`, `docs/compliance/` 6 files).**
Regime "Commercial": EU CRA 2024/2847 Art. 13. Status table: SBOM in place (strict gate); CVD in
place; Declaration of Conformity drafted and unsigned (stamped to 0.17.0, signed at the certified cut,
ADR 0010); Annex VII technical file started (`TECHNICAL-FILE.md`); five-year support from 0.7.0
(ends 2031-07-10); signed releases (Sigstore/cosign) pending; CE marking due 11 Dec 2027; OpenChain
policies pending. A rewrite replaces the code the Declaration's evidence column points at
(`docs/SECURITY.md`, `docs/architecture/security.md`, the lints), so the declaration would need
restamping and the technical file re-walking.

**Release discipline (`docs/PATH-TO-STABLE.md`, ADR 0002, 0005, 0010).** One release carrying as many
fixes as can land, tested in a single pass, promoted edge to beta to stable; tags are immutable;
channels `edge < beta < stable < certified` are enforced by the installer. PATH-TO-STABLE's stated
lever is "fix the class, not the instance": a fix is not finished without a lint that stops the
class (`t/lint/45-48` written that way). A rewrite inherits the 234 lint files as the project's
institutional memory of those classes.

**Dependency policy.** `dist/config/sbom-deps.json`: 69 declared modules, 29 core and 40 non-core.
`tools/manifest-to-sbom.pl --strict` fails a release if the shipped code imports anything not
declared. Non-core: Archive::Zip, Cpanel::JSON::XS, Crypt::PK::{ECC,Ed25519,RSA}, DBD::SQLite, DBI,
FCGI, FCGI::ProcManager, HTTP::Request, IO::Socket::SSL, LWP::Protocol::https, LWP::UserAgent,
Net::DNS, Net::SSLeay, Net::XMPP, 18 `Odoo::*` (OOM), Template, Template::Filters,
Template::Parser, Text::MultiMarkdown, URI, YAML::PP. Policy stance (FEATURES.md:52-62): near-core
Perl, Debian-packaged, heavy modules lazy-required, no CDN, no trackers, no build step, no database
for core content. Only 3 hard `Depends` on `lazysite-common`. SQLite is tier zero for the data
extension only. A rewrite that adds a dependency (a PSGI server, a Perl OO framework, a templating
engine other than Template Toolkit) must add an SBOM entry, a Debian package name and a licence, and
must not break the Debian-packaged-only rule without an ADR.

**Packaging (`debian/`).** 5 `.deb`s, all architecture-independent, lintian-clean, smoke-tested from
the extracted deb; installing or upgrading a deb never touches a site tree; `provision` and
single-site `upgrade` refuse to run as root, `upgrade --all` drops to each site's owner
(SM139). Payload at `/usr/share/lazysite`; CLI `/usr/bin/lazysite`; registry `/etc/lazysite/sites.d/`.
Man pages are generated at release and not committed. `release-manifest.json` classifies every shipped
file into a bucket (`code`, `seed`, ...); on upgrade code is overwritten and an edited seed is
kept. A new file layout therefore needs new classification rules (`dist/config/classification.json`)
and an upgrade path for every installed site.

**Performance.** Measured in FEATURES.md:1880: cache hit 62.2 ms as CGI, 0.4 ms pooled. Bench gate
`tools/bench.pl` is host-relative; baselines in `dist/config/bench-baseline*.json`. Odoo endpoint timing
is treated by the owner as a project risk (CHANGELOG Unreleased, n987/n986).

**Test and gate discipline in force.** Coverage floors 75% statements / 62% branches over 8 gated
CGIs; perlcritic severity 3 plus security; changed-code perltidy; `shellcheck -S error`; secrets gate;
retired-terms lint; strict SBOM; man-page check; a test that cannot do its work fails and never skips
(n984, n985). Runners keep to two cores (n983). A rewrite that changes the file set breaks the
coverage tooling (it measures the CGIs through subprocesses: `tools/coverage*.sh`).

**Hosting constraint.** The product is operated on shared hosts (Hestia, plain Apache/nginx, Docker),
so the CGI mode with no resident process must keep working: "plain CGI remains the default and the
baseline" (FEATURES.md:17-18).

---

## 5. Test estate

Counted with `find ... -name '*.t'` (excluding `t/vendor`). Total **2,123** `.t` files, **289,587**
lines. (The changelog item SM1548 quotes "2,059 files and 35,000 tests" for 7 Dec 2026; the figure
here is a later tree count of files, not assertions. Assertion count not measured.)

| Directory | Files | Lines | What it asserts | Black-box value for a new core |
|---|---|---|---|---|
| `t/journey/` | 6 | 779 | whole-cycle flows through the CGIs: new-site setup, auth flow (cookie, protected page, rotate secret), form delivery, edge cases, WebDAV publish, pre-rename site upgrades in place | **High**; the smallest and clearest parity set. Written against CGI I/O plus `TestHelper` (`run_child`) |
| `t/smoke/` | 2 | 289 | every starter page renders; every shipped program answers when run as deployed | **High** |
| `t/integration/` | 290 | 45,815 | behaviour of the CGIs and front ends together, many against real Apache/nginx harnesses (`t/lib/ApacheHarness.pm`, `NginxHarness.pm`, `MiniFcgi.pm`); named by behaviour ("an unreadable ACL store governs every path") | **High to medium**; about 251 spawn processes, 43 use HTTP/harness code, 66 `use Lazysite::*` and 21 call underscore-private subs (heuristic) |
| `t/unit/` | 1,226 | 166,965 | per area, see below; despite the name most drive a CGI or tool as a subprocess | **Mixed** |
| `t/lint/` | 234 | 27,034 | static checks over source, docs, templates, parity of tables (action table vs dispatcher `58`, conf keys vs allowlist `18`, vhost vs front door `39`, trust-header gating `38`, source list `131`, no OOM names in lazysite `240`/`262`, extension hooks `321`, endpoint kit `351`, file scope `215`) | **Low as tests, high as a requirements list**; they read current source and will fail against any new layout, but each names a rule the new core must still satisfy |
| `t/tools/` | 364 | 48,668 | release, install, upgrade, packaging, coverage, gate, check, Hestia, pool, docker tooling | **Medium**; the installer and `lazysite check` tests are black-box over files on disk and carry over if the on-disk layout does; release-tooling tests do not |
| `t/run-all.t`, `t/tiers/monthly.list` | 1 + 1 list | 37 | the runner and the monthly tier list | n/a |

`t/unit` by area: manager 370 (48,826 lines), odoo 136, processor 123, lib 84, users 75, mcp 60,
extensions 61, forms 58, data 57, auth 57, dav 33, payments 31, tools 29, daemon 22, notify 14,
account 10, oauth 5, render 1.

Heuristic per-directory profile (regex on file text, so an upper bound for each trait; script
`tmp/inv-tests.pl`):

| Dir | files | `use/require Lazysite::` | spawns process | names a CGI by file | HTTP/harness |
|---|---|---|---|---|---|
| integration | 290 | 66 | 251 | 186 | 43 |
| journey | 6 | 1 | 6 | 2 | 0 |
| lint | 234 | 54 | 181 | 82 | 5 |
| smoke | 2 | 0 | 2 | 1 | 0 |
| tools | 364 | 37 | 304 | 33 | 12 |
| unit (all) | 1,226 | 673 | about 862 | 356 | 28 |

Reading it:

* **Black-box candidates.** Anything that sets `DOCUMENT_ROOT`, CGI environment variables and stdin,
  runs `lazysite-processor.pl`, `lazysite-auth.pl`, `lazysite-manager-api.pl`, `lazysite-mcp.pl`,
  `lazysite-dav.pl`, `lazysite-oauth.pl`, `lazysite-data.pl` as a child and reads the response, plus
  `tools/lazysite-users.pl --api`. These need only the CGI contract and the on-disk layout. Estimate:
  about 1,000 of the 1,226 unit files and most of integration, journey and smoke, because the
  per-area suites drive the same CGIs (basis: the spawn and CGI-name columns; not verified file by
  file). Their fixtures write site state directly (users, groups, `groups-settings.json`,
  `acls.json`) through `TestHelper` (`grant_caps`, `add_account`, `setup_auth_site`), so the **on-disk
  state formats are part of what the tests pin**, which matches the "on-disk site layout" row of
  section 3.
* **White-box.** About 830 files (39%) `use` or `require` `Lazysite::*` directly, concentrated in
  unit/manager (217 of 370), unit/odoo (119 of 136), unit/lib (76 of 84), unit/data (53 of 57),
  unit/payments (30 of 31), unit/auth (30 of 57), and in `t/lib/` doubles tied to current internals
  (`FakeOomPay.pm`, `FakeOomShop.pm`, `OdooInject.pm`, `RecorderCopy.pm`, `FileScope.pm`,
  `DavDieBeforeRename.pm`, `CrashHook.pm`). `t/lint/215` pins the processor's shared file scope.
  These die with the module layout. They would need to be re-pointed or re-written, but each still
  states a behavioural rule worth keeping.
* **Test doubles that are interface fixtures** (reusable): `FakeStripe.pm`, `ApacheHarness.pm`,
  `NginxHarness.pm`, `MiniFcgi.pm`, `PasskeyFixture.pm`, `t/vendor/oom/` (pinned OOM snapshot).
* **Coverage** is measured through the CGIs (subprocess), so the coverage floors are already an
  external-behaviour measure for 8 CGIs; `dist/config/coverage-floor*` hold the floors.

Proposed parity-test split (my recommendation, cost stated): first run the 6 journey + 2 smoke +
integration files that spawn only CGIs against the new core with an adapter that maps the current
CGI file names onto the new core's entry points. The cost is the adapter and the on-disk fixtures;
the benefit is a measurable "percent of 298 files green" parity number from day one. Unit files that
use `Lazysite::*` should be classified rather than ported; a classification script over this
inventory (spawn only, use-lib only, both) is a day's work and is not done here.

---

## 6. Parity checklist by module (what "done" means)

Each line is one module with its acceptance set, taken from sections 1 to 5.

| Target module | Acceptance (black-box) | Test dirs |
|---|---|---|
| core.request/render/cache/layout | 22 front-matter keys, 7 fenced constructs, 4 registries, cache bypass rules, raw/api, fallback layout, system pages | unit/processor, unit/render, integration 01-27, smoke |
| auth.* | cookie, token, OAuth, OIDC, passkey, TOTP, claim, sessions, revocation, trust gate | unit/auth, users, oauth, account, journey/02 |
| access.* | capabilities (37), ACLs, address profiles, domain confinement, deny-list | unit/auth, integration 06, 110-117, 124-128, 144-145, 195-286 |
| api.control | 210 + 20 actions with params, gating, audit, CSRF, rate limit | unit/manager (370), lint/58 |
| transport.mcp | 108 + 10 tools, schemas, annotations, 401 reasons | unit/mcp (60) |
| transport.dav | class 1+2, locks shared with manager, scope, ACL | unit/dav (33), journey/05 |
| forms, handlers, mail, notify | grammar, server rules, handler types, outbox, XMPP | unit/forms, notify |
| ext.data, ext.payments, ext.odoo | tables/bindings/doors, Stripe flow, Odoo operations | unit/data, payments, odoo |
| ext.stats, history, git-sync, audit, log | analytics counters sum, git history, sync, audit format | unit/extensions, lib/18 |
| runtime.* | CGI, FastCGI, pool, warm-fork, daemon | integration/15, unit/daemon |
| install, gen.*, ops.check, CLI | provision/upgrade/restore, vhost generators, check, 19 verbs, 7 man pages, 5 debs | tools/, journey/01,06 |

## 7. Open points for the owner

1. ADR 0008 is still "Proposed". Ratifying it before a rewrite decides which of section 3 is frozen
   and which is free.
2. Whether the single-file deployable processor (no project modules on the render path) stays a
   requirement. It is the main reason the core is 20 shared-scope parts rather than modules.
3. Whether the 20 bundled extensions count as "modules to port" or already are the module system.
   The tree supports the latter: 12,163 lines of extension `.pl` plus 14,934 of payload already load
   through descriptors and hooks.
4. FEATURES.md is partly stale (items in the summary); the checklist should be regenerated from
   `Actions.pm`, `Capabilities.pm` and the CLI POD rather than from prose.

## Not verified

* The full `lazysite.conf` key set (only the 41-key `config-set` allowlist and the front-matter key
  list were counted).
* Exact URL list under `/.well-known/` and whether `robots.txt` is a registry output
  (`FrontDoor.pm` names it among five retired registry routes).
* Per-file test-to-feature mapping beyond directory level and filename keywords.
* Assertion counts per test file; whether a given test drives only CGI I/O.
* The lines of the Odoo and payments payload per module (only the totals).
