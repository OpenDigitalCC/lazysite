# Adversarial review of the core-plus-modules specification

Reviewer: independent, adversarial. Scope: `00-viability.md` and `spec/*`
(CORE, MODULE-SPEC, schema, AUTHORING-GUIDE, MODULE-MAP, MIGRATION,
`examples/remap`), checked against `assessment/*.md` and the lazysite 0.17.13
tree (read only). Requirement tested: security and performance are
**enforceable for every module** (owner, 11 Dec 2026).

## Summary

1. Counts: 4 critical, 13 major, 9 minor (26 findings).
2. The spec is honest in one place (MODULE-SPEC 10: "in-process Perl cannot be
   sandboxed") and then relies on in-process enforcement everywhere else (S-1,
   lint F-01 to F-20, C-16, the capability checks). The requirement is therefore
   met only for honest, mistaken modules, not for a module that is wrong or
   hostile. 00-viability section 1 and section 2 point 3 ("security becomes
   structural") overstate this.
3. Every gate that matters is run by, or over inputs written by, the module's own
   author (budgets, baselines, goldens, fixtures, `mutates`, `csrf`, `access`,
   `class`). The spec moves security classification out of one reviewed core file
   into 49+ author-written manifests with a prose "reason" as the only control.
4. Four hook points hand a no-capability module the whole request, the whole
   page or the right to answer first (F-CRIT-3); the hot path as ordered can
   serve cached pages before `request.gate` and `page.gate` run (F-CRIT-4).
5. Performance is enforced only in CI and only against author-chosen fixtures.
   There is no runtime timeout, breaker or per-hook measurement in production,
   and egress waits are excluded from every budget.
6. Claims about the current code were sampled (14 `file:line` citations): all
   that I checked are accurate; the counts (49 modules, 34 points, 13 live plus
   3 refused kinds, 28/20/1 classes, 15 NEW points) agree across files. The
   defects are in the design and in internal references, not in the evidence.
7. Where "not verified" appears below, I inferred from the spec text and did not
   build anything; no spec behaviour exists to run.

Severity key: **critical** = the owner's requirement fails by design or a
security control can be bypassed by a compliant module; **major** = a real hole
or contradiction that must be fixed before phase 1 builds on it; **minor** =
inconsistency or gap with low blast radius.

---

## Critical

### F-CRIT-1 The lint, capability checks and `$ctx` can be bypassed by code that passes them

Location: MODULE-SPEC 10 (S-1), 8 ("checks the granted capability at the call"),
9.2 (CAP-2, CAP-3), 17 (F-01 to F-20), 14.2 (C-06, C-16); CORE 7.

Failure scenario. A module passes C-07 (lint) and C-16 and still:

1. **Reads or flips its own grants.** `$ctx` is an ordinary blessed object. Nothing
   forbids `%$ctx` access (F-14 bans constructing, blessing and subclassing, not
   dereferencing). A handler can read core handles stored in it, or set the
   granted-capability entry it needs. C-16 removes a capability and checks that
   honest code dies; it cannot see code that edits the check.
2. **Calls core packages directly.** The pool preloads `Lazysite::Auth::Session`,
   `Auth::Identity`, `Fetch`, `Extensions`, `BadUrl` into one interpreter
   (`lazysite-processor/front-door.pm:81-98`), and CORE 9.1 keeps them. F-06 bans
   `require`/`do` of a computed name, and F-08 bans a literal `use` or call of
   another `Lazysite::` package. A computed class name used as a method
   invocant (`my $c = join '::', 'Lazysite','Secrets'; $c->get(...)`) is neither.
   The same works against another module's `Lazysite::Mod::<Other>` package
   (breaks D-5, "no reading another module's storage") and against core's session
   minting (privilege escalation with no capability).
3. **Does I/O the lint does not name.** F-01 lists builtins `open`, `sysopen`,
   `opendir`, `unlink`, `rename`, `mkdir`, ... and file tests. Not listed: `glob`,
   `readdir`, `stat`/`lstat`, `readlink`, `utime`, `syscall`, `socket`, `connect`,
   `bind`, `listen` (F-03 names modules only), `read`/`sysread` on `STDIN` (the
   CGI request body, F-05 only bans writes), `CORE::open` and `&CORE::open`.
   F-01 to F-03 name modules by pattern ("and the like"): `File::Copy`,
   `File::Path`, `File::Temp`, `File::Find`, `File::Slurp`, `IO::File`, `IO::Dir`,
   `Path::Tiny`, `POSIX`, `Cwd`, `Fcntl` are not named; `Mojo::UserAgent`, `Furl`,
   `AnyEvent::HTTP` are not named. A deny-list of an open-ended set cannot be
   complete; `deps.perl` has no allowlist.
4. **Executes code the token scan does not see.** `s///ee` and regex code blocks
   `(?{ ... })` (a static pattern, so F-06's "computed name" and F-18's
   "non-constant" rules do not fire) are string and code evaluation inside a
   regex token. `BEGIN { ... }` blocks are allowed (R-2 only bans a handler
   *named* `BEGIN`). `%ENV` is banned by F-04 but `$ENV{HTTP_COOKIE}` is an
   element access, and `*ENV{HASH}`, `\%main::ENV` are not stated.
5. **Is not scanned at all.** The lint covers `lib/` and `migrations/` (17).
   Not covered: `assets/*` (served JavaScript), `templates/**/*.tt` (Template
   Toolkit with whatever objects the handler passes in `vars`), `manager/*.md`
   (pages that call the API). `t/` is exempt from F-01 to F-10 and L-3 lets `t/`
   ship in the installed tree.
6. **Undecidable rules.** F-17 ("reachable from a hot handler"), F-18 ("non-constant
   pattern", "whole store without cached"), F-19 ("string concatenation of
   request-derived values") and F-15 ("assigned after compile time") are flow
   properties; a PPI token scan gives false negatives by construction.

Evidence. MODULE-SPEC 10 first paragraph concedes "A module that passes them is
not thereby safe against a malicious author", while 00-viability section 2
point 3 and section 6 row 3 present capability checks as structural. The repo
already rejected PPI for source checks: `t/lint/215-a-processor-part-stays-a-part.t:27-28`
("Checked by a source scan, not PPI (not a dependency here)").

Fix.
- Reword the claim everywhere to "catches mistakes; does not stop a hostile
  author" and state in 00-viability section 1 what the owner actually gets.
- Make the lint structural, not lexical: walk the compiled optree with `B`
  (core Perl, no new dependency) and refuse ops by name: `open`, `sysopen`,
  `unlink`, `rename`, `mkdir`, `socket`, `connect`, `glob`, `readpipe`, `exec`,
  `system`, `entereval` (this also catches `s///ee` and regex code blocks),
  `require`/`dofile` with a non-constant argument, `syscall`, symbolic code and
  glob dereference. Replace F-03's deny-list with an allowlist of modules a
  module may `use` (core Perl plus the module's declared `deps.perl`, each
  reviewed in the SBOM).
- Make `$ctx` opaque: a closure-based or inside-out object with no hash reachable
  from the handler, and a per-call capability bitmask held outside the object.
- Add a runtime tripwire installed by core before any module compiles:
  `CORE::GLOBAL::` overrides for `open`, `sysopen`, `unlink`, `rename`, `mkdir`,
  `system`, `exec`, `readpipe`, `glob`, `require`, `do` that allow the call only
  when `caller` is core or the module's own package tree is granted that class
  of effect. This is a tripwire, not a sandbox: filetest operators and XS
  extensions bypass it (not verified that every builtin is overridable on perl
  5.40; phase 0 should test each).
- For any module whose author is an agent and whose elevated set is non-empty,
  require execution in a separate process under OS controls (systemd hardening,
  separate uid or Landlock/seccomp where available). Cost: every call crosses a
  process boundary, which conflicts with the hot class; so only warm and cold
  points qualify.

### F-CRIT-2 Every gate is self-attested: the author controls the inputs of the checks that judge the author

Location: MODULE-SPEC 3.1 (`performance`, `security`), 3.3 R-6/R-8, 7.1 RT-2/RT-3,
7.2 AC-1/AC-3, 11, 14.2; schema `performance.budget`, `route`, `action`; AUTHORING
GUIDE 3, 8.

Failure scenario. The registry, lint and conformance kit are the only checks, and
they test what the manifest declares:

- **Security classification is declared, never observed.** Core uses the
  author's `mutates`, `scoped`, `instance_wide`, `changes_access`,
  `content_write`, `destructive` flags to choose CSRF, audit and confinement
  (CORE 5.13 steps 7, 8, 12; MODULE-SPEC AC-1, AC-3, S-3, S-7). An action that
  writes storage but declares `mutates: false` skips CSRF and the audit row; an
  action that changes the whole instance but declares `instance_wide: false` is
  reachable by a domain-confined caller. C-11 and C-14 only exercise actions that
  declare themselves mutating. Today these rows live in one reviewed core file
  (`ControlApi/Actions.pm`); the spec scatters them (00-viability row 3, 7, 11).
- **CSRF is self-waivable.** `csrf: "signed_body"` makes the handler responsible
  for verifying a provider signature (RT-3). A module that declares it and does
  not verify has no CSRF protection and no signature check; C-11 (cookie caller
  without token must be refused) cannot pass a correctly declared `signed_body`
  route, so the kit has no test for it. `safe_methods_only` accepts a GET handler
  that mutates: core checks the method, not the effect.
- **Prose reasons are the control.** `always_reason`, `public_reason`,
  `audit_reason` need only 10 characters (schema lines 503, 533). Nothing checks
  them beyond length.
- **Budgets are uncapped by the schema.** `compile_cpu_ms`, `rss_kb` and
  `cgi_modules_hot` have `minimum: 0` and no `maximum`
  (schema lines 376-378). R-6 caps only `budget.hooks` values at the point
  ceiling. A module may declare `compile_cpu_ms: 5000` and pass C-23. The 30 ms
  compile ceiling (6.2, cold row) is not an enforced field limit.
- **Fixtures, goldens and baselines are the author's.** C-22 times handlers "on
  the module's fixtures"; C-15 compares to goldens the author captures
  (`golden_ok`, updated with an environment variable); `t/bench/baseline.json`
  is in the module, written by `bench --baseline`, and a rise needs only
  `--accept-regression` plus a CHANGELOG line (AUTHORING GUIDE 8). No step names
  a different party who runs the kit from a clean checkout and refuses the
  author's edits.
- **`t/00-conformance.t` is a file the author can edit.** The spec says the gate
  also runs it; it does not say the gate runs the kit independently of the
  module's `t/`.
- **Under-declaration escapes checks.** "Every module MUST pass all checks that
  apply to what it declares" (14.2). A module that omits a route, a body
  capability or an HTML-producing handler from its manifest is not tested for it
  (lint maps `$ctx` use to capabilities, but only for static code, see F-CRIT-1).

Fix.
- Core observes, not trusts: during any action or route invoked as non-mutating,
  count storage, content, config, cache and secrets writes through `$ctx` and
  refuse and audit the call as `capability_denied` if any occurs (this is cheap:
  the services already mediate those calls). Reject a GET or safe-method route
  that writes. Derive audit and CSRF from observed writes as well as from the
  declaration.
- Move `signed_body` verification into core: the manifest names the header, the
  algorithm and a declared secret, and core verifies before the handler runs.
- Put numeric `maximum` values on `compile_cpu_ms`, `rss_kb`, `cgi_modules_hot`
  in the schema, set by core policy, not by the author.
- Gate in a separate CI job that checks out the module, takes the kit from core
  (never the module's copy), generates fixtures from the manifest (one request
  per declared point, with and without matching `when`), and compares to a
  baseline held in core's tree (`dist/config/`), changed only by an owner-reviewed
  commit that is not the module's own.
- Replace length-checked prose reasons with an allowlist of reasons per
  mechanism (for example `public_reason` in a closed set: login page, webhook,
  health probe) that the reviewer ticks in the policy file, as the elevated
  capabilities are.

### F-CRIT-3 No-capability hooks read every request, answer first, or rewrite other modules' output

Location: MODULE-SPEC 6.3 (`request.guard`, `request.gate`, `request.unmatched`,
`page.output`, `template.var`, `render.asset`), 8 (`$ctx->request`, `$ctx->response`),
5 D-4, schema `hook.before/after`, `route`.

Failure scenario.
1. **Token and secret exposure.** `request.guard` has `Needs: none`, receives the
   full request (path, `query($name)`, `Referer`, address, host) for every
   request, before identity. One-time values travel in URLs: claim and forgot
   tokens, OAuth `code`, magic links (not verified which of these use the query
   string; `/claim`, `/forgot` and OAuth are reserved routes in N-3). Any module
   with a guard hook, which is a capability-free contribution, can read them for
   every visitor.
2. **Answer any request.** `decide` points return a response, first answer wins.
   A guard, gate or unmatched handler can answer `/login`, `/manager` or any
   page. `before`/`after` constraints name module ids freely (D-4); nothing pins
   `maintenance`, `bad-url-blocker` or core-adjacent security modules first, so a
   module can order itself ahead of them. R-16 and `fail: "closed"` are
   self-declared.
3. **Rewrite other modules' output.** `page.output` is a `filter` over the whole
   HTML of every per-viewer page ("signed in, or any page marked per-viewer"),
   `Needs: identity.read if used`, i.e. none to register. The HTML contains the
   CSRF token, the admin bar and other modules' forms. Its return value is
   served as is (on error `skip`). `markdown.block` output is "sanitised by core"
   but `template.var` returns "markup or plain value" with no sanitisation rule,
   and `render.asset` injects module JavaScript into pages marked
   `inject_when` (same origin, passes a `'self'` CSP). S-8 covers "block and
   template output" generically; the catalogue gives no sanitiser for `page.output`
   or `template.var`.
4. **Audit forging.** `$ctx->audit->record(action =>, target =>, status =>)` is
   implicit (8) and `action` is free text; the module id goes in `detail`
   (CORE 5.14). A module can write rows that look like core actions.
   `$ctx->response->header()` accepts any non-security header: `Set-Cookie`,
   `Access-Control-Allow-Origin`, `Link`, `Refresh` are not excluded, which
   bypasses `cookies.own` and the `lzs_<ns_>_` cookie prefix. `$ctx->log`
   accepts text with CR/LF (CF-3 forbids line breaks in config values only).

Fix.
- Give each of these a capability and put the dangerous ones in the elevated
  list: `request.observe_all` (guard hooks that read query strings, `Referer`),
  `response.answer_early` (decide-point answers), `page.rewrite` (page.output),
  `asset.inject`. A guard that only decides from `path`/`address` gets a
  restricted `$ctx->request` view without `query`.
- Core strips known token parameters (`token`, `code`, `state`, claim and forgot
  keys) from the request view given to modules.
- Pin ordering: handlers declared by `class: system` security modules run first
  at `request.guard`/`request.gate`; `before`/`after` may name only modules in
  the same class or lower.
- `page.output` and `template.var`: core passes the HTML through a post-filter
  that rejects script elements, event attributes and URL schemes not in an
  allowlist, and prevents the filter seeing form tokens (replace with
  placeholders reinserted after).
- `response->header` gets an allowlist, not a deny-list. `audit->record` takes
  an `action` in the module's namespace only. `log` strips CR/LF.

### F-CRIT-4 The hot path, as ordered, serves cached pages before the gates that must run, and the spec contradicts itself on it

Location: CORE 5.2 (phases 3 to 8), 5.5 (decision file), 5.15, 6.5; MODULE-SPEC
6.3 (`request.gate`, `page.gate`), 11 (P-1), 14.2 (C-29).

Failure scenario.
- CORE 5.2 runs the hot path at phase 4, after `request.guard` (3) and **before**
  identify (5), `request.gate` (6) and `page.gate` (8). A cache hit therefore
  never reaches `request.gate`, yet the catalogue says `request.gate` fires "every
  request" and P-1 says hot-path hits consult `request.gate` handlers. In the
  same phase table the hot row lists "Points fired: none (P-1)". The three
  statements cannot all hold.
- `maintenance` (system, `request.gate`) is the only enforcement of maintenance
  mode on the new path. If the decision file does not invalidate every cached
  path on toggle, anonymous visitors see cached pages in maintenance mode. CORE
  5.5 lists the decision file's inputs as "ACL store, address profiles,
  `lazysite.conf`, module registry". Whether maintenance's state is in
  `lazysite.conf` is not stated (the module's `storage_nonempty`/config keys are
  its own; not verified).
- `page.gate` fires "before the cache is read, only for pages whose front matter
  has a key named in the hook's `when.front_matter_has`". A third-party module
  can choose any key (for example `members_only`). The page cache (`foo.html`) is
  written by `render`, which today refuses to share a page only for a fixed list:
  form token, gated nav, ACL, `auth:`, payment, draft, preview, query-bound
  render, maintenance (`lazysite-processor/output.pm:228-236`). Nothing in the
  spec makes `render` refuse the cache for a front-matter key owned by a
  module's `page.gate`. The page is cached and the hot path (phase 4) serves it to
  anonymous visitors without ever running the gate. The decision file works on
  path prefixes (5.5), which cannot express a per-page front-matter key.
- C-29 ("an anonymous cache hit makes zero calls into the module") cannot be met
  by a module with a `request.guard` handler, which the spec requires to run on
  every request including hits. `bad-url-blocker` is `default_enabled` and has one
  (MODULE-MAP 2), so the zero-module-call hit does not exist on a default site.
  CORE 6.5 refuses to run the compiled executor whenever any guard or gate
  handler is registered, so the deferred executor is also unusable by default.
- Under CGI the guard handlers' code is compiled on every hit (`cgi_modules_hot`
  is "above 0 needs a guard or gate to justify it", P-3), contradicting "the hot
  path loads no module" (CORE 5.15).

Fix.
- Decide the order once, in CORE 5.2: run `request.guard` and `request.gate`
  handlers on every request including hits, in the hot path, from a core-owned
  compact table (data: path prefix, method, no code), and state that they are
  data-driven; or delete `request.gate` as a code point and replace it with a
  declarative "refuse unless" record the hot path reads (maintenance becomes a
  decision-file entry). Update P-1, C-29 and CORE 6.5 to match.
- Make the page cache refuse any page whose front matter carries a key listed by
  an enabled `page.gate` (core consults the registry when `render` writes the
  cache), and add the key list to the decision file inputs. Add a conformance
  check C-31: a page gated by the module is never served from the cache path.
- Name which module state changes regenerate the decision file (maintenance
  toggle, module enable/disable, any `page.gate` key set).

---

## Major

### F-MAJ-1 No runtime enforcement of performance: no timeout, breaker or production timing

Location: CORE 5.6 ("in dev and test mode every call is timed"), 8; MODULE-SPEC
6.2, 11, 7.1 RT-5 and schema `route.timeout_s`.

Scenario. A compliant module has an unbounded loop or a slow query on data larger
than its fixtures; `on_error` handles `die`, nothing handles slow or stuck. In the
pool a stuck inline handler holds a worker until the pool is exhausted; there is
no `alarm`, no per-request wall clock, no CPU rlimit, no circuit breaker that
disables a hook after N slow or failed calls. `route.timeout_s` (default 30, max
120) exists in the schema with no stated mechanism for `inline` routes. F-07
forbids a module from installing `$SIG{ALRM}`, so only core could, and the spec
does not say it does. Timing exists only in dev and test.

Fix. State a runtime mechanism for every execution mode: core wraps each inline
dispatch in an `alarm`-based deadline (class ceiling times a safety factor, hot
included) and, on repeated breach, trips a per-module breaker that skips the
handler and writes an operator-visible audit row; set `RLIMIT_CPU`/`RLIMIT_AS`
on warm-fork and relay children. Record per-hook p50/p99 in the access log's
`tm` field in production (sampled), so the budget can be audited after release.
Cost: `alarm` does not interrupt a blocking XS call; document that limit.

### F-MAJ-2 Egress time is excluded from every budget; the schema allows hours

Location: MODULE-SPEC 6.3 (`page.source`, `markdown.block`, `identity.provider`:
"excluding egress"), 6.2 (`warm`), schema `egress` lines 121-122, `page.source`
`timeout_ms` max 30000.

Scenario. `max_calls_per_request` allows 50 and `timeout_s` allows 120 per
call, so one request can legally block a worker for 6,000 s of declared egress.
`identity.provider` handlers (`still_valid`, `renew`) run for provider-signed
sessions on the request path (6.3); a provider that fetches from Odoo on every
signed-in request is within budget because egress is excluded. A slow remote
exhausts the pool, with no cap on concurrent blocked workers per module. Cache
and "stale served" mitigate pages but not per-viewer pages or identity.

Fix. Add a per-request egress wall-clock cap (core, not per-manifest, for
example the lesser of the route/point deadline and a fixed ceiling), a
per-module concurrency cap on blocked workers, and a rule that no
`identity.provider` call may do synchronous egress on a page request (cache the
verdict for a TTL instead). Lower the schema maxima.

### F-MAJ-3 The performance gate measures the wrong thing and cannot be gated deterministically

Location: MODULE-SPEC 6.2, 11 P-2, P-5, P-6, C-21 to C-23; assessment 03 section 6.

Evidence and scenario.
- C-21 uses `page/pool` and `page/cgi`, fixed surfaces of
  `tools/bench-surfaces.pl` (baseline: 8 surfaces, `"requests": 3`,
  `dist/config/bench-counters-baseline.json`). A hook that fires only on a 404,
  a per-viewer page, a route or an action adds 0 to `modules` on `page/pool` by
  construction. The spec never says the kit builds a surface per declared point.
- Margins swallow the budgets: `margins.cpu_pct` 40 and `cpu_floor_ms` 5
  (`bench-counters-baseline.json:10-16`); `page/pool` is 5.5 ms CPU, so the
  allowed rise is of the order of 2 to 5 ms against hot ceilings of 50 us. A
  preloaded module adds zero `modules` on the pool because the parent loaded it.
  RSS/compile effects of preload are checked only by C-23 on fixtures.
- Hook timings: "p99 over N at least 20" is the maximum of 20 samples; at
  50 us the timer, scheduler and GC noise are the same order; the spec says
  wall time under load is not gated. The ceilings are estimates: assessment 03
  section 6.1 says per-call dispatch cost is "in the order of tens of
  microseconds each on a warm page cache (estimate; not measured in the tree)";
  today three hook calls in a session check measured 3.3 ms. The context object
  is built per call (CORE 5.7, MODULE-SPEC 8) and its construction cost is not
  assigned to anyone's budget.
- The counters depend on `strace`; where absent they are "SKIPPED BY NAME"
  (`tools/bench-surfaces.pl:694-707`). An agent author on a host without strace
  gets a pass with the exact counters unchecked. P-4 says `execs_per_request` is
  0 "on page/pool, page/cgi"; the baseline has `page/cgi` execs 1
  (`bench-counters-baseline.json:50-55`).
- Fan-out has no aggregate cap outside `hot`. Warm points have per-handler
  ceilings (2 ms, 1 ms for `page.output`) but no per-point total: 20 modules at
  `page.output` is 20 ms per signed-in page. `request.unmatched` runs on every
  404 (scanners) at 300 us per handler.

Fix. Generate one bench scenario per declared point (matching and non-matching
`when`); make a missing `strace` a failure of the gate job, not a skip, and pin
the CI image; add a per-point aggregate ceiling and a registry-build refusal
when the sum of declared hook budgets at a point exceeds it; count the
dispatcher and `$ctx` construction overhead in a separate core budget; replace
p99-of-20 by median and 95th over at least 200 calls with a CPU-time counter
(`times`) rather than wall time. Phase 0 must measure these before D6 is
accepted.

### F-MAJ-4 `when` is optional, `front_matter_has` accepts any key; lazy activation is lazy only if the author says so

Location: MODULE-SPEC 3.3 R-15, 11 P-8, schema `when`, `hook`.

Scenario. R-15 only requires that a `page.gate` hook carries `front_matter_has`;
it does not require the key to be in the module's namespace (N-1 covers keys the
module *defines*, not keys it *watches*). `front_matter_has: ["title"]` fires on
every page. Every other `when` is optional and P-8 is a review item. On `warm`
points, a module without `when` is compiled in the first request (once per
process in the pool; every request under CGI) and its handler runs on every
matching page. C-22 "measures with and without matching requests" only for
requests the author fixtures include.

