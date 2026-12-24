# Module map: every current feature to core or a module

Status: **PROPOSED**, spec draft 4. Sources: the feature inventory (05 §1, features #1 to #84),
the extension study (02 §3, the 20 extensions), the architecture map (01 §1-2).
Point and capability names are those of `MODULE-SPEC.md` sections 6 and 9; the
script `tmp/spec-check.pl` checks that every
point and capability named in the tables below exists there.

## 1. Summary

1. 51 target modules plus the core. 28 are `system` (ship in
   `lazysite-common`, always on), 22 `bundled` (switchable), 1 `separate`
   (`odoo`, its own `.deb` as today).
2. Every point a module needs is in the catalogue (checked by
   `tmp/spec-check.pl`). Fifteen of the points used are NEW, each because a
   current feature is a core special case or a hand-kept list today; section 6
   names the feature that motivates each. No feature needed an `around` point.
3. Waves follow `MIGRATION.md`: W1 pilot modules (phase 3), W2 extension
   endpoints (phase 4), W3 doors and the action registry (phase 5), W4
   forms, mail, notifications, history, statistics (phase 6), W5 identity
   surfaces and WebDAV (phase 7), W6 the render path and Odoo (phase 8).
4. Several current extensions are not modules here: `login-rate-limit`,
   `daemon` and `log` become core (section 4), honouring the decision register
   on the rate limiter (02 §4).
5. Fifteen items are flagged "not verified" or unresolved in section 8, where
   the evidence did not reach the code.
6. A module may depend on a module of a later wave: from phase 1 every module
   exists as an adopted manifest over code still in the old engine
   (`MIGRATION.md` 3.2); the wave is when its code moves.
7. Seven modules are in the isolated tier (MODULE-SPEC 10.3): those holding
   `net.socket` or `process.exec` or with an `io_deps` entry (`git-sync`,
   `history`, `mail`, `mail-smtp`, `notify-xmpp`, `odoo`, `pandoc`). Modules
   whose only outside reach is HTTP core performs or an outside-service secret
   are in-process (owner decision D37; draft 3 isolated eight more and made
   `render` an exception). The first isolated module moves in W2 (`pandoc`,
   `MIGRATION.md` phase 4).
8. Every module's first version under this specification is `1.0.0`.
9. Draft 3 splits today's forms (about 4,700 lines) into `forms` (block,
   submit, storage, actions), `forms-verify` (hold and consent) and
   `forms-upload` (files sent with a form), after a blind author could port
   only the submit path in one pass (`../review/05`, owner decision D34). The
   rows of `forms`, `handlers` and `mail` were re-derived from what that
   author's code needed.

## 2. Modules

Columns: **Points** are the points the module contributes to (`docs.file` and
`tests.dir` apply to every module and are not repeated). **Module
capabilities** is the manifest `capabilities` list, including the contribution
capability of every point in **Points** (MODULE-SPEC 6.3 "Contributes with").
**Elevated** repeats the elevated ones (MODULE-SPEC 9.1), which form the
initial policy allowlist (section 7). **Tier** is computed from the
capabilities (MODULE-SPEC 10.3 T-1), checked by `tmp/spec-check.pl`.

