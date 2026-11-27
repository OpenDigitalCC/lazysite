---
id: SM1502
title: "SM1502: the PDF extension can render through a connector"
subtitle: "The pandoc extension renders a page through the pandoc-wrapper API as a standard connector, chosen by an engine key, with the local render as the default until the API passes its P1."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n882 review, filed by the release manager's ruling 293"
area: integrations
status-note: "CANDIDATE, filed 2026-11-27 (ruling 293). Nothing built."
---

# What is asked

Part of the PDF-through-a-connector filings, SM1500 to SM1505 (the n882 review; ruling 293). The
pandoc extension gains a second engine. `engine: local | connector` selects it, with the default
`local` until the API passes its own P1 (sandbox, auth, limits) and lazysite has run against it.
`pdf_connector` names the connector (default `pdf-render`). With `connector` the extension calls
`Lazysite::Manager::Connectors::call` in process; there is no second HTTP client. There is no
silent fallback in either direction: a service that is down is a refusal.

# What is in core today

- One renderer: `extensions/pandoc.pl`, `convert()` (line 312), loaded by `do` from
  `lib/Lazysite/Manager/PagePdf.pm` (header comment lines 4-9, `action_page_pdf` at line 40). It
  finds `md-to-pdf` on `$ENV{PATH}` (`_converter_path`, lines 174-181), forks it with
  `--no-viewer` in a scratch directory (line 481), bounds it with `alarm` (20 s, 90 s under
  Devel::Cover, lines 84-86 and 504-510) and caps the input at 512 KB (line 87).
- `bins => ['md-to-pdf']` (line 113) makes `Manager::Extensions` refuse to enable the extension on a
  host without the program (the `bins` check, `lib/Lazysite/Manager/Extensions.pm:455-489`).
- Brands: a directory under the site's `lazysite/brands` (`_brands`, line 213), chosen by `brand:`
  in the page's front matter.
- Parts: a flat `parts:` list; each part is copied with its front matter stripped (lines 455-479,
  SM738). Images resolve through the wrapper against the source file's directory (lines 18-30,
  SM694 residual risk).
- Errors are fixed texts; the converter's output goes to the log (`pandoc.pl:526-549`, SM739, lint
  112).
- The one trigger is the control-API action `page-pdf` (`lib/Lazysite/ControlApi/Actions.pm:107`
  and 827; `lazysite-manager-api.pl:2590`), gated on `manage_content`, then signed-in account, ACL
  `read` and scope on the page and each part (`PagePdf.pm:40-110`, SM978).

# What changes

The engine and its configuration

- Keys `engine` and `pdf_connector`, declared in the extension's descriptor under SM1482's rule.
- With `connector`, `bins` is required only for the local engine: the declaration is conditional, so
  SM472's rule (an extension that cannot run is not enabled) still protects `local`.
- Three connectors made on the existing Connectors page: `pdf-render` (POST `/v1/render`, JSON,
  `Authorization: Bearer`, timeout 60, `data_class: page`, `answer: file` with
  `answer_types: application/pdf`), `pdf-capabilities` and `pdf-ready` (GET). One secret in the one
  store. A GET connector carries no request body, so the three are separate (a connector has one URL,
  `Connectors.pm:203`).

The render

1. As today: account, ACL, scope, size, parts, and the refusal of a part the caller may not read.
2. Compose one flat request: the primary page with its front matter, the parts with theirs stripped,
   joined in order; `brand`, `template` and `timeout` as scalars; page images as `files`.
3. Call `pdf-render` as mode `authenticated` with the caller's groups and capabilities, trigger
   `page-pdf`. The answer is a file, kept through SM1500, and saved under `lazysite/cache/pdf/`.
4. `PagePdf` streams it exactly as now.

Brands are held by the service and chosen by name (ruling 293). A site that needs its own brand
folder keeps `engine: local`. An unknown brand is refused by the service with a code; the extension
maps it to a fixed sentence that names the brand.

Who may trigger it

The action keeps its gate. The connector's gate sits on top of `manage_content`: the connector's
`callers` groups or `manage_connectors` (`Connectors::may_call`, line 431, through
`lib/Lazysite/Egress.pm`). No new capability and no `public` mode. An editor outside a `callers`
group gets the egress refusal that names the mode and what would work.

Refusals, fixed texts only

- `refused`: the egress or rate-cap sentence, unchanged.
- `unanswered` (no connection, timeout): the PDF service did not answer, nothing was produced, check
  the connector and the service.
- `failed` with a JSON `code`: one fixed sentence per code (`brand_not_cached`, `render_failed`,
  `timeout`, `bad_request`, `font_missing`, `unauthorised`, `too_large`). The service's `message` goes
  to the log only, because it can quote document text (lint 112).
- `answered` but not `application/pdf` or without a PDF header: a fault, not a success.
- 60 s is the longest render. A longer one is refused with a fixed "too long" sentence. There is no
  job protocol (SM1384 stays a candidate), and the lazysite call is always the synchronous endpoint.

# What stays

The local render, its brand folder and its code, as the default. The 512 KB input cap and the
composition rules. The control-API action as the only trigger: no manager-UI button, no `format=pdf`
link and no MCP tool (SM732 left them undecided; nothing here needs them). The call is one request,
with no retry and no outbox (the outbox is the notify queue, `lib/Lazysite/Outbox.pm`).

# Guard tests

Against a loopback fixture service on 127.0.0.1 until the API passes its P1 (ruling 293), each failing
against the old code: a small PDF is kept in `cache/pdf` and streamed; a 409 JSON `brand_not_cached`,
a hang past the timeout and a 3xx each give their fixed sentence and none carries the service's
`message`; an unprivileged caller is refused by the connector gate while `manage_content` alone is
held; a gated page and a part the caller may not read behave as in `t/integration/122`; `engine:
local` still renders through the fork. The request composed from a primary and parts is tested equal
to `md-to-pdf a.md b.md`; if the wrapper adds anything between inputs, the request uses the
structured `sources` form instead. Existing guards stay green: `t/unit/extensions/40` to `44`,
`t/unit/manager/109` (a program dependency) and `219`, lints 112 and 120.

# Size, order and dependencies

Size M to L. Order 3. Depends on SM1500 and SM1501, and on SM1482 (the key declaration).

External dependencies, outside this repository: the pandoc-wrapper API accepts a flat request
(`markdown`, `brand`, `template`, `timeout` as scalars, `files` for assets) and keeps a synchronous
`POST /v1/render`; and the API passes its P1 before any real use. The build and its tests run on the
loopback fixture and do not wait for either.

# ADR 0007

The new-processing-of-restricted-data trigger fires: page content, including a gated or draft page,
leaves the site for a service. A `docs/SECURITY.md` register entry is written at build time, with the
marker "awaiting the release manager's confirmation" in Assessment and verdict (lint 594), stating
that the service is operated by the site's operator or a party they trust and that the service states
its retention. The user doc describing the three connectors says the same.
