---
title: The robots extension
subtitle: A site sets its position on AI readers, and robots.txt follows.
register:
  - sitemap.xml
---

## Overview

The robots extension lets each site choose what it asks of AI readers, and writes
`robots.txt` from that choice. There are two choices, and they are settings of the
site and not of the product:

`allow_training` (default: off)
: Training crawlers may read the site. Off, the written file asks every training
  crawler in the list to stay away.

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
    # Written by the lazysite robots extension from its crawler list of 2026-12-24. Change the extension's settings, not this block; lines outside it are yours.

    # AI training crawlers: blocked.
    User-agent: GPTBot
    User-agent: ClaudeBot
    (one line for each training crawler in the list)
    Disallow: /

    # AI agent fetchers (an assistant fetching for a person): allowed.

    # For agents: this site describes itself at /.well-known/ai-partner
    # For agents: a summary of this site is at /llms.txt
    Sitemap: https://example.org/sitemap.xml
    # END lazysite robots

A class that is blocked is one group of `User-agent:` lines and `Disallow: /`. A class
that is allowed is a comment naming it and nothing else. No `Allow:` line is written,
so a rule of your own for all crawlers still governs the names of an allowed class.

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
lines it would add. You then choose, for the files left alone:

`Add the block at the end and keep my lines`
: Your file is kept byte for byte and the block is added after it. A last line with no
  line break gets one, so the block starts on a line of its own.

`Replace the file with the block alone`
: The file becomes the block. Your lines are gone.

`Leave this file to me`
: The extension records that this file is yours and skips it without remark. Choosing
  Add or Replace later takes it back.

A file that holds two blocks, a BEGIN line with no END line, an END line with no BEGIN
line, or an END line before its BEGIN line is treated as hand-written too, and the status
says which. It can be replaced, and the block is not added to it.

A file with CRLF line ends keeps them, and the block is written with them.

## Roots the extension will not write

The file is written to a temporary name in the same directory and renamed, so a visitor
never sees half a file. For a root where that cannot be done safely the extension writes
nothing and says why, and the other roots are written:

- `robots.txt` is a symbolic link, or a directory;
- the content root is not inside the document root.

## Switching it off

Switching the extension off takes the block out of each file. Your lines stay, and a file
left with nothing but whitespace is deleted. The status stays available while the
extension is off.

## The crawler list

The names come from one list that ships with the extension, `Lazysite::Robots::Crawlers`.
Each entry holds the name as the vendor writes it, the vendor, the class, the address of
the vendor's page and the date it was read. The list changes only with a release and is
never fetched, so a site's published position never changes between releases without you
acting.

Training: `GPTBot` (OpenAI), `ClaudeBot` (Anthropic), `MistralAI-Training` (Mistral),
`Google-Extended` (Google), `Applebot-Extended` (Apple), `meta-externalagent` (Meta) and
`Amazonbot` (Amazon). `Google-Extended` and `Applebot-Extended` are controls and not
crawlers; `Applebot` itself serves search and training, and Apple gives
`Applebot-Extended` as the training opt-out, so `Applebot` is not listed. Meta's and
Amazon's pages name training among the uses of the one name, so by the stricter choice
they follow the training setting.

Agents: `ChatGPT-User` (OpenAI), `Claude-User` (Anthropic), `Google-Agent` (Google),
`Perplexity-User` (Perplexity), `meta-externalfetcher` (Meta), `Amzn-User` (Amazon) and
`MistralAI-User` (Mistral).

Not listed: the crawlers of AI search indexers, advertising checkers and link previews;
and vendors whose crawler pages have not been read (ByteDance, Cohere, Microsoft).
