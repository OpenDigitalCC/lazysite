---
id: SM1631
title: "SM1631: a site has three public faces: web, world and machine"
subtitle: "A site or app shows itself to people as web pages or as a 3D place, and to computers over MCP and the like. The wallboard suite being built on BOOM is the first 3D face and should become lazysite's."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE, RULED - the owner's framing of 22 December 2026 with the dev agent's six recommendations, all accepted by the owner on 23 December 2026. Next: the world-contract spec written with the visualiser agent; the public machine face is SM1639; the world extension after refactor phase 1."
raised: 2026-12-22
raised-by: "the owner, 22 December 2026"
area: architecture
---

# What the owner said

Websites and apps can have two categories of interface on their public face: computer and human. The human one has two options, web and a 3D or virtual world. The computer one is for MCP, "muse" and other AI. The Odoo visualiser is doing work here, for the Odoo work on BOOM, and that should become lazysite.

"muse" is Meta's AI assistant (the owner, the same day). It has no connector a site installs: it reads the public web through Meta's crawlers, so for it the machine face is what a site publishes for any reader (the registries, JSON-LD, robots.txt).

The owner also directed, the same day, that the implementations are for the sites: the dev agent checks what the product requires and files the detail to the sites agent. That note is in the sites inbox (22 December 2026): the machine face to implement now with what the product gives, one pilot world on the edge site to the suite's five-part shape, and findings back to the dev inbox as the source of the product filings.

# What exists today

Web
: lazysite's pages, layouts and themes, and the apps an extension serves through the pool.

Machine
: The MCP connector, the token control API and WebDAV (`docs/reference/capability-map.md`). They are for accounts that hold a capability: they manage a site. SM1578 (planned) lets an approved person's AI fill in a form a site declares. What an unknown visitor's AI can ask of a site is not set out as a face of its own.

World
: Nothing in lazysite. In BOOM Lab, `apps/oom-wallboard` is a lazysite app that shows a warehouse as a 2D board and as a 3D place (three.js r187, vendored, loaded on the first 3D open), live or replayed. The suite concept (`docs/notes/suite-concept.md` there) makes every room of five parts: plan, items, movements, the read from Odoo, and a replay object. One player, one clock and one period picker serve every room. The visualiser agent owns that work since 20 December 2026; its shared parts are not built yet and wall-7 waits for them.

# Recommendations

1. **One site, three faces, one source.** Web, world and machine are three ways of showing the same declared things (pages, data, forms, products, movements), under the same accounts and capabilities. A face is never a second copy of the data, and a permission is decided once for all three.
2. **World is an extension, with the engine vendored.** Core gains nothing that names it (ruling 370), the render path stays free of it (ADR 0001), nothing loads from a CDN, and the 3D engine loads only when a visitor opens a world. A site with no world pays nothing.
3. **Move the generic parts, leave the Odoo parts.** Four of the suite's five parts are not about Odoo: the plan, items, movements and the replay object, with the player, clock and period picker that work on them. Those become the lazysite world extension. The fifth, the pack that reads Odoo, stays with BOOM and the odoo extension, as one source among others. A lazysite site could then show a world from its own data tables, forms or shop.
4. **Agree the contract now, move the code after refactor phase 1.** The visualiser is about to build the shared parts. If the shapes of a plan, a movement and a replay object are agreed with lazysite first, it builds them once, in BOOM Lab, to that contract. The code moves when lazysite's phase 1 (the manifest schema and its tools) has landed, so the extension is declared in the new form and not converted later. With no freeze, it lands on edge; stable follows refactor phase 5 as ruled.
5. **Nothing exists in one face only.** Every world has a web equivalent (the wallboard already has its 2D board, which is also the fallback for a small device) and a machine equivalent (the same state and movements, readable over MCP by an account allowed to see them). This keeps a world reachable by people who cannot use 3D and by the AI the owner names.
6. **Give the machine face a public side, as its own item.** Today's machine interfaces manage a site. The public equivalent of a page is a read-only description a visitor's AI can ask for: what the site is, what it offers, what it can be asked to do (SM1578's forms are the first act). It should be declared by the same registry the web face uses, and filed separately once the model in point 1 is ruled.

# What is asked

Rulings on points 1 to 6. Then, in this order:

- a short spec of the world contract (plan, items, movements, replay object, and how a source supplies them), written with the visualiser agent;
- a filing for the public machine face;
- the world extension itself, after refactor phase 1.

# Ruled

The owner accepted all six recommendations on 23 December 2026 (asked as one question, answered "Accept all six").

One statement above is corrected by the owner the same day: Muse does have a connector programme, in preview. See SM1639, which carries the correction and the public machine face.

# Not asked

- No change to the visualiser's current work or its ownership.
- No 3D in core, and no work on the world extension before the contract is agreed.
- No virtual-world features beyond what the suite needs (avatars, shared presence, headsets): to be raised if wanted.
