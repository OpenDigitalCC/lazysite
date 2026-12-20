# Blind author review: the `forms` module (and `mail-smtp`)

Author: a Claude agent given only `spec/` (less `WORKED-EXAMPLE.md` and
`examples/` until the draft was checked) and the current implementation in
`/srv/projects/lazysite`. Date: 11 December 2026.

## Summary

- Built two modules under `tmp/blind2/`: `forms` (submit route, `::: form`
  block, six of thirteen `form-*` actions, two manager pages, handlers
  delivery, acknowledgement mail) and `mail-smtp` (the `mail.transport`
  `smtp` handlers). `mail` itself was not built (MODULE-MAP owns it).
- Both manifests pass the schema validator (`tmp/blind2/validate-manifest.pl`,
  which reuses `tmp/schema-check.pl`'s checker; a mutated manifest is refused,
  so the check is live). `perl -c` is clean on all 10 packages. 382 standalone
  tests pass; the kit tests (`00-conformance.t`, `70-kit.t`) skip because the
  kit is not built. `files_sha256` was computed per PV-1 by `tmp/blind2/digest.pl`
  (not verified against the real `lazysite module digest`).
- An author can reach a manifest that validates and code that passes its own
  tests from the spec alone. The authorability gaps are in the context API:
  there is no way to mint the visitor token a public form needs, no random
  source, and no stated way for a module to call another module's service.
- Seven findings are blocking or material to forms specifically (section 3).
- Authorability: 6 of 10.

## 1. What was built

All paths below are under `tmp/blind2/`.

forms:

- `forms/module.json`. System class, isolated tier (see guess G-02),
  `depends` handlers and render. One route (`POST /forms/submit`, public,
  `warm_fork`, 1280 KB). Block `form` (per viewer, not baked). One
  `content.changed` hook. Six actions with param schemas and gates. Six rate
  buckets, one secret, three config keys, one storage area, four refusal
  kinds, two log fields, performance budgets for four points.
- Pure packages (no I/O, tested alone): `Forms/Check.pm` (body
  normalisation, rule validation, spam scoring, one-address, row id),
  `Forms/Conf.pm` (conf parser), `Forms/Token.pm` (HMAC timing token),
  `Forms/Render.pm` (the `::: form` grammar and escaped HTML), `Forms/Rows.pm`.
- `Forms/Handlers.pm`: `submit`, `block_form`, `content_changed`,
  `lifecycle_install`, six actions.
