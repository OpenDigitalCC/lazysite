---
id: SM1656
title: "SM1656: a delegate can move its sub-account under another delegate's account"
subtitle: "Reassigning an account checks that the caller may manage the account being moved, and does not check the caller's standing over the new parent."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - seen by the independent reviewer of SM1653 and reproduced by a probe through the manager door on main (24 December 2026): a delegate's account-reassign of its own sub-account to another delegate's account answers ok and the sub-account is then managed by the other. Not specified or built; needs a ruling on what a delegate may do."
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

# Not checked

- The scope a moved account ends with, and whether scope ceilings are re-applied on a move.
- The other account actions that take a second account as an argument (promote, parent on create).
