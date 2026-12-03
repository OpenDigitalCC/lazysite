---
title: "Notice to projects: every site's pool now has CPU, memory and priority limits"
subtitle: "Low defaults, no swap, and the site says when it meets one. Ask for a raise and it is raised."
brand: plain
standard-margins: true
---

# What changes

From the release that carries n972, a lazysite site's FastCGI pool runs with three limits unless its pool conf
says otherwise. They keep a shop's cached pages ahead of an operator's work when the host is busy. Being wrong
about a value is affordable, so they start low, and they are raised when a project finds one a problem.

| Limit | Default | What it is |
|---|---|---|
| CPU | `100%` (`CPU_QUOTA`) | at most one CPU's worth across the pool's manager and its workers |
| Memory | `768M` (`MEMORY_MAX`) | the most memory the pool may use, with no swap |
| Priority | `10` (`RELAY_NICE`) | the nice value of the work of a relayed request (a form, the manager, MCP, DAV, a signed-in page); the workers that answer cached pages are not lowered |

A site gets these at its next deploy or rollout. The deploy prints one line naming the three values.

# No swap

A site is never pushed into swap or disk I/O by a limit. The kernel starts reclaiming the pool's cache at 90%
of the memory limit. If the pool still reaches the limit, the kernel kills it and the service restarts it
within a couple of seconds. A restart is what a site meets at the limit, not a slow-down.

# What a site sees when it meets a limit

`lazysite check` on the host has a `pool limits:` line. It reads the pool's own counters (they count from the
last time the pool started, and the check never resets them):

- Nothing met: an ok line with the values in force, the peak memory and how often the CPU was held back.
- The pool was killed at its memory limit, or reached the hard limit: a WARN with the count, naming
  `MEMORY_MAX`.
- The CPU was held back in more than 5% of scheduler periods: a WARN naming `CPU_QUOTA`.
- The numbers could not be read (the pool is stopped, or the host has no cgroup files): the line says so and
  claims nothing either way.

# How to ask for a raise

Tell the platform which site and which line the check printed (copy it), and what the site was doing at the
time. The operator raises the key in that site's pool conf (for example `MEMORY_MAX=1536M`, or `CPU_QUOTA=200%`)
and deploys the site again; the new value applies when the pool restarts, which the deploy does. A limit can be
turned off for one site with `off` (`CPU_QUOTA=off`), and that is also for the operator to decide on request.

The values are meant to come from what sites actually meet, so a request with the check's line in it is the
most useful thing to send.

# In the shared container

The container has no systemd, so CPU and memory limits do not apply there and nothing is warned about by
default. Only the priority default (`10`) applies.
