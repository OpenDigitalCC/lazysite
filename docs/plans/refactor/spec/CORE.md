# lazysite core (core API 1.0, spec draft 4)

Status: **PROPOSED**; the phase-0 decisions are ruled (`../DECISIONS.md` section 1), the rest await the owner (`../00-viability.md` section 7).
Draft 4 (11 Dec 2026) follows the reviews in `../review/`; changes are listed in
`MODULE-SPEC.md` "Changelog" and the revision logs `../review/04`, `07` and
`10-revision-log-draft4.md`.
Companion to `MODULE-SPEC.md`, which says what a module may rely on; this file
says what the core is, what it does, what it is not, and which current code
leaves it.

## 1. Summary

1. The core is a request-in, response-out kernel with CGI and FastCGI adapters
   (a PSGI adapter is optional), plus the services every module needs and no
   feature of its own. It stays on Perl and the current deployment model (03 §5).
2. The core owns every security decision that today exists in more than one copy:
   trust gate, address resolution, identity and session, credential checks, ACL,
   user-capability gate, CSRF, body caps, deny-list, security headers, egress
   and SSRF, audit (01 §6.1, 01 clumsy 7). One implementation each; the
   module-free copies in the processor are deleted (section 9.3).
3. The core owns the module system: manifest validation, the generated registry,
   the dispatcher, the context object, capability checks, lifecycle and
   migrations, evolved from the SM1369 hook index (02 §1).
4. The core owns one action registry and one gate sequence for every door; the
   control API door is core, MCP and WebDAV are modules (`door-mcp`,
   `door-dav`) over the same registry (01 clumsy 3, 11).
5. Rendering Markdown is not core. A cache hit is served by a small core hot
   path that loads no module and no template engine and decides from core data
   only (decision file with gate flags and page-gate keys, address deny-set); a
   miss calls the `render` system module (section 5.15).
6. Size (estimate): about 20,000 to 24,600 lines (`wc -l`, comments included)
   for the whole core, of which about 13,000 move from today's library and
   7,000 to 11,600 are new. The draft-3 target of 20,000 is met only at the
   low end; the target is owner decision D40. Basis in section 3.
7. The core isolates modules that open sockets, run programs or load
   `io_deps` (seven modules): each runs in a socket-activated systemd unit under
   a uid of its own, with no view of the site tree, a private PID namespace, a
   system-call filter and the network its egress mode allows, one forked child
   per call, reached over an authenticated IPC contract in which core re-checks
   every service call and re-validates every result (section 5.8). Where a host
   has no systemd with a root installer, those modules are refused. Every other
   module is in-process, trusted, reviewed code whose checks catch mistakes,
   not malice; its outside calls are made by core (section 7).
8. The core enforces budgets at run time: monotonic and thread-CPU clocks,
   per-window counts, hard deadlines, and breakers whose counters every process
   shares; security handlers fail closed per request and are never switched off
   (section 5.17).

## 2. What core is and is not

### 2.1 Core responsibilities

| # | Responsibility | Section |
|---|---|---|
| K-1 | Request and response objects; adapters (CGI, FastCGI pool worker, warm-fork child, relay child, dev server; PSGI optional) | 5.1 |
| K-2 | The request lifecycle: phases, routing, the content route, fallbacks, error pages | 5.2 |
| K-3 | Configuration: one parser of `lazysite.conf`, a typed config service, the schema registry from manifests | 5.3 |
| K-4 | Identity and session: cookie sessions, tokens, trusted proxy, provider sessions, credential verification, login rate limit, credential store | 5.4 |
| K-5 | ACL and user capabilities: path rules, address sets, domain confinement, the capability resolver, the hot-path decision file | 5.5 |
| K-6 | Module loader, registry builder, lifecycle, migrations, policy | 5.6 |
| K-7 | Hook dispatcher: ordering and security slots, `when` conditions, on-error rules, observed effects | 5.6 |
| K-8 | Context services (MODULE-SPEC section 8), opaque, with read-only contexts | 5.7 |
| K-9 | Process model and isolation: what runs inline, warm-fork, relay, and in module workers; the root sync step that writes the workers' units, and the IPC contract | 5.8 |
| K-10 | Storage abstraction: areas, atomic writes, locks, cached reads, SQLite handles | 5.9 |
| K-11 | Content service: the one save path for every door; `content.changed` | 5.10 |
| K-12 | Scheduler and service supervisor (`lazysited`) | 5.11 |
| K-13 | Result and refusal shape; refusal kinds; HTTP mapping | 5.12 |
| K-14 | Action registry and the one gate sequence; the control API door | 5.13 |
| K-15 | Audit trail (frozen record) and the first-party access log | 5.14 |
| K-16 | Page cache, HTTP sidecar, static versioning, the hot path | 5.15 |
| K-17 | Security headers, deny-list, body caps, CSRF and visitor tokens, module keys and random bytes, rate-limit primitive | 5.16 |
| K-18 | Egress policy and the SSRF guard; secrets store | 5.7 |
| K-19 | Site resolution: host to site and content root (multisite) | 5.2 |
| K-20 | System-page fallback mechanism (site, module, embedded) and chrome i18n | 5.2 |
| K-21 | Tooling interfaces: the `lazysite module` verbs, `lazysite check` core checks, installer hooks for module install and migration | 6.3 |
| K-22 | Runtime enforcement: per-call counters, hard deadlines, breakers | 5.17 |
| K-23 | Gate data: gate flags, the address deny-set, rate counters (core-owned, bounded) | 5.5, 5.16 |
| K-24 | Migration runner (two stages) and declarative legacy imports | 5.6 |

### 2.2 What core is not

- Not a Markdown or template renderer: the `render` system module owns front
  matter, Markdown, Template Toolkit, layouts and themes at render time.
- Not a user interface: the manager shell is the `manager` system module.
- Not a protocol server beyond its own control API: MCP, WebDAV, OAuth, OIDC are
  modules.
- Not a feature: forms, handlers, mail, notifications, data tables, payments,
  Odoo, statistics, history, git-sync, registries, aliases, remap, languages,
  maintenance, the bad-URL blocker, backups, domains administration are modules
  (`MODULE-MAP.md`).
- Not a framework: no Mojolicious, Dancer2 or Plack runtime (03 §3, owner
  decision D8). The kernel's `handle($request) -> $response` shape keeps a PSGI
  adapter possible without adopting one.
- Not a sandbox for in-process modules: they are trusted, reviewed code, and
  the checks around them catch mistakes, not malice (MODULE-SPEC 10.1).
  Isolation of modules with sockets, programs or `io_deps` is done by the
  operating system, not by Perl (5.8).

## 3. Size target and basis

All figures are estimates with the basis stated; none is a measurement of code
that does not exist yet. Draft 4 re-estimates every new-code row (review 08
section 5 found the draft-3 isolation row low by a factor of 3 to 4).

| Part | Lines (`wc -l`) | Basis |
|---|---|---|
| Existing library code that moves into core largely as it is | about 13,000 | Sum of `wc -l` from 01 §2 and §7 for `Auth/Session` 1121, `Auth/Identity` 416, `Auth/Settings` 1378, `Auth/Acl` 1331, `Auth/Verify` 323, `Auth/Credential` 175, `Capabilities` 1349, `Extensions/Hooks` 1544, `Paths` 351, `Stores` 283, `SecurityHeaders` 419, `Egress` 188, `Fetch` 103, `Secrets` 127, `Audit` 206, `Timing` 226, `Endpoint` 337, `AccessLog` 118, `Lifecycle` 137, `WarmFork` + `Wire` 589, `Daemon/Supervisor` 1155, `Scheduler` 510, `Jobs` 451, `FrontDoor` 172 = 13,009 |
| Kernel: request and response, adapters, router, config service, context, dispatcher, storage, content service, gate sequence | 3,000 to 5,000 | Estimate; nearest existing equivalents are the processor's request loop, `front-door.pm` (901) and the request-context half of `Manager/Common.pm` |
| Module workers: sync step with the privilege-dropped reader and unit writer; worker parent, call children, containment and IPC framing; the worker-side `$ctx` client; core's `svc` server for every context service with re-validation | 1,800 to 2,900 | Estimate by analogy: `WarmFork` + `Wire` 589 for fork-per-request alone; `lazysite-pool.pl` 503 for a root step that drops privilege; review 08 put the draft-3 shape (two routes, control socket, waivers) at 2,000 to 3,000; draft 4 removes the `setpriv` route, the uid registry, the control socket, the waiver file and the Docker shape, and uses systemd as the supervisor |
| Egress broker, rate buckets and gate data, runtime counters and breakers, migration runner and imports, in-tree schema validator | 1,200 to 1,800 | Estimate; the validator is about the size of `tmp/schema-check.pl` (227 lines); the rest by analogy with `Egress` + `Fetch` (291) and `Jobs` (451) |
| Visitor tokens (hour bucket), module keys, deny-set (one file per address), breaker slots without histograms | 200 to 400 | Estimate; draft 4 removed the placeholder filling, the spent set, the binary index and journal, and the histograms |
| Hot path | 800 to 1,500 | Estimate; today's cache-hit path is spread over `ct-cache.pm` (160), parts of `output.pm` (1035), `request.pm` (410) and the processor's loop |

Sum: about 20,000 to 24,600 lines; the new code inside it is about 7,000 to
11,600. Removals do not lower this sum: the code draft 3 counted as removed
(`Manager/Common.pm` 3,101, hand-kept `ControlApi/Actions.pm` 1,391,
`Declared.pm` 218, duplicate bodies) is not in the moved row, so it shrinks
today's tree, not the core. Against today's runtime of about 105,000 lines
outside extensions (01 §7) the core would be about a fifth.

The draft-3 target of 20,000 lines is met only at the low end of every
estimate. Whether to raise it (recommended: a gate of 25,000 lines with the
table above as per-row budgets, each measured at its phase exit) or to keep
20,000 and require itemised cuts in the moved code is owner decision D40.
`00-viability.md` quotes the same figures.

## 4. Principles

