---
title: "The Odoo call without a program start"
subtitle: "SM1576: which front ends start a fresh perl for an Odoo call, what the warm fork's children still pay, and a measurement first, then the steps that remove what remains"
brand: plain
---

# Purpose and scope

This is a design plan. It changes no code, runs no test of the product, makes no measurement and starts no server. It answers SM1576 (`docs/feature-requests/SM1576-an-odoo-call-pays-no-program-start-on-any-front-end-it-is-measured-on.md`).

It holds:

- what the filing measured and what it cannot tell us (section 1);
- how a call reaches `lazysite-odoo.pl` on each front end (section 2);
- what the warm-fork parent holds, and whether a registry may be one of those things (section 3);
- a read-only measurement to do first (section 4), build steps with test names (section 5), what lazysite will not do (section 6) and questions for the owner (section 7).

# How to read the references

- Lazysite paths are in the worktree `.claude/worktrees/wt-plan1576`, branch `claude/sm1576-a-plan-for-the-odoo-call-without-a-program-start`, taken from `main` at commit `104b7fb52`. Line numbers are from that tree.
- OOM paths are `/srv/projects/odoo/boom` (read only). BOOM Lab paths are `/srv/projects/odoo/boomlab` (read only; no script of it was run).
- "Not found" means I searched and the thing is not there. "Unconfirmed" means the code or the data I could read does not settle it.
- Names that do not exist yet are marked new. Test names are proposals.
- No figure here is measured by me. Every number is the filing's or BOOM Lab's note (`docs/notes/shop-latency/READ-COST-2026-12-09.md`), with its place, or is marked as a proposal.

# 1. What the filing measured, and what it does not tell us

The filing's table (`SM1576...md:17-26`) gives medians of 25 calls each, from the access-log phases of lazysite's dev server, load 6.8 to 9.8: `load` 110 to 111 ms; `identity` 6 ms; `render` ("OOM loaded, registry built") 9 ms for a token fetch and 77 to 81 ms for a read. In a fresh process, loading `Lazysite::Odoo` took 67 to 79 ms (`SM1576...md:28`). BOOM Lab's note adds, for fresh processes, OOM's daemon client at 27 and 29 ms and building the registry at 149 and 162 ms, and says those "overlap what the dev server's phases show" (`READ-COST-2026-12-09.md:71-73`).

What it tells us: a call that starts a fresh perl pays about 110 ms before it can identify the caller. That is the cost of the front end the measurement ran on.

What it does not tell us:

- **The 110 ms is the dev server's default path, not the warm fork's.** BOOM Lab's own script names it: `--dev` reads "the dev server on this host ... (one Perl process per request)" (`endpoint-read.py`, the `DEV_DIR` line). The code agrees: the dev server runs the endpoint as `qx(perl ...)` (`tools/lazysite-server.pl:1092`, `:1096`). No warm-fork parent can answer it (section 2.4). So the filing does not say what a pool site with lazysited pays.
- **The container's figures are by subtraction.** The note says the container's access log carries one phase (`config`), so its 308 ms against 177 ms for the token fetch is "by subtraction" (`READ-COST-2026-12-09.md:73-74`). Which front end that container runs, and whether a warm-fork parent was running in it, is Unconfirmed.
- **The `render` row mixes two costs.** It is "OOM loaded, registry built". With `odoo_daemon` on and a current stored declaration, the request path loads no registry (`extensions/odoo/lib/Lazysite/Odoo.pm:1202-1208`, `Decl.pm:124-138`). Whether the lab's bindings were `stored` or `rechecked`, and whether `odoo_daemon` was on, is Unconfirmed. The call record's `decl` field says (`Odoo.pm:2572`).
- **No row is for a warm child.** What a forked child still pays (its `load` from the fork, its `render`) has not been measured.

# 2. The code paths, front end by front end

A call is a request to `/cgi-bin/lazysite-odoo.pl`. Two functions decide whether a parent answers it.

