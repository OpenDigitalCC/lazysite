---
id: SM1522
title: "SM1522: a stale registry request can serve the rebuild it started"
subtitle: "The request starts the detached rebuild and only then opens the file, so on a small site the rebuild can rename its result into place first; t/unit/processor/141 fails about one run in ten."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-29
raised-by: "the developer agent, from the 0.17.8 gate on main 82d03a30f"
area: tests
status-note: "SHIPPED (PENDING), n906: R1 built. _serve_registry opens the stale file before it schedules the rebuild and reads the body from that handle. t/unit/processor/264 makes the rebuild win every time and fails on the old code."
---

# What was seen

The 0.17.8 gate on main 82d03a30f failed one test,
`t/unit/processor/141-a-stale-registry-is-served-and-rebuilt-afterwards.t`, on its first two
assertions: the request for `/sitemap.xml` answered the rebuilt `<urlset>` and not the stale
`OLD-REGISTRY` the test had planted. The same tree's test passed in the batch suite. Run alone ten
times from the main checkout, it failed once.

# Why

`_serve_registry` (`lazysite-processor/registries.pm`) handles an existing stale registry in this
order:

1. `_schedule_registry_rebuild($path)` forks. The child forks a grandchild and exits, and the
   request returns at once. The grandchild runs `update_registries`, which writes the new file
   beside the old one and renames it into place.
2. Then the request opens `$path` and sends what it reads.

On the test's two-page site the grandchild's rebuild takes a few milliseconds. When it renames
before step 2's open, the request reads the new file. Nothing was rebuilt inside the request,
and the visitor got a newer sitemap than promised, which harms nobody. But the test asserts
"served as it is", so it fails.

The race predates 0.17.8 (SM1152). The 0.17.8 batch changed nothing in registries.

# Proposed fix

In `_serve_registry`, open the existing file before scheduling the rebuild and read from that
handle. A rename replaces the directory entry, not the open inode, so the request always sends
the registry it found. That is what SM1152 says it does. A missing registry is still built in
the request, as now.

This is a runtime change: it needs a SECURITY entry (no ADR 0007 trigger expected: what is
served is the file that was already there) and a CHANGELOG line. The proof that it fails on the
old code is a variant of 141's first case run 50 times, which fails at least once on the old
code and never on the new.