- PR-1 One implementation of each security decision, in core, used by every
  door and every adapter. A copy is a defect (ADR 0001's rationale, generalised).
- PR-2 Data, not code, crosses to the hot path: the hot path reads files Perl
  wrote (the decision file, the page cache, the sidecar), never a second
  implementation of a rule (03 §4 contract sketch).
- PR-3 The registry is read once per process and revalidated by one `stat`
  (03 §6.1 design consequence 1).
- PR-4 Fail closed on security, fail open on availability auxiliaries
  (FEATURES.md:62-64), stated per point in the catalogue.
- PR-5 Nothing added to the web server (ruling recorded as the "nothing added
  to nginx" constraint): the front-end contract of `docs/reference/webserver-wiring.md`
  is unchanged; the public script names remain as shims (5.1).

## 5. Components

### 5.1 Request, response and adapters

`Lazysite::Core::Request` is an immutable value built by an adapter: method,
raw and decoded path, query, host, scheme, headers (all, for core), the
visitor address after `trusted_proxies` (SM929), body reader with a cap.
`Lazysite::Core::Response` is status, headers, body (string, file handle or
code that writes). `Lazysite::Core::Kernel::handle($request)` returns a
response and never prints, never exits.

| Adapter | Status | Replaces |
|---|---|---|
| `Adapter::CGI` | NEW | the CGI half of each of the 11 root scripts (01 §1.1) |
| `Adapter::FCGI` | CHANGES | the processor's accept loop (`lazysite-processor.pl:730-761`), recycle after `MAX_REQUESTS` (500) |
| `Adapter::WarmFork` | CHANGES | `Lazysite::WarmFork` (417) generalised to any route with `execution: "warm_fork"` |
| `Adapter::Relay` | CHANGES | the front door's `_front_relay` fork-and-exec |
| `Adapter::Dev` | CHANGES | `tools/lazysite-server.pl` request handling |
| `Adapter::PSGI` | NEW, optional | none; only if a deployment needs it (owner decision D8) |

Each public script keeps its name and becomes a shim of a few lines that calls
`Adapter::CGI` with a fixed entry (for example `lazysite-manager-api.pl` enters
the control API route). The vhost templates, Hestia templates and the front-end
contract (05 §3, 12 public entry points, 7 numbered duties) therefore do not
change. The routing table exists once, in the registry; `FrontDoor::route`,
`_front_route` and the vhost templates' routing are generated from it or
checked against it (01 clumsy 12).

### 5.2 The request lifecycle

| # | Phase | Core work | Points fired |
|---|---|---|---|
| 1 | adapt | Build the request; start timing | |
| 2 | site | Resolve host to site and content root (multisite; reads the domains store) | |
| 3 | guard | Deny-list (`/lazysite/`, source extensions, module `deny.pattern`s), body cap, path decoding (an undecodable path is 400), trust gate (strip or accept identity headers per `auth_proxy_trusted`, `trusted_proxies`, SM1181), address resolution, the address deny-set (5.16; a listed address is refused 403) | none: data only |
| 4 | hot | If the request is anonymous, a GET or HEAD, the decision file marks the path anonymous-cacheable, no set gate flag covers the path, and the cache is fresh: serve 200/304/gzip and log (5.15) | none (MODULE-SPEC P-1) |
| 5 | identify | Session cookie, token, provider session (`identity.provider`, verdict cached per provider TTL), trusted proxy identity; login rate limit on credential checks | `identity.provider` |
| 6 | gate | Manager address scope (`refuse_manager`), service killswitches for doors; then gate handlers whose `when.state` flag is set or `when.path_prefix` matches, security slot first | `request.gate` |
| 7 | route | Match contributed routes (registry); run access, CSRF or signature, body rules; run the handler in its execution mode or module worker | `request.route` |
| 8 | content | Resolve URL to source (`.md`, `.url`, statics, directory index), ACL, page gates, page cache read; on a miss call `render` | `page.gate`, then in `render`: `page.source`, `markdown.block`, `template.var`, `render.asset`, `render.component`, `page.output` |
| 9 | fallback | Static files, module assets (`/assets/<id>-<file>`), favicon | `request.unmatched`, then the 404 system page |
| 10 | respond | Security headers applied last; `Server-Timing` | |
| 11 | log | Access-log record (with declared module fields), timing | |
| 12 | done | After the response is handed to the web server (pool: after the FastCGI request ends; CGI: after STDOUT is closed); every request, cache hits and core refusals included, filtered by `when.status` as data | `request.done` |

Today this sequence exists as the processor's `main` (01 §3.1) plus a separate
gate sequence per surface (01 §6.1); here it is one sequence for every request.
The order is fixed here and the catalogue (MODULE-SPEC 6.3), P-1 and C-29 follow
it: no module code runs before phase 5, so a cache hit makes no module call;
what must apply to hits (maintenance, page gates, blocked addresses) is core
data the hot path reads (5.5, 5.15, 5.16).

### 5.3 Configuration

- One parser of `lazysite.conf` (flat `key: value`, `alias.<host>.<key>`, block
  lists such as `extensions:`), memoised per process on the file's identity
  (as the processor does today, `lazysite-processor.pl:2436-2518`).
  [CHANGES: about 28 independent parsers today, 01 §4.3.]
- A typed config service: core keys declared in core's schema; module keys
  declared in manifests; `$ctx->config->get` returns typed values; unknown keys
  are kept and reported by `lazysite check`, never dropped.
- The `config-set` allowlist (41 keys today, 05 §3) is generated from the
  schemas, replacing the hand-kept list and `t/lint/18`.
- Other conf files (`handlers.conf`, `nav.conf`, `smtp.conf`, ...) move into
  their owning modules' storage areas or stay where they are as legacy storage
  paths; core parses only `lazysite.conf`.

### 5.4 Identity and session

Owns: `Auth::Session` (cookie mint, verify, renew, revocation, secret rotation),
`Auth::Identity`, `Auth::Verify`, `Auth::Credential`, token verification, the
credential store (`auth/users`, settings JSON), provider sessions (H-1's core
side), and `Auth::LoginRate`. The login rate limiter is part of core, not a
switchable module, honouring the decision register entry that a site must not be
able to switch off its own brute-force protection (02 §4, `decision-register.md:44-66`).

Exposes to modules only `$ctx->identity` (a value) and, to elevated modules,
`$ctx->auth`, `$ctx->users`, `$ctx->sessions`, `$ctx->provider_session`. The
sign-in pages are drawn by the `auth-web` module; credentials are verified by
core.

### 5.5 ACL and user capabilities

- One ACL implementation (`Auth::Acl`), one group closure, one
  `groups_grant_cap` (ADR 0001's shared helper), address sets, domain
  confinement (`Auth::DomainAccess`), private-store confinement.
- The capability map and gate tables are generated from core's declarations and
  module manifests (`user.capability`, `api.action`), replacing
  `Capabilities.pm`'s hand-kept map, `ControlApi::Actions` and
  `Extensions::Declared::mirror` (01 clumsy 3, 11).
- The hot-path decision file (5.15) is written by core whenever an input of an
  anonymous-cacheability decision changes: the ACL store, address profiles,
  `lazysite.conf`, the module registry (enable, disable, rebuild), a gate
  flag (`$ctx->gates->set`, for example the maintenance toggle), or the set of
  front-matter keys named by enabled `page.gate` hooks. It records which path
  prefixes are governed, address-limited or otherwise never
  anonymous-cacheable, every set gate flag with its path prefixes, and the
  gate generation (5.15). The writer is the process that made the change (a
  door, the CLI, the installer, the daemon), never a page worker, and follows
  the writer protocol of 5.15 (remove, change, write anew), so a failed writer
  leaves no stale decision file.

### 5.6 Module loader, registry, dispatcher

Registry builder. It runs only in a writer process: a lifecycle verb (enable,
disable, configure, upgrade, install), the CLI, the installer or the daemon.
A page worker never builds or writes the registry; it reads it.

1. Read every installed module's `module.json`; validate (schema, MODULE-SPEC 3.3 rules,
   policy). An invalid module is named and left out; others continue.
2. Resolve the enabled set from `extensions:` (module ids or legacy keys) plus
   all `system` modules plus satisfied `auto_install` glue modules.
3. Topological sort; per point, order handlers by `before`/`after`, then
   dependency order, then id.
4. Compute granted capabilities (declared intersected with the policy file,
   MODULE-SPEC CAP-1) and each module's tier (MODULE-SPEC 10.3), and check
   every module's `files_sha256` (MODULE-SPEC PV-1).
5. Write two shards atomically, each with a generation number: the request
   shard `lazysite/modules.registry.json` (points, routes, order, tiers,
   declared capabilities, storage, log fields; what the page worker reads) and
   the doors shard `lazysite/modules.registry-doors.json` (actions with
   parameter schemas, MCP tools, config schema, user capabilities; read by
   doors, the manager and the CLI). Each records the digest of the
   `extensions:` value and the identity (device, inode, mtime, size) of every
   manifest and of the policy file it read. During migration it also writes
   the legacy `extensions.index.json` (`MIGRATION.md` 3.3).

Freshness at request time (keeps today's guarantee G-1 that a disabled module
never runs from a stale index, `Hooks.pm:22-26`, at O(1) cost): the process
holds the decoded request shard keyed on its file identity. The config service
already parses `lazysite.conf` when its identity changes (5.3); at that parse it
computes the digest of the `extensions:` value and compares it with the
registry's. Only a mismatch of that digest (a change of the enabled set)
counts; any other edit of `lazysite.conf` (a module saving its own key) leaves
the registry valid. On a mismatch (F-MAJ-5):

- a page request dispatches with the **previous registry intersected with the
  new enabled set**: a module removed from `extensions:` stops at once
  (removal is always safe); a module added waits for the rebuild;
- a writer-class request (a door, an action, a non-safe route, the CLI) runs
  the builder under the build lock before it dispatches, so a CGI-only site
  without the daemon rebuilds on the first such request; the daemon, when it
  runs, rebuilds at once. The
granted elevated capabilities and tiers are recomputed from the policy file at
load, so the request path never trusts the shard's copy (MODULE-SPEC CAP-1).
[CHANGES: today `enabled_keys` re-reads and parses `lazysite.conf` at every
hook call, `Hooks.pm:1018-1035`.]

Dispatcher: per point an array of `{ module, handler, when, tier }`; `when`
conditions evaluated before any `require`; first dispatch to an in-process
module compiles its package from its own `lib/` (no `@INC` search beyond it,
keeping today's shadowing guard, `Hooks.pm:972-1016`); a call to an isolated
module goes to its worker (5.8). Each call is wrapped in `eval`, timed (5.17),
deadline-armed and checked for its return type (MODULE-SPEC 6.1); the point's
on-error rule applies to every fault. Within `request.gate` and `page.gate` the
security slot runs first (MODULE-SPEC D-5).

Migration runner: runs `imports` and the two stages of MODULE-SPEC 12.3 per
site from `install.pl` and `lazysite upgrade`, with the migration context
(MODULE-SPEC MG-3), recording progress in `modules.state.json` so an
interrupted run resumes at the first unfinished script.

Registry decoding: the registry is JSON. `JSON::PP` decoded a 60 KB index in
65 ms against 0.62 ms for `Cpanel::JSON::XS` (SM1552, 03 §2). Phase 0
confirmed the direction on today's 146,881-byte index: the first decode in a
fresh perl took 2.10 ms with XS against 141.5 ms with `JSON::PP` (ratio 67.35),
and load plus first parse about 10.6 against 172.6 ms; the absolute `JSON::PP`
figure is 2.2 times the quoted one, and the index is larger than the 60 KB
one (`phase0/MEASUREMENTS.md` item 4; one run). Core uses
`Cpanel::JSON::XS` when present; owner decision D9 asks to make it a hard
dependency.

### 5.7 Context services

Implemented by core packages under `Lazysite::Core::Context::*`, built per call,
each checking the granted capability set at the call. Notable implementations:

- `http`: `Lazysite::Egress::may_invoke`/`within_caps` (mode from the caller,
  never chosen), `Lazysite::Fetch` SSRF guard for `egress.content`, host rules
  from the manifest's `egress`, timeouts, per-request call caps.
- `secrets`: `Lazysite::Secrets` with the module id as owner.
- `storage`: section 5.9; for an isolated module every storage call is a
  `svc` served by this same implementation (5.8.4). `content`: section 5.10.
- `crypto`, `random_bytes`, `visitor_token`: 5.16.
- `log`, `audit`: the module id is always recorded; secret values registered
  with the secrets service are redacted before any write (defence beside C-13);
  control characters are stripped and fields cut (MODULE-SPEC 8.7).
- `rate`, `gates`: 5.16.
- The context object is opaque (inside-out; state in core-private storage) and
  carries a read-only flag set by where it runs (MODULE-SPEC 10.4); in an
  isolated module's worker the same API is a client of the IPC contract (5.8).
- Observed effects: each context records the writes and outbound calls a
  handler makes; a durable write in a call declared non-mutating dies
  `capability_denied` and is audited (MODULE-SPEC AC-6). This holds for both
  tiers, because an isolated module's writes are `svc` calls.
- Service calls (MODULE-SPEC D-3): during a provider method, core limits the
  provider's context to the method's declared `effects`; an elevated effect
  also needs the caller to hold it. A `$ctx` call outside that set dies
  `capability_denied` and is audited, so `effects` is enforced, not
  self-declared (N-M4). Faults inside the method count against the caller's
  breaker slot for that service, not the provider's points.

### 5.8 Process model and isolation

#### 5.8.1 Where code runs

| Where code runs | What runs there | Context |
|---|---|---|
| Pool page worker (FastCGI) | phases 1-12 for pages, inline routes, in-process request-time hooks | read-only (MODULE-SPEC 10.4) |
| Warm-fork child | in-process routes with `execution: "warm_fork"`; parent preloads the route modules' code only and never reads a request (SM1226) | full |
| Relay child | in-process routes with `execution: "relay"` (fork and exec, `RELAY_MAX`, `RELAY_NICE`, `RELAY_TIMEOUT`) | full |
| CGI process | everything in-process, one request | read-only for page phases; full for non-safe routes and actions |
| Scheduler child | one in-process job | full; egress mode `scheduled` |
| Service child | one supervised in-process service | full |
| Module worker call child | one call (handler, route, action, job run or service method) of one isolated module of one site, forked by that module's worker parent (MODULE-SPEC 10.3) | the context of the calling point, served over IPC; programs and the `work` area local |

The pool launcher (`tools/lazysite-pool.pl`), unit hardening and per-site
privilege separation are unchanged (03 §6.3).

Trust direction. Isolation protects core, the site and other modules from an
isolated module. It does not protect a module from core: core runs as the site
user, so any process of the site user is as trusted as core (MODULE-SPEC 10.1).
Every rule below is written for that direction.

#### 5.8.2 Module workers

Which modules: those holding `net.socket` or `process.exec`, or with an
`io_deps` entry (MODULE-SPEC 10.3 T-1, owner decision D37); seven in
MODULE-MAP 2. A module whose only outside reach is HTTP that core performs
(`egress.*`) or an outside-service secret (`secrets.own`) runs in-process:
core makes its calls within core's timeouts, host rules and SSRF guard, which
is the same bound the waiver of draft 3 relied on. What that gives up is
stated in MODULE-SPEC 10.1.

One route, systemd (owner decision D38). Where there is no systemd with a
root installer, isolated modules are refused (5.8.3).

Evidence (read-only study; no root on the study host, so nothing ran in a
unit there; MIGRATION phase 0 item 5 ran the units on a lab VM, systemd
257.13, and 123 of 123 cases passed, 4 not covered in the spike itself (the
vhost templates, the Hestia host, `C32-net-privatenetwork@p0a`,
`C32-read-other-work@p0b`; the vhost check and a Hestia run were made
afterwards, 5.15 and 5.8.3), with the deviations noted below:
`phase0/SPIKE-ISOLATION.md` sections 1 and 6):

- The pool launcher starts as root and drops to the site user before it execs
  the processor (`tools/lazysite-pool.pl:221-245`, exec at `:427`); the daemon
  drops the same way (`tools/lazysited.pl:156-166`). Neither can later start a
  process under another uid, so the units below are written by a root step.
- A fork-per-request server on a framed unix socket with a per-child alarm
  exists (`lib/Lazysite/WarmFork.pm:211-283`; `WarmFork/Wire.pm` framing).
- `systemd.exec(5)` on the study host (systemd 257, kernel 6.12, cgroup v2)
  documents every directive named below; `IPAddressAllow=` is in
  `systemd.resource-control(5)`; the dynamic uid range is 61184 to 65519.

**Units.** Per isolated module and site, `lazysite-mod-<site>--<id>.socket`
and `.service`, written by the root sync step (below) from root-owned inputs
only. The socket unit listens on `/run/lazysite/mod/<site>/<id>.sock`
(directory `root:root 0711`, `SocketUser=` the site user, `SocketMode=0600`)
and starts the service on the first connection (`Accept=no`). The service
exits after 60 s without a call (measured: it left at 60 s, and its socket
stayed active; the first call after activation took 275.38 and 236.84 ms, the
call after an idle exit 252.26 and 306.73 ms on the lab VM, `phase0/SPIKE-ISOLATION.md`
section 3) and systemd restarts it on failure
(`Restart=on-failure` with back-off); systemd is the supervisor, so lazysite
runs no supervisor process and core needs no control channel. The service:

- identity: `DynamicUser=yes` (a uid per unit name, never the site user's, in
  no site group);
- view: `RootDirectory=` an empty root-owned directory with
  `BindReadOnlyPaths=` for `/usr`, `/lib`, `/lib64` (where present),
  `/etc/ssl/certs` and the module's code directory of the active version
  (5.8.5); with a `work` area (MODULE-SPEC ST-9) `StateDirectory=` bound at
  `/work`, owned by the dynamic uid (**open: this form did not start on the
  lab image, see "Work area" below**); `/etc/resolv.conf` only with
  `isolation.dns: direct`; nothing of the site tree;
- hardening: `NoNewPrivileges=yes`, `CapabilityBoundingSet=` (empty),
  `PrivatePIDs=yes`, `ProtectProc=invisible`, `ProcSubset=pid`,
  `PrivateTmp=yes`, `PrivateDevices=yes`, `ProtectKernelTunables=yes`,
  `ProtectKernelModules=yes`, `ProtectControlGroups=yes`, `ProtectClock=yes`,
  `ProtectHostname=yes`, `RestrictSUIDSGID=yes`, `LockPersonality=yes`,
  `MemoryDenyWriteExecute=yes`, `RestrictNamespaces=yes`,
  `SystemCallFilter=@system-service` with `~@privileged @resources @mount
  @debug @module @raw-io @reboot @swap @cpu-emulation @obsolete` and a second
  `SystemCallFilter=` line that re-allows `setrlimit` and `prlimit64`, which
  the per-call `RLIMIT_CPU` of 5.8.4 needs (with `~@resources` alone,
  `prlimit64` killed the call child with SIGSYS; which syscall group lists
  `prlimit64` was not checked: `phase0/SPIKE-ISOLATION.md` section 6 item 2),
  `SystemCallArchitectures=native`, `KillMode=control-group`; `LimitCPU=`,
  `LimitAS=`, `LimitNOFILE=`, `TasksMax=` (four per `max_concurrent` slot plus
  two, plus a term from the module's exec profile so a module that runs
  programs can start them: 10 for `max_concurrent` 2 was enough for `p0a` and
  not for `p0b`, because one `git push` needs the call child, `git`,
  `git-remote-http`, the askpass helper and `pack-objects`; `p0b` ran with 24;
  the term's value is not set, and the phase which sets it is not yet stated;
  `phase0/SPIKE-ISOLATION.md` section 6 item 6);
- network per `isolation.egress`: `none` and `brokered`: `PrivateNetwork=yes`,
  `RestrictAddressFamilies=AF_UNIX`; `direct`: `RestrictAddressFamilies=AF_UNIX
  AF_INET AF_INET6`, `IPAddressDeny=any`, `IPAddressAllow=` the addresses the
  sync step resolved for the declared hosts (plus the resolvers with
  `isolation.dns: direct`). Ports are not limited by the OS in `direct`
  (residual, MODULE-SPEC T-2). A module that connects to an address outside
  `IPAddressAllow=` sees a timeout, not a refusal: the probe's connect ended in
  ETIMEDOUT at its 2 s limit (`phase0/SPIKE-ISOLATION.md` section 6 item 3), so
  core's connect timeout for the module has to be short (an inference from the
  timeout: the filter drops the packet).
- work area, open. `DynamicUser=yes` with `StateDirectory=` bound at `/work`
  did not start on the lab image: every form that used `StateDirectory=`
  failed with "Failed to allocate user namespace: Operation not permitted",
  then "Failed to set up mount namespacing". A form with a static user and a
  work directory the sync step creates and binds started, and the work-area
  module of the spike ran in it. The same failure and the same working form were
  seen on the Hestia host; both are Debian 13 lab VMs of the same kind, so that
  does not separate the image from the unit as the cause
  (`phase0/HESTIA-U14.md`). The cause of the failure has not been found
  (the logs do not show it; a failure of the dynamic user's name to resolve in
  one run, with `libnss-systemd` missing as a possible cause, is unchecked), so
  this section does not choose a form: the form stays open until the cause
  is found. The `bound` form needs a static uid per work-area module, which D29
  and the scale paragraph below (a uid only while the unit runs) did not plan
  (`phase0/SPIKE-ISOLATION.md` section 6 item 1; `../PHASE-0-REPORT.md` section
  3.4, N2).

On every accepted connection the worker reads `SO_PEERCRED` and closes it
unless the peer uid is the site user's (passed in the unit); mode 0600 already
keeps every other uid out, other sites and module workers included. The worker
never acts on identity sent in a frame (5.8.4).

Scale (V3-M4). A dynamic uid exists only while its unit runs. The host-wide
range holds 4,336 ids (`systemd.exec(5)`), so with all seven isolated modules
active at once a host serves at most 619 sites; idle exit makes the usual load
the modules in use in the last minute. Memory: one resident parent per active
module and site, an estimated 10 to 20 MB each (a Perl interpreter with core
libraries; not measured on a lazysite worker; the phase 0 spike did not record
it, `phase0/SPIKE-ISOLATION.md` end of section 6). A static uid for a work-area
module does not follow this argument (work area, above). `lazysite
check` reports active workers per host and WARNs at 80% of the id range.

**Sync step.** `lazysite-modworkers --sync <site>`, run as root by a path unit
on the site's registry file, by the installer and by package upgrades;
coalesced to at most one run per site per 10 s. It:

1. takes the site user's uid from the site's root-owned pool unit
   (`lazysite@<site>`, `User=`), never from ownership of files in the site
   tree;
2. forks a child that drops to that uid and reads the registry and
   `lazysite.conf` as untrusted nominations: opened with `O_NOFOLLOW`, regular
   files only, at most 1 MiB, decoded in the child, which returns over a pipe
   only module ids matching `^[a-z][a-z0-9-]{1,39}$` and host strings
   matching a host-name pattern of at most 253 bytes; anything else is dropped
   and logged without echoing content (V3-M8);
3. in root, keeps only ids whose manifest is in the root-owned package tree,
   listed in the release manifest (5.8.5), valid against the schema and the
   policy file, and whose tier is isolated, and takes code path, capabilities,
   egress mode, limits and the `svc` allowlist (5.8.4) from those files only;
4. resolves the nominated hosts of the module's declared host keys only,
   drops every address in the SSRF guard's refused classes (loopback,
   link-local, private, unique-local, multicast, cloud metadata) unless the
   policy file allows that host (V3-m3), writes the units atomically, runs
   `systemctl daemon-reload` and restarts units whose definition changed.

A site chooses which of its enabled isolated modules get units and the hosts
its operator configured; it cannot choose code, uid, paths, capabilities,
egress mode or limits.

#### 5.8.3 Deployment shapes

| Shape | Isolated modules |
|---|---|
| systemd host with a root installer (pool, `lazysited`, Hestia with `--pool on`) | Available. Documented in systemd 257 on the study host; run in a unit on the lab VM (systemd 257.13), 123 of 123 cases pass, 4 not covered in the spike itself (the vhost templates, the Hestia host, `C32-net-privatenetwork@p0a`, `C32-read-other-work@p0b`; phase 0, `phase0/SPIKE-ISOLATION.md` section 1). On a Hestia 1.10.11 host (Debian 13.8, systemd 257.13, 23 December 2026) the second run passed 123 of 123, 4 not covered; the first run failed 10 cases, all on their controls, because Hestia mounts `/proc` with `hidepid=invisible` and the harness, as the site user, could not find the worker's process: the harness changed to read the pid and uid from systemd's record of the unit, "the ten failures were the harness's, not the isolation's" (`phase0/HESTIA-U14.md`). Core, as the site user, cannot read another uid's `/proc/PID` on such a host, so anything that has core look at a worker through `/proc` must use systemd's record or the worker's socket there; the unit's `cpu.stat` was readable. Not run on Hestia: the Hestia vhost templates and a deployed lazysite site with its pool on the same host; the VM was not restarted after Hestia's installer asked for it (MODULE-MAP U-14) |
| systemd host, plain CGI, units installed by root | Available; the CGI process (site user) connects to the socket |
| Docker image | Refused (D38; draft 3's D36 withdrawn). The recommended later route is one sidecar container per isolated module (its own uid, no site volume, only the socket directory shared, network per egress mode), outlined here, not specified in core API 1.0 |
| Plain CGI without root (shared hosting) | Refused. The policy file is site-owned there, so `lazysite check` reports "security enforcement: review only" for the in-process tier too (MODULE-SPEC CAP-1) |
| Development server (`tools/lazysite-server.pl`) | The kit's simulated worker (same user, same IPC); never serves a site |

"Refused" means enable answers `isolation_unavailable`. There are no waivers
(D30 withdrawn by D37: everything draft 3 allowed a waiver for now runs
in-process by rule, and a module with sockets, programs or `io_deps` was never
waivable). `lazysite check` reports the shape detected per site.

#### 5.8.4 IPC contract

One call per connection: core connects, sends one `call`, serves the call's
`svc` requests, reads one `result` or `fault`, and closes. The worker parent
preloads the module's code once (the warm-fork pattern,
`WarmFork.pm:211-283`), accepts, checks the peer and forks a **call child**
per connection, at most `isolation.max_concurrent` at once; it never handles a
call itself.

Call child containment (V3-C1). Immediately after `fork`, before it reads
anything, the child closes the listening socket and every descriptor other
than its connection, and the parent and the child both put the child in a
process group of its own. The parent is a child subreaper
(`PR_SET_CHILD_SUBREAPER`). When the call ends or its deadline passes, the
parent sends `SIGKILL` to the call's process group and then to every process
in the unit's PID namespace (`PrivatePIDs`, so `/proc` lists only the
worker's own processes) other than itself and the process groups of live
calls, which catches a descendant that changed group. No process started for a
call outlives it, and none holds the listener. The child's `RLIMIT_CPU` is the
class's hard deadline rounded up to the next second. Measured on the lab VM
(`phase0/SPIKE-ISOLATION.md` section 5): a call with a 1,500 ms deadline was
killed 15 to 19 ms after it, a concurrent call of the same module completed
(0.83 and 0.84 s), and the killed call's descendant was gone.

Admission (V3-M7). A connection over `max_concurrent` is answered at once with
`{ "t": "busy" }`, which core turns into `service_unavailable`; that is not a
fault (MODULE-SPEC RE-3). One slot is held for calls that are not anonymous
requests (signed-in callers, gates, identity, jobs, `content.changed`): an
anonymous request holds at most `max_concurrent - 1` slots, and a module with
a public route has `max_concurrent` of at least 2. Measured: a third call with
two in flight (`max_concurrent` 2) was answered `busy` in 15 and 20 ms
(`phase0/SPIKE-ISOLATION.md` section 5).

Frames: a 4-byte big-endian length, a 1-byte type, then the payload; type `J`
is UTF-8 JSON (at most 4 MiB), type `B` a binary chunk of at most 1 MiB that
belongs to the stream named by the preceding JSON frame. Messages:

- core to worker: `{ "t": "call", "id", "token", "point", "handler", "key",
  "args", "request": <the request view of MODULE-SPEC 8.2>, "identity":
  <view>, "config": {own typed keys}, "now", "deadline_ms", "read_only" }`.
  A request body over 1 MiB follows as `{ "t": "body", "id", "bytes" }` and
  `B` chunks up to the route's `max_body_kb`.
- worker to core, during a call: `{ "t": "svc", "id", "token", "seq",
  "service", "method", "args" }`, answered by `svc_result` or `svc_error`
  with the same `seq`; large values come back as a `stream` header and `B`
  chunks.
- worker to core: `{ "t": "log", ... }` (applied by core with MODULE-SPEC 8.7
  stripping, cuts and redaction), then exactly one `{ "t": "result", "id",
  "value", "cpu_us" }` or `{ "t": "fault", "id", "kind", "message" }`.

Every string in a frame is UTF-8; a request value that is not valid UTF-8 is
sent as `{ "$b64": "<base64 of the octets>" }` and the worker's API returns
octets for it.

Binding and authority (N-C1, V3-M1). `token` is 16 random bytes core creates
per call and keeps, with the call's context (identity, granted capabilities,
read-only flag, deadline, point and call kind, and for a service method the
caller), in its own memory for that connection only. Core answers a `svc`
only when (a) its `id` and `token` equal the call in flight on that
connection, (b) the capability is granted (MODULE-SPEC CX-3), and (c) for an
elevated service method, the pair (method, call kind) is on the module's
**`svc` allowlist** in the policy file (D43), for example `odoo`:
`provider_session->start` only in its sign-in `request.route`; `history` and
`git-sync`: `content->write` only in `api.action` calls whose gate sequence
passed and in their own jobs. Anything else dies `capability_denied` and is
audited. `svc` frames carry no identity: authority comes from the context core
holds, never from the frame; the `identity` view in the `call` frame is
information for the handler's logic only. The token is useless outside that
connection and after the call.