Fix. Require `when` on every hook outside `request.guard`/`request.gate`; require
`front_matter_has` keys to be in the module's namespace or in an explicit
allowlist of generic keys with owner approval; have the registry builder compute
and print each module's estimated firing rate against the site's sample access
log, and refuse a `warm` hook that matches more than a set fraction of recorded
requests without an owner ruling.

### F-MAJ-5 Stale-registry "fail closed" disables guards and gates silently; rebuild owner undefined

Location: CORE 5.6 "Freshness at request time"; MODULE-SPEC 4.1; compare
`lib/Lazysite/Extensions/Hooks.pm:1018-1035` and its header 22-27.

Scenario. On any mismatch of the `lazysite.conf` identity (device, inode, mtime,
size, so any edit to any key, a `touch`, or a deploy) "module dispatch fails
closed for that request ... and schedules a rebuild". For `decide` points whose
on-error is `skip`, "dispatch off" means `maintenance` and `bad-url-blocker` do
not run: that is fail **open** for those two, while `page.gate` fails closed.
Who rebuilds is not stated: the registry builder writes two files (registry and
legacy index) and runs in the page worker (write work, contradicting D16) or in
the daemon; CORE 5.11 says a site without the daemon runs no jobs, so on such a
site the registry is never rebuilt and every module stays off until an operator
acts. Several workers can all find the mismatch at once (no lock or generation
protocol is described). Today the same property is deliberately fail-closed per
caller (`Hooks.pm:22-27`: "FAILS CLOSED ... the caller decides the safe answer").

