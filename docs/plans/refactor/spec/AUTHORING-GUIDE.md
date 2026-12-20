# Authoring a lazysite module: the procedure

Status: **PROPOSED** together with `MODULE-SPEC.md` (core API 1.0, spec draft
4). The tools named here (`lazysite module new|validate|lint|conform|bench|digest|review`,
`Lazysite::Module::Test`) are specified, not built; `MIGRATION.md` phase 1
builds them.

This guide is for an AI agent asked to create a module or to move a current
feature into one. Follow the steps in order. Each step names the spec sections
to read; read them at that step, not from memory. Two complete modules built with
this procedure are in `WORKED-EXAMPLE.md` (`remap`; `contact-relay`, a public
form with egress core performs), with the declaration of a program module in
its section 14; read it after your first draft of the manifest, to compare,
not before.

## 1. Before you start

1. Read `MODULE-SPEC.md` sections 0 to 3 (conventions, glossary, layout,
   manifest). Do not skip the glossary: "module capability" and "user
   capability" are different things, and so are "elevated" and "isolated".
2. Look the feature up in `MODULE-MAP.md`. If it is there, the target module id,
   class, tier, wave, dependencies, points and capabilities are already
   decided: use them, and stop to ask if you think one is wrong. If it is not
   there, you are writing a new module; continue.
3. List what the feature must do and, for each item, the point in the catalogue
   (`MODULE-SPEC.md` 6.3) where core or another module will call you. If an item
   has no point, **stop**: do not work around the gap by reading `%ENV`,
   wrapping core code or patching a package. File a new generic point as
   `MODULE-SPEC.md` 6.6 describes (ruling 370) and wait for it. The same holds
   for a missing capability, exec profile, kit helper or a `MODULE-MAP.md` row
   that cannot be built as written: stop, record what is missing and what you
   would need, and do not invent a mechanism.
4. Check the size: one responsibility, small enough that the manifest, the code
   and the tests fit in one reading. If two features meet, consider a glue
   module (`MODULE-SPEC.md` 5.2).
5. Work out the tier (`MODULE-SPEC.md` 10.3): if the module needs a socket of
   its own, a program or a library that does its own I/O, it is **isolated**
   and runs in a module worker under a uid of its own, with no view of the
   site tree; write it the same way (every `$ctx` call, storage included, is
   served by core; programs run in your `work` area, 9.5), add the
   `isolation` block, and expect no `hot` point. Isolated modules are refused
   on hosts without systemd (10.3 T-5), so a feature every site needs avoids
   the isolated tier where it can: HTTP through `$ctx->http` (core performs
   it) and secrets do not isolate a module.

## 2. Name it

- Id: lower case, hyphens, 2 to 40 characters, unique. Package root
  `Lazysite::Mod::<CamelCase>` (`bad-url-blocker` gives `BadUrlBlocker`).
- Namespaces: usually just the id (`MODULE-MAP.md` names the exceptions). Every
  action, MCP tool, config key, storage directory, route, cookie, log field,
  front-matter key, refusal kind, audit action, rate bucket and gate flag you
  add must start with a namespace (`MODULE-SPEC.md` 3.2). Published names
  outside your namespace are allowed only if they are frozen names you are
  taking over (`legacy_names`).
- Class: `bundled` unless the module is needed for every site (`system`, only
  with a policy entry) or ships in its own package (`separate`).
- Version: `1.0.0` for a first version.

## 3. Generate the skeleton

```
lazysite module new <id> --class bundled --points request.unmatched,api.action
```

The generator writes `modules/<id>/` with `module.json` (every required field,
the points you named wired to stub handlers, their contribution capabilities,
a `budget.hooks` key at the ceiling for each point that has one),
`lib/Lazysite/Mod/<Name>.pm` with `$VERSION`, `lib/Lazysite/Mod/<Name>/Handlers.pm`
with one stub per handler, `i18n/en.json`, `README.md`, `CHANGELOG.md`,
`SECURITY.md` with an empty threats table, and `t/00-conformance.t`, which is
generated and never edited. The skeleton passes `lazysite module validate` and
fails `conform` until you fill it in, on purpose: the failures are your to-do
list.

## 4. Write the manifest

Read `MODULE-SPEC.md` 3.1 (fields), 3.3 (cross-field rules), and section 7 for
each contribution kind you use. Then, in this order:

1. `contributes`: one entry per thing core calls you for. Every hook carries
   `when` (R-18): methods, path prefixes, a front-matter key, a non-empty
   store, a config value, a gate flag or a response status, so the dispatcher
   skips you without loading your code. For ordering use `before`/`after` with
   module ids; there are no numeric priorities.