Re-validation (N-M3). Core treats everything a worker returns as untrusted
input: a response is a descriptor `{ status, type, headers: [[name, value]],
body | stream, redirect: { code, location }, cookies: [...] }` to which core
applies the MODULE-SPEC 8.2 rules as `$ctx->response` does in-process, and a
descriptor that breaks one is refused (not repaired) as a fault; a point's
return value is checked against its type and declared schema; block and
template-variable output goes through the sanitiser (S-8).

Storage, secrets, keys, the clock. Storage is served by core over `svc` with
the same atomic writes, quotas, read-only refusal (CX-5) and observed effects
(AC-6, C-33) as in-process; `cached` values are cached in the call child for
the call only. The one exception is a `work` area (MODULE-SPEC ST-9), which
the call child reads and writes itself under `/work`. Secrets and
`$ctx->crypto` are `svc` calls; `now` is the call frame's value. A worker holds
no file of the site, and core sees every durable write to the site that an
isolated module makes.

Programs (MODULE-SPEC 9.5). The call child runs `$ctx->exec` itself, inside
the unit: same uid, view, network and limits, cwd the `work` area, arguments,
environment and credential channel from the exec profile. Core never runs a
module's program as the site user.

Measurement (F-MAJ-1). Core measures each call's wall time and crossing;
`cpu_us` from the worker is advisory. The enforceable CPU measure is the
unit's cgroup `cpu.stat` usage, which core reads at each window end and
divides by the window's calls: a mean over the budget times the factor is a
budget breach (MODULE-SPEC RE-2), as for in-process modules. The hard bounds
are the deadline kill and `RLIMIT_CPU`. Measured: the site user can read the
unit's `cpu.stat`, and five calls of a 200 ms spin raised `usage_usec` by
1,172,802 and 1,185,380 against 1,000,000 expected, 17 to 19 percent above the
spin, which is the calls' own cost and is not separated in the rows. The
per-window division by calls is core code and was not tested
(`phase0/SPIKE-ISOLATION.md` section 4).