| Module | Class | Tier | Wave | Depends | Points | Module capabilities | Elevated | Notes |
|---|---|---|---|---|---|---|---|---|
| `access` | system | in-process | W3 | `manager` | `api.action`, `cli.verb` | `acl.write`, `acl.query`, `identity.read`, `action.serve`, `cli.verb` | `acl.write` | Per-path ACL and private-store management actions; CLI `acl` (`tools/lazysite-acl.pl`). The ACL decision itself is core (CORE 5.5) |
| `accounts` | system | in-process | W3 | `manager` | `api.action`, `manager.page`, `cli.verb`, `storage.area` | `users.read`, `users.write`, `sessions.manage`, `identity.read`, `acl.query`, `storage.own`, `mail.send`, `action.serve`, `ui.page`, `cli.verb` | `users.read`, `users.write`, `sessions.manage` | Users, groups, sub-user delegation, account import (staged), sessions page; `me-*` (19) and `accounts-*` (5) actions as legacy names; CLI `users`; relay |
| `address-profiles` | system | in-process | W3 | `manager` | `api.action`, `manager.page` | `acl.write`, `acl.query`, `identity.read`, `action.serve`, `ui.page` | `acl.write` | Management only; the address-set decision is core |
| `aliases` | system | in-process | W1 | none | `request.unmatched`, `content.changed`, `front_matter.key`, `storage.area` | `storage.own`, `content.read`, `hook.fallback`, `hook.content` | none | Legacy front-matter keys `aliases`, `aliases_temp`; the alias map (today `lazysite/aliases.json` and `aliases/<root>.json`, SM440) moves to the `aliases/` area by a `pre` migration |
| `app-offline` | bundled | in-process | W6 | `odoo` | `render.asset`, `template.var`, `config.key` | `asset.serve`, `render.var` | none | The core config and `app.pm` lines naming it (02 §3) become its own config keys |
| `audit-trail` | system | in-process | W3 | `manager` | `api.action`, `manager.page` | `audit.read`, `identity.read`, `action.serve`, `ui.page` | `audit.read` | Viewer only; the writer is core |
| `auth-passkey` | bundled | in-process | W5 | `auth-web` | `request.route`, `api.action` | `auth.flows`, `identity.read`, `request.body`, `route.serve`, `action.serve` | `auth.flows` | WebAuthn via CryptX (`deps.perl`); core verifies |
| `auth-totp` | bundled | in-process | W5 | `auth-web` | `request.route`, `api.action` | `auth.flows`, `identity.read`, `request.body`, `route.serve`, `action.serve` | `auth.flows` | TOTP and recovery codes |
| `auth-web` | system | in-process | W5 | `manager` | `request.route`, `system.page`, `render.component`, `api.action` | `auth.flows`, `identity.read`, `request.body`, `mail.send`, `rate.limit`, `render.template`, `route.serve`, `ui.system_page`, `render.markup`, `action.serve` | `auth.flows`, `ui.system_page`, `render.markup` | `legacy_script` `lazysite-auth.pl` with its `?action=` verbs; system pages login, claim, forgot, account, logout; the 8 account-panel components (05 #6) |
| `backups` | system | in-process | W3 | `manager` | `api.action`, `manager.page`, `cli.verb` | `fs.backup`, `identity.read`, `acl.query`, `action.serve`, `ui.page`, `cli.verb` | `fs.backup` | Reads every module's `storage[].backup`; CLI `backups`; relay; `provides_service` `snapshot` (callers `git-sync`; today's `prerestore`) |
| `bad-url-blocker` | bundled | in-process | W1 | none | `request.done`, `api.action`, `manager.page`, `ops.check`, `config.key` | `rate.limit`, `gate.state`, `acl.query`, `identity.read`, `config.write`, `hook.done`, `action.serve`, `ui.page`, `ops.check` | `gate.state` | Default enabled; `legacy_key` `extensions/bad-url-blocker.pl`; namespace `bad-url` (frozen `bad_url_*` keys). Counts 404s and probe paths per address in `request.done` with `$ctx->rate` (bucket `bad_url_hits`), and on the threshold adds the address to core's deny-set with `$ctx->gates->deny_address` (TTL from config), unless `$ctx->acl->address_in` the exempt profile; core refuses listed addresses in phase 3, cache hits included (MODULE-SPEC 6.5). No storage. Imports: `imports[].switch` turns `bad_url_block: disabled` into the module switch; a migration reads the legacy `cache/bad-url-*.json` files through `$ctx->legacy` (`legacy_names.files`) and re-adds current blocks with `$ctx->gates`. Actions list, unblock and test; manager page `bad-url`; `ops.check` reports deny-set size. The special cases in `starter/manager/extension-config.md:299-313` and `Manager/Extensions.pm:1114` go in phase 3 |
| `briefs` | bundled | in-process | W1 | none | `api.action`, `user.capability`, `deny.pattern`, `content.changed`, `storage.area` | `content.read`, `content.write`, `storage.own`, `action.serve`, `caps.define`, `hook.content` | `content.write`, `caps.define` | `.brief` sidecars follow moves and deletes via `content.changed`; `manage_briefs`, hand-written in `Capabilities.pm:417-439` today, becomes a declaration; `briefs.conf` moves to `briefs/` |
| `components` | system | in-process | W6 | `render` | `markdown.block`, `render.component` | `render.template`, `render.block`, `render.markup` | `render.markup` | `::: qr` and `::: NAME` components |
| `connectors` | bundled | in-process | W3 | `handlers` (optional) | `api.action`, `manager.page`, `handlers.type`, `storage.area` | `egress.operator`, `secrets.own`, `storage.own`, `action.serve`, `ui.page`, `point.extend` | none | `connector-*` (6); handler type `connector`; `connectors/` store |
| `data` | bundled | in-process | W2 | `handlers` (optional) | `request.route`, `api.action`, `page.source`, `handlers.type`, `user.capability`, `manager.page`, `config.key`, `storage.area` | `storage.own`, `storage.sqlite`, `identity.read`, `acl.query`, `cache.invalidate`, `request.body`, `route.serve`, `action.serve`, `render.source`, `point.extend`, `caps.define`, `ui.page` | `caps.define` | `legacy_script` `lazysite-data.pl`; legacy store `db/`; 28 `data-*` actions; source `db`; handler type `table`; `manage_data`, `write_data` move out of core tables (02 §3) |
| `domains` | system | in-process | W3 | `manager` | `api.action`, `manager.page`, `cli.verb` | `acl.write`, `config.write_core`, `egress.content`, `identity.read`, `fs.domains`, `action.serve`, `ui.page`, `cli.verb` | `acl.write`, `config.write_core`, `egress.content`, `fs.domains` | Domains admin, pre-DNS preview, SSRF-guarded domain check (core performs it); CLI `domains`; relay |
| `door-dav` | system | in-process | W5 | none | `request.route` | `content.read`, `content.write`, `acl.query`, `identity.read`, `request.body`, `rate.limit`, `route.serve` | `content.write` | Killswitch `webdav_enabled` stays a core gate; `legacy_script` `lazysite-dav.pl`, prefix `/dav`; locks through the core content service |
| `door-mcp` | system | in-process | W3 | none | `request.route` | `actions.dispatch`, `identity.read`, `request.body`, `route.serve` | `actions.dispatch` | Killswitch `mcp_enabled`; consumes `api.action` twins and `mcp.tool`; `legacy_script` `lazysite-mcp.pl`; its route declares `door_channel: mcp` (MODULE-SPEC RT-7) |
| `files` | system | in-process | W3 | `manager` | `api.action`, `mcp.tool`, `manager.page` | `content.read`, `content.write`, `acl.query`, `identity.read`, `cache.invalidate`, `request.body`, `fs.docroot`, `action.serve`, `ui.page` | `content.write`, `fs.docroot` | File operations, upload, copy, zip, migrate-to-local; most of the 25 MCP-only tools (`read_page`, `write_file`, ...); pages files, edit; relay |
| `forms` | system | in-process | W4 | `handlers`, `render`, `forms-verify` (optional), `forms-upload` (optional) | `markdown.block`, `request.route`, `front_matter.key`, `api.action`, `manager.page`, `storage.area`, `content.changed`, `render.asset` | `request.body`, `storage.own`, `rate.limit`, `render.template`, `identity.read`, `mail.send`, `render.block`, `route.serve`, `action.serve`, `ui.page`, `crypto.own`, `service.call`, `content.read`, `hook.content`, `audit.write`, `notify.send`, `asset.serve` | none | `::: form` (the whole grammar except file fields); public `POST` with `csrf: "visitor_token"`; `legacy_script` `form-handler.pl` with `legacy_shape`; `form-*` actions (13, `legacy_name` params); pages submissions, submission; legacy store `forms/` (less `smtp.conf`, imported with value maps); stores every submission itself (`forms/submissions/<form>.jsonl`, read with `read_jsonl`), `handlers` only deliver; `content.changed` keeps form targets current; calls `handlers` `deliver`, `forms-verify` `hold`, `forms-upload` `store` (`uses_services`); log fields `forms_outcome`, `forms_form` (read by `stats`) |
| `forms-verify` | bundled | in-process | W4 | `forms`, `handlers` | `request.route`, `api.action`, `scheduler.job`, `storage.area` | `request.body`, `route.serve`, `action.serve`, `storage.own`, `crypto.own`, `notify.send`, `rate.limit`, `service.call`, `jobs.run`, `audit.write` | none | Hold and consent: `provides_service` `hold` (callers `forms`); confirmation route with `path_token`; releases held submissions to `handlers` `deliver`; expiry job is the `retention_job` of held submissions |
| `forms-upload` | bundled | in-process | W4 | `forms` | `api.action`, `scheduler.job`, `storage.area` | `storage.own`, `action.serve`, `jobs.run` | none | Files sent with a form: `provides_service` `store` (callers `forms`), streamed body (RT-9), size and type limits; download and delete actions; retention job |
| `handlers` | system | in-process | W4 | none | `api.action`, `manager.page`, `scheduler.job`, `cli.verb`, `page.source`, `storage.area` | `storage.own`, `jobs.enqueue`, `action.serve`, `ui.page`, `jobs.run`, `cli.verb`, `render.source` | none | Defines `handlers.type`; built-in type `file`; source `schedule`; `handlers.conf`, `schedule.conf`; CLI `handlers`; `provides_service` `deliver` (callers `forms`, `forms-verify`; effects `storage.own`, `jobs.enqueue`) |
| `history` | bundled | isolated | W4 | none | `content.changed`, `api.action`, `scheduler.job`, `storage.area` | `content.read`, `content.write`, `process.exec`, `jobs.enqueue`, `storage.own`, `hook.content`, `action.serve`, `jobs.run` | `content.write`, `process.exec` | Git repository in a `work` area (MODULE-SPEC ST-9; today `lazysite/git/`), exported by a job with `git bundle` to an ordinary area that backups carry; `git-*` (6); restore through the save path; `svc` allowlist: `content->write` in its actions and jobs; the git commit is a job (U-3) |
| `git-sync` | bundled | isolated | W4 | `backups` | `api.action`, `config.key`, `storage.area` | `process.exec`, `secrets.own`, `egress.operator`, `content.read`, `content.write`, `identity.read`, `storage.own`, `service.call`, `action.serve` | `content.write`, `process.exec` | On demand only (U-2 resolved, `extensions/git-sync.pl:5-14`); its own mirror repository in a `work` area, content copied in and out through the content service, never `history`'s repository (D41); `git` exec profile with `isolation.egress: direct`, `direct_reason: program_opens_own_socket`, `dns: direct`, host from the remote URL key; `https` remotes with a token through the exec credential channel, no SSH keys in 1.0 (D41); `backups` `snapshot` before a pull applies; `svc` allowlist: `content->write` in its actions |
| `include` | system | in-process | W6 | `render` | `markdown.block` | `content.read`, `egress.content`, `render.template`, `render.block` | `egress.content` | `::: include`, local and remote, `ttl=` |
| `languages` | system | in-process | W6 | `render` | `front_matter.key`, `template.var`, `api.action` | `content.read`, `config.read`, `render.var`, `action.serve` | none | `lang`, `lang_group`, `translated_from`; `languages`, `page_lang`; `lang-status`; the chrome `t` mechanism stays core |
| `link-audit` | bundled | in-process | W1 | none | `api.action` | `content.read`, `storage.own`, `action.serve` | none | Id `link-audit` (file `extensions/audit.pl`) |
| `mail` | system | isolated | W4 | `handlers` (optional), `notify` (optional) | `handlers.type`, `notify.channel`, `api.action`, `scheduler.job`, `storage.area` | `render.template`, `net.socket`, `storage.own`, `point.extend`, `action.serve`, `jobs.run`, `jobs.enqueue` | `net.socket` | Defines `mail.transport`; handler type `smtp`; channel `email`; email check (DNS, mailbox); outgoing queue and retry job; `isolation.egress: direct` with `library_upgrades_tls_on_own_socket` (STARTTLS, MODULE-SPEC EG-5); transport `sendmail` is U-15 |
| `mail-smtp` | bundled | isolated | W4 | `mail` | `mail.transport`, `config.key`, `storage.area` | `net.socket`, `secrets.own`, `storage.own`, `point.extend` | `net.socket` | `forms/smtp.conf` moves to `mail-smtp/` (two modules may not share a path, R-12); password to `secrets` |
| `maintenance` | system | in-process | W1 | none | `request.gate`, `system.page`, `api.action`, `config.key` | `identity.read`, `gate.state`, `hook.gate`, `ui.system_page`, `action.serve` | `gate.state`, `hook.gate`, `ui.system_page` | The maintenance switch is a gate flag (`gates.flags` `maintenance_on`) set by its action; one `request.gate` handler with `when.state` replaces the five call sites (01 §6.1) and serves the 503 system page; the hot path falls through while the flag is set; security slot (MODULE-SPEC D-5); `preload: pool` |
| `manager` | system | in-process | W3 | none | `manager.page`, `page.output`, `api.action` | `config.write_core`, `identity.read`, `cache.invalidate`, `render.template`, `ui.page`, `hook.page_output`, `action.serve` | `config.write_core`, `hook.page_output` | Shell, start page, config, cache, style guide, services page; admin bar via `page.output` |
| `modules-admin` | system | in-process | W3 | `manager` | `api.action`, `manager.page` | `modules.manage`, `identity.read`, `action.serve`, `ui.page` | `modules.manage` | `extension-*` (6); pages extensions, extension-config |
| `nav` | system | in-process | W3 | `manager` | `api.action`, `manager.page` | `content.read`, `content.write`, `action.serve`, `ui.page` | `content.write` | `nav.conf` editor; the `nav` layout variable stays `render`'s |
| `notify` | system | in-process | W4 | none | `api.action`, `scheduler.job`, `request.route`, `handlers.type`, `storage.area` | `storage.own`, `jobs.enqueue`, `render.template`, `identity.read`, `action.serve`, `jobs.run`, `route.serve`, `point.extend` | none | Defines `notify.channel`; outbox, ledger, bell, notices; unsubscribe route (`legacy_script` `lazysite-auth.pl`, action `unsubscribe`); outbox retries per MODULE-SPEC 6.4.3; route report uses each channel's `status` |
| `notify-webpush` | bundled | in-process | W4 | `notify` | `notify.channel` | `egress.content`, `secrets.own`, `point.extend` | `egress.content` | Push endpoints come from browser subscriptions |
| `notify-xmpp` | bundled | isolated | W4 | `notify` | `notify.channel`, `config.key`, `api.action` | `net.socket`, `secrets.own`, `config.read`, `point.extend`, `action.serve` | `net.socket` | `io_deps` Net::XMPP, Net::DNS (`isolation.egress` `direct`, reason `library_opens_own_socket`); `deliver` and `status` handlers (MODULE-SPEC 6.4.3), `own_recipient`; action `notify-xmpp-test` (a test that ran and failed returns `ok` with `result: failed`); config keys `notify_xmpp_*` with the password as a secret, imported from the legacy config; reads `site_name` (`config_reads`); the 76 XMPP lines leave `Notify.pm` |
| `oauth` | system | in-process | W5 | `door-mcp` | `request.route` | `auth.flows`, `identity.read`, `request.body`, `route.serve` | `auth.flows` | Killswitch `oauth_enabled`; `legacy_script` `lazysite-oauth.pl`; discovery routes under `/.well-known/` (see U-7) |
| `odoo` | separate | isolated | W6 | `handlers` (optional), `manager` | `identity.provider`, `page.source`, `handlers.type`, `render.asset`, `render.component`, `template.var`, `request.route`, `daemon.service`, `ops.check`, `api.action`, `refusal.kind`, `user.capability`, `manager.page`, `timing.phase`, `system.page`, `config.key`, `storage.area` | `identity.provide`, `identity.read`, `egress.operator`, `secrets.own`, `storage.own`, `cookies.own`, `request.body`, `daemon.service`, `render.template`, `render.source`, `point.extend`, `asset.serve`, `render.markup`, `render.var`, `route.serve`, `ops.check`, `action.serve`, `caps.define`, `ui.page`, `ui.system_page` | `identity.provide`, `render.markup`, `caps.define`, `ui.system_page` | Route `warm_fork` (`legacy_script` `lazysite-odoo.pl`); services `oomd`, `odoo-endpoint`; `io_deps` Odoo::* (OOM), which makes it isolated; `provides_service` for the payments hand-off; system page `odoo-signin`; the Odoo special cases in 13 core files (lint 321) and `Auth/GroupRefs.pm`'s group map move here; `identity.provider` verdicts are cached by core (`verdict_ttl_s`), so a signed-in page pays no crossing on most requests; `page.source` and `template.var` count against the 4-crossing cap per page (CORE 5.8.4); `svc` allowlist: `provider_session->start` in its sign-in route |
| `oembed` | system | in-process | W6 | `render` | `markdown.block` | `egress.content`, `render.block` | `egress.content` | Output baked into the page cache |
| `oidc` | bundled | in-process | W2 | none | `identity.provider`, `request.route`, `ops.check`, `config.key` | `identity.provide`, `egress.operator`, `secrets.own`, `cookies.own`, `route.serve`, `ops.check` | `identity.provide` | `legacy_script` `lazysite-oidc.pl`; discovery fetch in `lifecycle.configured` |
| `pandoc` | bundled | isolated | W2 | none | `api.action`, `storage.area` | `process.exec`, `content.read`, `storage.own`, `action.serve` | `process.exec` | `md-to-pdf` (`deps.bins`); relay; legacy store `brands/` |
| `payment-demo` | bundled | in-process | W1 | `x402` | `request.route` | `request.body`, `route.serve` | none | Demo, unlisted; `legacy_script` `payment-demo.pl` |
| `payments` | bundled | in-process | W2 | `odoo` (optional) | `request.route`, `api.action`, `scheduler.job`, `ops.check`, `manager.page`, `user.capability`, `refusal.kind`, `config.key`, `storage.area` | `egress.operator`, `secrets.own`, `storage.own`, `request.body`, `identity.read`, `service.call`, `route.serve`, `action.serve`, `jobs.run`, `ops.check`, `ui.page`, `caps.define` | `caps.define` | `legacy_script` `lazysite-pay.pl`; webhook route `csrf: signed_body`; hand-off job every 5 minutes leaves `Scheduler.pm:159`; Odoo reached through `$ctx->service('odoo')` instead of loading `Odoo::Visitor`/`Odoo::Session` (`lazysite-pay.pl:325, 376`); see U-8 |
| `registries` | system | in-process | W6 | `render` | `request.route`, `page.source`, `content.changed`, `scheduler.job`, `storage.area` | `content.read`, `render.template`, `storage.own`, `jobs.enqueue`, `route.serve`, `render.source`, `hook.content`, `jobs.run` | none | `sitemap.xml`, `llms.txt`, `feed.rss`, `feed.atom`, custom; search index; source `scan`; stale served and rebuilt (SM1152); the generated files (today under `$REGISTRY_CACHE_DIR`, `lazysite-processor/registries.pm:53`; exact path not verified) and the search index live in its `rebuildable` area and are served by its routes, never written to the docroot; rebuilds are jobs enqueued from `content.changed` |
| `remap` | bundled | in-process | W1 | none | `request.unmatched`, `api.action`, `manager.page`, `log.field`, `storage.area` | `storage.own`, `identity.read`, `acl.query`, `accesslog.read`, `response.offsite_redirect`, `hook.fallback`, `action.serve`, `ui.page` | `response.offsite_redirect` | The worked example (`examples/remap/`) |
| `render` | system | in-process | W6 | none | `page.source`, `markdown.block`, `front_matter.key`, `storage.area` | `content.read`, `render.template`, `egress.content`, `storage.own`, `identity.read`, `render.source`, `render.block` | `egress.content` | Front matter (22 engine keys), Markdown, TT, layouts and themes at render, raw/api pages, `.url` pages and `url:` variables, `::: classname` divs, code fences; dispatches `page.source`, `markdown.block`, `template.var`, `render.asset`, `render.component`, `page.output`; built-in source `json`; `preload: pool`; marks a render degraded and uncached when a handler on it faulted or was refused (CORE 5.15) |
| `stats` | bundled | in-process | W4 | none | `api.action`, `mcp.tool`, `manager.page`, `scheduler.job`, `storage.area` | `accesslog.read`, `storage.own`, `action.serve`, `ui.page`, `jobs.run` | none | Rollups job leaves `Daemon/Jobs.pm:33-85`; the 23 installer lines naming stats become its lifecycle and migrations; reads the `forms_outcome` and `forms_form` access-log fields in place of today's form events file |
| `themes` | system | in-process | W3 | `manager` | `api.action`, `mcp.tool`, `manager.page`, `storage.area` | `storage.own`, `egress.content`, `render.template`, `cache.invalidate`, `action.serve`, `ui.page` | `egress.content` | `theme-*`, `layout-*`; pages themes, appearance; MCP `create_theme`, `install_theme`, `theme_tokens`; legacy stores `layouts/`, `themes/` |
| `validate` | system | in-process | W3 | `render` (optional) | `api.action`, `mcp.tool`, `cli.verb` | `content.read`, `render.template`, `action.serve`, `cli.verb` | none | `validate_page`; `lazysite validate` |
| `x402` | bundled | in-process | W1 | none | `page.gate`, `system.page`, `front_matter.key` | `identity.read`, `hook.page_gate`, `ui.system_page` | `hook.page_gate`, `ui.system_page` | `payment: required` and `payment_*` keys; `page.gate` with `when.front_matter_has` `payment`; such pages are never cached (C-31); security slot; system page `402`; see U-11 |

