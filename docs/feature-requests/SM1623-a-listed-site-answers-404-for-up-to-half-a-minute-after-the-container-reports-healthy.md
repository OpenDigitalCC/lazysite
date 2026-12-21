---
id: SM1623
title: "SM1623: a listed site answers 404 for up to half a minute after the container reports healthy"
subtitle: "In the 387-site scale run on 0.17.18 the health location answered 204 within a second of the container coming up, and listed sites answered 404 for up to 28 s after that. The control that a passing health check means the listed sites are routed does not yet hold."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-21
raised-by: "the lazysite testing agent, gate 2 part A scale run, lab machine lazysite-dev-1, 21 December 2026"
area: container
status-note: "SHIPPED (next release) - the health location answers 503 until /run/lazysite/ready exists; the supervisor writes it once nginx reports a configuration generation written after every listed site's block (header X-Lazysite-Generation), and clears a stale one at start. A failing site is named and does not hold health. Test: tools/1035."
---

# What was observed

Build 0.17.18 (7d828a6), container, 387 sites listed in `sites.conf`, on lazysite-dev-1. Figures are the testing agent's, from its note of 21 December 2026.

| Case | Health | Requests that answered 404 |
| --- | --- | --- |
| `docker compose restart` under load | 204 at 07:53:20 UTC, 0.75 s after the restart returned | From then until 07:53:48: 1,212 requests to 139 of the 150 sites under load, 12 ms at the median, 38.5 ms at most. The first request after health was a 404 for 139 of the 150 sites. None after 07:53:48. |
| Container recreated, phase 4 | 0.66 s after `up` | One request to each of 150 sites in the next two seconds: 112 answered 404 in 3.5 ms at the median; 38 answered 200 after a start. |
| Container recreated, phase 5 | not stated | Seven requests in the first 25 s answered 404; none after. |

Evidence: `/srv/projects/lazysite/testing/tmp/scale/result-0.17.18/scale/`, `steady/requests.csv.gz` with `steady-marks.txt` (`healthy=1797839600`), `steady-warmup/requests.csv`, `turnover/requests.csv`.

# What it means for an operator

A health check that passes does not yet mean the listed sites are routed. A request in that window gets a 404 for a site that exists, where the idle design promises a start and a 200. A load balancer or a monitor that trusts the health location sends traffic in that window.

# The path between health and routing

Verified from the code (`installers/docker/entrypoint.sh`, main at 4264d9491):

- `vhost_default` (`:442-445`) writes the default server block: `location = /lazysite-health { return 204; }` and `location / { return 404; }`, with `X-Lazysite-Site-State: none`. It is written in `run_all` (`:1101`, call at `:1109`) before nginx starts.
- nginx is started in the background at `:1127-1128`. The image `HEALTHCHECK` (`installers/docker/Dockerfile:121`) and the `compose.yaml` healthcheck (`:60`) both ask `http://127.0.0.1:8080/lazysite-health`, so health answers as soon as nginx has loaded that block.
- `reconcile` is called straight after nginx starts (`:1130`). Each listed site gets its own server block only inside `reconcile` (`:947-1000`): in on-demand mode through `reconcile_idle` (`:833-848`), which calls `vhost_serve` (`:387-413`: a `sed` over the template, a `grep`, a `mv`), then touches guard and wake files and sets status. The loop runs one site at a time and the sites are read through `read_sites` (`:257-269`, one regex test per line).
- nginx is told to load the new blocks once, by `nginx_reload` at `:998`, after the loop over every listed site, and then `scan` runs. A host with no block yet reaches the default server, which answers 404 (`:444`).

So the code puts the health answer ahead of every per-site block, and the blocks arrive together at the end of one walk over the list. That the 404s seen are this default block is a reading of the code that the evidence does not yet confirm.

Not verified by me, the testing agent's reading: that the length of the gap follows the number of sites. It has not been measured at another count. The code above is per-site work followed by one reload, which would fit a gap that grows with the count; it would also fit a gap set mostly by the reload, and the evidence does not separate the two.

# Open questions

1. Which component answers the 404: the default block above (the `X-Lazysite-Site-State: none` header would say so), or something else, such as a site's own block before its socket is held. The requests files record status and time; whether they record headers is not checked.
2. Whether the gap grows with the site count: the same restart at 10, 100 and 387 sites, read as the time from health to the last 404.
3. How the 28 s divides between the walk over the list and the reload.

# Acceptance

One of these two holds, and the filing does not choose between them:

- Health does not answer 204 until every listed site is routed, so a container reported healthy has a block for each listed site; or
- A listed site that is not yet routed gets the idle-start path (a start and a 200 on its first request) and never a 404.

A test or a measured run shows it: after a restart with the listed sites under load, no request to a listed site answers 404 at or after the first 204 from health.

# 21 December: the gap at a second count

The testing agent measured the gap at a second count, with every site idle: `docker compose restart`, then from the moment health answered, 20 requests a second over the first 100 hosts for 90 s with a 1 s timeout. The gap is health to the last 404. For 100 sites, `sites.conf` was cut to its first 100 lines with the container stopped and put back after.

| Sites listed | Restart returned after | Health to the last 404 | 404 a second in the gap |
| --- | --- | --- | --- |
| 387 | 4.3 s | 22.2 s | 20 of 20 |
| 100 | 3.0 s | 4.9 s | 20 of 20 |

That is 0.057 s a site at 387 and 0.049 s a site at 100. Every request in the gap answered 404. This answers open question 2: the gap grows with the count. At that slope 1000 sites would be near a minute; that is an extrapolation, not a measurement. Open questions 1 and 3 stand. Evidence: `/srv/projects/lazysite/testing/tmp/scale/result-0.17.18-extra/scale/extra/`.