Cost (V3-M6). Probe `tmp/v4-fork.pl` on the study host at load average about
11 (an upper bound): fork from a 20 MB parent 4.3 ms median, 5.3 to 5.6 ms
p95; a framed JSON round trip 0.29 to 0.37 ms median. This draft's line "a
call costs about 1 to 5 ms of wall time plus 0.3 ms per `svc`" did not hold in
the phase 0 spike (stand-in modules, lab VMs; `phase0/SPIKE-ISOLATION.md`
sections 2, 3 and 6 item 7). Per call, p50: 7.22 to 14.83 ms with a fork per
call and 6.22 to 14.77 ms pre-forked; per `svc`, p50: 0.60 to 1.40 ms with a
fork per call and 1.23 to 1.69 ms pre-forked (two runs, two modules, on 2
vCPU). The first call after idle costs 237 to 307 ms of wall time (Perl start
and preload), which the per-call figures do not include. The same module's p95
differed 2.6 to 3.2 times between two runs on 2 vCPU. A call may send at most
64 `svc` frames (proposed), and the next dies `service_unavailable` and is
counted as a fault, so core-side `svc` work per call is bounded; 66 sent were 64
answered and 2 `service_unavailable` (section 1). Core charges the call as the
**crossing** (MODULE-SPEC P-13: a wall-time ceiling per call, **13 ms p95 per
crossing on lab hardware, with the pre-forked form used, ruled by the owner on
23 December 2026 and the design goes ahead unchanged**; `../PHASE-0-REPORT.md`
section 3.4, N1) and shows the count per page in `Server-Timing`. The 6 ms
proposed here earlier was not met: p95 was 8.83 to 28.64 ms on 2 vCPU, and on
the 4 vCPU bench VM, idle, in two runs, 9.07 to 12.83 ms with a fork per call
and 7.86 to 11.05 ms pre-forked (no run under an applied load was made). The
worker pre-forks: the parent keeps up to `max_concurrent` idle
children that have already closed the listener, hands each accepted
connection to one over a socket pair (`Socket::MsgHdr`, D26; the spike passed
the C-32 cases with `syscall(sendmsg/recvmsg)` instead, and whether that is fit
for production is not shown) and forks a
replacement after the call ends, and each
child still serves exactly one call. The pre-fork is in the design by that
ruling, and this section no longer states as a measured fact that it takes the
fork out of the latency path: on 2 vCPU the p50 was 7.6 and 6.2 ms pre-forked
against 7.2 and 7.2 ms with a fork per call (run c11) with no change at p95,
and on the 4 vCPU bench VM the median was 5.8 to 6.1 ms pre-forked against 7.1
to 7.6 ms (section 2). No row separates the fork from the rest of the round
trip. Isolated modules contribute to no `hot`
point, and on the page-render points (`page.source`, `markdown.block`,
`template.var`) a page makes at most 4 crossings (proposed); beyond that core
renders the point's error marker and the render is degraded (5.15).

