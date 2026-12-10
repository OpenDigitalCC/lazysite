---
title: "SM1552: where the identity time goes"
subtitle: "A measurement note: what takes the 200 ms of a signed-in request on an Odoo site sign-in, the numbers, the cause, the options, and the one fix built"
brand: plain
---

# Purpose and scope

This note answers the first step of SM1552 (`docs/feature-requests/SM1552-identity-costs-200-ms-on-every-signed-in-request.md`): what in `Lazysite::Auth::Session::request_session`, or the identity phase around it, takes about 200 ms, and what the Odoo endpoint's 280 ms is. It also records the one fix that was plain and small enough to build.

It does not touch the other steps of the filing: asset requests that skip identity (step 2), the bench that holds the gain (step 5) and the sign-in helper's token fetch (step 6). They are listed under the options.

# Short answer

- The identity time of a session that the **Odoo site sign-in** minted is the decoding of `lazysite/extensions.index.json` by the pure-Perl `JSON::PP`, in every process that does not already hold the index. On the test site the index is 60,471 bytes and `JSON::PP` takes a median of 65.6 ms to decode it. `Cpanel::JSON::XS` takes 0.62 ms.
- A local account's session never reads that index, so it costs about 0.4 ms in `request_session` and about 5.5 ms in the wrapper's whole identity phase.
- A warm pooled worker reads the index once, holds it, and spends 0.7 to 0.9 ms. The cost is paid by a process that starts cold: the auth wrapper as a CGI, a warm-fork child, the first request of a worker. The same index decode is also about 46 ms of a cold page's `config` phase.
- Built: the index is decoded by `Cpanel::JSON::XS` when it is installed, and by `JSON::PP` otherwise or when the XS decoder refuses. The Odoo session's identity phase in a cold wrapper went from a median 73.8 ms to 26.9 ms on this host.
- Not confirmed: that ascenta's 190 to 200 ms is this cost. See "What is not confirmed".

# How to read the references

- Paths and line numbers are the code at commit `3778d7c95`, the base of this branch, read with `git show 3778d7c95:PATH`.
- Figures are mine, from this host, measured as set out below. Nothing in this note is taken from ascenta's site, and no figure is invented. A figure marked unconfirmed is a reading, not a measurement.

# 1. Method

## Limits

