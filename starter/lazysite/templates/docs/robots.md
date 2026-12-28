---
title: The robots extension
subtitle: A site sets its position on AI readers, and robots.txt follows.
register:
  - sitemap.xml
---

## Overview

The robots extension lets each site choose what it asks of AI readers, and writes
`robots.txt` from that choice. There are three choices, and they are settings of the
site and not of the product:

`allow_training` (default: off)
: Training crawlers may read the site. Off, the written file asks every training
  crawler in the list to stay away.

`allow_search` (default: on)
: AI search indexers may read the site. An AI search indexer builds a vendor's index
  for its AI search results. Off, the written file asks every search indexer in the
  list to stay away.

`allow_agents` (default: on)
: Agent fetchers may read the site. An agent fetcher is an assistant fetching a
  page because a person asked it to. Off, the written file asks every agent fetcher
  in the list to stay away.

The extension is installed disabled. Switching it on writes the file, saving the
settings writes it again, and switching it off takes its lines out again.

## What robots.txt can and cannot do

The setting governs `robots.txt` only. It does not govern the site's machine face (an
MCP read, `llms.txt`), and it blocks nobody at the server.

`robots.txt` is a request. A crawler may ignore it, and several vendors say their
agent fetcher may not follow it: the vendor pages for OpenAI's `ChatGPT-User`, Google's
`Google-Agent`, Perplexity's `Perplexity-User`, Meta's `meta-externalfetcher` and
Amazon's `Amzn-User` each say so. Asking agents to stay away is a request several of
them say they may not honour.

The settings page carries a note saying the same.

## What is written

The extension writes one block into the `robots.txt` of each content root of the site
(the document root, and the content root of each domain the site serves). The block runs
from a `# BEGIN lazysite robots` line to a `# END lazysite robots` line. Every line
outside the block is yours, and is never changed.

With the defaults, a site at `https://example.org` that ships a sitemap and a summary
gets:

    # BEGIN lazysite robots
    # Written by the lazysite robots extension from its crawler list of 2026-12-25. Change the extension's settings, not this block; lines outside it are yours.

    # What a reader may do with this content, as a Content-Signal line: search is ordinary search, ai-train is training a model, ai-input is use in an AI answer.
    Content-Signal: search=yes, ai-input=yes, ai-train=no

    # AI training crawlers: blocked.
    User-agent: GPTBot
    User-agent: ClaudeBot
    (one line for each training crawler in the list)
    Disallow: /

    # AI search indexers (a vendor's index for its AI search results): allowed.

    # AI agent fetchers (an assistant fetching for a person): allowed.

    # For agents: this site describes itself at /.well-known/ai-partner
    # For agents: a summary of this site is at /llms.txt
    Sitemap: https://example.org/sitemap.xml
    # END lazysite robots

A class that is blocked is one group of `User-agent:` lines and `Disallow: /`. A class
that is allowed is a comment naming it and nothing else. No `Allow:` line is written,
so a rule of your own for all crawlers still governs the names of an allowed class.

The `Content-Signal` line states what a reader may do with the content once it has it.
It is a stated preference, set from the same three settings, and it blocks nothing:

- `ai-train` is training a model. It follows `allow_training`.
- `ai-input` is content used to make an AI answer, which both the search indexers and
  the agent fetchers do. It is `yes` when `allow_search` and `allow_agents` are both on,
  `no` when both are off, and left out when they differ.
- `search` is ordinary search, and is always written as `yes`: the line states that
  ordinary search engines are welcome. No setting governs it, and it comes first.

The line sits above the block's first `User-agent:` line. If the last lines of your own
file above the block are a group for one crawler, a reader may take the line as part of
that group, since a blank line or a comment does not end a group. The block's rules are
not affected. A `Content-Signal` line of your own outside the block is kept as it is.
The `search=yes` is a stated preference. If your own lines in the file disallow ordinary
crawlers, the line says something your rules do not; lazysite neither checks nor changes
that, and your own lines are never touched. A block written before the line began
with `search=yes` is shown by `status` as out of date and is rewritten by the next write.

The guidance for agents:

- `/.well-known/ai-partner` is named always: the engine answers it on every site.
- `/llms.txt` is named when `llms_txt` is not off and the site has a summary to serve.
- The `Sitemap:` line is written when the site has a sitemap and its address
  (`site_url` in `lazysite.conf`) is written out in full. An address that is filled from
  the request (`${SERVER_NAME}` and the like) is not written: nothing from a request goes
  into the file. A domain with a `site_url` of its own gets its own address in its own file.

## A robots.txt you wrote by hand

A file that has no block is yours. Switching the extension on, or saving its settings,
does not change it. The extension's status says which files it has left alone, and the
lines it would add.

The settings page has a button for them, `Hand-written robots.txt`. Pressing it changes
nothing: it lists each hand-written file that is still undecided, with the reason it counts
as hand-written and what each choice would do to it, and offers the choices. The page can
show only a sentence and one line for each file (the summary and the per-file reasons), so
the full lines the block would add can be read in the answer of the `status` action through
the control API (`would_add` for each hand-written root). The choice you press applies to every undecided hand-written
file at once, in every content root; a file cannot be decided on its own.

`Add the block at the end and keep my lines`
: Your file is kept byte for byte and the block is added after it. A last line with no
  line end gets one, so the block starts on a line of its own.

