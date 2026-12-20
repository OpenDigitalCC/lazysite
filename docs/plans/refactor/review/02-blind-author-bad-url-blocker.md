# Blind authoring review 02: `bad-url-blocker`

Author: an AI agent working from `spec/` alone (plus the current implementation of the
feature). Output: `tmp/blind/bad-url-blocker/`.

## Summary

1. Built the full module: `module.json`, three code packages plus the entry package
   (568 lines), a migration, i18n, a manager page, five test files, README, CHANGELOG,
   SECURITY. Checked: manifest valid against the schema (validator from `schema-check.pl`,
   3 negative probes refused); `perl -c` clean on all code; `t/10-probes.t` (pure logic)
   runs and passes, 80 tests. The kit-based tests cannot run (kit not built).
2. The manifest and the handler contract were easy to author from the spec. The hot-path,
   stateful part was not: the spec had no answer for **where a hot guard may write**, and I
   departed from MODULE-MAP.md to resolve it (guess 2).
3. I counted 42 guesses, 11 of them design-level (guesses 2, 3, 4, 10, 18, 22, 26, 27, 29,
   31, 34). The main findings are a contradiction (P-1/C-29 against `request.guard` firing
   on cache hits), a hot-class rule a counting blocker cannot meet, the legacy-path
   migration that the context API cannot perform, and a kit that cannot set the visitor
   address or the clock.
4. Contamination to declare: `AUTHORING-GUIDE.md` is one file with the worked example
   (section 11) inside it. The Read tool returned the whole file, so I saw the remap
   example's code and manifest **before** my first draft. My layout (pure package plus
   handlers package, `when.storage_nonempty`, `$args->{params}`, `cached` with a parse
   callback, test structure) is partly copied from it. The "skip until after your draft"
   rule cannot be followed with a single file.
5. Rating: 6/10 for a hot, stateful module (8/10 for a remap-like cold module). Reasons at
   the end.

## 1. What I built

| File | Purpose |
|---|---|
| `module.json` | Class bundled, default enabled, namespace `bad-url`, `legacy_key`, 4 capabilities, 3 storage areas, 2 hooks, 4 actions (2 with MCP twins), 6 config keys, manager page, check, refusal kind |
| `lib/Lazysite/Mod/BadUrlBlocker.pm` | Entry package, `$VERSION` only |
| `.../Probes.pm` | Pure: the 34 built-in probe entries as data, detection, built-in switch-off by name, exemption parsing, loopback test, save-time faults as data, rolling-window and block-store logic, caps. No `$ctx`, no I/O, no clock |
| `.../Guard.pm` | Hot `guard` (request.guard) and cold `unmatched` (request.unmatched). Small, so the hot path compiles little |
| `.../Actions.pm` | `blocks`, `block`, `unblock`, `pattern_add`, three config validators, `check` |
| `migrations/1.0.0/pre-01-move-cache-counters.pl` | Moves the two `cache/bad-url-*.json` files into the new areas, idempotently |
| `i18n/en.json`, `manager/bad-url-blocked.md` | All handler text through `$ctx->t`; the page is the old special-cased "Blocked addresses" panel made a module page |
| `t/00-conformance.t`, `t/10-probes.t`, `t/20-guard.t`, `t/30-actions.t`, `t/40-security.t` | Conformance, unit, black-box on both adapters, actions, security rows |
| `README.md`, `CHANGELOG.md`, `SECURITY.md` | 11-row threat table, each row naming its test |

### Design decisions that differ from MODULE-MAP.md

MODULE-MAP row: points `request.guard, api.action, config.key, storage.area`; capabilities
`storage.own, acl.query`. My manifest differs:

- **Counting moved to `request.unmatched`**; the guard only refuses already-blocked
  addresses and is skipped (`when.storage_nonempty: "blocks"`) while nothing is blocked.
  Today `guard` counts, with a locked JSON read-modify-write per probe and an `lstat`
  walk (`site_has_file`) per probe (`lib/Lazysite/BadUrl.pm:46-83, 400-419, 458-499`).
  Neither fits the hot class (50 us, "no file read except memoised stat", 6.2). A request
  that reached `request.unmatched` is by definition not a page, file or alias, so the
  `site_has_file` walk and the own-address check in `validate_extra`
  (`BadUrl.pm:268-306`) are no longer needed. Behaviour changes are listed in CHANGELOG.md.
