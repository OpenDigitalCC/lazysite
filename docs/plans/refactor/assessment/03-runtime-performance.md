# 03 - Runtime and performance viability

Scope: how lazysite serves requests, where the time goes, and whether (b) a Perl
framework or (c) a compiled executor is warranted. Read-only study of
`/srv/projects/lazysite` at VERSION 0.17.13 (NEXT_VERSION 0.17.14). Nothing was
run or benched; every figure is quoted from the tree with its source.

## Summary

1. The brief's premise that signed-in and non-page surfaces "still run a process
   per request because SM297 is unstarted" is out of date. SM1181 (SM1082 C2,
   identity in-process) is `status: shipped`
   (`docs/feature-requests/SM1181-identity-in-process.md:7,11`). A signed-in page
   under the one-rule pool is now rendered in the worker, and the manager API is
   relayed to one program, not two (`lazysite-processor/front-door.pm:840-899`).
   The Odoo endpoint is warm-forked (SM1226, 116 ms to 17 ms). The 97 ms
   signed-in figure in SM1082's table pre-dates this.
2. Still a process per request, under the pool: the manager API, MCP, DAV, data
   endpoint, forms, `/account`, and the wrapper's own `?action=` requests, by
   fork and exec (`_front_relay`). Plain CGI sites (the default, and the dev
   server) pay a process for everything.
3. A cold request is dominated by compiling Perl: `load` is about three quarters
   of a cached page on CGI (SM1144 table); the shipped counters baseline shows
   page/cgi 210 ms CPU and 81 modules against page/pool 5.5 ms and 0 modules.
4. The pooled anonymous hit is already 0.4-0.5 ms (mean, one worker). Network and
   TLS dwarf it. The measured problems are elsewhere: cold starts and respawns,
   relays under host load, renders that wait on Odoo (SM1559: p90 11.7 s).
5. (b) Mojolicious/Plack/Dancer2: no performance gain over the existing pool on
   the hot path, a rewrite of roughly 1.5 MB of Perl glue, and a model (a daemon
   behind a reverse proxy) that conflicts with the "nothing added to nginx" and
   Hestia constraints unless run through a FastCGI adapter, which discards most
   of Mojolicious's value. Not recommended as a performance measure.
6. (c) A compiled executor could cut the hit from about 400 us to tens of us and
   idle memory from about 43 MB to a few MB per site, but it must re-implement
   security decisions (ACL, anonymous-cacheability, bad-URL guard, headers) in a
   second language. The engine already needed a lint (t/lint/42) to stop two Perl
   copies of the routing table drifting. Not justified by any figure in the tree.
7. Recommendation: stay on Perl and the current pool; modularise the core so that
   the hot path is a small, dependency-free, separately testable unit (this is
   also what a compiled executor would need as its contract); run phase 0 below
   before any language decision. Revisit (c) only if phase 0 shows hot-path CPU
   or per-site memory is the binding cost on the real fleet.

## 1. How requests are served today

### Modes and entry points