2. `storage`: one area per kind of data, with its `backup` class; mark caches
   `rebuildable`. Windowed counters go in `rate_buckets`, not storage.
3. `config.keys` and `secrets`: every key you read, typed; a `password` key
   names its secret (CF-4). Legacy config files and switches: `imports`
   (12.4).
4. `capabilities`: the contribution capability of every point you use (6.3
   "Contributes with"), then the **smallest** set of service capabilities: for
   each `$ctx` method your code will call, the capability in `MODULE-SPEC.md` 8.
   For each elevated one add a line to `SECURITY.md` saying why, and expect an
   owner ruling for the policy file (9.2).
5. `isolation` (isolated tier only): `egress` `none`, `brokered` or `direct`
   (with `direct_reason` and the `io_deps` entry, or a `deps.bins` program
   whose profile has network), `dns`, and `max_concurrent`.
   Keys you sign with go in `crypto_keys` (`crypto.own`); never store a key
   in your own storage. Another module's service: `depends`, `uses_services`
   and `service.call` on your side, your id in its `callers` (D-3).
6. `performance`: `preload: "pool"` only with a `hot` handler (and then you
   must); `file_scope_state: "none"` unless you truly need registered state;
   budgets at or below the ceilings the schema enforces (6.2, 6.3).
7. `security`: `handles_credentials`, `writes_site`, `personal_data`.
8. `files_sha256`: run `lazysite module digest modules/<id>` last, after every
   file is final.

Run `lazysite module validate modules/<id>` after every change to the manifest.

## 5. Write the code

Read `MODULE-SPEC.md` 8 (context), 10 (security), 11 (performance), 17
(forbidden patterns).

- Every handler is `sub name { my ( $ctx, $args ) = @_; ... }`.
- Keep pure logic (parsing, matching, computing) in a package with no `$ctx` and
  no I/O, and pass the time in as an argument (F-21), so it can be unit-tested
  and shared by every handler.
- Reach everything through `$ctx`: the request, identity, config, storage,
  content, secrets, outbound calls, rate counters, gates, mail, logging, the
  response. Never `open`, `%ENV`, `print`, `exit`, `system`, `time`, `LWP`,
  `Lazysite::Util`.
- Decide-point handlers return a response or `$ctx->decline`; anything else is
  a fault. Filters return a value of the type they were given. Actions return
  `$ctx->ok(...)` or `$ctx->refuse($kind, $message, ...)`.
- Handlers that run in the page worker get a read-only context (10.4): no
  durable writes there; enqueue a job or use `$ctx->rate` and `$ctx->gates`.
- Per-process caching: `$ctx->storage($area)->cached($file, \&parse)`; never a
  file-scope hash.
- Every message a person reads comes from `i18n/en.json` through `$ctx->t`.
- A public form posts to a route with `csrf: "visitor_token"`; the block emits
  `$ctx->visitor_token->field($form_id)`. Random values come from
  `$ctx->random_bytes`, signatures from `$ctx->crypto` (8.5, 8.6).
- Call functions of your own packages by their full name; a method call on a
  package name held in a variable is refused (F-07). Catch `egress_*` errors
  where a remote failure is an outcome, and rethrow the rest (`die $err`).
- A rate allowance spent only on success: `rate->peek` before, `rate->hit`
  after (8.5).

Run `lazysite module lint modules/<id>`.

## 6. Write the tests

Read `MODULE-SPEC.md` 14.

- `t/00-conformance.t` is generated; do not edit it, and do not wrap it in a
  skip: its whole text is in 14.3 GT-1. Core's gate runs its own conformance
  suite, fixtures and bench from core's tree (14.3).
- Use only the kit calls listed in 14.1, with the signatures given there.
- A unit test of the pure logic (no kit needed).
- Black-box tests through `test_site`: the behaviour, off-means-off, both
  adapters (`mode => 'cgi'` and `'pool'`) when you keep per-process state; use
  `set_clock`, `address =>`, `set_secret`, `dispatch`, `module_calls`,
  `rate_state`, `gate_state` and `migrate` instead of reaching into files.
- Module-specific security tests for each row of your `SECURITY.md` threats
  table that the generic corpus does not cover.
- No network: `fake_http`, `fake_net`, `stub_io_dep`.

## 7. Write the documents

`README.md` (purpose, operator steps, generated interface table),
`CHANGELOG.md`, `SECURITY.md` (assets and authority, tier, elevated
capabilities and why, threats, controls, tests, data held). `MODULE-SPEC.md` 15.

## 8. Run everything

On ai-dev and similar shared hosts, keep to one CPU at low priority; the
wrappers do this for you.

