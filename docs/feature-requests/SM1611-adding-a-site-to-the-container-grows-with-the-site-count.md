---
id: SM1611
title: "SM1611: adding a site to the container takes about 0.1 s longer for every site already listed"
subtitle: "In the 1000-site scale run on 0.17.18, `lazysite-sites add` took 8.84 s for the 10th site and 16.13 s for the 80th. On a straight line the 1000th takes about 108 s and 1000 adds about 16 hours."
brand: plain
standard-margins: true
status: partial
raised: 2026-12-20
raised-by: "the lazysite testing agent, gate 2 part A scale run, lab machine lazysite-dev-1, 20 December 2026"
area: container
status-note: "PARTIALLY SHIPPED (next release): the reconcile an add triggers no longer rewrites every idle site's server block, nor forks cat, cut or basename per listed site; an add does its own site's work and at most two nginx reloads (t/tools/1034, counted calls, 8 sites). Not done: the timing at 10 and 100 sites (item 1) and the scale run's numbers again (item 3), the testing agent's."
---

# What happens

The shipped Dockerfile and `compose.yaml` of 0.17.18, `LAZYSITE_WORKERS=1`, `LAZYSITE_IDLE_SECONDS=120`, on a 4-vCPU, 8 GiB machine. Sites added one at a time with `docker compose exec -T lazysite lazysite-sites add NAME NAME.scale.test`, each timed from outside; every add returned 0 and nothing else loaded the machine.

| Site | Seconds |
| --- | --- |
| 10th | 8.84 |
| 20th | 9.32 |
| 30th | 11.43 |
| 40th | 12.76 |
| 50th | 13.13 |
| 60th | 14.11 |
| 70th | 14.02 |
| 80th | 16.13 |

The plan's budget was 8.6 s an add, and the 1000th within 25 % of the 10th; the 80th is 82 % above the 10th. The growth is close to 0.1 s for each site already listed. The projection to 1000 is the testing agent's and unproven; the run continues and will give the real curve.

The add appends one line to `sites.conf` and signals the supervisor (SIGHUP re-reads `sites.conf`, `installers/docker/entrypoint.sh`), then waits for the site's state. Where the time goes inside the supervisor has not been measured.

# What is asked

1. Measure where an add's time goes at 10 and at 100 sites (the re-read of `sites.conf`, any per-listed-site work on a HUP, the nginx configuration written and reloaded for every site, the liveness wait), and say which part grows with the count.
2. Make the add's cost independent of the number of sites already listed, or say why a part cannot be and bound it.
3. A test that the work done for one add (files written, per-site steps run, reloads sent) does not grow with the site count; and the scale run's numbers again after the fix.

# Order

Before gate 3 part A can finish in a working day; a container host with many sites pays it on every add.
