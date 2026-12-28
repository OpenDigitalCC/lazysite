---
id: SM1645
title: "SM1645: a site sets its position on AI readers, and robots.txt follows"
subtitle: "A robots management extension: each site chooses whether training crawlers and agent fetchers may read it, and the engine writes robots.txt from that choice and a maintained list of crawler names."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - the robots extension: allow_training (off), allow_search (on) and allow_agents (on) write one marked block into robots.txt of each content root; CCBot follows training. The Content-Signal line (point 5) always begins search=yes, then ai-input and ai-train from the settings. ByteDance, Cohere and Microsoft stay out. Tests: t/unit/extensions/1645."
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
5. Added 24 December 2026, after the build, from a note by the sites agent: a live site's hand-written `robots.txt` carries a `Content-Signal` line (`search=yes, ai-input=yes, ai-train=yes`), and the extension writes none. Whether the block should carry such a line, set from the same two settings. The dev agent has not read the proposal that defines the line and makes no recommendation yet; a hand-written line outside the block is kept as it is.

Ruled by the owner on 25 December 2026, asked point by point:

- Point 1: a third setting, `allow_search`, on by default ("Add allow_search, on").
- Point 2: `CCBot` follows training ("Training").
- Point 3: one position for the site ("One per site").
- Point 4: the pages of ByteDance, Cohere and Microsoft are read, then their names added ("Read them, then add").
- Point 5: the proposal that defines the `Content-Signal` line is read first, and the point comes back with a recommendation ("Read the proposal first").

Points 1 and 2 were built on 25 December 2026 (see "Built on 25 December 2026" below). The first build, of 24 December, had two settings, no search indexers and no `CCBot`.

## Built

Built on 24 December 2026 as the Specification says, with the four Points for the owner not ruled: two settings only, `CCBot` and every search indexer left out, one position for the site.

What was built:

- `extensions/robots.pl` (id `robots`, `contract => 1`) and its payload `extensions/robots/lib/Lazysite/Robots.pm` and `Lazysite/Robots/Crawlers.pm`; the directory entries in `dist/config/classification.json`; the manual page `/docs/robots`, a section in `docs/FEATURES.md`. Nothing under `lib/`, `lazysite-processor.pl`, `lazysite-auth.pl` or `tools/` changed. The mechanism did everything the Specification asks.
- The list has fourteen names, each with its vendor, class, the vendor's page and the date read. Two page addresses were written from the fetch agent's table with the part after `...` filled in as the vendor's own sibling page (Anthropic's article by its number, Google's `google-user-triggered-fetchers`); the table's entry for each was cut short.
- The classes are a table in `Crawlers.pm` (setting, default, label), and the list is entries naming a class: a third class is one more entry in each. A test shows it, and the descriptor must name the same settings as the table.
- Actions: `write` (the enable and save hooks), `status` (a read), `adopt` with `add`, `replace`, `leave` and `ask`, and `remove` (the disable hook, hidden). A hook is not gated by the manager, so `write` and `adopt` ask `lazysite.conf` whether the extension is on and do nothing while it is off; `status` answers while it is off. The manager runs `on_disable` after the entry has left the conf (`lib/Lazysite/Manager/Extensions.pm`, `action_extension_disable`), so `remove` is refused while the extension is on.
- How a choice is offered. `adopt` with no choice changes nothing and answers `needs_choice`, a `message` and one `conflicts` item for each undecided hand-written root (the root, why it counts as hand-written, what Add, Replace and Leave would do), because the settings page draws those two fields and the declared choice buttons and nothing else of an answer. The page shows the summary and the per-file reasons; the full lines each root would be given are in the answer of `status` through the control API (`would_add`) and in the answer's `roots`. A choice applies to every undecided hand-written root at once (the manager passes one choice and no root). `add` refuses a malformed file.
- `leave` records roots in `lazysite/robots/left.list`; `add` and `replace` skip a root that was left, and `ask` forgets every leave and lists the roots again. An entry applies in a run when its root is one of the site's roots and its `robots.txt` exists and is hand-written; one that does not apply is ignored and stays in the list. `write` and `status` never rewrite the list; only `adopt` removes entries, and only for a reason seen in that run: the root is not one of the site's roots, its folder was read and `robots.txt` is not there, or the file holds one well-formed block. Any other error keeps the entry. The label of the docroot is `.`; another root is its path below the docroot, checked by component.
- `replace` first copies the old file to `lazysite/robots/replaced/<label>-<UTC time>.txt` (folder 0700, file 0600) and is refused for that root if the copy cannot be made; the answer names the copy.
- `write`, `adopt` and `remove` hold an exclusive flock on `lazysite/robots/lock` from reading the files to the last rename and the `left.list` rewrite, waiting up to 5 seconds (`remove`, the disable hook, 30), and otherwise answer that another action is running and change nothing; the refusal of `remove` says the block was left and to enable and disable again. `status` takes no lock and writes nothing. The lock is opened with O_NOFOLLOW and refused unless lstat shows a plain file or nothing; a link at `lazysite/robots` is refused; `left.list` goes by temporary name and rename. A link or non-folder at `lazysite/robots/replaced` refuses the replace for that root.
- A file whose last line has no line end gets one added before the block (LF, CRLF or lone CR, as the file uses) and nothing else changes; removing the block leaves that added line end. A CRLF or CR file is written with its own line ends. The block never replaces a byte outside it. An operator's own group naming a listed crawler is combined with the written one by a crawler that follows RFC 9309.
- Where the file is written: `robots.txt` in each root of `Lazysite::Manager::Files::registry_roots` (the docroot and each domain's content root that is a directory), by a temporary name in the same directory and a rename, in the old file's mode. A symbolic link or directory at `robots.txt`, and a root whose real path is not inside the docroot, are refused for that root.
- Guidance. `/.well-known/ai-partner` is answered by the processor on every site, from configuration alone (`lazysite-processor.pl`, the `ai-partner` route, "always served"), so its line is written always. The `/llms.txt` line is written when `llms_txt` is not off and the site ships the summary template or a file of its own. The `Sitemap:` line is written when the site ships the sitemap template or has its own `sitemap.xml`, and the root's address is written out in full in `site_url` (the main address for the docroot; an alias host's own `site_url` for its content root). An address with `${...}` in it is filled from the request, so it is not written.
- The note on each setting says the setting governs `robots.txt` only, that `robots.txt` is a request, and that several vendors say their agent fetcher may not follow it. No manager page changed.
- `regenerate-registries` is described correctly in `ai-briefing-publishing.md`: it clears the cached registries built from templates, and never deletes a file in the docroot.