#### 5.8.5 Module code and versions

The package installs each module version to
`/usr/share/lazysite/modules/<id>/<version>/`, root-owned and write-once: the
package build refuses a changed digest under an existing version (V3-m5). A
version is kept until no site's `modules.state.json` names it (the postinst
prunes). The release manifest `/usr/share/lazysite/release/modules.json`
(root-owned) lists every shipped module version with its installed-tree
`files_sha256`, and a `min_version` per module below which the loader refuses
to load it (V3-m4). The loader and the sync step load module code only from a
directory the release manifest lists with a matching digest; any other is
refused `digest_mismatch` (`--dev` on the development server only lifts
this). The registry records each module's version, and the request path
compares it with the state file's (one `stat`), so a package upgrade under an
unchanged enabled set is seen. A site selects a version by its state file;
stage 1 of an upgrade (MODULE-SPEC 12.3) keeps serving the previous version's
directory, which the package did not replace (F-MAJ-13, F-MAJ-10).

### 5.9 Storage abstraction

Per module, per declared area: a directory under the site's `lazysite/` tree
(or a legacy path), created on install with the site's group-writable mode
policy (`lazysite/` 2775, files 0660, 01 §6.2), owned by the site user for
both tiers (isolated workers reach their areas only through core, 5.8.4). The
exception is kind `work` (MODULE-SPEC ST-9): a directory outside the site
tree, owned by the worker's uid (a dynamic uid or a static one: the form is
open, 5.8.2), the only place an isolated module
writes itself, never in site backups. An area of kind `templates` is scanned
at write time (MODULE-SPEC 17.3) and is the only kind `render` reads layouts
and theme templates from (N-m3). Core
refuses symbolic links in every area and reads areas with no-follow opens. Operations: confined relative
paths; atomic write by temp file and rename with zero-byte refusal and realpath
confinement (the hard invariant of 05 §4); JSONL append under `flock`; named
locks; `cached` reads keyed on file identity; `sqlite` handles opened by core
with the area's file. Readers never turn an unreadable file into an empty
answer (`Stores.pm`, lint 121).

### 5.10 Content service

The one save path for pages and files: deny-list, ACL for the caller,
private-store relocation of a write into a protected folder (today done by
callers, for example `extensions/git-sync.pl:440-550`; C-33 checks it),
mtime-conflict detection, locks shared between doors (today shared by the
manager and DAV, 05 #49 and #59), atomic write, cache invalidation, then
`content.changed`. Doors (`door-dav`, MCP tools, `files` actions, history
restore, `git-sync`) all write through it. Content is octets: text and binary
files alike. [CHANGES: today path confinement exists in four places, 01 §6.1.]

### 5.11 Scheduler and supervisor

`lazysited` and `Lazysite::Daemon::Supervisor` stay. The supervisor runs
`daemon.service` contributions and the scheduler; the scheduler runs
`scheduler.job` contributions from the registry with a ledger in
`lazysite/daemon/` and a lock per job. The hard-coded jobs (`payments_handoff`,
the stats job, `Daemon/Jobs.pm:33-85, 388-403`) become contributions of their
modules. Whether the daemon runs remains the operator's switch (today the
`daemon` extension, born disabled); a site without the daemon runs no jobs,
and `lazysite check` says so for every module that declares jobs.

### 5.12 Result and refusal shape

- Success: `{ ok: 1, ... }`.
- Refusal: `{ ok: 0, kind: <kind>, error: <message>, field?: <name>,
  retry_after?: <seconds>, errors?: [...] }`. [EXISTS as the house shape, for
  example `Manager/Remap.pm`, `Hooks::declared_refusal_status`.]
- Core kinds and HTTP status: `invalid` 400, `unauthenticated` 401,
  `forbidden` 403, `not_found` 404, `conflict` 409, `too_large` 413,
  `rate_limited` 429 with `Retry-After`, `disabled` 409, `maintenance` 503,
  `store_fault` 503, `internal` 500, `capability_denied` 500 (a module defect,
  audited), `policy_refused` 403, `module_tripped` 503 (5.17),
  `isolation_unavailable` 409. Modules add kinds with `refusal.kind`, named
  `<ns_>_<rest>` (MODULE-SPEC N-1); frozen hyphenated kinds (today
  `store-uninspectable`) are claimed through `legacy_names.refusal_kinds`.
- Pages answer refusals with system pages (403, 404, maintenance); doors answer
  JSON (control API, MCP `data.reason`), DAV status lines.

### 5.13 Action registry and the gate sequence

One registry holds every action: core's own (id `core`) and every module's. One
gate sequence, used by the control API door, the MCP door and CLI action calls:

