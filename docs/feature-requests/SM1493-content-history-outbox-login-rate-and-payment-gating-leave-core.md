---
id: SM1493
title: "SM1493: content-history, the outbox, login-rate and payment gating leave core"
subtitle: "Four more extension features move out of core, each through an existing or new hook; payment gating needs a gate hook and an ADR 0007 assessment."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n875 survey, filed by the release manager's ruling 289"
area: extensions
status-note: "CANDIDATE, filed 2026-11-27 (ruling 289). Nothing built. Payment gating needs an ADR 0007 assessment."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (the n875 survey; ruling 289). This is
step 13: four moves, each its own slice of size S to M.

# What is in core today

- Content-history (git): `lib/Lazysite/Git.pm` (755 lines), called through an inline "enabled?" check
  by `lazysite-dav.pl`, `Lifecycle.pm`, `Manager/{Backups,Common,Files,Nav,PageCopy,SiteBackup,Upload}.pm`,
  `PageCopy.pm` and `ProtectedHistory.pm` (265 lines). The extensions are `content-history.pl` (240)
  and `git-sync.pl` (808).
- The outbox: `lib/Lazysite/Outbox.pm` (1,666 lines), the notify handler's engine; callers are
  `Notify.pm`, `Handlers.pm`, `FormMail.pm`, `Daemon/Jobs.pm`, `Manager/AuditTrail.pm`,
  `lazysite-manager-api.pl` and `lazysite-mcp.pl`. The bell store stays core (SM113, SM1363).
- Login-rate: `lib/Lazysite/Auth/LoginRate.pm` (169 lines), called by `lazysite-auth.pl`,
  `Auth/AddressScope.pm` and `Manager/Account.pm`; the extension is `login-rate-limit.pl` (57).
- Payment gating: `lazysite-processor/gates.pm:187-242` (`peek_payment`, `check_payment` and the
  `payment_*` front-matter keys), `lib/Lazysite/Validate.pm:227-233` and `345`,
  `lazysite-processor/sources.pm:1379` and `1404`, the `%PAYMENT_CONTEXT` of `render.pm`,
  `lib/Lazysite/FrontDoor.pm:98` and `install.pl:2588`: about 120 lines of x402 page gating that
  the payments family owns and the gate chain carries.

# What moves

Each into its extension's payload, through an existing hook where one fits and a new one where it does
not. Payment gating gets a gate hook: the gate chain calls an enabled extension's gate on a page that
declares `payment:`.

# What core keeps

The access gates themselves, sign-in and sessions, the bell store, and the callers' hook points.
Statistics' analyse action and connectors are named in the survey's step 13 and are not filed here;
each is filed when it is ruled on.

# Guard tests

Each slice names its own: `t/unit` and the manager tests for git and the outbox, the sign-in tests for
login-rate, the payment tests for gating; a lint of the kind of lint 335 for each module.

# Size, order and dependencies

Size S to M each. After SM1487 (the outbox's job) and SM1488 where a store is declared. Content-history
needs no new hook.

# ADR 0007

Payment gating needs an assessment. It sits in the gate chain beside sign-in and decides whether a
visitor reaches a page, so its move is assessed for a new external interface and a new
authentication path before it is built; the register entry is drafted with that slice. The other three
moves are assessed in their own slices and expected to carry no trigger.