Fix. Define one rebuild owner: the first worker takes a lock, rebuilds with the
site user's write class forked (warm-fork child), others serve the previous
registry for at most N seconds while their conf-identity check is still stale
**except** that a module disabled in the new conf is refused (compare only the
`extensions:` list's digest, not the whole file identity). Specify per point what
"stale" does for each security-relevant module (guard/gate: refuse 503, not skip).

### F-MAJ-6 `process.exec` and the git/pandoc modules bypass egress, confinement and the SSRF guard

Location: MODULE-SPEC 8 (`$ctx->exec`), 9.1, 9.4; MODULE-MAP 2 (`history`,
`git-sync`, `pandoc`), U-2.

Scenario. `$ctx->exec->run($bin, \@args)` is limited to `deps.bins`, no shell,
a timeout. Arguments, working directory and environment are not constrained.
`git-sync` pushes to a remote (network egress outside `$ctx->http`, acknowledged in
the map and U-2), and `git` honours `-c core.sshCommand=...`,
`--upload-pack`, repository hooks. `pandoc` converting page content can fetch
remote images and, depending on engine flags, read local files (`file://`) or run
filters (`--filter`, `--lua-filter`); content is editor-controlled. `history`
holds `content.write` and `process.exec` together. The `egress.*` policy and
`Fetch` SSRF guard do not apply to a child process.

Fix. `exec` gets a per-binary profile in core (fixed argv templates, allowed
flags, forbidden flags, fixed cwd, scrubbed environment, `--sandbox` for pandoc,
network namespace or a no-network wrapper where available) and a declared
`egress` rule for binaries that must reach the network (a host allowlist checked
before the call, and a note that child connections cannot be verified in-process).
Fail conformance when a manifest lists `process.exec` without a profile.

### F-MAJ-7 `fs.site`, `config.read`, `service.call` and similar capabilities defeat per-module isolation

Location: MODULE-SPEC 8, 9.1; MODULE-MAP 2 (`backups`, `domains`, `files` hold
`fs.site`).

Scenario.
- `fs.site` = "file operations anywhere under the site and engine trees". That
  includes every other module's storage, `lazysite/auth/` credentials, secrets,
  the audit log (tamper), the access log, `lazysite.conf`, and
  `lazysite/modules.registry.json`. Three `system` modules hold it, one of which
  (`files`) takes request bodies from editors. It nullifies D-5, ST-1 and S-6 for
  anything these modules are made to touch.
- `config.read` is non-elevated; `config_reads` names any key, including other
  modules' `password`/`secret: true` keys and core keys such as trust
  settings. CF-2 says secret keys are "never read back to any client", which says
  nothing about other modules. CF-4 (SHOULD use `secrets`) is advisory.
- `service.call` is non-elevated and `provides_service` exposes methods that
  "run in the provider's own context and capabilities" (8). A non-elevated module
  that depends on `accounts` or `odoo` can reach elevated operations (user
  creation, provider sessions) if the provider exports them; no caller allowlist
  exists, and `args_schema` is checked only in dev and test.
- The registry file carries "granted capabilities" and is site-writable (written
  by the builder as the site user, 6.2). The request path reads it without
  re-checking the root-owned `elevated.json`. Any code that can write that file
  (any `fs.site` holder; any process running as the site user) can grant itself
  or others anything. CAP-1 protects the builder, not the reader.

Fix. Split `fs.site` into named, path-scoped capabilities (for example
`fs.backup.read`, `fs.docroot.write`) that backups, domains and files each need
a subset of; make `config.read` list the keys and refuse `secret`, `password`
and core trust keys; require `provides_service` to name permitted callers and the
elevated effect of each method, and refuse a service whose method needs an
elevated capability the caller lacks; have the request path verify a MAC or
signature over the registry (key outside the site tree) or recompute granted
capabilities against `elevated.json` at load.

### F-MAJ-8 The write-isolation claim (D16, S-10, 10.3) is void for most writes

Location: MODULE-SPEC 9.1 ("Write class" column), 10.3; CORE 5.8; 00-viability
section 3 row 8.

Scenario. "Write class" is `auth.flows`, `users.write`, `sessions.manage`,
`acl.write`, `config.write_core`, `content.write`, `process.exec`,
`actions.dispatch`, `modules.manage`, `fs.site`. Not write class: `storage.own`,
`storage.sqlite`, `config.write` (own keys, in `lazysite.conf`), `cache.invalidate`,
`secrets.own` (put, clear), `jobs.enqueue`, `mail.send`, `notify.send`,
`rate.limit`, `identity.provide` (`provider_session->start` mints a session).
So the visitor-facing page worker may still write storage, SQLite, the site
configuration and secrets, and send mail. 10.3 quotes "how many processes and
parsers stand between a visitor and write access" as preserved; for these
effects it is not.

Fix. Classify by effect, not by name: any capability that mutates durable state
other than a per-request, per-module cache is write class (`storage.own` writes,
`config.write`, `secrets.own` put, `sqlite`, `identity.provide`). Where a hot
module truly needs to write in the worker (bad-URL counters), give it an
explicit `storage.append_counter` primitive with a core-owned bounded file.

### F-MAJ-9 Hostile-input and escaping tests do not reach most hook inputs

Location: MODULE-SPEC 14.2 (C-12, C-15, C-26), S-5, S-8.

Scenario. C-12 runs the hostile corpus "against every route, action param and
MCP argument". Hooks that take hostile data from editors or visitors are not
covered: `markdown.block` (`body`, `attrs`), `page.source` (`spec`),
`template.var` (page front matter), `request.guard`/`unmatched` (path),
`page.output` (HTML), `content.changed` (path), `identity.provider` (claims),
`handlers.type` (config), `mail.transport`, `notify.channel` (`message`,
`recipient`). C-15 escaping goldens are captured from the module's own output, so
they pin existing behaviour (including a flaw) rather than test it; F-19 cannot
see taint (F-CRIT-1 item 6).

Fix. Make the kit generate a hostile call for every declared point from the
catalogue's `Args` column; for output-producing points run a core-owned
differential check (inject a marker with markup and compare the encoded output)
instead of an author golden.

### F-MAJ-10 Trust model, review and provenance are not an honest, defined control

Location: 00-viability D3, D11, section 6 row 3; MODULE-SPEC 10, 10.6, schema
`files_sha256`; AUTHORING-GUIDE 1.

Scenario. The product premise is that AI agents write modules in volume. The
model is "trusted, reviewed, in-tree Perl" with ruling 210 keeping site code out.
But no document says what the review consists of, who performs it, what the
reviewer is shown (diff of manifest, capability changes, lint output), or what
blocks a merge. The kit output the reviewer sees is the author's (F-CRIT-2).
`files_sha256` is filled "by release tooling" and verification is "MAY be
configured": the digest travels in the same tree it vouches for, so it detects
corruption, not substitution. D11's signing is a decision awaiting the owner
with out-of-tree modules deferred, which is right, but the spec does not say what
stops an agent-authored module from being installed before signing exists
(`lazysite module new` writes `modules/<id>/` in the source tree; the installer
copies `modules/` into the engine root, MODULE-SPEC 2).
A prompt-injected or compromised agent is the realistic threat, not a hostile
human, and the spec's controls were designed against mistakes.

Fix. Add a "review" section: the reviewer's checklist is generated, not authored
(manifest diff with new capabilities in bold, new egress hosts, new elevated
entries, lint warnings, bench deltas) and a second party (not the authoring
agent) must approve; build the release digest from the git commit and sign it
with a key outside the site; make verification the default for installed
modules, not an option; and state in 00-viability section 6 that the residual
risk after all checks is "a reviewed module can still do anything the site user
can".

### F-MAJ-11 Class, `auto_install` and `legacy_key` are self-declared, so a module can make itself unswitchable or take another's name

Location: MODULE-SPEC 3.1, 3.3 R-1, 5.4, 3.2 N-2, CORE 6.2 `frozen-names.json`.

Scenario. `class: system` implies `switchable: false` and always on (R-1); the
class is a manifest field, and the policy file lists only elevated capabilities
per module id. A new module can declare `system` and become impossible for an
operator to turn off ("off means off" removed for that module). A glue module
"MUST NOT be switchable" and is enabled when its `auto_install` modules are on; a
module listing `auto_install: ["manager"]` (always on) is enabled everywhere.
`legacy_key` has no uniqueness rule, so two modules can answer to the same
`extensions:` key. `frozen-names.json` is "lists of frozen names per kind"
(CORE 6.2) with no owner, so N-2 ("claimed by exactly one module or core") cannot
refuse a module claiming an unclaimed legacy name of an uninstalled module.

Fix. The policy file lists the ids allowed to be `system` and the ids allowed to
use `auto_install`, with the listed dependency set; add uniqueness for
`legacy_key`; add an owner column to `frozen-names.json` and refuse a claim by a
non-owner.

### F-MAJ-12 Ordering, `decide` semantics and fail modes weaken today's fail-closed behaviour

Location: MODULE-SPEC 6.3 (`request.guard` On error `skip`), 6.1, D-4; compare
`Hooks.pm:22-27`.

Scenario. Today a hook that cannot load or dies fails closed: the caller gets
`(0, $why)` and chooses the safe answer. The spec makes `request.guard` and
`request.gate` `skip` on error ("fail-open auxiliaries, FEATURES.md:62-64"), so a
`die` in `bad-url-blocker` or `maintenance` disables them for that request. A
module can cause its own die at will (for example by passing malformed input to a
core service, F-CRIT-1) to skip it, or an attacker can: a request that makes the
blocker's handler die is never blocked. `fail: closed` helps only if the
module opts in (R-16). `page.gate` is fail-closed (good) but `decide` returns
`undef` to decline, so "the gate did not know" and "the gate allowed" are the same
value.

Fix. Make `closed` the default for guard and gate, with an explicit `open` that
needs a ruling; have a die at a security point increment a per-module counter and
trip the F-MAJ-1 breaker to "refuse" not "skip"; return a tri-state
(allow, deny, decline).

### F-MAJ-13 Migration depends on things nothing builds, and the migration contract contradicts itself

Location: MIGRATION 4 (phases 1 to 3), 5; MODULE-SPEC 12.3 MG-2, MG-5; CORE 5.9,
5.10.

Scenario.
- **Missing build items.** Phase 2 lists the context object, dispatcher, hot path
  module, refusal kinds and generated tables. The storage abstraction (CORE 5.9),
  content service (5.10), secrets, `$ctx->http`, `$ctx->rate`, the lifecycle
  runner and the migration runner appear in no phase. Phase 3 moves modules that
  need `$ctx->storage` (bad-URL counters, alias map), `content.read/write`
  (`briefs`) and the `content.changed` seam, whose source (the one save path)
  does not exist until some unscheduled point. Phase 1 exit requires every
  adopted manifest to "pass conformance"; C-08, C-10, C-11, C-29 need the kernel
  and dispatcher that arrive in phase 2.
- **Contradiction.** MG-2 runs all modules' `pre` scripts, then "the new code is
  activated", then all `post`, then `end`. MG-5 says a failed migration "leaves
  the previous code active". After activation the previous code is not active, and
  with no down migrations (MG-4) earlier `pre` scripts of other modules have
  already changed storage. MIGRATION section 5 says `pre` migrations "keep the
  old path readable until phase 9"; phase 3 moves the alias map into `aliases/`
  and the bad-URL counters out of `cache/`. If "keep readable" means copy, edits
  after the upgrade are lost on rollback to the previous `.deb`; if it means link,
  the spec does not say how.
- **Migration code.** Migration scripts are Perl files run by core with a `$ctx`;
  the capability set of that `$ctx` is not stated (MG-3 says only storage and
  config, enforced by lint only).

Fix. Add the storage, content, secrets, http, rate, lifecycle and migration
runners as explicit phase-2 deliverables; run phase 1 conformance in "static
checks only" mode and name which checks wait for phase 2; define a two-phase
migration (stage all, then switch with an atomic pointer) so MG-5 holds; define
the dual-path rule for rollback (write both old and new path until phase 9) and
state the data loss otherwise; give migration its own restricted capability set.

---

## Minor

### F-MIN-1 Dependency policy and feasibility
The lint is "PPI-based" (MODULE-SPEC 17). The repo rejected PPI as a dependency
(`t/lint/215-a-processor-part-stays-a-part.t:27-28`) and `dist/config/sbom-deps.json`
has no PPI entry; the engine's hard Depends are `perl`, `libtemplate-perl`,
`libtext-multimarkdown-perl` only (`debian/control:14-24`). The registry builder
validates against a JSON Schema at install and request-stale time, and no Perl
JSON-Schema validator is in the policy (`Cpanel::JSON::XS` is present in
sbom-deps, which D9 would promote to a hard Depends; the validator is not named).
The `B` optree route (F-CRIT-1) uses only core Perl; a small hand-written
validator for the used schema subset is the alternative. State the choice.

### F-MIN-2 Registry decode cost under CGI is understated
CORE 6.2 puts `points`, `routes`, `actions`, `config_schema`, `user_capabilities`,
`storage`, `log_fields` and manifest identities in one file. The spec's own figure
is 65 ms (`JSON::PP`) against 0.62 ms (`Cpanel::JSON::XS`) for 60 KB
(CORE 5.6, SM1552). A registry carrying about 230 actions with JSON Schemas for
49 modules is plausibly several times 60 KB (estimate, not measured); every CGI
request that is not a hot hit decodes all of it. Split the registry per use
(points and routes shard; actions and schemas shard loaded only by doors).

### F-MIN-3 Dangling and wrong cross-references
- MODULE-SPEC 3.2 N-2 cites `CORE.md 6.7`; CORE section 6 ends at 6.5.
- MODULE-SPEC 6.3 (`api.action`) cites "core gate (10.2)"; section 10 has no 10.1,
  10.2, 10.4, 10.5; schema `files_sha256` cites "MODULE-SPEC 9.6"; the text is in
  10.6.
- MODULE-SPEC section 5 has only 5.4; 5.1 to 5.3 do not exist.
- CORE 9.3 "Deleted" gives phases that do not match MIGRATION: processor copies
  "phase 6" (render path is phase 8, MIGRATION 4 and 00-viability row 1);
  control API chain "phase 3" (phase 5); `--describe` "phase 7" (phase 9);
  `Manager::Lazy` "phase 3 to 6".
- `AUTHORING-GUIDE.md` 10 lists `request.unmatched` budget reading as 6.3 and P-8;
  P-8 is a review item (F-MAJ-4).

### F-MIN-4 P-4 against the baseline
P-4 states `execs_per_request` is 0 on `page/pool` and `page/cgi`, and the schema
sets `maximum: 0`. The baseline has `page/cgi` execs 1
(`dist/config/bench-counters-baseline.json:50-55`) and the control and manager
surfaces 1 to 2. State the baseline as "no increase" or fix the scope.

### F-MIN-5 Memory per worker is only checked on fixtures
`$ctx->storage->cached()` holds a per-process value with no size cap; RSS is
checked "after 500 requests" on the module's own fixtures (P-6, C-23). A store
larger in production than in fixtures grows each worker; worker recycle at 500
(`lazysite-processor.pl:730-761`, verified) bounds lifetime, not size. Add a
maximum entry size and a total per-module cache cap enforced by `cached()`.

### F-MIN-6 `storage_nonempty` and `when` conditions cost a stat per hook per request
`when.storage_nonempty` is "one stat, memoised per process on the directory
identity". Knowing the identity needs the stat each request (the `failed_stats`
counter is gated exactly). Cost is small but belongs in the dispatcher budget
(F-MAJ-3), and the memoisation rule as written would miss a store that becomes
non-empty in another worker.