- Tests: `t/10-check.t`, `20-token.t`, `30-conf.t`, `40-render.t`,
  `50-submit.t` (150 tests, run against `t/lib/FakeSite.pm`, a small stand-in
  for core's context that enforces declared capabilities per call),
  `70-kit.t` and `00-conformance.t` (skip until the kit exists).
- Docs: README (interface block), CHANGELOG, SECURITY (assets, tier,
  threat/control/test table, data held). Manager pages and
  `assets/submissions.js` (textContent only).

mail-smtp:

- `mail-smtp/module.json`: bundled, isolated, egress `direct` with
  `library_opens_own_socket`, `operator_hosts_from` the host key, a
  `mail.transport` extend (`smtp`: `send`, `status`), an import of
  `lazysite/forms/smtp.conf` with the password routed to a secret.
- `Message.pm` (pure: one-address, RFC 2047, header allowlist, recipient and
  size caps, multipart/alternative), `Handlers.pm` (`net->check`, then
  Net::SMTP). Tests: `t/10-message.t`, `t/20-send.t` (fake Net::SMTP, no network).

Design decisions that follow from the spec's threat rules:

- Forged posts get one generic sentence (no hint which control fired).
  Refusals the visitor can fix (too fast, expired, rate, field errors) say
  what to do. Provoked refusals (honeypot, bad token, replay, bad body) count
  against a per-address bucket and, past a limit, the address is refused
  before the body is read (`Handlers.pm`, early peek).
- The timing token is signed over the form name and time with a module key
  (today it signs the bare time with a file secret), and is single-use: a
  ledger of spent token digests is kept in storage, written only when a
  submission is stored, so a refusal does not cost the visitor their token.
- Redirect-back target `_page` must be a same-site path; the page shows a
  banner only for a code from a closed set.
- Spam is quarantined (stored, flagged, no bell, no acknowledgement), as
  today.

## 2. Verification run

- Validator: `perl tmp/blind2/validate-manifest.pl forms/module.json mail-smtp/module.json` gives PASS for both.
- Syntax: `bash tmp/blind2/checkall.sh` (every `.pm`, with `-c`).
- Tests: `prove -I forms/lib -I forms/t/lib forms/t mail-smtp/t` gives
  Files=10, Tests=382, PASS (two files skipped for the missing kit).
- Not run, because the tooling does not exist: `lazysite module lint`, the
  F-01..F-23 static checks, C-01..C-34, the performance harness. I read my own
  code against F-14 (found and fixed one `$ctx->{...}` use) and F-23 (found
  JSON::PP is not allowlisted, see G-14) by hand; this is not a substitute.
- Network: none used.

## 3. Guesses log

Severity: blocking (cannot be done correctly without a ruling), material
(done one way, a different reading is plausible and costs rework), minor.

### Blocking

G-01. Visitor token / CSRF for a public form. Spec: 6.3 `request.route`
(`csrf` options `required`, `signed_body`, `safe_methods_only`), 8.2.
Unclear: a public anonymous form on a baked or cached page has no session;
the spec offers no API for a block to obtain core's per-visitor token, and
the `page.output` point text says core "replaces form tokens with placeholders" without
saying who mints or verifies them. Chose: `csrf: "required"` in the manifest
plus the module's own HMAC token, minted in a per-viewer, non-baked block.
Cost: form pages cannot be served from the page cache. Suggested fix: state
that for `access: public` routes, `csrf` means a core-minted token available
as `$ctx->visitor_token($form)` in blocks and verified before the handler
runs; or declare the module-owned token the intended design and say what
`csrf: required` then means for a public POST. Blocking.

G-02. A module-held signing key forces the isolated tier. Spec: MODULE-MAP
row `forms` (in-process, capabilities without `secrets.own`) against T-1
(`secrets.own` is an isolated-tier capability). A token needs a key; the only
key store is `secrets.own`. Chose: declare `secrets.own`, accept the isolated
tier, and set `isolation.egress: none`. This contradicts the MAP and makes the
per-viewer block pay worker IPC on every form page view. Suggested fix: give
core a signing service (`$ctx->sign` / `$ctx->verify_signed`, keyed by core)
that an in-process module may use, or change the MAP row and the "fifteen
isolated modules" count. Blocking (changes tier and cost).

G-03. No secure random source. Spec: 8 (context API), F-01 (no `/dev/urandom`).
`lifecycle_install` must create the key. Chose: `$ctx->random_bytes(32)`,
which is not in the spec. Suggested fix: add `$ctx->random_bytes($n)` (or
`secrets->generate`) to section 8 with a capability row. Blocking.

G-04. How `forms` hands a submission to the `handlers` module. Spec: 6.4.1
(`handlers.type` is owned by `handlers`; `deliver` is a handler of an extend),
MAP (`forms` depends on `handlers`). Nothing says what forms calls, or that
it needs `service.call`, or that `handlers` must declare `provides_service`.
Chose: `$ctx->service('handlers')->deliver({...})` and added `service.call`.
Neither side is in the MAP. Suggested fix: add a core-owned dispatch for
`handlers.type` (`$ctx->point('handlers.type')->deliver($key, $args)`), or
list the service contract of `handlers` in the MAP. Blocking for the pair
`forms`/`handlers` (both must agree; neither can be written alone).

### Material

G-05. The `markdown.block` args carry no page front matter, but today the form
name is the page's `form:` key. Chose: `attrs->{form}`, then `page.front_matter`
if present, then `$ctx->content->read($path)` and parse the leading block.
Needs `content.read`, which the MAP omits. Fix: put `front_matter` in the
block's args (6.3 table) so a block can read keys it declared.

G-06. The rules sidecar (`<form>.rules`) is written at render today, which is
impossible in a read-only render context. Chose a `content.changed` hook that
re-derives it from the saved page; needs `hook.content` and `content.read`.
Unclear: whether `when` conditions on `content.changed` mean the path of the
changed page (I used `path_prefix: ["/"]`, i.e. every save), and what ACL
`content->read` has inside an event. Fix: say what args a `content.changed`
hook receives (`op`, `path`) and that `content->read` is allowed there.

G-07. Who stores submissions. Today the handlers module's `file` type and
forms both write. R-12 forbids overlapping paths, D-6 forbids cross-module
reads. Chose: forms stores every submission itself in
`forms/submissions/<form>.jsonl` (legacy layout) and handlers only deliver.
A custom handler `path:` store is unsupported. Fix: rule it in the MAP row.

G-08. `rate->hit` counts every call, but the legacy rule (SM952) is that only
stored submissions spend the allowance. Chose `peek` before work and `hit`
after the row is stored. Also: limits differ per form (conf `rate_limit`) while
a bucket has one limit; I declared a high bucket limit (1000) and compare the
peeked count against the per-form limit in code. Unclear whether that use of
`peek` is intended. Fix: document `peek`+`hit` as the supported shape, or add
`hit(..., limit => N)` clamped to the bucket limit.

G-09. `$ctx->request->address` may be undef ("do not act on it"). A limit that
skips an unknown address is a bypass. Chose: a shared `-` key, so unknown
addresses share one allowance. Fix: say which is intended.

G-10. Refusal HTTP status. Today refusals are HTTP 200 JSON `{ok:0,error}`;
the spec maps kinds to statuses (400, 429, 503...). Existing client JS may
read only the body. Chose real statuses (and `Retry-After` for 429). Fix:
the MAP row or MIGRATION should say whether `legacy_script` routes keep the
200 shape for old clients.

G-11. Native (non-JS) posts are redirected 303 to `_page?form=..&outcome=CODE`
today. Chose to keep that with a validated same-site `_page`. S-12 says
"destinations never from the request"; the redirect target is derived from a
request field. Fix: say whether `_page` validated against the site's page list
is allowed, or whether a `Referer`-only rule applies.

G-12. `csrf` options are `required`, `signed_body`, `safe_methods_only` but
the semantics of each for a public route are not given. Chose `required`.
Same root cause as G-01.

G-13. Sanitiser allowlist for `markup: sanitised`. A form block emits
`<form>`, `<input>`, `<select>`, `<textarea>`, `<button>` and an inline
`style` for the honeypot. The spec does not say whether the sanitiser permits
these. I declared `markup: sanitised` and escaped every value; the real
sanitiser may strip the form. Fix: list the tags and attributes allowed, or
add a `render.markup` capability named in the MAP row (it is not there).

G-14. `JSON::PP` is not in the F-23 `use` allowlist, and there is no
`$ctx->storage->read_jsonl` (only `append_jsonl`). To list and page the
submissions file I declared `deps.perl` JSON::PP and used it in `Rows.pm`. Fix:
add `read_jsonl($rel, {offset, limit, filter})` to storage, or allow JSON::PP.

G-15. Capabilities missing from the MAP row for `forms`: `secrets.own`,
`content.read`, `hook.content`, `audit.write`, `notify.send`, `service.call`,
`asset.serve`; and `render.template` listed but unused. The MAP list does not
match what the code needs, so an author following the MAP gets
`capability_denied` at runtime. Fix: regenerate the MAP row from the code.

G-16. `t/00-conformance.t` content is not given in the spec (14.3 says
"generated, never edited"; C-20 refuses a differing copy). The worked example
(read afterwards) shows it: `use Lazysite::Module::Test qw(conformance_ok);
conformance_ok();`. My file added a skip wrapper, so under C-20 it would be
refused. Fix: print the generated file in 14.3.

G-17. Kit API for tests. The spec lists helper names (`test_site`,
`hostile_strings`, `canary_secret`) but not their signatures. My `70-kit.t`
guesses `test_site(module => '.')`, `$site->post`, `$site->logs`; the worked
example uses `test_site(modules => [...], mode, content, stores)` and
`$site->request(METHOD => path, host => ...)`. Fix: give signatures in 14.1.

G-18. The `::: form` grammar: forms.pm supports about 20 rule tokens, steps,
sections, checklist quantities, files, `prefill`. The MAP gives `render.block`
without scoping. Chose a subset (required, optional, email, hidden, tel, date,
time, number, url, password, textarea, select/radio/checklist, max, min,
pattern, placeholder, value, prefill). Fix: the MAP should say how much of the
form grammar is in scope for W4, or split `forms` (see section 4).

### Minor

G-19. `cookie_cap` pattern cannot express today's `a|b` or `a+b` forms; the
form-targets actions gate on three capabilities. Used `gate` only.

G-20. Action param `in` has values body/query/path/any? I used `any` for
legacy params that arrive either way. The schema accepted it; semantics not
stated beyond the enum.

G-21. Legacy action params reshaped: `file` became `form`. Old callers break.

G-22. Form events file (stats) is replaced by log fields `forms_outcome` and
`forms_form`. The `stats` module must read them; the MAP does not say so.

G-23. Dotfile `.secret` (the legacy key) cannot be imported: `site_rel_file`
forbids dot files. Existing tokens simply stop verifying (acceptable: a
token lives at most two hours).

G-24. `imports` cannot transform values: smtp.conf's `auth: 1` and its tls
spellings do not map to my `choice` values. Imported `tls` may be invalid;
`Handlers.pm` falls back to `starttls` (never to plain). Documented in README.

G-25. `sendmail` method of form-smtp.pl dropped: it needs `process.exec` and
an exec profile the MAP does not list. `password_file` dropped (secrets).

G-26. Net::SMTP STARTTLS upgrade is not in the `net->connect` API; with
`direct` egress the library does it itself. I chose `direct` because the spec
has no hand-over of a connected socket for an upgrade. Debian package names for
`IO::Socket::SSL` and `Authen::SASL` are from memory (`sbom-deps.json` lists
only some).

G-27. `i18n` keys built at runtime (`forms.refused.$code`) cannot be checked by
C-18's static key check; I tested the key set in `t/50-submit.t` instead.
Manager page static text is English literal, against I-1 (pages are markdown
files with no `$ctx->t`).

G-28. Audit: today's handler writes one row per submission; AC-3 says core
audits only mutating actions, and a route is not an action. Chose an explicit
`$ctx->audit->record(action => 'submit', origin => 'form')` and declared
`audit_actions`/`audit_origins` in `legacy_names`. Not verified that core
accepts a route-written row.

G-29. Request cap: the route has `max_body_kb` 1280 but today's limit is
configured elsewhere; unclear if core clamps to a ceiling.

G-30. `when.path_prefix: ["/"]` is the only way I found to say "every path";
unclear if `/` is a valid prefix for every page.

## 4. Missing capabilities and points

- Core-minted visitor/CSRF token for public forms (G-01), and a core signing
  service (G-02).
- `$ctx->random_bytes` (G-03).
- A service-call contract between modules (G-04).
- `content.changed` args and `content->read` ACL (G-06).
- `page.front_matter` in block args (G-05).
- `storage->read_jsonl` with offset/limit/filter (G-14).
- A per-call limit on `rate->hit` (G-08).
- A statement of which HTML tags and attributes a `sanitised` block may emit (G-13).
- Retention for personal data: `security.personal_data` has a `retention`
  field, but nothing runs it. I declared "no automatic expiry"; an owner
  wanting a retention period would need a `timer` or `content.changed`-style
  scheduled point. Not in the point catalogue.
- The kit: signatures and the generated conformance file (G-16, G-17).

Scope note: `forms` is about 4.7k lines of Perl today. A single module for
everything the MAP row lists (verify and opt-in flow, uploads, steps,
sections, `email_check`, notify "full" mode, thirteen actions) is more than one
author pass. I ported the submit path and left out seven actions, the verify
flow and uploads (recorded in the README). Suggest splitting into
`forms` (submit, block, storage), `forms-verify` (hold and consent) and
`forms-upload`.

## 5. Comparison with the worked example

Read after the draft was checked. Differences found:

- `t/00-conformance.t` is a two-line generated file (G-16). Mine differs.
- The example's tests use `test_site(modules => [...], mode => 'cgi'/'pool',
  stores => {...})` and `$site->request(...)`, `$res->access_record`,
  `$res->has_security_headers`. This is the kit API I had to guess (G-17).
  The example also runs every request in two adapters; my tests did not.
- Handler signature `( $ctx, $args )` with `$args->{params}` for actions:
  matches my reading. `$ctx->refuse(kind => msg, field => ...)` and
  `$ctx->decline`: match.
- `$ctx->storage($area)->cached($rel, \&parse)` and `read_text` returning
  undef for a missing file: match.
- Manifest: the example gives `i18n.languages`; mine has only `default`
  (valid). It uses `when.storage_nonempty` to skip a module with no data; I
  did not use it (the route must always be loadable). It uses
  `execution: inline` for an in-process hook; I used `warm_fork` for the
  route (R-10), which matched the rule.
- The example's per-row "what changed" table (ENV -> `$ctx->request`, `open`
  -> storage, print -> response, audit by core) is the same set of F-rules I
  worked from; I had applied them.
- Files the example includes that I had not predicted: none beyond G-16.
- What the example does not cover and I needed: a route handler, a block, a
  secret, `rate`, `mail`, `service`, `lifecycle`, io_deps. The example is
  in-process with no secrets, so every question in G-01 to G-04 stays open.
  A second worked example with a public POST route and an isolated module would
  remove most of the blocking items.

## 6. Authorability rating: 6 of 10

For:

- The spec's structure (steps 1 to 7, forbidden patterns with numbers,
  capability table, per-point contracts) let me produce a validating manifest
  and conforming handler code with few passes. The schema validator and
  `perl -c` caught real errors early. The F-rules were precise enough to find
  and fix a violation by reading (F-14).
- The hostile-input rules (S-*, N-*, input caps, `refuse` kinds) told me what
  to test.

Against:

- Four blocking gaps, all on the public-POST path: the token, the key, the
  random source, the cross-module call (G-01 to G-04). Each is where this
  feature is hardest, and where a second author would diverge from me.
- The MAP row for `forms` does not match what the code needs (G-15) and
  contradicts the tier rules (G-02).
- Test authoring depends on a kit whose signatures are unwritten (G-16, G-17),
  so tests that "run standalone" meant writing a fake context (`FakeSite.pm`,
  about 300 lines) that an official kit would replace. A different author
  would write a different fake and could pass tests the real kit would fail.
- The one worked example covers none of: routes, blocks, secrets, rate,
  isolated tier.

A second author given the same spec would very likely produce a different
token design, a different service call to `handlers`, and a different tier,
so the modules would not be interchangeable.