## 3. Features (05 §1) to core or module

| # | Feature | Target | Note |
|---|---|---|---|
| 1 | URL to source resolution | core (K-2) | content route |
| 2 | Front-matter parser | `render` | keys declared as `front_matter.key` |
| 3 | Markdown pipeline | `render` | |
| 4 | `::: include` | `include` | |
| 5 | `::: oembed` | `oembed` | |
| 6 | `::: qr` and components | `components`; account panels `auth-web` | |
| 7 | Layouts and themes | `render` (resolve), `themes` (manage) | |
| 8 | Registries and `scan:` | `registries` | |
| 9 | Search index | `registries` | |
| 10 | Remote content (`.url`, `url:`, `${ENV}`, `query_params`, `client_ip`) | `render` | `${ENV}` interpolation reads only an allowlist through `$ctx->config` (F-04) |
| 11 | SSRF guard | core (K-18) | |
| 12 | Aliases, remap | `aliases`, `remap` | |
| 13 | Raw/API pages | `render` | ADR 0006 rule kept |
| 14 | System pages | core mechanism (K-20); pages from `auth-web`, `maintenance`, `x402`, `odoo`; 403 and 404 embedded in core | |
| 15 | Language sets | `languages` | |
| 16 | Maintenance mode | `maintenance` | |
| 17 | PDF via pandoc | `pandoc` | |
| 18 | App shell / offline kit | `app-offline` | |
| 19 | Static site generation | core tooling | runs the kernel over every page |
| 20 | HTML cache | core (K-16) | |
| 21 | Cache invalidation | core (K-16) | triggered by the config service, the content service, the registry |
| 22 | Dual-mode processor | core (K-1) | adapters |
| 23 | Front door | core (K-1, K-2) | routing generated from the registry |
| 24 | Timing phases | core | modules add `timing.phase` |
| 25 | Auth wrapper, trust gate | core (K-4); pages `auth-web` | |
| 26 | Sessions, revocation, rotation | core (K-4); sessions page `accounts` | |
| 27 | Credentials, tokens, claim, pairing, forgot | core (K-4); flows' pages `auth-web` | |
| 28 | TOTP | `auth-totp` | |
| 29 | Passkeys | `auth-passkey` | |
| 30 | Web push | `notify-webpush` | |
| 31 | OAuth 2.1 server | `oauth` | |
| 32 | OIDC sign-in | `oidc` | |
| 33 | Capability model | core (K-5) | generated from declarations |
| 34 | ACLs, private store, protected history | core (K-5) decision; `access` management; protected history `history` (U-4) | |
| 35 | Address profiles | core decision; `address-profiles` management | |
| 36 | Domain-scoped access | core (K-5) | |
| 37 | Deny-list | core (K-17) | modules add `deny.pattern` |
| 38 | Service killswitches | core (K-14 step 2) | keys unchanged |
| 39 | Sub-users, account import, account page | `accounts`; account page `auth-web` | |
| 40 | x402 and demo | `x402`, `payment-demo` | |
| 41 | Security headers | core (K-17) | |
| 42 | Bad-URL blocker | `bad-url-blocker` | |
| 43 | Rate limits | login: core (K-4); form: `forms` via `$ctx->rate`; upload: `files`; DAV: `door-dav`; API token bucket: core (K-14) | |
| 44 | CSRF | core (K-17) | |
| 45 | Body caps | core (K-17) | |
| 46 | Request address | core (K-1) | |
| 47 | Manager pages (26) | section 5 | |
| 48 | Control API | core door (K-14) | |
| 49 | File ops | `files` | locks in the core content service |
| 50 | Page validation | `validate` | |
| 51 | Briefs | `briefs` | |
| 52 | Nav editor | `nav` | |
| 53 | Backups, site packages | `backups` | |
| 54 | Config page, `config-set` allowlist | page `manager`; allowlist generated by core (K-3) | |
| 55 | Extension manager | core loader (K-6); UI `modules-admin` | |
| 56 | Domains admin | `domains` | |
| 57 | Notifications bell | `notify` | |
| 58 | Audit writer and viewer | writer core (K-15); viewer `audit-trail` | |
| 59 | WebDAV | `door-dav` | |
| 60 | Forms | `forms` | |
| 61 | Handlers and schedule | `handlers`; types from `mail`, `data`, `connectors`, `notify`, `odoo` | |
| 62 | SMTP, mail templates, email check | `mail`, `mail-smtp` | |
| 63 | Outbox, unsubscribe, XMPP | `notify`, `notify-xmpp` | |
| 64 | Data tables | `data` | |
| 65 | Payments | `payments` | |
| 66 | Odoo | `odoo` | |
| 67 | Content history | `history` | |
| 68 | git-sync | `git-sync` | |
| 69 | First-party access log | core (K-15) | |
| 70 | Visitor analytics | `stats` | |
| 71 | Log forwarding, log levels | core (logging service) | `extensions/log.pl` was keys only (02 §3) |
| 72 | Link audit | `link-audit` | |
| 73 | `lazysited` daemon, scheduler | core (K-12) | |
| 74 | FastCGI pool | core (K-1, K-9) | |
| 75 | Warm-fork | core (K-1, K-9) | generalised to any route |
| 76 | Installer | core tooling | gains module install and migration steps |
| 77 | Site create, move, registry | core tooling (CLI `sites`) | |
| 78 | nginx vhost generator | core tooling, `lazysite-nginx` package | reads the generated route table |
| 79 | Apache vhost generator | core tooling, `lazysite-apache` package | as 78 |
| 80 | Hestia integrator | core tooling, `lazysite-hestia` package | as 78 |
| 81 | Docker | core tooling | as 78 |
| 82 | `lazysite check` | core tooling | modules add `ops.check` |
| 83 | Dev server | core (`Adapter::Dev`) | |
| 84 | Bundle apply, ACL CLI, compliance CLI, domains CLI, fix-perms | bundle apply, compliance, fix-perms: core tooling; ACL CLI `access`; domains CLI `domains` | |

