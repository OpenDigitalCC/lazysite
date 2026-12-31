---
title: "Lazysite - Complete Feature Reference"
subtitle: "Everything lazysite has and does, and why - as of v0.17.24"
brand: plain
---

# What lazysite is

Lazysite is a Markdown-driven website engine and lightweight CMS written in
near-core Perl. You drop a `.md` file into a document root; on the first request
the processor renders it to HTML through a layout/theme and caches the result,
and later requests are answered from that cache without a render - by the
processor, to which the web server hands a page's address (static files are
served directly; see `docs/reference/webserver-wiring.md`). There
is **no build step, no database, and no application server** - just CGI scripts, a
tree of Markdown, and a flat-file configuration. (For production speed the same
processor can run as a persistent per-site FastCGI pool - see Part X - but
plain CGI remains the default and the baseline.)

Around that core sits a full publishing and management stack: a browser-based
manager UI, a JSON control API, a WebDAV endpoint, an AI connector that speaks the
Model Context Protocol (MCP), built-in cookie authentication with OAuth 2.1 for
machine partners, per-file ownership and access control, an append-only audit
trail, theming with self-service activation (including one-call theme scaffolding
and an external-design ingestion path), first-class multi-site and multilingual
content, forms with pluggable delivery, the x402 payment protocol, and a
supply-chain-aware release pipeline.

## The single architectural idea

One sentence explains the shape of almost everything below:

> **One enforced core, many thin transports.**

Content is plain Markdown with YAML-ish front matter. The HTTP processor, WebDAV,
the MCP connector, the control API (and the proposed Gopher/Gemini servers) are all
**thin front-ends that translate a protocol into calls on the same shared action
handlers**. Every rule - capability checks, per-file ACLs, the deny-list, path
sanitisation, audit logging, cache invalidation - lives once, server-side, in that
core. A new access surface adds *no authority of its own*; it inherits correctness
for free. This is why the MCP connector's first version was ~300 lines, and why a
lock taken over WebDAV blocks a save in the manager UI, an ACL set in the UI gates
an MCP write, and every material change across all four doors lands in one audit
log tagged with its origin.

A second through-line: **publishing by AI partners is a first-class use case.** Many
features were driven by, and validated against, real Claude.ai and ChatGPT
connector sessions building real sites.

## Design constraints

- **Near-core Perl, minimal CPAN.** The processor runs on Text::MultiMarkdown +
  Template Toolkit + LWP + JSON::PP + Digest::SHA, all packaged by Debian. The only
  non-core *hard* extra is `Archive::Zip` (theme/zip handling); `DB_File` (rate
  limiting) and `Template::Plugin::JSON::Escape` (search index) are the other
  notable ones. The page processor (`lazysite-processor.pl`) is deliberately
  **self-contained** - it takes no project modules on its render path so it can be
  deployed as a single file.
- **Run-in-place or packaged.** The same code runs straight from a git checkout via
  the dev server, or installs into `cgi-bin/` + docroot via a manifest-driven,
  upgrade-aware installer.
- **Fail-closed on secrets, fail-open on availability.** Crypto/CSPRNG paths die
  rather than weaken; read-only settings consumers (is-this-account-disabled, rate
  stores) fail open so a corrupt file can't lock the operator out.

---

# Part I - The content model and processor

The processor (`lazysite-processor.pl`) is the heart: a single CGI that maps a URL
to a `.md`/`.url`/cached `.html` under the docroot, applies access control, renders,
caches, and emits the response.

## The request lifecycle

On each request the processor: localises `%ENV` (so per-request state can't leak
under a persistent interpreter); resolves the URL; denies the `lazysite/` system
directory outright; runs the **trust gate** (below); checks the manager-path gate;
sanitises the URI against traversal; runs the auth check, then the payment check,
then a preview-cookie check; serves from cache on the fast path; otherwise renders
the source. Managers bypass the cache so the injected admin bar is never baked into
anonymous HTML.

## Authoring: front matter

Front matter is the block between a leading `---` and the next `---`, parsed by a
deliberately minimal hand-rolled YAML-subset parser (zero non-core dependency, and
every value passes through a Template-Toolkit-directive stripper for safety). One
level of matching surrounding quotes is removed (`title: "Welcome"` → `Welcome`,
YAML semantics). Recognised keys:

| Key | Effect |
|---|---|
| `title`, `subtitle` | Page title/subtitle → `<title>`, `<h1>`, meta description, TT vars |
| `ttl` | Per-page cache lifetime in seconds; emits `Cache-Control: public, max-age=N` |
| `register` | List of registries this page joins (sitemap.xml, llms.txt, feeds, custom) |
| `tags` | Page tags, surfaced in `scan:`/registry objects |
| `date` | `YYYY-MM-DD` publication date for feeds and `scan:` sort (mtime fallback) |
| `tt_page_var` | Page-scoped Template-Toolkit variables (literal / `url:` / `json:` / `scan:` / `${ENV}`) |
| `layout`, `theme` | Per-page layout/theme override (name or remote URL). `theme` on a folder's `index.md` is inherited by every page beneath it (page, then nearest section, then domain; the content root's own index is the home page, not a section) - SM812 |
| `raw` | Run the Markdown pipeline but emit **no layout wrapper** (default `text/plain`) |
| `api` | Body is **pure TT, no Markdown, no layout** - for clean JSON endpoints |
| `content_type` | Explicit `Content-type` header (with `raw`/`api`) |
| `query_params` | Allowlist of URL query params exposed as `[% query.x %]`; bypasses cache |
| `auth` | `required` / `optional` / `none` |
| `auth_groups` | Required group membership (also doubles as payment bypass groups) |
| `payment` + `payment_*` | x402 payment gating and its parameters |
| `search` | Include in the search index (defaults to the site `search_default`) |
| `form` | Names and enables a form on the page (must match `forms/NAME.conf`) |
| `aliases` | YAML list of old/alternate site-local URLs the page also answers to (301 → canonical) |
| `aliases_temp` | Same list syntax, but the redirect is a temporary 302 (SM134 follow-ups) |
| `nocache` | `true` renders the page fresh on every request, never served from or written to cache |

A single-pass memoised "peek" reads the front matter **once per request** (keyed by
`path:mtime`) - historically the same file was opened five times.

## Authoring: the Markdown pipeline and fenced constructs

Custom fenced blocks are expanded to HTML *before* Text::MultiMarkdown runs, in a
fixed order: forms → `:::` divs → includes → code fences → oEmbed → MultiMarkdown →
Template Toolkit + layout → link fix-ups. Inline `<script>` blocks are protected
from the Markdown engine and restored afterward, and spurious `<p>` wrappers that
MultiMarkdown puts around top-level block HTML (`<p><section>…`) are stripped.

- **`::: classname` boxes** → `<div class="classname">…</div>`. Class names are
  allow-list-validated; the box body is itself run through Markdown so headings and
  lists inside a box render properly. The default layout's CSS provides `widebox`,
  `textbox`, `marginbox`, `examplebox`.
- **`::: include`** pulls another local file or remote URL inline, with extension-
  aware handling (`.md` → recursively rendered, code files → syntax-fenced, others →
  escaped). A `ttl=N` modifier lets a remote include drive page cache lifetime, and
  TT-variable source paths are resolved in a second pass. No recursion (loop-safe).
