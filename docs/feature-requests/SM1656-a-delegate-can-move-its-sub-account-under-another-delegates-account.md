---
id: SM1656
title: "SM1656: a delegate can move its sub-account under another delegate's account"
subtitle: "Reassigning an account checks that the caller may manage the account being moved, and does not check the caller's standing over the new parent."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - ruled 24 December 2026: a delegate moves an account only under itself or an account it manages. cmd_account_reassign refuses any other parent, an unknown name in the same words; users-page answers move_under and the account page offers a delegate only those. Operator unchanged. Tests: t/unit/users/1656 (the door, the CLI) and 1653 (the page)."
raised: 2026-12-24
raised-by: "the independent reviewer of SM1653, through the lazysite dev agent, 24 December 2026"
area: accounts
---

# What happens

Two accounts, each holding `create_sub_users` and nothing more (delegates). The first creates a sub-account. As the first, through the manager's API:

    {"action":"account-reassign","username":"<the sub-account>","to":"<the second delegate>"}

The answer is `{"ok":true,"message":"Account reassigned"}`. Afterwards the sub-account's `managed_by` is the second delegate and its `created_by` is still the first.

Seen on main at 1d513962e and on the SM1653 branch; the behaviour is not new.

# The cause

`cmd_account_reassign` (`tools/lazysite-users.pl:2610`) authorises the caller against the account being moved (`_authorise_manage( $opt{actor}, $user, $all )`, line 2622), checks that the new parent exists and is not in the moved account's own sub-tree, and writes. Nothing asks whether the caller may place an account under that parent.

# Why it matters

- The second delegate gains an account in its tree that it did not make and was not asked about. What it can then do with it is whatever a delegate can do with a sub-account.
- The first delegate gives the account away by its own act. Whether it can take it back was not checked.
- Whether the moved account can end with wider scope than either delegate could have given it was not checked.

# What needs a ruling

Whether a delegate may reassign at all, and if so to where: only within its own sub-tree (itself and its descendants), or anywhere, as now. The dev agent recommends within its own sub-tree only; an operator or a `manage_users` holder keeps the present freedom.

# What is asked, if ruled as recommended

1. A delegate's reassign is refused unless the new parent is the delegate itself or one of its descendants.
2. The account page's "Move under" suggestions for a delegate offer only those accounts.
3. A test through the manager door for the three kinds of caller.

# Ruled and built

Ruled by the owner on 24 December 2026, as recommended: a delegate may move a sub-account only within its own sub-tree. The account moved is one it manages (as before) and the new parent is the delegate itself or an account it manages, at any depth. An operator may still move anything anywhere. "Make top level" stays operator-only.

- `cmd_account_reassign` (`tools/lazysite-users.pl`) asks `is_ancestor`, the answer `_authorise_manage` already gives for the account moved, of the new parent, BEFORE it asks whether the parent exists. The refusal, "You can move an account only under yourself or an account you manage", is the same for a parent outside the sub-tree and one that is no account, and names no account. An actor of `local` or none (the CLI on the host) is the operator.
- Doors: the manager API injects `actor` for a caller who is neither operator nor `manage_users` holder, so a delegate is confined; the CLI `account-reassign --actor U` passes it; the CLI with no `--actor` is the operator. No MCP tool or import calls it.
- The account page: `users-page` with `user` answers `move_under` ONLY to a confined caller, the one the manager door passes an `actor` for (exactly the condition `cmd_account_reassign` confines on; the door now passes it for `users-page` too): the caller and every account it manages, less the account moved and its own sub-tree. For any unconfined caller (the operator, an operator by the manager flag with no `manage_users`, a `manage_users` holder, `local`, the tool with no actor) the key is absent. The page offers `move_under` when the key is there and otherwise asks `list` on first focus, as before; it no longer uses `amOperator` for this, which is why an unconfined caller who is not in a `manage_users` group is not left with an empty select. This replaces the "every account name" a delegate was offered (SM1653).
- Tests: `t/unit/users/1656` through the manager door and the CLI; `t/unit/users/1653` for the options.

# From the independent review

The review found the server rule sound and one regression on the page (an unconfined caller who was not `amOperator` got an empty select), fixed as above. Found and left:

- For a confined caller, `users-page` answers `move_under: []` for an account that exists but that it does not manage, and omits the key for a name that does not exist. The same read already answers that account's row, so it shows nothing new.
- A `manage_users` holder or operator can send `actor` or `me` in the request body and it is believed. It can only confine that caller or act as another account, which such a caller may already do. A delegate's `actor` is always overwritten by the door, and `me` is not read for this.
- The "User not found" check for the account being moved runs before the confinement, as it did before this change.

Held by tests: a delegate cannot move an account under its own descendant, nor can an operator (the cycle check); a delegate sending `actor` or `me` is confined as itself; an empty or missing parent is refused (no sabotage turns that one red: the parent check, the existence check and the usage check each refuse it on their own).

# Not checked

- The scope a moved account ends with, and whether scope ceilings are re-applied on a move.
- The other account actions that take a second account as an argument (promote, parent on create).