Packaging and installer targets (78 to 81) are not modules: they run outside a
site's request path, as root where they must, and are already separate `.deb`s.
They consume the core's generated route table instead of keeping their own
(01 clumsy 12).

## 4. The 20 extensions (02 §3)

| Extension today | Contract today | Target |
|---|---|---|
| `odoo.pl` | yes | `odoo` |
| `payments.pl` | yes | `payments` |
| `oidc.pl` | yes | `oidc` |
| `app-offline.pl` | yes | `app-offline` |
| `data.pl` | yes | `data` |
| `daemon.pl` | yes | core (K-12); the operator switch stays |
| `briefs.pl` | yes | `briefs` |
| `remap.pl` | yes | `remap` |
| `login-rate-limit.pl` | yes | core (K-4), not switchable (decision register, `decision-register.md:44-66`; owner decision D10) |
| `stats.pl` | legacy | `stats` |
| `form-handler.pl` | legacy | `forms` |
| `form-smtp.pl` | legacy | `mail-smtp` |
| `git-sync.pl` | legacy | `git-sync` |
| `content-history.pl` | legacy | `history` |
| `audit.pl` (id `link-audit`) | legacy | `link-audit` |
| `bad-url-blocker.pl` | legacy | `bad-url-blocker` |
| `notify-xmpp.pl` | legacy | `notify-xmpp` |
| `pandoc.pl` | legacy | `pandoc` |
| `log.pl` (id `logging`) | legacy | core logging service |
| `payment-demo.pl` | legacy | `payment-demo` |