| Mode | Entry | Persistence | Evidence |
|---|---|---|---|
| CGI (default, dev path, split vhost carve-outs) | `lazysite-processor.pl` (130,747 bytes) plus 21 part files `lazysite-processor/*.pm` (738,702 bytes), `lazysite-auth.pl` (85,970), `lazysite-manager-api.pl` (210,279) | none; perl starts and compiles per request | `docs/architecture/performance.md:3-35` |
| FastCGI pool | `tools/lazysite-pool.pl` (503 lines) binds the socket, drops privileges, execs the site's own processor with the socket on fd 0 | `FCGI` accept loop; `FCGI::ProcManager` prefork, default 2 workers, recycle after 500 requests; blocking, one request per worker at a time | `tools/lazysite-pool.pl:2-25,62-63`; `lazysite-processor.pl:700-750` |
| Pool plus front door (`FRONT_DOOR=1`) | the same worker routes every request | page, miss, content static, denial in-process; signed-in page in-process since SM1181 S3; other surfaces relayed by fork and exec with `RELAY_TIMEOUT` 120 s | `front-door.pm:136-143,840-899` |
| Warm-fork | `lib/Lazysite/WarmFork.pm` (417 lines), a parent that holds code only and forks a fresh child per request (1-3 ms by the filing's estimate; 3.7-4.0 ms measured as "start" in SM1226) | parent persistent, child not | `WarmFork.pm:1-45`; SM1226 table |
| Daemon (SM666) | `tools/lazysited.pl` (168 lines) under systemd, supervises services; `extensions/daemon.pl` is only the ADR 0009 declaration that makes it born disabled; services are the scheduler (`Daemon/Service/Scheduler.pm`) and the Odoo warm-fork parent; the daemon is never in a page request | | `lazysited.pl:1-17`; `extensions/daemon.pl:1-27`; `performance.md:23-28` |
| `lazysite-front.pl` (6,372 bytes) | the CGI front door: one rule in the web server, `Lazysite::FrontDoor::route()` decides, dispatch ends in `exec()`, so it is CGI only | none | `lazysite-front.pl:25-30` |
| `tools/lazysite-server.pl` (1,586 lines) | the dev server, "not for production use"; forks per connection since SM1151 | none | `lazysite-server.pl:2`; commit fba1b5db5 |

The pool is one per site; DOCROOT is fixed at spawn and privilege separation is
per site (SM760). Hestia's `lazysite-fcgi` template runs the front door and sends
every dynamic request to the pool, so no CGI runs under Apache (`performance.md`,
SM1534). Hot-path limits for the pool: `RELAY_MAX` (default workers less one),
`RELAY_NICE` 10, `CPU_QUOTA` 100%, `MEMORY_MAX` 768M (`lazysite-pool.pl:62-85`).

### What each surface runs in

| Surface | CGI site | One-rule pool (current) |
|---|---|---|
| Anonymous page, content static, denial | process | in worker |
| Signed-in page | auth wrapper then processor, 2 programs | in worker, identity from `Lazysite::Auth::Session::request_session` (SM1181 S3) |
| Manager API | wrapper then API | one relayed program, identity decided in the worker (S4) |
| Odoo endpoint | wrapper then endpoint | warm-fork child (SM1226), or CGI fallback |
| MCP, DAV, data, forms, control API, `/account`, `?action=` | process | relayed child (fork and exec) |

The split vhost templates (Apache `vhost-fcgi`, nginx split) keep the wrapper on a
CGI path for signed-in requests (`front-door.pm:843-845`, "R8"). Which fleet sites
run the pool is unknown (SM1082 R5; `lazysite check` reports `pool: yes, N
workers`); the filing noted sites.lazysite.io pages answering in 1.1-1.9 s "reads
as plain CGI" (`SM1082:61-65`).

### What is cached, and where

- Rendered page: `foo.html` beside `foo.md`, atomic tempfile and rename; freshness
  by mtime, optional `ttl:` (`performance.md:117-130`). Not written for auth,
  payment, login pages or `LAZYSITE_NOCACHE`.
- Content type: `lazysite/cache/ct/<path with / as :>.ct`
  (`lazysite-processor/ct-cache.pm:27-32`), only for non-HTML pages.
- HTTP sidecar (SM1498): `lazysite/cache/enc`, one line (inode, mtime, size,
  sha256 digest, gzip length) then the gzip bytes. A conditional request answers
  304 and a gzip client is served the compressed copy without reading the page
  (`performance.md:150-162`). Precompressed cache and ETag already exist.
- Static hash: `lazysite/cache/static-hash.json` plus an in-process copy
  (`performance.md:170-175`).
- Template Toolkit `COMPILE_DIR`: compiled templates on disk (`performance.md:209`).
- Registries (sitemap, feeds, llms.txt): static files regenerated under a lock;
  since SM1152 a stale registry is served and rebuilt by a detached child
  (`SM1152:28-47`). Registry rebuild measured 1.5-3 s on a 1,800-rule fixture
  (SM1069, quoted in SM1152:16).
- Parsed `lazysite.conf` held per worker keyed on mtime (SM1512 R3, built n956).
- Extension hook index `lazysite/extensions.index.json`, decoded per process and
  keyed on file identity (`Hooks.pm:1053-1058`).
- Relay slots: `lazysite/cache/relay-slots/` (flock files) bound concurrent
  relays across workers.
- Access rules: an ACL store (rules decoded once per process; the owner ruled on
  2026-10-13 against an on-disk decoded copy for CGI, `SM1082:114-116`).

Everything shared between processes is on disk; nothing shared in memory. Under the
pool, workers inherit the preloaded modules copy-on-write (SM1169
`@POOL_PRELOAD`, `front-door.pm:81-124`).

### Recorded figures (quoted, none re-run)

- Perl 5.40.1, i7-1260P, CGI: cache hit 44 ms, miss 78 ms; module loading about
  50 ms of the ~58 ms to first output; 55 modules loaded on a hit, 86 with a
  remote fetch (`performance.md:37-110`).
- Reference host, mean of 50: CGI 62.2 ms, FastCGI 0.4 ms (`performance.md:326-328`).
- Front door, mean of 60: anonymous page 71.9 ms CGI door vs 0.53 ms pooled
  (137x); signed-in page 107.3 ms vs 96.9 ms pooled (relayed, before SM1181);
  relay overhead alone 2.5 ms (`performance.md:376-387`).
- SM1144, shared host at load about 30 on 8 CPUs, so shape only: cached page 406
  ms median of which `load` 306; signed-in page 817 ms, `load` 430; Odoo via
  wrapper 510 ms, `load` 308; Odoo direct 314 ms (`SM1144:156-164`). Through a
  one-worker pool the cached page was 6.4 ms vs 320 ms CGI (`SM1144:170-173`).
- Counters baseline (`dist/config/bench-counters-baseline.json`, 2026-11-30,
  host ai-dev): page/cgi 210 ms CPU, 1 exec, 81 modules; page-signed-in/cgi 370
  ms, 2 execs, 92 modules; manager-page/cgi 790 ms, 2 execs, 108 modules;
  control-api/cgi 530 ms; odoo/cgi 220 ms; page/pool 5.5 ms, 0 execs, 0 modules.
- `bench-baseline.json` (2026-09-30): `render_cache_hit_ms` 88.8, `render_miss_ms`
  111.2, `verify_password_ms` 97, `verify_token_ms` 0.7.
- SM1497 (dev host, CPU by rusage, median of 3): manager `whoami` 1,100 ms to 470
  ms CPU, `list` 950 to 300, control API 1,180 to 570, MCP 630 to 370; modules
  114 to 90, 115 to 69 (`performance.md:287-306`).
- SM1169, respawned worker's first request, cache miss: 119.8, 116.0, 108.1 ms
  before; 48.1, 38.1, 50.7 ms after preload. Warm miss 12.6 ms, warm hit 1.1 ms
  (load 16-18). Preload costs the parent 60-140 ms CPU plus 35-75 ms warm-up.
- SM1226 (load 0.7-2.1): Odoo read through the pool 116 ms before, 17 ms after;
  CGI path 112-128 ms.
- SM1552 plan (note: `docs/plans/2026-12-10-sm1552-...`): warm pooled worker
  identity phase 0.1-0.9 ms; cold wrapper identity on an Odoo session 73.8 ms
  before, 26.9 ms after using `Cpanel::JSON::XS` for the hook index (`JSON::PP`
  took 65.6 ms median to decode a 60,471-byte index vs 0.62 ms); `load` 230-260
  ms for two programs on that host.
- SM1512 (n876 survey, load 14-33): pooled anonymous page 9.5 ms median, p90 61
  ms; pool signed-in page 86 ms vs 454 ms CGI; manager 1,202 ms pool vs 1,561 ms
  CGI; 150-180 ms CPU compile became 260-290 ms wall at load about 22 on 8 cores.
- SM1477 (SM1361 scale test, HPS lab 4 vCPU 8 GiB): each idle site about 43 MB, 5
  processes; restart reinstall 5.2 s per site, 827 s for 160 sites.
- SM1559 (BOOM Lab, 20 warm visits): kept page median 102 ms, p90 11.7 s, slowest
  25.7 s; a visitor during a render starts a second render.

No `tools/bench*.pl` output beyond the two baseline JSON files is recorded in the
tree; `docs/reliability/` holds only `faults.tsv`.

## 2. Where the time goes

From the figures above, in order of size:

1. **Compiling Perl in a cold process.** 55-115 modules and 130-210 KB of script
   plus 739 KB of processor parts on a render; 726-1,357 failed `stat` calls
   searching `@INC` per request (counters baseline). On CGI this is 60-90% of
   wall time (`SM1144:166-168`; `performance.md:53-56`). The pool removes it for
   the hot path; the relay reintroduces it for every non-page surface.
2. **Decoding with the pure-Perl JSON::PP**: 65 ms for a 60 KB hook index per
   cold process (SM1552); the same decode is about 46 ms of every cold page's
   `config`. Fixed only where `Cpanel::JSON::XS` is installed.
3. **First request of a worker.** 108-120 ms before SM1169, 38-51 ms after;
   happens at every respawn (every 500 requests) and every pool start.
4. **Registry rebuild**: 1.5-3 s, moved out of the request by SM1152, except where
   the registry does not exist yet.
5. **Rendering**: whole pipeline about 24 ms on a cache miss (SM693 via SM1082:44),
   warm miss 12.6 ms (SM1169); Template Toolkit and Text::MultiMarkdown (about 15
   ms of module load, `performance.md:310-312`).
6. **Authentication**: warm under 1 ms; password verify is deliberately 97 ms
   (100,000 iterations), tokens 0.7 ms.
7. **Remote reads** (Odoo): 2-31 s renders at BOOM Lab; stale-while-revalidate not
   yet built (SM1559 candidate). This dwarfs all engine costs for the sites that
   have it.
8. **Contention.** Under load a compile-bound relay degrades 1.5-2x or more while
   a no-compile hit hardly does (SM1512). Relays share workers with the hot path
   (mitigated by `RELAY_MAX`, `RELAY_NICE`).

The measured breakdown puts Perl's execution speed on the hot path at close to
nothing and process start-up and compile as the cost. That points to persistent
processes, not to a different language.

## 3. Option (b): framework

Facts checked: `apt-cache policy` on this host (Debian 13): `libmojolicious-perl`
9.39+dfsg-1 (installed here, 2,062 KB installed, Depends only perl, IO::Socket::IP and three
packaged JS libs; Recommends EV, Cpanel::JSON::XS, CryptX, IO::Socket::SSL,
`libmojo-server-fastcgi-perl` 0.50-2); `libplack-perl` 1.0051-1 (582 KB, 17
Depends: HTTP::Message, URI, Try::Tiny, HTTP::Entity::Parser, Cookie::Baker, ...;
Recommends FCGI, FCGI::ProcManager, CGI::Emulate::PSGI); `libdancer2-perl`
1.1.2 (1,079 KB, about 33 Depends including Moo, Type::Tiny, Plack, Template
Toolkit, libwww-perl, YAML); `starman` 0.4018 present. `libfcgi-perl` and
`libfcgi-procmanager-perl`, the current dependencies (`debian/control:39-40,77-78`),
are installed.

Mojolicious documentation (docs.mojolicious.org, fetched 2026-12-11): hooks, in
order, are `before_command`, `before_server_start`, `after_build_tx`,
`around_dispatch`, `before_dispatch`, `after_static`, `before_routes`,
`around_action`, `before_render`, `after_render`, `after_dispatch`. Plugins are
loaded with `$app->plugin(Name => \%conf)`, register helpers and hooks, and
namespaces are extendable through `$app->plugins`. Deployment per the Cookbook:
CGI is supported and "its use in production environments is discouraged";
PSGI/Plack including `plackup -s FCGI`; hypnotoad (prefork, zero-downtime
restart, daemonises); a reverse proxy in front is the standard production shape
(`MOJO_REVERSE_PROXY`, `MOJO_TRUSTED_PROXIES`); blocking code stalls the event
loop and should be wrapped in `Mojo::IOLoop->subprocess`. The page did not state
a version; Debian's is 9.39.

| | Stay bespoke | Plack/PSGI | Mojolicious | Dancer2 |
|---|---|---|---|---|
| Added dependencies | none | 17 packages, 582 KB | 1 package, 2 MB, core-Perl only | about 33 packages incl. Moo stack, Plack |
| Module/hook model | own: ADR 0009 plugin contract, hook index, `Extensions::Hooks` | middleware chain only; no plugin model | strong: `plugin`, `helper`, 11 hooks, route conditions, `around_action` | plugins and hooks, Moo-based, fewer hooks |
| Persistent runtime | own FCGI pool | Starman/prefork or FCGI via `Plack::Handler::FCGI` | hypnotoad/prefork daemon, or FCGI via Plack or the separate Mojo::Server::FastCGI package | via Plack |
| Fit with "nothing added to nginx" | pool behind `fastcgi_pass` as today | works via FCGI adapter | native shape is `proxy_pass` to a port, a change to the vhost; via FCGI adapter it is no better than today | as Plack |
| Hestia / shared hosting | a pool per site under the site user already ships | same, plus adapter | long-lived daemon per site on a TCP or Unix port: new process supervision | as Plack |
| Async | none (blocking workers) | none in the PSGI spec for most servers | event loop (Mojo::IOLoop, promises, subprocess); blocking code such as DBI, Template Toolkit and flock still blocks it | none by default |
| Code surviving | all | most; the engine's CGI-environment contract would need a PSGI shim | pipeline, auth, ACL, manager logic yes; request/response layer, routing, FCGI loop, relay, dev server, access log no | as Plack |

Assessment, with reasons:

- **Speed.** None of these removes a measured cost. The hot path is already a
  persistent worker. A framework adds routing and middleware overhead per request
  and does not change compile cost (the engine still loads its 55-115 modules).
  Mojolicious would make a real difference only for concurrency (many slow
  connections per worker, WebSockets, long polling), which no document in the
  tree asks for. The engine's slow external call (Odoo) is the one place an event
  loop could help, but SM1559's fix is a cache policy, not concurrency.
- **Code that depends on the CGI shape.** The processor reads `%ENV` as the CGI
  environment, prints headers and body to STDOUT, and many surfaces end with
  `exit` (`front-door.pm:849-852` says the manager API "answers by `exit` in dozens
  of places"). Moving to a framework means converting each of about 20
  `lazysite-*.pl` surfaces and 21 processor parts to controller actions. Not
  verified: a line count of the converted surface; the file sizes above (processor
  parts 739 KB, manager API 210 KB, auth 86 KB, 120-odd `lib/Lazysite` modules)
  indicate the order.
- **The ADR 0001 constraint** ("the render path is free of the Lazysite:: tree",
  `ct-cache.pm:19`, `front-door.pm:42-45`) exists to keep CGI start-up small. A
  framework's own load is larger than the engine's, so the CGI mode, which
  the default install and shared hosting rely on, would get slower unless both
  runtimes are kept. Mojolicious itself says CGI is discouraged.
- **Security reviews.** Identity handling has just been reviewed and shipped
  (SM1181, ruling 217, lint 269, 272). A rewrite reopens the trust boundary
  (request headers vs verified cookie) in a new request object.
- **Where a framework fits.** For a clean-slate small core with modules, Mojolicious
  gives a ready plugin API and helpers; Plack gives a stable thin interface.
  If the engine is rewritten for other reasons, targeting a PSGI-like
  `(env) -> (status, headers, body)` contract for the core, and keeping a
  CGI/FCGI adapter, preserves the choice without adopting Mojolicious's
  runtime. This is an inference; not verified against the engine's structure.

## 4. Option (c): a compiled fast-path executor

### What it could serve, and what it cannot

Could serve, from the on-disk state alone:

1. A cached anonymous page by URL: `foo.html` or the SM1498 sidecar (digest, gzip
   bytes), 304 on `If-None-Match`, `Content-Type` from `cache/ct`. Needs the
   page's freshness (mtime vs `.md`, `ttl:`).
2. A content static with the hash-versioned `immutable` header
   (`Lazysite::StaticVersion::hash_matches`).
3. A fixed denial (`/lazysite/` paths, `.brief`; `front-door.pm:159-160`).
4. Front-door routing for the above (the `_front_route` table, 150-235).

Cannot serve (must fall through):

- Anything with a session cookie, any `auth:`, `auth_groups:`, `payment:`, ACL-
  governed or address-limited path (SM1498 `_anon_cacheable_request`), login and
  logout pages, form tokens, `LAZYSITE_NOCACHE`, drafts, per-request pages.
- Cache misses, stale `ttl:` pages, registries past their TTL.
- Every relay surface: manager, MCP, DAV, data, forms, API.
- The bad-URL guard (SM128: counts probes and blocks), the trusted-proxy identity
  decision (SM1129), the access log line with `tm` phases (SM140/SM1144), the
  security headers (SM352), remaps/aliases/domain rewrites, and per-site
  configuration (`lazysite.conf`). These all sit on the hot path today.

### Contract sketch

- Transport: the executor listens on the pool's FastCGI socket, where nginx and
  Apache already connect, so nothing changes in the web server (satisfies the
  ruling). For fallthrough it opens a second Unix socket to the Perl pool and
  forwards the FastCGI request unchanged; or it execs nothing and Perl never
  needs to know it exists.
- Shared state: the existing cache files plus a per-site read-only decision file
  (a compact rules summary: ACL rules, protected-path list, remap table,
  `trusted_proxies`, cookie names) written by Perl whenever the manager changes
  them and carrying a generation number; the executor refuses any request
  when the file is missing or the generation is stale and falls through.
- Safe default: any doubt falls through to Perl. The executor never decides a
  denial or a grant that Perl would have decided differently; it may only serve
  what Perl has already decided is public.
- Logging: it must write the same access log line (JSONL) or Perl's counters and
  `Server-Timing` lose the hot path.

### Is there headroom?

The recorded pooled figures are 0.4-0.5 ms mean (reference host), 1.1 ms warm hit
under load (SM1169), 5.7-5.9 ms wall at the client for a page including the
FastCGI client (SM1552's `MiniFcgi`, load 3-5), and 9.5 ms median under load 14-33
(SM1512). So:

- On a quiet host a compiled server might reach tens of microseconds per hit
  (estimate, no measurement in the tree: a static file server is typically in
  that range). Gain per hit: roughly 0.4 ms. A visitor's page load is network
  and TLS bound; the 0.4 ms is invisible to them.
- Throughput headroom: a pooled Perl worker at 0.4 ms is about 2,500 hits/s per
  worker (arithmetic from the mean, not a measurement). The sites in the tree
  are shops and small business sites; no document records a request rate that
  needs more. Whether any fleet site approaches this is a phase 0 question.
- Memory: 43 MB per idle site worker (SM1477) versus a few MB for a compiled
  server (estimate). At 160 sites that is about 7 GB against well under 1 GB.
  This is the largest quantified benefit and applies to the idle fleet, not to
  speed. A Perl-side alternative (below) reduces it too.
- Tail latency: the loaded-host p90 of 61 ms (SM1512) was a render on a busy host,
  not the hit. A compiled hit under the same load would still queue behind the
  same CPU contention, but would not respawn every 500 requests (the first-request
  cost of 38-51 ms after SM1169).
- What it does not help: renders (12.6 ms warm miss, 2-31 s Odoo), relays
  (compile-bound), cold sites, the registry rebuild. These are the measured
  problems.

### Cost

- A new toolchain in a Perl + bash project: standing ruling needs the owner's
  explicit approval (the owner proposes it here). Rust means cargo, a
  vendored crate set, a reproducible build, and an `Architecture: any` package
  per platform: `debian/control` today builds all-arch Perl packages;
  `lazysite-common` would need a binary built for amd64 and arm64 and the
  `build-deb.sh`, tarball and Hestia installers (which are arch-agnostic today)
  would each need a binary or fallback. C avoids crates but has memory-safety
  exposure on parsed untrusted input at the edge, the worst place for it.
- Security review: a second implementation of ACL, anonymity and bad-URL rules.
  The tree already holds a lint (`t/lint/42`) that drives the two Perl copies of
  the routing table and compares answers because they drifted three times (SM248,
  SM268 H17, SM283, `front-door.pm:147-150`). A third copy in another language
  needs the same lint plus a conformance corpus, and every change to a rule is
  made twice.
- AI-agent maintenance: two languages kept consistent by agents that currently
  run a Perl lint and test gate; the gate (`t/` suite, 0.17.x register entries)
  would need a Rust or C harness. Not verified: how many tests cover routing.
- Operational: another process per site to supervise (the pool launcher already
  does this for Perl), another thing to crash and a second place for the
  `www-data` / site-user privilege split (SM760) to be reviewed.

### Perl alternatives to get most of the same benefit

1. **Precompressed cache served by a preforked tiny Perl hot loop.** A
   worker that loads only a dependency-free file (ADR 0001 style: `Lazysite::Timing`
   only) and the sidecar reader, serves hit/304/gzip, and hands everything else to
   the full worker. Same contract as the executor, in the project's language and
   gate; RSS well below 43 MB (not measured; a bare Perl with FCGI is typically
   about 10 MB, an estimate). A first slice already exists: SM1498's sidecar read
   skips rendering, and the processor loads one lib file on the hit path.
2. **Fewer, longer-lived workers per host** (a shared hot lane for many sites)
   is blocked by site isolation (SM760, one pool per site); not recommended.
3. **Warm-fork for all relayed surfaces** (SM1082 C3 remainder): reduces a relay
   from 100-1,200 ms to a few ms of start plus the surface's own work (Odoo
   endpoint: 116 to 17 ms). This addresses the measured slow path directly.
4. **Stale-while-revalidate for kept pages** (SM1559) and **hook index in the
   parents** (SM1552 option 3), **XS JSON decoder** (shipped).

## 5. Recommendation

Stay on the current runtime (a). Do not move to Mojolicious or Dancer2 for
performance (b); it adds no measured gain, reopens identity, conflicts with
"nothing added to nginx" in its native deployment shape, and weakens the CGI mode
that shared hosting needs. If a rewrite into core plus modules goes ahead for
maintainability reasons, design the core as a request-in, response-out function
with CGI, FastCGI and (later) PSGI adapters, so the framework question stays open.

Treat (c) as a later option. The evidence in the tree does not show that the 0.4
ms hot path is the problem: the costs are compile in relayed and cold requests,
respawn start-up, the first render after content changes, remote data reads, and
idle memory per site. Of those, only idle memory is something a compiled executor
solves better than Perl, and a small Perl hot-path worker would capture part of it
without a new language. If phase 0 shows memory per site or hot-path CPU is
binding at fleet scale, then build the executor as a separately versioned
read-only fast path with fall-through, with a conformance corpus shared with the
Perl lint, and ask the owner for the language ruling at that point.

Cost of the recommendation: the relayed surfaces (MCP, DAV, data, forms, control
API) stay compile-bound until C3 completes for them; CGI sites keep their 60-100
ms per request.

For the refactor itself: make the hot path a small unit with no dependency on the
rest of the tree, keep every shared-state file format versioned and documented
(sidecar, hook index, decision files), and keep per-surface `pool` vs
`warm-fork` declared (SM1082 R3). Those choices keep (c) open at low cost.

Module-system performance and security (hooks, budgets, per-option security) are
in section 6, after the phase 0 list.

## Phase 0: measurements before deciding

Specified, not run. Use the repo's constrained harness (`tools/bench-surfaces.sh`,
one CPU, nice 19) on a quiet host or an HPS lab VM, N of at least 20 (the harness
notes N below that is a smoke test), medians and p90, plus counters where wall
time is noisy.

1. Fleet pool status: from `lazysite check` on every site, how many run CGI, the
   split pool, the one-rule pool (SM1082 R5). Everything below weights by this.
2. Request mix from real access logs (the `tm` field exists): share of anonymous
   hits, misses, signed-in pages, statics, relayed surfaces, and per-site request
   rate peaks. Settles whether 2,500 hits/s per worker is ever near.
3. Resident memory per worker and per parent: idle, after first relay, after
   500 requests, with and without SM1169 preload, 2 workers, on the real fleet
   (not the lab's 43 MB single figure). Include shared (COW) versus private pages
   (`smaps_rollup`).
4. Hot-path floor on a quiet host: nginx or Apache to a trivial FastCGI echo
   (Perl, no engine), then the pooled hit and the 304. The difference is the
   engine's own cost; the echo is the floor any executor shares. Without this
   the 0.4 ms figure cannot be split into transport and engine.
5. A compiled-executor spike limited to measurement (a throwaway static-file
   FastCGI responder, any language the owner permits for the experiment), serving
   one cached page and its 304 from the sidecar, against the pooled Perl path at
   the same concurrency (1, 8, 32 clients) and at load. Report requests per
   second, CPU per request, RSS, p50/p99. This replaces the estimates above.
6. Equivalent small-Perl hot-path spike (dependency-free, sidecar reader), same
   test. This is the comparison that matters.
7. Compile cost per surface under the pool's relay on a quiet host: `execs`,
   `modules`, `failed_stats`, cpu_ms for MCP, DAV, data, forms, `/account`,
   control API (the baseline lacks MCP, DAV, data, forms, `/account`).
8. Respawn cost: first-request latency after a worker recycle at the real
   `MAX_REQUESTS`, and how often respawn lands in the request path.
9. Contention: hot-path latency while one, then `RELAY_MAX`, relays run, on a
   constrained VM (SM1516 lab test) to prove the order of degradation.
10. JSON decoder availability: `Cpanel::JSON::XS` present on each fleet host
    class (Debian package, Hestia shared hosts); where absent the JSON::PP costs
    in section 2 apply.
11. Sizing of a rewrite (for option b and for any core/modules plan): count of
    surfaces that `exit` mid-flow, lines per surface, and how many tests assume
    the CGI environment contract.
13. Hook dispatch cost: median and p99 of `call_hook` warm in a pooled worker
    (the stats and enabled-list read per call, `Hooks.pm:1114-1163`) with 1, 5 and
    20 enabled extensions, and the first-call `require` cost per module.
14. Private-dirty and shared memory of a worker with 0, 5 and 20 extension
    modules preloaded, fresh and after 500 requests.
12. Remote-read pages: share of renders waiting on Odoo and their p90 (SM1559),
    to price the stale-while-revalidate fix against anything on this list.

## 6. Modules: per-request cost, budgets, and security (owner's addition)

### 6.1 What a module system costs per request

What the tree does today (the extension hook model, ADR 0009 and
`lib/Lazysite/Extensions/Hooks.pm`), which is the nearest existing module system:

- **Dispatch is file-system work, not a table lookup.** `call_hook`
  (`Hooks.pm:1114-1163`) per call: reads the index (cached per process, one stat
  to validate it, `:1053-1066`), reads the enabled list "fresh at every call:
  never cached" (`:1018-1022`), runs `Extensions::locate`, `Cwd::realpath`, a
  symlink test and `-f` on the module file, `_shadowed` (a search of `@INC`),
  then `require` and `can`. The re-checks are the security model (G-1: a disabled
  extension must not run from a stale index). Cost per call: several stats and
  one file read, in a warm worker, in the order of tens of microseconds each on
  a warm page cache (estimate; not measured in the tree). SM1552 measured a
  session verification that makes three hook calls at 3.3 ms warm, "the file
  reads (`session_revoked`, `_provider_record`, the group settings) and three
  hook calls", with the hook calls themselves 2% of a cold cost (4.5 of 276 ms
  profiled). So dispatch is small beside compile and JSON decoding; a design that
  puts a hook on every request multiplies it by the number of hook points times
  the number of modules registered at each.
- **Module load is the real cost, and it is paid per process.** A hook's module
  is `require`d on first call only (`:1141-1150`), so under CGI every request
  that reaches a hook compiles it, and under the pool each worker compiles it at
  its first call and again at every respawn. The measured analogue: loading the
  manager's thirty modules on every call made a `whoami` cost 1,100 ms CPU;
  deferring them with `Lazysite::Manager::Lazy` took it to 470 ms (SM1497,
  `performance.md:287-306`). So "modules loaded lazily, on the branch that needs
  them" is already the engine's proven lever on CGI.
- **Eager versus lazy, by runtime.** CGI: lazy wins, because each loaded module
  is paid by every request (module count 81 for a page, 108 for a manager page,
  baseline JSON). Pool: preload in the parent wins (SM1169: a respawned worker's
  first miss 108-120 ms to 38-51 ms; preload cost to the parent 60-140 ms CPU
  plus 35-75 ms warm-up), because copy-on-write shares compiled code and a
  respawn is cheap. Warm-fork: the parent preloads code only and each child is a
  fresh process (`WarmFork.pm:11-31`), and extensions name what the parent
  should compile (`hooks.endpoints preload`, `WarmFork.pm:67-71`).
- **Preload with many modules.** Each preloaded module is parent RSS shared by all
  workers until written (Perl reference counts dirty shared pages, so sharing
  decays; not measured here, phase 0 item 3 covers it) and a module that
  initialises file-scope state is a carry-over risk between visitors, the SM973
  class. The tree's answer is a lint that reads every file-scope variable of
  everything the pool preloads (t/lint/269) and of what the warm-fork parent
  loads (t/lint/272). That lint list is a hand-maintained `@POOL_PRELOAD`
  (`front-door.pm:81-98`). A module system with N third-party modules means N
  more files under that lint, or a rule that a module's preload is declared and
  its file-scope state is constants only. Preloading everything enabled on a
  site makes every site's worker larger by every module it enables; the 43 MB
  idle figure (SM1477) is the base, not a ceiling. Preload only what the hot path
  and the declared hook points need, and let rare modules load in a child.
- **Memory per worker** therefore scales with: base engine, preloaded modules,
  per-request growth until recycle (`MAX_REQUESTS` 500), and the `MEMORY_MAX`
  768M per pool cap (`lazysite-pool.pl:83-85`). Recycling bounds leaks, so a
  module that leaks costs worker lifetime, not stability.
- **Design consequences (inferences).** (1) Resolve a module's hooks once per
  process into a table keyed on the index's file identity, and re-validate the
  enabled list from one stat of one stamp file rather than rereading; keep the
  fail-closed check but make it O(1). (2) Make hook points few and coarse; a hook
  inside a per-item loop is a per-item cost. (3) Declare per module whether it
  runs `pool` (resident) or `warm-fork` (fresh state), as SM1082 R3 does per
  surface, and enforce the file-scope lint on the first. (4) Let a module declare
  the pages it affects so unaffected cached pages never call it; the hot path
  must be cache-served with zero module calls for anonymous cache hits.

### 6.2 Per-module performance budgets and a bench harness in the module test kit

The repo already has the pieces for a budget gate:

- `Lazysite::Timing` phases (`config`, `identity`, `load`, `render`, `call`,
  `write`) on every surface in `Server-Timing` and the access log's `tm`
  (SM1144), and `tools/bench-surfaces.sh` taking per-surface medians and p90.
- Counters that do not move with host load: `execs`, `failed_stats`, distinct
  `modules`, `cpu_ms` (SM1496), with a baseline file and a gate that names the
  surface, counter and both figures
  (`dist/config/bench-counters-baseline.json`; margins: exact for execs, stats,
  modules; CPU +40% and 5 ms).

A module budget would add, per module, in its manifest (a proposal):

| Budget | Measured by | Gate |
|---|---|---|
| Modules added to a hot-path request | counter `modules` on `page/pool` with the module enabled minus baseline | exact, 0 for a module that has no hook on the anonymous hit path |
| Compile cost | CPU of `require` in a fresh process (`cpu_ms` median of N) | an absolute cap per module, e.g. a stated number of ms; no figure is set in the tree |
| Per-call cost of each declared hook | median and p99 of N in-process calls, warm, with the index cached | cap per hook, relative to the core's own dispatch cost |
| Added `execs` per request | strace count, as SM1496 | exact; a module that forks per request says so in its manifest |
| Resident memory | RSS and private-dirty delta of one worker after preload and after 500 requests (`smaps_rollup`) | cap in MB |
| File-scope state | the t/lint/269 classification run over the module | must be constants or registered for reset |
| First-request penalty | first-request latency after recycle with the module on | cap |

The kit would give a module author one command (a named wrapper, per the host's
convention, not a mode flag) that builds a throwaway site with the module
enabled, runs the bench harness pinned to one CPU at nice 19 as `bench-surfaces.sh`
does, compares against the module's declared budget, and writes a baseline on
request with a refusal to raise it silently (`--accept-regression`, SM327). Wall
time is reported but gated only by counters, because a 9.5 ms pooled request had
a 61 ms p90 under load (`performance.md:258-262`). Cost: the harness needs strace,
which is absent on some hosts (the gate then SKIPs by name, SM1496), and every
surface a module can touch needs a bench row; the baseline today lacks MCP, DAV,
data, forms and `/account` (section 1).

### 6.3 Security implications of each runtime option

Baseline today (stated in the tree): one pool per site, per-site user, privilege
dropped before the processor runs (`lazysite-pool.pl:2-22`), the unit sets
`NoNewPrivileges=yes`, `ProtectSystem=full`, `PrivateTmp=yes`
(`debian/lazysite@.service:64-66`), per-site `CPU_QUOTA` and `MEMORY_MAX`; every
surface verifies its own caller; relayed surfaces run as forked children with
a clean environment and a timeout; credential-bearing surfaces take warm-fork so
no visitor's state survives in a parent (SM1226: the parent "never reads a byte of
a request"); the pool never believes the identity sentinel (SM1181 S2). In-process
extension code is "a contract, not a sandbox" (`Hooks.pm:31-33`): a module is Perl
running as the site user.

| Option | Isolation between requests | Isolation between surfaces | Notable security properties |
|---|---|---|---|
| CGI | perfect (new process) | perfect | per-request cost 60-100 ms; the wrapper's header contract needs lint 38; fewest persistence bugs |
| Pool (current) | shared worker memory across visitors; SM973 showed a protected file served after protection because a cache was not reset; mitigated by `reset_request_state`, t/lint/269 | a relayed child gives process isolation for manager, DAV, MCP, forms; signed-in pages now share the worker with anonymous hits | identity comes from the verified cookie only, a header is read only through `proxy_identity`; a bug in reset leaks across visitors |
| Warm-fork | fresh child per request, parent holds code only | per surface by choice | fork per request keeps CGI's isolation at 1-4 ms; parent compromise needs a bug in the accept loop only |
| Mojolicious/hypnotoad | worker reuse like the pool; plus a long-lived HTTP listener to harden | one app per daemon; per-site privilege separation needs a daemon per site user | adds an HTTP parser (its own, not Apache's) at the edge of every site; native shape needs `proxy_pass`, which conflicts with the ruling; defaults: signed cookies with secrets rotation, CSRF helper, templates auto-escape (`ep`), `MOJO_REVERSE_PROXY` and `MOJO_TRUSTED_PROXIES` required to trust forwarded headers (Cookbook, fetched). I did not research its CVE history; not verified. |
| Plack/Starman or FCGI | as pool | as pool | a larger dependency set (17 packages) to track; no web-security defaults of its own beyond the PSGI spec; Starman is a separate HTTP server; not verified: advisories |
| Dancer2 | as pool | as pool | about 33 dependencies incl. the Moo stack and Plack; larger supply chain; not verified: advisories |
| Compiled executor | stateless, no per-request carry-over by construction (a plus), but it sits in front of every anonymous request | its read-only role keeps it away from writes | see below |

Mojolicious and Plack security record: I did not retrieve advisory lists, so I
make no claim about their history. What can be said from the tree and packages:
both are in Debian's archive (9.39, 1.0051), so security updates come through
apt with the distribution, which matches the `.deb` shipping model, whereas a
CPAN or `local::lib` install would not. The engine's current dependency set is
smaller and already tracked in `dist/config/sbom-deps.json` (SM1552 reads it).

What a compiled executor adds to the attack surface:

1. A second parser of untrusted input (FastCGI records and headers, paths, cookies,
   conditional headers) at the edge, in a language where a C bug is memory
   corruption and a Rust bug is a panic (denial of service) unless `unsafe` or a
   dependency is involved. Mitigation for Rust: forbid `unsafe`, minimal or no
   crates, `cargo audit` in the gate, fuzz the record parser. For C: hardening
   flags, sanitiser fuzzing, no allocation from lengths the peer states.
2. A second implementation of the public/not-public decision. A divergence is a
   confidentiality bug (serving a protected page to anonymous) which is the class
   SM248, SM268 H17, SM283 and SM973 already record. The executor must be
   fail-closed on any doubt and may serve only what Perl has marked public in a
   file the executor cannot write (read-only mount or a user that cannot write
   it, a root-owned or site-user-owned file with a generation number).
3. A new privilege boundary. It should run as the site user and drop privileges
   the same way `lazysite-pool.pl` does, under the same unit hardening and with
   a seccomp filter (read, write, accept, stat on the cache directory only). A
   compromised executor holding the cache directory read-only is a smaller blast
   radius than a compromised Perl worker holding write access to the docroot, so
   the net effect can be positive if it is held to read-only.
4. Supply chain and reproducibility: cargo crates or C libraries to vet, a binary
   artifact in the `.deb` and the release contract (ADR 0002, 0004 provenance).
   The SBOM (`tools/manifest-to-sbom.pl`) and compliance records
   (`lazysite-compliance.pl`) are Perl and would need to cover it.
5. Logging parity: the access log and the audit trail must keep every hot-path
   request, or the bad-URL guard (SM128) and rate/abuse observation go blind.

Process isolation per surface is the engine's strongest existing property and the
module system should keep it as a declared per-module property: a module that
handles credentials or writes the site runs `warm-fork` or CGI; a module that is
read-only and stateless may run resident; a module's hook gets the narrowest
identity value (not the whole environment); a module's capabilities are checked
at the call as extension hooks already are (`Hooks.pm:1114-1131`). Out-of-tree
modules stay out until there is a signing story (ADR 0009, as `Hooks.pm:31-35`
says), because in-process Perl is not sandboxable.

Effect on the recommendation (section 5): it stands, with two additions. (1) A
module system must carry the budget table above as part of the module manifest and
gate, since an unbudgeted hook is a per-request cost on every site that enables it.
(2) The security advantage that decides between options is not speed but how many
processes and parsers stand between a visitor and write access; that favours
keeping the pool plus warm-fork for credential-bearing surfaces, and favours
adding no new parser at the edge unless phase 0 shows a need.

## Notes on evidence

- Figures marked "estimate" are mine with the basis stated; all others are quoted
  from files named above. Hosts differ between figures (reference host,
  ai-dev under load 3-33, HPS lab); only ratios are comparable.
- Not verified: the Mojolicious version beyond Debian's 9.39; the count of lines
  per surface; whether the pool is used across the fleet; the shipped SM297
  commits' scope. Commit messages show SM297 as "the data endpoint holds its
  identity as a value" (c862f8045, 0.16.x), which is narrower than SM1082's
  "identity as a value" description; SM1181 is the shipped C2.