- The parent exists only when `OdooEndpoint::wanted` says so: a pool conf for the docroot (`Lazysite::Paths::pool_conf_for`, `lib/Lazysite/Paths.pm:329-349`), the Odoo extension enabled, the endpoint found and a socket path that fits (`extensions/odoo/lib/Lazysite/Daemon/Service/OdooEndpoint.pm:76-86`). Only lazysited starts it (`OdooEndpoint.pm:156-201`, a service under the supervisor). The daemon extension is the supervisor's own gate (header, `:6-8`).
- A pool worker hands the call to it through `_front_warm` (`lazysite-processor/front-door.pm:672-703`). That returns undef when there is no socket (`:676-677`) or the connection is refused (`:679`), and the caller then runs the CGI (`:543-547`). A warm endpoint is one an enabled extension declares with `warm: 1` (`lazysite-processor/extensions.pm:227-235`; Odoo's declaration is `extensions/odoo.pl:524-528`). It is handed over only when `!$decision->{wrapped}`; the Odoo endpoint is never wrapped (`front-door.pm:167-168`, `:716`).

The CGI that runs instead is a fork of the worker and an `exec` of a fresh perl (`front-door.pm:558`, `:589`).

## 2.1 The pool with lazysited and the warm fork

- **Program start:** none. The parent compiled the endpoint, every `Lazysite::` module it names by `use`, `require` or `require_payload` (read from source, followed transitively), three always-loaded modules and the declared OOM modules (`lib/Lazysite/WarmFork.pm:78`, `:85-120`, `:122-130`). It forks a fresh child per request (`WarmFork.pm:210-217`, the accept loop in `serve`) and the child runs `main::main` (`:323`). The Timing `load` phase starts at the fork (`:280`).
- **OOM load:** the child's `require` of a module the parent loaded is a hit in `%INC`. The parent preloads `Odoo::Ops`, `::Version`, `::Client::Daemon`, `::Registry`, `::Operation`, `::Context` and `::Config` (`extensions/odoo.pl:526-527`). `Lazysite::Odoo` is named by `require Lazysite::Odoo;` in `lazysite-odoo.pl:794`, so it is in the closure already; `t/lint/272` lists it among the files the parent loads (`t/lint/272...t:75`). Whether a given site's parent loaded all of these is Unconfirmed: `preload` logs "preload skipped a module that did not load" when one does not (`WarmFork.pm:171`).
- **Registry build:** paid in the child. `%REGISTRY` is a file-scope `my` (`Odoo.pm:1148`), empty in the parent, because the parent runs no sub of the endpoint. Each child therefore builds it when `registry()` is reached (`Odoo.pm:1150-1155`). That happens in `operation_class` (`:1249`), which `binding_class` calls with `odoo_daemon` off (`:1204`) or when the stored declaration is stale or missing (`:1209-1213`), and when a daemon that is down forces the in-process path (`:2612`). With the daemon on and a current declaration the registry is not built (`:1206-1208`).

## 2.2 The pool without lazysited

- **Program start:** yes. No parent exists, so there is no socket and `_front_warm` returns undef (`front-door.pm:676-677`). The worker forks and execs a fresh perl (`:558`, `:589`).
- **OOM load and registry:** both paid in that fresh perl, as in section 2.5. Nothing is preloaded.
- The pool's own comment says so: "otherwise one forked process" (`installers/apache/vhost-one-rule-pool.conf.example:24-27`).

## 2.3 The split FastCGI templates

- **Reach the parent:** yes, when there is one. The templates send `/cgi-bin/lazysite-odoo.pl` to the pool's socket (`installers/nginx/vhost-fcgi.conf.example:143`, `installers/apache/vhost-fcgi.conf.example:281`, `installers/hestia/lazysite-fcgi.tpl:229` and `.stpl:228`). The worker there runs no front door, and `_odoo_endpoint_request` matches the path (`lazysite-processor.pl:677`, `front-door.pm:705-709`) and calls `_front_odoo` (`:713-718`), which relays through `_front_relay_run`, where `_front_warm` is tried first (`:543-547`).
- **So they cost what section 2.1 or 2.2 says**, by whether lazysited runs the parent. The filing's question "whether the split templates reach the warm-fork parent" is answered by code: they do.

## 2.4 The dev server, `tools/lazysite-server.pl`

- **Default path:** program start on every call. It builds the CGI environment and runs `qx(perl SCRIPT)` (`tools/lazysite-server.pl:1092`, `:1096`). The Odoo endpoint runs direct, without the auth wrapper (`:821`, `:983-988`), so it is one program, not two. Nothing here can reach a parent.
- **With `--pool` (SM1529):** the server starts `lazysite-pool.pl` with `FRONT_DOOR => 1` (`:574-617`) and sends each CGI request to it (`:1051-1062`), so the pool's front door runs and `_front_warm` is tried. It finds no socket, because the parent is started only by lazysited, and the dev server starts none (Not found: `lazysited` and `warm` in the file). `wanted` would also say no: the dev pool is configured by the environment of a child process (`:590-617`), and `pool_conf_for` looks for a `.conf` under `/etc/lazysite/pools` (`Paths.pm:332`). I found no code that writes one for the dev pool. So `--pool` pays the worker's fork and exec, like section 2.2. Unconfirmed: a developer who sets `LAZYSITE_POOLS_DIR` and runs lazysited by hand.

## 2.5 Plain CGI

- **Program start:** always. The web server runs the script (nginx `vhost-cgi.conf.example:134-150` through fcgiwrap; Apache's ScriptAlias). `wanted` is 0, because there is no pool conf (`OdooEndpoint.pm:70-78`). Each call compiles what the call needs, requires `Lazysite::Odoo` (`lazysite-odoo.pl:794`) and, by the same rule as above, builds the registry or reads the stored declaration.

## 2.6 Summary

| Front end | Fresh perl per call? | OOM load and registry in the call? |
|---|---|---|
| Pool, lazysited, parent running | No | Modules are preloaded; the registry is built in each child unless the daemon is on and the declaration is current |
| Pool, no lazysited | Yes (worker fork and exec) | Both, from nothing |
| Split FastCGI templates | As the pool they send to | As the pool they send to |
| Dev server, default | Yes (`qx(perl)`) | Both, from nothing |
| Dev server, `--pool` | Yes, as the pool without lazysited | As above |
| Plain CGI | Yes | Both, from nothing |

# 3. What the parent holds, and what may be added

## 3.1 What it preloads today

- The endpoint (`require $script`, `WarmFork.pm:91`), the closure of `Lazysite::` modules read from source (`:85-120`), `Lazysite::Auth::Identity`, `Lazysite::Timing` and `Lazysite::Util` (`:78`), and the modules `hooks.endpoints` declares (`extensions/odoo.pl:524-528`, handed over by `_declared_preload` and `_start`, `OdooEndpoint.pm:100-124`).
- Each declared name must match a package-name pattern (`WarmFork.pm:102`) and is skipped if it does not load.

## 3.2 What `t/lint/272` permits

- Every file-scope variable of the loaded files is empty at load, a constant, or listed with what it holds (`t/lint/272...t:27-76`). A new computed one fails the lint, naming file, line and variable.
- The parent runs no sub of the endpoint or its modules, and `main::main` is called only in the child (`t/lint/272...t:19-25`, and the test at `:282`).
- The parent reads no configuration and no key (`WarmFork.pm` header). The child reads the site's config per request (`OdooEndpoint.pm:162`).
- `t/integration/325` reads the parent's memory after signed-in requests and finds none of them in it (`WarmFork.pm` header; subtest at `t/integration/325...t:264`).

## 3.3 Could `Lazysite::Odoo` and OOM's daemon client be preloaded?

They are, by code: section 2.1. The filing's item 3, first bullet, asks for something that exists. What it cannot be is proved from code that the parent of a given site loaded them. The measurement (section 4) reads the parent's log line `modules => N` and any "skipped" line.

What is not preloaded: an operation's own class. The registry loads it on demand when an operation is asked for (`/srv/projects/odoo/boom/lib/Odoo/Ops/Registry.pm:412-423`). Which operations a site uses comes from its bindings and config, which the parent does not read. OOM's shipped namespaces are a fixed list (`Registry.pm:71`), so the parent could `require` those packages without reading anything; a site's packs (`odoo_packs`, `odoo_pack_dirs`) it could not.

## 3.4 What a built registry holds

From `Odoo::Ops::Registry::_build` (`Registry.pm:146-166`) and `_add_packs` (`:169-193`):

- the operations index: name to package name, the namespaces, packs found, refused packs, which pack each operation is from, and the operation modules loaded so far;
- an `Odoo::Cache` object, which holds one directory path (`/srv/projects/odoo/boom/lib/Odoo/Cache.pm:58-60`).

By that code it holds no visitor data, no session, no key and no secret. `Lazysite::Odoo` says the same of its own copy: "OOM's operation classes and nothing about a person (t/lint/269)" (`Odoo.pm:1143-1144`). `_add_packs` also sets a process-global, `Odoo::Ops::Pack->set_roots` (`Registry.pm:193`), and `Registry->new` reads `ODOO_OPS_NAMESPACES` and `ODOO_OOM_PACK_DIRS` from the environment (`:88-91`, `:172`). Lazysite sets those per request under `local` (`Odoo.pm:1176-1183`). I read only these functions. Whether a loaded operation class keeps request state is OOM's code and is Unconfirmed.

## 3.5 May the parent hold one?

What blocks it is not data, it is two rules and one fact.

- **The rule that the parent runs no sub** (`t/lint/272...t:19-25`). A parent that builds a registry runs OOM code at start. That needs a deliberate, narrow change to the lint, ruled by the owner.
- **The rule that the parent reads no configuration.** The registry depends on the site's packs and pack directories, which are in `odoo.conf` and are read in the child (`Odoo.pm:1150-1153` keys the copy by them). A registry the parent builds with no config holds OOM's shipped namespaces only. A site with packs would still need its own in the child.
- **The fact that it goes stale.** The parent's `code_signature` watches the files it loaded (`WarmFork.pm:132`), not the pack directories a registry scanned. OOM keeps a resident registry (`Registry.pm:107-134`, `keep`) and has its own pack check for it; a parent would need the same, or a restart on a changed pack.

So the answer to the filing's question is: a registry of OOM's shipped namespaces, built in the parent, holds no visitor data and no secret by the code above, and may be held if the owner rules the lint change. It saves something only where the child builds the registry (section 2.1, third bullet). That is not yet known to be the case (section 1). The plan puts it last and conditional (step 5).

# 4. The measurement, first and read only

Nothing in section 5 starts until it is done. odoo owns it: odoo remeasures on aidev-odoodev-1 (`SM1576...md:67`), with BOOM Lab's scripts. I have not run them.

## 4.1 The scripts

All in `/srv/projects/odoo/boomlab/docs/notes/shop-latency/`, each with the `flock` and `nice` line its first comment gives:

`run-endpoint-read.sh N OUTFILE [--container NAME | --dev]` (runs `endpoint-read.py`)
: Per round: the token fetch (`?csrf=1`), `shop-categories`, `shop-catalogue` and `shop-product`, one at a time, on one connection. It writes the client's time to first byte and to the whole body, the matching oomd line and the front-door access-log line (with its phases). The filing's table came from it with `--dev`.

`run-endpoint-cold.sh N`
: A fresh perl each time, step by step: loading `Lazysite::Odoo`, OOM's daemon client, building the registry. The upper bound of what a call pays before it asks oomd. It does not use any front end.

`run-registry-cost.sh N`
: The registry's build in isolation (`registry-cost.pl`). For the share of section 3.5.

## 4.2 The front ends, in this order

1. **Pool, lazysited and the warm-fork parent running.** `run-endpoint-read.sh N OUT` with `--container` naming such a site. Whether the lab's container is this front end is Unconfirmed; odoo says.
2. **The same site with the parent stopped.** The control: the same pool, the same config, and a call that falls to the worker's fork and exec. `t/integration/325...t:286` shows this is a supported state ("with the parent stopped, the CGI answers as before"). It gives the program start's cost on a pool, with nothing else changed.
3. **The dev server, default** (`--dev`). Repeats the filing's table, for a like-with-like row.
4. **The dev server with `--pool`.** Section 2.4 says it pays a fork and exec; the measurement says what that costs.
5. **Plain CGI,** if a host with one is at hand. Optional.

## 4.3 What to report, for each front end

The same table as the filing, with the same rows and n = 25, medians and 90th percentiles:

- the access-log phases `load`, `identity`, `render` and `call`, the oomd line for the same read, and the browser-side total;
- the load average before and after each run (the scripts print it);
- the call record's `decl` value (`stored` or `rechecked`) and whether `odoo_daemon` is `on`, so the `render` row can be read (section 1);
- whether the parent answered: the access log's `ch` is `front` when it did (`front-door.pm:701-702`). What the relay writes there is Unconfirmed;
- the parent's ready line and any "preload skipped" line from the event log.

Every row says what the warm fork removes (row 1 against row 2) and what a warm child still pays (row 1's `load` and `render`).

# 5. Build steps

Ruling 370 holds: what core gains is generic (the warm-fork parent, the pool's hand-off, the dev server's use of both). Anything about Odoo stays in `extensions/odoo`. Each step stands alone. Test files are named as proposals; a fix extends an existing file where one fits (SM1549).

## Step 1. Split the `render` row (extension; only if the measurement cannot read it)

Register two phases beside `plan`, `copy` and the others (`lazysite-odoo.pl:106`): `oom-load` around `_load_oom`/`oom_check`, and `registry` around `registry()`. Timing's generic hook exists (`Lazysite::Timing::register_phases`); nothing in core changes. No effect on any answer.

Tests (proposed)
: extend the Timing tests of the Odoo endpoint with: the two phase names are in the access-log object of a call that builds a registry; they are absent when the stored declaration answers; no phase name is written when Timing is off.

## Step 2. One generic launcher for a warm-fork parent (core)

Move `_start`, `_wait_ready` and `_stop` (`OdooEndpoint.pm:107-154`), which name nothing of Odoo but `$ENDPOINT`, to a core module (new: `Lazysite::WarmFork::Launch`), taking the endpoint script and the preload list. `OdooEndpoint.pm` keeps `wanted`, the gate and the restart-on-75 loop, and calls it. `t/lint/272` is unchanged: the program it starts is the same.

Tests (proposed)
: a unit test of the launcher against a fake endpoint (starts, says ready, is stopped; a refused start returns false); `t/integration/325` and `831` pass unchanged (the Odoo service's behaviour does not change); a lint, in an existing file, that `Lazysite::WarmFork::Launch` names no extension.

## Step 3. The dev server starts the parents under `--pool` (core, tools)

With `--pool`, after the pool is up (`lazysite-server.pl:474`, `start_pool` at `:558`), the server reads the site's hook index for every enabled `warm: 1` endpoint (`Lazysite::Extensions::Hooks::warm_endpoint`, `lib/Lazysite/Extensions/Hooks.pm:670`) and starts a parent for each with the launcher, under the dev run directory, and stops it with the pool (`stop_pool`, `:674-696`). It names no extension. The default path (no `--pool`) is unchanged: program per request, like plain CGI.

Tests (proposed)
: `t/integration/NNN-the-dev-server-pool-answers-the-odoo-endpoint-warm.t` (new, a fake endpoint in the dev tree): with `--pool`, a call is answered by a child of the parent, not by a fork and exec; with the parent stopped it is answered as before; without `--pool` no parent starts; stopping the server stops the parent and removes its socket.

## Step 4. Say it where an operator reads it (extension, docs)

- `Lazysite::Odoo::Check::run` (the extension's `lazysite check` hook, `extensions/odoo.pl:534`) gains one line: the Odoo extension is on, the site runs behind a pool, and no warm-fork parent's socket exists, so every call pays a program start; it names lazysited and the daemon extension. The guide says it already for `odoo_daemon` (`starter/lazysite/templates/docs/odoo.md:107-110`); Not found: any mention of the warm fork in the guide.
- `starter/lazysite/templates/docs/odoo.md` states, in a short table, section 2.6: pool with lazysited has no program start; the dev server needs `--pool`; plain CGI always pays one.

Tests (proposed)
: extend the existing check test of the Odoo extension: the line appears with a pool conf and no socket, not with a socket, not without a pool conf. A grep test in an existing docs test file that the guide names lazysited and the three cases.

## Step 5. The registry in the warm child (conditional)

Only if the section 4 numbers show a warm child still pays a registry build worth removing, and the owner rules it (question 3). In order of cost:

1. Make the stored-declaration path the one the shop's bindings take (`odoo_daemon` on, the declaration stored). No code. The guide already says to (`odoo.md:107`).
2. A generic `prepare` field in `hooks.endpoints`: a code reference the parent calls once at start with no request and no config, whose result the child may adopt when its own key (docroot, packs, pack directories, OOM version, `Odoo.pm:1150-1153`) equals the prepared one. The Odoo extension supplies the function (`Lazysite::Odoo::Warm::prepare`, new), which builds a registry of OOM's shipped namespaces only. Core gains the field and the call; Odoo's side is in the extension.
3. `t/lint/272` gets one narrowed rule: the parent may run the declared prepare functions and nothing else, and what they return is classified like a file-scope variable (names and class names only).

Tests (proposed)
: `t/lint/272` extended: the prepared value holds no credential-shaped key and no per-request value, and a prepare function that reads config or a request fails the lint; `t/integration/325` extended: after signed-in requests the parent's memory still holds none of them, and a site with packs does not adopt the prepared registry; a unit test that a changed pack directory makes the parent restart.

# 6. What lazysite will not do

From the filing's "Not asked" (`SM1576...md:60-63`):

- Change oomd or boom. That side is odoo's; boom 0.64 has made its part.
- Keep any request's state in the parent between requests. SM1226's isolation stays: a fresh child per request, and nothing of one visitor reaches the next.

And, by this plan:

- No parent for plain CGI or for a pool without lazysited, started by anything but lazysited (question 2).
- No change to `t/lint/272` before the measurement shows the need and the owner rules.
- No Odoo name in core, per ruling 370.

# 7. Questions for the owner

1. **Dev server.** Should `--pool` start the warm-fork parents, with the default path left as one program per call? Recommended: yes. The default path stays the CGI's twin, and `--pool` is the production-like one.
2. **Pool without lazysited.** Should the pool's launcher start a parent itself? Recommended: no. Say it in `lazysite check` and the guide (step 4). Starting processes from the launcher widens what runs on a host that has chosen no daemon.
3. **A registry in the parent.** Rule now, or after the measurement? Recommended: after. Section 3.4 says it is safe in data; section 3.5 says it needs a change to a lint, and may save nothing if the shop's bindings take the stored-declaration path.
4. **The launcher in core.** Move the launch code to a generic core module (step 2)? Recommended: yes. It is the only way the dev server can start the parents without naming Odoo (ruling 370).
5. **The measurement.** odoo runs it on aidev-odoodev-1, in the order of section 4.2, with rows 1 and 2 first? Recommended: yes. Those two give the answer to the filing's first question, and they need no code from lazysite.

# 8. The owner's decisions

The owner took the recommendation on all five questions on 17 December 2026 ("go with your recommendations on all the plan questions"):

1. The dev server's `--pool` starts the warm-fork parents; the default path stays one program per call, the CGI's twin.
2. The pool's launcher does not start a parent itself when there is no lazysited; `lazysite check` and the guide say so (step 4).
3. A registry in the parent is ruled after the measurement, not now.
4. The launch code moves to a generic core module (step 2), so the dev server starts the parents without naming Odoo (ruling 370).
5. odoo runs the measurement on aidev-odoodev-1 in the order of section 4.2, rows 1 and 2 first.