Each module keeps the extension's `extensions:` key through `legacy_key`, so a
site's `lazysite.conf` needs no edit.

## 5. Public scripts and manager pages

### 5.1 The 12 public CGI entry points (05 §3)

| Script | Becomes |
|---|---|
| `lazysite-processor.pl` | core shim (content route, hot path) |
| `lazysite-front.pl` | core shim (front door) |
| `lazysite-manager-api.pl` | core shim (control API door) |
| `lazysite-auth.pl` | `auth-web` route (`legacy_script`), plus `notify` for `unsubscribe` |
| `lazysite-mcp.pl` | `door-mcp` route |
| `lazysite-dav.pl` | `door-dav` route |
| `lazysite-oauth.pl` | `oauth` route |
| `lazysite-oidc.pl` | `oidc` route |
| `lazysite-data.pl` | `data` route |
| `lazysite-pay.pl` | `payments` route |
| `lazysite-odoo.pl` | `odoo` route (`warm_fork`) |
| `extensions/form-handler.pl` | `forms` route |

Each file name stays as a shim so the front-end contract
(`docs/reference/webserver-wiring.md:62-135`) and the vhost templates do not
change.

### 5.2 The 26 manager pages (05 #47)

| Page | Module |
|---|---|
| accounts-import, users, groups, sessions | `accounts` |
| address-profiles | `address-profiles` |
| appearance, themes | `themes` |
| audit | `audit-trail` |
| backups | `backups` |
| cache, config, index, style-guide | `manager` |
| connectors | `connectors` |
| data | `data` |
| domains | `domains` |
| edit, files | `files` |
| extension-config, extensions | `modules-admin` |
| handlers | `handlers` |
| nav | `nav` |
| remap | `remap` |
| stats | `stats` |
| submission, submissions | `forms` |