### F-MIN-7 Map capabilities not verified against behaviour
`registries` writes `sitemap.xml`, feeds and `llms.txt` and a search index but
lists `content.read`, `render.template`, `storage.own`, `jobs.enqueue`
(MODULE-MAP 2); where those files are written is not stated (not verified, 02/05
not re-read here). `x402` may need `egress.operator` (U-11, acknowledged).
`door-mcp` has `actions.dispatch` "as the caller"; the spec does not state how
`channel` and caller identity are bound so a module cannot dispatch as another
identity.

### F-MIN-8 Lifecycle states are incomplete
The state diagram has `installed`, `enabled`, `active (per process)` but no state
for `configured`, `migrating`, `failed`, or `quarantined` (invalid manifest); "an
invalid module is named and left out" (CORE 5.6) has no state or verb to clear
it. `uninstall` without `--purge` "removes the state entry" while the files stay
installed; step 1 of the registry builder re-reads every installed
`module.json`, so the next build re-registers it. LC-6 gives `system` modules no
enable/disable but does not say how a `system` module that fails validation is
handled (a core-adjacent module absent). `upgrade` is drawn between installed
and enabled with no stated transition for an enabled module.

### F-MIN-9 Smaller points
- `$ctx->audit->record`, `->log` and the manifest `summary` accept free text
  with line breaks (see F-CRIT-3).