`Replace the file with the block alone (a copy is kept)`
: The file becomes the block. Before that, your old file is copied, byte for byte, to
  `lazysite/robots/replaced/<root>-<UTC time>.txt` in the extension's own storage (the
  document root is `docroot`). If the copy cannot be made, that file is not replaced.
  The answer names the copy.

`Leave these files to me`
: The extension records that these files are yours and skips them without remark. Add and
  Replace do not touch a file that was left.

`Decide again: forget every Leave`
: Forgets every Leave, so those files are undecided again, and lists them as the button does.

Whether a Leave applies is decided afresh at each run and never costs you the entry. It
applies when its root is one of the site's content roots and its `robots.txt` exists and is
hand-written. An entry that does not apply (the file briefly missing, a directory briefly
unreadable, a domain briefly out of the configuration) is ignored in that run and stays in
the list, so a root that comes back is still yours. A save or a write on a root whose file
was deleted writes a new file there. `status` and `write` never change the list. Only the
`Hand-written robots.txt` button removes entries, and only for a reason it has just seen:
the root is not one of the site's roots, its folder was read and `robots.txt` is not there,
or the file now holds one well-formed block. Any other error, a permission or an I/O error,
keeps the entry. The label of the document root is `.`; any other root is named by its path
below the document root.

A file that holds two blocks, a BEGIN line with no END line, an END line with no BEGIN
line, or an END line before its BEGIN line is treated as hand-written too, and the status
says which. It can be replaced, and the block is not added to it.

A file with CRLF or lone CR line ends keeps them, and the block is written with them.

The block names crawlers in `User-agent:` lines. If your own lines also have a group for a
listed crawler, a crawler that follows RFC 9309 combines your group with the written one.

Writing, adopting and removing hold one lock for their whole run, so a save and a click
cannot interleave. One that cannot get the lock in five seconds says so and changes nothing.
The status holds no lock and writes nothing, so it answers while another action runs. The
lock file and the extension's storage folder are never followed through a symbolic link: a
link at `lazysite/robots` or at `lazysite/robots/lock` is refused with a sentence, and
`left.list` is written by a temporary name and a rename, so a link there is replaced and
never written through. The same holds for `lazysite/robots/replaced`: when it is a link or
not a folder, the Replace for that file is refused and the file is kept.

## Roots the extension will not write

The file is written to a temporary name in the same directory and renamed, so a visitor
never sees half a file. For a root where that cannot be done safely the extension writes
nothing and says why, and the other roots are written:

- `robots.txt` is a symbolic link, or a directory;
- the content root is not inside the document root.

## Switching it off

Switching the extension off takes the block out of each file. Your lines stay, and a file
left with nothing but whitespace is deleted. A file whose last line had no line end when the
block was added keeps the one line end that was added. The status stays available while the
extension is off. The removal is what switching off does: while the extension is on it is
refused.

The removal waits for the lock for up to 30 seconds, not five. If another robots action
still holds it, the removal changes nothing and says that the block was left in the files.
Nothing retries it from the manager, so to finish, enable the extension and disable it
again; that takes the block out.

## The crawler list

The names come from one list that ships with the extension, `Lazysite::Robots::Crawlers`.
Each entry holds the name as the vendor writes it, the vendor, the class, the address of
the vendor's page and the date it was read. The list changes only with a release and is
never fetched, so a site's published position never changes between releases without you
acting.

Training: `GPTBot` (OpenAI), `ClaudeBot` (Anthropic), `MistralAI-Training` (Mistral),
`Google-Extended` (Google), `Applebot-Extended` (Apple), `meta-externalagent` (Meta),
`Amazonbot` (Amazon) and `CCBot` (Common Crawl). `Google-Extended` and `Applebot-Extended`
are controls and not crawlers; `Applebot` itself serves search and training, and Apple gives
`Applebot-Extended` as the training opt-out, so `Applebot` is not listed. Meta's and
Amazon's pages name training among the uses of the one name, so by the stricter choice
they follow the training setting. Common Crawl's page describes an open repository of
crawl data and does not mention training; `CCBot` is listed under training as the
stricter reading of an unstated use. Common Crawl's FAQ says the crawler checks
`robots.txt` first.

Search indexers: `OAI-SearchBot` (OpenAI), `Claude-SearchBot` (Anthropic), `PerplexityBot`
(Perplexity), `meta-webindexer` (Meta), `Amzn-SearchBot` (Amazon), `MistralAI-Index`
(Mistral) and `DuckAssistBot` (DuckDuckGo). Each is a name the vendor gives to the crawler
that builds the index behind its AI search results.

Agents: `ChatGPT-User` (OpenAI), `Claude-User` (Anthropic), `Google-Agent` (Google),
`Perplexity-User` (Perplexity), `meta-externalfetcher` (Meta), `Amzn-User` (Amazon) and
`MistralAI-User` (Mistral).

Not listed: advertising checkers and link previews; and ByteDance, Cohere and Microsoft.
Their pages were tried on 25 December 2026 and none could be read (ByteDance's crawler
page does not resolve, the TikTok and Bing pages returned no text, and Cohere's
documentation names no crawler), so no name of theirs is given.

A site whose extension was already on keeps the block it has until the next write: the
status shows the file as out of date against the new list, and switching the extension
on again, or saving its settings, writes the block of this release.