Extension pages today (`extensions/odoo/manager`, `extensions/payments/manager`)
stay with `odoo` and `payments`. Every page keeps its URL; a page is served by
the core's manager route from its module's `manager/` directory.

## 6. Points: who uses each, and why the new ones exist

| Point | Status | Used by |
|---|---|---|
| `request.gate` | NEW | `maintenance` (today 5 call sites) |
| `request.done` | NEW | `bad-url-blocker` (today called separately by the auth wrapper, front door, MCP and dev server; it now counts after the response, and core applies its deny-set) |
| `request.route` | CHANGES | `auth-web`, `auth-passkey`, `auth-totp`, `data`, `door-dav`, `door-mcp`, `forms`, `forms-verify`, `notify`, `oauth`, `odoo`, `oidc`, `payment-demo`, `payments`, `registries` |
| `request.unmatched` | NEW | `aliases`, `remap` (both are fallbacks hard-coded in the processor today, `lazysite-processor.pl:2005-2052`) |
| `identity.provider` | CHANGES | `odoo`, `oidc` |
| `page.gate` | NEW | `x402` (hard-coded in `gates.pm`) |
| `page.source` | CHANGES | `data` (`db`), `handlers` (`schedule`), `odoo`, `registries` (`scan`), `render` (`json`) |
| `markdown.block` | NEW | `components`, `forms`, `include`, `oembed`, `render` (fenced constructs hard-coded in `pipeline.pm`) |
| `template.var` | CHANGES | `app-offline`, `languages`, `odoo` |
| `render.component` | EXISTS | `auth-web`, `components`, `odoo` |
| `render.asset` | EXISTS | `app-offline`, `forms`, `odoo` |
| `page.output` | NEW | `manager` (admin bar, hard-coded `_inject_admin_bar_live`) |
| `system.page` | CHANGES | `auth-web`, `maintenance`, `odoo`, `x402` |
| `front_matter.key` | NEW | `aliases`, `forms`, `languages`, `render`, `x402` |
| `api.action` | CHANGES | 36 modules |
| `mcp.tool` | NEW | `files`, `stats`, `themes`, `validate` |
| `refusal.kind` | EXISTS | `odoo`, `payments` |
| `user.capability` | EXISTS | `briefs`, `data`, `odoo`, `payments` |
| `manager.page` | CHANGES | 19 modules |
| `content.changed` | NEW | `aliases`, `briefs`, `forms`, `history`, `registries` (today each door calls them) |
| `scheduler.job` | NEW | `forms-upload`, `forms-verify`, `handlers`, `history`, `mail`, `notify`, `payments`, `registries`, `stats` |
| `daemon.service` | EXISTS | `odoo` |
| `ops.check` | EXISTS | `bad-url-blocker`, `odoo`, `oidc`, `payments` |
| `cli.verb` | NEW | `access`, `accounts`, `backups`, `domains`, `handlers`, `validate` |
| `config.key` | CHANGES | 10 modules |
| `storage.area` | CHANGES | 22 modules |
| `log.field` | NEW | `remap` |
| `timing.phase` | CHANGES | `odoo` |
| `deny.pattern` | NEW | `briefs` |
| `handlers.type` | CHANGES | `connectors`, `data`, `mail`, `notify`, `odoo` |
| `mail.transport` | NEW | `mail-smtp` |
| `notify.channel` | NEW | `mail`, `notify-webpush`, `notify-xmpp` |

