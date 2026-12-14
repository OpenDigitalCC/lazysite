---
id: SM1574
title: "SM1574: reset-groups clears the operators of a sysops group that has lost its flag"
subtitle: "reset-groups keeps the members of a group only while it carries the manager flag. A sysops group that has lost the flag is reset like any seeded group: its members are cleared and the flag is not put back, so the command an operator might reach for to repair the groups removes the operators."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-14
raised-by: "the owner, 14 December 2026, after a site's sysops group stopped granting the manager; reproduced on a scratch site"
area: auth
---

# What happens

`lazysite-users.pl reset-groups --apply` (SM644) restores every seeded group to its shipped rows, grants, nesting and membership. It keeps the members of a manager group, because "membership of the manager group is what identifies the administrators".

The manager group is found by its flag: `%is_manager` is the groups whose settings carry `manager` (`tools/lazysite-users.pl:6483`). A group in that set keeps its members and gets `manager = 1` back (`:6503`, `:6527`, `:6533`). Every other seeded group with members has them cleared.

So when `sysops` has lost its `manager` flag, `reset-groups` treats it as an ordinary seeded group. Reproduced on a scratch site on 14 December 2026:

1. `setup-sysop --user probe`: `sysops` holds `probe`, with `manager` 1 and `ui` 1.
2. Remove `manager` and `ui` from `sysops` in `groups-settings.json` (the state a real site was found in the same day).
3. `reset-groups --apply`: "Restored 30 seeded group(s). 0 operator group(s) untouched."
4. `sysops` has no members, and still has no `manager` flag (`ui` is back).

The dry run does list `sysops` under "membership to clear", so an operator who reads it is warned. But this is the state in which the operator is looking for a repair. `reset-groups` is the command that says it restores the groups, and here it takes away the operators instead.

# What is asked

1. **`reset-groups` never clears the members of the operator group, whether or not it still carries the flag.**
   - The seeded operator group is known by name (`sysops`, or the group `setup-sysop --group` made). Its members are kept and its `manager` flag is restored with its rows.
   - Weigh in a plan how the group is known when the flag is gone: its seeded name, a marker of its own beside `seeded`, or the label `setup-sysop` writes.
2. **The dry run says so** when the operator group lacks its flag: the flag will be put back and the members kept.
3. **A test that fails on the code as it is:** run the steps above and require the members kept and the flag restored.

# Not asked

- Changing what `reset-groups` does to the other seeded groups, or to operator-made groups.
- How the site lost the flag. That is SM1575.

# Status

A candidate. No plan yet.