1. trust gate and identity (phases 3 and 5);
2. door killswitch (`control_api_enabled`, `mcp_enabled`, ...; 05 #38);
3. `request.gate` handlers (5.2 phase 6; security slot first);
4. action lookup; refusal of retired spellings with the new name (05 §2:
   the four old address-profile names);
5. module enabled, or `read_while_off`;
6. user-capability gate (`gate`, `cookie_cap`, channel rules of ADR 0003);
7. scope confinement and instance-wide refusal for confined callers;
8. CSRF for cookie callers on mutating actions; a token minted for a module's
   manager page carries that module's namespace and admits only that module's
   own actions, on reads as well as writes (MODULE-SPEC MP-3, N-M5, V3-m11);
9. schema validation of params;
10. rate limit (token bucket, burst 200, 20/s today, 05 #43);
11. handler;
12. audit row (mutating actions), crash audit row on die;
13. response in the door's shape.

This replaces the `if/elsif` chain (`lazysite-manager-api.pl:1657-3447`), the
360-line `tools/call` block (`lazysite-mcp.pl:5113-5472`), `Declared::run_action`,
and the lints that held them equal (`t/lint/22`, `57`, `58`, `218`) (01 §3.3-3.4).

### 5.14 Audit and access log

- Audit record frozen: `ts | user | action | target | ip | status | origin [| detail]`.
  Origins in use today include the doors (`ui`, `api`, `dav`, `mcp`, `cli`,
  `install`, 05 §3) and others written by extensions and handlers (`web`,
  `form`, `timer`, `manager`; `auth` at `lib/Lazysite/BadUrl.pm:79`); each
  non-door origin is claimed by its module in `legacy_names.audit_origins`, and
  new module rows outside a door call use `system`. The module id goes in
  `detail` as `mod=<id>` so the frozen fields do not change; core strips the
  field separator and line breaks from every field (today `Audit.pm:153`).
- Access log: the first-party JSONL with `tm` phases (SM1144); module fields
  only as declared `log.field`s. Availability is measured from it (05 §4), so
  every request, including hot-path hits, writes it.

### 5.15 Cache and hot path

The hot path (`Lazysite::Core::Hot`, one file, Perl core modules only) serves an
anonymous GET or HEAD from: the page cache (mtime freshness, `ttl:`), the HTTP
sidecar (`lazysite/cache/enc`, SM1498: digest, gzip, 304), content statics
with hash versioning (`StaticVersion`), using only the decision file to decide
anonymous cacheability. It loads no template engine, no Markdown, no module;
it falls through to the kernel on any doubt. It is the unit 03 §5 recommends
making "small, dependency-free, separately testable", and its inputs are the
on-disk contract a compiled executor would need (6.5).

Page cache location (V3-M3). The page cache moves from `foo.html` beside
`foo.md` to `lazysite/cache/pages/`. The front-end contract serves existing
files directly (`docs/reference/webserver-wiring.md:66-70`), so a cache file
in the document root would be answered by the web server with none of the
rules below; under `lazysite/`, which the deny-list refuses, every hit passes
through core. Existing `foo.html` cache files are deleted at the switch
(MIGRATION phase 8) and refill. Whether every vhost template refuses
`/lazysite/` before serving a file was checked in phase 0 on Apache 2.4.72 and
nginx 1.26.3 (lab VM, 23 December 2026, `phase0/VHOST-CHECK.md`): "no canary
file was served by any of the nine templates, in either site state, in any of
the 8,986 requests" (8,982 refused, four were the 301 of `/lazysite`, followed
to a 403), and the harness was shown able to see a served canary on both
servers. The four templates with their own block refuse in the server in the
`no-acl` state; on Apache with an ACL store the engine refuses an existing file;
for the one-rule shapes and the container no server rule names `/lazysite/` and
the engine's refusal is what holds. Limits of the check: no cookies or
credentials (the `/dav/` and manager API routes answered 401), the container
run with the engine under the docroot and not its real layout, and a scratch
site with one domain; the Hestia templates are not run (they need a Hestia web
domain, and none was made). C-31 requests a gated page by every URL that
reaches its cache file.

Decision file `lazysite/cache/hot/decisions` (6.2): header
`lazysite-hot 2 <generation> <gate_generation> <flags identity>`, then the
path prefixes that are governed, address-limited or otherwise never
anonymous-cacheable, every set gate flag with its prefixes, and **every
`request.gate` hook's `when.path_prefix`** whether or not it names a flag.

Rules the hot path applies, in this order, from data only:

- HP-1: the address deny-set (5.16): a listed address is refused 403 before
  anything else, cache hits included.
- HP-2: no decision file, an unparsable one, or one whose `flags identity` is
  not the current identity of `lazysite/gates/flags.json` (one `stat`): fall
  through (no hit). Stale data never serves a hit.
- HP-3: a path under a set gate flag's prefixes or under any `request.gate`
  prefix: fall through (F-CRIT-4 (b)).
- HP-4: a cache entry whose sidecar `gate_generation` differs from the
  decision file's: fall through, and the kernel's render rewrites the entry
  under the current generation (F-CRIT-4 (a)).

Draft 3's HP-5 (filling visitor-token placeholders per serve) is gone: tokens
are baked into the cached page (5.16).

Hit-path ceiling (V3-M10). The pooled hit's CPU p95 on the reference page, with
every mechanism enabled (a deny-set of 100,000 entries, ten `request.gate`
prefixes, the page holding a visitor token), is at most 1.2 times today's
pooled hit (proposed; MODULE-SPEC P-1, C-29). The CGI hit's target is set by
phase 0 (D2). Its added work per hit: the decision file (memoised on identity
in the pool), one `stat` of `flags.json`, one `stat` for the deny-set.

Measured in phase 0 (`phase0/MEASUREMENTS.md` items 12 and 13; mechanism rows
on one run, the added work only, a floor: the decision file's parse, the
visitor-token page and the 403 path of a deny-set hit are not in it, and the
hit with every mechanism enabled needs phase 1 code). The added work is 2.0
us for the `flags.json` `stat`, 2.0 us for the decision-file `stat` and 1.1 us
for the ten-prefix check (means), and 7.4 us p95 in all with the deny-set
`stat`, which is 0.04 percent of today's hit. The deny-set `stat` is 2.58 us
(present) and 1.53 us (absent) at 100,000 files, with no growth from 1,000;
dentries were cached, and a cold dentry cache was not measured. The baseline
the ratio is taken against is the finding. Today's pooled hit on the bench VM
(4 vCPU, `phase0/MEASUREMENTS.md` item 13) was 13.15 ms mean CPU and 19.54 ms
p95 against the 0.4 ms of the spec, which is about 1.6 ms on that host at its
3.9 times CPU ratio to the study host (`tools/bench.pl` 241.2 against 62.2 ms).
Part of the gap is a defect since fixed (SM1622: its probe took the hit from
12.32 to 2.60 ms), not all of it. The ratio therefore stays at 1.2 times and
is taken against the engine after SM1622 (owner, 23 December 2026;
`../PHASE-0-REPORT.md` section 3.4, N4); the pooled hit is to be re-measured on
that engine (it was not, in phase 0), and **an absolute ceiling is added in
phase 2 from the first hot-path measurement**. On the pre-fix baseline 1.2
times the hit is 23.451 ms, met by construction; near the probe's 2.6 ms it
would be near 3 ms, and the added work would still be within it.

Degraded renders (V3-M9). `render` marks a render degraded when any handler on
it faulted, timed out, was refused by an open breaker or a `busy` worker, hit
an egress failure, or exceeded the crossing cap (5.8.4). A degraded page is
served with `Cache-Control: no-store` and never written to the cache.

Gate generation. Core increments `gate_generation` whenever an input of a
gate decision that the hot path cannot see changes: a module with a
`page.gate` or `request.gate` hook is enabled, disabled or upgraded; the set
of front-matter keys named by enabled `page.gate` hooks changes; a gate
flag's or a `request.gate` hook's prefixes change. Every page cached before
the change stops being served at once; there is no purge walk. Pages whose
front matter carries a key named by an enabled `page.gate` hook are never
written to the shared cache by `render` (C-31). An editor adding such a key
saves through the content service, which invalidates that page's entry (5.10);
a source changed outside it is caught by mtime freshness.

Writer protocol (F-CRIT-4 (c)). A writer of any decision input (the ACL store,
address profiles, `lazysite.conf`, the registry, `flags.json`, the page-gate
key set) takes core's decision lock, **removes** the decision file, changes
the input, writes the new decision file to a temporary name and renames it into
place with a new generation, then releases the lock. The writer is a non-page
process (a door, an action, the CLI, the installer, the daemon); `gates->set`
is therefore refused in a read-only context (MODULE-SPEC 8.5). If a writer
fails after the removal, the kernel in the next process that finds the file
missing (core code in any process, never module code) rebuilds it under a
non-blocking take of the decision lock, at most once per 10 s per site, and
logs one WARN (V3-m6); until then no hit is served (HP-2).

Under CGI the hot path is what makes a cache hit cheap: today a hit compiles the
processor and its 21 parts (01 §6.3; study figures 81 modules, 210 ms CPU on
`page/cgi`, 03 §1; phase 0 measured 86 modules in `%INC` and 404.5 ms CPU mean
(p95 511.4) with today's twenty extensions, 338.8 ms with none, 244 ms of it
compile, on the bench VM, `phase0/MEASUREMENTS.md` items 1 and 2, run D). The
twenty extensions add about 66 ms CPU to a CGI request; a pooled page request
shows no measurable change; a pooled cache hit costs 2.0 ms more CPU on
average and 6.0 ms more at p95 (11.14 to 13.15 and 13.52 to 19.54 ms; one run).
The target for `page/cgi` hits is set from that baseline and the
budget gate (owner decision D2, phase 8), replacing the "no `Lazysite::` modules
on the render path" rule.

### 5.16 Security primitives

Security headers as data (`SecurityHeaders.pm`), applied last to every
response; deny-list (core list plus `deny.pattern`s); body caps (front door
64 MiB default, per-route `max_body_kb`); session CSRF tokens (HMAC over user
and hour bucket, `Manager::Csrf`, one implementation for all doors and routes;
a token minted for a module's manager page also binds that module's namespace,
MODULE-SPEC 7.7 MP-3); rate-limit buckets; and the following.

**Visitor tokens** (owner decision D32 as amended by D39; MODULE-SPEC 7.1
RT-3, 8.5). For `access: "public"` routes that accept a non-safe method:

- Minting. A block calls `$ctx->visitor_token->field($form_id)`. Core refuses
  a `$form_id` that is not the calling module's id or `<ns>-<rest>` of one of
  its namespaces, and returns `<input type="hidden" name="lzs_vt"
  value="vt2.<form_id>.<bucket>.<mac>">`: `bucket` is the hour number
  (`floor(now / 3600)`), `mac` the first 16 bytes (hex) of HMAC-SHA256 under
  core's visitor key over `vt2|<host>|<form_id>|<bucket>`. The value is the
  same for every visitor in that hour, so it is baked into the cached page: the
  hit path does no work for it and serves the precompressed sidecar.
- Caching. `render` writes a page holding a token with a TTL ending at its
  bucket's end (the minimum with the page's `ttl:`). Core serves it with
  `Cache-Control: no-cache` and the sidecar's ETag (the body's digest); a 304
  is answered only while that ETag is current, and the body changes when the
  page is re-rendered in a new bucket.
- Checking, before the handler, for a route with `csrf: "visitor_token"`: the
  body field `lzs_vt` parses; its bucket is the current or the previous one;
  the MAC verifies (constant time) under the current or the previous visitor
  key; the host is the request's; the form id equals the route's
  `visitor_token.form` (default: the module id); if `Origin` is present it is
  the site's origin; if `Sec-Fetch-Site` is present it is `same-origin` or
  `none`. Any failure is 403 `forbidden`, audited once per address per
  minute, and the handler does not run. The handler receives
  `$args->{visitor_token} = { form_id, bucket }`.
- What it is: a freshness, host and form binding plus the origin checks. It is
  not a per-visitor secret and not a bot barrier (any client can fetch one from
  the page); rate limits and honeypots carry the bot control, and a public
  route must not act on ambient identity (RT-3).
- The visitor key lives in core's secrets store, rotates daily, and is never
  given to a module.

**Module keys** (owner decision D33; MODULE-SPEC 8.6 `$ctx->crypto`). Core
holds one key per declared `crypto_keys` entry per site in its secrets store
(`lazysite/auth/module-keys/<id>/<name>`, created at install from
`/dev/urandom`, rotated on `rotate_days` with the previous key kept for
verification). Modules ask core to sign or verify; key material never enters
a module's memory, in either tier. `$ctx->random_bytes` reads `/dev/urandom`
in core.

**Address deny-set** (N-M7, simplified in draft 4). One file per denied key
under `lazysite/gates/deny/`: the file name is the key in hex (an IPv4 address
as IPv4-mapped IPv6 `/32`, an IPv6 address truncated to its `/64`; 32 hex
digits), its content one line `<module> <reason code>`, its mtime the expiry.
Lookup: compute the one key of the visitor address and `stat` one path; a file
whose mtime is in the future denies. Cost: one `stat` per request in the pool
and under CGI, no read, no index, no decode. Writes: create or replace the
file under the deny lock and set its mtime; `lazysite/gates/deny.count` (live
entries per module) is updated under the same lock for the quotas. Expired
files are removed by the daemon's hourly sweep and by writers (at most 1,000
per write). The cap of 100,000 entries (proposed) is a directory that ext4
looks up by hashed name, not by scan (phase 0 measured the `stat` at that
size: 2.58 us present and 1.53 us absent at 100,000 files, no growth from
1,000, on the filesystem of the bench host with the dentries cached; a cold
dentry cache was not measured, `phase0/MEASUREMENTS.md` item 12). Listing (`gates->denied_list`, `lazysite check`) reads the directory and
is never on the request path.

Safeguards, checked by core in `deny_address` (each refusal dies
`invalid_argument` and is logged):

- only a single address is accepted (the key granularity is fixed), never a
  prefix;
