---
id: SM1614
title: "SM1614: the pool-limits check warns of CPU throttling a minute after the pool starts, and the docs name a cgroup path Hestia does not have"
subtitle: "Every rollout restarts the pool and clears rendered pages, so the first minute is busy; the check then reads that minute as a throttled pool. docs/OPERATOR.md gives a fixed cgroup path; on a Hestia host the instances sit under system-lazysite.slice."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-20
raised-by: "the sites agent, edge on 0.17.20, 20 December 2026"
area: installer
status-note: "SHIPPED (next release) - CPU throttling is judged only once the pool has been up THROTTLE_MIN_SECONDS (tools/pool-limits.defaults, default 300); under it the line says the pool is too new to judge, not a warning. OPERATOR.md gives systemctl show -p ControlGroup, no fixed path. Test: tools/1031."
---

# What happens

The 0.17.20 rollout's check on edge reported "the pool was CPU-throttled in 17 of 70 periods (24 %, over the 5 % threshold): raise CPU_QUOTA", then 18 of 75. The pool had started at 15:51:34; the counters start with the pool, so they covered about a minute in which the upgrade had just cleared the rendered pages and a crawl was running. Every rollout ends in this state, so the warning comes with every rollout and says nothing about the pool's normal load.

The sites agent's follow-up read of the counters failed because it used the fixed cgroup path `docs/OPERATOR.md` gives; that path does not exist on the Hestia host. `lazysite-check.pl` itself notes that instances sit under `system-lazysite.slice`.

# What is asked

1. The throttle finding needs a minimum time since the pool started (or compares two readings a known time apart, as the sites agent's script does) before it warns; under it, the check says the pool is too new to judge.
2. `docs/OPERATOR.md` gives the way to find the unit's cgroup (`systemctl show -p ControlGroup lazysite@DOMAIN`) instead of a fixed path.
3. Tests: a pool started seconds ago with throttled counters gets no warning; one up long enough does.

# Order

Small; before the next rollout.