No module needs a point outside the catalogue.

## 7. Initial elevated-capability allowlist

The policy file (`/usr/share/lazysite/policy/modules.json`, MODULE-SPEC 9.2)
starts with exactly the "Elevated" column of section 2. Each entry is an owner
ruling (D11), bound to the module's version range. By capability:

| Capability | Modules |
|---|---|
| `acl.write` | `access`, `address-profiles`, `domains` |
| `actions.dispatch` | `door-mcp` |
| `audit.read` | `audit-trail` |
| `auth.flows` | `auth-passkey`, `auth-totp`, `auth-web`, `oauth` |
| `caps.define` | `briefs`, `data`, `odoo`, `payments` |
| `config.write_core` | `domains`, `manager` |
| `content.write` | `briefs`, `door-dav`, `files`, `git-sync`, `history`, `nav` |
| `egress.content` | `domains`, `include`, `notify-webpush`, `oembed`, `render`, `themes` |
| `fs.backup` | `backups` |
| `fs.docroot` | `files` |
| `fs.domains` | `domains` |
| `gate.state` | `bad-url-blocker`, `maintenance` |
| `hook.gate` | `maintenance` |
| `hook.page_gate` | `x402` |
| `hook.page_output` | `manager` |
| `identity.provide` | `odoo`, `oidc` |
| `modules.manage` | `modules-admin` |
| `net.socket` | `mail`, `mail-smtp`, `notify-xmpp` |
| `process.exec` | `git-sync`, `history`, `pandoc` |
| `render.markup` | `auth-web`, `components`, `odoo` |
| `response.offsite_redirect` | `remap` |
| `sessions.manage` | `accounts` |
| `ui.system_page` | `auth-web`, `maintenance`, `odoo`, `x402` |
| `users.read` | `accounts` |
| `users.write` | `accounts` |