- never loopback, unspecified, link-local, multicast, the addresses in
  `trusted_proxies`, the current request's proxy hop, private ranges while
  `trusted_proxies` is empty, the addresses of the core address profile
  `never_deny` (operator-set), or any address from which an operator signed
  in during the last 7 days (core records these, and lists them with
  `never_deny` under personal data in core's documentation, V3-m13);
- per module at most `deny_quota` live entries (policy file, proposed 20,000)
  and a total of 100,000 (proposed); over either, the call dies
  `invalid_argument` and `lazysite check` reports WARN;
- `ttl_s` at most 30 days (proposed); every add and remove is an audit row
  (`gates-deny`, `gates-allow`) with the module id and reason;
- `lazysite gates allow <address>` (CLI, site user) removes an entry without
  any module, so an operator locked out of the manager is never locked out of
  the host.

It fails open: an unreadable deny directory is logged once per process,
serving continues, and `lazysite check` reports FAIL (owner decision D24). A
request refused by the deny-set fires no module's `request.done` (V3-m7); core
counts it.

**Gate flags** (`lazysite/gates/flags.json`), written only by non-page
processes (5.15 writer protocol); an unreadable decision file sends the hot
path to the kernel, which reads `flags.json` and fails closed (503) if that is
unreadable. Gate responses are served with `Cache-Control: no-store` and
`Vary: Cookie` set by core whatever the module asked (N-m6).

**Rate buckets** `lazysite/rate/<id>/<bucket>`: fixed-slot files (MODULE-SPEC
8.5).

### 5.17 Runtime enforcement

Per MODULE-SPEC 11.3, with owner decision D31 (amending D25):

- Clocks. Wall time per call from `Time::HiRes::clock_gettime(CLOCK_MONOTONIC)`
  (0.13 us per read on the study host, Perl loop included; 0.98 us measured on
  the bench VM, 7.5 times that); CPU time from
  `clock_gettime(CLOCK_THREAD_CPUTIME_ID)` (2.1 us per read on the study host,
  where it is a system call, not a vDSO read; 0.80 us measured on the bench VM,
  0.38 times that: `phase0/MEASUREMENTS.md` items 6 and "How fast this host is").
  Both clocks are read on every call of `warm`, `cold` and
  `background` classes and, for `hot` and `post`, **both on the same one call in
  16** (owner, 23 December 2026; `../PHASE-0-REPORT.md` section 3.4, N6; the
  wall clock was read on every call in draft 4). The measured overhead of a
  call, on the bench VM and with the wall clock read on every call: sampled 2.36
  us (the draft's figure was about 0.3 us, about 8 times less), 4.7 percent of
  the 50 us `hot` ceiling; measured 4.07 us (the draft's was about 4.5 us), 8.1
  percent. The sampled figure for the form ruled here, with the wall clock on the
  same one call in 16, was not measured; the figures are one run on one host
  (the mechanism rows are stand-in wrappers, not core's dispatcher; the real
  counters need phase 1 code, `phase0/MEASUREMENTS.md` items 6 and 14).
  `times` is not used (10 ms resolution, N-M1). Probe: `tmp/v3-clock.pl`.
- Windows. Per module and point, per 60 s window: calls, faults, summed CPU
  and the maximum, kept per process and merged at flush; budgets are judged on
  the window's mean with at least 50 samples, never on a single call
  (MODULE-SPEC RE-2). Percentiles are the CI gate's (MODULE-SPEC 11.4);
  draft 3's histograms are gone.
- Shared state. One core file per site, `lazysite/state/breaker.slots`, with a
  fixed slot per (module, point) assigned at registry build: window start,
  calls, faults, CPU sum and maximum, state, until, trips, open seconds this
  hour. The file header and every slot carry the registry generation; a delta
  from a process holding another generation is dropped (V3-m12). A process adds its
  deltas under `flock` with one positioned read and write: at once on a
  fault, at the end of the request under CGI when it made a module call, and
  every 1 s or 500 calls in the pool. Dispatch reads the slot's state with one
  `stat` of the file and a positioned read when its mtime changed. CGI
  processes therefore trip and see breakers like pool workers do (N-M2).
  Cost under CGI (measured on stand-in code; the real file and contention need
  phase 1 code, `phase0/MEASUREMENTS.md` item 8): the first read 119.6 us and
  the end-of-request flush 69.9 us mean (p95 246.3 and 163.8 us). That is small
  against a CGI request of about 400 ms CPU (0.05 percent for both at the
  mean); no ceiling is stated here to compare it with, and the flush is within
  the 300 us `post` ceiling (MODULE-SPEC 6.2).
- Deadlines. In-process, one interval timer per process owned by core's
  deadline stack: every deadline (a module call, `WarmFork`'s request timeout,
  today `WarmFork.pm:283`, a route's `timeout_s`) is pushed with its expiry,
  the timer is armed for the earliest, and clearing an inner deadline re-arms
  the outer one (V3-m8); expiry is deferred across core critical sections
  (MODULE-SPEC RE-6). Isolated modules: the call child is killed (5.8.4).
  `RLIMIT_CPU` on pool, warm-fork, relay and call-child processes.
- Counters and breakers apply to core's own handlers under the id `core`.

The file is site-user writable, like every core file of the site; in-process
code is trusted (MODULE-SPEC 10.1), isolated workers cannot reach it, and
every manual reset is audited.

## 6. Public core API and on-disk contracts

### 6.1 What a module may use

- `$ctx` and its services (MODULE-SPEC section 8).
- `Lazysite::Module::API`: `VERSION`, `esc_html`, `esc_attr`, `json_true`,
  `json_false`, `json_encode`, `json_decode` (core's JSON implementation;
  canonical UTF-8 octets out, octets in), `register_state`. Nothing else under
  `Lazysite::` (F-08).
  Another module's service is reached only through `$ctx->service($id)`, a
  proxy over the methods that module lists in `provides_service`; no package
  is imported.
- `Lazysite::Module::Test` in tests.

### 6.2 On-disk contracts (versioned, documented)

| File | Writer | Readers | Format | Status |
|---|---|---|---|---|
| `modules/<id>/module.json` | module author | registry builder, tooling, Extensions page | JSON, schema `module-manifest.schema.json` | NEW (replaces `--describe`) |
| `lazysite/modules.registry.json` | registry builder | every process | JSON: `format`, `generation`, `conf_identity`, `manifests` identities, `order`, `points` (handler arrays), `routes`, `actions`, `capabilities` (granted), `user_capabilities`, `config_schema`, `storage`, `log_fields` | CHANGES (successor of `extensions.index.json`, format 1, `Hooks.pm:1081`) |
| `lazysite/extensions.index.json` | registry builder, during migration only | legacy processor and surfaces | today's format | EXISTS until deleted (`MIGRATION.md`) |
| `lazysite/modules.state.json` | lifecycle verbs, migrations | registry builder, installer, `lazysite check` | JSON: per module `installed_version`, `state`, per area `schema_version`, migrations applied | NEW |
| `lazysite/modules.registry-doors.json` | registry builder | doors, manager, CLI | JSON: `generation`, `actions` (with parameter schemas), `mcp_tools`, `config_schema`, `user_capabilities`, `refusal_kinds` | NEW |
| `/usr/share/lazysite/policy/modules.json` | release (root-owned) | registry builder, every registry load, sync step | JSON: per module id `ruling`, `bind` (version range or digest), `elevated` (capabilities), `svc` (isolated modules: elevated method and call-kind pairs, 5.8.4), `system`, `auto_install` (set), `legacy_key`, `fail_open` (points), `security_slot` (points), `breaker`, `done_all` | NEW (draft 1 `elevated.json`) |
| `/usr/share/lazysite/policy/exec-profiles.json` | release (root-owned) | `$ctx->exec`, registry builder | JSON, MODULE-SPEC 9.5 | NEW |
| `/usr/share/lazysite/core/frozen-names.json` | release tooling, generated | registry builder, C-02 | JSON: per kind a list of `{ name, owner }` (`core` or a module id) | NEW |
| `dist/config/module-baselines/<id>.json` (source tree) | core CI gate job only | gate job | JSON: bench counters, handler CPU p50 and p95, compile, RSS | NEW |
| `lazysite/gates/flags.json` | core via `$ctx->gates` (non-page processes) | kernel, decision-file writer | JSON (5.16) | NEW |
| `lazysite/gates/deny/<key>`, `lazysite/gates/deny.count` | core via `$ctx->gates->deny_address`, `lazysite gates allow` | hot path (one `stat`), kernel | one file per denied key, mtime the expiry; per-module counts (5.16) | NEW |
| `lazysite/auth/module-keys/<id>/<name>` | core (install, rotation) | core only | key and previous key (5.16) | NEW |
| `/etc/systemd/system/lazysite-mod-<site>--<id>.{socket,service}` | root sync step | systemd; `lazysite check` | systemd units (5.8.2) | NEW |
| `/usr/share/lazysite/release/modules.json` | release (root-owned) | loader, sync step | per module version: installed-tree `files_sha256`; per module `min_version` (5.8.5) | NEW |
| `lazysite/rate/<id>/<bucket>` | core via `$ctx->rate` | core | fixed-slot binary file, header with format and slot count | NEW |
| `lazysite/state/breaker.slots` | core | every process | fixed-slot binary with the registry generation: per (module, point) window counts, CPU sum and maximum, state, until, trips (5.17) | NEW |
| `lazysite/logs/modules-*.jsonl` | core | `lazysite check`, Extensions page | JSONL counters (MODULE-SPEC RE-1) | NEW |
| `lazysite/locks/<id>/` | core for `$ctx->storage(...)->lock` | core | lock files | NEW |
| `lazysite/cache/hot/decisions` | core on change of an input (5.15 writer protocol) | hot path, a future executor | line format with header `lazysite-hot 2 <generation> <gate_generation> <flags identity>`; no hit on a missing file or a flags identity mismatch | NEW |
| `lazysite/cache/pages/`, `lazysite/cache/ct/`, `lazysite/cache/enc` sidecar | render, core | hot path | as today (SM1498), the page cache moved out of the document root (5.15) | CHANGES |
| `lazysite/logs/access-*.jsonl` | core | stats, remap, availability measurement | JSONL with `tm` | EXISTS |
| `lazysite/logs/audit.log` | core | audit viewer | frozen record | EXISTS |
| `lazysite/<area>/` | modules via `$ctx->storage` | owner module; backups by `backup` class | per module | CHANGES |
| `lazysite/daemon/` | scheduler | scheduler, `lazysite check` | job ledger | EXISTS |

### 6.3 Tooling interfaces

`lazysite module new|validate|lint|conform|bench|digest|review|list|clear|reset-breaker`
and `lazysite gates allow <address>` (new CLI verbs, additive under ADR 0008
item 7); `lazysite check` runs core checks
(including isolation availability, breakers and the module counters)
and every enabled module's `ops.check`; the installer calls the registry
builder and the migration runner per site. Manifests are validated by
`Lazysite::Core::Schema`, an in-tree validator of the JSON Schema keywords the
manifest schema uses (the subset `tmp/schema-check.pl` implements), so no
schema library becomes a dependency (D26).

### 6.4 The registry builder as a library

`Lazysite::Core::Registry::build(site => $lzdir)` returns `( $registry, \@problems )`
without writing, for `lazysite module validate` and the Extensions page's
preview of an enable.

### 6.5 Contract for a later compiled executor (deferred)

Specified only so one could be added without core changes (owner decision D7):

- It listens where the pool listens today and forwards anything it does not
  serve, unchanged, to the Perl pool's socket.
- It serves only: an anonymous GET or HEAD with no session cookie, for a path
  the decision file marks anonymous-cacheable, from a fresh page cache entry or
  sidecar, plus versioned content statics. Everything else falls through.
- It reads only: the decision file, the page cache, the sidecar, the static
  hash file. It writes only the access-log line, in the same format.
- It refuses (falls through) when the decision file is missing, its
  generation is older than the registry's, or its flags identity is not the
  current one. It applies, as the Perl hot path does, HP-1 to HP-4 of 5.15 (the
  address deny-set, gate-flag and `request.gate` prefixes, the gate generation
  of each cache entry). Visitor tokens are baked into cached pages (5.16), and
  core API 1.0 has no module code on the hot path, so the executor needs
  nothing else.
- Its conformance corpus is the hot path's: the same request fixtures must give
  byte-identical responses from `Lazysite::Core::Hot` and the executor.

## 7. Security model of the core

- The trust boundary at the request edge is unchanged in substance (SM1181,
  ruling 217, lints 269 and 272 are the reviewed baseline, 03 §3) and moves into
  one place. The SECURITY.md significant-change register needs an entry for the
  move (05 §4).
- In-process modules are trusted, reviewed code: the lint, opaque context,
  capability checks and runtime tripwire catch mistakes and make misuse
  visible and testable; they do not stop a hostile author (MODULE-SPEC 10.1).
- Isolated modules (sockets, programs, `io_deps`) are bounded by the operating
  system in what they reach directly: a uid per module and site, in no site
  group, no new privileges, read-only system and code paths only (no site
  tree), a private PID namespace, a system-call filter, the network their
  egress mode allows, resource limits and a per-call child whose processes are
  killed when the call ends (5.8). What they reach through core is bounded by
  their grants: core re-checks every `svc` against the context it holds and,
  for elevated methods, the module's `svc` allowlist, and re-validates every
  result; an isolated elevated module can do what those grants allow, nothing
  more. Their units are written by a root step that reads site files only
  after dropping to the site user (5.8.2).
- Where a host has no systemd with a root installer, isolated modules are
  refused; there are no waivers (5.8.3).
- Write work never runs in the page worker: contexts there are read-only
  (MODULE-SPEC 10.4).
- Core owns `Set-Cookie`, `Location` and the security headers, stamps the module
  id on every audit and log row, verifies signed bodies, and runs gate modules
  in reserved security slots (MODULE-SPEC D-5).

## 8. Performance model of the core

- Hot path: anonymous cache hits without module calls (5.15).
- Pool: preload core plus modules with `preload: "pool"` in the parent
  (SM1169's mechanism, `@POOL_PRELOAD` generated from manifests instead of
  hand-kept, `front-door.pm:81-98`); the file-scope lint that covers the
  preload list (t/lint/269) covers every preloaded module by construction.
- Relayed surfaces: move to `warm_fork` where the module's work allows it (03
  §4 Perl alternative 3: Odoo 116 ms to 17 ms).
- Dispatch: arrays resolved at build time; an empty point is one array check.
- Run time: every module call is timed (monotonic and thread CPU clocks, both
  on every warm, cold and background call and, for hot and post, both on the
  same one call in 16, 5.17); budgets are
  judged per window; faulting non-security modules are degraded by a breaker
  with a core-chosen half-open probe and a 5-minute cap (5.17); isolated
  modules never sit on the hot path, and their crossing has its own ceiling
  (5.8.4). A cache hit has a stated ceiling (5.15).

## 9. Current code that leaves core, stays, or is deleted

### 9.1 Stays in core (rewritten into the kernel or kept)

`Auth/Session`, `Auth/Identity`, `Auth/Verify`, `Auth/Credential`,
`Auth/Settings` (store access), `Auth/Acl`, `Auth/DomainAccess`,
`Auth/Address{Refs,Scope,Audit}` (the decision side), `Auth/LoginRate`,
`Auth/GroupRefs` (less its Odoo group map, which moves to `odoo`'s
`identity.provider` `groups`), `Capabilities` (generated parts), `Paths`,
`Stores`, `Secrets`, `Crypto`, `Json`, `Timing`, `Audit`, `AccessLog`,
`SecurityHeaders`, `Egress`, `Fetch`, `Endpoint` (absorbed into route
handling), `Lifecycle`, `StaticVersion`, `I18n` (chrome strings mechanism),
`FrontDoor` (generated routing), `WarmFork`, `WarmFork/Wire`,
`Daemon/Supervisor`, `Daemon/Service/Scheduler`, `Daemon/Jobs` (less its
hard-coded jobs), `Manager/Csrf`, `Manager/Describe` (generated
`describe-capabilities`), `Extensions*` (rewritten as the loader), the
processor's request loop, `ct-cache.pm`, the cache half of `output.pm`,
`request.pm` (address and request parsing), `access-log.pm`, the trust-gate
half of `gates.pm`, `tools/lazysite-pool.pl`, `tools/lazysited.pl`,
`install.pl` (with module install and migration steps), `tools/lazysite-check.pl`
(core checks only), `tools/lazysite-cli.pl` (dispatch of verbs).

### 9.2 Leaves core for modules

| Current code (lines) | Target module |
|---|---|
| `lazysite-processor/pipeline.pm` 1308, `render.pm` 716, `layout.pm` 1379, `front-matter.pm` 545, render half of `output.pm`, `sources.pm` 1442 (core prefixes) | `render` |
| `include.pm` 584 | `include` |
| `oembed.pm` 141 | `oembed` |
| `components.pm` 189, `starter/lazysite/templates/components/` | `components` |
| `forms.pm` 1131, `extensions/form-handler.pl` 2259, `FormVerify.pm` 230 | `forms` |
| `registries.pm` 1690 | `registries` |
| payment half of `gates.pm`, `extensions/payment-demo.pl` 301 | `x402` |
| `app.pm` (app-offline parts) | `app-offline` |
| `Handlers.pm` 3254 | `handlers` |
| `Notify.pm` 1609, `Outbox.pm` 1666, `Unsubscribe.pm`, `Manager/Notices.pm` | `notify` |
| XMPP code in `Notify.pm`, `extensions/notify-xmpp.pl` 178 | `notify-xmpp` |
| `WebPush.pm` 134 | `notify-webpush` |
| `Mail.pm` 134, `FormMail.pm` 158, `EmailCheck.pm` 622 | `mail` |
| `extensions/form-smtp.pl` 914 | `mail-smtp` |
| `Data/*` (13-15 files), `Manager/Data.pm` 1832, `lazysite-data.pl` 508 | `data` |
| `Git.pm` 758, `extensions/content-history.pl` 240, `ProtectedHistory.pm` 265 (boundary not verified) | `history` |
| `extensions/git-sync.pl` 808 | `git-sync` |
| `Aliases.pm` 378 | `aliases` |
| `Remap.pm` 195, `Manager/Remap.pm` 122, `processor/remap.pm` 151 (copy deleted) | `remap` |
| `Lang.pm` 224, language parts of `Manager/Config.pm` | `languages` |
| `Maintenance.pm` 259 | `maintenance` |
| `BadUrl.pm` 609, `Manager/BadUrl.pm` 132 | `bad-url-blocker` |
| `Validate.pm` 1139, `tools/lazysite-validate.pl` | `validate` |
| `Manager/Files.pm` 4222, `Upload.pm` 696, `PageCopy.pm` 431 | `files` |
| `Manager/Themes.pm` 2804, `Manager/Layouts.pm` 1214 | `themes` |
| `Manager/Nav.pm` 488 | `nav` |
| `Manager/Briefs.pm` 378 | `briefs` |
| `Manager/Backups.pm` 1344, `SiteBackup.pm` 530, `SitePackage.pm` 1069 | `backups` |
| `Manager/Domains.pm` 2134, `DomainRewrites.pm` 220 | `domains` |
| `Manager/AddressProfiles.pm`, `Auth/AddressProfiles.pm` (management side) | `address-profiles` |
| `Manager/Users.pm` 653, `Groups`, `Account.pm` 613, `AccountImport.pm` 510, `tools/lazysite-users.pl` 7207 (CLI and UI parts) | `accounts` |
| `Manager/Sessions.pm` 482 | `accounts` |
| `Manager/Connectors.pm` 1121 | `connectors` |
| `Manager/AuditTrail.pm` 629 | `audit-trail` |
| `extensions/audit.pl` 733 (link audit) | `link-audit` |
| `Manager/Extensions.pm` 2548 (UI and actions) | `modules-admin` |
| `Manager/Config.pm` 641 (page side), `Manager/Services.pm`, `Manager/StartPage.pm`, `starter/manager/` shell | `manager` |
| `Manager/PagePdf.pm`, `extensions/pandoc.pl` 730 | `pandoc` |
| `lazysite-mcp.pl` 5475 | `door-mcp` |
| `lazysite-dav.pl` 2880 | `door-dav` |
| `lazysite-auth.pl` 1876 (pages and flows; verification stays core) | `auth-web` |
| `Auth/OAuth.pm`, `lazysite-oauth.pl` 292 | `oauth` |
| `Auth/Passkey.pm` | `auth-passkey` |
| TOTP parts of `Auth/*` and `lazysite-users.pl` | `auth-totp` |
| `extensions/stats.pl` 3878 | `stats` |
| `extensions/log.pl` 80 | `logging` |
| odoo, payments, oidc, app-offline payloads and root scripts | `odoo`, `payments`, `oidc`, `app-offline` |

### 9.3 Deleted

| Code | When | Reason |
|---|---|---|
| Processor copies: `acl.pm` 1161, `auth.pm` 661, the copied subs in `request.pm` (`_trusted_proxy_default`, `_address_in_set`, `_packed_address`, `_text_address`), `_security_headers`/`_csp_mode` in `output.pm`, `_lazysite_dir_for`, `_front_route`, `processor/remap.pm` | when the render path moves (`MIGRATION.md` phase 8) | One implementation (PR-1) |
| Lints that held copies equal: `t/lint/37`, `42`, `129`, `215` (file scope of parts), `263`, `267` | with their copies | The class they guarded cannot occur |
| The `if/elsif` dispatch chain, `%KNOWN_ACTION`, `%SCOPED_ACTION`, `%mutating`, `ControlApi::Actions` as hand-kept data, `Extensions::Declared` | when the control API door moves (phase 5) | One registry |
| MCP `%TOOLS` table and `tools/call` gate block | when `door-mcp` moves (phase 5) | One gate |
| `--describe` execution, `extensions/*.pl` descriptors | when every module has a manifest and the last legacy reader is gone (phase 9) | Static manifests |
| `Manager::Lazy`, `@POOL_PRELOAD` hand list, `Manager::Common` globals | phases 5 to 8, as the surfaces that use them move | Context object; generated preload list |
| Bad-URL blocker special cases: the `bad-url-blocker` branch in `starter/manager/extension-config.md:299-313` and the `lazysite.conf` config-file case in `Manager/Extensions.pm:1114` | phase 3 | The blocker is an ordinary module |
| Duplicates measured in 01 §4.1 (`_request_ip` 6 copies, `log_event` 5, `_json_str` 5, `_query` 3, `_lz` 7, ...) | as each surface moves | Core services |