```
lazysite module validate modules/<id>
lazysite module lint     modules/<id>
prove -l -r modules/<id>/t
lazysite module conform  modules/<id>
lazysite module bench    modules/<id>
lazysite module digest   modules/<id>
lazysite module review   modules/<id> --since <ref>
```

`bench` reports against core's baseline for the module; it never writes one.
Baselines are measured and committed by core's gate job (14.3 GT-4). `review`
prints the checklist the second party approves (10.5 PV-3).

## 9. Checklist

Copy into the change description and tick each line.

- [ ] Feature looked up in `MODULE-MAP.md`; id, class, tier, points, capabilities as mapped (or a new module justified)
- [ ] Every point used is in the catalogue at `core_api`; no workaround for a missing point
- [ ] Every point's contribution capability declared
- [ ] Every name inside a namespace, or a frozen legacy name
- [ ] `module.json` validates; no unknown fields; `files_sha256` current
- [ ] Capabilities minimal; each elevated one explained in `SECURITY.md`
- [ ] Isolated tier: `isolation` block; no `hot` point; programs only through their exec profile, credentials through `secret =>`, tests with `fake_exec`
- [ ] Every route: access declared (public with a reason); `csrf` declared (`visitor_token` or `signed_body` on a public non-safe route, R-25); body cap
- [ ] Every action: gate, `mutates` (any state change or external effect), params with schemas
- [ ] Every hook carries `when`
- [ ] Decide handlers return a response or `$ctx->decline`
- [ ] No durable write in a page-worker handler
- [ ] No forbidden pattern (lint clean)
- [ ] No file-scope state, or registered
- [ ] All text through `i18n/en.json`
- [ ] Storage areas declared with `backup`; imports and migrations for any format or path change; idempotent
- [ ] Own tests pass on both adapters
- [ ] README, CHANGELOG, SECURITY written

## 10. Spec sections by point

| If you contribute to | Read |
|---|---|
| `request.gate` | 6.2 (hot class), 6.3 request pipeline, 5.1 D-5, 11 P-1 to P-3, 17 F-17 and F-18 |
| `request.done` | 6.2 (post class), 8.5 rate and gates |
| `request.route` | 7.1, 10 S-2 to S-5, 10.4, 3.3 R-8 to R-10 and R-19 |
| `request.unmatched` | 6.3, 11 P-8 |
| `identity.provider` | 6.3 identity, 8.8 `$ctx->provider_session`, 10 S-11 |
| `page.gate`, `page.output` | 6.3 page serving, 3.3 R-15 and R-16, 10 S-14 |
| `page.source`, `markdown.block`, `template.var` | 6.3, 11 P-9 and P-10 |
| `api.action`, `mcp.tool` | 7.2, 7.3, 10 S-3, S-4, S-7 |
| `content.changed` | 6.3, 6.2 background class |
| `scheduler.job`, `daemon.service` | 7.6, `CORE.md` 5.11 |
| `cli.verb`, `ops.check` | 7.6 |
| `handlers.type`, `mail.transport`, `notify.channel` | 6.4 (each point's contract), 5.1 D-2 |
| storage of any kind | 12 |
| anything with egress, sockets, programs or `io_deps` | 9.3 to 9.5, 10.3 |

## 11. Mistakes agents make, and what catches them

| Mistake | Caught by |
|---|---|
| Reading `%ENV` or printing headers because the old code did | lint F-04, F-05 |
| Calling a `Lazysite::` helper seen in the old tree | lint F-08 |
| Inventing a priority number to run first | schema (no such field); use `before`/`after` |
| A file-scope hash as a cache | lint F-15; C-24 carry-over probe |
| A hook without `when` | schema and R-18 |
| Returning `undef` or `''` from a decide handler | C-26: it is a fault |
| Declaring every capability "to be safe" | C-06 warning; review of `SECURITY.md` |
| Writing into another module's directory | R-12; `$ctx->storage` confinement; isolated workers have no view of the site tree |
| Writing to storage from a page hook | read-only context (CX-5); C-33 |
| A test that reaches the network | C-17 |
| An action or route name outside the namespace | N-1; C-02 |
| Editing `t/00-conformance.t` or committing a baseline | C-20; GT-4 |
| A home-made hidden-field token on a public form | R-25 (schema): `csrf` must be `visitor_token` or `signed_body` |
| A signing key kept in the module's own storage or config | review (S-22); keys belong in `crypto_keys` |
| A method call on a class name in a variable | F-07; lint pass 1 at load |
| A budget above the ceiling | schema |
| Treating a missing point as a reason to patch core | 6.6: stop and file the point |
