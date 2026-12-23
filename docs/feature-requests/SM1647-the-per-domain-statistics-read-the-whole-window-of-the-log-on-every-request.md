---
id: SM1647
title: "SM1647: the per-domain statistics read the whole window of the log on every request"
subtitle: "The by_host summary decodes every line of the window's visitor log each time it is asked and keeps nothing; on a log of two million lines one request takes about 458 seconds."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - measured on the lab VM during SM1643: a 30-day window with by_host took 456 to 563 s on a 2,000,000-line log, before and after SM1643, which did not change this path. The request holds a worker for that time and no front end waits that long. Not specified or built."
raised: 2026-12-23
raised-by: "the lazysite dev agent, from the SM1643 measurement, 23 December 2026"
area: extensions
---

# What happens

`extensions/stats.pl` answers `--by-host` (the manager's per-domain figures) from `_by_host_summary` (`extensions/stats.pl:3156`). It opens every first-party log file of the window, decodes every line as JSON, and counts requests and visitor-days per serving domain. Nothing is kept: the next request does all of it again.

The same shape serves a request for one domain's own breakdown (`--host`), which builds a throwaway cache from the raw log (`extensions/stats.pl:3140`, `ephemeral => 1`).

# What was measured

On the lab VM (4 vCPU), a site with a visitor log of 2,000,000 lines over 30 days, one request for the 30-day window with by_host:

- main at 1d513962e: 563 s.
- the SM1643 branch at 50d682cf5: 456 s; at 117ba5588: 458.66 s.

SM1643 bounded every other statistics request on that log to under 7 s. It did not change this path, and its filing says so.

# Why it matters

- The request runs inside a request worker for its whole length. A front end gives up long before (the tester's report that led to SM1643 was a 504), so the worker goes on working for an answer nobody receives.
- A manager page that asks for the per-domain figures on a large multi-domain site cannot be shown at all.

# What is asked

1. The per-domain counts kept as the log is read, with the rest of the export cache: requests and visitor-days per serving domain per day, so a by_host answer is a sum over days already counted. The visitor-day count needs the per-day visitor sets per domain, or a count taken when a day closes.
2. The one-domain breakdown (`--host`) bounded the same way, or given a budget and a partial answer as the scan has (SM1618).
3. A budget for both in the scale budgets, on the 2,000,000-line fixture.

# Open points

- Whether a per-domain set of visitors per day is kept (exact, and larger on a site with many domains) or the visitor-days are counted once at the day's close (smaller, and fixed after that).
- What a site with aliases added later shows for the days before: the serving domain is decided at read time from the present alias list.

# Not checked

- The time on a site with one domain only; the measurement had two.
- Memory during the request.