Left out and why:

- A third setting for AI search indexers, `CCBot`, per-domain positions, and ByteDance, Cohere and Microsoft: the Points for the owner above are not ruled.
- An `Allow:` line, a block by user agent at the server, and a fetch of the list: the ruling excludes each.
- An address for a domain whose `site_url` is inherited from the main site: it names the main host, so that root gets no `Sitemap:` line.

## Built on 25 December 2026

The owner's rulings on points 1, 2 and 4 of 25 December 2026, built:

- A third class, `search`, with the setting `allow_search` (default on; label "AI search indexers (a vendor's index for its AI search results)"), written between training and agents in the block. Seven names, each read on the vendor's own page: `OAI-SearchBot`, `Claude-SearchBot`, `PerplexityBot`, `meta-webindexer`, `Amzn-SearchBot`, `MistralAI-Index` (read 25 December) and `DuckAssistBot` (read 24 December). None carries a caveat. `Applebot` stays out: Apple uses one name for search and training and gives `Applebot-Extended`, already listed, as the training control.
- `CCBot` (Common Crawl, page `https://commoncrawl.org/ccbot`, read 25 December) under training, by the ruling, as the stricter reading of a page that describes an open repository of crawl data and does not mention training. The vendor's FAQ says the crawler checks `robots.txt` first.
- ByteDance, Cohere and Microsoft: their pages were tried on 25 December and none could be read (`bytespider.bytedance.com` does not resolve, the TikTok and Bing pages returned no text, Cohere's documentation names no crawler). No name of theirs is added, and the header of `Crawlers.pm` says so.
- The list is of `2026-12-25` and holds twenty-two names. A site whose block was written from the previous list is shown by `status` as out of date, and the next `write`, enable or save rewrites it; nothing rewrites it on its own when the release arrives. A test shows both.
- The class table, the descriptor and the manual page `/docs/robots` name three settings. Core is unchanged. `docs/FEATURES.md` (the robots section) and `docs/SECURITY.md` (the SM1645 entry) say three settings and twenty-two names.
- Point 5, the `Content-Signal` line, is still with the dev agent: the proposal is read first and the point returns with a recommendation. Point 3 stands as ruled.

# Ruled on 27 December 2026

Ruled by the owner on point 5: the robots extension writes one Content-Signal line inside its block, from the site's three settings, without the proposal's legal preamble ("Yes, no preamble").

# Built on 27 December 2026: point 5

What was read, on 27 December 2026: the publisher's announcement of the proposal (`https://blog.cloudflare.com/content-signals-policy/`, published 24 September 2025, changed 15 July 2026). The proposal's own site (`https://contentsignals.org/`) returned no text to the fetch and was not read. From the announcement: the line is `Content-Signal:` followed by signals separated by a comma and a space, each `yes` or `no`; the signals are `search` (a search index and its results, AI summaries excluded), `ai-input` (content put into an AI model, as in retrieval or grounding) and `ai-train` (training or fine-tuning a model); a signal left out states no preference; the line states a preference about use and is not an access rule. The announcement shows the line both inside a `User-agent: *` group followed by `Allow: /` and on its own; it states no placement rule, and does not say the preamble is needed for the line to count.

How the three settings become the line (`content_signal` in `extensions/robots/lib/Lazysite/Robots.pm`):

- `ai-train` follows `allow_training`.
- `ai-input` is what both the search indexers and the agent fetchers do, by the proposal's definition. It is `yes` when `allow_search` and `allow_agents` are both on, `no` when both are off, and left out when they differ, since one line cannot say both.
- `search` is never written. The proposal's `search` is an ordinary search engine, and the extension's `allow_search` is the AI search indexers; writing `search=no` from it would state a position on ordinary search that the site never set.

This is the dev agent's reading of "from the site's three settings". The question put to the owner named the three settings and no mapping; a signal for each setting, one to one, does not fit the proposal's definitions. It is for the owner to change if a one-to-one line is wanted.

Where the line sits: above the block's first `User-agent:` line, after a comment. No `User-agent: *` group and no `Allow:` line is written: an empty group for every crawler could displace the site's own group for every crawler in a reader that takes one group only, and `Allow: /` could override a `Disallow: /` of the site's own. If the site's own lines above the block end in a group for one crawler, a reader may take the line as part of that group; the block's rules are not affected.

A site whose extension is on keeps its block until the next write; `status` shows it as out of date, as after a change of the crawler list.

Test: `t/unit/extensions/1645`, the eight combinations of the three settings, the line's place, and that no `search` signal, group for every crawler, `Allow:` line or legal text is written. The manual page `/docs/robots` and `docs/FEATURES.md` describe the line.

Not shown: whether any crawler reads the line. The proposal's own site was not read, so a rule it states and the announcement does not is not known.

# Ruled on 28 December 2026

Asked whether to keep the mapping of the site's three settings to the Content-Signal line as built, the owner chose "Also write search=yes": the mapping as built is kept (`ai-train` follows `allow_training`; `ai-input` is `yes` when `allow_search` and `allow_agents` are both on, `no` when both are off, left out when they differ), and the line always carries `search=yes`, stating that ordinary search engines are welcome.

# Built on 28 December 2026

`content_signal` in `extensions/robots/lib/Lazysite/Robots.pm` now begins every line with `search=yes`, then the other signals as before, in the proposal's order (`search`, `ai-input`, `ai-train`), separated by a comma and a space. With the defaults the line is `Content-Signal: search=yes, ai-input=yes, ai-train=no`. No setting governs `search`; it is always `yes`.

`search=yes` is a statement of preference. A site whose own hand-written lines in `robots.txt` disallow ordinary crawlers now states a preference its rules contradict. The extension does not detect or resolve that: the site's own lines are untouched, as before, and the manual page says the line is written and what it states.

A block written before this change is shown by `status` as out of date and is rewritten by the next write, enable or save, as after earlier changes.

Test: `t/unit/extensions/1645`, the eight combinations (each line now starts `search=yes`), and a block written without `search=yes` shown as out of date and rewritten by the next write. This replaces the statement of 27 December 2026 that `search` is never written.