The host is shared and was loaded (1-minute load average 3.0 to 5.0 at each start). Every measurement ran at `nice -n 19 taskset -c 0,1` under a `timeout`. One process at a time. At most 50 sequential requests per measurement (this note's largest is 30), with a pause of at least 100 ms between requests. No parallel request, no loop of load, no network. Tests ran one file at a time under `flock`.

## The fixture

A local docroot built as the existing tests build one (`t/lib/TestHelper.pm`, `t/lib/OdooTest.pm`): a secured site (`grant_caps`), a local account `alice`, the Odoo extension switched on and its hook index built (`enable_odoo`), `odoo_site_signin: on`, one Odoo site session minted with `mint_provider_session`, an ACL store (so an existing static file is decided by the front door), a page and a 15-byte `assets/app.js`. The cookies are the real signed ones. The Odoo endpoint's fake transport is OOM's own test double.

## Six probes (scratch scripts, not committed)

In `/srv/projects/lazysite/tmp/sm1552/`:

`pool.pl`
: A real pooled worker (`lazysite-processor.pl` with `LAZYSITE_FRONT_DOOR`, FastCGI over a unix socket, `MiniFcgi`), six cases (a static `.js` and a page, each anonymous, with the local cookie and with the Odoo cookie), n = 30 each. Wall time at the client; the phases are the `tm` object of the worker's own access-log line.

`cgi.pl`
: The same six cases, but each request is a fresh `lazysite-auth.pl` process that execs the processor, as a CGI install runs it, n = 20 each. The phases are the access-log `tm`; the wrapper's whole time arrives there as `identity` (`lib/Lazysite/Timing.pm` `handover`, `lazysite-auth.pl:1514`).

`cold-setup.pl` and `cold-one.pl`
: One cold process per measurement that loads what the wrapper loads and times `proxy_identity` and `request_session`, n = 10 per kind, 0.3 s apart.

`rs.pl`
: `request_session` called repeatedly in one process (the warm figure), n = 30.

`endpoint.pl`
: The Odoo endpoint, `lazysite-odoo.pl`, as a cold CGI with the Odoo site session, `?csrf=1`, n = 15; its own access-log line (`ms` and `tm`).

`subs.pl`
: A function-by-function table from `Devel::NYTProf` (installed here). One cold wrapper request with the Odoo cookie, profiled with `-d:NYTProf`; the profiler multiplies the time by about four (the wrapper's identity phase was 289 ms profiled against 74 ms not profiled), so it is used for shares, never for milliseconds.

## The two states compared

"Before" is the base commit. "After" is the worktree with the fix. The scratch scripts took their code from the tree named on their command line; the first "before" run of `cgi.pl`, `pool.pl` and `endpoint.pl` took the main checkout (the same commit), and every "after" run took the worktree (checked from the profile's file name, which names the file the wrapper loaded).

# 2. The numbers

## Where a signed-in request's identity goes

All times in milliseconds. n is the number of requests; the figures are the median and, in brackets, the minimum and maximum.

### A warm pooled worker (`pool.pl`, n = 30)

```datatable
columns: Request | Account | Identity phase | Wall at the client
widths: X | X | X | X
---
static .js | anonymous | 0.1 (0.1 to 0.1) | 3.3 (3.0 to 19.8)
static .js | local account | 0.4 (0.4 to 0.6) | 3.8 (3.3 to 9.0)
static .js | Odoo session | 0.7 (0.6 to 1.6) | 4.6 (3.7 to 35.1)
page | local account | 0.6 (0.5 to 2.5) | 5.9 (5.3 to 16.1)
page | Odoo session | 0.8 (0.7 to 1.3) | 5.7 (5.2 to 9.2)
```

The identity phase here is `_front_session` (`lazysite-processor/front-door.pm:785-812`), which calls `request_session` once. It is under a millisecond for every account. **A warm worker does not show a cost of 190 ms.** After the fix the same run gave the same figures (static `.js` with the Odoo session 0.9, page with the Odoo session 0.8).

### A cold process: the auth wrapper as a CGI (`cgi.pl`, n = 20)

```datatable
columns: Request | Account | Identity before | Identity after
widths: X | X | X | X
---
static .js | anonymous | 5.3 (5.0 to 14.0) | 5.4 (5.0 to 9.0)
static .js | local account | 5.9 (5.5 to 7.5) | 5.7 (5.3 to 9.7)
static .js | Odoo session | 73.8 (71.4 to 82.7) | 26.9 (25.6 to 64.2)
page | anonymous | 5.8 (5.2 to 21.6) | 5.4 (5.2 to 10.6)
page | local account | 5.9 (5.5 to 7.4) | 6.3 (5.6 to 8.6)
page | Odoo session | 74.2 (70.9 to 84.7) | 27.9 (25.2 to 39.0)
```

Wall time of a request in this mode, before and after (median): static `.js` with the Odoo session 443.7 to 398.7; page with the Odoo session 456.6 to 368.2. The other phases are unchanged by the fix except a page's `config` (below). `load` is 230 to 260 ms in every row (the compile of two programs on this host) and a static file's `render` is 62 to 69 ms; neither is identity.

A page's `config` phase, in the same runs, was 78.0 to 87.8 before and 32.1 to 32.7 after, for all three accounts. The processor reads the same hook index for a page's sources and handlers (`lazysite-processor/sources.pm:820`, `lib/Lazysite/Extensions/Hooks.pm` `page_sources`), so the decode was also about 46 ms of every cold page, signed in or not. That reading is from the figures; I did not profile the processor's `config` phase function by function.

### `request_session` alone, in a cold process (`cold-one.pl`, n = 10)

```datatable
columns: Session | Before | After
widths: X | X | X
---
local account | 0.4 (0.4 to 0.4) | 0.4 (0.4 to 0.6)
Odoo site session | 70.5 (65.9 to 73.9) | 22.1 (21.0 to 26.3)
```

In one process, called again (`rs.pl`, n = 30): an Odoo session costs 3.3 ms (3.1 to 7.3); the first call 5.2 ms. The warm cost is the file reads (`session_revoked`, `_provider_record`, the group settings) and three hook calls, not the index.

### The decode itself (index of 60,471 bytes, n = 20, 0.1 s apart)

```datatable
columns: Decoder | Median | Min to max
widths: X | X | X
---
JSON::PP (utf8) | 65.61 | 49.70 to 104.18
Cpanel::JSON::XS (utf8) | 0.62 | 0.54 to 0.79
```

### The Odoo endpoint as a cold CGI (`endpoint.pl`, `?csrf=1`, n = 15)

Its own access-log line (`lazysite-odoo.pl:277`, the `_access_log` of n986).

```datatable
columns: Request | identity | load | render | the line's ms | wall
widths: X | X | X | X | X | X
---
anonymous, before | 6.5 | 107.6 | 10.6 | 116 | 175
anonymous, after | 6.2 | 103.8 | 10.6 | 114 | 171
Odoo site session, before | 74.2 | 113.0 | 11.3 | 190 | 250
Odoo site session, after | 25.5 | 113.3 | 11.3 | 140 | 199
```

The endpoint's `identity` phase is `verify_session_cookie(stale_ok => 1)` (`lazysite-odoo.pl:415-418`), which reads the same index through `_verify_provider_session`. A binding read through this fixture answered 404 (no operation pack) and spent its time in OOM's own scan, so its `render` and `call` figures are not a measure of anything and are not used.

## The breakdown by function (`Devel::NYTProf`, one cold wrapper request, Odoo cookie)

Inclusive milliseconds as profiled (times about four). The shares are what matter.

```datatable
columns: Function | Inclusive ms | Share of request_session
widths: X | X | X
---
Auth::Session::request_session | 276.4 | 100%
Auth::Session::verify_session_cookie | 276.3 | 100%
Auth::Session::_verify_provider_session | 276.1 | 100%
Auth::Session::_provider | 268.9 | 97%
Extensions::Hooks::identity_provider | 254.3 | 92%
Extensions::Hooks::read_index (9 calls, 1 decode) | 254.3 | 92%
JSON::PP::decode (7 calls, 1 of the index) | 255.8 | 93%
the three hook calls, `call_hook` | 4.5 | 2%
```

Inside `JSON::PP`: `value` 255.6 (1,051 calls), `object` 255.5 (224), `array` 204.8 (86), `string` 129.2 (1,501), `white` 105.0 (4,021), `next_chr` 43.2 (60,769 calls, one per byte). The index is written pretty-printed (`lib/Lazysite/Manager/Extensions.pm:903`), so about a third of the text is whitespace that `white` walks one character at a time.

After the fix the same request profiled to `request_session` 28.2 ms, of which `_decode_index` 4.6 and `_provider` 19.9 (13.2 of it the one-off compile of the modules `_provider` requires). The 21 ms that remain in an unprofiled cold request over a local account's are module loading in a cold process; I did not split them further.

# 3. The cause

One thing: `Lazysite::Extensions::Hooks::read_index` decodes the whole hook index with the pure-Perl decoder, on every cache miss, and a cold process always misses.

- `lib/Lazysite/Extensions/Hooks.pm:1058`: `my $got = eval { JSON::PP->new->utf8->decode($raw) };`. The cache above it (`:1053`) is per process and keyed on the file's identity, so a pooled worker pays once and a CGI pays every request.
- A provider session reaches it three ways inside one verification: `Auth/Session.pm:846-849` (`_provider`, calling `identity_provider`, `Hooks.pm:571-574`), then `:1027`, `:1049` and `:1058` (`_provider_call` for `on`, `still_valid` and `groups`, each through `call_hook`, `Hooks.pm:1092`). The first read decodes; the other eight are cache hits within the process.
- A local account's session never reaches it: `_verify_provider_session` is called only when the user field holds `=` (`Auth/Session.pm:527`).
- The index is large for what the request path needs of it. It carries `declared`, the manager's view of every installed extension (about 14 KB of 34 KB of data), and is written with `->pretty` (`Manager/Extensions.pm:903`): 60,471 bytes in the fixture.
- Nothing in the lazysite tree holds the index in a parent that forks: `lib/Lazysite/WarmFork.pm:78` (`@ALWAYS`) lists the modules a child must have, none of which reads the index, so each warm-fork child starts without it. This is a reading of the code; I did not run the warm-fork parent under the profiler (unconfirmed).

`lib/Lazysite/Json.pm:24-27` records why request bodies are still decoded by `JSON::PP`: a different decoder changes which refusal a caller meets on a lone surrogate, a duplicate key or a byte-order mark. The index is not a request body. It is the manager's own write, and its reader refuses anything that is not a `format` 1 hash with an `extensions` hash.

# 4. What was built

`lib/Lazysite/Extensions/Hooks.pm`: a new `_decode_index`, called by `read_index` in place of the `JSON::PP` decode. It decodes with `Cpanel::JSON::XS` when the module loads, is version 4.0 or newer, `LAZYSITE_JSON_PP` is not set, and the text decodes to a hash. In every other case `JSON::PP` decodes, as before. The check that the result is a `format` 1 hash with an `extensions` hash is unchanged and still follows.

What does not move:

- Which cookies verify: the signature, expiry, revocation, `disabled`, the account check, the provider's `on` / `still_valid` / `groups` hooks and the capability filter are untouched. Only the bytes-to-hash step of one file moved.
- A host without `Cpanel::JSON::XS` (or with an older one) behaves as before.
- A file the XS decoder will not read falls back to `JSON::PP`, so a broken index is refused as it was, with the same WARN; a truncated index reads as no hooks and runs nothing (the test below drives it).
- `Cpanel::JSON::XS` is already in `dist/config/sbom-deps.json` as an optional module; only its `used_by` sentence changed. No new dependency, no new language.

The test extends `t/unit/extensions/71-the-hook-index-runs-only-an-enabled-extensions-own-code.t` (SM1549: a fix extends an existing file). It puts a stand-in `Cpanel::JSON::XS` on `@INC` in a child process (so no real XS module is loaded beside it) and requires that a changed index is decoded once by the XS decoder and by `JSON::PP` not at all; an unchanged file is answered from the held copy; an XS decoder that refuses leaves the decision to `JSON::PP`, which reads the same index; `LAZYSITE_JSON_PP=1` keeps the XS decoder out; and a truncated index reads as no hooks and runs nothing. It does not depend on what the host has installed.

Sabotage: with `read_index` put back to `JSON::PP` alone, the subtest fails on its two assertions about the XS decoder (a changed index is decoded by `JSON::PP`, not by the XS decoder; a refusing XS decoder is never asked). The file is restored.

# 5. The endpoint's 280 ms

The filing's second step asked for the endpoint's log line to carry the split. On this branch it already does. n986 (`CHANGELOG.md`, Unreleased, PENDING; not in 0.17.13, which ascenta measured) writes one line per endpoint request to `lazysite/logs/access-YYYYMMDD.jsonl` from `lazysite-odoo.pl:277` (`_access_log`), with `ms` and the phases `config`, `load`, `identity`, `render`, `call` and, for a write, `plan`, `plan-store`, `approve`, `apply`. `t/unit/odoo/271` pins it. The cold-CGI figures in section 2 are read from that line. So nothing was built for this step: the extension has no change to make.

What the line shows for a signed-in `?csrf=1` on this host before the fix: 74 ms of `identity`, 113 ms of `load`, 11 ms of `render`. The phases add to 198 ms, a little over the line's `ms` of 190, because `load` is counted from when `Lazysite::Timing` was loaded and `ms` from the start of the request; the wall is 60 ms beyond `ms` (the process start before either). Of ascenta's 280 ms "outside the call" the identity part is the same index decode; the rest is not split here. I could not read the warm-fork child's own phases, since the line is written by the child and I did not run the warm-fork parent (unconfirmed).

The front line that ascenta reads (the pool's `ch: front` line) shows the whole warm-fork round trip as `config`, because `_front_warm` (`lazysite-processor/front-door.pm:672`) passes the child's answer through and records no phase of it. That is a core change, and is listed in the options.

# 6. What is not confirmed

- That ascenta's 190 to 200 ms is the hook index decode. The code path is the only large cost I found in `request_session`, and my cold measurement reproduces the shape (an Odoo session costs about 68 ms more than a local one; anonymous and local are alike). Their figure is about 2.6 times mine for the same code. Host speed would explain it; I have no figure for theirs. Their `load` phase was not in their note.
- Which program answers their signed-in requests. A warm pooled worker spends under a millisecond in the same code, so a steady 190 ms on every request means a cold process on every request (a development server that starts a process per request, which the filing says BOOM Lab's does, a worker that is recycled each request, or a warm-fork child). I did not find which. The question to put to ascenta is which of those their development site is, and their `LAZYSITE_FCGI_MAX_REQUESTS`.
- Whether an Odoo-signed-in request on a warm pool pays the 65 ms at each worker's first request and each respawn: by the code it does; I measured the first-request wall at 3.9 to 9.2 ms in the pool, which does not show it, perhaps because the pool's parent had already touched the index. Unconfirmed.
- Any release later than the base commit, and the sign-in helper's token fetch after this change (step 6): a signed-in `?csrf=1` costs 199 ms wall as a cold CGI after the fix against 250 before, on this host; a pooled figure was not taken.

# 7. Options for a fix

1. **Decode the index with the fast decoder (built).** About 24 lines in one module, no new dependency. Gain: a cold Odoo-session request's identity 74 to 27 ms, and a cold page's `config` 78 to 32 ms, on a host that has `Cpanel::JSON::XS` (the SBOM lists it as optional, installed on the hosts that matter per `Json.pm`). No gain on a host without it. Risk: low; the decoders disagree only on odd JSON, the file is the manager's own, and any XS refusal goes to `JSON::PP`.
2. **Make the index smaller on the request path.** Write it compact and keep `declared` in a second file that only the manager reads. It would cut `JSON::PP`'s share to a third without any extra module, and help hosts that lack the XS decoder. Cost: the writer, the reader, a migration (an index built by the old writer must still read, or be rebuilt on upgrade), and the stale-index rule that today checks one file. Risk: medium, because the G-1 checks (the index agrees with what is installed and enabled) read this file.
3. **Hold the index in the long-lived parents.** The warm-fork parent and the pool's parent read it once before they fork (`_pool_preload`, `WarmFork`'s `@ALWAYS` route), so children inherit the cache copy-on-write and still re-stat it per request. Cost: a few lines each, and `t/lint/269` / `272` review of file-scope state. Risk: low (the signature check is unchanged). It does nothing for a plain CGI.
4. **A static file that no rule covers skips the identity decision (the filing's step 2).** The front door already knows `has_acls` (`front-door.pm:152-215`, the `has_acls` test at `:188-191`); it would test the path against the store first, decide identity only when a rule names the file, and serve an uncovered static anonymously. Cost: a matcher shared with the ACL check. Risk: high on the security side (the denial must be exactly what it is now for a covered file, and for a signed-in user on a covered one), so it needs the owner's ruling and its own tests; it also has no effect on pages.
5. **The pool's front line carries the child's phases.** `_front_warm` would take the warm-fork child's `tm` and add it to its own record. Core change; small; it only answers "where did the 280 ms go" without the endpoint's own line.
6. **Hold the gain (step 5).** A bench row for the signed-in static request, on the build machine, using `tools/bench-surfaces.pl`. Not built: I may not run the bench. The pooled figures above (identity 0.4 to 0.9 ms) and the cold ones are the baseline to pin; a cold row needs a wrapper per request.
7. **Not recommended: a cache of the provider's verdict by session.** It would save the hook calls but they are 2% of the cost, and a verdict cache is a revocation hole.

# 8. Recommendation

Keep option 1, which is built and proved. Then option 3 (small, no new dependency, helps the warm-fork child the endpoint runs in) and, if hosts without the XS decoder matter, option 2. Ask ascenta which program answers their signed-in requests and what their `load` phase is, before judging how much of their 190 ms this explains. Options 4 and 5 are the owner's to rule; option 4 changes what a request decides and should not be built from a measurement note.
