---
id: SM1645
title: "SM1645: a site sets its position on AI readers, and robots.txt follows"
subtitle: "A robots management extension: each site chooses whether training crawlers and agent fetchers may read it, and the engine writes robots.txt from that choice and a maintained list of crawler names."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE, RULED - the owner's ruling on AI readers, relayed by the sites agent and confirmed by the owner to the dev agent on 23 December 2026. Per site: training crawlers and agent fetchers each allowed or blocked; default block training, allow agents, with guidance for agents. The five open points are ruled as recommended. Specified on 24 December 2026, with four points for the owner. Not built."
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

- For the filing as first written, no vendor's crawler documentation was read. The specification below rests on a reading of ten vendors' own pages on 24 December 2026.

# Specification

Written by the dev agent on 24 December 2026 from the ruling above, a reading of the extension mechanism on main, and the vendors' pages. Not built.

## The unit

- `extensions/robots.pl`, id `robots`, with `contract => 1`: off until an operator enables it, and off it does nothing.
- Its code is `extensions/robots/lib/Lazysite/Robots.pm`. The crawler list is a Perl module beside it, `Lazysite/Robots/Crawlers.pm`: the install rules classify `<id>/lib/*.pm` and have no rule for a data file, so a module adds nothing to the packaging.
- `owns.storage` is `lazysite/robots/`. Core is not changed: no new hook kind, no new `owns` key.
- The files it writes are outside its storage: `robots.txt` in each content root. `owns.storage` cannot name a docroot path, so the description says it in words, as the git-sync extension's does.

## The setting

- Stored in `lazysite/robots/robots.conf` (`config_file`), two keys of type `boolean`, drawn as checkboxes by the existing extension settings page:
  - `allow_training`, default `false`;
  - `allow_agents`, default `true`.
- One position for the site. Every content root of the site gets the same written lines (the list of roots is `Lazysite::Manager::Files::registry_roots`).
- The settings page carries one note: the setting governs `robots.txt` only, `robots.txt` is a request, and several vendors say their agent fetcher may not follow it.

## The written file

- The extension owns one marked block, from a `# BEGIN lazysite robots` line to a `# END lazysite robots` line. Every line outside the block is the operator's, and is never changed.
- For a blocked class the block holds one group: a `User-agent:` line for each name of that class, then `Disallow: /`.
- For an allowed class the block holds a comment naming the class and nothing else. No `Allow:` is written, so a rule of the operator's own for all crawlers still governs those names.
- Guidance: a `Sitemap:` line with the site's address when the site has a sitemap, and a comment line naming `/llms.txt` when `llms_txt` is on. How to tell whether a site answers `/.well-known/ai-partner` was not checked; the build finds out and adds that line on the same condition, or leaves it out and says so.
- The block names the release of the list it was written from.
- The file is written to a temporary name in the same directory and renamed.

## Actions

- `write` (`on_enable` and `on_save`): writes the block in each content root.
  - A file with the block: the block is replaced, the rest kept.
  - No file: a file holding the block is created.
  - A file without the block (hand-written): left alone, and the answer says so for that root.
- `status` (`read => 1`): for each root, whether the file is absent, written, out of date against the setting, or hand-written; for a hand-written file, the lines that would be added.
- `adopt`, with `choices`: `add` puts the block at the end of the hand-written file and keeps its lines; `replace` writes a file holding only the block; `leave` records that this root is the operator's and `write` skips it without remark.
- `on_disable`: removes the block from each file and deletes a file left empty. The operator's lines stay.
- All of these need `manage_config`, as every extension action does.

## The list

Each entry holds the name as the vendor writes it, the vendor, the class, the address of the vendor's page and the date it was read. A test refuses an entry missing any of the five. The list changes only with a release.

Training (blocked by default):

- `GPTBot` (OpenAI), `ClaudeBot` (Anthropic), `MistralAI-Training` (Mistral).
- `Google-Extended` (Google) and `Applebot-Extended` (Apple): each vendor describes the name as a control for training use, with no crawler of its own. `Applebot` itself serves search and training; Apple gives `Applebot-Extended` as the training opt-out, so `Applebot` is not listed.
- `meta-externalagent` (Meta) and `Amazonbot` (Amazon): each vendor's page names training among the uses of the one name, so by the ruled stricter choice they follow the training setting.

Agents (allowed by default):

- `ChatGPT-User` (OpenAI), `Claude-User` (Anthropic), `Google-Agent` (Google), `Perplexity-User` (Perplexity), `meta-externalfetcher` (Meta), `Amzn-User` (Amazon), `MistralAI-User` (Mistral).
- OpenAI, Google, Perplexity, Meta and Amazon each say their agent fetcher may not follow `robots.txt`.

Not listed:

- Advertising checkers (`OAI-AdsBot`, `meta-externalads`), link previews (`facebookexternalhit`), `GoogleOther` and `Google-CloudVertexBot`: none is described by its vendor as training or as fetching for a person's request.
- ByteDance, Cohere and Microsoft: no vendor page was read, so no name is given.

## Checks and documents

- Tests, as a new numbered file under `t/unit/` for the extension: the default file; each of the four settings; an operator's lines before and after the block survive a write; a hand-written file is not changed by enable or save; each `adopt` choice; disable removes only the block; two content roots; a name with a line break or a `#` cannot enter the list; the file is replaced by rename.
- `docs/FEATURES.md` gains a section; the manual gains a page for the extension.
- A document defect found while reading: `starter/lazysite/templates/docs/ai-briefing-publishing.md` says `regenerate-registries` clears `robots.txt`. The code clears only the cached registries built from templates and never deletes a file in the docroot. The build corrects the sentence.

## Points for the owner

1. AI search indexers are a third class the ruling does not name: `OAI-SearchBot`, `Claude-SearchBot`, `PerplexityBot`, `meta-webindexer`, `Amzn-SearchBot`, `MistralAI-Index`, `DuckAssistBot`. Perplexity, Amazon and DuckDuckGo say on the page that the name is not used for training. The dev agent recommends a third setting, `allow_search`, default `true`.
2. `CCBot` (Common Crawl): its page describes an open repository of crawl data and does not mention training. The dev agent recommends listing it under training, as the stricter reading of an unstated use.
3. One position for the whole site, or one for each domain of a site with several. The dev agent recommends one for the site now.
4. ByteDance, Cohere and Microsoft stay out until someone reads their pages. Google's page says it intends to support a `__usage_ai-training` name in early 2027; that is for a later release of the list.
