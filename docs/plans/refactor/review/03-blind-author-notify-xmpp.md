# Blind authoring test: `notify-xmpp` from the spec alone

Author: an AI agent given the spec and the current implementation only.
Module: `tmp/blind/notify-xmpp/`.

## Summary

1. A complete module was written: manifest, 5 packages, i18n, 3 docs, 5 test files.
2. The manifest validates (`tmp/blind-validate.pl`, which reuses `schema-check.pl`'s validator; `schema-check.pl` itself only checks the fixed examples and takes no argument). `perl -c` is clean on all five packages; `en.json` parses.
3. The pure and fake-client tests run today and pass (`t/10-pure.t`, `t/20-send.t`, `t/40-security.t`: 66 + 25 tests). `t/00-conformance.t` and `t/30-channel.t` need the kit and were not run.
4. The shape of the module (points, capabilities, class) was decidable from MODULE-MAP in minutes. The hard part was everything the map and catalogue do not say about a module-defined point (`notify.channel`) and about a library that does its own sockets.
5. 31 guesses are logged below; 6 are blocking (the module cannot be proven correct without a spec ruling), 14 are material, 11 minor.
6. Three capabilities the module needs are missing from the context API: a per-call deadline, a socket/DNS recorder or pre-flight for `io_deps`, and a way to read another store's legacy file during migration.
7. Rating: 3 of 5 for authorability. Mechanical parts are excellent. The security model has a hole exactly where this module lives (egress through `io_deps`).
8. Protocol note, disclosed: the authoring guide is one file. My single Read of it, made to get the procedure, returned section 11 (the worked remap example, including full code and tests) before I wrote any file. The draft's structure (pure package, handlers, test split) was therefore influenced by it. The prohibition on reading the example until a first draft exists cannot be kept by an agent that follows "read the guide first". Fix: move section 11 to its own file.

## What was built

| File | Purpose |
|---|---|
| `module.json` | id `notify-xmpp`, bundled, off by default, `legacy_key` `extensions/notify-xmpp.pl`, depends on `notify`, capabilities `net.socket` (elevated), `secrets.own`, `config.read`; `io_deps` Net::XMPP and Net::DNS; 8 config keys; secret `password`; action `notify-xmpp-test`; `extends` `notify.channel` key `xmpp` with handlers `deliver` and `status`; budgets |
| `lib/Lazysite/Mod/NotifyXmpp.pm` | entry, `$VERSION` |
| `.../Pure.pm` | JID, host, port, nick validation; endpoint decision (SRV only when neither host nor port named); SRV selection; body clean-up; retry classes |
| `.../Send.pm` | the one delivery flow used by real notices and the test; takes an injected client and i18n function; never dies; returns stage, error, retry |
| `.../Client.pm` | the only package touching Net::XMPP and Net::DNS (lazy `require`) |
| `.../Handlers.pm` | `deliver`, `status`, `test`, `validate_jid`, `validate_nick` |
| `i18n/en.json` | 35 keys |
| `README.md`, `CHANGELOG.md`, `SECURITY.md` | with a 9-row threats table naming tests |
| `t/` | conformance one-liner; pure unit; fake-client flow; kit black-box; security |

Behaviour kept from today: SRV only when host and port are both blank, `.` target refused, tight DNS timeouts, staged test report, awaiting a server refusal only in the test, presence-subscription step that approves only the configured recipient, unconfirmed MUC join, failure audit row, nick defaulted from site name.
Behaviour dropped or changed: whole-operation `alarm 15` (now a cooperative 10 s budget), per-type `xmpp` templates (see G-12), the `$XMPP_SENDER`/`$SRV_RESOLVER` globals (replaced by an injected client), reading of `lazysite/notify-xmpp.conf` (see G-9).

## Guesses log

Severity: B blocking (needs a ruling to be correct), M material (a different guess changes behaviour or the manifest), m minor.

### The module-defined point `notify.channel`

| # | Sev | Spec location | Unclear | Chose | Suggested fix |
|---|---|---|---|---|---|
| G-1 | B | 6.3 module-defined table; schema `extends` | The handler names of `notify.channel` are never given. The row lists args `{ notice, recipient }` and returns `{ ok }` or `{ ok => 0, error, retry }`, but not what the handler is called. The owner's manifest (`notify`) is not in the spec, so `defines_points[].handlers` cannot be read either | `deliver` | State the handler list in the 6.3 row for each module-defined point (as `handlers.type` does with `parse`, `on_save`, `on_delete`, `deliver`). Better: ship a skeleton `notify` manifest in the spec |
| G-2 | B | same | The shape of `notice`: what fields exist, whether the text is already rendered per channel. Today `Notify.pm` renders per-channel templates (`default.xmpp`, `submission.xmpp`, `.full`) and truncates by endpoint | Read `$notice->{text}`, fall back to `message`; template rendering assumed to stay in `notify` | Give the notice an args schema in the catalogue; say which module renders per-channel text |
| G-3 | M | 6.3, MODULE-MAP row for `notify` | `recipient`: today XMPP has exactly one configured recipient ("per-user addressing is a future feature", `notify-xmpp.pl:10`). The row passes a recipient. Whose wins? | Configured `to` always; `recipient` ignored | One sentence: a channel with its own recipient config ignores `recipient`, or `recipient` is authoritative |
| G-4 | M | same | Today the notify report asks "would XMPP be reached, and if not why" (`route_report`, `Notify.pm:898-936`, `_xmpp_conf_state`). No point or handler for a channel's readiness exists | Added a second handler `status` returning `{ ok, reason }` | Add an optional `status` handler to the `notify.channel` definition, or say the report is gone |
| G-5 | M | 6.3 notify.channel row | `retry` semantics: who retries, how often, what the outbox does at the limit. Today delivery is strictly best effort, no retry | `retry` true for connect, endpoint, timeout, send faults; false for auth, bad address, refused recipient | Define the outbox contract (limit, back-off) or state that `retry` is advisory |
| G-6 | m | MODULE-MAP row 75 | The `data` payload of an `extends` entry for `notify.channel` (`label`, `cap`, ...) is not listed; `handlers.type` has one | `data: { label: "XMPP" }` | List the data keys per point |

### Capabilities, egress and the `io_deps` hole

| # | Sev | Spec location | Unclear | Chose | Suggested fix |
|---|---|---|---|---|---|
| G-7 | B | 8 (`$ctx->net`), 9.4 `io_deps`, 17 F-03, MODULE-MAP row | The map gives both `net.socket` and `io_deps` Net::XMPP. If the library opens its own socket, `$ctx->net->connect` is never called, so core's host rules are never applied (9.3 EG-1 "every other outbound connection through `$ctx->net` or a declared `io_deps` module" makes `io_deps` an exemption). C-16 ("remove each capability, assert the call dies") cannot test a capability the code never uses via `$ctx`; CAP-3 would warn "declared, never used". The one elevated capability this module holds is therefore unenforced | Declared both; used no `$ctx->net`; documented the limit in `SECURITY.md` | Either define a pre-flight (`$ctx->net->check($host,$port)`) that an `io_deps` user MUST call, and make C-16 cover it, or state that `net.socket` under `io_deps` is review-only and give it its own review line. Best: `$ctx->net->connect` returning a connected socket that a library can be handed (Net::XMPP/XML::Stream cannot take one, so this needs a spike) |
| G-8 | B | 9.3 `egress`, schema `operator_hosts_from` | The XMPP endpoint comes from three places: `notify_xmpp_host`, the domain part of a JID in a config key, and an SRV record answered by DNS. `operator_hosts_from` names config keys holding hosts. A JID is not a host, and an SRV target is in no key | Listed `notify_xmpp_host` and `notify_xmpp_jid` | Define how a host is derived from a `text` key (a `host` type exists; a JID type does not), and say whether DNS-discovered targets are allowed under `egress.operator`. Also: the port is not part of the policy at all |
| G-9 | B | 12.3 MG-3, 3.1 `storage`, schema `storage.path` | Today settings live in `lazysite/notify-xmpp.conf`, a single file beside `lazysite.conf`, with the password inside. The module needs them in `lazysite.conf` keys plus a secret. MG-3 limits migrations to `$ctx->storage`, `$ctx->config`; a storage `path` must be a directory with a trailing slash, so the legacy file cannot be declared as an area. No migration can read it. MODULE-MAP notes this for `aliases` (a `pre` migration) but gives no mechanism | Wrote no migration; documented "re-enter once" in README and CHANGELOG (an operator-visible regression) | Add a `legacy_names.config_files` field with a core-provided one-shot import (key map plus secret destination), or allow `storage` to name a single legacy file read-only for migrations |
| G-10 | B | 8 `$ctx->secrets`, 7.5 CF-4, schema `config_key.secret` | How does an operator set a secret? `secrets` declares names; `config.keys` has `password` type and a `secret: true` flag; nothing links them. `$ctx->secrets->put` exists but a module has no UI path that calls it without a handler that first receives the password through another route | Declared secret `password` and config key `notify_xmpp_password` (type `password`, `secret: true`) and assumed core stores a `secret:true` key under the secret of the same suffix. Handlers read `secrets->get('password')` only | Say in 7.5 that a `secret: true` key named `<ns_>_<name>` is stored in secret `<name>`, or add `secret: "<name>"` to the key schema |
| G-11 | M | 9.1 | `config.read` needed to read `site_name` (nick default); MODULE-MAP lists only `net.socket` and `secrets.own` for this module, and does not list `api.action` | Added `config.read` and `config_reads: ["site_name"]`; added `api.action` | Map says "No module needs a point outside the catalogue": true, but the map's own rows are incomplete. Regenerate the map's capability and point columns from the manifests. Also say which core keys are readable at all (U-10 in the map) |
| G-12 | M | 8 | No deadline primitive. Today `alarm 15` covers DNS plus connect plus send (`Notify.pm:1271-1272`); F-07 forbids `local $SIG{...}`, F-16 forbids `sleep`/busy waits. Net::XMPP `Process(0.5)` is a blocking library call in a loop (used for the roster wait and the refusal wait) | Cooperative budget checked between stages; bounded `Process` slices; Net::XMPP Connect has its own socket timeout (not verified) | Provide `$ctx->deadline($seconds, $code)` that core implements (it may use alarm), and say whether F-16 covers loops over a library's timed poll |
| G-13 | M | 6.3 notify.channel row vs 6.2 | The row says ceiling 10 s and a 10 s class, but 6.2 says background handlers get "the declared `timeout_s`" and other rows say "excluding egress waits". Is 10 s inclusive of network time? Today's alarm is 15 s | Treated as inclusive; 10 s budget (a cut from 15). `budget.hooks.notify.channel.p99_us` set to 20000 meaning own work against a fake client, since 10_000_000 would make C-22 vacuous | Say whether point ceilings include egress waits; say what C-22 measures for a network-bound background point |
| G-14 | M | 14.1 kit, C-17 | No recorder for `net.socket` or DNS (`fake_http` is HTTP only). A kit black-box test that sends a notice would open a real socket via Net::XMPP, failing C-17 | Wrote the wire flow against an injected fake client (my own seam); kit tests only drive paths that stop before the wire | Add `fake_net()`; and for `io_deps` libraries, a convention for substituting the library (for example `Lazysite::Module::Test::stub_io_dep('Net::XMPP', $fake)`) |
| G-15 | M | 14.1 | The kit cannot dispatch a module-defined point or hand `notify.channel` a notice; no `$site->dispatch_point`. Same for planting a module secret (`canary_secret()` exists, `set_secret` does not) | `t/30-channel.t` and T6 use only the action and a guessed `$site->set_secret` | Add `$site->dispatch($point, \%args)` and `$site->set_secret($id, $name, $value)` |
| G-16 | m | 14.2 C-16 | C-16 removes each capability and asserts the paths fail with `capability_denied`. `secrets.own` and `config.read` are testable; `net.socket` is not (G-7) | none | See G-7 |

### Manifest and layout detail

| # | Sev | Spec location | Unclear | Chose | Suggested fix |
|---|---|---|---|---|---|
| G-17 | M | 3.2 N-1, N-3 | Namespaces `notify` and `notify-xmpp` overlap: `notify-xmpp-test` is `<ns>-<rest>` for both. N-3 says "unique" but is silent on prefixes; the registry rule is "for some ns" | `namespaces: ["notify-xmpp"]` | State that a namespace may not be a hyphen-prefix of another, or that the longest match owns the name |
| G-18 | M | 7.5 CF-3 versus 6.1 | "`validate` handlers are pure functions of the value" versus "every handler is called as `handler($ctx, $args)`". Arg name for the value is not stated | `handler($ctx, { value => ... })`, returns undef or a message | Specify the validator signature and return |
| G-19 | M | 7.5 CF-2, schema `toggle` | `toggle` uses `on`/`off` literals; the legacy conf and the schema default type allow boolean. Default `true` or `"on"`? | `default: true`, `on: "on"`, `off: "off"` | Say what the default of a toggle looks like |
| G-20 | M | 7.2 AC-3, 7.2 `mutates` | The test action sends a message but changes no state. Today it is `extension-action` (`mutates 1`, `instance_wide 1`, `manage_config`, `Actions.pm:845`). Does `mutates` mean state change or side effect? | `mutates: true`, `instance_wide: true`, gate `manage_config`, so core writes the audit row | Define `mutates` as "causes any external effect or state change" if that is intended |
| G-21 | M | 7.2 | An action cannot return a stage-by-stage failure as a success-shaped result and cannot declare extra refusal fields. `refuse(kind, message, %extra)` exists but `refusal_kinds` maps a kind to one HTTP status, and a failed test is not an HTTP 5xx in spirit | Declared kind `notify_xmpp_failed` as `502 Bad Gateway`, carrying `stage`, `steps`, `sent` in the extras | Say whether a "test failed" result should be a refusal or `ok` with `ok: 0`; `refusal.kind` names have no namespace rule either |
| G-22 | M | 6.3 `manager.page`, 4.1 configure | The legacy "Send a test notification" button comes from the extension descriptor's `actions` with `needs`. In the new spec an action exists but nothing attaches a button to the generic config form; the schema has no `button` or `config.actions` | No manager page written; README tells the operator to use the action | Add `config.actions: [{ action, label, needs }]` to the schema or require a manager page and show one |
| G-23 | m | 8 `$ctx->audit`, 5.14 | Legacy audit rows carry `origin` `test` for the test button; the frozen origins are `ui api dav mcp cli install`. Which origin does a background channel failure carry? | `$ctx->audit->record(action => 'notify', target => 'xmpp -> to', status => 'failed', detail)` | Define origin for non-door callers (job, hook) |
| G-24 | m | 13 I-2, 13 | i18n key charset: keys are `<ns>.<area>.<name>`; the namespace has a hyphen. File format flat or nested not stated (the remap example is flat) | flat, `notify-xmpp.step.library_ok` | State the format and that a hyphen is allowed |
| G-25 | m | 3.1 `security.handles_credentials` | Not defined. It could mean "reads user passwords" (S-11) or "holds a credential for a third party" | `true` (it holds an account password) | Define the field |
| G-26 | m | 11 P-6, 17 F-06 | Does compile CPU (C-23) include lazily required `io_deps`? `Net::XMPP` is large (not measured). Is a static `require Net::XMPP` inside a function permitted by F-06 ("require of a computed name")? | Lazy static `require` in `Client.pm` only; `compile_cpu_ms: 30` and `rss_kb: 2048` are **estimates with no measurement** | Say that lint allows a static `require` of an `io_deps` module, and that C-23 is measured with the library loaded in a delivery |
| G-27 | m | 11 and 9.1 write class | `net.socket` is elevated but not write class. Fine here, but S-10/10.3 says write-class capabilities are removed in the page worker. A hook handler on `content.changed` could therefore open sockets in a page worker | none (no effect on this module) | Confirm intended |
| G-28 | m | `module.json` `depends` | `notify` is a W4 `system` module not yet built; a depends range `^1.0` assumes its version | `^1.0` | Fine, but the map should list module versions |
| G-29 | m | 4.1 enable vs `deps.perl` | `deps.perl[].min` optional; no minimum known for Net::XMPP | omitted | none |
| G-30 | m | 15 DOC-4, C-20 | "Generated reference current": what generates it, and must README repeat the interface table? Remap's README repeats it | repeated | Say whether the README table is generated |
| G-31 | m | 3.1 `lifecycle` | Whether `lifecycle.configured` should run a connectivity probe (LC-4 permits egress there for `egress.*` holders, but `net.socket` is not `egress.*`) | not used; test is the action | Say whether `net.socket` holders may also use `configured` |

## Missing capabilities, hooks and context calls

1. A deadline primitive (`$ctx->deadline`), because whole-operation timeouts cannot be written without `$SIG` (G-12).
2. `$ctx->net` pre-flight or a socket handoff for `io_deps` libraries (G-7, G-8).
3. A legacy-config import mechanism for migration (G-9).
4. A DNS call (`$ctx->net->resolve_srv`): SRV discovery is a core need of any XMPP/SIP/IMAP-style module and today needs Net::DNS under `io_deps`.
5. A channel readiness handler (`status`) on `notify.channel` (G-4).
6. Kit: `fake_net`, `stub_io_dep`, `$site->dispatch`, `$site->set_secret` (G-14, G-15).
7. A config-form action button (G-22).
8. `request.body`, `jobs.enqueue`, `rate.limit`: not needed; the point is background and outbox-driven.

No new injection point was needed beyond the ones the map names. The gaps are all in the context API, the kit and the manifest vocabulary.

## Comparison with `spec/examples/remap` (read after the first draft)

| Aspect | remap | notify-xmpp (mine) | Reading |
|---|---|---|---|
| Layout | Rules (pure), Handlers, entry | Pure, Send, Client, Handlers, entry | Same pattern; I added `Send` and `Client` because of the library seam. The example's single shared pure package was a good template for the guide's advice |
| i18n | flat keys `<ns>.<area>.<name>` | same | Matches; my guess G-24 was right |
| Manifest fields | no `deps`, `io_deps`, `egress`, `secrets`, `config`, `depends` | all of those | The example does not exercise the fields that matter most for security-sensitive modules; this is the example's gap, not mine |
| Security tests | black-box with the kit, hostile corpus | mostly pure plus a source scan, kit part guessed | The example's tests are only possible because remap's logic is reachable by a request. A background module needs a documented pattern for tests (fake client seam) |
| `SECURITY.md` | table of Threat, Control, Test | same columns, plus a stated enforcement limit | Matches the required form |
| Manager page | ships `manager/remap.md` | none | Remap's button comes from the page; mine has no page (G-22) |
| Version/budget | `p99_us` 300 equals the point ceiling | 20000 where the ceiling is 10 s | Shows G-13 |
| Handler signature | `($ctx, $args)`; actions read `$args->{params}` | same | Matches |

The same-looking structure is partly cause and partly effect: I had read the guide's section 11 before drafting (see summary item 8), so agreement here is weaker evidence than it appears. The differences are the evidence: they all come from fields and points remap does not use.

## Rating of authorability: 3 of 5

What worked, with reasons:

- The decision phase was fast: MODULE-MAP named the id, class, wave, point, capabilities and `io_deps`; the schema and 3.3 rules made the manifest mechanically checkable; the procedure in the guide has a clear order; the forbidden-pattern table (F-01 to F-20) stopped me reproducing five habits from the old code (alarm, `%ENV`, `open` of the conf, `Lazysite::Util` logging, hook globals).
- The schema is strict and my validator run caught nothing, which is evidence the field descriptions are good enough to write to.
- The 17 forbidden patterns and 30 conformance checks gave a concrete to-do list, which is what the tests and `SECURITY.md` rows were built from.

What did not:

- Module-defined points are specified from the owner's side only (6.4); a contributor cannot learn handler names, args schema or data keys (G-1, G-2, G-4, G-6). Two of the six blocking guesses (G-1, G-2) sit here, and G-4 and G-6 beside them.
- The security model has a gap where outbound non-HTTP I/O lives. EG-1 and 9.4 let `io_deps` bypass `$ctx->net`, so the module's single elevated capability is not enforceable or testable by the kit (G-7, G-8, G-14, G-16). The owner requirement (capabilities checked, security tests in the kit, budgets per module) is met for the config, secret and action surface but not for the socket surface.
- Secrets and legacy settings have no bridge from today's per-extension config file to the new keys and secret store (G-9, G-10). A real author would ship a regression (settings lost on upgrade) or invent a mechanism.
- Timeouts: the spec forbids the only tool Perl gives for them and offers no replacement (G-12).
- The kit does not cover background points or secrets, so a module like this cannot show conformance by the spec's own tests (G-14, G-15).
- The guide's worked example sits in the same file as the procedure, defeating a blind test (summary item 8).

Costs of the suggested fixes: G-1, G-2, G-6, G-10, G-17 to G-21, G-24, G-25 are sentences or schema fields. G-7, G-8, G-12 need a core feature (a pre-flight check, a deadline call) and are the ones to rule on first. G-9 needs a small core import step. G-14 and G-15 are kit work in phase 1.

## Not verified

- Net::XMPP's Connect timeout parameters and its memory cost. The budget numbers `compile_cpu_ms: 30`, `rss_kb: 2048` are estimates, not measurements, because the library is not installed here and the kit is unbuilt.
- That `manage_config` is the right gate name in the new registry (taken from the legacy `extension-action` row at `ControlApi/Actions.pm:845`).
- Whether `site_name` is a readable core key (map item U-10 leaves the key set open).
- No network connection was made; `Net::XMPP` was never loaded (the fake client replaces it in the runnable tests).