- **` ```lang ` code fences** → escaped `<pre><code class="language-LANG">`.
- **`::: oembed`** embeds YouTube/Vimeo/PeerTube/Twitter/SoundCloud (with endpoint
  autodiscovery) and **bakes the result into the cached page** - no client-side API
  calls.
- **`::: form`** renders an accessible HTML form from a compact `name | label | rules`
  grammar. Field types: text, `email`, `tel`, `date`, `time`, `number` (with
  `min`/`max`), `url`, `password`, `textarea`, and `select:a,b,c` (multi-word options
  supported); plus `required`/`optional`, `max:N`, `pattern:"…"`, `placeholder:"…"`.
  `pattern:` takes the rest of the line (or is quoted) and its punctuation must be
  escaped for the `v` flag browsers compile it with - an uncompilable pattern is
  ignored in full, so `validate_page` refuses one and `lazysite check` reports the
  ones already published (SM921).

  **The rules are enforced on the server, not only in the browser** (SM934,
  0.15.2). They used to reach the rendered HTML and stop there, so a direct POST
  was checked against nothing: a scanner put an SQL-injection string into a field
  declared `email` and it was stored. The rules are now **derived at render** into
  a sidecar beside the form's conf and enforced at submission, so what the server
  holds a submission to is exactly what the visitor was served - a hand-edited
  block cannot drift from it, and the rules cannot be located by anything the
  submitter controls. A breach is refused naming **the field and the rule**.

  A `pattern` the BROWSER could not compile is ignored at submission too, because
  ignoring it is what the browser does: enforcing it would refuse a visitor for a
  rule their page never applied, and treating "cannot compile" as "nothing
  matches" would turn a form from accepting everything into accepting nobody. A
  form whose page has not been rendered since the upgrade enforces nothing, which
  keeps working forms on the air. A declared-rule refusal is counted under its own
  outcome, **not** in the anti-spam "controls stopped N" figure.
  Each form carries an HMAC time-token, a honeypot field, and an inline `fetch`-based
  submit handler that swaps to a success message - wired to a delivery handler (see
  Forms).
- **`::: qr data="…"`** renders a QR code for the given value (a link, a payment
  URL, a wifi string, …), with an optional `size="N"` in pixels. It is a built-in
  content component - available on any layout - drawn client-side from the shared,
  self-contained `/assets/qrcode.js` (bundled qrcode-generator, MIT; in the SBOM).
  The value is only ever computed into a matrix, never inserted as markup, so there
  is no injection surface. Pass the value in `data="…"` (not the fence body, which
  Markdown would reflow).

Built-in content components live under `lazysite/templates/components/` and are the
fallback for the `::: name` component syntax: a `::: name` fence resolves against the
active layout's `components/NAME.tt` first, then the built-in dir - so a layout can
override a built-in, and built-ins (like `qr`) work everywhere.

## Layouts and themes (decision D013)

Layouts and themes are split. A layout (`lazysite/layouts/NAME/layout.tt`) is the
structural HTML/Template-Toolkit skeleton; themes nest beneath it
(`layouts/NAME/themes/THEME/`) and supply CSS custom properties generated from
`theme.json` into a `:root { --theme-… }` block. A theme declares which layouts it is
compatible with and is **ignored (with a warning) against an incompatible layout**  - 
a broken theme is cosmetic, a broken layout breaks every page, so they are governed
by separate capabilities. Layouts and themes can be local or fetched from a remote
URL (cached, sandboxed, assets bundled). If no layout is installed at all, an
**embedded fallback layout** renders a complete, self-styled page - the site always
renders. The manager has its own dedicated, non-themeable layout.

## Generated outputs: registries, scan, search

Pages opt into **registries** via `register:`; each registry is a Template-Toolkit
template (`templates/registries/NAME.tt`) rendered to an output file  - 
`sitemap.xml`, `llms.txt`, `feed.rss`, `feed.atom`, or any custom one you drop in. A
recursive page scan collects registered pages; regeneration is TTL-gated (4h) and
only happens on a real render.

**JSON-LD from front matter** (SM824). The head meta variables reach a layout
HTML-escaped at a single escape point, and that escaping has no inverse - so each
carries a `_raw` twin (`page_title_raw`, `page_subtitle_raw`, `page_meta_title_raw`,
`page_meta_desc_raw`, `page_author_raw`) and a `json` filter encodes one safely:

    <script type="application/ld+json">
    {"@context":"https://schema.org","@type":"Person",
     "name":[% page_title_raw | json %]}
    </script>

**A `_raw` value is not safe in HTML.** Use the escaped name in markup and the raw
name only inside `| json`; the filter escapes `<`, `>` and `&` as well as the JSON
control characters, so an author's `</script>` cannot end the element it sits in. It
takes scalars only - a reference becomes `""` rather than a guess about how an object
encodes. This is a **documented exception** to the single-escape-point rule rather
than a new one: `sections` has always reached layouts raw.

**The two feeds are ordered and bounded by the engine, not by their templates**
(SM942). Items come out **newest first**, sorted on the raw `date:` before it is
formatted - a template-side sort would order by weekday name, and would reach only
sites installed after the change, since registry templates install under bucket
`seed` and an upgrade never replaces them. A `date:` the engine cannot parse is
passed through to the feed verbatim and sorts last rather than above every real
date. `feed_items` caps the item count (default **50**; `0` means all of them), and
the templates receive `feed_updated` - the newest item's date - for `<lastBuildDate>`
and Atom's feed-level `<updated>`. The shipped templates use it; an older site keeps
its own template and gains the order and the cap without those two elements. The
shipped feed templates write every page value and address through the `html` filter
(SM1669), and the title and subtitle they write are `title_xml` and `subtitle_xml`,
two fields the engine sets beside `title_line` (the `title:` and `subtitle:` with
only the characters XML 1.0 forbids removed, so a page title keeps its brackets);
`title` and `subtitle` are unchanged, and a site's own feed template must apply the
filters itself.

**The sitemap carries `<lastmod>`, and `llms.txt` carries dates and authors**
(SM1665). Each page the registries list also gains three fields the engine sets:
`modified_iso` (the file's modified date as `YYYY-MM-DD`, the same value as the
page's `page_modified_iso`), `date_iso` (the page's own `date:` as `YYYY-MM-DD`,
month 01-12 and day 01-31, or empty when it has none or says something that does
not begin with such a date) and `author_line` (its `author:` on one line: format
characters and square brackets are removed, line breaks, other control characters
and space characters of any kind become an ordinary space, and the value is cut at
200 characters). These three names are set by the engine, and a front-matter key
of the same name is replaced in the registries. `sitemap.xml` writes `<lastmod>`
from `modified_iso`; `llms.txt` shows `date_iso` and `author_line` after the title,
lists the pages that give a date first, newest first, and then the rest in their
order. The order is made by the engine (one sort of the dated pages), as the feeds'
is. A site's own `sitemap.xml.tt` or `llms.txt.tt` is kept as it is; its entries
gain the three fields and nothing else changes. Two more fields are set the same
way (SM1669): `title_line` (the title on one line, with the square brackets,
angle brackets, backslashes, backticks and format characters removed and the other
control and space characters turned to a space, cut at 200 characters) and
`desc_line` (the description, `meta_desc` else `subtitle`, on one line with format
characters, backslashes and backticks removed, keeping its brackets, cut at 500);
`llms.txt` writes these two, and `title` and `meta_desc` are unchanged. The same
removals now apply to `author_line`. Each link in `llms.txt` is written from
`src_link`, the address of the page's Markdown source percent-encoded (a space is
`%20`, a bracket `%28` or `%29`, an `&` `%26`, a letter outside ASCII its UTF-8 bytes), so a
page file named with a space or a bracket gives one whole link; `url` is unchanged. The
Markdown source a link leads to, `<page>.md`, carries the page's `title`, `subtitle`,
`description`, `date` and `author` where it has them, each from a one-line value, and
no other front-matter key (SM825, SM1665). A registry is regenerated when its
file is older than the registry TTL, so a changed page shows its new `<lastmod>` at
the next regeneration and not at once. A site whose seeded `sitemap.xml.tt`
predates this release gains the field but not the `<lastmod>` line until it takes
the new template.

The **`scan:` directive** turns
`scan:/path/**/*.md filter=… sort=…` into an array of page objects (url, title,
date, tags, excerpt, searchable) usable in any template - the basis for blog
indexes, card grids, and the search index.

## Remote content and dynamic data

A `.url` file contains a single URL; the processor fetches it, renders the remote
body through the full pipeline, and caches it - with a TTL so the refetch happens on
the *next* request after expiry, never blocking the current visitor. Site variables
in `lazysite.conf` can likewise be `url:` (fetched JSON usable via TT) or `scan:`
(directory scans). Allow-listed CGI environment variables interpolate into config
(`${SERVER_NAME}` etc.; the untrusted `HTTP_HOST` is deliberately excluded). Query
parameters declared by a page are exposed as `[% query.x %]` and make that response
uncacheable. The visitor's own IP is available as `[% client_ip %]` - the direct
peer `REMOTE_ADDR` unless the request arrives from an address named in
`trusted_proxies` (default: the private ranges), in which case it is the rightmost
hop of `X-Forwarded-For` that a trusted peer did not contribute, sanitised to IP
characters; because it is per-request it is used on a `nocache: true` page (or a
small `nocache` JSON endpoint fetched by client-side script so the display page
stays cached) (SM135, SM929). **One definition of the request address** serves every
reader of it - the stored `_ip` on a form submission, the audit trail's actor
column, the login and form rate limits, the bad-URL auto-blocker and the daily
visitor hash - so a site behind a proxy counts, limits and blocks per visitor rather
than once for the whole world, and a visitor cannot choose what is recorded about
them (SM929).

## Multilingual language sets (SM179)

A site can carry several **sibling per-language content roots** - one docroot
subtree per language - bound together by a shared `lang_group` (settable per site
in `lazysite.conf`, on a domain via `domain-set`, on the CLI, and on the Domains
Add + Configure forms). Each root declares its own `lang` (`en`, `fr`, `th`, …),
which the processor threads through the response: `<html lang="…">`, a
`Content-Language` header, `hreflang` alternates plus an `x-default` (emitted in
both the layout `<head>` and `sitemap.xml`), and an engine-supplied
`[% languages %]` switcher structure a layout renders into a language menu (the
current language flagged, each sibling's URL resolved). A `lang:` value is
sanitised to a bare language tag before it reaches `<html lang>` or the header - the
0.8.0 review fixed a stored-XSS / response-header-injection path where an
unsanitised front-matter `lang:` from a content-only partner reached both
unescaped.

Chrome is localised too. Layout template strings resolve through `[% t %]` (a
per-language string table), `json:` site variables resolve **content-root-first**
(so a per-language data file overrides a shared one), and the engine's own emitted
pages - the bare 404, the no-`403.md` fallback, and the auth reject pages - are
localised from a built-in English table overlaid by `lazysite/i18n/<lang>.json`
(fail-closed: a missing string falls back to English; the 404 fallback escapes the
request URI). A `lang-status` action (gated `manage_content`) reports per-language
coverage, and `whoami` / the MCP discovery surface report a configured language set
even when `lang_group` is declared only on the domain aliases. A **conf-only change
now invalidates the page cache**, so a language or chrome edit is never served
stale under any process model, and per-host caches are listed and cleared per host
on the Cache page (SM179 P8).

## Caching

Rendered HTML is cached as a sibling `.html`, served when newer than its source (or
within a page `ttl`). Writes are **atomic** (temp-then-rename), **refuse zero-byte
output** (an empty cache file would permanently shadow regeneration), and are
**realpath-guarded** against symlink escapes. A separate content-type cache
preserves custom headers across cache hits, and Template Toolkit keeps an on-disk
compiled-template cache - an unwritable compile cache cannot break rendering: the
render retries once without it, a failed manager-layout render shows a loud error
banner naming the TT error (public pages keep the silent fallback chrome), and
`lazysite-check` probes `cache/tt` writability (`--fix` clears the tree - it is a
pure cache). The whole cache base can be relocated off the docroot via
`LAZYSITE_CACHE_DIR` (used by the dev server's browse mode so it writes nothing into
a tree it is merely viewing). `LAZYSITE_NOCACHE=1` forces a one-off uncached render.

Cache is bypassed for: `nocache: true` pages (rendered fresh every request, for
genuinely per-request content such as `[% client_ip %]`), query-param requests,
auth/payment-protected pages, and previews. **Alias redirects** are resolved on the
no-source-found path only, so a cached real page always takes precedence over an
alias (`aliases:` for 301s, `aliases_temp:` for 302s - SM134 + follow-ups).

## Render-time security

- **Path traversal**: URI sanitisation rejects null bytes, `..`, and dangerous
  characters; every read and write realpath-checks that the target stays inside the
  docroot.
- **No directory listing**: a directory resolves only if it contains `index.md`,
  else 404 - there is no autoindex anywhere in the processor.
- **System-dir & sidecar deny**: `/lazysite/*` → 404 (SM1685: the shipped web server templates and the front door agree); `*.brief` authoring sidecars →
  404 (and excluded from scans/registries).
- **Source is never served from disk** (SM797): every shipped front end (Apache,
  Hestia's proxy and origin, nginx, and the generated per-domain rules) hands the
  engine's source types - page markdown, `.url`, `.brief`, backups and editor
  litter, config and keys, executable source - to the engine whether or not the
  file exists, so `/about.md` renders `/about` and a backup is *not found* on every
  front end, with or without an ACL store. `t/lint/131` pins each config to the
  engine's own list.
- **Template-injection defence**: front-matter values and resolved variables are
  stripped of `[%`/`%]`; every Template instance runs with `EVAL_PERL => 0`.
- **Script-capable `content_type` downgrade** (ADR 0006, 0.8.0): a `raw:`/`api:`
  page may not serve a script-capable type - `text/html`, XHTML or SVG is
  downgraded to `text/plain` at serve time, closing a stored-XSS path a
  content-only delegate could otherwise reach. 0.9.12 extended the same rule to the
  **write path**: the manager save and WebDAV PUT refuse such a page outright (415),
  so raw content stays themed and on the no-CDN policy rather than being caught only
  at render.
- **SSRF defence**: every outbound fetch (remote pages, includes, oEmbed, `url:`
  vars, remote layouts) is screened against loopback/private/link-local/metadata
  addresses before any network I/O.
- **Header spoof defence (the trust gate)**: the processor deletes client-supplied
  `X-Remote-*`/`X-Payment-*` headers unless a trusted source set them (see Auth).
- **Baseline response headers**: `X-Content-Type-Options: nosniff`,
  `X-Frame-Options: SAMEORIGIN`, `Referrer-Policy: strict-origin-when-cross-origin`,
  and `Vary: Cookie`; protected pages are `no-store, private` and never cached.

## Engine-served system pages (SM201)

The engine's own pages - login, the credential-**claim** page, and the `402`/`403`/
`404` responses - are served from a protected **`lazysite/templates/system/`** tree
rather than depending on a copy inside the served content. Each route resolves
through a **three-tier fallback**: a content-root copy (so a site or a
content-rooted sub-domain may still override the look), then a docroot-root copy,
then the protected default. A deleted or never-seeded copy therefore **self-heals**
- a missing `/claim` page no longer 404s - and `lazysite-check` verifies each route
resolves.

---

# Part II - Authentication and identity

Authentication is provided by a thin wrapper CGI (`lazysite-auth.pl`) that sits in
front of the processor and manager: Apache routes everything through it
(`FallbackResource`), it validates a signed cookie, sets the trusted `X-Remote-*`
headers, then `exec`s the real target. The processor itself contains no auth code  - 
it only consumes the header contract.

## The session model

- **Signed cookies, no server-side session store on the request path.** The
  cookie carries an HMAC-signed `username:timestamp:sid:groups` payload - a
  stateless, tamper-evident session token with a short random session id
  (legacy 3-field cookies remain valid until natural expiry), `HttpOnly;
  SameSite=Lax`, `Secure` under HTTPS, 24-hour expiry, compared constant-time.
- **Sessions are visible and revocable** (SM141). Login appends one line (sid,
  user, time, IP, sanitised UA) to `lazysite/auth/sessions.jsonl` (24-hour
  self-pruning, loss-tolerant - a registry failure never blocks login), and
  cookie verification checks `lazysite/auth/revoked.json` (revoked sids +
  per-user `not_before`, which also kills pre-sid legacy cookies; an absent
  file costs one stat, a corrupt file fails open with a loud warning, never a
  lockout). The manager **Sessions** page lists live sessions and offers
  per-session Sign out and per-user Sign out everywhere; rotating the HMAC
  secret stays as the everyone-at-once lever.
- **Trusted headers + the trust gate.** Identity reaches the processor only as
  `X-Remote-User`/`-Groups`/`-Name`/`-Email` (names configurable). These are trusted
  *only* when a trusted source set them: the wrapper sets a one-shot trust signal
  after validating the cookie, and the processor's trust gate strips the headers
  otherwise. This two-signal model lets the built-in auth and an external auth proxy
  (Authentik/Authelia) share one header contract while staying spoof-proof; the edge
  web server is also expected to `RequestHeader unset` them (defence in depth).
- **CSRF.** Manager writes require an HMAC-over-(user, hour-bucket) token, accepted
  via header, JSON body, or query param, with a one-hour grace. The gate is keyed on
  **HTTP method** (every POST is a write) rather than an action allowlist, so a new
  write action can't be left unprotected. Static-token (API) clients are *exempt*
  (no cookie ⇒ no ambient authority ⇒ no CSRF vector), and combining cookie + token
  auth is refused so the exemption can't ride a browser session.

## Credentials

- **Store.** Flat files: `auth/users` (`username:hash`), `auth/groups`, and
  `auth/user-settings.json` (capabilities, expiry, TOTP, provenance). Editable by
  hand, the manager Users page, or `tools/lazysite-users.pl`.
- **Password hashing.** Salted iterated SHA-256 (100 000 iterations), constant-time
  verify, with transparent auto-rehash of any legacy unsalted hash on next login.
- **Machine tokens.** High-entropy `lzs_` bearer tokens (256-bit) used as the
  WebDAV/API/MCP password; stored hashed (single iteration suffices for a random
  secret, and avoids a 100k-iteration KDF on *every* WebDAV request), shown once,
  with a 24-hour default expiry.
- **Single-use secrets.** Setup/reset **claim** links and partner **pairing keys**
  are single-use, short-lived, hashed, and redeemed under a lock (no replay/races).
  The credential *holder* sets their own secret - the operator never sees it.
- **MFA (TOTP).** Optional RFC 6238 second factor (self-contained, no CPAN) plus
  recovery codes, with a replay-aware verification window.
- **Forgot-password.** Emails a setup link (gated on the SMTP extension), always
  returning a generic response - no account/email enumeration.
- **Sub-user delegation.** A partner holding `create_sub_users` can mint scoped
  sub-accounts; onward delegation requires holding the capability itself (no
  escalation). An operator can **promote a sub-user to top level** (an
  operator-only clear of `managed_by`) and can separately set an explicit
  `scope_independent` flag that lifts the `created_by` scope ceiling; the
  provenance stamp is never rewritten (SM194). In the manager this is the
  **Content access** control - "Set by its own grants alone" - which also shows
  the chain of ancestors currently capping the account, so an operator can see
  whether the toggle would change anything (SM233).

Every gate runs *after* credential verification, so disabled/expired/MFA states
never act as an oracle for valid usernames or passwords. All randomness is CSPRNG
(`/dev/urandom`) and **fails closed**.

## OAuth 2.1 - the AI web path

Claude.ai's **web** connectors are OAuth-only (no static-bearer field), so
`lazysite-oauth.pl` + `Lazysite::Auth::OAuth` implement a minimal OAuth 2.1
authorization server: RFC 9728 + RFC 8414 discovery metadata, RFC 7591 dynamic
client registration, mandatory PKCE (S256), and access/refresh tokens. The consent
model reuses lazysite's one-time-code pattern: the operator mints a single-use
**connect code** from the Users page, the human pastes it at the consent screen to
prove they may act as that partner, and the issued token resolves to **the same
partner grant** (capabilities + ACLs) as a static bearer would. No secret is ever
typed into the third party. Tokens are stored hashed, short-lived, and
garbage-collected; the MCP server accepts either an OAuth access token or a
`partner:lzs_` static bearer and converges both on one enforcement path.

---

# Part III - Authorization: capabilities, ACLs, and the deny-list

Authorization is two layers - coarse per-actor **capabilities** and fine per-object
**ACLs** - both enforced in the shared core, plus a hard **deny-list**.

## Capabilities

Channel x action grants carried by **groups** (`groups-settings.json`, edited on
the manager Groups page); an account's rights are the union across its groups
(SM095, see `docs/adr/0003`). There are no per-account grants and no
inheritance - every grant is explicit. All four surfaces (manager UI, control
API, MCP, WebDAV) resolve through the one resolver
(`Lazysite::Auth::Settings::caps_for`); `whoami` reports the caller's full
effective set.

**Channels** (where you may operate):

| Capability | Gates |
|---|---|
| `ui` | The manager UI: login landing, the `/manager` gate, operator pages |
| `webdav` | The WebDAV publishing endpoint |
| `api` | The token control API |
| `mcp` | The MCP connector |

**Actions** (what you may do - you need a channel AND the action):

| Capability | Gates |
|---|---|
| `manage_content` | Content read/write (pages, assets) |
| `manage_nav` | Navigation save, and the raw `nav.conf` over WebDAV (the structured read, `nav-read`/`read_nav`, needs no capability - SM943) |
| `manage_forms` | Form configs and bindings |
| `manage_themes` | Theme activation and authoring under `lazysite/layouts/**` |
| `manage_layouts` | Layout activation and structure authoring |
| `manage_config` | `config-set`; site configuration + extension registry |
| `manage_domains` | The multi-domain admin and portable site packages (split out of `manage_config`, SM160) |
| `manage_users` | User/group administration only - not the operator (SM991: the operator is a member of the operator group, the group carrying the `manager` flag) |
| `analytics` | Visitor-stats analysis (`analyse_visitors`) |
| `audit` | The audit trail (its own capability, split from analytics) |
| `notifications` | The manager notices bell - operator notifications such as form submissions and requests awaiting a response (SM136; seeded on `user-managers`) |
| `read_submissions` | Least-privilege read of stored form submissions, without the broader `manage_forms` (SM187) |
| `delete_submissions` | Delete **any** submission on the site, over the API. Off by default, and separate from `read_submissions` - a stored row records no author, so this cannot be narrowed to the rows a caller created (SM924) |
| `create_sub_users` / `delegate_sub_user_creation` | Sub-account creation and onward delegation |

The per-account `ui` flag in `user-settings.json` survives only as the
human-vs-token account type (interactive login on/off), not as a capability.

Each MCP tool and control-API action declares its required capability; a token
client is confined to the control-API subset regardless of the cookie-manager
surface, and unknown actions are refused.

## Cross-plane consistency and service killswitches (0.9.0)

A surface-exposure audit across the four planes (cookie manager, control API, MCP,
WebDAV) drove two hardening changes that make authorisation uniform and explicit:

- **Cross-plane capability consistency.** The same resource was in places gated by
  different capabilities per plane. WebDAV nav/form editing now uses the
  fine-grained `manage_nav` / `manage_forms` (was `manage_config`), matching the
  API/MCP planes and the central `Capabilities` map. A drift-guard test pins the
  WebDAV `@DANGEROUS_EXT` list to its canonical source, and the capability-gate
  guarantee test fails the build if a capability-gated cookie mutator is ever left
  off the CSRF force-list (`site-backup-*` were capability-gated but not
  POST-forced - now closed). The grants resolved but not surfaced to the
  cookie-manager gate (`manage_domains` / `feedback` / `read_submissions`) all now
  take effect, pinned by a parity test.
- **Service killswitches.** Only WebDAV had the intended dual control (a conf
  killswitch plus a capability). The MCP server, OAuth server, control-API token
  path, and auth token-exchange were always-on and invisible. Each now has a conf
  killswitch (`mcp_enabled` / `oauth_enabled` / `control_api_enabled` /
  `token_exchange_enabled`), **default off**, read through one shared helper so the
  gates cannot drift, and surfaced as a toggle in the manager's **Services** section.
  A disabled surface refuses **before doing any work and discloses nothing** -
  MCP/OAuth refuse pre-auth including discovery; the control API refuses before
  verifying a token; a switched-off service answers `200 {ok:0,
  code:"service_disabled"}` rather than a misleading 404. This is the one BREAKING
  posture change of the 0.9 line: after upgrade an operator enables the surfaces it
  uses in Settings → Services; nothing is auto-migrated by design.

## Capability clarity in the manager

Several 0.9.x changes make the capability model legible rather than silent:

- **Grant-to-enable hints** (SM191): a capability-gated area a user cannot yet reach
  shows a hint telling an operator which capability to grant, rather than simply
  being absent.
- **Channel-surface ticks** (SM197): the permissions grid ticks only where a
  capability actually has a channel surface, so an impossible combination is never
  shown as available.
- **Inert-group warning** (SM198): a group carrying capabilities but no members is
  flagged as inert (it grants nothing until someone joins).
- **Dormant-capability indicators** (SM180): the Groups and Users capability grids
  flag a channel capability granted while its site service is switched off (a
  dormant grant that silently does nothing) - indicate, never block.

## Limiting who can see content

A site can restrict **a page, a file, a folder, or the whole site**, and the
restriction applies to visitors as well as to authors. The full reference,
including the resolution order and the per-channel table, is
`docs/architecture/access-control-model.md`.

There are two mechanisms, answering two questions:

Who may read a **page**
: `auth:` and `groups:` in the page's front matter, with `auth_default` in
  `lazysite.conf` as the site default.

Who may read or write a **path**
: the ACL store, `lazysite/auth/acls.json` - a file, a folder (covering
  everything beneath it), or `/` for the whole site including its assets.

**Protection is opt-in.** A file nobody has mentioned is public, and a site that
has never protected anything behaves exactly as it always did - which is what
made this safe to extend to existing sites. Note the corollary: `auth_default:
required` closes the **pages** and does not reach static files, so a wholly
private site wants a root ACL entry rather than the site default alone.

Two policies, differing in what a visitor gets:

- **Gated** - anonymous visitors are sent to sign in; the response is never
  stored by a shared cache.
- **Draft** - a 404, and absent from the sitemap, the feeds and search. Held-back
  content should not answer at guessable URLs, because a login form confirms the
  page exists.

Set it from the manager (Files -> a folder's actions, or the per-file
permissions editor), over MCP (`set_permissions`), or over the control API
(`acl-set`). One writer, so a section and a file are governed by the same store
and the same rules.

**Protected content is moved out of the document root**, into a private store
beside it, and moved back when the restriction is lifted. This is what makes the
restriction hold: there is nothing left in the served directory for a web server
to hand out, so no front-end rule is needed and none can be got wrong. A page's
notes travel with it, and any cached copy of the page is dropped.

A rule that names only who may **edit** leaves the content published - it
restricts authoring, not reading, and taking a public page offline to express
that would be the wrong answer.

The one exception is the **whole-site** rule, which cannot move anything: the
document root cannot be moved out of itself. It is enforced by the engine, and
the manager says so when you set one.

Backups include protected content, because a backup is how content is recovered.
Site packages and the content history do not - a package travels to another
organisation without the rules that govern the content, and a history can be
pushed to a remote. Both **report what they left behind** rather than leaving it
to be discovered.

**Verify it from outside**, because the front end decides whether a request ever
reaches the engine: `lazysite check --check-acl https://example.test` gates a
probe, fetches it anonymously under several file extensions, and fails if any
bytes come back. A plain `lazysite check` also fails if any protected file is
found sitting in the document root as well.

## Per-path ACLs: the model

The store maps a docroot-relative path to `{ owner, read:[…], write:[…] }`.
**No entry means allowed** (the account's namespace scope governs), the owner is
always allowed, and list entries may be a username or `@group` - matched
case-insensitively, with nested groups expanded. ACLs only ever *narrow* access,
and they bind identically across the manager, the control API, MCP and WebDAV
through one shared check, plus a module-free copy in the processor for the
public read path (ADR 0001; `t/lint/31` pins the pair).

The **two auth domains** differ in one respect: a cookie **operator** inside the
manager bypasses ACLs, but a **token/WebDAV/MCP partner is never an operator**
and is bound by per-file ownership like any external author - the linchpin that
stops external partners escalating. That bypass applies to the authoring
surfaces only, never to the anonymous read path. A partner's `@group`
memberships resolve from its account on every channel (SM288).

## The deny-list

A hard, exact-path deny set is never readable or writable through the content
tools: the HMAC secret, the user/group/settings files, and **any `*.pl` script**.
A config-driven layer adds blocked directories and extensions. The WebDAV
authoriser denies the whole `lazysite/` subtree **except** three gated carve-outs:
`nav.conf` (with `manage_nav` since 0.9.0), per-form `lazysite/forms/<name>.conf`
(with `manage_forms` since 0.9.0, its targets naming existing handlers and nothing
else since 0.13.13 - but never `smtp.conf`, `handlers.conf` or `schedule.conf`), and
theme/layout authoring under `lazysite/layouts/**` (with the theme/layout
capabilities). `lazysite.conf` itself is never WebDAV-writable. The blocklist
applies on **reads too**, so script source can't be fetched. Failures return a
machine-readable `kind`: `blocked`, `blocked-config`, `not-found`, `permission`,
`binary`, `too-large`, `invalid-path`, or `exists`.

## Audit trail

A single append-only writer (`Lazysite::Audit`) records **material events only**  - 
state changes and security grants, never browsing - to `lazysite/logs/audit.log`,
used by every state-changing entry point. Each line is `ts | user | action | target
| ip | status | origin [| detail]`; `origin` distinguishes `ui` (cookie), `api`
(token), `dav`, `mcp`, `cli` (the users tool run from the shell, attributed to the
invoking OS identity), and `install`; `save` is recorded as `create` or `edit`;
failures record the reason. One entry per operation: each web surface audits its
own requests, and the users tool audits only when NOT driven through `--api`
(where the calling surface has already recorded the actor). Shell user management
(setup-sysop, add/remove/rename, credential and claim issue, group and
capability changes) is fully on the trail - secrets themselves never are. This is
deliberately **non-overlapping with the access log** - it answers *who changed
what, to what, when, from where, and the outcome*. The manager audit viewer
paginates (50/page), filters by user and by target (one file's history), links a
page target to its editor, and shows the failure reason on failed events.

The writer is failure-loud: the log is created umask-proof at `0664` (so the CLI
and the www-data CGI can always append to the same file via the setgid logs dir),
an owned file that lost its group-write bit self-heals on the next append, and a
write that still fails emits a WARN naming the lost action instead of vanishing.
Application diagnostics are forwarded to syslog **at WARN and above by default**
(SM932): `log_event`'s other sink is STDERR, and whether STDERR reaches a readable
log is the web server's decision rather than the engine's - on some FastCGI
arrangements it reaches nothing. `forward_diagnostics` takes a level (blank =
WARN and above, `off`, a level name, or `on` for every level). The **Logging &
forwarding** extension manages that key and `syslog_facility`, and can separately
forward each audit entry (`forward_audit`, a plain on/off, default **off**).
All forwarding is best-effort, never blocking, with the on-disk log as the record.

---

# Part IV - Payment (x402)

A page marked `payment: required` is gated behind the **x402** HTTP payment
protocol. Verification follows the same trusted-header pattern as auth: an upstream
payment proxy sets `X-Payment-Verified: 1` (stripped by the same trust gate unless
trusted). Unpaid requests get `402 Payment Required` with an `X-Payment-Response`
JSON header describing the terms (amount converted to the asset's smallest unit,
USDC on Base by default), rendering a custom `402.md` if present. Authenticated
members of a page's `auth_groups` bypass payment entirely - membership substitutes
for per-article payment, reusing the auth-group machinery. A working demo ships
(`payment-demo.pl`). This gate protects a page; taking a **card payment for an
order** is a different feature, the payments extension in Part V. The site's search and
every `scan:` list show a paid page by its title, subtitle and date with no text of its
body (SM1672): no excerpt is cut, and the body is not searched, so a paid page is found by
its title, subtitle and tags only.

---

# Part V - Publishing and management surfaces

The manager UI, control API, WebDAV, and MCP connector are four front-ends over the
same action handlers (`lib/Lazysite/Manager/*`), the same lock store, the same ACL
store, and the same audit log.

## The manager UI

A set of ordinary lazysite pages under a dedicated manager theme, calling the
control API over `fetch`. Access requires authentication plus the `ui`
capability granted through a group (SM138: the legacy `manager_groups` conf key
is retired - migrated groups received their capabilities explicitly). The pages:

- **Config** - schema-driven site settings (driven by the processor's own
  `--describe` descriptor), active layout/theme dropdowns, an extension registry
  (tick to enable/disable discovered extensions), and - since 0.9.0 - a **Services**
  section whose toggles enable the remote surfaces (MCP / OAuth / control API /
  token exchange), each **off by default** (see Part III). The whole page now loads
  through `config-read` and saves each key through the audited, per-key `config-set`
  (SM042), retiring the legacy pseudo-extension save path that silently dropped keys
  outside its schema - a parity guarantee test fails the build if the page's keys
  ever drift from the API's read/write sets.
- **Files** - a browser over the docroot with per-row metadata, create/upload/delete,
  a type filter, bulk select with zip download and bulk delete, an inline
  **permissions editor** (owner select + per-principal r/w chips drawn from a
  user/group picker), lock glyphs, and `.brief` sidecar controls.
- **Editor** - front-matter form + raw-YAML toggle + body editor + live preview,
  with a **collaborative edit lock** (auto-renewing, 5-minute timeout), **stale-lock
  take-over** (which refuses to clear a live WebDAV lock), and **mtime conflict
  detection**.
- **Nav editor** - drag-and-drop reorder, indent/outdent nesting, link-vs-heading
  toggle; saving rebuilds the all-pages cache (nav is on every page).
- **Extensions** - per-extension config forms (password fields never returned), action
  buttons, and the form submissions viewer.
- **Handlers** (0.13.13) - the named functions a form or the schedule calls, which
  forms call which, and what the timer calls, in one page; each handler's fields
  drawn from its type, a table or connector chosen from the site's own list.
- **Themes** - installed-themes panel (activate/deactivate/rename/delete),
  **preview** any theme in your session via a signed cookie, **upload** a theme zip,
  and **install from GitHub Releases** of the configured layouts repo.
- **Users** - add/remove/rename, set/clear passwords, group membership, a
  read-only **capability grid** (channel x action, derived from groups; edited
  on the Groups page), **2FA**, **Generate credential** (a one-shot `lzs_`
  token), WebDAV scope, and the **AI partner onboarding** flows (connect code
  for the web OAuth flow; pairing-key brief for Claude Code / scripts), plus
  account disable/enable/reassign. Sub-user management is scoped to the
  actor's own subtree, and a delegate moves an account only under itself or an
  account it manages ("Move under" offers just those; SM1656); an operator can **promote a sub-user to top level**
  (clearing `managed_by`) and, separately, set an explicit `scope_independent`
  flag that lifts the `created_by` scope ceiling - the provenance stamp itself is
  never rewritten (SM194). A group change that would strip an account's last
  manager-access group raises a warning before it applies.
- **Groups** - the capability editor: each group carries its channel + action
  grants and a description; members inherit the union.
- **Sessions** - the live-session list (SM141): user, signed in, IP, device,
  a "this session" marker; per-session **Sign out** and per-user **Sign out
  everywhere**, plus secret rotation as the everyone-at-once option.
- **Cache** - list cached pages (with orphan badges), invalidate one or all.
- **Stats** - the visitor-statistics dashboard, reading lazysite's own
  first-party access log as the primary source (SM140; the server log is the
  fallback tier), plus the bad-URL blocker's blocked-IP list with unblock.
- **Audit** - the paginated, filterable audit viewer, timestamps in the viewer's
  local timezone.
- **Backups** - typed sections (Content / Full-system); create/download, with
  content restore in-app and full-system restore via the CLI; plus a **Site
  packages** panel (list / download / upload / apply / delete) for portable
  per-domain packages (see Domains and multi-site).
- **Domains** - the multi-domain admin (gated on `manage_domains`): add / configure
  / remove the ADDITIONAL first-class domains that share the instance, each with its
  own content root, per-domain SEO and language (`lang`/`lang_group`), and access
  control; per-domain **preview** (pre-DNS, server-side render), a **Check**
  (public-IP, cert SANs, proxy-aware, SSRF-guarded), and per-domain **Export site**
  to a portable package (see Domains and multi-site). The primary/default site
  lives in Site settings; the Domains page lists only the additional domains.

**Recent-change markers** (SM103): the Files and Users pages show a small dot on a
row changed within the last day (a `recent-changes` action reads the audit-log
tail), with a when / who / what tooltip. When the manager is enabled, the processor
injects a compact **admin bar** on site pages for managers (Manage, Edit-this-page,
Sign out, a no-password warning).

## The control API

A single CGI (`lazysite-manager-api.pl`), action by `?action=`, JSON responses. Two
mutually exclusive auth shapes (cookie/manager via the wrapper, or
`Authorization: Basic user:lzs_token`); the method-keyed CSRF gate; per-token
capability gating; and a per-token rate limit (token-bucket, burst 200 / refill
20·s⁻¹, HTTP 429 + `Retry-After`). The verbs cover file CRUD + lock/preview/upload/
download/zip, ACL get/set/remove, cache list/invalidate, allow-listed `config-set`,
the full theme/layout management set, artifact manifest/validate, users/principals
(proxied to the users tool), extensions/handlers/form-targets, nav read/save, backups,
SM071 preview grant/clear, `whoami`, `version`, `audit`, the session controls
(`sessions-list` / `session-revoke` / `user-revoke`, `manage_users`-gated and
not reachable by token clients), and `rotate-auth-secret` (the mass-logout
lever - rewrites the install HMAC secret, invalidating every session at once).

## File operations, locking, ACLs

The shared `Manager::Files` handlers underpin every surface: `list` (with size,
type, lock, ACL, and sidecar flags), `read` (refuses binary), `save` (lock + mtime-
conflict + ACL checks, cache + registry invalidation; a `nav.conf` save clears all
HTML), `delete` (no recursive delete), `mkdir`, and `move` (which carries the
`.brief` sidecar + generated `.html` and **re-keys the ACL**). A single lock store
(`manager/locks/`) is shared with WebDAV - a manager save respects a live WebDAV
lock and vice-versa - and theme/layout activation takes an artifact-level lock
across validate→snapshot→flip. Two more (SM096): `copy` **duplicates** a page (and
its `.brief`, the copy owned by its creator), and `migrate-to-local` turns a `.url`
remote page into a local `.md` by fetching the body through the shared,
SSRF-guarded `Lazysite::Fetch`. Saving or deleting a page maintains its
alias-redirect entries (`aliases:` 301 / `aliases_temp:` 302, SM134 + follow-ups),
and so do `move`, `copy`, migrate-to-local and WebDAV MOVE/COPY - a rename re-keys
the map without waiting for the next save. The Files page shows the current map in
a read-only Aliases card (alias → target with a 301/302 badge), backed by the
`aliases-list` read action (token clients: `manage_content`).

## Themes and layouts management

Activation is a careful, reversible operation: take a lock, **validate** the
candidate (theme.json present + non-empty compatible `layouts[]`; layout.tt
compiles), optional **optimistic-concurrency** check against a content-hash digest,
**snapshot** the outgoing version (with retention pruning), flip the pointer,
**invalidate only generated HTML**, and **mirror theme assets** to the public path.
Layout activation additionally enforces a compatible (layout, theme) pair. Themes
can be deleted/renamed/uploaded (zip, with zip-slip protection and strict
`theme.json` validation), or installed from **GitHub Releases** of a configurable
`layouts_repo` (with a lazy per-release content preview). The content-hash
**manifest** doubles as the optimistic-concurrency token and a drift detector.
Theme install no longer auto-activates (SM176) - installing lands the candidate,
activation stays a separate deliberate step.

The **layout catalogue** (`list_layout_catalogue` / the control-API
`layouts-manifest` action) lists every layout in the configured layouts repo,
installed or not, each with `name` / `version` / `default_theme` / `themes[]` /
`installed` and - since SM206 - a one-line `description` and optional style/audience
`tags`, so an author (or an agent) can choose a base layout by purpose without
installing and inspecting it. Absent description/tags degrade to empty, never an
error. See **Theme authoring and external-design ingestion** below for the
one-call theme scaffold, token-vocabulary discovery, and the Figma bridge that
build on this surface.

## Theme authoring and external-design ingestion (0.9.14)

Restyling a site, building a bespoke theme, or bringing a design in from an
external tool used to mean path-knowledge plus a five-step `write_file` sequence
with several documented sharp edges. 0.9.14 turns theme authoring into a first-class,
validated, discoverable workflow across the MCP connector, and adds a documented
method for ingesting an external design (Figma) with **no lazysite-side fetcher and
no stored third-party credentials**. Everything here is gated by the existing
`manage_themes` capability - no new capability, no new transport.

### The token contract, made explicit (SM203)

A layout's reference CSS consumes a small, regular set of CSS custom properties -
`var(--theme-colours-primary, …)`, `var(--theme-fonts-body, …)` and friends - which
a theme supplies through its `theme.json` `config` block (the processor turns each
`config` entry into a `--theme-GROUP-KEY` declaration in a `:root { … }` block,
stripping `;{}<>` from every value as it emits). Historically the *vocabulary* a
layout expects was discoverable only by reading an existing theme's `main.css` and
grepping for `var(--theme-`.

`layout.json` now carries an **optional, declarative `tokens` block** naming the
custom properties the layout's reference CSS consumes, grouped as the config is:

```json
"tokens": {
  "colours": ["primary", "text", "heading", "background", "border", "accent"],
  "fonts":   ["body", "heading", "code"]
}
```

It is **documentation-as-data, never enforced at render**: the `var(--theme-*,
<fallback>)` chain is unchanged, a theme may supply extra tokens or omit declared
ones, and the fallback covers any gap. A theme that mis-supplies the declared
tokens at activation logs a **non-fatal warning** (comparing declared vs supplied
sets) - the loose coupling is a designed property, so a mismatch is surfaced, never
rejected. The shipped layouts (the `lazysite-layouts` repo) carry these blocks.

`layout.json` may also say the engine it needs, `"requires": { "lazysite":
"0.15.11" }` (the catalogue writes it in every layout). Installing or activating
such a layout on an older engine **warns and goes ahead** (SM1378, as SM337 warns
for a layout with no `[% nav %]`): the reply carries `requires` and a `warning`
naming both versions, on install, on activation and on binding the layout to a
domain. The running engine is the site's `.install-state.json` version.

### `theme_tokens` - token-vocabulary discovery (SM204)

A new MCP **read** tool (`manage_themes`, not audited) answers the first question
any restyling task asks - *what is the token vocabulary, and what do exemplar values
look like?* - in one call:

- given a **theme**, it returns that theme's parsed `config` (groups, keys, values)
  plus `name` / `version` / `layouts` from its `theme.json`;
- given a **layout** (no theme), it returns the layout's **declared** `tokens`
  block plus the layout's default theme `config` as exemplar values; if no block is
  declared it derives the vocabulary from the default theme and marks the result
  `derived: true`;
- given neither, it defaults to the active layout + active theme.

It reuses the existing theme readers and adds only the `theme.json` `config` parse
that `list_themes` does not do. It works standalone via the derived mode and is
richer once a layout declares its tokens.

### `create_theme` - one validated call to scaffold a theme (SM205)

A new MCP **write** tool (`manage_themes`, audited) collapses the whole scaffold
into a single validated call, retiring every sharp edge the old sequence carried
(nested directories, validation only at activation, assets that must live under
`assets/`). It validates **eagerly, before writing anything**:

- `name` sanitised to `[A-Za-z0-9_-]`;
- `config` values are ASCII strings free of `;{}<>` - **the same characters the
  render-time emitter strips** - so the author is told up front about a value that
  would otherwise be silently altered at render (a clarity safeguard, not a new
  security boundary - the render-time strip remains the enforcement);
- the target `layout` exists and is installed.

On failure it returns the existing `{ ok: 0, error, kind }` model with
`kind: "validation"` naming the failing rule, so an agent can fix without
re-reading docs. On success it scaffolds
`lazysite/layouts/LAYOUT/themes/NAME/` with a `theme.json` (`layouts: [LAYOUT]`,
`author` from the partner identity, default `version` `1.0.0`) and
`assets/main.css`. **When `css` is omitted it copies the layout's default theme
`main.css`** as the starting point - encoding *copy-nearest-and-adapt*: the
`config` tokens restyle the copy immediately through the `var(--theme-*)` chain,
and CSS craft can follow. An optional `activate: true` runs the existing
activate/mirror/cache-clear path. If the layout declares `tokens`, a coverage check
is returned as **warnings** (declared tokens the theme omits, with the fallback
values that will apply; supplied undeclared ones) - warn, never reject. The tool
returns created paths, warnings, and preview guidance (the source-CSS preview URL
before activation, the mirror URL after).

A folded-in fix removes the old *fix-then-must-reactivate* trap: a `theme.json`
written through the general `write_file` path now runs the **same theme validator
eagerly** and returns warnings, exactly as `write_file` already validates a page -
no need to reactivate a theme just to learn a value was rejected.

### `layout.tt` is readable text (SM202)

The binary/text decision is extension-based, and `.tt` was missing from the
editable-text allowlist, so `read_file` / the history View / WebDAV refused a
Template Toolkit `layout.tt` as binary. That blocked the sanctioned
**copy-nearest-layout-then-adapt** workflow (the active layout is write-locked, so
an author copies a sibling `layout.tt` and edits it - which requires reading it).
`.tt` is now an allowlisted text extension across all three read paths at once; a
genuine binary (`.png`, `.pdf`) is unaffected. The 23 shipped `layout.tt` files
were audited as clean UTF-8 - this was an allowlist gap, not file corruption.

### The `/docs/integrations/` namespace and the Figma helper (SM208)

A new **`/docs/integrations/`** documentation namespace (index + per-tool helper,
each registered for `llms.txt` and `sitemap.xml`, cross-linked from the
building-sites and layouts briefings and the AI-agent onboarding) documents how an
agent brings an **external source** into lazysite through the sanctioned channels.
Its first entry, **`/docs/integrations/figma`**, documents the **dual-MCP method**,
a locked design decision:

- The agent connects the **Figma MCP server** (source) and the **lazysite** MCP
  connection (destination) in one session and bridges them. Figma's
  `get_variable_defs` extracts the design's variables and styles and is **free on
  all Figma plans**, where the Variables REST API is Enterprise-gated -
  `get_metadata` / `get_screenshot` orient the work and check fidelity. There is
  therefore **no lazysite-side Figma fetcher, no stored Figma credentials, and no
  new transport** - the deliverable is documentation that makes the bridge reliable.
- The translation is deliberately **semantic, not pixel-repro** (an explicit
  anti-goal). *Identity* - palette, fonts, corner radius, content widths - transfers
  as tokens near-mechanically (role-named variables map straight onto the layout
  vocabulary via `theme_tokens`; value-named ones need a role assigned from the
  screenshots); fonts resolve to **bundled** faces, never a CDN; *rhythm and
  type-scale* are **rebuilt in authored CSS** (there are no theme slots for them by
  design); *structure* adapts the nearest layout (copy-and-stage); *content*
  becomes pages.
- Deployment points at both the MCP path
  (`create_theme` / `write_file` / `activate_theme` / `activate_layout`) and the
  WebDAV + control-API staging sequence, without duplicating the staging mechanics.

A **`build-from-figma`** recipe is registered in `describe_capabilities`, so the
method is discoverable from the connector itself.

## Extensions and form handlers

Extensions are discovered by probing scripts that answer `--describe` (a JSON
descriptor of config schema, actions, and provided capabilities), enabled via the
`extensions:` config block, configured through generated forms (password fields never
returned on read), and invoked via action buttons.

**Handlers** (`handlers.conf`, SM842) are named functions a form or the schedule
calls - `smtp` (envelope here, connection in `smtp.conf`, delivered by
`extensions/form-smtp.pl`), `file`, `table` (a row in a declared data table, with an
optional submissions copy) or `connector` (the only *handler* that sends over
HTTP; the engine's other outbound reads - `url:` bindings, remote `.url` pages,
oEmbed - go through `Lazysite::Fetch`'s guarded GET) - and a
form is wired to one or more by its `<form>.conf`, which names handlers and
nothing else. **The destination decides who may configure one**: a table handler
needs `manage_data`, a connector handler `manage_connectors`, email and file
handlers `manage_forms`; binding a form to one that exists needs `manage_forms`
alone. Every surface - the Handlers page, the control API, MCP and
`lazysite-handlers.pl` - creates, edits and deletes them through one module, and
each delivery is one audit line. The **schedule** (`schedule.conf`) calls any
handler on an interval with fixed fields, as the daemon's job account.

## The Odoo extension (SM747)

`extensions/odoo.pl`, a contract extension (installed disabled), runs **named
operations** against one Odoo instance. The operations come from OOM operation
packs (`libodoo-oom-perl`, 0.03 or newer, module `Odoo::Ops`); lazysite names
an operation, binds its parameters, hands back its report and presents a plan
when it writes. Lazysite holds no Odoo model name, field name or RPC shape -
`t/lint/240` fails on one in functional code.

- **The connection** is the extension's config (`lazysite/odoo.conf`: URL,
  database, connection-user login, timeout, answer size cap, writes switch,
  extra pack namespaces). `https://` to any host, plain `http://` only to
  loopback. The **connection user** is an Odoo account whose rights are set
  in Odoo; its API key is stored alone in a `0600` file and never returned.
- **A binding** is a handler of type `odoo` (SM842), configured with
  `manage_connectors`: the operation, which request fields map to which
  plain-value parameters, fixed parameters, the visitor parameter, the modes
  (`authenticated`, `public`, `scheduled`), the callers, `apply`
  (`confirm` or `immediate`), two rate caps and an optional `domain:`.
- **The doors**: the page endpoint `lazysite-odoo.pl` (a page's JavaScript;
  verifies its own caller), the `odoo:ID` page binding (reads only, never a
  visitor's binding, values escaped), a form and the schedule (as connector
  handlers are run), and `odoo-bindings`/`odoo-run`/`odoo-confirm` with their
  MCP twins for signed-in callers, who are never visitors.
- **One function sends** (`Lazysite::Odoo::call`). It asks, in order: the mode
  and callers (`Lazysite::Egress`, as for a connector), the binding's domain
  (a domain's binding runs only on its host, or for a caller that reaches the
  domain; the schedule runs it), the extension switch, OOM, the connection,
  the key, the operation, the binding against the operation's declaration,
  the parameters, the caps. With `odoo_daemon` on the declaration is the one
  stored beside the binding (`lazysite/odoo/decl/<binding>.json`), stamped with
  the OOM version, `odoo_packs` and `odoo_pack_dirs`. A binding that fails
  against a stored declaration (a pack's code changed at the same stamp: an
  operation gained a parameter) is checked once against the operation as it is
  now, the declaration is stored again and the call record says `rechecked`
  (SM1658); the binding is refused only if it fails against that. A hold is
  written before the read in `decl/<binding>.recheck.json` and the binding is not
  read again for 60 seconds, whether the read showed it wrong or could not be
  made, so a wrong binding costs one read a minute; a store the process cannot
  write means no read is made. A parameter a pack dropped is refused
  by the operation itself (`invalid`, naming the parameter) before anything runs.
- **The anonymous write path** (ruled Q1): a `public` binding with
  `apply: immediate` applies a write in a visitor's request. The visitor is a
  server-minted, signed 256-bit key in an `HttpOnly; SameSite=Strict` cookie,
  reaching the operation only through the binding's `visitor_param`; every
  POST carries a token bound to that key; caps per visitor and per binding per
  hour refuse when their count cannot be read.
- **Plans** live in a private store under 128-bit ids; only the account or
  visitor that made one applies it, within an hour.
- **An MCP grant may run as its own Odoo account** (ruled Q2), its key stored
  as the connection user's; otherwise it runs as the connection user.
- **The call record** (`lazysite/odoo/calls.jsonl`) is one line per call with
  fixed fields - never a value, a report or a key - and one `odoo-call` audit
  line. Its `phase` names the request: `plan`, `apply`, `confirm`, `resume`, `run`, and
  `run-apply` for a write sent to oomd as the one request (SM1593; the three-request
  path records `apply`). Odoo's fault text is logged and never returned.
- **A binding may run as the service login** (`credential: service`, the
  connection's `odoo_service_login` and its key file) for the operations that are
  the site's own and no person's: `shop.abandoned` (scheduled only),
  `shop.guest_match` and `pay.link`, each applied at once. With no service login
  the call is refused, naming the two settings.
- **A binding may carry a request secret** (`secrets:`), such as a new password from
  a mailed link, to an operation applied at once that declares it. The value goes in
  memory to the operation and to nothing else: never the plan, the journal, a log,
  the answer, the call record or a stored submission. A secret the operation
  returns (a guest's order token) goes back only to the request that made it. Each
  such call counts on the sign-in limiter and is refused under `odoo_daemon:
  required`, as it runs in the process.
- **Where a call's time went is in the access log.** The endpoint enters finer
  `Lazysite::Timing` phases (`plan`, `plan-store`, `prune`, `approve`, `apply`, `run-apply`
  for an immediate write oomd takes as one request (boom 0.65), `oom-load` for the full
  OOM check and load, `registry` for a registry build (each only where that code runs, so a
  stored declaration shows neither), and
  the basket's `basket` and `copy`), declared through core's generic
  `register_phases`, so core names no feature's phases. Every endpoint answer also
  writes **one line to `lazysite/logs/access-YYYYMMDD.jsonl`** through
  `Lazysite::AccessLog`: time, path (query cut off), status, channel `odoo` (which
  the stats extension does not count as a visit), host, milliseconds and phases, and
  no cookie, token, session, address, user agent, account or body. `first_party: off`
  and `retention_days` in `stats.conf` govern it as they do the processor's line.
- **The plan prune is off the request path**: at most hourly, bounded to 500 entries
  a pass, in a detached process after the answer is out, so no customer's write
  waits on clearing old plans.
- **A provider session's identity is cheap in a cold process.** The extension hook
  index is decoded by `Cpanel::JSON::XS` when it is installed (4.0 or newer) and by
  `JSON::PP` otherwise; the pure-Perl decoder spent about 45 ms of every cold
  process that did not already hold the index (a warm pooled worker holds it). No session, signature, expiry or revocation check
  moved.
- **The OOM data cache is set per site.** `odoo.conf` may carry `odoo_data_cache`,
  `odoo_data_cache_max_mb` and the field-definition lifetimes
  (`odoo_cache_ttl_fields_unstamped`, `odoo_cache_ttl_stamp_denied`,
  `odoo_cache_stamp_conf`, the last a name only), given to oomd and the in-process
  path alike; an unset key is written nowhere, so OOM's own default applies.

A reading operation that returns `rows` beside `fields` has its descriptors
drawn by the data extension's own descriptor rules, or refused by name; lazysite
reads only the portable type and never guesses one.

A binding with `credential: session` runs as the person signed in to Odoo through the
page, on their own session, and as nobody else: with no sign-in, or once Odoo has ended
the session, it is refused and never run as the connection user. The password goes to
Odoo through OOM and is kept nowhere; the session id is in one signed, 12-hour,
HttpOnly, SameSite=Strict cookie scoped to the endpoint.

Not built: a site user's API-key sign-in (an API key cannot start an Odoo session), and the
per-user path's own page and security entries. Page: `/docs/odoo`.

## The AI forms extension (SM1578)

`extensions/aiforms.pl`, a contract extension (installed disabled), lets a site
declare a form that a person's AI fills in over MCP and hears back on. It is the
replacement for the core `submit_feedback` tool, which went in the same release
together with the `feedback` capability.

- **The form** is a definition in `lazysite/aiforms/forms/<name>.json`: a title, the
  instructions for the AI, the groups it is offered to, the **person's fields** (text,
  free text, choice, yes or no, whole number, version) and an **agent part**, the
  questions the AI answers for itself (what in the documentation misled it). The manager
  page (`/manager/aiforms-forms`) lists the forms, copies the lazysite bug-report
  template, saves a definition (its revision goes up by one) and removes one.
- **Who may use it.** An approved person's account holds `mcp` and `aiforms_submit` by
  membership of a group an operator makes on the Users page by hand: there is no
  self-service door. Staff hold `aiforms_manage`. The person's tools are
  `aiforms_list_forms`, `aiforms_get_form`, `aiforms_submit`, `aiforms_my_records`,
  `aiforms_read_record` and `aiforms_answer`; the staff's are `aiforms_form_list`,
  `aiforms_form_read`, `aiforms_form_save`, `aiforms_form_delete`,
  `aiforms_template_list`, `aiforms_template_copy`, `aiforms_list_records`,
  `aiforms_read_record_staff`, `aiforms_reply`, `aiforms_set_status`,
  `aiforms_agent_notes` and `aiforms_record_delete`.
- **A submit** is checked whole against the form, every problem named at once, and
  stored under the account the door verified. A field carrying a key, token or connect
  code is refused, naming the field and never echoing it. One record is one file under
  `lazysite/aiforms/records/`, two submits in a second make two records, and a crash
  leaves no half record.
- **Hearing back.** Staff reply and move the status (`received`, `asking`, `accepted`,
  `filed` with a reference, `closed`). The sender's list shows the status and the replies
  not yet read; reading marks them read. A reply with status `asking` is a question the
  sender answers once. The sender is told by an `event` notice that names the form and
  the record and carries none of the text; a person who has opted in to mail notices
  is mailed.
- **The limits** are defaults, each a setting in `lazysite/aiforms.conf`:
  `aiforms_submits_per_hour` 10, `aiforms_submits_per_day` 30,
  `aiforms_answers_per_hour` 20, `aiforms_open_records` 50, `aiforms_field_max` 8000,
  `aiforms_record_max` 32000, `aiforms_message_max` 4000, `aiforms_thread_max` 100.
- **Records are data.** What a person's AI sent is returned as a value, never put into a
  template, and staff results carry `untrusted`; the manager page writes it with
  `textContent`.

## The robots extension (SM1645)

`extensions/robots.pl`, a contract extension (installed disabled), lets a site set its
position on AI readers and writes `robots.txt` from it. Its code is
`extensions/robots/lib/Lazysite/Robots.pm`, its list of crawler names
`Lazysite/Robots/Crawlers.pm` beside it. Core is not changed. Page: `/docs/robots`.

- **Three settings**, kept in `lazysite/robots/robots.conf` and drawn as checkboxes by the
  extension settings page: `allow_training` (default off), `allow_search` (default on,
  the AI search indexers) and `allow_agents` (default on). One position for the whole site. Each setting carries the same note: it governs
  `robots.txt` only, `robots.txt` is a request, and several vendors say their agent
  fetcher may not follow it.
- **One marked block** from a `# BEGIN lazysite robots` line to a `# END lazysite robots`
  line, in the `robots.txt` of each content root (the roots of
  `Lazysite::Manager::Files::registry_roots`). A blocked class is one group, a
  `User-agent:` line for each name of the class and `Disallow: /`; an allowed class is a
  comment. Above the first group the block carries one `Content-Signal` line from the same
  settings (SM1645 point 5), beginning `search=yes` (always; ruled 28 December 2026): `ai-train` follows `allow_training`; `ai-input` is `yes` when
  `allow_search` and `allow_agents` are both on, `no` when both are off, and left out when
  they differ; no setting governs `search`. It states a preference and blocks nothing. Every byte outside the block is kept, a file with no final newline or with CRLF
  line ends included. A file with no block, two blocks, or a BEGIN with no END is treated
  as hand-written and left alone; `status` says which and why.
- **The file is replaced by rename** from a temporary name in the same directory. A
  `robots.txt` that is a symbolic link or a directory, and a content root outside the
  docroot, are refused for that root and the others are still written.
- **Actions.** `write` (also the enable and save hooks), `status` (a read, answers while
  the extension is off), `adopt` for hand-written files, and `remove` (the disable hook:
  the block goes, and a file left with nothing but whitespace is deleted; a file whose last
  line had no line end keeps the one added). The write action asks `lazysite.conf` whether
  the extension is on, since a hook is not gated; `remove` is refused while it is on.
- **Adopting.** `adopt` with no choice changes nothing and answers `needs_choice` with a
  sentence and one list item for each undecided hand-written root (the root, why it counts
  as hand-written, what Add, Replace and Leave would do), which is all the settings page
  shows of an answer; the full lines each would be given are in the answer of `status`
  through the control API (`would_add`). The choices are `add`,
  `replace`, `leave` and `ask`, and the one pressed applies to every undecided hand-written
  root at once. `replace` first copies the old file to `lazysite/robots/replaced/` and is
  refused for that root if it cannot (a link or a non-folder at that path included). `add`
  and `replace` skip a root that was left; `ask` forgets every leave. A leave applies in a
  run when its root is one of the site's roots and its file exists and is hand-written;
  one that does not apply is ignored and stays in the list. `status` and `write` never
  rewrite `left.list`; only `adopt` removes entries, and only for a reason seen in that run
  (root gone, folder read and the file not there, or the file holds one well-formed block).
  `write`, `adopt` and `remove` hold one lock (`lazysite/robots/lock`, never followed through
  a link) for their whole run, waiting 5 seconds, `remove` 30 (its refusal says the block was
  left and to enable and disable again); `status` takes no lock and writes nothing. An
  operator's own group naming a listed crawler is combined with the written one by a crawler
  following RFC 9309.
- **Guidance for agents.** A comment naming `/.well-known/ai-partner` (the engine answers
  it on every site), one naming `/llms.txt` when `llms_txt` is not off and the site has a
  summary, and a `Sitemap:` line when the site has a sitemap and its `site_url` is written
  out in full. An address filled from the request is never written.
- **The list** ships with each release, is never fetched, and holds for each name the
  vendor, the class, the vendor's page and the date it was read. A name that holds a line
  break, a `#`, a `:` or a space fails the list test. Training: `GPTBot`, `ClaudeBot`,
  `MistralAI-Training`, `Google-Extended`, `Applebot-Extended`, `meta-externalagent`,
  `Amazonbot`. Agents: `ChatGPT-User`, `Claude-User`, `Google-Agent`, `Perplexity-User`,
  `meta-externalfetcher`, `Amzn-User`, `MistralAI-User`.

## The payments extension (SM1158)

`extensions/payments.pl`, a contract extension in lazysite-common (installed
disabled), takes a card payment through the provider's **hosted page** (Stripe
first, one module per provider behind one interface). The visitor is sent to the
provider and back; no card number, expiry or security code reaches the site, and
**staff never take card details**: a customer who phones is sent a link and pays
on the site. The provider's **signed notice** says what was paid. The extension
covers the whole route: the configuration, the secrets, the provider client, the
record and the page endpoint (SM1158 S0 to S4); a start for an Odoo quotation, whose
amount, currency and version Odoo answers (S5); the hand-off that records the
payment in Odoo (S6); and the operator's page (S7). Odoo stays the record of the
order, the price and the payment, and **lazysite never computes a price, a tax or a
stock figure**: it asks Odoo and shows the answer. The extension's guide is
`/docs/card-payments`.

- **The settings** are `lazysite/payments.conf`: `payments_provider` (`stripe`),
  `payments_mode` (`test` or `live`; live needs a site served over https, which a
  TLS front end tells the engine by setting `HTTPS`), `payments_return_page` (a
  path on this site, default `/payment`), `payments_signature_tolerance` (60 to 600
  seconds, default 300), `payments_rate_per_visitor_hour` and `payments_rate_per_hour`
  (the start caps, defaults 10 and 200), `payments_keep_days` (how long attempt
  records are kept, 7 to 3650, default 400) and `payments_provider_timeout` (1 to
  60 seconds, default 20: a slow provider is given up at that time and the start
  answers `unavailable`). **What a start pays for** is one of two things, never
  both. With `payments_order_binding` (an Odoo binding for `pay.payable`) it is an
  Odoo order: the request names the order and its access token, and Odoo answers
  the amount, the currency and the quotation's version; a quotation changed after
  the start is refused at the hand-off, so no one is charged an old total. With the
  **fixed order** `payments_order_reference`, `payments_order_amount` (whole minor
  units, 1999 is 19.99) and `payments_order_currency` (set all three or none), for
  trying the route before an Odoo order exists, it is that one order. Either way a
  request never names an amount. The Odoo side is named by `payments_handoff_binding`
  (`pay.settle`), `payments_choices_binding` and the three postings
  (`payments_provider_id`, `payments_journal_id`, `payments_payment_method_line_id`),
  which have no default: a site that has not chosen where the books post starts no
  payment, and the refusal names the missing key. A value that is not one of a key's
  values is a fault the engine names, and it refuses until it is fixed.
- **The four secrets** (API key and webhook signing secret, for test and for live)
  are set and cleared with `payments-secret-set` and `payments-secret-clear` and
  read as set or not with `payments-status` (control API, capability
  `manage_payments`, operator-only), each in its own file in the secrets store and
  never shown. A key belongs to its slot by its prefix and is checked when it is
  set and again when it is used; `payments-status` also says when a signed notice
  last arrived in each mode.
- **The endpoint** `/cgi-bin/lazysite-pay.pl`: `GET ?csrf=1` gives the visitor
  token; `POST ?start=1` (a JSON body or a form post, with the token) starts a
  payment for the fixed order and answers `{ok, url}` or a `303` to the provider's
  hosted page, reusing the payer's open attempt for the same order and amount;
  `GET ?status=<attempt>` answers the code the return page shows (`paid`,
  `processing`, `cancelled`, `expired`, `failed`, `refused` or `unknown`; the
  cancel link adds `cancelled=1`); `POST ?webhook=stripe` is the provider's signed
  notice, public and checked by its signature alone, applied once however often it
  is sent.
- **The record** is one file per attempt under `lazysite/payments/attempts/`, one
  marker per provider event, `calls.jsonl` and one `payment` line per state change
  in the audit trail; a paid attempt whose amount is not the one asked for, or that
  is the second paid for an order, is flagged. Records are pruned by age, and an
  attempt whose hand-off to Odoo is not done is kept.
  A call whose signature is missing or bad comes from anyone, so the line it writes holds at most 64
  bytes of printable ASCII per field.
  A payer starts one payment at a time: a second start waits (up to 10 seconds) for the
  first and reuses its open attempt, or is refused as busy, never run alongside it.
- **The hand-off to Odoo** records a paid attempt in Odoo with `pay.settle`, as the
  Odoo connection's **service credential** and for no person, giving Odoo the order,
  the quotation's version, the provider's payment id and the postings; Odoo records
  a transaction under its own Stripe provider, so Odoo's own refund works. It starts
  **at once when the signed webhook records a payment as paid**, in a process
  detached from the request (so the provider's `200` never waits on Odoo), and the
  daemon's `payments-handoff` job, every five minutes, is the catch-up for any that
  failed or were missed. Both take one lock per attempt, so Odoo is never asked for
  one attempt twice at once. A retry is safe: Odoo answers a payment it already
  holds and changes nothing. A refusal that no retry cures (a changed quotation, an
  amount that is not the order's, an order that cannot take a payment) flags the
  attempt for a person with the reason; a setting that is wrong for every payment is
  flagged as a configuration fault, retried hourly for seven days, and named in the
  log. The order's access token is kept with the attempt, dropped once Odoo has the
  payment, and is in no log, command line or page. Odoo's own Stripe webhook is
  removed from the Stripe account, so the site's signed webhook is the one place
  events arrive and one party records a payment.
- **A guest's stock is checked again when the payment is recorded** (boom 0.62).
  `payments_confirm_binding` names a binding for `shop.confirm`; after `pay.settle`
  the hand-off calls it once with `paid`. An order Odoo cannot fill is **still
  confirmed and flagged for staff** (a To Do activity, to `payments_oversold_assign_to`
  when set, with Odoo's confirmation mail only when `payments_confirm_notify` is on):
  **the oversold order is never refunded or cancelled automatically**, because that
  is a decision for a person. The result (`done`, `oversold`, `not-draft`) is on the
  attempt and the operator's page. A lost answer asks again without calling
  `pay.settle` again. A signed-in customer's basket is not checked again yet; that
  waits for boom.
- **A pay link** is how a customer who phones pays. Odoo's portal link for a
  quotation carries its order and access token; `/pay?order=...&access_token=...`
  (the payments extension's own page, served at `payments_pay_page` while payments
  is on) opens a button that posts them to the start route, on a page that carries
  no amount; the operator's page can copy it into the site's own content to reword it. Staff can instead make the link on the operator's
  page (`payments-link`, `manage_payments`, through `payments_link_binding` running
  Odoo's `pay.link`); it is shown once and is in no log, call record or audit line.
  A wrong token and a missing order are answered in the same words, so the link
  cannot probe which orders exist.
- **The operator sees it**: the extension's own manager page
  (`/manager/payments-attempts`, `manage_payments`) shows the attempts by state, the
  hand-offs that failed or are held and why, the flags, the last notice per mode, a
  filtered list and the call record, through two read-only control-API actions,
  `payments-list` and `payments-calls` (no order token, actor or event, and no MCP
  twin). A payment taken more than a day ago that Odoo has not been told of is one
  bell notice, and `lazysite check` adds a line only for a fault: no signing secret
  for the mode, live mode on an `http://` site, no notice for seven days while
  payments start, a payment a day late.
- **A refund is started in Odoo**, never by the site. When the provider says the
  money went back, the site records its `charge.refunded` notice against the
  attempt; the extension never starts a refund.
- **Timing**: the start runs under `Lazysite::Timing` and reports the provider's call
  as its own phase, `provider;desc="stripe"`, apart from `call` (Odoo's), so a site
  with `server_timing: on` reads the two budgets separately.

## The shop: a basket before and after a contact (SM1480, SM1514)

A site can sell the products of a private Odoo 18: the visitor fills a basket,
pays on the site by card (above), and the quotation becomes a sale order. Odoo is
never reachable from the internet; lazysite is its only door, for the visitor and
for the card provider. **Odoo stays the record** of products, prices, tax, delivery,
stock, customers and orders. The shop is the Odoo extension's `?basket=1` route and
the payments extension, off until a sysop enables them; the abandoned-basket job,
the stock check at payment and the guest match need boom 0.62.

- **Before a contact the basket is lazysite's.** A visitor's lines (variant and
  quantity, at most 50 lines and 16 KB, quantities held as text and added in
  millionths, never a float) are one record per visitor key under `lazysite/odoo/basket/`,
  mode 0600 in a 0700 directory, held for **at most 7 days from the first line**: the
  clock is absolute, touching the basket never moves it, and a site may lower the 7
  but never raise it. An hourly prune, off the request path in a detached process,
  clears what nobody read again.
- **A contact makes the quotation.** The checkout contact form (name, email, address)
  makes the lines an Odoo quotation. The record is written as `creating` with an
  idempotency key **before** Odoo is asked, so a lost answer is never silent and the
  next contact recovers; the access token Odoo gives for a guest's quotation is kept
  once (0600), never in an answer, a log or the browser. From then on the basket
  *is* the quotation and lazysite holds only its order, the token and a cached copy.
  A signed-in person's lines move to their own Odoo account once, on their first call
  after signing in; a guest who signs in keeps the guest quotation and is told.
- **The cached copy answers a view and Odoo wins.** The copy is dropped by a change
  this visitor makes, a cancelled or foreign order, sign-out, a payment event for the
  order and its age (`basket_cache_ceiling`, 900 seconds, because nothing tells
  lazysite of an edit made in Odoo); an unreachable Odoo serves the last copy marked
  stale. The payment start for a quotation on record takes its order and token from
  the record (the browser never carries them) and **reads the lines live**: a line
  that cannot be had now is refused `not-payable` with the lines that fell short, and
  the provider is not called. A quotation changed since the page was drawn is
  refused `changed`.
- **One JSON call.** `GET /cgi-bin/lazysite-odoo.pl?basket=1` mints the visitor key
  and answers the basket and the visitor token; `POST` takes `{op}` of `add`, `set`
  (absolute; 0 removes), `remove`, `contact` or `match`, behind the endpoint's token
  check and rate caps. Every answer is one object (state, lines, units, totals, notices,
  `can_pay`, a `rev`) that names no token, visitor key or record. A change that names
  an old `rev` is refused `basket-changed` (409) with the basket as it now is, so two
  tabs never overwrite each other. A page is told whether a line can be had
  (`orderable` and a notice), **never a stock count**. Refusals are by kind (`stock`,
  `quantity`, `expired`, `full`, `busy`, `unavailable`, `rate`, `signin-required`) and
  Odoo's own words are not passed on. Settings (`basket_binding_<role>`,
  `basket_hold_days`, `basket_cache_ceiling`, the caps) are in `odoo.conf`, and
  `lazysite check` names a hold over 7 days, an unknown binding and a binding whose
  caps are too low for a basket.
- **The page draws it, and the page works without script.** The browser helper's
  `LazysiteOdoo.basket` (`read`, `add`, `set`, `remove`, `contact`, `match`) draws each
  answer, as text, into every `[data-ls-odoo-basket]` region; that attribute is what
  makes the engine add the helper to a page. Without script a link goes to a confirm
  page that mints the key and changes nothing (no GET changes a basket); its form
  posts to the same function and is answered `303 See Other` to the plain basket
  page or to a same-site `next`. The plain pages are standalone, send no script and a
  content security policy that allows none.
- **Abandoned baskets are cancelled, never deleted.** `shop.abandoned` (boom 0.62) is
  run daily by the site's own schedule through an Odoo binding with `credential:
  service`, cancelling a quotation with no payment and no change for 30 days; Odoo leaves an order that holds a payment alone. Each run logs its counts
  and no customer's name, `lazysite check` warns when guest quotations are made and
  nothing cancels the abandoned ones, and the payments job names a paid attempt Odoo
  has not been told of before the 30 days could cancel its order.
- **A guest is matched to a customer after their email is proved.** After payment
  only, on the return page, the visitor may ask for a code of six digits mailed (by
  the site's own mail path) to the address they gave: good for fifteen minutes and
  three tries, one mail per address in ten minutes. A right code runs `shop.guest_match`
  as the service credential and the visitor is told one plain sentence for `matched`,
  `none` or `ambiguous`, **never who holds an address**; an ambiguous match is a
  warning for staff with no address. The guest's email is kept in the basket record
  (0600) from the contact until the code is checked or the record ends. The return
  page is the site's own page: it carries the basket region with a match region
  inside, and the helper draws the step the read carries; the plain basket page
  draws the same steps as forms.

What the shop does not do: it **never computes a price, tax, delivery charge or
stock figure** and trusts no amount from the browser; **a page never sees a stock
count**; **staff never take card details**; **the oversold order is never refunded
automatically**; and it holds a quotation's lines no longer than the quotation
exists. The guide is `/docs/odoo`, "The basket".

## Notifications

Operator notifications (SM136) ride a shared write path (`Lazysite::Notify`):
every notice is appended to the manager bell store and - when the **notify-xmpp**
extension is enabled - also delivered over **XMPP**, with one client config per site
like SMTP (sender JID + password + a recipient JID, an individual or a group-chat
room; best-effort and time-boxed, so delivery can never block or fail the
triggering action). The endpoint comes from the account domain's **SRV record**
when neither `host` nor `port` is set, and the extension declares a **test action**
(SM927) that signs in, sends one message announcing itself as a test, and reports
each stage it reached together with the body as sent - so eight fields including a
password can be checked at configuration time rather than at the first real event.
The manager-header **bell** is gated by the `notifications`
capability (seeded on the `user-managers` group): the notices actions refuse
without it and the bell hides itself; it renders greyscale when nothing is unread
and coloured with an unread badge otherwise. Notices cover the
human-awaiting-a-response events: form submissions, a password-reset request when
no SMTP is configured (previously a silent dead-end), and agent feedback
submissions.

**A submission notice links to the submission (SM938).** The file handler
reports the row it stored, and the notice's link opens that one submission at
`/manager/submission` (read with `form-submission` / `read_form_submission`,
under `read_submissions`). A form without a file handler links to the Handlers
page.

**Read state is per notice (SM938).** Opening the panel marks nothing. Following
a notice's link marks that notice read, **Dismiss** takes one out of the panel -
a second marker, so the store keeps every line - and **Dismiss all** (SM1274, once
"Mark all read") marks every notice read and takes it out of the panel; they stay in
the store, and a notice that arrives later is unread. Each notice carries a stable
`id`; `notices-seen` takes `id` (mark one) or `id` plus `dismiss`, and with neither
marks all read and dismisses them. State is per principal.

**Where a form is announced (SM938).** The Handlers page shows, for each form,
the endpoints its submission notice reaches and, for each one it will not reach,
the first thing that says no: the form's `notify: off`, `emit.submission: off`,
a route without xmpp, or the XMPP extension off or its account incomplete. The
form's own `notify:` (off / on / full) can be set there, and over
`form-notify-save` / `set_form_notify`; it is written into the form's conf, so the
text stays the source of truth, and the reply carries the report read back after
the write. The site route and the XMPP account are changed where they always were.

**The channel (SM231).** A notice declares a **type**, and the type decides how
it is rendered and where it goes. `lazysite/notify.conf` carries two keys per
type, and a site-wide ceiling on notice email:

```
route.submission:    bell,xmpp     # which endpoints this type reaches
emit.submission:     off           # silence a type without touching its caller
mail.per_hour:       60            # ceiling on notice emails from this site
```

The **bell is always written and is always the record** - a route that omits it
still gets it, because a notice nothing wrote down is not a notice. Types with no
entry follow their own default, so a site that never writes this file behaves
exactly as it did before.

A **link is now delivered.** A notice has always carried a `url` and it was
stored and dropped, so an operator was told that something happened and never
where to go. The body of each notice comes from a template, per type and per
endpoint, and the built-in one renders the site name, the message and an absolute
link. Override any of them by dropping a file at
`lazysite/notify-templates/<type>.<endpoint>.tt` - full Template Toolkit, with
`message`, `type`, `target`, `url`, `site` and `base` in scope. A template that
fails to render falls back to the plain message: a bad template must not silence
an alert.

**A notice can name a person, and reach them by mail (SM485).** A notice may
carry a `to` naming an **account** - never an address - and the third endpoint is
`email`. Both switches are real and neither implies the other: the site says
which *types* may leave by mail (`route.submission: bell,email`), and the person
says whether *they* want mail (`notify_email` on their own account, which they
may set for themselves). No type is routed to email by default, so an upgrade
cannot start a site writing to anybody.

The address is the one the account already holds, read at delivery from its own
record. A notice cannot carry an address, so nothing a caller passes can point
the site at a stranger - which is why this needs only the per-site hourly bound
and not the per-recipient cap the form handler's acknowledgements carry: there is
no address here the site did not already have.

**A broadcast reaches nobody by mail.** A notice with no `to` is a bell item, and
it stays one. Mailing "everyone" would mean assembling a list of every account's
address, which is a different feature from a notification one.

The transport is the **Form SMTP extension** - there is one mail configuration on
a lazysite site and it belongs there. When it cannot send, the reason says which
of three things is wrong: not installed, switched off, or configured with no
settings yet. A notice that did not become an email is an ordinary outcome, not a
failure: the bell already has the record, and losing a notice because a mail
server was unreachable would be the wrong trade.

**Emission is per caller, and has three settings.** A form that should announce
itself does; the rest stay quiet. `notify:` in a form's own `.conf` takes:

| Value | The notice says |
| --- | --- |
| `on` (the default, and absent) | that a submission arrived, and nothing about it |
| `full` | **the submitted fields as well** - opt-in, SM928 |
| `off` | nothing; that form is silent |

`emit.submission: off` in `notify.conf` silences the type site-wide.

**`full` IS OPT-IN AND THAT IS DELIBERATE.** It puts customer-written content into
whatever destination the site configured - and an XMPP room has other members and
has history. Making it the default would mean every site that upgrades starts
broadcasting enquiry text into a room whose setting was made when the notice was
one line long, without anybody choosing that. A field is truncated with a `[...]`
marker if it is long, an empty optional field is omitted rather than printed with
nothing after it, and an uploaded file contributes its NAME and never its bytes. This exists because volume is real - a three-day programme of 46
form steps across 15 participants is 690 notices where five were wanted. The
alternative (accumulate and send a digest) needs pending state and a timer;
since 0.13.x the daemon, its timer and the schedule exist, so a digest is
possible and is simply not built - per-caller emission is the answer that
needed no new state.

The registered types are `submission`, `feedback`, `reset-request`,
`credential-expiring`, `backup-outcome`, `audit-finding` and `service-degraded`.
The last four are a declared vocabulary with no emitter yet - the platform learns
those things and has nowhere to say them. An **unregistered** type is still
delivered, on the generic template, with a warning in the log: refusing it would
lose an event because a caller arrived before a registry entry.

## Visitor analytics

**First-party analytics** (SM140): lazysite records its own traffic, so visitor
statistics work out of the box - no web-server log access, no ACLs, no vhost
changes, and no nginx-in-front-of-Apache undercount. The processor appends one
compact JSON line per request (and the Odoo endpoint one per call, on its own
channel that no visit count includes, with its timing phases and no visitor
fields) to `lazysite/logs/access-YYYYMMDD.jsonl`,
**anonymised at write**: a daily-salted visitor key, never the IP;
attacker-controlled fields sanitised against log injection; O_APPEND-atomic
appends; daily files pruned by retention (default 90 days); `first_party: off`
in `stats.conf` disables. The manager **Stats** page reads this log as the
primary source, and the AI analytics export (`analyse_visitors`, gated by the
`analytics` capability) ingests the same log - the tool never sees raw log
lines. The server-log parser remains the second tier - fallback and operator
diagnostics/enrichment - with a `source` field saying which tier answered, and
an existing-but-unreadable server log reported as exactly that rather than
"not found".

**Durable per-day store + trends** (SM213, 0.9.16+): the aggregates are stored
long-term as one small JSON file per day under `lazysite/stats/` (outside the
clearable cache), with monthly rollups and an index - so the data is durable,
per-day addressable and downloadable, with **no cap to hit and nothing for an
operator to configure**. The export distinguishes its two horizons explicitly so
the complete aggregates are never mistaken for the bounded recent event sample:
`data_from` states how far the aggregates reach, and `sample: {from, to, count}`
states what the raw event sample covers. `analyse_visitors` gains selectors -
`index` (the days + months index), `day=YYYY-MM-DD`, `month=YYYY-MM` - and the
Stats page shows a **month-on-month** trend. The raw event ring is now just a
recent-activity sample, not a limit on analysis. Classification is **visitor-level**:
a token that probes a non-existent path is marked a `scanner` and its whole session
(including a spoofed referrer) is pulled out of the people/referrer figures, not just
the probe; 404s split into plausible missing pages (kept by path) vs a junk
scanner-chorus count.

**A visitor report whose numbers agree with each other** (SM941, 0.15.2): the
report no longer publishes two different totals for the same thing, and no field
in it claims to have counted people.

The class that used to be called `human` is **`unattributed`**. It was never a
measurement: `classify()` reached it as a fall-through whenever no automation
rule matched, and never consulted the browser test it had already computed - so a
request with **no user-agent at all** was counted as a person, 4,227 of them on
one measured day. We cannot know a request came from a person; we can know when
it did not. So the class is named for what the engine actually did, and the
report's `notes` say in plain terms that the group is an **upper bound** on
people rather than a count of them. Requests with no user-agent are their own
class, `no_agent`, counted outside it. Socket and live-reload endpoints this
engine never serves are `noise`, and the self-declaration tokens an automated
client puts in its own user-agent are matched rather than a vendor list - our own
page fetcher among them.

**404s are no longer visits.** On the measured site 8,023 of 15,979 reported
"human visits" were requests for pages that do not exist, so half the headline
was misses. They have their own counter, `error_hits`, and the three counters
**sum to their class**:

    pageviews + asset_hits + error_hits == traffic_classes.unattributed.visits

checkable from the output, which is what was missing: the two published figures
differed by exactly `asset_hits` and no projection published that field, so there
was nothing to reconcile them with. `unique_visitors` reads the same class
`pageviews` does - it summed every class while sitting beside a one-class figure,
which is how a report came to publish 4,359 unique visitors across 4,241 visits.
Every published counter now **names its population**, including the ones that
count everybody, and `window_scoped` says which fields the window governs (the
month series deliberately does not, and said so nowhere).

**Counts drop sharply on upgrade, and the report says why.** This is counting
basis **4** and `schema_version` 3; `counting_basis_in_window` lists every basis
the window contains, so a window straddling the upgrade declares that its totals
add together days counted differently. A smaller honest number is the point of
the change rather than a cost of it, and the manager Stats page shows the
subtraction - 'Not found' beside 'Images and files' - rather than letting a
halved headline read as lost traffic.

**Visitor trails** (SM393): the aggregates above answer *how many* took each step
but cannot answer *in what order* - and order is the one fact that cannot be
recomputed later, because once the bounded event ring rolls it is gone for good.
So the ordered sequence is now recorded per visit, per day, in its own files under
`lazysite/stats/trails/YYYY-MM-DD.json`: entry page, exit page, distinct-page
depth, the per-step gap (the dwell on the page being left), and the visitor class
as it was at the time. **This reverses an earlier deliberate design choice** and is
documented as a reversal, not an addition - the sequence aggregates were built
precisely so a flow could be reconstructed without retaining anybody's path.
The limits ship with the recording rather than after it: 40 steps per visitor, 2000
visitors per day, a stated retention (`trails_retention_days`, default 30) enforced
on **every** export including the ones with nothing new to write, and `trails: off`
to disable. Crawlers never open a visit and so leave no trail at all.

They are readable through the same gate as everything else (SM394):
`analyse_visitors` gains `trails=YYYY-MM-DD`, and `index` gains `trail_days` so a
caller can discover which days exist rather than guess - read from the directory
rather than the index file, because trails expire where the rollups do not and an
index entry would outlive the file it names. The reply is capped at 200 visits and
**states the size of the day as well as the size of the answer**, so a partial
sample is never mistaken for a whole one; a day with no trails says whether it was
never recorded or has expired, rather than falling through to the rollups' generic
"no stats for that day".

The manager **Stats** page shows them too (SM399): a *Visitor journeys* panel with
the routes visitors took, counted - three visits along the same path are one row
with a count of three - and the individual visits beneath, each step carrying the
gap before the next request. It shows the **order and nothing else**: entry pages,
exit pages and depth are already on that page from the aggregates over every visit,
and trails are capped and expiring, so a second differently-scoped copy of those
figures would disagree with the first on a busy site. The route counts cover the
whole day even when the visit list is capped, and the page says which is which.

**Generated registries are counted, and bounded** (SM389). Serving a sitemap or a
feed was the one served path that recorded nothing at all, so a crawler fetching
`/sitemap.xml` every few hours left no trace: the day rollup now carries
`registry_hits` and `registry_by`, on their own channel and deliberately **outside**
`pageviews` - a sitemap fetch is not a page view. Generation is also bounded: TTL
expiry used to be a stampede, with every request arriving after the expiry instant
running a full site scan concurrently, and a **non-blocking lock now picks one**
while the rest serve the file stale, which is what a TTL cache is for. Only a cold
start with nothing to serve makes the losers wait.

**Request bodies are bounded at both layers** (SM389). The front-door relay trusted
a declared `CONTENT_LENGTH` whatever it said, and slurped an **unbounded** body when
there was none - chunked transfer encoding, which the client chooses. Either sizes
a persistent FastCGI worker to the body permanently. The relay now caps at 64 MiB,
following `manager_upload_max_mb` **up** so raising the upload limit still works
(`front_max_body_mb` overrides), and refuses an oversize declared length before
allocating. The shipped Apache templates gained `LimitRequestBody` to match the
`client_max_body_size` every nginx template already carried - Apache buffers the
body before the engine sees it, so the engine's own cap cannot protect it.

**Privacy commitment.** lazysite **installs no trackers**: no analytics
JavaScript, no beacons, no analytics cookies, no fingerprinting, no third-party
requests. Analytics are derived only from data the server already receives while
serving a page, aggregated and IP-anonymised at write. The durable **day** files
hold aggregates only; the separate **trail** files above are the one per-visit
record the platform keeps, and they are pseudonymous, capped and expiring by
default rather than as an option. Visitor keys are daily-salted
so they cannot become long-term identifiers (returning-visitor signal exists only
within a salt period - the accepted cost). The scope of the assurance is precise:
lazysite ships nothing that instruments a visitor; a site owner remains free to add
their own scripts to their own pages, which lazysite cannot and does not control.

**Signed-in accounts (SM1219).** The first-party visitor log records the account name against a
visit made while signed in - the identity the engine verified, never a header a client sent,
and never for an anonymous visit - and keeps it as long as the rest of the log. It is read
with the `analytics` capability (`by_account`), a domain-confined caller seeing only its own
domains' accounts, and shown on the manager Stats page. It is personal data; see the
operator guide for what that asks of the operator.

## Backups and overlay install

The manager Backups page (and the installer) take `tar.gz` snapshots of served
content (excluding the infra dir) tagged `preinstall` vs `manual`, with strict
name validation on download. This is the safety net for the **non-destructive
overlay install**: lazysite can be laid over a live HTML/SSI site without losing
content - the processor serves existing `.html`/`.shtml` directly and only renders a
`<page>.md` when present, so migration is page-by-page, and the one dangerous delete
(a shadowing `index.html`) fires only when it was the regenerable cache of a
pre-existing `index.md`.

The Backups page is organised into typed sections: **Content** (create / list /
in-app restore / download) and **Full-system**; its intro distinguishes the roles -
backups are disaster recovery (the full-system kind includes secrets), while
day-to-day content versioning lives in the Content history extension, and theme/layout
version snapshots are managed on the Appearance page. A **full-system** backup captures the whole
site *including* the `lazysite/` infra (config, auth, forms, nav, themes/layouts) -
only the backups dir and regenerable caches are excluded. Because it carries the
auth secrets, in-app restore refuses a full backup; a system user restores it with
`lazysite backups --docroot X --cgibin C --restore-full <file> [--domain Y]` (one
command: it also lays the engine's entry points and the group and modes, and ends with
the health check), where `--domain`
rewrites the site domain on restore - the **cross-domain migration** path (build on
a temporary domain, then move content, config and accounts to the final one).

## Domains and multi-site (SM151 family)

One lazysite instance hosts **many first-class domains**, not one site with
subsites. The multi-site plane (SM151) gives each domain its own content root under
the docroot, with per-host confinement, per-host caching (listed and cleared per
host on the Cache page), and per-host SEO and language. A **bare docroot** with no
matching domain root is excluded rather than served (SM151 §7). Sub-domains are
first-class peers, so theme/layout delete-safety and the language machinery account
for every domain (SM177).

- **Domains admin** (SM154, gated `manage_domains` - split out of `manage_config`
  by SM160). Add / configure / remove additional domains from the manager Domains
  page or the CLI; each domain carries its content root, `lang`/`lang_group`, SEO,
  and access control. A `domain-preview` renders a domain server-side **before DNS
  points at it**, and a `domain-check` runs a **proxy-aware, SSRF-guarded** health
  probe (public-IP match, certificate SANs, a distinct verdict for a coverage gap
  vs an unreachable host); `domain-check` refuses any probe whose resolved address
  is not public (blocking loopback, RFC1918, the metadata endpoint, CGNAT, IPv6
  ULA/link-local), closing DNS-rebinding and IP-literal paths.
- **Group-level domain binding** (SM155): a group can be delegated a domain, with
  first-class **aliases** and the pre-DNS preview, so an agency team manages its own
  domains without operator involvement. The "alias" concept on Add-domain is a
  *Copy settings from* pre-fill.
- **Domain access-control model** (SM165): a domain-owned access model with per-user
  locks - who may see and edit a given domain - layered on the capability + ACL core.
- **Portable site packages** (SM158, and the migration completeness work
  SM183/SM185/SM193). A single per-domain **package** captures a domain's content
  and presentation (excluding `lazysite/` infra, secrets, and every other domain's
  content) into a portable artefact - the interface for an **agency demo → client
  hand-off**. It is symmetric across surfaces: a package built by MCP is applied by
  a human and vice versa. In the manager, Domains gains **Export site** per domain
  and Backups gains the **Site packages** panel (list / download / upload / apply /
  delete) with an apply **preview** and a confirmation naming the target and the
  presentation keys it rewrites. Two read actions - `site-backup-inspect` (read the
  manifest without applying) and `site-backup-delete` - are `manage_domains` +
  scope-confined to the `lazysite-site-` namespace, so a full/content backup or a
  traversal path is unreachable. **Apply keeps the target's identity by default**
  (`site_url` / `site_name`), with an `adopt_identity` opt-in to take the source's;
  it **mirrors the layout's theme assets** so an applied site is styled immediately;
  and language (`lang`/`lang_group`) travels in the package. A token-client
  `site-backup-download` (`manage_domains`, namespace + scope confined) completes the
  create / download / upload / apply loop over MCP.

## Content history (git, SM085)

Opt-in per-file version history for the site content. ONE switch enables it:
ticking the **Content history extension** on Extension Manager runs its `on_enable`
hook (conf key `git_history: enabled` + the initial snapshot), and unticking
runs `on_disable` (recording paused, every version kept). The `git-init`
control-API action (gated on `manage_config`) and the extension's Status /
Enable / Pause actions on Extension Config drive the same `Lazysite::Git`
machinery - the config page is the inspection/recovery surface, not a second
required step. Enabling puts the docroot under git: the
repository lives at `lazysite/git/` (inside the never-served infra tree - no `.git`
under the docroot for a web server to leak) with the docroot as the work tree, and
the enabling act takes an **adoption commit** of the current site. From then on
every content write - manager save/delete/move/copy/migrate, upload, WebDAV
PUT/DELETE/MOVE/COPY, MCP writes (they route through the same handlers), nav and
site-config saves, and a content-backup restore - is an automatic commit with the
acting user as author (`user <user@lazysite>`) and the action as message ("edit
about.md", "move a.md -> b.md"); a batched operation is one commit. A git failure
never breaks the write (WARN + proceed), and a host without git degrades cleanly.

What is versioned: the content tree plus the two operator-authored config files
(`lazysite/lazysite.conf`, `lazysite/nav.conf`). Never versioned (written to
`GIT_DIR/info/exclude` at init): `lazysite/auth/`, `lazysite/forms/`,
`notify-xmpp.conf`, cache/logs/backups/locks, the repo itself, generated `*.html`
and `lazysite-assets/` mirrors - the exclude list is the security boundary that
makes the history safe to sync to a private remote later (the git-sync extension
follow-up builds on the same `Lazysite::Git` core). `lazysite-check` probes the
repo permissions and FAILs if `lazysite/auth` is not excluded.

**Recording-health hardening (0.7.8, field defect dito.tech).** The repo is
initialised `--shared=group` (`core.sharedRepository=group`), so git itself keeps
every object dir and ref group-accessible regardless of the process umask - the
canonical shared-repo setting for the split www-data/site-user identity; the
in-place-rewritten scratch files (`COMMIT_EDITMSG`, an unwritable one is fatal to
a commit) are kept 0664 by the hook. Because a failed commit deliberately never
breaks the save, failure is made visible instead of silent: the engine touches
`lazysite/git/COMMIT_FAILED` on any commit failure (an add failing for an
*existing* path counts - that is repo trouble, not the tolerated
unmatched-pathspec case) and removes it on the next successful commit. Three
surfaces read the state: the content-history extension's **status** action says
"recording is failing", the Files page's empty history panel suspects a failure
instead of pretending the file is new, and `lazysite-check` FAILs on any repo
path the CGI cannot use ("new file versions are silently not recorded"), WARNs
on the breadcrumb and on a missing `core.sharedRepository`, and `--fix` repairs
the modes and sets the config. The guarantee suite
(t/unit/lib/18-git-guarantee.t) pins a write-path registry (every manager/DAV
write action classified hooked-or-exempt), the shared-permissions promise, and
the full failure->recovery lifecycle across all surfaces.

Each file row on the Files page gains a **History** panel: the commit list (when /
who / what), a read-only **View** of any version, a unified **Diff** against the
current file, and **Restore** - which writes the old content back *through the
normal save path* (cache invalidation incl. host copies, alias reindexing, audit),
so the restore is itself the newest version and nothing is ever lost. Reads are
`git-history` / `git-show` / `git-status` (token: `manage_content`, audit-skipped);
`git-restore` shares the content grant and is audited. Full-system backups remain
the DR mechanism - they carry exactly what the history deliberately excludes.
History follows a rename and never leaks across a delete/recreate (SM175).

The content-history **status** is a genuine health probe (0.9.13), not a boolean:
it reports **enabled-and-healthy** vs **half-enabled/inconsistent** (config says on
but the repo or a hook is wrong) vs **degraded/paused**, so an operator can tell a
working history from one that is silently not recording.

**File list + revision statistics** (SM199). Beyond a single file's panel, a
**git-history-summary** action (and a `list_content_history` MCP tool) drive a
**History overview**, on the content-history extension's row on the Extension Config
page (SM664; it was on the Files page until 0.11.4): per-file **revision
count**, **first/last commit dates**, **last author**, and site totals across
the tracked tree - a who-changed-what-and-how-often view of the whole site.
Reading it needs **manage_content OR manage_config**, so an auditor reaches it
without being given the Files app. It is rename-aware and
leak-safe by the same rules as the per-file history.

**Remote sync (the git-sync extension, opt-in).** With content history enabled, the
`git-sync` extension syncs it with a private remote repository (a Forgejo/Gitea/etc.
project): configure the remote address (`https://host/path`, `git@host:path` or
`ssh://` - nothing else is accepted), branch and access token (password-typed, so
`lazysite/git-sync.conf` is 0660 and itself excluded from the versioned set) on
Extension Config, then use the on-demand actions - **Test connection** (ls-remote:
reachable / signed-in / content-present in plain language), **Push** ("Pushed N
new changes"; refuses cleanly when the remote is ahead - never forces) and
**Pull** (a fast-forward just applies; when both sides changed, the operator sees
"These pages changed in both places: ..." and chooses **Keep mine** or **Take
theirs**, `merge -X ours/theirs` under the hood). Every apply is preceded by a
prerestore safety snapshot, invalidates the render caches (sibling `.html` +
host copies, wholesale - a pulled change can affect every page) and reindexes
aliases for the changed pages; outcomes are audited as `extension-action git-sync
(push|pull ...)`. The https token is fed to git through a transient 0700
`GIT_ASKPASS` helper reading an environment variable - it never appears on a
command line, in the stored remote URL, in git config or in the helper file.
Operator-facing strings use no git vocabulary - changes, your copy, the remote
copy.

## Upload and download

Multipart upload (multiple files, size-capped and rate-limited *before* the body is
read, with per-file deny checks and atomic writes), streamed download (deny-checked,
`Content-Disposition: attachment`), and multi-file **zip download**. A content-type
table and an editable-text extension set decide what the editor treats as text vs a
binary download panel (`.htaccess` is intentionally binary).

---

# Part VI - WebDAV publishing

A self-contained CGI (`lazysite-dav.pl`) at `/dav`, reached directly (not through
the cookie wrapper - it does its own HTTP Basic auth), advertising **DAV class 1 +
2**. It is off by default (`webdav_enabled`), refuses Basic credentials over
plaintext unless HTTPS/loopback/explicitly allowed, authenticates against the user
DB with a per-IP failed-attempt limiter and brute-force delay, and enforces account
state, the `webdav` mechanism flag, the deny-list (on reads too), `dav_scope`, and
per-file ACLs (resolving the user's groups from the group file). It implements
`OPTIONS`/`PROPFIND` (Depth 0/1, ETags, a `lzs:sha256` live property computed only
when requested and only under layouts)/`PROPPATCH`/`GET`/`HEAD`/`PUT` (with
`If-Match`/`If-None-Match` conditionals)/`MKCOL`/`DELETE`/`COPY`/`MOVE`, and class-2
**locking** (exclusive, Depth-0, refreshable, per-user flood-guarded) on the lock
store shared with the manager. Throttled writes and locked resources always carry a
`Retry-After` (the documented retry contract). Standard clients work: `curl`,
`rclone`, davfs2, GNOME/KDE, and - because class-2 LOCK shipped from the start  - 
Windows Explorer and macOS Finder. There is no machine-account *type*; a bot is just
a user with `webdav:on, ui:off` and a scope.

---

# Part VII - The MCP AI connector

`lazysite-mcp.pl` exposes site maintenance as MCP tools an AI client can call.
Transport is **Streamable HTTP / JSON-RPC 2.0** (POST = request + JSON response; GET
→ 405; protocol `2025-11-25`); `initialize`/`tools/list` are open for discovery and
`tools/call` requires auth. It accepts the dual bearer shapes (static `partner:lzs_`
or OAuth access token), challenges unauthenticated calls with a `401` +
`WWW-Authenticate` pointing at the OAuth metadata, and **disambiguates** "sign-in
incomplete" vs "credential expired/revoked". A token client is never an operator, so
per-file ACLs bind it as over WebDAV; each tool declares a required capability;
reads are not audited unless refused or failed, writes are recorded as material events.

**Public tools (SM1662, off by default).** With `mcp_public` on (SM1686: the public
tools switch and its four hourly limits are set on the manager's Config page, the limits
in the same card as the switch and after the other door switches, or by `config-set`,
under the Services capability `manage_services` that `mcp_enabled` needs, and the change
is audited; `mcp_public: true` in `lazysite.conf` reads the same. A hand-written limit the
engine does not read (0, 100001, `abc`) is shown as written on the Config page while the
engine uses the default, and with two `mcp_public` lines the engine reads the first, as for
`mcp_enabled`),
a request that sends no `Authorization` header at all is listed, and may call, the
tools an extension declares public (`gate => 'PUBLIC'`), and only those: any other
name answers the same `401`, and a header that does not verify is refused, never
run as public. The handler is told the user is empty and the call is `public`. Each
public call is counted for the visitor's address (an IPv6 address by its /64) and for
the site, as a read or a write, over the last hour, and refused with a retryable `rate`
error past `mcp_public_write_per_address_hour` (10), `mcp_public_write_per_hour` (200),
`mcp_public_read_per_address_hour` (120) and `mcp_public_read_per_hour` (2000); a count
that cannot be taken refuses the call. A call that reaches the count writes one
`public-call` audit line with no argument (a limit refusal once for an address, class and
hour; none for maintenance, `instance_wide`, non-object arguments or with
`audit_trail: off`). `/.well-known/ai-partner` carries `public_tools`, true only with
`mcp_enabled` and `mcp_public` both on. The per-address count believes `X-Forwarded-For`
from a private peer unless `trusted_proxies` says otherwise. A handler's refusal may say
`retryable`, which the endpoint passes on.

**The public tools extension (SM1662 step 3, `publictools`, off by default).** Five read
tools for an AI with no account, which the site's operator switches on in the Extensions
page and which a caller with no credential reaches only when `mcp_public` is also on:
`publictools_search` (at most 20 hits: address, title, description, date),
`publictools_read_page` (title, subtitle, date, author, the page's text cut at a setting
with a mark that it was cut, and the page's address), `publictools_list_tables` and
`publictools_read_table` (the tables a visitor with no account may read, with a row limit,
a mark that more exist, and the table's own row condition applied) and `publictools_site`
(the organisation entry and `site_url`). The extension holds no rule of its own about what
is public: a page is read by running the site's own engine as a child process with the
request an anonymous browser would make, so a page that needs a sign-in, a group, a
payment, an address or an ACL grant, and a draft, is answered exactly as a page that does
not exist. The child's environment is built from a short allow-list, so no identity
variable reaches it; it runs for at most `publictools_child_seconds` (10, up to 30) and
at most `publictools_output_kb` (1024, up to 4096) kilobytes are read from it. A verified
account that calls the tools is answered as a visitor with no account. Search returns what
the engine's own `/search-results` shows such a visitor, which includes a page that only
asks for a payment, by its title, subtitle and date and with no text of its body (SM1672);
reading that page is answered as not found. Settings:
`publictools_page_chars` (20000, up to 100000), `publictools_rows` (50, up to 200).

**A visitor's AI submits a listed form (SM1662 step 4, `publictools_submit_form`).** The
public tools extension gains a sixth tool, a write, for a caller with no account. It takes
`page` (the address of the page that holds the form) and `fields` (an object of names to
texts: at most 50, no name beginning with an underscore, each text at most 5000
characters; no file is sent). It makes a browser's two requests, as child processes: the
rendered page, asked of the site's own engine as a browser with no account would, from
which it reads the form's hidden fields and its action; and, once the form's time token is
three seconds old (the tool waits in its worker, up to four seconds), a POST to the form
handler with no cookie and no identity. The handler is the one a browser reaches and is not
changed: its honeypot, token, maintenance refusal, rate limit for each form and address,
validation, spam assessment, confirmation hold and delivery apply, and a verified account
that calls the tool gets no waiver and is no actor. Only a form the operator lists in
`publictools_forms` (names separated by commas or spaces; none by default) can be
submitted; any other form, a page that needs a sign-in and an absent page read alike. The
answer is `accepted`, `held` (a message was sent to the address given and nothing is
delivered until its link is followed) or a refusal: `invalid` with the field the handler
named, `rate` with `retry_after` in minutes, `maintenance`, or `unavailable`. A page with
no form, with more than one form of the engine's own, or whose form posts anywhere but the
site's own handler is refused. The door's write limit (10 an address, 200 a site, an hour)
applies first.

**A visitor's AI reads a listed form's fields (SM1662 step 6, `publictools_form_fields`).**
The public tools extension gains a seventh tool, a read, that takes `page` and lists the
fields of the form on it: its name and, for each field a person fills, its name, label,
type, whether it is required and the limits the site applies (a most length, a least and
most for a number, a pattern, the choices). It answers only for a form
`publictools_submit_form` would accept, by the same code, and answers `not-found` in the
same words wherever that tool does (not listed, gated, absent, the form handler off). The
fields listed are the fetched page's own (names, labels, choices, also when no rules are used); the limits come from the rules
file the engine writes beside the form's conf, which the form handler validates a submission
against. The file is used only when every name it holds equals every name the page form carries (repeats and the hidden, file and underscore names included), its choices equal the
ones the page shows, its `page` is the one
source the engine serves the address from (`/x` is `x.md` alone) and its `page_root` is the host's
content root, so a gated page, or another host's page, that shares a form's name does not show its
fields (SM1678); otherwise, or when that cannot be told, the page's own fields are listed with no
limits. One residue: two same-named form blocks on one page with the same field names and choices, one hidden from the anonymous viewer, could still give the hidden block's required, type, length, least, most, pattern, multiple or quantities for a field the page shows. `multiple` and `quantities` are stated; a caller sends a checklist as one text, the ticked options joined by `; `, each followed by `=N` under `quantities`. The page is read in one pass that costs its length (under 1 s of CPU on 1 MB of hostile markup, and extra memory of the longest value kept, about 3.9 MB for one 4 MB quoted value, with a whole-process peak seen of 28.5 MB) by the browser's rules for tag names, comments, raw text elements and scripts, not by the whole of the browser's parser: nothing inside a comment, template, script, style, noscript, textarea, title, xmp, iframe, noembed or noframes makes a field or a form, and `<plaintext>` ends the page. White space is the HTML white space (tab, line feed, form feed, carriage return, space; a vertical tab is none of them). Known differences: a comment ended by `--!>` (a browser ends it there and shows a form after it; the scan does not), a control character after a tag name, named entities beyond the five, foreign content such as svg and math, and a form inside a select or a frameset. Every difference found errs toward no form or the form 0.17.23 would pick. There is no bound on a tag or a form's size. A page the scan cannot read to its end (a tag or quote that never closes, a comment or raw text element with no end; `<plaintext>` is the browser's own rule and does not count) is unreadable: the listing and the submission both refuse with the unavailable answer, never a form, so a form 0.17.23 accepted can be refused on a page that ends inside one. A form past 500 fields, 2,000 names, 1,000 choices to a chooser, 20,000 choices in all or 2,000 labels is listed from its page alone, with `truncated` true and the rules file not used; a field whose label was lost is still listed. The same read serves `publictools_submit_form`, which against 0.17.23 now reads unquoted and uppercase attributes, no longer picks a form inside any of those, and drops a form that is never closed. The answer is held to 60,000 UTF-8 bytes on one copy (the reply carries it twice, as text and structured content), and an option with no `value` attribute is not listed when no rules are used. Only a type the handler checks (email,
url, number) is named, a pattern it ignores is not listed, and a choice is listed exactly as the
handler compares it or left out. The protocol fields, the honeypot, a
hidden field, a file field and every setting of the form's conf are not listed. At most 50
fields, each text cut, the whole bounded. It counts as a read at the door and does not
wait.


The tools, by group (unauthenticated `tools/list` is filtered to the invocable
subset - see connector reliability below):

| Group | Tools |
|---|---|
| Identity | `whoami` (id, capabilities, active layout/theme, full tool manifest, auth method + expiry), `describe_capabilities` (the capability map + task recipes, incl. `build-from-figma`) |
| Read | `list_files`, `read_file` (reads a Template Toolkit `layout.tt` as text since SM202), `read_page` (parsed front matter + body), `list_pages`, `page_status` (will my edit reach visitors?), `search_files`, `preview_page` (server-side public render), `validate_page`, `audit_site`, `get_permissions`, `list_form_handlers`, `list_handlers`, `list_schedule`, `read_nav`, `list_layout_catalogue` (name/version/default_theme/`themes[]`/installed + description + tags, SM206), `theme_tokens` (token vocabulary + exemplar values, SM204), `read_form_submissions` (least-privilege submission read, `read_submissions`, SM187), `list_content_history` (per-file revision statistics, SM199) |
| Write | `write_file` (validates on write; a `theme.json` runs the theme validator eagerly, SM205), `create_page`, `delete_page` (removes `.brief`, reports dangling refs), `rename_page` (`update_links`), `replace_text` (no silent clobber), `copy_file`, `move_file`, `delete_file`, `set_permissions`, `bind_form`, `save_handler`, `delete_handler`, `save_schedule`, `delete_schedule`, `set_nav`, `create_theme` (one-call validated theme scaffold, SM205) |
| Site ops | `activate_theme`, `activate_layout`, `invalidate_cache` |
| Domains | `site_backup` (package a domain) and `site_apply` (apply a package - the migration step), both `manage_domains`-gated (SM158/SM193). The fuller transport (inspect / download / upload) and the domain admin itself (`domain-add`/`-set`/`-preview`/`-remove`) are control-API only |

`validate_page` runs pre-publish checks including a **public-data warning** (Wi-Fi
passwords, postcodes, phone numbers); `audit_site` finds broken links, orphans,
missing titles, stale HTML, and duplicate blocks; `preview_page` renders fresh **as a
public visitor** so verification stays in-channel. Each tool carries MCP
`readOnlyHint`/`destructiveHint`/`openWorldHint` annotations so clients drive
per-call approval (ChatGPT Plus/Pro = read-only; Business/Enterprise get writes with
an approval card). The connector is **supervised, not autonomous**: bound by
capabilities, ACLs, the deny-list, and the client's own approval. It is walled off
by construction - form/SMTP configs, auth files, scripts, and the manager are
denied with a machine-readable `kind`; user administration, secrets, and credential
minting are **not exposed at all**. An agent can *wire* a form to a handler
(`bind_form`), and create one only where its grant covers the handler's
destination (`save_handler`); it never sets a credential, and it can *read* form
submissions through the least-privilege `read_submissions` capability
(`read_form_submissions`) without holding the broader `manage_forms`.

**Scopes on an OAuth token, and bounded registration (SM1662 step 5).** The authorisation
request may ask for a `scope`: `mcp` (the default, and what every token issued before
scopes holds), `public:write` or `public:read`; the consent page says what it allows, and
the metadata lists the three. A `public:*` token is good at the MCP door only, and there it
is a visitor with no account: it lists and calls only the public tools of extensions that
are on (`public:read` only the reads that are not sensitive), counted by the same hourly
limits as an anonymous caller, and anything else it asks for is refused with one fixed
answer. A refresh keeps the scope and cannot widen it. Dynamic client registration accepts a
redirect address that is https, or http on `127.0.0.1`, `[::1]` or `localhost`, and refuses
the rest; it allows `oauth_register_per_address_hour` (10) registrations an hour from one
address and `oauth_register_total` (500) clients, and when the total is reached it first
removes an unused client older than `oauth_register_unused_days` (7). The Keys page shows
each OAuth grant's scope.

**Connector reliability** (0.9.13). `tools/list` is now **capability-aware**: an
authenticated caller sees only the tools it can actually invoke (SM196), and
connected-detection flips at authorise time so a paired connector reports itself
connected. A `401` carries a distinct `data.reason` -
`sign-in-incomplete` / `credential-invalid` / `token-expired` / `token-invalid` -
so a client can tell "finish signing in" from "re-pair"; a rotated **expired** token
returns `reason=expired` with guidance to re-exchange a pairing key (the expired
signal is given only after the secret verifies, so it leaks nothing to a wrong
token). The operator **connect code** is valid for 30 minutes (was 15) with its
expiry surfaced, the onboarding copy is agent-neutral, and a `lazysite-check` probe
flags a remote service that is enabled but has a bad or absent `site_url` (the
broken-discovery-endpoint class). Since the 0.9.0 killswitches, the MCP surface is
**off by default** and refuses pre-auth (including discovery) when disabled,
disclosing nothing.

---

# Part VIII - Forms and delivery

A `:::form` on a page (named by the `form:` front-matter key) renders to an
accessible, CSRF-token-and-honeypot-protected HTML form that submits via `fetch` to
a handler CGI and swaps to a success message. Delivery is configured by the
operator: the form's `<form>.conf` references one or more named handlers in
`handlers.conf`, each of type `smtp` (with shared connection config in `smtp.conf`  - 
sendmail or authenticated SMTP with TLS), `file` (stored submissions), `table` (a
row in a declared data table) or `connector` (JSON or Slack-formatted, through a
configured connector). The forms docs cover the field grammar, the helper JSON
contract, and SMTP setup. Handlers are made through the handler actions, where
the destination decides the capability; the files themselves are deny-listed
from every publishing surface.

**SMTP credentials and validation** (SM137): the connection config carries a
**password** field - typed once into the Form SMTP extension's configuration,
stored in the operator-only `smtp.conf`, never shown back; `password_file:` remains
as the alternative and is used only when no password is set. A **Validate SMTP
connection** action on the Form SMTP extension's row runs a staged check against
the SAVED settings and names the failing stage - host (DNS), port (TCP reach, with
a plain probe first so a closed port is never mistaken for TLS), TLS (STARTTLS vs
implicit vs none, suggesting the mode to try), or auth (rejected with the server
code, or no password set). It never sends an email and is time-boxed.

**Multi-step (wizard) forms** (SM098): a `--- step ---` line (optionally titled,
`--- step: Title ---`) inside a `:::form` splits it into wizard steps rendered as
`<fieldset>`s with a Back/Next nav and per-step validation (the native constraint
API before advancing). The form still posts **once** with the same token and
honeypot - the steps are client-side presentation over one submission. Progressive
enhancement: with no JavaScript every step shows and the form still submits.

**Form sections** (SM923): a `--- section: Heading ---` line (optionally
`--- section: Heading | intro ---`) inside a `:::form` groups the fields after it,
up to the next section, step or `submit` line, as a `<fieldset class="lsf-section">`
with the heading as `<legend>` and the intro as a paragraph the fieldset is
`aria-describedby`. Presentation only: no field and no rule is added, so the rules
sidecar and what a handler receives are identical with and without it. Heading and
intro are escaped and TT-inert. `validate_page` reads the line as a delimiter.

**Submissions viewer** (SM182, v2 SM187). Stored `file`-handler submissions live at
`lazysite/forms/submissions/<form>.jsonl` in the reserved `lazysite/` tree the file
editor refuses to open, so the data was unreachable from the UI. The extension-config
**View submissions** button now opens the store in a scrollable **modal** table. A
`form-submissions` read action parses the store server-side (docroot-confined,
`.jsonl` only, no traversal), unions keys into columns, caps at the most-recent 500
rows, and returns values verbatim; the client **escapes every cell**, so a hostile
submission renders as inert text. A handled row can be **deleted**
(`manage_forms`, UI, audited, atomic rewrite keyed on a stable per-row id). A new
least-privilege **`read_submissions`** capability plus the `read_form_submissions`
MCP tool let an agent read submissions over API/MCP without the broader
`manage_forms`; both channels gate `form-submissions` on `manage_forms` **OR**
`read_submissions` at parity.

---

# Part IX - Typed data: tables, bindings and the write doors

A lazysite site can hold **declared, typed tables** as well as content files.
This is what the app examples rest on: a work queue, a stock list, a
reconciliation run are all rows in a table with a schema somebody wrote down,
rather than JSON somebody hopes stays well-formed.

Reference: `/docs/data-tables`. Authoring practice: `/docs/ai-briefing-data`.

## The descriptor is the schema

One YAML file per table under `lazysite/db/tables/<name>.yaml`, and the
**filename is the table name** - lower-case letters, digits and underscores.
The descriptor is the only place a table's shape is stated; nothing infers a
column from a row.

```yaml
title: Products
domain: shop.example.com     # which domain owns it, on a multi-domain instance
key: code
public: false
fields:
  code:  { type: text, required: true, max: 20, unique: true }
  price: { type: decimal, digits: 8, places: 2 }
  in_stock: { type: boolean, default: true }
```

| Key | What it settles |
|---|---|
| `key` | which field identifies a row; `id` if absent, and then auto-assigned |
| `fields` | the columns and their types - `text`, `integer`, `decimal`, `boolean`, `date`, `datetime`, `enum` |
| `required`, `max`, `unique`, `default` | per field, enforced on every write |
| `indexes` | what to index, for tables large enough to need it |
| `timestamps` | records when a row was created and changed |
| `default_order` | the sequence the table is in, said once instead of in every binding |
| `writable_by` | which accounts or groups may write, beyond holding the capability |
| `public` | whether an **anonymous visitor** may read it; closed by default |
| `domain` | which domain owns it - see domain scoping below |

A boolean key accepts `true`/`false`, `yes`/`no`, `on`/`off`, `1`/`0` in any
case, and refuses any other word rather than guessing. `public: no` reading as
true is the defect that made that rule explicit.

## Bindings put rows on a page

Front matter binds a page variable to a query. The page then renders rows with
no code of its own.

```yaml
tt_page_var:
  products: db:products(order=name,limit=20)
  total:    db:products.count()
```

| Binding | Answers |
|---|---|
| `db:products` | the whole table, in its declared order |
| `db:products(featured=true,limit=4)` | filtered, conditions AND-combined |
| `db:tasks(order=due)` / `(order=-due)` | ordered, ascending or descending |
| `db:tasks.count(done=false)` | a number, not a list |
| `db:products.field(price,code=SKU1)` | one value out of one row |

A binding carries a **row ceiling** and reports when it clamps, so a page that
outgrows its limit says so in the log rather than quietly showing a short list.
`items_total` beside `items.size` is how a page says "showing 200 of 250".

## Freshness is the table's change stamp and the page's `ttl:`, and modes currently do not differ

The store's file has **no timestamp that can prove a cached page still current** -
it is written through WAL, so a row changes without the file's mtime moving.
So a `db:` binding withdraws the mtime proof of freshness. What proves it instead
is the table's **change stamp** (SM1357, 0.16.8): every write the engine makes to
a table touches `lazysite/db/stamps/<table>`, a render records the stamp of each
table it read, and a page is rendered again on its next request once the stamp is
newer than the render, `ttl:` or not. The page's own `ttl:` bounds a page whose
tables did not change: a page declaring one is served from cache for that window,
and a page declaring none is re-rendered on every request. A row changed outside
the engine (an `sqlite3` shell on the store) touches no stamp, and waits for the
`ttl:`.

The descriptor grammar accepts `mode=snapshot` (the default), `mode=live` and
`mode=client`. **`snapshot` and `live` currently behave identically** -
withdrawing the mtime proof is the only thing the mode ever did, and since
SM604 every `db:` binding does it, because otherwise one `json:` binding on the
same page vouched for the table's freshness, which nothing can do. `client`
is genuinely different: no rows at render, the page's own script fetches them.

Choose a `ttl:` from how stale the page's other sources may be before they
mislead someone; a row the engine writes refreshes the page either way. That is
the decision; the mode is not, today.

## Four doors write to a table, and they are not equivalent

| Door | Who | Notes |
|---|---|---|
| Control API `data-row-save` / `data-row-delete` | a grant holding `manage_data` | the operator and partner path |
| MCP `save_data_row` / `delete_data_row` | the same | the twin of the above; the two are pinned to agree |
| `/cgi-bin/lazysite-data.pl` | a signed-in **session**, not a partner token | the page's own script; a custom data app's route |
| A `table` handler | a visitor, through a form; or the schedule | made by a `manage_data` holder, its mapping decides every column |

The endpoint reads `order_by`, `order`, `limit` and `offset` **and no other
query parameter** - anything else is refused, 400 with `kind: unknown-parameter`
naming it and the four it reads, so a filter sent that way is never answered
with every row (SM1377). `_`, a cache-buster, is the one name accepted and left
unread. Filter on the binding, or filter in your own script.

Every door applies the same type checks, `required`, `unique` and
`writable_by`. There is one implementation of what a value means.

## Domain scoping, on an instance serving several parties

`manage_data` is an **instance** capability and a table name is instance-wide -
there is one `lazysite/db/tables/` for the whole install. On a single-site
instance that is all there is to know.

Where one instance serves domains belonging to different people, a descriptor
names its owner with `domain:`. A caller confined by its grant then reaches
that domain's tables and **is not told the others exist** - the refusal for
another domain's table is word for word the one a missing table gets, so an
instance cannot be enumerated by guessing names.

**A table naming no domain stays reachable by any `manage_data` holder.** That
is deliberate: an instance carrying live tables loses nothing on upgrade, and
the protection is opt-in until an operator migrates. `lazysite-check` lists the
tables still to scope, and only on an instance where a domain actually confines
a group - several domains belonging to one person is not several parties.

## Dropping a table leaves a safety export

The irreversible verb is not, in practice. `data-table-drop` writes a **safety
export** of the rows before removing anything, so a drop that turns out to be
a mistake is recoverable. The export is listed by `data-safety-exports`, read
by `data-safety-export-read`, restored by `data-safety-export-restore` - and
deleted only by a grant holding `purge`, which is a different capability from
the one that dropped the table.

That split is the point: `manage_data` lists, `housekeeping` drops, `purge`
deletes the copy. One grant cannot both destroy a table and remove the evidence.

# Part X - Installation, deployment, and operations

## The installer

`install.pl` is a manifest-driven, core-Perl installer, driven by the `lazysite`
CLI's `provision`, `upgrade` and `reinstall` verbs - which of the three it is
doing comes from `--mode`, not from the state of the disk (SM892). `install.sh`
is a signpost to those verbs and installs nothing. It reads a `release-manifest.json` (built from a
**classification** ruleset that decides where each file lands) and tracks installed
state in `lazysite/.install-state.json` (a SHA map). On upgrade, **code files are
always overwritten**, but **seed files are preserved if the operator edited them**
(detected by SHA), files dropped from the new manifest are removed if untouched, and
**a backup is taken before any change** (with configurable retention). `--dry-run`
previews the plan with zero filesystem changes; `--restore` rolls back to a backup
and invalidates the cache; runtime state (auth, logs, locks) is never touched.
Imperative post-steps create cgi-bin symlinks for extension endpoints, mirror the
manager CSS, and seed fresh installs. Run as root, the installer also repairs
ownership - scoped to **root-owned files only**, aligned to the docroot owner and
the web-server group; it never re-owns CGI runtime files or operator content
(0.6.5/0.6.6; `lazysite-check --fix` performs the same scoped repair on a live
site).

Further flags: `--channel edge|beta|stable|certified` sets a site's `update_channel` (a standalone,
audited maintenance op); `--force` upgrades a site past its channel policy
for a specific out-of-channel build (audited as `upgrade-forced`); and
`--restore-full <file> [--domain NAME]` restores a full-system backup, optionally
rewriting the site domain - the cross-domain migration path - and, with `--cgibin`
and `--serving-group`, leaves a site that serves and passes `lazysite check`.

## Packaged distribution (SM139)

Four Debian packages built from the same source (`debian/`, via
`tools/build-deb.sh`), replacing per-site sudo tarball installs:

- **`lazysite-common`** - the engine payload at `/usr/share/lazysite`, the
  **`lazysite` CLI** at `/usr/bin/lazysite`, man pages, the `lazysite@`
  FastCGI pool unit + `/etc/lazysite/pools/`, and the **site registry**
  (`/etc/lazysite/sites.d/`, one key=value file per site). Installing or
  upgrading the deb only refreshes the host payload - it never touches a
  site tree.
- **`lazysite-hestia`** - the HestiaCP integration: Apache web domain
  templates for both runtime patterns (`lazysite-cgi` and `lazysite-fcgi`)
  plus **`lazysite-hestia-domain`** (`add`/`remove`/`list`), the root-run
  panel integrator that prepares the 0551-locked domain layout as root, then
  **drops to the panel user** for `lazysite provision`, registers the site,
  and with `--fcgi` writes the pool config and enables `lazysite@<domain>` -
  one-command domain onboarding.
- **`lazysite-apache`** / **`lazysite-nginx`** - the plain-host webserver
  glue: commented vhost examples for both runtime patterns on each server
  (`vhost-cgi` = page misses through the CGI auth wrapper - Apache
  `FallbackResource`, nginx `try_files` + fcgiwrap; `vhost-fcgi` = anonymous
  pages to the per-site pool socket with the session-cookie carve-out to the
  CGI wrapper) plus **`lazysite-apache-vhost`** / **`lazysite-nginx-vhost`**
  (`add`/`remove`): root-run commands that render a domain's vhost into
  `sites-available/` - never touching site content, printing (never
  running) the enable/reload steps. Both ship
  [docs/reference/webserver-wiring.md](reference/webserver-wiring.md), the
  one wiring reference that also covers Caddy, lighttpd and the generic
  front-end contract for any other server.

The CLI enforces the load-bearing SM139 principle: **no root writes into site
trees**. `provision` and single-site `upgrade` refuse to run as root; only
`upgrade --all` may run as root, because it drops to each site's owner
(`sudo -u`) per site - ownership correct by construction, no chown-after
repair pass. Verbs: `provision`, `upgrade [--all]`, `sites`, `check`, `users`,
`dev`, `demo`, `version`. **`lazysite demo`** is the zero-argument try-it
path: it fresh-installs a scratch site (default `~/lazysite-demo`) as the
current user and serves it on the built-in dev server - no web server, no
configuration, removable with one `rm -rf`.

**Fleet channels and policy.** Each site carries `update_channel`
(the `edge < beta < stable < certified` ladder: the minimum release maturity it accepts)
and `update_policy` (`auto`/`manual`, default `manual`) in
`lazysite.conf`; `upgrade --all` skips `manual` sites and lets the installer's
channel gate decide `auto` sites. `--force` overrides both gates;
`--force-security` also overrides both fleet-wide but is honoured **only**
when the payload's release manifest declares `"security_critical": true`
(stamped with `build-manifest.pl --security-critical`) - the fleet answer to
"a security fix must reach every site now". `lazysite sites` lists the
registry with live channel/policy and installed versions.

## Persistent runtime: FastCGI worker pools (SM142)

The processor is **dual-mode**: invoked as plain CGI it behaves byte-identically
to before, but spawned with a FastCGI listen socket on fd 0 (the spawn-fcgi
convention; the SM139 pool unit) it services requests from a persistent accept
loop - modules compile once, per-request state resets inside the loop, and both
paths share one `handle_one_request`. Prefork is via FCGI::ProcManager
(`LAZYSITE_FCGI_WORKERS`) with worker recycling
(`LAZYSITE_FCGI_MAX_REQUESTS`, default 500); FCGI.pm is lazy-required, so the
CGI path gains no new dependency. **Measured: a cache-hit at 62.2 ms as CGI
serves in 0.4 ms pooled (155x)** - the CGI figure is almost entirely process
start, which the loop amortises away. One pool per site
(`tools/lazysite-pool.pl` binds `/run/lazysite/<site>.sock`, drops privileges,
execs the processor). The auth wrapper stays CGI (its exec design), so pooling
covers the anonymous visitor-facing hot path; see
`docs/architecture/performance.md`.

## Hestia deployment

A two-layer model: a Hestia Apache **web template** owns the vhost (survives
rebuilds), and `install.pl` owns the code/seed deploy. The vhost wires
`DirectoryIndex` → cached HTML, `FallbackResource` → the auth wrapper (not the
processor directly - that would break login), a rewrite that fronts the real cgi-bin
scripts with the wrapper, the **`RequestHeader unset X-Remote-*`/`X-Payment-*`
trust-strip**, the `/dav` ScriptAlias, a `Require all denied` on `/lazysite/`, the
SM797 source hand-off, and **`Options -Indexes`** (no directory listing). Since 0.7.2
the packaged flow (`lazysite-hestia` above: shipped templates +
`lazysite-hestia-domain`) is the install path -
`installers/hestia/INSTALL-RUNBOOK.md` is written around it; the hand-run
deploy/fleet-update scripts of the tarball era remain in-tree only for
existing deployments. On plain (non-panel) hosts the same two-layer model is
served by the `lazysite-apache`/`lazysite-nginx` glue packages above; for
Caddy, lighttpd or anything else,
[docs/reference/webserver-wiring.md](reference/webserver-wiring.md) states the
front-end contract with copy-paste snippets. (A Docker target is a
placeholder, not yet implemented.)

## The dev server

`tools/lazysite-server.pl` is a single-threaded HTTP host for local development. It
**defaults to no-cache** (edits show immediately), takes `--docroot`/`--port`/
`--processor`, routes auth/manager/WebDAV exactly as Apache does, forwards all
headers, and serves static files. Its **`--auto-index`** mode (SM091) turns *any*
tree of Markdown into a browsable site **writing nothing**: it generates a directory
index (folders + pages, labels from front-matter titles, README linked) for
directories lacking an `index.md`, injects a breadcrumb nav into every page, relocates
the processor cache to `/tmp`, and suppresses scaffolding seeding (also forced off by
`--no-seed`, and never done in a non-lazysite tree). It cleans up on `Ctrl-C`/kill.
Crucially, auto-index is **dev-only and off by default** - the production path never

**`--pool`** (SM1529) runs the site on a pool, for **local development and labs only**
(it is not a way to serve a site on a host; the server still binds loopback unless
`--host` says otherwise). The server starts `tools/lazysite-pool.pl` as the user running
it, with `FRONT_DOOR=1` and the served docroot, in a private (0700) run directory under
the temp dir, and waits a bounded time for it to answer (it refuses to start, naming
the pool's output file, if it does not). Static files and the bad-URL guard are
unchanged; every other request is handed to the pool over its socket, with the CGI
environment the server builds, and no perl is run per request. A pool that is down or
does not answer is a **503 whose body says the pool is down**; the server never falls
back to running the processor itself, because a lab on `--pool` is there to time the
pool. The pool is stopped with the server (INT, TERM, HUP or a normal end: its process
group is told to stop, then killed after a bounded wait) and its socket and run
directory are removed. A CGI the pool relays (the Odoo endpoint) is given the server's
development environment as FastCGI parameters, as the ordinary path's child holds it:
`PERL5LIB`, `SSL_CERT_FILE`, `SSL_CERT_DIR`, `LAZYSITE_EXTENSION_DIRS`,
`LAZYSITE_CACHE_DIR`, `LAZYSITE_DEV_SERVER`, `LAZYSITE_LOG_LEVEL` and
`LAZYSITE_LOG_FORMAT`, each only when the server has it set. No identity variable is
passed. The pool's log lines go to its output file, not the terminal.
Without `--pool` nothing changes. The warm-fork parent (SM1226) is **not** started for
a dev-server site (its gate is ruled, ruling 273: it runs only where the host has a pool
conf for the docroot), so on `--pool` the Odoo endpoint's calls still run their CGI, as
described next.

**Odoo timings on the dev server are not a pooled site's** (SM1471). The server answers
the Odoo extension's endpoint (`/cgi-bin/lazysite-odoo.pl`) as plain CGI: a fresh perl
for every call, compiling the engine and the extension each time. It starts neither the
warm-fork parent (SM1226) a pooled site's front door hands the endpoint to, nor oomd.
A call timed on the dev server therefore includes 100 to 160 ms of process start and
compile that a pooled site does not pay. With `odoo_daemon: on` and `lazysited` running
for the docroot, the OOM share of the call is the same as a pooled site's; the rest is
not. The dev server is not changed to hand the endpoint to a parent (SM1471 R1, not
built, by ruling).

To time a lab site the way a pooled site runs, put it behind a pool, which is the front
end the warm-fork parent is started for (it runs only where the host has a pool conf for
the docroot), and point the web server at it
([webserver-wiring](reference/webserver-wiring.md)). On a Hestia host, one command writes
the pool conf, the runtime conf and enables both units:

```bash
sudo lazysite-hestia-domain add lab lab.example.com --fcgi
```

On any other host, with the site at `/srv/lab/public_html` and run as the user `lab`:

```bash
printf 'DOCROOT=/srv/lab/public_html\nUSER=lab\n' | sudo tee /etc/lazysite/pools/lab.example.com.conf /etc/lazysite/daemon/lab.example.com.conf
sudo systemctl enable --now lazysite@lab.example.com lazysited@lab.example.com.timer
```

Then enable the Odoo and daemon extensions on the site; within five minutes
`lazysited --docroot /srv/lab/public_html --status` lists the `odoo-endpoint` service,
and the endpoint answers from the warm-fork parent. `lazysite check` says `pool: yes`
for the site once the conf exists.

## Static site generation

`tools/build-static.sh <scheme://host> [out]` renders every page with the correct
base URL into a static tree (sources stripped from the output), suitable for GitHub
Pages, Netlify, or Cloudflare Pages.

---

# Part XI - Tooling, packaging, and supply chain

- **Release manifest** (`build-manifest.pl`) - deterministic classification of every
  shipped file with SHA + size + bucket; dies on unmatched files or path collisions;
  `--check` verifies a manifest against disk.
- **SBOM** (`manifest-to-sbom.pl`) - a CycloneDX 1.6 software bill of materials with a
  component per shipped file and per curated dependency (with Debian/RHEL/Alpine
  package names and licences). The **`--strict` drift gate** scans every script for
  `use`/`require` and **fails the release** if a dependency isn't declared - so a new
  dependency can't ship unaccounted-for. The product licence is **MIT**;
  dependencies carry their own declared licences, overwhelmingly Perl-core.
- **Release pipeline** (`release.sh`, SM971) - `gate` runs after every landing:
  it writes the release material into a stage (`release-material.pl`: the
  CHANGELOG section with every PENDING ref stamped, FEATURES, the version pair,
  the briefing, the index) and runs the **full test suite**, bench, coverage,
  manifest, strict SBOM and man-page checks on it. `build` turns a passing
  receipt into ONE release commit on `main`, checked to touch only release
  material, packages a reproducible tarball via `git archive` (man pages under
  `man/man1/`) and the .debs from it, and tags it locally; `publish` pushes
  `main` and the tag together. Tags are the stable identifiers; `main` is
  unstable and carries unreleased work. Builds are **`edge`**
  by default; `--final` stamps `channel: stable` into the manifest - the
  certified releases that `stable`-channel sites accept. **0.7.0 is the first
  stable release**, opening the declared five-year support period
  (`docs/POLICY.md`).
- **Debian packaging** (`tools/build-deb.sh` + `debian/`) - builds
  `lazysite-common`, `lazysite-hestia`, `lazysite-apache` and `lazysite-nginx`
  (Part X); lintian-clean, smoke-tested from the extracted deb,
  template/packaging invariants pinned by `t/tools/30-hestia-pkg.t` and
  `t/tools/31-webserver-glue.t`.
- **Permissions doctor** (`lazysite-check.pl`) - the health/permissions checker
  (`lazysite check`): probes conf readability, cgi-bin executability, secrets
  modes (incl. the session registry/revocation files), manager layout presence,
  and group-execute traversal - all **evaluated as the CGI identity**
  (ownership+mode arithmetic, so a root run cannot pass files www-data cannot
  use); `--fix` re-runs every check afterwards and prints the **post-fix**
  report, with queued chmods on one path composing additively.
- **Versioning** (`bump-version.pl`) - promotes `NEXT_VERSION` into `VERSION` and
  advances the next; the release commit runs it, once per release.
- **User admin** (`lazysite-users.pl`) - the full credential/account/MFA/claim/
  pairing lifecycle as a CLI and a JSON `--api` (used by the manager Users page).
- **Offline bundle apply** (`lazysite-bundle-apply.pl`) - applies a network-less
  agent's single-JSON publishing bundle, deny-list-validated, dry-run by default.
- **Coverage** (`coverage.sh`) - measures the CGIs even though tests run them as
  subprocesses, enforcing declared floors: **75% statements / 62% branches**
  across the eight gated CGIs (three documented per-file branch overrides at
  60); an unmeasured gated CGI fails the gate rather than silently skipping.
- **Benchmark** (`bench.pl`) - a host-relative gate on the hot paths (render, token
  verify, password verify), failing only on a gross regression. A figure is compared
  only with a baseline captured on the same host, and a host with none refuses and
  names the capture command.
- **Heavy runs keep to limits, and move to the build machine** (n983, SM1545, SM1550,
  n989) - on the shared dev host every runner (suite, gate, precheck, coverage, make)
  takes two jobs at nice 19, pinned to two CPUs, under a timeout, defined once in
  `tools/heavy-lock.sh`; a machine of its own runs a job per CPU. The nightly whole
  suite, the release gate (`tools/gate-remote.sh`), a handoff whose change reaches
  the whole suite and the overnight integration run on the HPS build machine, with
  no local fallback; `release.sh build` refuses a receipt unless it names the commit,
  its tree, the version and channel, a pass and a host.
- **The test suite records and prunes itself** (SM1548, SM1549, SM1550, n984) - every
  whole-suite run appends each file's result, count and time to a 180-day history
  (an observation, never a gate), which answers what never failed, what is slowest
  and what is flaky; a handoff runs the lints and the tests its change reaches and
  says why; a test that cannot do its work **fails and never skips**; every file has
  a time limit and a bound on the processes it starts.
- **The load and soak tier** (SM1555) - `tools/soak.sh` builds a real install (the
  pool launcher with the front door on, nginx in front of it with the shipped vhost)
  and, for 20 minutes by default, sends it concurrent requests over the page, static,
  API, form and WebDAV surfaces. At seeded-random intervals it sends TERM to a pool
  worker, restarts the pool and sends a request that times out, each opening a
  window. It looks on purpose for the timing and concurrency faults the suite had
  found only by chance. It counts an answer whose status or body marker is not the
  URL's (`wrong`), a request with no answer (`lost`), a 5xx outside a window it
  caused, and a process left over or a worker above the pool's memory limit
  (`leaked`), and prints one summary line the test history records as one row. It
  runs nightly on the build machine after the suite and **refuses on the shared dev
  host**, where only a one-request, ten-second `--dry-run` is allowed.

The test suite is large (thousands of tests across unit, integration, journey,
smoke, lint, and tools tiers) and is a release gate, alongside the `perlcritic`
(severity-3 + security) gate, the changed-code `perltidy` gate, a
`shellcheck -S error` gate, a secrets gate (every pattern self-tested against a
planted fixture), the **retired-terms lint** (a retired mechanism taught as
current anywhere in the docs fails the build), the coverage floors, and the
SBOM gate; `release.sh` refuses to run when the lint tools are absent.

---

# Part XII - The security model in one place

- **Header trust model.** The central threat is auth/payment header spoofing; the
  defence is the two-signal trust gate plus edge stripping. Headers are the universal
  contract so built-in and proxy auth interoperate without trusting the client.
- **Operator obligations (by design).** Strip client trust headers at the edge;
  grant the `ui` capability only to groups that should reach the manager (when
  NO group grants manager access at all, an unsecured/dev site treats any
  authenticated user as a manager); set a password for every
  non-localhost account (empty-password accounts work only from loopback); use
  HTTPS.
- **Two auth domains.** Cookie operators bypass ACLs inside the manager; token/
  WebDAV/MCP partners never do - they are bound by per-file ownership.
- **Secrets are operator-only on every surface.** SMTP/handler configs, the HMAC
  secret, user/group files, and all `.pl` are denied everywhere; forms can be *wired*
  but never *credentialed* by an agent.
- **Odoo runs as the accounts Odoo grants** (SM747). Every Odoo operation runs
  as the connection user, or as an MCP grant's own Odoo account, with that
  account's rights in Odoo; lazysite adds the binding's modes, callers, domain,
  parameter rules and rate caps and narrows nothing Odoo allows. A public
  binding that writes is the anonymous write path: off unless `odoo_allow_writes`
  is on and the binding declares `public` and `apply: immediate`, keyed to a server-minted visitor
  key, token-checked and capped.
- **No-leak invariants.** Credential check precedes all state gates; generic
  responses on forgot/claim/exchange; single-use + locked redemption; hashed-at-rest
  secrets shown once; constant-time compares throughout; atomic, zero-byte-refusing,
  symlink-guarded writes.
- **Session revocation** (SM141). The Sessions page revokes a single session
  (by sid) or all of a user's sessions (a per-user `not_before`, which also
  kills legacy pre-sid cookies); rotating the install HMAC secret remains the
  invalidate-everything-at-once lever. Enforcement is in the auth wrapper's
  cookie verification - the single enforcement point.
- **No directory listing in production**, ever (processor 404 + `Options -Indexes`),
  tested.
- **Manager access is interactive-only** (SM127). An account that can ACTUALLY use
  the interactive UI (holds the group-granted manager `ui` capability AND has
  interactive login enabled) is refused on the API and MCP transports, and a group
  may not combine `ui` with a remote (`api`/`mcp`) channel - so a leaked or
  misissued token on a manager account cannot drive the site remotely. The 0.9.0
  patch fixed a token-path regression in this gate: it no longer blocks
  **introspection** (`whoami` / `describe-capabilities` stay open per SM126/SM072),
  and no longer refuses a deliberate **agent account** that holds the capability but
  has interactive login DISABLED (`ui:false`) - the gate keys on genuine interactive
  usability, not the capability alone. A control-API token is also pinned as a
  per-site credential that cannot authenticate against another site's docroot.
- **Bad-URL auto-blocker** (SM128, on by default). `Lazysite::BadUrl` counts
  scanner-probe hits (`wp-login.php`, `.env`, `.git`, the credential dot-directories of developer
  and cloud tools such as `.docker/`, `.claude/` and `.cursor/`, `appsettings.json`,
  `aws-exports.js`, `wp-json/batch`, `*.php` on a Markdown site, …)
  per source IP in a rolling window and blocks at a threshold (default 10 / 3600s);
  enforced in the auth wrapper (403), blocked IPs listed + unblockable on the Stats
  page, auto-blocks audited.
- **SSRF guard** (`Lazysite::Fetch`). Every outbound fetch (`.url` pages,
  migrate-to-local, remote layouts) rejects loopback, RFC1918, link-local/metadata,
  IPv6 loopback/link-local, multicast and CGNAT targets. The `domain-check` probe
  (0.9.0) applies the same guard to a caller-influenced host, requiring every
  RESOLVED address to be public.
- **Manager file-path confinement** (F1, 0.9.9). The file-editor path blocklist is
  matched against the **canonical resolved path**, closing a traversal by which a
  content-authoring account could reach engine-owned files under `lazysite/`.
- **Download read-ACL / scope** (F2, 0.9.9). `file-download` / `file-zip-download`
  now enforce the same per-file read ACL and `dav_scope` confinement as `read`, so a
  delegated editor cannot pull a file restricted away from them; and the
  account/group roster (`principals`) is capability-gated
  (`manage_content` or `manage_domains`) so a user with no grant-related capability
  cannot enumerate every account and group.
- **Dormant-grant fix** (F3, 0.9.9). `manage_domains` / `feedback` /
  `read_submissions` were resolved but not surfaced to the cookie-manager
  capability gate, so a non-operator grant silently did nothing; all three now take
  effect, pinned by a parity test.
- **Atomic config + auth-store writes** (0.9.9, data-loss class). Concurrent config
  saves could truncate `lazysite.conf` to a single line, and the same
  truncate-before-lock race existed in the auth store. `write_file_checked` is now
  atomic (temp + rename, never unlinking the real file), `_write_conf_key` holds a
  lock across its read-modify-write, and every auth-store mutation
  (`write_users`/`write_groups`/`update_user_hash`/the MCP form-bind/the bad-URL
  caches) writes atomically and serialises on a store lock, so a reader never sees a
  truncated credential store and two concurrent edits cannot lose an update. Reads
  stay lock-free.
- **Manager trust gate** (0.8.0). The manager-API applies the same in-app trust gate
  as the processor, so client-supplied `X-Remote-*` identity headers are ignored
  unless the auth wrapper vouched for them - a backstop for an edge that fails to
  strip them (guarantee test `t/lint/13`, adversarial test
  `t/unit/manager/39-forged-identity.t`).
- **Backup-restore control-tree exclusion** (0.8.0). Backup restore excludes the
  `lazysite/` control tree on extraction, so a crafted content tarball cannot
  overwrite the auth/config namespace to escalate - defence-in-depth on top of the
  create-time exclude and the full-backup restore refusal.

---

# Part XIII - Why it is built this way

The recurring design principles, drawn from the feature-request record:

- **One enforced core, many thin transports.** Every front-end translates; nothing
  re-implements policy. This is the reason a third or fourth surface is cheap and
  consistent, and it is the explicit justification for the modular refactor (SM079)
  that made the MCP connector a thin layer.
- **Control by function, not account type.** There is no "bot account" - a partner
  is a user with capabilities, a scope, and ACLs. Capabilities grew from *real*
  needs (e.g. `manage_content` appeared when a partner needed themes-but-not-content).
- **Drafts, live, and backups are the same object** distinguished by a pointer - so
  "roll back a theme" is just "activate a backup", no new verbs.
- **Reference, don't read, for secrets** - agents operate on credentials they must
  never see (`bind_form`).
- **Safe by default, no mode to remember** - e.g. the overlay install narrowed a
  dangerous delete instead of adding an `--overlay` flag that could be forgotten;
  auto-index is dev-only so production can never accidentally list files.
- **The AI client is a fuzzer for the whole stack** - live partner sessions drove the
  ergonomics roadmap and surfaced latent processor bugs (block-Markdown in boxes,
  multi-word `select:`, the UTF-8 double-encode) that ordinary use had routed around.
- **Permanent decisions, not just deferrals** - the specs record *why* alternatives
  were rejected (Digest auth, `mod_dav_fs`, admin-chosen passwords, dead-property
  stores), so a future revisit must overturn a reason rather than rediscover it.

---

# Part XIV - Version history (feature timeline)

Newest first; releases are git tags.

- **0.17.24** (2026-12-31, edge) - **A form's token is bound to its form and
  page, and a visitor's AI lists a form's fields.** A visitor's AI can list a
  listed form's fields before it submits: name, label and choices from the
  page, and the limits the form handler enforces when the form's rules file
  agrees with the page (SM1662). A form's time token is bound to its form and
  its page, so a token from one page is refused for another form (SM1673). The
  form handler is on when its extension is listed; the installer lists it once
  on install and upgrade, and a removed line switches the site's forms off
  (SM1673). The redirect after a form post goes only to a path on the site
  (SM1676). The manager offers the address profiles as a list wherever a
  setting names one, and an extension can declare a field of that type
  (SM1677). The manager's Config page and config-set set the public tools
  switch (mcp_public) and its four hourly limits, gated and audited as the MCP
  switch is (SM1686). The container's supervisor sees a change to sites.conf
  made in the same clock tick its last reconcile began in (SM1611).
- **0.17.23** (2026-12-28, edge) - **A site can offer public tools to a
  visitor's AI, behind a switch that is off.** An extension can declare a tool
  public, and with mcp_public on a caller with no account may list and call
  those tools, counted by the hour for each address and for the site (SM1662).
  The new publictools extension gives five read tools (search, read a page,
  list and read tables, the site) and one that submits a form the operator has
  listed (SM1662). An OAuth token carries a scope that is stored and checked at
  the MCP door, and client registration is bounded (SM1662). A client name with
  an accented letter no longer empties the OAuth store (SM1674). Search lists a
  page behind a payment by its title, subtitle and date and shows none of its
  text (SM1672). The robots block carries a Content-Signal line, which always
  says search=yes (SM1645). A page's Markdown source returns its date and
  author (SM1665). An upgrade replaces a registry template left at an earlier
  release's text (SM1671).
- **0.17.22** (2026-12-27, edge) - **The account editor is its own page, a site
  sets its position on AI readers, and the visitor statistics answer in bounded
  time.** The manager's account editor is a page of its own at /manager/user,
  the Users page finds one account without paging and moves forward through the
  accounts, and a delegate moves a sub-account only within its own sub-tree
  (SM1637, SM1646, SM1653, SM1656). A new robots extension writes robots.txt
  from a site's position on AI training crawlers, AI search indexers and agent
  fetchers (SM1645). The generated sitemap carries a lastmod for each page, and
  llms.txt shows a page's date and author, dated pages first (SM1665).
  llms.txt, the sitemap and both feeds write a page's title, description and
  address cleaned or escaped, so a bracket, an ampersand or a space in a title
  or a file name no longer breaks a link or gives XML that does not parse
  (SM1669). The visitor statistics answer in bounded time on a large log
  (SM1643). A failed sign-in names the way to set a password, and a reset for
  an account with no email is told to the operator (SM1659). The front door
  refuses /lazysite/ however the path is spelt (SM1638), a page's address with
  a trailing slash answers 301 (SM1649), and the cached not-found page carries
  no visitor's address (SM1650). The container lays a pool conf for each site
  (SM1629); the installer puts back a page it left aside and its renames,
  unlinks and mkdirs do not follow a planted link (SM1630, SM1632). A refused
  Odoo binding is checked once against the pack as it is now (SM1658). Four
  findings of the register check are closed: two writes refuse a planted link,
  the trailing-slash log line carries no query string, and an extension's
  settings file is compared as a path (SM1668).
- **0.17.21** (2026-12-22, edge) - **Large account imports apply in batches,
  the container is healthy only when every site is served, and the installer's
  writes refuse a planted link.** A large account import applies in batches,
  marked as it starts and audited as it goes (SM1615). The container reports
  healthy only once every listed site is served, and adding a site touches only
  that site (SM1623, SM1611). The installer's content writes refuse a link a
  site user plants (SM1621). A visitor-log read saves its place in bounded
  steps (SM1618). A pooled cache hit is four times cheaper (SM1622). Refactor
  phase 0 reports.
- **0.17.20** (2026-12-20, edge) - **A paid basket is confirmed through the
  service login, and an upgrade keeps the pay page until the engine serves
  it.** The payments hand-off confirms a paid basket through boom 0.63's
  shop.confirm_paid as the service login, so a signed-in customer's basket is
  confirmed too, and service_only_allow is written for the service operations
  (SM1480). An upgrade removes a site's unedited pay page only once the
  installed engine answers /pay without it (SM1590). Ruling 348 is remade from
  the record (SM1158).
- **0.17.19** (2026-12-20, edge) - **A page can show the visitor's own basket,
  and a container site's pool conf no longer fails the install check.** A new
  odoo-basket page source draws the visitor's own basket in the site's layout
  from the cached copy; the render makes no Odoo call and writes nothing, and
  the page is never cached (SM1514). A pool conf laid for a container site no
  longer makes lazysite check fail the site for want of its own engine
  (SM1592). The operator docs name the oom-load and registry timing phases
  (SM1576).
- **0.17.18** (2026-12-19, edge) - **The pay page ships with the payments
  extension, a person's AI can file a structured report over MCP, and an Odoo
  call says where its time went.** The payments extension serves the pay page
  through a new generic site_pages hook, and the starter no longer ships pay.md
  (SM1587). A new AI forms extension lets an approved person's AI fill in a
  declared form over MCP and read the site's replies; the core submit_feedback
  tool and feedback capability are removed (SM1578). The Odoo endpoint's access
  log names the oom-load and registry phases, and the dev server's --pool runs
  warm endpoints (SM1576). The tests run boom 0.65 (SM1588).
- **0.17.17** (2026-12-18, edge) - **A write-only rule no longer covers a
  private-store file, and a newcomer finds the platform, the release and the
  first sign-in.** A private-store file whose only access rule is write-only is
  refused and logged as one with no rule, and lazysite check names it; a read,
  draft or owner-only rule still covers it (n1009, n1014). New
  docs/PLATFORMS.md says where lazysite has run and which release to take; the
  README, the install guide and the Docker guide give a newcomer the download,
  the first sign-in and the steps after it, held by four new lints (SM1580).
  The 0.17.16 CHANGELOG section is whole again after two later landings
  repeated it (n1012).
- **0.17.16** (2026-12-18, edge) - **Dot paths and unruled private-store files
  are not served, a theme says its layout comes first, and uploads use a
  private working folder.** A path with any segment starting with a dot is the
  site's 404 (/.well-known/ still served), and a private-store file no access
  rule covers is refused and logged, with lazysite check naming it (SM1583). A
  theme refused for a missing layout says what to do, and the Appearance page
  offers to install the layout and then the theme (SM1582). Theme and layout
  uploads work in a new private folder under TMPDIR, also behind a symbolic
  link as on macOS (SM1577). An immediate Odoo write is one request where oomd
  offers run-apply (SM1581). A dated plan may name files not yet built (n1007,
  tests only).
- **0.17.15** (2026-12-17, edge) - **A stable cut takes the nightly's tier
  passes, and a remote run is done when the waiter says so.** Release tooling
  only. A stable or certified build first checks that the nightly has passed
  every soak and packaging test on a version between the previous stable
  release and the gated commit, and is refused if not (n1005). The scripts that
  run work on the build machine read the waiter's own answer to know a run has
  ended, and name a waiter that fails (SM1585). No product code changes.
- **0.17.14** (2026-12-17, edge) - **A shop basket before and after a contact,
  a shop read cache, and a kept page served while it renders again.** A
  visitor's basket is held on the site before a contact and becomes an Odoo
  quotation at checkout, with a JSON call, a browser helper and a no-script
  path (SM1480, SM1514). Shop reads a binding names a class for are cached
  briefly, and stock is shown as a status from the site's own map, never a
  count (SM1513). A page with a ttl: whose copy has lapsed is served at once
  while one request renders it again, and a render whose data read failed no
  longer replaces the good copy (SM1559). Payments gain a manager page, a
  hand-off at the webhook and a stock re-check when a guest's payment is
  recorded (SM1158, SM1480). The docker image serves a site with the compose
  file's four capabilities (SM1547).
- **0.17.13** (2026-12-04, edge) - **A full restore gives its directories their
  declared modes under any umask, and a WebDAV upload ends promptly when the
  web server times it out.** A full restore (install.pl --restore-full) gives
  the directories it creates their declared modes and the site's group whatever
  the umask, so a restore under umask 022 is writable by the site, as a fresh
  install is (n977). A SIGTERM that lands just before a WebDAV upload reads its
  next block of the body now always ends the CGI and removes its temp file
  (n979). The test suite passes under any umask and whatever the test user is
  called (n977, n978).
- **0.17.12** (2026-12-04, edge) - **The debs take a Hestia host over from the
  tarball and switch a domain on and off, every site's pool runs with CPU and
  memory limits, and each site in the shared container runs as its own user.**
  The deb's Hestia tools reach parity with the tarball deploy and take a
  tarball Hestia host over without interrupting it; deploy and remove are a
  repeatable on/off pair for a domain, and removing the deb names the one
  command back to the tarball (SM1540, proved on a real Hestia 1.10.10 host).
  Every site's pool runs with low CPU and memory limits and no swap, and
  lazysite check says when systemd restarted a pool (SM1512 R2). Each site in
  the shared container runs as its own Unix user (SM1361 R1). A form can check
  that an email address can be delivered to (SM1535), and a new form
  quarantines a sender at the site's own domain (SM1536).
- **0.17.11** (2026-12-01, edge) - **Every dynamic request on a pooled Hestia
  site goes through the pool, a site takes a card payment for an Odoo
  quotation, and the shared container starts a site on its first request.** On
  a pooled Hestia site the form handler, manager API, MCP and WebDAV run in the
  pool as the site user; Apache runs no CGI (SM1534). A site takes a card
  payment for an Odoo quotation and hands it to Odoo through OOM 0.48 (SM1158
  S5-S7). The shared container starts a site on its first request and stops it
  after 15 minutes idle (SM1477). The Odoo endpoint says when it could not
  check the site session (SM1532). An orphaned template domain no longer fails
  the rollout (SM1537). The Backups page lists site packages for a
  manage_domains account, and the URL remapper page renders (edge 0.17.10 R1,
  R4).
- **0.17.10** (2026-11-30, edge) - **A pool stops in bounded time, lists page,
  a page with a non-ASCII letter is sent as UTF-8 under the pool, and the dev
  server can run on a pool.** A pool stops in bounded time (SM1530). Every list
  that grows pages, with one cursor contract across the manager, the control
  API and the connector tools (SM1361). Under the pool a page with a non-ASCII
  letter below U+0100 is sent as UTF-8 (n929). A paid event is never lost
  between its marker and its apply (SM1531). The dev server can run a site on a
  pool with --pool (SM1529). A static file versioned by its own hash is kept a
  year (SM1533). The manager gains a URL remapper page, and Backups downloads a
  site package by its own action (SM1525). lazysite check no longer warns on
  the pooled store layout (n925).
- **0.17.9** (2026-11-30, edge) - **The Hestia pool runs as the site's own
  user, a chooser accepts only what it offered, one site-wide spam list, and a
  folder with a space can be opened.** On Hestia the pool runs as the site's
  own user and keeps www-data as its one supplementary group; the store writers
  narrow the umask so a submission is 0660; lazysite check names a store owned
  by www-data and --fix hands it to the site user (SM1518, rulings 310, 311,
  313). A select, radio or checklist field accepts only a value its form
  offered (SM1526). One site-wide spam keyword list, a per-form opt-out and a
  manager editor (SM1527). A form delete takes its submissions lock too
  (SM1523). A folder with a space can be made and opened, a confined account's
  page load is no longer refused, and a refusal says why (SM1528). A stale
  registry request sends the copy it judged stale (SM1522); stats --describe
  answers without a lib beside it (SM1524).
- **0.17.8** (2026-11-29, edge) - **Store files the pool writes are private to
  the site, statics on a site with rules are served at pool speed, and whoami
  no longer spikes after a quiet minute.** Files the pool writes into the auth
  and forms stores are 0660 or narrower, the submissions directory is 2770, and
  lazysite check names and repairs a store file or directory others can reach
  (SM1518). On a site with access rules, a static file asked for without a
  session cookie is decided and served by the pool instead of a per-request CGI
  (SM1519). The extension list is kept until an extension changes, not rebuilt
  every 60 seconds, and whoami reads it once (SM1520).
- **0.17.7** (2026-11-28, edge) - **A pooled site's rebuild renders every vhost
  file, its log lines name the page, a form delete takes its files with it, and
  a quick backup is no longer refused.** A pooled Hestia site's vhost rebuild
  renders the nginx files as well as Apache's, and the deploy and the updater
  share one definition of a stale vhost (SM1510). Engine log lines on a pooled
  site name the page instead of "-" (SM1511). Deleting a form removes its rules
  file and an empty submissions file and names what it keeps; lazysite check
  names orphans (SM1509). A full backup that finished before its request looked
  is reported started, not refused and deleted (SM1517). The counters baseline
  is measured in a clean clone, and the processor's Timing lookup stops at its
  first match (SM1508).
- **0.17.6** (2026-11-28, edge) - **The pool template routes pages to the pool,
  the deploy proves it through Apache, and the doors say no-store.** The
  lazysite-fcgi vhost sends every page that maps to no file to the pool with a
  rewrite; FallbackResource alone never reached it, so a pooled site answered
  Apache's stock 403 and 404. The deploy asks Apache for / before it reports a
  site on the pool, and rebuilds an already-pooled site's vhost from the new
  template. The pool no longer writes INFO lines into the site's error log. The
  manager API, control API and MCP send Cache-Control: no-store, private on
  every answer (SM1499 follow-up 2).
- **0.17.5** (2026-11-28, edge) - **The Hestia deploy's pool probe asks a real
  request, so a site goes on the pool.** The tarball Hestia deploy's pool check
  sends a real HEAD / request through the pool instead of a FastCGI management
  record the pool never answers, so a site on lazysite-app is switched to the
  pool as 0.17.4 intended (SM1499 follow-up). An edge fix can be gated on its
  diff, as a stable patch is (ruling 297).
- **0.17.4** (2026-11-28, edge) - **The pool by default on Hestia, a page that
  answers 304 and is sent compressed, and a lighter manager API.** A tarball
  Hestia deploy puts every site on the lazysite-app template on the FastCGI
  pool, with a per-site opt-out (SM1499). An anonymous page carries an ETag and
  Last-Modified, answers 304 without being read or rendered, and is sent gzip
  to a client that takes it; a versioned static is kept for a year (SM1498).
  The manager, control API and MCP read account settings in their own process
  and compile only what an action needs, about halving a call's CPU (SM1497).
  The performance gate checks counters (SM1496) and a long coverage group runs
  as parts (SM1449 R2).
- **0.17.3** (2026-11-27, edge) - **A payments extension, forms with sections
  and a confirmed opt-in, a site per instance, and a refused sign-in that names
  its cause.** A payments extension ships in lazysite-common, off by default
  (SM1158 S0-S4): the settings, the secrets, the Stripe client, the record and
  the page endpoint. Forms gain a hidden field (SM1469), sections (SM923), a
  confirmed opt-in (SM761) and Markdown mail templates (SM762). Navigation
  items can be shown to named viewers and named navs placed anywhere (SM688).
  Search results are rendered on the server (SM414). An agent can add bad-URL
  patterns and read the blocks (SM1445). A site's stores belong to its own
  group (SM1461), and lazysite-sites creates a site from a brief and moves one
  to a domain (SM1361). A refused provider sign-in names its cause (SM1459),
  the deploy says only what it did (SM1457, SM1478), and a stable patch is
  built from its branch (SM1475).
- **0.17.2** (2026-11-17, stable) - **A binary upload over WebDAV writes no
  warnings.** A binary upload over WebDAV writes nothing to the error log
  (SM1473): a PUT ran the page checks on every file through a UTF-8 decode, so
  an image, PDF or archive was decoded twice and warned once per bad byte,
  filling the web server's error log. Only a page, a form config and a nav file
  are read now, and none warns.
- **0.17.1** (2026-11-16, stable) - **The bad-URL blocker counts probes behind
  Apache.** The bad-URL blocker counts a probe on a site behind Apache
  (SM1455): the auth wrapper reads the request's path from REQUEST_URI when
  Apache sets no REDIRECT_URL, so a scanner on /wp-login.php or a credential
  file is counted and blocked at the threshold as it is behind nginx. A stable
  patch gates on its diff from the last stable release (SM1454).
- **0.17.0** (2026-11-15, stable) - **The stable release of the 0.16 line, with
  an unfinished backup named and a full backup that runs detached.** the
  0.16.12 beta as the new stable, replacing 0.16.0, with only the fixes of the
  beta field passes: an unfinished backup is never listed as a backup or
  restored, and a full backup runs detached from its request, one at a time,
  with its outcome shown on the Backups page (SM1446); a refusal names the user
  who owns the files the command reads, and lazysite check says ok only about
  what it read (SM1447); the bad-URL blocker counts probes for credential files
  (SM1444); the restore rehearsal rerun on the shipped 0.16.12 tarball
  (SM1443). It carries everything since 0.16.0: 0.16.1 to 0.16.12
- **0.16.12** (2026-11-11, beta) - **A full restore gives a site that serves,
  and a refusal names the user to run as.** install.pl --restore-full lays the
  engine from the release, applies the serving group and modes, writes the
  install state and ends on the health check; it takes --cgibin and
  --serving-group, and refuses before anything is changed when the engine
  cannot be laid or the backup's lazysite/, auth/ or forms/ is a symlink
  (SM1439); a refusal names the user to run as, and lazysite check says ok only
  about what it read (SM1440)
- **0.16.11** (2026-11-11, beta) - **Address profiles are chosen from those
  that exist, the signed-in marker clears on a dead session, and the check
  names what it could not read.** a rule, a group's address limit or a page's
  addresses: that names a missing address profile is refused at every door, and
  a profile a rule names cannot be deleted (SM1435); a public page clears the
  signed-in marker a dead session left (SM1430); lazysite check names the paths
  it could not read, its /docs shadow check covers every domain, and --fix and
  repair say what they did (SM1437)
- **0.16.10** (2026-11-10, edge) - **A new Hestia site is one command, the
  container image carries git, a manager cannot widen an OpenID Connect group
  map, and the compliance records cover the release.** a new Hestia site is one
  command, the first operator included, and --all merges the registry with
  Hestia's list (SM1427); the container image carries git and the move from the
  0.16.1 recipe is written out (SM1423); a manager who is not the operator
  cannot point a new OpenID Connect map entry at a capability group (SM1422); a
  renewed session sets the signed-in marker again (SM1425, SM1426); lazysite
  repair runs without a shell and the deploy checks USER and DOMAIN (SM1429)
- **0.16.9** (2026-11-10, edge) - **A broken store refuses and is made fixable,
  Odoo's sign-in becomes an identity provider, OpenID Connect and passkeys
  arrive, and one container serves many sites.** an extension declares an
  identity provider, the Odoo site sign-in is the first, and its endpoint,
  services, checks, manager page and secrets are its declaration (SM1369 X4,
  X5, X6); Odoo is its own package, lazysite-odoo (SM1369 X7); a person signs
  in through an outside OpenID Connect provider, with its groups (SM1351), or
  with a passkey (SM1352); notices go by web push and by webhook (SM1363); a
  table reads its rows from another system's API (SM1364); a damaged store or a
  broken setting refuses and is made fixable (SM1417, SM297); the FastCGI pool
  runs the site's own engine (SM1416); one container serves many sites on a
  read-only engine (SM1361); the XMPP notice account is a usable contact
  (SM1418)
- **0.16.8** (2026-11-08, edge) - **Odoo's actions, sources and assets become
  the extension's own, a form mails only whom a notify handler names, and a row
  keeps its history with undo.** Odoo's actions, capabilities, page sources,
  handler type, helper and sign-in component are declared by the extension and
  reach core from the index, with manage_odoo its own capability (SM1369 X2,
  X3, X5's asset part); the offline kit is an extension, app-offline (SM1396);
  owner_contact is retired and a notify handler's recipients may name a group
  (SM1412, SM1413); a page is copied, changed and published over itself
  (SM1354); a row is switched on or off, built by a wizard, and kept in a
  history with undo (SM1355); a table may be a schedule, and a row may show
  between two dates (SM1356); every public page is in the sitemap and llms.txt,
  with JSON-LD from a table's mapping (SM1357); a member saves content over
  their own session with write_content (SM1414); an anonymous public write
  binding keeps no join (SM1395)
- **0.16.7** (2026-11-07, edge) - **Odoo's modules move into the extension's
  own lib, a stale Odoo session is renewed, and a group is deleted on every
  door.** Odoo's modules load from the extension's payload lib, the same code
  from one place, with a stale copy refused by name (SM1369 X7 part one); a
  site session the Odoo sign-in minted and left idle is renewed on the way to
  the page instead of refused (SM1381); a group is deleted over the control
  API, MCP and the Groups page once nothing uses it (SM1387); the session
  cookie is a stated external contract, and one signed value means one thing
  (SM1383, SM1390); the agent roles and the shipped bundles reach a site the
  seeded mark never reached (SM1393); a form's own conf opens in the editor and
  over MCP to manage_forms (SM1392); a theme is deleted by its path under any
  layout (SM1385); live data is a documented, measured recipe (SM1382)
- **0.16.6** (2026-11-07, edge) - **The primary site's content leaves out the
  other domains, agents hold roles, and extensions can declare hooks.** the
  primary's content, granted or unbound, leaves out every other domain's
  folder, and a listing leaves them out too (SM1372); agent accounts hold
  roles, and manage_forms reaches a form's own config on every door (SM1371); a
  token follows its account's grant (SM1370); an extension's hooks are found in
  an index and loaded from its own lib, with no hook kind live yet (SM1369 X0,
  X1); a form can mail its owner and answer the submitter (SM1362); the data
  endpoint and data-rows refuse a parameter they do not read (SM1377); an
  extension's settings read answers only its own keys (SM1373)
- **0.16.5** (2026-11-06, edge) - **Address lists become address profiles, a
  theme's copies follow its source, and protected folders may keep a history.**
  address profiles, allowed or denied by the rule that names them, and the
  upgrade converts each site's lists and template calls (SM1343-SM1345); a
  theme's served copies follow every write to its source and are refused to
  every writer (SM1335, SM1336, SM1339); a protected folder may keep a history
  and a site may audit agents' reads, both opt-in (SM1324, SM1325); a domain
  grant adds and the primary can be granted, a group can pin (SM1332-SM1334);
  the bad-URL blocker spares real files and exempt addresses (SM1321); /login
  asks the server (SM1322); write_file names the version it replaces (SM1327)
- **0.16.4** (2026-11-06, edge) - **Plugins become extensions, on disk, in
  lazysite.conf, in the manager and on the wire.** the extensions directory
  beside the docroot is extensions/, and a site's lazysite.conf lists the
  enabled ones under extensions: as extensions/<file>.pl; the upgrade moves
  each site in place once (extensions-rename) and says what it did; the manager
  pages are /manager/extensions and /manager/extension-config; the old action
  spelling and parameters are refused naming the new ones, and the response
  keys are extensions and capability_extension (SM1142, ruling 95)
- **0.16.3** (2026-11-06, edge) - **A confined agent stays in its scope, a rule
  inside another cannot widen it, and the /docs manual is the engine's.** a
  confined MCP grant lists, searches and audits only its scope (SM1308, SM1311,
  SM1312); a rule inside a protected area may narrow it, and only the operator
  or the area's owner may widen it, with lazysite check naming the older ones
  (SM1309, SM1313); the /docs manual is served by the engine and new sites
  arrive without starter pages, with lazysite starter to clear them
  (SM1284-SM1286); an Odoo write whose answer never came is read back, settled
  or dismissed (SM1275-SM1279); a ready-made /odoo-signin page (SM1295,
  SM1299); a site ceiling on page-asked browser features (SM1294); MCP
  install_theme and theme preview (SM1290, SM1291); a security release is cut
  on stable and the deploy hook forces it itself (SM1314, SM1315)
- **0.16.2** (2026-10-23, edge) - **A security release: a theme archive cannot
  plant a link in the served asset mirror.** the manager's theme upload refuses
  a symbolic link, a server-run file type and an oversized archive before
  extracting anything (SM1303); lazysite check names every symbolic link in the
  served asset mirror, and repair counts it as needing a human (SM1304);
  release.sh cuts a release marked security-critical (SM1305), and the Hestia
  updater takes it to every site with --force-security (SM1307)
- **0.16.1** (2026-10-23, edge) - **The first batch on the 0.16 line: a moved
  draft stays a draft, and maintenance mode.** a page drafted through its stem
  rule stays a draft when it moves (SM1257); a site can be put into maintenance
  (SM1118); the visitor log names the signed-in account (SM1219); the Odoo
  endpoint runs warm-forked (SM1226), takes an idempotency key, declared sizes
  and report downloads (SM1223-SM1225), on OOM 0.42 (SM1247, SM1248); a Docker
  Compose package (SM1233); the Hestia rollout names what has not moved and
  rebuilds only the exposed sites (SM1238, SM1265)
- **0.16.0** (2026-10-22, stable) - **The stable release of the 0.15 line.**
  the 0.15.16 beta's code (0.15.15's) as the new stable, replacing 0.14.4:
  identity decided once in the pool worker (SM1181), proxies and the visitor's
  address believed only from a listed front end (SM1129-SM1196), access by
  address (SM1134), a pool worker that forgets each visitor (SM1169), raw pages
  that stay downgraded (SM1213), the Odoo extension with oomd and OOM 0.38
  (SM747, SM1164, SM1216), an installed app that opens offline (SM1197)
- **0.15.16** (2026-10-20, beta) - **0.15.15 promoted to beta.** the 0.15.15
  stable candidate, unchanged, on the beta channel after a clean walk (V1-V9
  PASS, 20 October 2026): the raw-page downgrade and empty front-matter keys
  (SM1213), empty app settings (SM1209), app installs that keep the others
  answering (SM1211), a write with no answer is "not known" (SM1218), OOM 0.38
  (SM1216, SM1217)
- **0.15.15** (2026-10-20, edge) - **The stable candidate: raw pages stay
  downgraded, and an empty setting is empty.** an empty front-matter key no
  longer reads the next line and a quoted or next-line api/raw/content_type no
  longer serves a raw page as text/html (SM1213); an empty app setting no
  longer blocks the others (SM1209); installing an app keeps the others
  answering (SM1211); a write with no answer is "not known" (SM1218); OOM 0.38
  (SM1216, SM1217); the Stats page shows app page refreshes (SM1212)
- **0.15.14** (2026-10-20, edge) - **The deploy says what the final check
  found.** a Hestia deploy no longer reports the install-time health check as a
  finding when its own repair then makes the site pass (SM1205); vendoring OOM
  leaves the snapshot group-writable (SM1206); a pack's custom change through
  oomd is held by a test (SM1207); the fleet test no longer races (SM1208)
- **0.15.13** (2026-10-20, edge) - **An installed app opens with no
  connection.** an installed app keeps chosen pages for offline use and an
  update can wait for the page (SM1197); the app's own page fetch is not
  counted as a visit (SM1203); a group rule that cannot be read no longer says
  "sign in" (SM1201); the per-host override list holds only its keys (SM1200);
  OOM 0.36 vendored, and a rows check that loads no registry (SM1185, SM1198)
- **0.15.12** (2026-10-20, edge) - **Who a request is, decided once, in the
  worker.** on the one-rule pool templates a signed-in page and the manager API
  run in the pool worker from one identity decision, held as a value, with no
  auth wrapper program per request; two forged-FastCGI-parameter gaps closed;
  the dev server runs the self-verifying endpoints direct (SM1181)
- **0.15.11** (2026-10-19, edge) - **A visitor's address can be trusted again,
  and the tools say what they could not do.** Hestia's lazysite templates
  follow the release, and an old front end with a trusted proxy fails the
  rollout (SM1196, SM1194); address rules that cannot work are refused
  (SM1189); a cached page no longer carries the first visitor's query (SM1190);
  the manager says when every visitor is the proxy (SM1192); app settings in
  the Config page (SM1191); a failed Odoo apply and a usage refusal say why
  (SM1193, SM1186); check --fix says when a change did not take (SM1195)
- **0.15.10** (2026-10-19, edge) - **Odoo apps that sign in, scan and attach,
  and a pool that forgets each visitor.** The Odoo login can be the site
  sign-in (SM1160); a binding takes a file (SM1162) and a list of rows
  (SM1166); reads have room for a scanner (SM1173); the Odoo extension can run
  a resident OOM, oomd (SM1164), and calls it without loading OOM (SM1180);
  sign-in, pages and groups can be limited by address (SM1159, SM1138-SM1141);
  a site installs as an app (SM1155); a pooled worker no longer carries one
  visitor's data to the next (SM1169)
- **0.15.9** (2026-10-17, edge) - **Mail sends from a real address, and video
  plays everywhere.** Form SMTP has a From address, defaulting to no-reply at
  the site's host (SM1109); a blank password keeps the stored one (SM1108);
  video, audio and captions are served as media and answer byte ranges (SM1112,
  SM1113); an operator can retry an outbox entry now (SM1107); a rate-limited
  visitor is told so (SM1115)
- **0.15.8** (2026-10-16, edge) - **Mark all read is kept, and the site has one
  address.** Mark all read and Dismiss are kept, or the bell says they were not
  (SM1100); the Site URL field fills in the address the page is open at
  (SM1101), and it is the one address links use (SM1102)
- **0.15.7** (2026-10-16, edge) - **A folder delete deletes, and a signed-out
  visit is not an event.** A WebDAV folder DELETE checks every member and
  removes the folder everywhere, or refuses naming why (SM1092); a deleted
  notify rule takes its queue (SM1093); a submission shows each field as a name
  and a value, and the bell is the one indicator (SM1096, SM1097); the auth
  wrapper logs a request's cookie state at DEBUG and honours log_level (SM1099)
- **0.15.6** (2026-10-16, edge) - **An operator can add an operator, and a
  refused switch says why.** An operator may add someone to the operator group
  (SM1086); a refused extension toggle says why under its own row (SM1084); an
  extension config field shows its note as an info mark (SM1085)
- **0.15.5** (2026-10-16, edge) - **A signed-in account reaches only what its
  grants allow.** The manager's cookie door needs the manager (ui), and a
  content write needs manage_content (SM1057); manage_users is user management
  and the operator is the operator group (SM991); a file's and a table's rule
  bind every holder (SM979, SM982); a removed account's session ends with it
  (SM1070); a member has an account page, /account, with self-enrolled 2FA
  (SM1043, SM1042); a partner lists and creates groups, binds domain handlers
  and stages accounts for the operator (SM1050-SM1053); a write-only rule
  leaves a page cacheable (SM1068); a page reaches Odoo, as the connection user
  or a signed-in person (SM747)
- **0.15.4** (2026-10-11, edge) - **A confined caller writes only what its own
  domains serve.** Themes, layouts, forms, briefs and safety exports follow
  domain confinement (SM976); a page binds the form the processor renders, and
  a confined caller binds no form it does not reach; a page must be valid UTF-8
  and one bad page no longer stops the site; PDFs are made only of pages the
  caller may read (SM978); downloads end at their Content-Length and are
  audited; create_form and copy_file never replace a page (SM977)
- **0.15.3** (2026-10-09, edge) - **A confined caller reaches only its own
  domains.** Domain confinement on every surface (SM975, SM976); pooled workers
  re-read the ACL store (SM973); stats days are UTC days (SM974); reflected and
  data values stay inert (SM964-SM969, SM869); reads are not audited unless
  they fail (SM943); the manager bell, submissions menu and approvals
  (SM951-SM963, SM857, SM858); the processor is split into parts (SM944 S1-S20)
- **0.15.2** (2026-10-06, edge) - **An install says whether the site works,
  the bell can be acted on, and a submission is shown as it was typed.**
  Provision ends by running the health check and exits non-zero when the site
  is not serviceable; everything it creates takes the docroot's group, and
  `check --fix` may correct a mode the installer itself left (SM933). The bell
  has per-notice read state, "Mark all read" and Dismiss, and a submission
  notice links to the one submission it announces; the Handlers page says where
  each form's notice goes and can set the form's `notify:` (SM938). Submissions
  holding a non-ASCII character are shown rather than counted malformed (SM904).
  Also: server-side field rules (SM934), a rolling-hour rate limit (SM935), ACLs
  that do not outlive what they governed (SM936), `--no-starter` (SM939), a
  visitor report on counting basis 4 (SM941), JSON-LD from a layout (SM824),
  newest-first bounded feeds (SM942), and the release gate split from the build.
- **0.15.1** (2026-09-30, edge) - **A file that will not open stops reading as
  one with nothing in it, and a row's controls stay with the row.** The
  store-reader rule reaches every reader that names a store, and two of the
  twelve repaired were losing data (SM917); an agent can read the bell (SM918);
  a submission sent to a service says so (SM579); a notice can reach a named
  person by mail (SM485); a domain can be a second name for an existing site
  (SM217); the perf gate stops measuring the clock (SM916).
- **0.15.0** (2026-09-28, edge) - **An unreadable store stops speaking for the
  site, and one table decides.** An unreadable auth store or audit trail is
  reported as such rather than as empty (SM906, SM907); the capability table
  that decides is the one that is published (SM662); an uploaded file can reach
  a service and a form can ask for the camera (SM905); a pull no longer
  publishes into a protected folder (SM881).
- **0.14.4** (2026-09-22, stable) - **An include stays inside its section, and
  a cut can complete on this host.** An include no longer lifts governed content
  into a public page (SM898); the coverage gate stops exhausting inodes (SM896)
  and names its own failures (SM895).
- **0.14.3** (2026-09-21, stable) - **Installing a site is a verb the operator
  chooses.** Install, upgrade and reinstall are three commands (SM892); page
  validation is an engine capability that exits non-zero on a broken page
  (SM887); included partials refresh the pages that include them and work in
  protected sections (SM888).
- **0.14.2** (2026-09-15, **STABLE**) - **Two ways a site could keep serving
  the build it no longer runs.** 0.14.1 restarted the workers, and the field
  then measured what that did not reach: ten sites answering a fresh,
  uncacheable 404 as 0.14.1 while still serving home pages rendered by 0.14.0
  or 0.13.15, five of them two releases behind on the page a visitor lands on.
  **A render now depends on the engine that produced it** (SM886), as it
  already depended on its source, the conf, the nav and its section indexes -
  one line in the shared freshness check, which is why it reaches both cache
  slots where SM413's 0.10.18 sweep reached only one (it walks
  `lazysite/cache/`, and the primary host's render is the sibling `.html`
  beside the `.md`). Nothing is deleted; each page re-renders once on next
  request. **And `lazysite upgrade` now restarts the site it upgraded**
  (N142A) - 0.14.1's headline fix had landed in the Hestia deploy script,
  which INSTALL-RUNBOOK marks superseded, so the path a modern site actually
  takes called no `systemctl` at all. Also: a failed backup can no longer
  leave a 20-byte tarball in the listing that restores nothing (SM885 - `tar
  czf` forks gzip, and the orphaned compressor recreated the name the refusal
  had just removed).

- **0.14.1** (2026-09-14, **STABLE**) - **The first patch after stable, and
  two surfaces telling the truth about the wrong thing.** A site reporting a
  version honestly while running older code, and a group card reporting a
  capability set honestly while omitting everything the group inherits. The
  upgrade restarts what holds the old engine between requests; the Groups page
  shows inherited grants and names the group each capability comes from, so
  `ai-agent` can be read for what it actually grants. Plus a form field length
  refusal that names the field, and the SM852 gated-write rows that reproduced.

- **0.14.0** (2026-09-13, **STABLE**) - **The first stable of the 0.13 line's
  work, and the release that takes 20+ sites off 0.12.1.** No new capability -
  everything in it is a fix, and the minor bump marks where this line becomes
  the stable answer rather than anything being added. The first cut on this line
  with **all four tier-A** manual checks walked in a browser: A3 (apply a site
  package, then undo it) failed on 0.13.15 and passes here, with the prerestore
  snapshot at 5.07 MB against 17.38 MB for the same target - SM874's scoping fix
  visible as a number. A4 carries one clause accepted knowingly: an unknown
  configured principal is kept but not marked. **Tier B, which gates a minor
  bump, is four of five**: B4/B5/B7 pass, B6 failed and is fixed here (SM876 -
  the apply sheet's readiness warning read field names the engine never returns,
  so it could never fire and the green tick was unconditional), and **B8 passes**
  - walked while the build was still cutting, once the operator granted the
  capabilities it needed, with all four channel counts recomputed independently
  from the Groups data and the dormant flag appearing on holders only. The
  shipped 0.14.0 tarball says B8 was not run, which was true when the build
  started; the error is in the conservative direction and the build was allowed
  to finish rather than re-cut. **Tier B is complete.** The 0.12.1 upgrade is
  rehearsed rather than assumed - and has since been performed: 28 sites updated,
  0 failed, 13 of them straight from 0.12.1, with no check failure anywhere.

- **0.13.16** (2026-09-13, **BETA**) - **What the tier-A walk found, and four
  low-risk defects cleared.** The build that exists because a manual check
  failed: 1315S-03, the tier-A ref that gates STABLE, was walked for the first
  time on the 0.13.x line and found that undoing a site-package apply did not
  put the target back. Two defects under it. The apply's safety snapshot was
  taken UNSCOPED on the control API - SM412 built a `root` scope for exactly
  that and fixed it inside the shared layer, which this surface opts out of, so
  the snapshot covered the primary domain's tree instead of the target's. And a
  restore is an overlay that removes nothing, so an apply which ADDS files could
  never be undone by one, while the undo bar promised it put the site back; the
  undo now clears the target first, confined to the archive's own folder and
  refused outright where there is none (SM874). Alongside, the low-risk sweep
  asked for before a stable cut: six refusal kinds that named a status they
  could not reach now answer 404 or 409 rather than 400, with a lint so the next
  one cannot regress silently; `setup-manager`, deleted with no alias, is gone
  from the five places that still named it - including the message a fresh
  install shows its operator; and `account-approve` returns a path in `path`
  rather than a second copy of `url` (SM872). No new capability, and nothing in
  the render path moves.

- **0.13.15** (2026-09-12, **BETA**) - **What the field found in 0.13.14, and two
  installers that spoke for themselves.** The first build promoted to beta. No
  new capability: 0.13.14 with its findings closed. A prefilled form value is
  escaped once - `query_params` values are escaped as they are parsed, because
  they become the `query.*` stash, and the prefill sink escaped them again, so
  every name containing `&`, `<` or an apostrophe displayed as entity text
  (SM868). A claim link with no host says so and names the setting that would
  fix it, and on the API `url` is absolute or absent rather than sometimes
  holding a path; the same block now names the account and group it created
  instead of announcing "Manager account created" (SM863). Asking for the
  submissions of a form that does not exist is 404 rather than an empty store,
  so a renamed form no longer reports that nobody registered (SM870). The
  Hestia first-run stops announcing a bootstrap it cannot perform, and a lint
  checks every shipped installer and README against the dispatcher (SM864). A
  fresh install seeds no account at all - the `manager` entry it used to copy
  from an example file was a passwordless login in an admin group, which is
  what SM659 removed from `setup-sysop` as a hazard (SM865). The Groups page
  shows `Display Name (group-name)` again, because a tooltip cannot be searched,
  copied, or seen on a touch device (SM866). Two of the six cannot execute on an
  upgrade: SM864 and SM865 are fresh-install-only.

- **0.13.14** (2026-09-12, EDGE) - **The page the author wrote, and an answer
  that names what happened.** Seven of the nine items are the same shape: the
  engine did one thing and reported another, with no error anyone could see. The
  post-TT link pass rewrote Markdown syntax anywhere in the rendered page, so
  0.13.13 shipped the Handlers page **dead** - one anchor spliced into a script,
  every panel stuck at *Loading...* - and a lint now renders every manager page
  and parses its scripts (SM853). Nine refusals an agent meets daily carry the
  kind they always meant, so a permission problem and a spelling mistake no
  longer both answer 400 (SM854). MCP reads a form's submissions from the store
  that form is bound to rather than the default path, which had answered
  `total: 0` while naming the wrong file (SM855), and reading submissions on the
  control API takes the form's **name**, with an absent parameter named rather
  than called invalid (SM862). A row written through the data endpoint records
  the account that wrote it - an empty author already means "written
  anonymously", so the row had been claiming something false rather than leaving
  a gap (SM860). A theme name is used as given or refused: copy, rename and
  delete no longer strip characters or fold case, so a copy cannot miss a
  collision with a name already there (SM861). A partner's brief accounts for
  every capability its grant holds, stating the channels it sets apart (SM859).
  For the expo, two additions: a form field can carry a `value:` or a
  `prefill:` from a declared URL parameter, so a code the link already holds is
  not retyped (SM856), and an approved registration carries the address it came
  from, so the person it was created for can fetch their own claim link
  (SM858, partial - approving from the submission itself is still to come).

- **0.13.13** (2026-09-11, EDGE) - **One way to deliver, and every path finds a
  moved engine tree.** A form calls a named handler - email, file, a data-table
  row or a connector - and the timer calls handlers too; who may make one
  depends on where it sends, and the upgrade converts webhooks, `db` handlers and
  inline targets (SM842). A site whose engine tree was moved beside the docroot
  works on every surface: the data store, scheduler, notifications, the file
  surfaces, the front end's ACL guard and the Hestia scripts (SM850). No front end
  serves a page's source, a backup or a key from disk (SM797). Writes into a
  protected section - a form's store, a package apply, a restore, a bundle -
  land where protection put them, and two data losses are closed (SM852). A
  section names its theme once (SM812); a URL remapper answers for a site that
  replaced another on the same hostname (SM802); the audit trail can be switched
  off, answerably (SM222). Control-API refusals carry their HTTP status (SM670),
  `whoami` separates capabilities from the account (SM821), and login rate
  limiting is an extension, on by default (SM798). The Hestia rollout reports
  each site's engine location, vhost template revision and check verdict.

- **0.13.12** (2026-09-10, EDGE) - **Extensions by name, and the paths that
  never asked.** The render path reads the unit registry for the first time, so
  a switched-off data extension stops serving rows on pages rather than only
  refusing in the manager (SM222 L0) - and the visitor log is recorded as still
  open, because a legacy unit cannot be switched off until it is migrated and
  `plugins:` has no way to say "off" for a unit nobody listed. `extensions:` is
  the registry key, and the operator-facing surface says extension in one pass
  (SM817). An upload into a protected folder finds it in the private store where
  protection put it (SM836). The audit record says which action spelling a
  caller used, so the old one can be retired on evidence (SM831), and the
  listing's id is a key the reader accepts (SM832). A refused `.count` answers
  empty instead of a Perl reference (SM833); a theme's stylesheet is cache-keyed
  by the theme rather than the release (SM830); and the Files trigger stays on a
  phone screen in all three manager styles, measured rather than assumed
  (SM834).
- **0.13.11** (2026-09-10, EDGE) - **The controls the field could not find, and
  the escape that was never there.** A db-bound value now escapes where it
  renders, closing an asymmetry that let whoever could write a row control markup
  on every page displaying that table - and a template that was already careful
  is told so rather than left showing `&#39;` (SM786). A per-page `theme:` naming
  a theme that had never been activated linked stylesheets that were never
  written and rendered the page unstyled; every theme a layout carries is
  mirrored now (SM820). A listing row is three columns, so an action group stops
  tracking the width of the text beside it (SM819), and the way into a row
  carries a name, a chevron rather than a plus, and a visible word - after an
  operator reported that a connector could not be deleted when the only route to
  Delete was an unlabelled glyph (SM816). The connector call record is bounded by
  age and says so, and never prunes on delete (SM822). `CLAUDE.md` describes the
  release contract that actually runs rather than one whose entry point was
  deleted two releases ago (SM811). And `extension-*` becomes the name for what
  were called plugins, with `plugin-*` kept and deprecated on the wire (SM817).
- **0.13.10** (2026-09-09, EDGE) - **A credential check stops compiling the
  users tool, and a refusal stops naming the account.** Every authenticated
  request had been spawning an interpreter to compile a three-thousand-line
  command-line tool to answer one question; `Lazysite::Auth::Verify` holds that
  path now and the three CGI callers use it directly, taking a token
  verification from 62.6ms to 0.5ms (SM685). From a non-loopback address a
  passwordless account had answered `403` where an absent user and a wrong
  password both answered `302` - the one response that differed named an
  account that exists and is in the state the engine most discourages; all
  three refusals are now identical, delay included, with the operator's
  explanation moved to the log (SM798). The rest is the residue of two field
  runs: a remedy that depends on who is reading it, the daemon made findable
  and its declared parameter honoured, the connector's row source fixed and its
  page rebuilt in the vocabulary it was given, and an alias that redirected to
  a URL the router does not serve.
- **0.13.9** (2026-09-08, EDGE) - **Two security reviews, and the connector
  surface finished.** The operator gets a Connectors page, a connector can be
  called on a timer, and a page action can send a mapped table row (SM579
  phase 2). Eleven items come from two source-level reviews the field ran: the
  trust source clears every header its readers trust, after a logged-in visitor
  could serve themselves payment-gated content (SM794); the canonical serve and
  DAV exclude the engine tree on the resolved path, not the request string
  (SM795); the connector no longer follows a redirect with the operator's
  credential attached (SM790); and the daemon's run record, start-time parse,
  supervisor lock and provisioning guards (SM787-SM789, SM791). Beside them:
  every store reader covered by a catalogue rather than by memory (SM770), a
  missing parameter named as missing from the declarations (SM773), the display
  name wherever a login is handed back (SM778), a settings store that could not
  be read is not overwritten (SM785), the manager index landing where sign-in
  does (SM775), and an empty roster no longer printed for a store nobody could
  read (SM800).
- **0.13.8** (2026-09-08, EDGE) - **What the field asked for.** The data
  plugin stamps what it reserves - `created_at`, `updated_at` and now
  `created_by`, `updated_by`, from the authenticated actor, refused from
  every writer (SM777, SM780); the capability map says which channel serves
  an action and what the caller is called (SM779); a missing value is not a
  clear and `connector-call` is on every channel's list (SM781); the manager
  manages what it lists - the installer's pre-upgrade archives - and a
  package refusal names the scope rule (SM782); `write_file` warns about
  pages only (SM776).
- **0.13.7** (2026-09-08, EDGE) - **What the first field day found.** Five
  findings from 0.13.6 on edge, built the same day: the connector store
  answers "cannot tell" rather than "no secret" when it cannot be opened,
  and never writes over or calls past it (SM768); every refusal is a row in
  the connector's own record (SM771); backups work on the Hestia layout -
  tar reaches the private store without opening its root-owned parent
  (SM769); a form handler is saved by the schema its plugin declares, so a
  connector handler names its connector (SM772); a start page on a site must
  resolve, when set and at every sign-in (SM774). 131E-05 closed.
- **0.13.6** (2026-09-07, EDGE) - **The installer loads no lib.** 0.13.5's
  deploy died in install.pl on a `require Lazysite::Util`; the installer runs
  from a tarball with no lib in @INC, and the suite lent it one. SM767: the
  retention reader is self-contained again, the installer test strips
  `PERL5LIB`, and a lint holds that install.pl loads no engine module.
- **0.13.5** (2026-09-07, EDGE) - **A site sends through a connector and
  keeps what comes back.** SM579 phase 1: a connector is a credentialed
  destination with declared modes (public opt-in, never the default), caller
  groups, a rate cap and an answer table; who may cause a call is decided
  before anything is sent, every call is audited by connector, trigger, mode
  and data class - never the payload - and a call that never answers is
  `unanswered`. `manage_connectors` configures; the `connector` form handler
  is the public trigger. SM753: one reader for `backup_retention`, default 3,
  settable on the config page. SM765: Status answers while the plugin is off.
  SM766: `starting` while the timer waits; no store reader returns empty in
  silence.
- **0.13.4** (2026-09-06, EDGE) - **The runtime runs as the user the request
  path writes as.** SM760: the deploy had written the panel user while the
  request path runs as `www-data`, and each read the other's `0660` files as
  empty - the store as "holds nothing", the process as "not started". `USER=`
  now follows the request path; the readers refuse an unreadable store by
  name; Status compares the two users and reads a running runtime as running;
  Disable says whether the process stopped. `read_submissions` moves to
  Insight. SM761/SM762 filed as candidates.
- **0.13.3** (2026-09-06, EDGE) - **The runtime reads the switch the Plugin
  Manager writes.** SM759: the supervisor keyed the plugin's enabled state on
  `daemon.pl` while the conf holds `plugins/daemon.pl`, so the runtime had
  read itself as disabled on every site since 0.13.0; the start-page table had
  the same bug. Both name the registry key, a join test enables through the
  real writer, and a lint refuses a bare name. Status names a next step in
  every state short of running and carries the run record. SM758: the Groups
  and Users pages draw actions by category, alphabetised within, from one
  `section =>` per capability in the registry.
- **0.13.2** (2026-09-06, EDGE) - **The runtime reaches a tarball host, a
  timer starts it, and Enable says what is missing.** SM757: the daemon's unit
  ships in the tarball and takes its engine from `ENGINE=`; the Hestia per-site
  deploy, as root, writes the host conf, installs the unit and its timer,
  enables the timer and restarts a running runtime on every deploy and upgrade
  - nothing by hand. The timer starts the service every five minutes while it
  is not running, so a sysop's Enable is picked up without an operator; Enable
  runs Status, which now checks the host conf, the timer and the job account
  and says beside the toggle what is still missing. WebDAV not-found refusals
  carry their detail.
- **0.13.1** (2026-09-05, EDGE) - **The runtime does real work, the theme
  being served is read-only everywhere, and a refusal says what to do.** The
  scheduler carries the maintenance it was built for: an hourly statistics
  rollup (SM343's closed-day rule now runs whether or not anyone opens the Stats
  page) and an hourly sweep of expired sessions, each running as the `run_jobs`
  account and needing exactly the capability the manager charges for the same
  work; `lazysite-hestia-domain add --daemon` provisions the runtime the way
  `--fcgi` provisions the pool. **An eight-dimension review of the service
  before this cut** (`docs/review/0.13.1-daemon/`) found the supervisor's
  restart path inverted - a dying service restarted for ever and reported `on` -
  and SM755 fixed it with the reproduction as the test, plus a lock, orphan
  adoption, a stop deadline and a gate re-read while running. **Copy, edit,
  activate is the only way to change a live theme or layout**: SM749 moves the
  active-artefact rule to the choke point on every write verb and gives the
  workflow its first verb (`copy_theme`); SM756 makes an update to the served
  artefact - a theme upload, a layout install, the asset mirror itself - install
  beside it and switch in with two renames, never a write into the directory
  being rendered. **A refusal carries cause and remedy** (SM750): every
  content-write rule returns a `kind: cause - remedy` line for the trail beside
  the caller's sentence, `Path is blocked` and `Invalid path` are gone, and
  `t/lint/115` holds the shape. Also: a user has a **start page** (SM724 - yours
  to set, or a user manager's; unset lands on the manager with your account
  sheet open); a `tools/list` reduced to introspection says why (SM714);
  `write_data`'s hierarchy under `manage_data` is declared and shown (SM740);
  the package tells systemd its units changed (F8.4); snapshots retire their
  sidecars (SM753); and a test docroot sits one level down (SM754, half).
- **0.13.0** (2026-09-03, EDGE) - **A minor bump because the engine gains
  something it did not have: a supervised process.** Everything before this
  happened inside a request. SM666 phase 1 is a per-instance persistent runtime
  that starts, supervises services in their own child processes and stops,
  carrying a **scheduler** so that maintenance stops attaching itself to
  whichever visitor is unlucky. **It ships disabled and nothing runs when this
  deploys** - two switches must both be on, the systemd unit and the plugin, and
  an instance with either off exits without creating a state directory. That was
  decided for safety and turns out to be what makes it scale: on a host with
  hundreds of sites, what runs is the number that deliberately turned it on. A
  scheduled job runs as a real account holding the new `run_jobs` capability,
  never as `system`, and fails closed in every direction. The other half of the
  release is **three guards that were not where they claimed to be**, and the
  pattern connecting them is worth more than any of them individually: a rule
  enforced in a CALLER protects that caller, while a rule at the choke point
  protects whoever is added next. The manager's save path had gone unguarded for
  four releases because the check lived in one caller of a shared function; a
  capability-ownership lint turned out to be reading one line of each plugin's
  description; and a coverage shortcut's central branch had never run at all.
  Also: constraint failures read as our sentence rather than the driver's, and a
  user's display name finally reaches the page - which is what makes SM709's
  escaping testable for the first time since it shipped.

- **0.12.1** (2026-09-03, STABLE) - **A patch carrying one code change, because
  a count found something the case could not.** The 0.12.0 plan asked how many
  pre-existing pages the template-parse guard would refuse; the field agent
  could not reach a stable site to answer, so the count was run across every
  tree in reach. 495 files carrying `[%`, seven refused - and **five of the
  seven were pages that parse.** The guard strips Markdown code before parsing
  so that an example is not read as a directive, but its indented-code half
  fired on any four-space indent with no idea whether it was inside a
  directive, so the continuation lines of a multi-line `[%# comment %]` were
  dropped along with the closing `%]`; the truncated comment then swallowed the
  directive after it. The page parsed and the renderer served it - only the
  guard's copy failed, and an affected page could not be saved by any supported
  route, **including to remove the construct that was never the problem.** An
  indented line is now a code block only where one may begin, after a blank
  line, which a directive continuation never follows. **False refusals 5 to 0.**
  The lesson under it is about method rather than parsing: the rule and its
  fixtures were correct about the case they were written from, and **the case
  was not the population.**

- **0.12.0** (2026-09-02, STABLE) - **The first stable since 0.11.7, and a minor
  bump rather than a patch because the line between them is not a set of fixes.**
  Six beta cuts in five days, every one tested from outside on a running fleet,
  and the same pattern held each time: **the defects that mattered were invisible
  to a green gate.** A PDF render with no caller at all - eleven sabotage tests
  passing against a function nothing invoked. Theme assets that had never reached
  a domain with its own content root, on every release since the asset mirror
  existed. A write guard present on one stack and absent on the other. A composed
  document that worked only on parts carrying no front matter, because the
  fixtures had described an easier case than the feature itself. And a protective
  refusal that had never executed once in its life. None was found by running the
  tests; all were found by an agent using the software on a real host. So the
  other half of this release is the machinery for noticing: a control declares
  its **impact**, so "red destroys" and "a destructive action confirms" can be
  checked rather than only written down; six **save behaviours** are a contract
  with Domains as the exemplar; the documentation has an **index** so it can be
  discovered without being read; there is a **tier to run before a branch leaves
  your hands**, chosen from timings; the coverage stage stops re-deriving an
  answer it already has; and an **error-string lint** earned by three separate
  leaks now catches the class at its source. One thing is deliberately not fixed
  and **not accepted**: `verify_token_ms` sits at about 1.48x its baseline on a
  quiet host, the cause understood and gated by a work counter, and the timing
  baseline is left un-recaptured because accepting it would make the slower
  number the definition of correct and clear the warning on the way out.
- **0.11.12** (2026-09-02, BETA) - **The composed document works on real pages,
  and the gate learns when not to run.** The previous release made the PDF render
  reachable at all; the field pass found it worked only on parts carrying no
  front matter, which is not what composing a document out of existing pages
  means - a part that is a page has front matter, and several of them killed the
  typesetter. A part behind a read ACL was also reported as missing rather than
  refused, even to a reader authorised to read it, because the existence check
  looked only where a public file lives and ran before the permission check - so
  the refusal that feature exists for had never once fired. **The more useful
  finding was why none of this failed the gate**: the fixtures composed from
  parts with no front matter and passed no resolver, so neither fault could
  appear in them. A fixture that describes an easier case than the real one does
  not fail - it passes, and keeps passing, and makes the suite look like
  coverage. The other two entries answer the question that produced that: what
  should run, and when. The coverage stage - two hours and twenty minutes of a
  two-and-a-half hour cut, and no discovery at all - now skips when every input
  that decides it is byte-identical to a run that passed, which fires on a
  promotion and correctly does not between two real releases. And there is a
  tier to run before a branch leaves your hands, chosen from timings rather than
  taste: four of the 110 lint files account for 65 of 88.8 seconds and the other
  102 run in 14.6 seconds combined, so 93% of the lints cost 16% of the time -
  and measured across this project's history, the lints are where the finds are.
- **0.11.11** (2026-09-02, BETA) - **Refusals that name what the caller can act
  on, a render that was never reachable, and CSS a whole class of domain had
  never received.** Four reports came back from the field saying, in different
  words, that the engine had declined to do something and not said why - a
  blocked upload answering only "Blocked target", a database error returning an
  absolute server path and the driver's own vocabulary, a capability gate naming
  the action but not the capability, a page that would not parse. **In every
  case the reason was already known at the point of refusal and thrown away.**
  Two entries are worse than a poor message. **The PDF render had no caller at
  all**: SM706 shipped the composed-document refusal, the per-part access check
  and the cache, and nothing on any surface invoked them - eleven sabotages
  passing against a function nobody could reach. **And theme assets had never
  reached a domain with its own content root**: such a domain serves
  `/lazysite-assets/` from that root while activation wrote only to the docroot,
  so it has been unstyled since the day it was created, on every release since
  the asset mirror existed. Both were found from outside, by an agent testing
  the running fleet, and neither could have been found by reading the code -
  which is the argument for that testing rather than a remark about it. Also:
  the practice documents move into the repository that ships them, with a guard
  that refuses to publish a client's name, and a generated index so the
  documentation can be discovered without being read.
- **0.11.10** (2026-09-01, BETA) - **The auth variables are escaped where they
  enter the render, and two refusals that say what the caller needs to know.**
  Promoted to beta because the 0.11.9 review round was tested and passed - the
  nested-group lockout proved on a real server with a grant reaching the
  capability only through a parent group, which is the one shape that could
  prove it. **The security fix was found while sizing something else**:
  `query.*` had been escaped at parse time for a long time, while `auth_user`,
  `auth_name`, `auth_email` and `auth_groups` came straight from the
  `X-Remote-*` headers and were escaped nowhere - two families in the same
  stash, documented in the same list, indistinguishable to an author. Found
  doing it: the admin bar concatenated the display name straight into HTML,
  with no template and so no filter to be wrong. The escaping went where the
  render variables are assembled and **not** at the auth boundary, because
  those same values are the input to access control and escaping them there
  would test an escaped value against an unescaped users file - a lockout
  rather than a leak, and invisible to any test whose fixture user has no
  character needing escaping. **A page whose template does not parse is now
  refused at the write**, where the author can still fix it, rather than
  rendering with every variable dead and one line in a log; 827 shipped pages
  were swept to prove the refusal catches only what it should. A capability
  refusal names the capability. Copy buttons have a colour of their own, being
  retrieval rather than commit, change or destroy.
- **0.11.9** (2026-08-31, EDGE) - **Ninety-four items from a live manager
  review, and a lockout that failed closed.** 0.11.8 shipped a visual layer;
  this is what that layer produced when a person used it, recorded one row per
  piece of feedback in `docs/review/`. **The defect that mattered most was not
  visual**: `local $/` scoped to a block rather than its sub meant the groups
  file was read as ONE line, so twenty-one groups became one and no nested group
  ever resolved - an account in `site-admins` was told "Manager access not
  permitted" though the shipped groups grant it through two levels. It failed
  CLOSED, a lockout rather than a leak, and every existing test put its user in
  a group holding the capability directly. **A composed document is refused, not
  quietly shortened**: a page rendered to PDF whose parts cannot all be read
  names the part and refuses, because a short PDF looks exactly like a finished
  one. The render is cached until one of its sources moves. Also: one expander
  idiom instead of four, narrow widths to 560px, blocked addresses moved to the
  plugin that does the blocking, and `whoami` saying WHERE a tool is callable.
  **Three fixes in this round changed nothing at all, silently** - an inline
  `style=` beating the sheet, a flex rule on an element the dense form makes a
  grid, and rules four hundred lines above what they had to beat - so a lint now
  holds a per-page ceiling on inline styles and a browser check looks at what
  rendered rather than at the source.
- **0.11.8** (2026-08-30, EDGE) - **A manager style an operator chooses, and a
  guide that is the stylesheet's contract.** Three sheets - `classic`, `modern`,
  `accessible` - selected by config, with `classic` the shipped default so an
  instance that never touches the setting sees the manager it had. The style
  guide is a page demonstrating every component, and a lint makes it a contract
  in BOTH directions: a class the guide names must have a rule, and a rule the
  sheet defines must appear in the guide - the second direction being how the
  manager came to have two expander idioms unnoticed. Barlow is bundled as 21
  `woff2` faces with its licence: no CDN, so an operator's manager does not
  phone a third party to render. A page can also become a branded PDF, and the
  data endpoint emits UTF-8 bytes and counts them - a familyhq holiday had been
  rendering as `Je?ne f?d?ral` because a character string reached a layer-less
  STDOUT.
- **0.11.7** (2026-08-29, STABLE) - **The feedback loop repaired, and three
  answers that were confidently wrong.** A lint now renders every manager page
  and checks the elements its script fetches actually survive - the gate had
  been unable to see a page at all, which is how a blank page shipped twice. A
  brief says WHEN it was true rather than implying now. An empty history says
  why it is empty instead of looking like a page nobody has edited. And
  `verify_token`'s drift was explained rather than absorbed into a new baseline,
  with a counter that can see it next time.
- **0.11.6** (2026-08-29, BETA) - **Two surfaces that disagreed about who may
  write.** `write_data` now honours a table's access rule, which the manager UI
  had been applying and the control API had not - the same question answered two
  ways by two code paths, which is the shape this release is about. The history
  overview applies the ACL to every entry rather than to the page it is shown
  on. An HTML comment stopped discarding the markup that followed it.
- **0.11.5** (2026-08-28, EDGE) - **An app's own users can write their own
  rows.** The row-level case the data plugin had not covered: an application's
  users, not the site's operators, writing to a table under a rule that names
  them. A visitor can be approved into a group in one step rather than three,
  and the operator never handles a password. A data table says who can read it,
  and a capability whose plugin is switched off says so instead of appearing
  available.
- **0.11.4** (2026-08-28, EDGE) - **Access control measured rather than reasoned
  about, and the instruments that did the measuring.** What every capability
  gate decides became a table that tests read as data, rather than a fact
  restated in each suite's own regex. A cookie-side gate can be proved by a
  test for the first time. A seeded group can be put back from its own row, a
  destructive verb needs the read it destroys, and a refused domain host says
  WHICH thing was wrong rather than that something was.
- **0.11.3** (2026-08-27, EDGE) - **Access control that is honest about itself,
  and one confinement gap closed.** A scopeless grant reaches no domain's table,
  where it had reached all of them. The vocabulary was settled and applied
  throughout: sysop is the app, sysadmin is the host, manager is the UI - three
  words that had been used interchangeably in an area where being approximate is
  expensive. A person has a name and an account has a login, and they stopped
  being the same field. The unlocks map is linted against the gate it describes.
- **0.11.2** (2026-08-26, EDGE) - **Roles an operator recognises, and
  `bind_form` finally has an inverse.** Binding a form wrote a change nothing
  could undo without editing the file by hand. The manager says the site is
  unwritable on its next write rather than failing silently, and a fleet of
  healthy sites stops reporting as though something were wrong.
- **0.11.1** (2026-08-26, STABLE) - **A tool run under sudo becomes the site
  owner before it writes.** Files created as root in a tree the web server must
  write to - the failure appearing later, somewhere else, as a permission error
  on a file nobody remembered creating.
- **0.11.0** (2026-08-26, STABLE) - **The release that checked its own
  instruments.** Four gates were found giving the wrong answer, and all four
  had been invisible because they either passed when they should not or failed
  for reasons that looked like somebody else's fault. The perltidy gate had
  been SKIPPING in every worktree - and every gate this project runs is run in
  a worktree - so it passed without examining a line, enforced only in the
  release build's staging clone. The bench baseline writer had been dead for
  eleven days, and each attempt DESTROYED the baseline it was replacing.
  Five stats tests failed for the ninety minutes after UTC midnight, daily,
  because they stamped their records at one instant and asked for the day of
  another. A release now refuses in a second, rather than nine minutes in,
  when the shipped practice briefing is stamped for a different version.
  **The correctness fix that matters most to a site**: one `json:` binding on
  a page stopped vouching for a `db:` binding on the same page - a table's
  rows had frozen indefinitely, with no warning, on a page split by how often
  its data changes, which is exactly what a careful author does. **And the
  reference stopped lying about caching**: `/docs/data-tables` said `live`
  mode is never cached; it is cached for the page's `ttl:` like any other,
  and an agent reasoned correctly from the wrong sentence and stopped a
  release to say so. Plus the four non-functional dimensions brought current
  for a stable cut - a re-captured performance baseline with its drift
  explained rather than absorbed, a timed restore rehearsal against the
  shipped artefact, this timeline, and a significant-change assessment
  covering twenty-five versions.
- **0.10.34** (2026-08-26, BETA) - **What a grant reaches, decided by the
  grant.** The four site-package verbs shared one confinement rule instead of
  four copies of it - `create` and `inspect` had been left open, so a token
  partner with no domain scope could not download a package but could build one
  for an unrelated domain on the same instance and read any manifest in full.
  The MCP twin went with them, and there the rule is stricter by construction:
  MCP has no cookie session, so there is no operator to exempt. A data table's
  `domain` is checked against the domains the instance actually serves at save
  time, and shows in both listings, so a migration of hand-typed hostnames
  cannot silently bind a table to a domain that does not exist.
- **0.10.33** (2026-08-25, EDGE) - **A grant decides what a partner reaches,
  and every surface says so.** A data table can belong to a domain: a confined
  caller reaches its own domain's tables and is not told the others exist, the
  refusal being word-for-word the one a missing table gets, so an instance
  cannot be enumerated by guessing names. A table naming no domain behaves
  exactly as before, so an instance carrying live tables loses nothing on
  upgrade. Package downloads are confined by the action rather than by whether
  a scope happens to be set. The capability floor stops describing the
  installation - internal paths withheld, plugin state answered only to a
  caller who may configure the site or holds what that plugin governs. A
  partner's brief is generated from its grant instead of typed, after one
  named seven capabilities where the account held seventeen. Housekeeping
  becomes a grant of its own in two tiers, `manage_briefs` is declared by the
  plugin that owns it, and a group says whether it is a role or a backend
  group.
- **0.10.32** (2026-08-25, EDGE) - **The review answered - every defect filed,
  fixed and tested.** Fifty-eight entries: the whole of a ten-part read-through
  of the engine, filed one defect at a time and closed the same way. A form can
  land in a data table. The link audit sees the root page. Cross-file seams
  became helpers, dead code came out, and a per-visitor binding that cost 3 ms
  came down to 0.8 ms. Eight of the review's own recommendations were refused
  on measurement rather than taste - each one tried, and each one shown to
  break something the reviewer had not run.
- **0.10.31** (2026-08-24, EDGE) - **The editors are modal, and the tidy
  tools.** The data manager's editors move into modals with the house frame,
  the descriptor form gains a YAML tab, and the safety-export tooling gets its
  tidy pass. Cut as the beta candidate.
- **0.10.30** (2026-08-24, EDGE) - **The briefs ring, the cap that reached the
  page, and the queue before the cut.** Briefs notify rather than wait to be
  found. A capability that had been reaching the rendered page is confined to
  the surfaces that own it.
- **0.10.29** (2026-08-24, EDGE) - **The consent banner, briefs out of band,
  and the twins agreeing.** A capability added after a group was seeded is
  never granted silently - the Groups page asks, and records the answer, so an
  upgrade cannot widen a grant on the operator's behalf. The brief store moves
  out of the content tree entirely. The API and MCP twins are pinned to answer
  alike.
- **0.10.28** (2026-08-23, EDGE) - **The field reports answered - menu,
  status, mirror, and the audit read.** Four things the field found: a menu
  that could not see every capability it gated on, a status that did not say
  what it had found, a theme mirror that went stale, and an audit read that
  needed a capability nobody had.
- **0.10.27** (2026-08-23, EDGE) - **The data manager, and a table that can
  finally be removed.** Dropping a table takes a safety export with it, so the
  irreversible verb stops being irreversible in practice.
- **0.10.26** (2026-08-22, EDGE) - **The data plugin becomes usable, and its
  second door gets a lock.** The direct data endpoint is gated the way the
  manager surface already was.
- **0.10.25** (2026-08-22, EDGE) - **A table can actually be declared.** The
  descriptor path completes: declare, migrate, and read back what was
  declared.
- **0.10.24** (2026-08-21, EDGE) - **DP-1 completes, and the plugin can be
  turned off.** A disabled plugin executes nothing - reads included, because a
  read is execution.
- **0.10.23** (2026-08-21, EDGE) - **The data plugin, end to end.** Typed data
  arrives: a declared schema, one place that decides what a value means, and a
  render path holding a handle it cannot write through.
- **0.10.22** (2026-08-21, BETA) - **The second beta, built from what the
  first one found.**
- **0.10.21** (2026-08-21, BETA) - **The multi-site fixes, pulled forward
  because edge could not test them.** Edge serves one domain; the defects were
  in the many-domain path, so the fixes went to the channel that could
  exercise them.
- **0.10.20** (2026-08-21, EDGE) - **What a week of real multi-site use turned
  up.** A page preview now knows which site it is previewing, and the rest of
  the per-domain seams a week of live use exposed.
- **0.10.19** (2026-08-20, BETA) - **The first promotion off the edge line.**
  Access rules now travel with content on every surface: deleting content
  drops its rules everywhere (previously only over WebDAV), and moving content
  carries them - which matters most for protected content, where a move to an
  ungated path used to relocate the file into the public document root with no
  rule following it. The access-rule store stays writable by the manager after
  a deploy (it was being locked out once per upgrade and repaired afterwards,
  so the only trace was a repair that always ran). The certified channel is
  wired end to end. Plus the content-history summary honouring scope, the
  visitor classifier answering per source rather than per address, an
  operator-settable asset cache lifetime, and a lint banning a Perl idiom that
  silently ate its caller's loop variable.
- **0.10.18** (2026-08-20, EDGE) - **The round the reviews drove.** A file
  upload could escape the content area into the engine's auth store and
  overwrite the cookie-signing secret while reporting success (SM418, found by
  a security review with a working reproduction); the content-history summary
  handed a scoped partner every other tenant's file inventory (SM419); an
  upgrade now invalidates rendered pages, so the first page an operator checks
  after upgrading reflects the build they installed (SM413 - a homepage had
  served the same render through four deployments). Visits and trails key per
  SOURCE rather than per address, so agents and people behind one NAT stop
  sharing a visit (SM417). Assets gain an operator-set cache lifetime (SM416).
  The outside-in ACL probe drops to the site user instead of refusing as root,
  so a deploy actually establishes whether the front end gates content
  (SM426). Plus the certified channel wired end to end (SM423), form delivery
  reaching parity across all three surfaces (SM421), and a lint banning a Perl
  idiom that silently ate its caller's loop variable (SM420).
- **0.10.17** (2026-08-19, EDGE) - **The beta candidate, built from the field's
  own findings.** The multi-domain site-package apply works: its safety snapshot
  scopes to the target's content root instead of tarring the whole docroot
  (SM412, field-diagnosed by the partner agent it blocked). The visitor
  classifier is askable without generating traffic (`--classify`, SM392).
  Session verification is one module with one chain (SM411), ready for the
  surfaces that cannot sit behind the auth wrapper. Contract plugins are born
  disabled and DISABLED MEANS OFF (SM409/ADR 0009); legacy plugins are
  untouched. Plus the 402 fix proven against its field case, the publish-flow
  trap named in the connector docs, and this timeline itself (SM407).
- **0.10.16** (2026-08-19, EDGE) - **The build says which commit it validated.**
  A release's manifest now carries `validated: {commit, files, tests}` naming the
  exact gated commit, mirrored in a committed `docs/releases/GATE-LOG.md` row
  (SM400) - so "is this build what it claims" is answerable from the artefact.
  Forms gain structured answers (SM401): `radio:`, `checklist:` and
  `checklist-qty:` rules alongside `select:`, with quoted multi-word options
  across all four. The form handler stops recording an identity it cannot verify
  (SM402): submission metadata now says how it was captured rather than naming an
  unverified account. The stats writers become atomic in the write, not just the
  rename (SM404) - a disk-full no longer promotes a truncated day file over a
  good one. And six standing decisions are recorded where they belong, including
  the seven-class visitor model (an assistant fetching for a person is a visit; a
  training crawler is not) and behaviour-beats-declaration (SM405, decided ahead
  of build).
- **0.10.15** (2026-08-19, EDGE) - **The security header set stops being a claim.**
  A Content-Security-Policy ships, report-only by default, with an operator
  dial (`csp: enforce` or `csp: off`) and a hash-based allowance for the one
  inline script pattern shipped layouts use (SM379/SM380, SM384 fixing the hash
  on non-ASCII scripts). Every response path
  now passes the header choke point - including 402/403 (which also rendered
  into the wrong docroot on multi-domain instances), the registries, and the
  `.well-known` endpoints (SM381). Engine chrome resolves on content-rooted
  secondary domains (SM382). Engine-served statics revalidate (SM387). The
  release stage stamps VERSION and NEXT_VERSION together (SM383).
- **0.10.14** (2026-08-18, EDGE) - **A cache clear that deleted pages, and the
  second copies.** Anyone running 0.10.13 or earlier on a migrated site should
  take this one: `invalidate_cache("/")` DELETED the homepage rather than
  clearing it, and the defect repaired its own symptom on the next render.
  Alongside: the engine and the site side stop inlining scripts (SM352, the
  ground the CSP stands on), `preview a path as the public sees it`, the notice
  store readable remotely, release.sh reduced to two commands, and the coverage
  gate sharded so it runs at last.
- **0.10.13** (2026-08-17, EDGE) - **The control reported success, and had not
  done the work.** Cache invalidation now distinguishes cleared /
  nothing-cached / no-such-path instead of reporting success unconditionally
  (SM367). One answer per question whichever channel asked - API and MCP parity
  - with a published action reference. Visitor analytics gain device class and
  opt-in internal search terms (SM336), and a visit gains a boundary and a
  sequence, the ground the later trails stand on.
- **0.10.12** (2026-08-16, EDGE) - **The numbers say what they mean.** A
  statistics release from a partner-agent review of a live instance's own
  traffic: every item is a number that was reported confidently while
  describing something other than its name. The headline visitor number FALLS,
  and that is the fix. Aggregates carry their counting basis so a change of
  rules is distinguishable from a change of traffic (SM338).
- **0.10.11** (2026-08-16, EDGE) - **Protecting content works from the surfaces
  built to do it.** The 0.10.10 field pass measured SM283 closed from outside -
  every protected file gating, the whole store private - and found only the
  OPERATOR could get a site into that state: the partner-agent and API surfaces
  could not. This release is that, plus the structural change stopping it
  recurring.
- **0.10.10** (2026-08-15, EDGE) - **What the engine reports, and what a visitor
  actually receives.** Field-test follow-ups from the 0.10.9 pass: reporting
  surfaces aligned with served reality, the access pickers that name a person
  the same way in four places, and no operator action required - nothing here
  changes a rule or a stored format.
- **0.10.9** (2026-08-14, EDGE) - **The sweep that finishes the 0.10.8 move.**
  `lazysite acl reapply` (SM296/SM286) re-issues every stored access rule so its
  content actually leaves the document root - the upgrade action no package can
  perform, because protecting content moves it only on the ACT of protecting.
  Fixes a crash that left content stored-as-protected and still served
  (SM296: `File::Path::make_path` croaks, so the guard after it was
  unreachable). The FastCGI pool worker can now BE the front door (SM294),
  answering the hot path in-process (137x) and forking for the rest. `meta_desc`
  and `meta_title` front matter (SM300) separate a page's description from its
  visible subheading; `llms.txt` index-page links resolve (SM299);
  `regenerate-registries` reaches the control API (SM301); bundled docs stop
  crowding a site's own `llms.txt`. Plus the release compliance gate,
  `docs/compliance/`, and the fourth eight-dimension review.
- **0.10.8** (2026-08-13, EDGE) - **The front end stops making decisions.**
  Protecting content MOVES it out of the document root into a private store
  (SM286); the engine tree can move out too (SM293 step 2); the registries are
  generated on request rather than written to disk (step 3); the trust-header
  gate becomes an enforced application control rather than a front-end
  configuration requirement (step 4); and a front end can be ONE RULE, with
  `Lazysite::FrontDoor::route()` making every decision the vhost templates used
  to (step 5). SM248, SM268 H17 and SM283 were all the same cause - security
  living in configuration lazysite ships as a template, cannot test where it is
  installed, and mostly cannot see.
- **0.10.7** (2026-08-11, EDGE) - SM283's remedy: the missing Hestia **nginx
  proxy template**, which hands a static request back to the origin whenever an
  ACL store exists, with an `X-Lazysite-Front` observable checkable by curl with
  no credentials. Also `lazysite check --check-acl` (SM285), which lets a site
  prove its own gating from outside, and the access-control programme SM287-SM292
  - a root ACL entry that protects the whole site, real partner groups resolved
  on MCP and the control API, and one way to express access on every surface
  including a CLI verb.
- **0.10.5 / 0.10.6** (2026-08-10 / 2026-08-11, EDGE) - what an adversarial
  security review found and what it cost to prove, then the release that told an
  operator to do something it had not made safe.
- **0.10.1 - 0.10.4** (2026-07-27 - 2026-08-09, EDGE) - form spam controls and
  submissions tooling; what the platform knew and did not say; MCP surface parity
  with instructions no longer accepted quietly (SM239); and success reported for
  work that did not happen - the recurring defect class this line is named for.
- **0.10.0** (2026-07-27, STABLE) - promotes the 0.9.11-0.9.17 beta line to
  stable: durable stats store and trends, token-lifetime control, live-config AI
  discovery, sudo-safe permissions and repair, manager-UI polish.
- **0.9.15 - 0.9.17** (2026-07-25 - 2026-07-27, BETA) - manager UI polish
  (domains configure-modal, promote-in-dropdown, hints), token-lifetime control
  plus live-config AI discovery, and a durable stats store with trends.
- **0.9.14** (2026-07-24, EDGE) - **Theme authoring + external-design (Figma)
  ingestion**, plus operator features. `theme_tokens` (SM204) reads a layout/theme
  token vocabulary in one call; `create_theme` (SM205) is a validated one-call theme
  scaffold (copy-nearest-and-adapt when `css` is omitted) with eager `theme.json`
  validation on the `write_file` path; `layout.json` gains an optional declarative
  `tokens` block with a non-fatal activation warning (SM203); the layout catalogue
  carries description + tags (SM206); `layout.tt` reads as text (SM202); and a new
  `/docs/integrations/` namespace ships a **Figma dual-MCP helper** (SM208) - bridge
  the Figma MCP source and the lazysite MCP destination, transfer identity as tokens,
  rebuild rhythm in CSS, no lazysite-side Figma fetcher and no stored credentials,
  with a `build-from-figma` recipe in `describe_capabilities`. Operator features:
  promote a sub-user to top level + `scope_independent` (SM194); content-history
  file list + revision statistics (`git-history-summary` / `list_content_history` /
  a Files-page History overview, SM199). Fixes: the discovery check accepts the
  dynamic `${REQUEST_SCHEME}://${SERVER_NAME}` `site_url`; a passwordless/token-only
  account can be removed; a no-`ui` account at `/manager/` gets a clear terminal
  message instead of a login loop; a group change warns before removing an account's
  last manager-access group.
- **0.9.13** (2026-07-23, BETA) - Site integrity, capability clarity + connector
  reliability. Engine-served system pages (login/claim/40x moved to the protected
  `lazysite/templates/system/` tree, content-root → docroot → default fallback,
  self-healing, SM201); site-package migration completeness (token-client
  site-backup-download, identity-keep-on-apply with `adopt_identity` opt-in, theme
  asset mirror on apply, SM193); connector reliability (distinct 401 `data.reason`,
  30-minute connect code with surfaced expiry, fresh-chat guidance, SM200; connected
  detection + capability-aware `tools/list`, SM196); capability clarity
  (grant-to-enable hints SM191, channel-surface grid ticks SM197, inert-group
  warning SM198); and content-history status as a real health probe.
- **0.9.10 / 0.9.12** (2026-07-21 / 2026-07-23) - 0.9.10 STABLE promotes the hardened
  0.9.x line (carrying the 0.9.9 data-loss + security hardening) to stable; 0.9.12
  (superseding the withdrawn/burned 0.9.11) folds in field fixes - the `lzs_session`
  JS-marker login-loop cleared at both bounce points (SM188), the write path refusing
  a raw-mode script-capable content page on save/PUT (415, SM189, ADR 0006 extended),
  and `.well-known/oauth-*` returning 404 when OAuth is off (SM190 partial).
- **0.9.9** (2026-07-21, BETA) - **Data-loss + security hardening.** Atomic config +
  auth-store writes with store-lock serialisation (never a truncated
  `lazysite.conf`/credential store); manager file-path confinement against the
  canonical resolved path (F1 traversal); `file-download`/`file-zip-download` enforce
  read-ACL + `dav_scope` (F2); `principals` capability-gated; the dormant
  `manage_domains`/`feedback`/`read_submissions` grants surfaced (F3); a switched-off
  service answers `200 {ok:0, service_disabled}`; dormant-capability indicators
  (SM180). See the private advisory.
- **0.9.5-0.9.8** (2026-07-19 to 2026-07-20, BETA) - The **form-submissions viewer**:
  an in-manager escaped table (SM182), then v2 - a scrollable modal, per-row delete
  (`manage_forms`, audited), and agent read via the least-privilege `read_submissions`
  capability + `read_form_submissions` MCP tool (SM187). **Site-package migration in
  the UI** (SM183): Export-site per domain and a Backups Site-packages panel
  (list/download/upload/apply/delete) with an apply preview; language travels in a
  package and the default site is exportable (SM185). Plus the caps-within-session
  fix (a granted capability reflects without re-login).
- **0.9.4** (2026-07-19, STABLE) - Certifies the 0.9.x security-hardening line:
  cross-plane capability consistency; default-off service killswitches with a
  Services panel; the SM042 config-save migration onto `config-set`; the SM127
  token-path fix; the `domain-check` SSRF guard; tenant-token isolation; the
  capability-grid grantability fix; the form-targets data-loss fix; the nav-read
  path-leak fix; WebDAV PUT RFC-4918 409 compliance; and expired-token rotation
  guidance (0.9.2/0.9.3).
- **0.9.0** (2026-07-19, EDGE) - Cross-plane permission consistency + service
  killswitches. Every remote surface (MCP / OAuth / control API / token exchange) is
  now **off by default** behind a conf killswitch surfaced in Settings → Services
  (BREAKING, operator-recoverable); WebDAV nav/form editing needs
  `manage_nav`/`manage_forms`; the Config page saves each key through the audited
  `config-set` (SM042); plus the token-path regression fix, the `domain-check` SSRF
  guard and tenant-token isolation.
- **0.8.0** (2026-07-18, STABLE) - **Second stable release**, cut from 0.7.28 on the
  2026-07-18 eight-dimension review. Promotes the whole 0.7.x line to stable:
  first-class multi-site (SM151), the domain access-control model (SM165), content
  history that follows renames and never leaks across delete/recreate (SM175), and
  the complete multilingual language-set feature (SM179 P1-P8). Fixes the serious
  stored-XSS / response-header-injection path where a front-matter `lang:` reached
  `<html lang>`/`Content-Language` unescaped (now a bare language tag), a
  `domain-add` CRLF gap, the raw/api script-capable `content_type` downgrade, and
  the manager-API trust gate; a breadth security-testing pass added structural
  guarantee tests and negative tests (privilege-escalation confinement,
  path-traversal sweep, login-rate-limit fail-open). DoC signed at the cut.
- **0.7.28** (2026-07-18, BETA) - Multilingual completion + cache correctness +
  domains/manager UX. Engine-emitted chrome is localised (SM179 P8: the bare 404,
  the no-403.md fallback and the auth reject pages, via a built-in English table
  overlaid by `lazysite/i18n/<lang>.json`, fail-closed; the 404 fallback escapes
  the request URI). Language config is first-class - `lang`/`lang_group` settable
  via `domain-set`, the CLI and the Domains Add + Configure forms;
  `whoami`/`lang-status` detect a set even when `lang_group` is only on aliases;
  `lang-status` gated on `manage_content`. A conf-only change now invalidates the
  page cache (no more stale `Content-Language`/chrome under any process model);
  per-host caches are listed and cleared per host on the Cache page; the manager
  preview UTF-8 double-encode is fixed. The domain "alias" concept is retired for a
  "Copy settings from" pre-fill on Add domain. Manager UX consistency (token
  picker, Edit/Delete verbs, primary Save) and editor fixes (exit-to-folder,
  reserved-file warning). ADR 0008 records the stable compatibility-freeze scope.
- **0.7.27** (2026-07-18) - Multilingual language sets (SM179 P1-P7): sibling
  per-language content roots linked by a shared `lang_group`, with engine-supplied
  `[% languages %]` switcher data, `hreflang`/`x-default` (layout + sitemap),
  `<html lang>`/`Content-Language`, content-root-first `json:`, layout chrome
  strings (`[% t %]`), a `lang-status` coverage report, and whoami/MCP
  discoverability. Theme/layout delete-safety accounts for every domain
  (sub-domains as first-class peers, SM177); an audit-log domain target no longer
  opens in Files (SM178).
- **0.7.26** (2026-07-18) - Content history follows renames and never leaks across
  delete/recreate (SM175); a domain-owned access-control model with per-user locks
  (SM165); compound groups (group-of-groups, SM121); and a manager batch - theme
  install no longer auto-activates (SM176), nav-refresh signalling (SM168), the
  nav editor names its file (SM169), sub-user audit view (SM173).
- **0.7.24-0.7.25** (2026-07-18) - Site packages + `manage_domains` + nav
  domain-awareness (SM139 family); forms discoverability for agents (SM161); and a
  run of manager UI / key / WebDAV fixes (SM162-172).
- **0.7.18-0.7.23** (2026-07-16) - Group-level domain delegation (SM155) with a
  pre-DNS domain preview and first-class aliases; the domain config check +
  domains panel (public-IP, cert SANs, proxy-aware); Files breadcrumb fix.
- **0.7.3-0.7.17** (2026-07-10 to 2026-07-16) - First-class multi-site: many
  domains on one instance with per-host content roots and confinement (SM110 /
  SM151); WebDAV theme/layout authoring (SM071); session registry + revocation
  (SM141); and the run of edge fixes across auth, WebDAV, themes and the manager.
- **0.7.2** (2026-07-10) - Packaged distribution (SM139): the
  `lazysite-common` + `lazysite-hestia` debs, the `lazysite` CLI
  (provision/upgrade/sites, root-refusal by design, the site registry), fleet
  `update_policy` + `--force-security` (honoured only for manifests declaring
  `security_critical`), one-command Hestia onboarding
  (`lazysite-hestia-domain`, CGI + FastCGI templates), and the hardened
  `lazysite-check` (post-fix re-report, CGI-identity evaluation).
- **0.7.1** (2026-07-10) - Persistent runtime (SM142): the dual-mode FastCGI
  accept loop - per-site worker pools, modules compile once; measured
  cache-hit 62.2 ms CGI → 0.4 ms FCGI (155x); plain CGI byte-identical.
- **0.7.0** (2026-07-10) - **First stable release**, cut on completion of the
  2026-07-10 eight-dimension review resolution: seven refusal-level code
  fixes, the RELIABILITY.md SLO/RTO/RPO declarations, the pentest-gate ADR +
  significant-change register, the five-year support period + Declaration of
  Conformity, coverage floors ratcheted to 75/62 across eight gated CGIs, and
  the retired-terms/shellcheck lint gates.
- **0.6.10** (2026-07-10) - Backlog housekeeping: thirteen shipped items closed;
  SM139 (packaged distribution) promoted to next up; SM141 (session registry +
  revocation) scoped.
- **0.6.8-0.6.9** (2026-07-10) - First-party analytics (SM140): lazysite records
  its own anonymised access log and the Stats page reads it as the primary source
  (zero web-server setup); the AI analytics export (`analyse_visitors`) ingests
  the same log; the server log stays as the fallback/diagnostics tier; unhandled
  processor errors now answer a clean 500.
- **0.6.5-0.6.7** (2026-07-09) - **Breaking:** manager access granted by groups
  only - `ui` / `manage_users` capabilities; the legacy `manager_groups` conf key
  retired with an automatic migration (SM138). Robustness round: installer
  ownership repair scoped to root-owned files (0.6.6); TT compile-cache immunity
  with a loud manager-layout failure banner and a `lazysite-check` cache/tt probe
  (0.6.7); fresh-install self-heal (`setup-sysop` guarantees the admin group's
  capabilities) and manager UI field fixes (autofill, bell states).
- **0.6.2-0.6.4** (2026-07-08) - Notifications (SM136): the `notifications`
  capability, the manager bell, XMPP delivery via the notify-xmpp plugin, and
  human-event notices; SMTP password field + staged connection validation
  (SM137, Validate button placement fixed in 0.6.4).
- **0.6.1** (2026-07-07) - Multi-step (wizard) forms (SM098); full-system backup +
  cross-domain migration (`install.pl --restore-full --domain`) + a consolidated
  Backups page; page alias redirects (`aliases:`, SM134); recent-change markers on
  the Files/Users pages (SM103); the visitor's IP as `[% client_ip %]` with a
  `nocache:` flag (SM135).
- **0.6.0** (2026-07-04) - Stability milestone following the eight-dimension
  non-functional review; no code change from 0.5.41.
- **0.5.0-0.5.41** (2026-05 - 2026-07) - The 0.5.x line: WebDAV theme/layout
  authoring, group-based capabilities (SM095, channel × action), the MCP capability
  map + quickstarts (SM126), the STRIDE threat model and ADRs, the perlcritic
  severity-3 + perltidy gates, manager/remote separation (SM127), the bad-URL
  auto-blocker (SM128), migrate-to-local (SM096), and install channel controls.
  See `CHANGELOG.md` for the full per-release detail.
- **0.4.17** (2026-06-26) - Dev-server `--auto-index`: browse any tree of Markdown
  with zero writes; production never lists a directory, now test-locked.
- **0.4.16** (2026-06-25) - UTF-8 corruption fully fixed (the second encoding layer);
  `read_nav`/`set_nav` complete the page API.
- **0.4.15** - UTF-8 fix in JSON responders; front-matter quote stripping; page-aware
  MCP verbs (`create_page`/`delete_page`/`rename_page`); validate-on-write; MCP tools
  reference doc.
- **0.4.14** - Multi-word `select:` options; stale-lock take-over; file size in Files.
- **0.4.13** - Block Markdown inside `:::` boxes; `whoami` auth lifetime; audit
  targets link to the editor.
- **0.4.12** - Connector tools `preview_page`, full tool manifest in `whoami`,
  `copy_file`, `get_permissions`, `list_form_handlers`/`bind_form` (SM088); clearer
  401s + `kind`; nav-save clears all caches; audit-log usability.
- **0.4.11** - More form field types; safer connector tools (`replace_text`,
  `search_files`, `page_status`, `read_page`, `list_pages`, `validate_page` with the
  public-data warning, `audit_site`); generated-index refresh; audit pagination.
- **0.4.10** - Non-destructive overlay install; content backups + Backups page.
- **0.4.9** - Audit records material events only; `invalidate_cache`; reliability with
  slower assistants (512 KB read cap).
- **0.4.8** - Client-neutral connector (Claude.ai + ChatGPT; hints + output schemas);
  block-HTML `<p>` unwrap; `manage_content` capability.
- **0.4.7** - OAuth 2.1 authorization server for the connector.
- **0.4.6** - One-click Claude.ai setup; injection-resistant onboarding briefs.
- **0.4.5** - Users/Groups page layout fix.
- **0.4.4** - Audit WebDAV reads (quietable); MCP-vs-API onboarding docs.
- **0.4.3** - Files unified rights editor; `@group` ACLs over WebDAV; WebDAV + MCP
  writes in the audit trail (shared modules).
- **0.4.2** - Files-manager UI v2; richer audit (origin/target); Hestia `lib/` fix;
  **MCP server v1**.
- **0.4.1** - Files-manager overhaul; field-report fixes (theme-asset mirror, mixed
  form targets, audit target).
- **0.4.0** - Modular refactor (SM079) + security hardening + conformance milestone
  (perlcritic gate, SBOM gate, bench/secrets gates, `bump-version.pl`, five-audience
  docs, coverage instrumentation, fleet updater).
- **SM070–SM074** (rolled into the 0.4 line) - WebDAV publishing + per-user ACLs;
  WebDAV theme/layout management with self-service activation; self-service
  credentials + claims + TOTP + account expiry; per-file `.brief` sidecars; per-file
  ownership + ACLs.
- **0.3.0** (2026-04-23) - Release tooling split; SBOM/manifest generated per release;
  first upgrade-aware installer.
- **0.2.0–0.2.19** (2026-04) - Hardening + manager maturation: structured logging,
  the Config and Files apps, method-keyed CSRF, mass-logout, login rate limiting, the
  D013 layouts/themes reshape.
- **0.1.0** (2026-04-21) - Initial release: the Markdown→HTML processor with TT
  layouts/themes and scan/include/oembed; built-in + reverse-proxy auth; forms with
  an SMTP helper; the web manager; the x402 demo; the dev server; the test suite.

---

# Part XV - Roadmap

**Actionable now:**

- **SM085 - Git backend / changesets** - phase 1 SHIPPED (content history + the
  git-sync remote extension, see Part V). What remains is phase 2: the transactional
  agent-changeset workflow (begin -> diff -> commit -> rollback) on the same core.
- **SM084-restore** - the in-manager "restore this snapshot" action (list/create/
  download already ship).
- **SM075 - Wildcard multi-tenant hosting** - many ephemeral sites under one wildcard
  vhost, auto-provisioned, with promote-to-permanent.

**Candidates / research:**

- **SM086 - Pandoc-construct renderers** - datatables, charts, boxes, definition
  lists, citations rendered for the web from the same source that makes a branded PDF.
- **SM089 - 3D-rendered layout** - a WebGL layout category, proving the rendering
  substrate itself is pluggable.
- **SM090 - Social syndication / POSSE** - ActivityPub + AT Proto, lazysite as the
  canonical store (publishing-format slice first).
- **SM092 - Gopher + Gemini services** - read-only public front-ends over the same
  content tree, the natural next "thin transports."

---

*This reference was synthesised from the lazysite source, the `starter/lazysite/templates/docs/`
documentation set, the `docs/feature-requests/` record, and the CHANGELOG. The
version it describes is named once, in the subtitle at the top - deliberately
once, because a document that dates itself twice is a document with two things
to keep in step. For the authoritative detail
of any feature, read the cited script or doc; for the "why", read the corresponding
`SMxxx` feature-request.*
