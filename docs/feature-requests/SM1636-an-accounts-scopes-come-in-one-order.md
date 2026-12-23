---
id: SM1636
title: "SM1636: an account's scopes come in one order"
subtitle: "An account that reaches several domains got its scope list in the order of a hash's keys, which differs from one process to the next. The set was right every time; the order was not the same twice."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - an account reaching several domains got its scopes in hash-key order, different in each process. The resolver (Lazysite::Auth::DomainAccess) and the processor's copy now sort the hosts, so the list is the same everywhere. The set of scopes is unchanged. t/unit/lib/1636."
raised: 2026-12-23
raised-by: "lazysite developer agent, from the build of SM1628"
area: access
---

# What happened

`Lazysite::Auth::DomainAccess::_effective_hosts` built an account's list of domains with `keys %allowed` (or `keys %locked` for a pinned account), and `effective_scopes` turned that list into the account's scopes in the same order. Perl gives a hash's keys in an order that changes from one process to the next. The processor's own copy of the resolver (`_domain_eff` in `lazysite-processor/acl.pm`) did the same.

So an account granted two or more domains with content roots of their own got the same scopes every time, in a different order in different processes.

It was found while building SM1628: the test that compares each row of the Users page with `settings-get` for the same account could not compare an account in two domains as the answers stand, because the two answers come from two processes. That test's fixture keeps to one domain for an account.

# What it meant

- The set of scopes was the same every time; only the order moved. Whether any reader acts on the order was not surveyed; the readers met in this work test membership.
- An answer that carries the list (`settings-get`, a row of the Users page) could show it in a different order on each request.
- Two answers for one account could not be compared without sorting first. The existing tests of the resolver all sort before they compare.

# What was changed

Both places sort the hosts before the scopes are made from them. The scopes therefore come in the order of their domains' host names, the primary first when it is a scope. Nothing else is changed: the same hosts, the same scopes, the same count.

# Test

`t/unit/lib/1636`: twelve separate processes, each with its own hash seed, are asked for the scopes of an account granted eight domains, and of one pinned to eight; every process gives the same list. The processor's copy is checked to order its hosts the same way.
