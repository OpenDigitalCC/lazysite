---
id: SM1497
title: "SM1497: the manager and control API do less per call"
subtitle: "A manager, control-API or MCP call no longer starts the users tool for an account's settings, encodes with a fast JSON backend where one is installed, and compiles a Manager module only when an action needs it."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-27
raised-by: "the n876 performance survey (SM1480), row 2, ruling 290"
area: performance
status-note: "SHIPPED (PENDING): settings-get and groups in-process behind a heal stamp, one JSON helper for the doors (Cpanel::JSON::XS, falling back to JSON::PP), Manager modules loaded lazily by the manager API and MCP. Wire held by t/integration/818."
---

# What was measured

n876 measured a manager API `whoami` at about 1.2 s of CPU: 8,536 `stat` calls (7,206 failing), three
`execve` (the third is `lazysite-users.pl --api`, started by `_user_caps` for the account's settings),
JSON::PP at 113 ms of statement time although JSON::XS is installed, and thirty Manager modules compiled
at start-up by `lazysite-manager-api.pl` whatever the action.

# What was built

1. **Settings in-process, with the healing kept.** `Manager::Common::users_api` answers `settings-get`
   and `groups` itself, through `Lazysite::Auth::Verify` (the library the tool answers with), and asks the
   tool for everything else. The tool heals the group store on every `settings-get` (SM645: a release's new
   roles, the manager group's top-up, the legacy conf key), and a read in `Verify` heals nothing (SM685
   recorded that narrowing and left it to the release manager). So the in-process answer is given only
   while a **heal stamp** is current: after an `--api` read verb the tool writes
   `lazysite/auth/groups-healed`, one line naming the capability list, the identity of the tool and of
   `.install-state.json` (both change at an upgrade) and of the files the heal reads and writes. Any change
   (an upgrade, a group edit, an extension's new capability, a hand edit) makes the next call ask the
   tool, which heals and stamps again. A missing, unreadable or stale stamp is "ask the tool". The CLI
   never stamps. `LAZYSITE_USERS_TOOL` (a test or an operator naming a tool) is always the tool's.
   The refusals and the answer shape are the tool's: `User 'x' not found`, `store_readable`.
2. **One JSON helper** (`Lazysite::Json`) for the doors. Encoding uses `Cpanel::JSON::XS` when it is
   installed and `JSON::PP` otherwise; **decoding stays JSON::PP**, because the backends disagree on
   exactly the bodies a door refuses by name (a lone surrogate, SM1031; a duplicated key; a byte-order
   mark). `JSON::XS` is not used: it types a number that was ever interpolated into a string as a string.
   Cpanel differs from JSON::PP on a whole-number float (`3.0` for `3`), infinity, and a code point it
   cannot write; a result carrying any of those is encoded again by JSON::PP, so the bytes are
   JSON::PP's. `LAZYSITE_JSON_PP=1` forces JSON::PP.
3. **Lazy loading** (`Lazysite::Manager::Lazy`): the manager API and MCP declare each Manager module's
   imported names; a name is a stub that requires the module on first call (a module's package also
   autoloads, so a fully-qualified call loads it too). Package variables the script set before the load
   are put back after it. `t/unit/manager/978` holds that every declared name is in its module and every
   fully-qualified call finds its function.
4. **`@INC` order**: see the status note below.

# What was not built, and why

- `partner-caps` (the OAuth path of MCP) still starts the tool: it stamps first use, a write.
- JSON decoding of the stores stays JSON::PP.
- `Lazysite::Handlers` and the Extensions modules are loaded lazily by the doors, not the engine.

# Held by

t/unit/lib/323 (the JSON helper against JSON::PP), t/unit/manager/978 (lazy loading),
t/unit/users/549 (in-process settings and the stamp), t/integration/818 (the wire: the same bytes through
the tool and in-process, JSON::PP and the default backend, and fewer programs started).
