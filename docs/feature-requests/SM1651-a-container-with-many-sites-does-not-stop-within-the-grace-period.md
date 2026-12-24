---
id: SM1651
title: "SM1651: a container with many sites does not stop within the grace period"
subtitle: "In the lab test of 0.17.21 a container with 301 sites took 31 s to stop and exited 137: the stop ran past the 30 s grace period and the container was killed."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - seen once by the testing agent on 0.17.21 (23 December 2026): 301 sites, 31 s to stop, exit 137. Not reproduced by the dev agent, the cause is not known, and what was running when the kill came was not recorded. Not specified or built."
raised: 2026-12-23
raised-by: "the lazysite testing agent, lab test of 0.17.21, 23 December 2026"
area: container
---

# What was seen

In the lab test of 0.17.21 a second compose project with 301 sites listed was stopped. The stop took 31 s and the container exited 137. The tester reports a grace period of 30 s between the stop signal and the kill, so the container was killed while still shutting down.

It was seen once. The 387-site project of the same test was not reported either way.

# Why it matters

- A killed container has not finished what it was doing. Whether anything in flight can be left half written (a backup, a pool start, a settings write) is not known.
- An operator sees exit 137 and cannot tell an orderly stop from a kill.

# What is asked

1. Find what the container does between the stop signal and its exit, and what takes the time at 300 sites and more (per-site pool stops in sequence is the first thing to look at; it was not checked).
2. A stop that ends inside the grace period at the site counts the scale budgets cover, or a documented `stop_grace_period` in the shipped compose file if the work cannot be made shorter, with the reason.
3. A row in the container scale budgets for the stop.

# Not checked

- The cause. Nothing here was measured by the dev agent.
- Whether anything was left half written by the kill.
