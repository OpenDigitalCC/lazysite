---
id: SM1489
title: "SM1489: routes are read from the declared endpoints"
subtitle: "The web-server templates, the dev server, the front door and the installer read an extension's script names from owns.endpoints and hooks.endpoints instead of spelling them."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n875 survey, filed by the release manager's ruling 289"
area: installers
status-note: "CANDIDATE, filed 2026-11-27 (ruling 289). Nothing built."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (the n875 survey; ruling 289). This is
step 9. `owns.endpoints` and `hooks.endpoints` exist; the places that route to an endpoint still spell
its script name.

# What is in core today

- `installers/nginx/vhost-fcgi.conf.example:143`, `installers/apache/vhost-fcgi.conf.example:231`,
  `installers/hestia/lazysite-fcgi.tpl:168` and `lazysite-fcgi.stpl:167`: one `lazysite-odoo.pl`
  location each.
- `tools/lazysite-server.pl:633`: the regex `lazysite-(?:odoo|data|mcp|oauth)\.pl` names endpoints by
  hand.
- `install.pl:2588`, `endpoint_links` returns `form-handler payment-demo`.
- `lib/Lazysite/FrontDoor.pm:98` matches `form-handler|payment-demo`.
- `lazysite-processor/front-door.pm:525-537`, `_odoo_endpoint_request` and `_front_odoo`, and
  `lazysite-processor.pl:636-637` relay `/cgi-bin/lazysite-odoo.pl` for the split vhost templates.

# What moves

The templates, the dev server, the front door and `endpoint_links` read the declared endpoints from the
extension index; the web-server location blocks are generated from them. The Odoo relay becomes the
general relay for a declared endpoint.

# What core keeps

Core's own scripts (the processor, auth, manager API, MCP, OAuth, front) and the relay mechanism.

# Guard tests

`t/tools/392` (the Odoo extension is laid out when its package is present) and the installer tests the
build names; a test per web server that the generated block equals today's block.

# Size, order and dependencies

Size M. Independent of the others in this list. SM1490 depends on it for the relay and the template
lines. Each template is proved by test; a cutover on a real host stays an operator step, which the
dev host cannot do.

# ADR 0007

No trigger fires: the same endpoints are routed to the same scripts.