Other policy entries (MODULE-SPEC CAP-5):

| Entry | Modules |
|---|---|
| `svc` allowlist (CORE 5.8.4; isolated modules with elevated service methods) | `git-sync`, `history`, `odoo` |
| Security slot at `request.gate` and `page.gate` (D-5) | `maintenance`, `x402` |
| `class: system` | every module marked `system` in section 2 |
| `auto_install` | none in 1.0 |
| `fail_open` | none |
| `breaker: "alert_only"` (MODULE-SPEC 11.3 RE-5) | `bad-url-blocker` |
| `done_all` (MODULE-SPEC R-18) | none |

## 8. Not verified, or unresolved

| Id | Item | Effect on this map |
|---|---|---|
| U-1 | Whether data tables' schedule (`Data/Schedule`) runs as a timed job | `data` may need `scheduler.job` |
| U-2 | Resolved in draft 4: git-sync runs on demand only (`extensions/git-sync.pl:5-14`, review 09 G-07) | `scheduler.job` and `jobs.run` removed from its row |
| U-3 | Resolved by ruling (owner, 23 December 2026, D20): history's git commit is a job. Measured in phase 0: 45.97 ms mean and 62.39 ms p95 on the bench VM against the `content.changed` ceiling of 20 ms (`phase0/MEASUREMENTS.md` item 5); scaled by the 3.9 times CPU ratio it would be about 16 ms, but the lab has no faster core to re-measure on (`../PHASE-0-REPORT.md` section 3.4, N3) | The commit runs as a job and keeps the contract of `t/unit/lib/18-git-guarantee.t`: version recording can never silently cease (one commit per write operation, and a failed commit reported in the same state by every surface). How a queued job keeps that contract is phase 6 work |
| U-4 | Boundary of `ProtectedHistory.pm` (history of protected folders) | Placed in `history`; may belong to the core private-store service |
| U-5 | What `DomainRewrites.pm` rewrites (220 lines) | Placed in `domains`; if it acts on the render path it is core site resolution |
| U-6 | Which backup kinds carry each store today (02 §1.2: consumer wiring not read) | Each module's `storage[].backup` value must be set from the current behaviour at migration, not from this map |
| U-7 | The exact `/.well-known/` URL list | `oauth` routes listed at migration |
| U-8 | Whether payments must hard-depend on Odoo | Mapped as optional; payments' hand-off code decides |
| U-9 | Whether `robots.txt` is a registry output (`FrontDoor.pm` names it among retired registry routes, 05) | `registries` routes |
| U-10 | Full `lazysite.conf` key set (only the 41-key allowlist was counted, 05) | Every key must find an owner in core's schema or a module's `config.keys` before phase 5 exit |
| U-11 | Whether x402 makes outbound calls to verify a payment | `x402` may need `egress.operator` (core performs the call; it stays in-process) |
| U-12 | Whether `app-offline` injects into pages by attribute (`inject_when`) | `app-offline` may need `asset.inject` |
| U-13 | Which CLI verbs run as root today (`domains`, `backups`) | such verbs need `runs_as: "operator"` and `cli.operator` |
| U-14 | Whether Hestia hosts allow the module-worker unit (systemd units per site are used there today). Phase 0 ran the spike on a Hestia 1.10.11 host (Debian 13.8, systemd 257.13, 23 December 2026): the second run passed 123 of 123 cases, 4 not covered; the first run failed 10 cases on their controls because Hestia mounts `/proc` with `hidepid=invisible` and the harness could not find the workers, a harness fault and not the isolation's, fixed by reading systemd's record of the unit (`phase0/HESTIA-U14.md`). No lazysite was installed and no Hestia web domain existed, so the Hestia vhost templates and a deployed site's own units are not run; the VM was not restarted after the Hestia installer asked for it | isolation availability on Hestia (CORE 5.8.3) |
| U-15 | Whether any site uses the `sendmail` method of `form-smtp.pl` (it would need `process.exec` and an exec profile in `mail`) | `mail` gains a `sendmail` transport with `process.exec`, or the method is retired with a release note |
