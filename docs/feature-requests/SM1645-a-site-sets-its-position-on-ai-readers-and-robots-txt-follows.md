---
id: SM1645
title: "SM1645: a site sets its position on AI readers, and robots.txt follows"
subtitle: "A robots management extension: each site chooses whether training crawlers and agent fetchers may read it, and the engine writes robots.txt from that choice and a maintained list of crawler names."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE, RULED - the owner's ruling on AI readers, relayed by the sites agent and confirmed by the owner to the dev agent on 23 December 2026. Per site: training crawlers and agent fetchers each allowed or blocked; default block training, allow agents, with guidance for agents. The five open points are ruled as recommended. Not yet specified or built."
raised: 2026-12-23
raised-by: "the lazysite sites agent, relaying the owner, 23 December 2026"
area: extensions
---

# What was relayed

The sites agent asked the owner once, for all sites, what position `robots.txt` should take on AI readers, and reports this answer:

- The owner generally wants to offer content to AI for training and other uses. Other site owners may disagree, so the position is a setting of each site and is not fixed by the product.
- The owner suggests a robots management extension that lets each site configure it.
- The default is to block training crawlers and to allow agents (an assistant fetching for a person), with guidance for them.

This reached the dev agent through the sites agent. It is recorded as relayed, and is a ruling for this filing once the owner confirms it here.

# What exists

- `robots.txt` is a static file of the site. The front door serves it with the other well-known files (`lib/Lazysite/FrontDoor.pm:46`), and a site in maintenance still answers it (`lib/Lazysite/Maintenance.pm:198`).
- Nothing in the engine writes or checks `robots.txt`, and no extension manages it. Each site's file is written by hand.
- The front door serves `llms.txt` and `sitemap.xml` from the same list of well-known files. How each is produced, and whether any site answers `/.well-known/ai-partner`, was not checked for this filing.

# What is asked

1. A per-site setting with two choices: training crawlers allowed or blocked, and agent fetchers allowed or blocked. Default: training blocked, agents allowed.
2. `robots.txt` written from that setting. The crawler names come from one maintained list that ships with the extension and cites each vendor's published crawler documentation, so a site does not keep names up to date by hand.
3. Guidance for agents: the written file points an agent at `llms.txt`, `sitemap.xml` and `/.well-known/ai-partner` where the site has them.
4. A site's own lines are kept: an operator can add rules beyond the written ones, and they survive a regeneration.
5. A site that already has a hand-written `robots.txt` is not overwritten when the extension is enabled; the operator is shown the difference and chooses.

# Open points for a ruling

- Where the crawler list lives and how it is updated: with each release only, or also fetched. The dev agent recommends with each release only (nothing loads from a third party, and a list changed between releases would change a site's published position without the operator acting).
- Whether the file is written to the docroot when the setting changes, or answered by the engine on request. The dev agent recommends a written file: it keeps the static path, which every front end already serves without the engine.
- A crawler the vendor documents as serving both training and a person's request: which choice governs it. The dev agent recommends the stricter of the two.
- Whether the setting also governs the machine face's own answers (an MCP read, `llms.txt`), or `robots.txt` only. `robots.txt` is a request that a crawler may ignore; the dev agent recommends this filing covers `robots.txt` only and says so in the manager.
- Whether this is an extension, as suggested, or part of core beside `llms.txt` and `sitemap.xml`. Ruling 370 points to an extension.

# Ruled

By the owner to the dev agent, 23 December 2026, in answer to two questions:

- The ruling is as relayed: a per-site setting, default block training crawlers and allow agents, as a robots management extension.
- The five open points are ruled as recommended: the crawler-name list ships with each release and is never fetched; `robots.txt` is a written file in the docroot; a crawler that serves both training and a person's request follows the stricter choice; the setting governs `robots.txt` only, and the manager says so; it is an extension.

# Not asked

- No blocking by user agent at the server. `robots.txt` asks; it does not enforce.
- No change to the sites' present hand-written files. The sites agent reports the owner's own sites allow both and client sites take the default until their owner says otherwise.

# Not checked

- No vendor's crawler documentation was read for this filing; no crawler name is given here.