- Added capabilities `identity.read` (for `confined`, `user`, `signed_in`) and
  `config.write` (`bad-url-pattern-add` appends to the module's own key). The MAP omits
  both; it cannot be built without them.
- Added `manager.page`, `ops.check` and `refusal_kinds` contributions (old UI is an
  `extension.id === 'bad-url-blocker'` branch in `starter/manager/extension-config.md:299-313,
  838-895`; old check is `tools/lazysite-check.pl:3985`). The MAP lists neither.
- Added a `legacy_cache` storage area to make the migration possible (guess 18). Weak point.

### Unmeasured numbers

`compile_cpu_ms: 15`, `rss_kb: 512`, `cgi_modules_hot: 3` and the two hook budgets
(50 us and 300 us, the point ceilings) are **estimates with no measurement** behind them
(the bench tool is not built). The 15 and 512 follow the remap example's values, which I
had seen. I expect the `request.unmatched` budget to be missed on a probe request: the
counter write is a flock plus decode and encode of a JSON store of up to 20 000 addresses.

## 2. Guesses log

Format: location; what was unclear; what I chose; suggested fix.

### Process and structure

1. **AUTHORING-GUIDE.md header and section 11.** The instruction to skip the worked example
   until after the first draft cannot be followed: it is in the same file as the
   procedure. Chose: read the file (the example came with it); declared above. Fix: move
   section 11 to its own file (`WORKED-EXAMPLE.md`), or tell blind-authoring agents to read
   lines 1-170 only.
2. **MODULE-MAP.md row `bad-url-blocker` against MODULE-SPEC 6.2 and 6.3
   (`request.guard`).** The MAP puts the module on `request.guard` only, and the guard
   must count (a write). The hot class allows no file read beyond a memoised stat and says
   nothing about writes; 50 us cannot include a flock. Chose: guard checks, `unmatched`
   counts. Fix: say in 6.2 what a hot handler may write (nothing), and add either a
   post-response `event` point (count after the response is sent) or an explicit
   "cold write" budget class; correct the MAP row.
3. **P-1 and C-29 against 6.3 `request.guard` ("every request including cache hits").**
   P-1 says an anonymous cache hit makes zero module calls, except `request.guard` and
   `request.gate` handlers; C-29 asserts zero calls, with no exception. A blocker must run
   on cache hits (a blocked address is refused cached pages today). Chose: rely on
   `when.storage_nonempty` so the count is zero while nothing is blocked, and test exactly
   that. Fix: state the exception in C-29, and say which fixture state C-29 and C-21 run
   with for a module whose guard is conditional.
4. **Schema `when.storage_nonempty` and 12.1 `lock`.** "Skipped while that store holds no
   file." If core's lock file lives in the area, the store is never empty after the first
   lock. Also whether `{}` counts as non-empty. Chose: unblock removes `blocked.json` when
   the list is empty; assumed lock files are outside the area. Fix: say where lock files
   live and that they are ignored by the condition.
5. **8 `storage->cached`, 6.2 hot, P-11.** Unstated: whether `cached` stats the file on
   every call (is that the "memoised stat"?), what it returns for an absent file, whether
   the parse callback gets octets or characters, whether the callback may die, and whether
   the parsed value is a shared reference a caller must not change. Chose: a parse callback
   that decodes JSON, dies on invalid JSON (ST-2), returns `{}` for empty text, and a
   caller that treats the value as read-only. Fix: document all five.
6. **R-14, P-3, schema `cgi_modules_hot`.** Does the entry package, `Lazysite::Module::API`
   or a module's pure helper count as a "Perl module added on a cache hit"? Is the budget
   judged with the `when` condition true or false? Chose 3 (Guard, Probes, entry) as an
   upper bound. Fix: define the count and the fixture state.
7. **6.2, 6.3, P-5, C-22, `performance.budget.hooks`.** "As low as your fixtures show"
   (guide step 4.5) but fixtures and the bench are unbuilt, and there is no format for
   bench fixtures (guide step 8, `t/bench/`). Chose: the point ceilings, labelled
   estimates. Fix: specify `t/bench/fixtures` format, and what a hook's fixtures must
   include (a hit and a miss; here a probe and a non-probe).
8. **F-15 and F-18 against pure helper packages.** F-15: "file-scope variables assigned
   after compile time": is `my $RE = qr/../;` at file scope a violation? F-18 applies to
   "hot and warm handlers": does it follow calls into helper packages? Chose: built every
   regex at compile time with `use constant` and kept all pattern building out of any
   sub. Fix: say that file-scope `qr//` and constants are allowed, and that F-17/F-18 follow
   calls within the module's own packages.
9. **F-05 "`die` with a non-reference outside the handler's own error path".** What is the
   handler's own error path? I `die "...\n"` inside the `cached` parse callback and let
   `store_unreadable` propagate out of a `lock` closure. Fix: say "die with a string is
   allowed in a callback the module passes to a core service", or require exception
   objects.

### Manifest and config

10. **7.5 CF-3, schema `config_key.validate`.** "Validate handlers are pure functions of the
    value." The signature and return convention are not given, and I-1 requires the
    message to go through `$ctx->t` (so not pure). Today's validators read the site: own
    page addresses (`BadUrl.pm:268`) and the address-profile store (`BadUrl.pm:365-389`).
    Chose: `validate($ctx, { value })` returning `''` or a worded string, with faults held as
    data in the pure package; **dropped** the own-address check (not needed after the
    counting move) and the "profile exists" check (no API, guess 28). Fix: specify the
    signature, return shape (list of key plus args), and whether `$ctx` has read-only
    services in validation.
11. **7.5 CF-2 `toggle`, `integer`.** What `$ctx->config->get` returns for a toggle with
    `on: "enabled"`, `off: "disabled"` (the literal, 1/0, or a Perl boolean), whether the
    manifest `default` is applied for an absent key, and what an `integer` key returns when
    absent. Chose: defensive `enabled()` that accepts all of them. Fix: state the return type.
12. **CF-2 `list`.** Wire format in `lazysite.conf` is not given. Chose: keep `text` with a
    comma list to stay compatible with existing conf files (frozen surface). Fix: define
    `list` as comma-separated and use it.
13. **7.2 AC-1 and schema `param.in`.** `in` is only `body` or `query`, but today's
    `bad-url-pattern-add` takes `pattern` from query or body (`Actions.pm:499`,
    `query_or_body`) and `bad-url-block`/`unblock` take `ip` from query or the JSON body
    (`lazysite-manager-api.pl:2404-2425`). Chose: `pattern` body, `ip` query. That drops a
    form callers use today. Fix: add `in: "any"`.
14. **AC-1 `instance_wide` on a read.** Old lint refuses `instance_wide` on a read action
    (`lib/Lazysite/Manager/BadUrl.pm:54-56`). The spec does not say. Chose: flag the three
    writes; the read checks `identity->confined` itself.
15. **5.12 / `refuse` kinds / `refusal_kinds`.** Which kinds core already has (I used
    `invalid`, `forbidden`, `disabled` from examples), whether a module kind must be
    declared, and its status. The key pattern bans hyphens, so the old kind
    `store-uninspectable` becomes `store_uninspectable`: a wire change. Fix: list core kinds;
    allow a hyphen or say the rename is expected.
16. **N-1, N-2 and `actions[].mcp`.** MCP tools must be `<ns_>_<rest>`. The twins
    `list_bad_url_blocks` and `add_bad_url_pattern` are frozen names. Is `actions[].mcp` an
    "MCP tool name" for N-1? Chose: yes, listed in `legacy_names.mcp_tools`. Fix: say so.
17. **3.2 namespaces.** MAP says namespace `bad-url` for module `bad-url-blocker`; the guide
    says "usually just the id". The MAP wins, but the rule for choosing is absent. Also
    i18n keys `<ns>.<area>.<name>` with a hyphenated ns (`bad-url.err...`) and four parts
    (`bad-url.err.extra.too_many`). Fix: one sentence each.
34. **Module switch against config switch.** `default_enabled: true` plus the old key
    `bad_url_block: disabled`. Two switches for one thing. `when` cannot test config, so a
    site with the key `disabled` still loads the guard (if the store is non-empty) and runs
    `unmatched` on every 404. Also unstated: how `default_enabled` applies to an existing
    site whose `extensions:` list does not name the module (4.1 says "on provision" only).
    Chose: keep the key, test it inside the handlers. Fix: add `when.config` (key and
    value); state upgrade behaviour for default-on modules.

### Context API and behaviour

18. **12.3 MG-3, R-12, schema `storage.path`.** The MAP requires a `pre` migration from
    `lazysite/cache/bad-url-*.json`. MG-3 says migrations use only `$ctx->storage` on
    declared areas, and a path must be a directory under a namespace or in
    `legacy_names.storage`. The old files are two files inside a directory shared with
    core. Chose: a `legacy_cache` area on `cache/`, `legacy_names.storage: ["cache/"]`,
    `purge_on_uninstall: false` (a purge would delete other modules' caches). This is
    wider than the module needs and probably violates R-12's overlap rule. Fix: give
    migrations a `legacy_file($rel)` limited to files named in `legacy_names.storage`, with
    file (not directory) entries.
19. **MG-1.** "Last expression is a code reference": `perl -c` warns "useless use of
    anonymous subroutine in void context". Harmless; say that `do FILE` is the loader.
20. **8 `request->address`.** Return when there is none (unix socket, dev server): old code
    never refuses "no address". Chose: `undef` means no action. Fix: state it.
21. **8 `request->path` against `path_decoded`.** Old code matched the raw path. A scanner
    sending `/%2eenv` is not caught (as today). Chose raw, to keep behaviour. Fix: say
    which one a security module should match, and give a decoded-once form.
22. **5.2 phase 3 and 6.3 `request.guard`/`request.unmatched`.** The deny-list runs in
    phase 3 before `request.guard`; a deny-listed probe (the list includes `/lazysite/`
    and source extensions) is answered by core and never reaches `unmatched`, so it is no
    longer counted, whereas today the wrapper's guard runs first (not verified for every
    surface). Also unstated: whether `unmatched` fires for POST. Chose: assume it fires
    for every method not otherwise answered. Fix: state which core answers precede
    `request.guard`, and add a `request.refused` event, or let `unmatched` run for core's
    own 403/404.
23. **8 `response->text`.** Listed without signature. Chose `text($status, $body)`.
    Old response: 403, `text/plain`, body `403 Forbidden`. Fix: give the signature.
24. **8 `$ctx->audit->record`.** Has no actor or origin argument; the old row is actor
    `system`, origin `auth` (`BadUrl.pm:79`). Chose: the four documented fields. S-7 says
    core adds module id and origin, but not for a non-action. Fix: say what a hook-written
    row gets.
25. **8 and 12.1 `storage`.** Unstated: `lock` return value and whether it nests, what
    `read_json` gives for an absent file, whether `write_json` accepts `{}`, `remove` of an
    absent file, and whether a lock blocks forever. Chose: closure returns nothing, `read_json`
    undef when absent, `remove` is idempotent. Fix: one line each.
26. **ST-2 against counters.** An unreadable hit store: ST-2 says error, never empty. For a
    rebuildable counter (backup `none`) I treated it as empty and logged a warning, so the
    next write repairs it; the blocked list dies. Fix: allow a declared `rebuildable`
    area, or say ST-2 has no exceptions.
27. **14.1 the kit.** `request()` has no visitor-address option, no clock, no way to set
    config after creation, no address-profile fixture, no call counter, no store-exists, no
    config getter, no full audit listing. I used `address =>`, `set_conf`, `conf_get`,
    `write_address_profile`, `module_calls`, `store_exists`, `audit_all` and I marked them
    in the tests; they are invented. Without a clock, window expiry is testable only on the
    pure function (done in `t/10-probes.t`). Fix: add those seven functions and a
    `now =>` option, or the tests are not writable as specified.
28. **8 `acl`.** Only `address_in($profile)`. The old validator and `lazysite check` list the
    profile names and report unknown ones (`BadUrl.pm:365-389`, `AddressRefs.pm:257`).
    Old behaviour for an unknown profile: exempt nobody, log once. Chose: `eval`, false.
    Also core's `AddressRefs` reads the module's key `bad_url_exempt` by name; no declared way
    for a config key to say "this names address profiles". Fix: add
    `acl->profile_exists/profile_names` and a `references` field on config keys.
29. **8 `config->set`, 9.1 `config.write`.** The old action appended under a conf lock and
    committed to site history as the acting user (`Manager/BadUrl.pm:118-121`). Unstated:
    whether `set` locks, commits, names the actor, and runs the key's `validate`. My
    read-then-set is racy. Also the MAP did not list `config.write` or `identity.read`.
    Fix: say it, and make the MAP's capabilities column the output of a tool.
30. **8 `identity` `confined` against `scopes`.** I used `confined` for "domain-confined";
    the remap example used `is_token` and `scopes` by hand. Fix: define `confined` in terms of
    the old `caller_is_confined`.
31. **7.7, 3.1 `manager_pages`, A-1, I-1.** The file name `manager/bad-url-blocked.md` gives
    the route `/manager/bad-url-blocked` (`/manager/<ns>-<page>`): this is inferred, not
    stated. Also unstated: the front matter, how a page calls an action (I used the
    existing `/cgi-bin/lazysite-manager-api.pl?action=`), and whether I-1 applies to page
    text (the remap example keeps its page unchanged, so I assumed not). Fix: a
    manager-page subsection.
32. **MAP and MIGRATION.** Neither says the special-case branch in `extension-config.md`
    and `Manager/Extensions.pm` for this extension id is deleted. Fix: add to "what the
    migration deletes" (the guide's 11.6 does this for remap only).
33. **15 and DOC-3.** SECURITY.md has no template, and nothing says to record personal data
    (the module stores visitor IP addresses, GDPR). Chose: a "Data held" section with
    retention. There is no expiry for blocks and no job to prune old counters; I did not add
    a `scheduler.job` (the guide has no rule requiring one). Fix: a manifest field
    `personal_data` with a retention note, checked by C-20.

### Items resolved by reading, flagged for completeness

35. `after: ["aliases","remap"]` names modules that may be off: D-4 says ignored. Fine.
36. `$ctx->rate->hit` (8, 9.1 `rate.limit`) looks like the intended home of the
    count-in-a-window logic (limit, window, key). I did not use it: the spec does not say
    where bucket state lives (file or memory, shared across processes?), how it is bounded,
    what it costs, or whether a call that is "not ok" keeps counting. If it is shared and
    bounded, the whole hits store, its cap and its job would go. Fix: specify `rate`
    storage, bounds and cost.
37. 6.3 `ops.check` return shape `[ {level,text,fix} ]`: I return an arrayref; the
    wording does not say list or arrayref.
38. 7.2 AC-3: no audit row from the handler for mutating actions; core writes it. I relied
    on this and kept `log->info` lines only.
39. R-8 and `gate` for the read action: the old gate is `manage_config` for all four; kept.
40. `hooks[].fail`: default `point_default` (`skip`) means a guard that dies fails open. A
    security control that fails open is by design (FEATURES.md:62-64 cited in the spec). I
    chose it; a `closed` guard on a corrupt store would refuse every visitor.
41. `legacy_key` value `extensions/bad-url-blocker.pl` copied from the MAP's file name.
42. `core_api: "^1.0"` and `manifest: 1` taken from the example; the spec text states
    them (3.1) but not which `core_api` value to write today. Fix: say "^1.0".

## 3. Capabilities, hooks and services needed that the spec lacks

| Need | Why | Used instead |
|---|---|---|
| A write that may run on or after a hot path (post-response event, or a bounded cold-write class) | Count a probe without a locked write inside the guard | Split to `request.unmatched` (cold, 300 us); budget probably missed |
| `when.config` condition | Skip the module when `bad_url_block: disabled` | Test in the handler; module still dispatched |
| Migration access to a legacy file by path | Move `cache/bad-url-*.json` | `legacy_cache` area on `cache/` (over-broad) |
| `acl->profile_exists`, `profile_names`; a config-key `references` field | Save-time and check-time validation of `bad_url_exempt`; core's reference check | Shape check only |
| Clock in `$ctx` and in the kit | Window logic and its black-box tests | `time`; pure-function tests |
| Kit: visitor address, runtime conf, profile fixture, call counter, store-exists, audit listing | Tests as specified | Invented names (guess 27) |
| `$ctx->audit->record` with actor and origin | Keep the `system`/`auth` audit row | Four fields only |
| Core event for requests core itself refused (deny-list) | Keep counting deny-listed probes | Not counted |
| `in: "any"` for params | Keep query-or-body callers | body or query only |
| `config->set` that locks, commits and names the actor | Keep `bad-url-pattern-add` behaviour | Read then set (racy) |

## 4. Comparison with `spec/examples/remap` (read only after my first draft)

Same: handler signature and `$args->{params}`; `$ctx->storage(...)->cached` with a parse
callback; one pure package with no `$ctx`; entry package holding the version; the
`i18n` key shape `ns.err.area.code` with `%{name}`; `$ctx->refuse(kind => text, field => ..)`;
`when.storage_nonempty`; `after: ["aliases"]`; test layout (00, 10 pure, 20 black-box on `cgi`
and `pool`, 30 actions, 40 security); SECURITY.md table naming tests. Most of this is also
visible in the guide's section 11, which I had read (see summary 4), so agreement here
is weak evidence of the spec's clarity.

Different, and what each tells us:

- **Packages.** remap has `Handlers` plus `Rules`; I split hot code (`Guard`) from cold code
  (`Actions`) so a guard compile loads little. The spec does not say whether package
  split affects `cgi_modules_hot`, so I cannot tell which is right.
- **Capabilities.** remap's list follows its MAP row exactly; mine had to add `identity.read`
  and `config.write` (guess 29). The MAP row for this module is incomplete, the remap row
  is not.
- **Points.** remap's MAP row is complete (guide 11.1); mine needed three more
  contributions than the row names (`request.unmatched`, `manager.page`, `ops.check`).
- **Storage.** remap has one area and no migration ("the namespace directory is the
  existing `lazysite/remap/`"). Mine has a path change, so the migration problem (guess 18)
  does not arise in the example. It is the least-specified area of the spec.
- **State.** remap is cold and stateless (`preload: "none"`); mine is `preload: "pool"` with
  a hot hook and mutable stores. The performance rules (P-1, P-3, hot class, F-15, F-18)
  were exercised by me and not by the example; that is where all the contradictions are.
- **Manager page.** remap moves its page "unchanged"; I rewrote the old special-cased panel
  as a new page. That the example needs no page text change is what settled guess 31 for
  I-1 only.
- **Kit use.** remap's tests use only functions in 14.1 (`access_log =>`, `stores =>`,
  `write_store`, `disable`, `audit_last`). Mine needed seven more, because the blocker keys
  on the visitor address and on time, which the kit cannot set.

## 5. Rating: 6/10 for authoring a hot, stateful module from the spec

Good:

- The manifest is fully determined by the schema and section 3; mine validated on the first
  run after one correction (a missing import in a test, not the manifest).
- The handler contract (`($ctx,$args)`, return shapes, `refuse`/`ok`), the forbidden-pattern
  table and the guide's step order are clear, short and checkable. Using a pure package for
  all decisions was cheap and made the unit test run today (80 tests).
- The catalogue tells you the on-error behaviour per point, which settled the fail-open
  choice.

Weak:

- The hot-path rules and the storage API do not meet: the module the MAP calls the
  `request.guard` example cannot be written as the MAP describes under 6.2 (guess 2), and
  P-1/C-29 contradict the guard's own definition (guess 3).
- The context API is a list of method names without signatures, return values or failure
  behaviour (guesses 5, 11, 23, 24, 25, 29). A blind author guesses on every other line of
  handler code; the remap example hides this because it needs few services.
- Migration from a legacy path is impossible as specified (guess 18).
- The kit as specified cannot test a module whose input is a visitor address or time
  (guess 27), so the tests I wrote are not executable even after the kit is built.
- The MAP's capability and point columns are advisory, not complete, so an author who
  follows them exactly produces a module that fails C-06.

Cost of the fixes: the contradictions (guesses 2, 3, 22) are rulings, not edits; signatures
and return values (5, 11, 23, 25, 29) are about a page of `MODULE-SPEC.md` section 8; the
kit additions (27) and the migration helper (18) are code. None changes the architecture.

## 6. Checks run

- `perl tmp/blind/validate-mine.pl`: `VALID`, 3 of 3
  negative mutations refused. It reuses the validator in `schema-check.pl` and does not run
  that script's example loop (I did not run `schema-check.pl` itself, to keep the examples
  unread).
- `perl -I lib -c` on the entry, `Probes`, `Guard`, `Actions` and the migration: syntax OK
  (one "useless anonymous sub" warning on the migration, guess 19).
- `prove -I lib t/10-probes.t`: 80 tests pass.
- `t/00`, `t/20`, `t/30`, `t/40` need `Lazysite::Module::Test` (not built): not run, not
  compiled past the `use` line.
- Not run: lint, conformance, bench (tools not built). Whether the code satisfies F-01 to
  F-20 is by my reading of section 17 only.
