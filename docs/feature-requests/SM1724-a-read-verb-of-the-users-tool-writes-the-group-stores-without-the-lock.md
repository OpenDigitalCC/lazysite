---
id: SM1724
title: "SM1724: a read verb of the users tool writes the group stores without the lock"
subtitle: "Verbs that only read, such as the user list and a credential check, can reach a migration that rewrites the group stores, and they take no store lock. Found by reading while building SM1699; no lost write has been shown."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - found by reading the code while building SM1699, 31 December 2026. SM1699 puts every writer of the account settings store under the store lock; the group stores are outside it. No lost write has been reproduced. Nothing is built."
raised: 2026-12-31
raised-by: "the developer agent, from the SM1699 build, 31 December 2026"
area: accounts
---

# What was found

SM1699 makes every writer of the account settings store take the store lock across its read and its write. While doing that, its builder read `tools/lazysite-users.pl` and reported that the group stores are written, through `write_groups` and `write_group_settings`, from verbs that only read, and that those verbs hold no lock when they do. The finding is by reading. I did not repeat the reading and no lost write has been reproduced.

The verbs named: `users-detail`, `group-settings-get`, `users-page`, `settings-get` and `partner-caps` (through `effective_settings`), `keys-list`, `verify-credential`, `permissions-grid` and `capability-holders`. The writes they can reach are migrations of an older stored form, made the first time a store in that form is read.

# Why it matters

Two requests that each read a store in the older form and write it back can interleave with a real change made between them, and the later write then puts the older content back. SM1699's second verifier showed that kind of loss on the settings store on main (15 of 200 approvals lost against concurrent last-used records) before the lock was added there. Whether the group stores can lose a change the same way depends on how often the migrations fire, which is unread.

# What is proposed

1. Each migration write of a group store takes the store lock across its read and its write, as SM1699 does for the settings store, and re-reads under the lock before writing.
2. A read verb never waits without bound on that lock: if it cannot have it shortly, it answers from what it read and leaves the migration to a later request, as SM1699 does for the last-used record.
3. A test that drives a real change between a read verb's read and its migration write, and shows the change kept.

# What I did not check

Whether each named verb reaches a write on a store already in the current form (if not, the exposure ends after the first read of each store). Whether `lazysite check` or the upgrade already migrates these stores, which would make the request-time migration removable.

# Points for the owner to rule

None are put here.

# Related

SM1699 (the settings store under its lock). Its filing also names `install.pl --restore-full`, which extracts over the stores without the lock.
