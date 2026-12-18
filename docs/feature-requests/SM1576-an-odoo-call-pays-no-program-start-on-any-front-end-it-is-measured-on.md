---
id: SM1576
title: "SM1576: an Odoo call pays no program start on any front end it is measured on"
subtitle: "BOOM Lab measured about 110 ms of engine start and 70-80 ms of OOM and registry set-up in every call to the Odoo endpoint, on lazysite's dev server. The warm fork of SM1226 removes the program start only behind a pool with lazysited, and the registry is built again in each forked child."
brand: plain
standard-margins: true
status: partial
raised: 2026-12-14
raised-by: "odoo, for BOOM Lab's shop latency list (14 December 2026); filed on the owner's instruction of 14 December 2026"
area: integrations
status-note: "BUILT: plan steps 1-4 (render split into oom-load and registry phases; core WarmFork::Launch; dev server --pool starts the warm parents; lazysite check line and guide table). NOT BUILT: step 5, a registry in the warm child; the plan rules it after the measurement, and the stored path builds none."
---

# What was measured

odoo's note of 14 December 2026 gives the medians of 25 calls each, from the access-log phases on lazysite's dev server (09/12, load 6.8–9.8):

```datatable
columns: Phase (ms) | token fetch | categories | catalogue | product
---
engine start and modules (load) | 110 | 110 | 111 | 111
identity | 6 | 6 | 6 | 6
render: OOM loaded, registry built | 9 | 77 | 81 | 77
the call to oomd, as lazysite times it | - | 167 | 582 | 584
oomd's own time for that read | - | 109 | 526 | 522
browser-side total | 184 | 424 | 848 | 836
```

In a fresh process, loading `Lazysite::Odoo` alone took 67–79 ms. odoo puts the saving from a process that stays loaded at about 250–300 ms per read, and 130–170 ms per token fetch (which a signed-in customer still pays after BOOM Lab's B3).

boom 0.64 has since taken about 25 ms off each oomd answer. The start-up rows are on lazysite's side and are unchanged.

# What lazysite already has

SM1226 made the Odoo endpoint warm-forked:
- **The parent.** `Lazysite::WarmFork` is a parent that has compiled `lazysite-odoo.pl` and the modules its endpoint declares to preload (`hooks.endpoints`, `preload`). It holds code only (`t/lint/272`).
- **The child.** For each request the parent forks a fresh child, which runs the endpoint as the CGI would. The `load` phase starts at the fork.

The parent runs only in these conditions (`Lazysite::Daemon::Service::OdooEndpoint::wanted`, `extensions/odoo/lib/Lazysite/Daemon/Service/OdooEndpoint.pm:76`):
- the daemon extension is enabled;
- the Odoo extension is enabled;
- the site runs behind a pool.

The pool's front door hands it the call (`_front_warm`, `lazysite-processor/front-door.pm`). In every other case the endpoint runs as a CGI, a fresh perl per call.

So the 110 ms `load` row above is the program start that a site gets without the warm fork. It may not be what a pool site with lazysited pays. That is not yet measured.

# What is asked

1. **Measure first, on the front ends a shop runs on.**
   - Use BOOM Lab's scripts (`docs/notes/shop-latency/run-endpoint-read.sh`, `run-endpoint-cold.sh` in BOOM Lab) on a pool site with lazysited and the warm fork running, and on the dev server.
   - Report each phase the same way, so a row says what the warm fork already removes.
2. **Wherever an Odoo call still pays a program start, it stops paying it, or the guide says how to avoid it.** Weigh in a plan:
   - whether the dev server (`tools/lazysite-server.pl`) and the split FastCGI templates reach the warm-fork parent;
   - what a CGI-only front end is told: the Odoo guide names the pool and lazysited as the way to get it.
3. **The 70–80 ms of OOM loading and registry building in each call is not paid per request**, if the measurement shows the warm child still pays it.
   - The parent may preload more code: `Lazysite::Odoo` and OOM's daemon client, through `preload`.
   - Whether a built registry, if it holds no visitor's data and no secret, may be held by the parent is a question for the plan. `t/lint/272`'s rule that the parent holds code only applies.
4. **Ruling 370.** What core gains is generic (the warm-fork parent, the pool's hand-off). What is specific to Odoo stays in the Odoo extension.

# Not asked

- Changing oomd or boom. That side is odoo's, and boom 0.64 has made its part.
- A parent that keeps any request's state between requests. SM1226's isolation stays: a fresh child per request, and nothing of one visitor reaches the next.

# Status

A candidate. No plan yet. odoo will remeasure on aidev-odoodev-1 once there is something to measure.
