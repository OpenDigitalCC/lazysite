---
id: SM1575
title: "SM1575: a site whose operators cannot reach the manager is not reported"
subtitle: "A site's sysops group was found holding neither the manager flag nor ui while ch-ui still granted ui, so its three operators were refused the manager interface. lazysite check counts any group that grants ui as a configured manager, so it reported nothing, and how the flag was lost is not known."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-14
raised-by: "the owner, 14 December 2026, on one of their sites"
area: auth
---

# What happens

On 14 December 2026 the operators of one site were refused the manager with "this account is not permitted to use the manager interface".

- **The groups:** `sysops` held the three operator accounts. `ch-ui` granted `ui` to content-editors, design-team, site-admins, user-managers and analysts, but not to `sysops`.
- **The fix:** `group-set sysops manager on` and `group-set sysops ui on` restored the manager. So `sysops` had lost both, while `setup-sysop` writes both and tops a manager group up with every capability (`Lazysite::Auth::Settings`, SM991).

## Why it went unreported

The manager door (`_is_manager`, `lazysite-processor/auth.pm`) admits an account whose groups grant `ui`. A site where no group grants `ui`, `manage_users` or `manager` is treated as unsecured (`_site_grants_manager`). Here `ch-ui` granted `ui`, so the site counted as secured, and the operators had no `ui`.

`lazysite check` section 7 (`tools/lazysite-check.pl`, "manager bootstrap") reads the same way. A "manager group" is any group granting `ui`, `manage_users` or `manager`. It then asks whether such a group has a member with a password. On this site that question passes through `ch-ui`'s nested groups, or would warn of an empty one, and says nothing of the operators. No line says that no group carries the `manager` flag, or that no account in the operator group can reach the manager.

## How the flag was lost

This is not known. The tool refuses to unflag or delete the last operator group, and `group-set ui off` has a last-manager guard (`tools/lazysite-users.pl:2203`). That leaves paths outside those guards to weigh:
- a restore or import of `groups-settings.json`;
- an upgrade's migration of the store;
- a hand edit;
- a save from the Groups page.

# What is asked

1. **`lazysite check` reports a site with no operator who can reach the manager.**
   - FAIL when no group carries the `manager` flag.
   - FAIL or WARN when the flagged group lacks `ui`, or has no member with a password.
   - Name the two `group-set` commands as the remedy.
2. **Find the path that lost the flag.**
   - Look at each writer of `groups-settings.json` for one that can drop `manager` or `ui` from the operator group without the last-operator guard: restore, import, migration and the Groups page save.
   - Each path found gets a test that fails on the old code.
3. **The refusal page says when the site has no operator who can reach the manager.** A signed-in member of a group that should carry the flag is told so, and given the command to run on the host. Today they are told to ask a sysop.

# Not asked

- Changing who may set the `manager` flag (`local` only).
- `reset-groups` clearing the operators in this state. That is SM1574.

# Status

A candidate. No plan yet.