- `request.unmatched` is a `decide` over every 404, including probe traffic
  (CORE 5.2 phase 9); with `aliases` and `remap` each reading stores, the
  300 us ceiling times module count is the 404 cost; scanners control the rate.
- The elevated list is consistent between MODULE-SPEC 2 and MODULE-MAP 7 (checked
  row by row); but it has no revocation or version binding: a module id keeps
  its elevated set across versions that add code. Bind the allowlist to the
  module's `version` range or digest.

---

## What was checked and found sound

- Counts: 49 modules (28 system, 20 bundled, 1 separate; awk over MODULE-MAP 2),
  34 catalogue points (MODULE-SPEC 6.3), 15 NEW points (MODULE-MAP 6), 13 live
  and 3 refused hook kinds in `lib/Lazysite/Extensions/Hooks.pm` (`%KINDS`).
- Code citations that match: processor accept loop and `MAX_REQUESTS` 500
  (`lazysite-processor.pl:730-761`); remap seam before the 404 (`:2047-2052`);
  `@POOL_PRELOAD` (`lazysite-processor/front-door.pm:81-98`); Odoo internals loaded
  by payments (`lazysite-pay.pl:325, 376`); hard-coded payments job
  (`lib/Lazysite/Daemon/Service/Scheduler.pm:159`); `enabled_keys` re-reads the
  conf per hook call (`Hooks.pm:1018-1035`); `EVAL_PERL => 0` in the engine
  (`lazysite-processor/render.pm:157`); bad-URL guard on every request already
  exists in the pool front door (`front-door.pm:738-757`), so a guard point on all
  requests is not a new cost on the pool.
- The spec's own tone on the in-process limit (MODULE-SPEC 10 first paragraph and
  9.4) is accurate; the problem is that nothing downstream is scaled to it.

## Order of work implied

1. F-CRIT-4 and F-MAJ-5: fix the request ordering and registry freshness before
   any code is built; they change CORE 5.2, 5.6 and the catalogue.
2. F-CRIT-1 and F-CRIT-3: choose the enforcement layer (optree walk, runtime
   tripwire, opaque `$ctx`, process isolation for agent-authored elevated
   modules) and add the missing capabilities; they change MODULE-SPEC 8, 9, 17.
3. F-CRIT-2, F-MAJ-3 and F-MAJ-1: move the gate out of the author's hands and put
   a runtime limit under every budget; then phase 0 can calibrate real numbers.
4. F-MAJ-13 before phase 1 starts; the rest in any order.
