---
id: SM1670
title: "SM1670: a page and a folder of one name cannot both answer"
subtitle: "On a live site, adding `list/index.md` beside `list.md` made `/list` show the folder's index; the engine's own lookup gives `/list` to `list.md`, so the web server in front is the likely cause."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - reported by the sites agent from a live site on 26 December 2026. The engine's lookup was read from the code; the web server's part was not checked on that site. The reported need (the slash form of a page address answers) is met by SM1649, which is not yet released."
raised: 2026-12-26
raised-by: "the sites agent, from a live site, 26 December 2026"
area: serving
---

# What was reported

A site has a page `list.md`, served at `/list`. Old links ask for `/list/` and get a 404, several hundred times a day. The site's agent added `list/index.md`, a small page that sends the visitor on to `/list`, following the comment in `lib/Lazysite/Aliases.pm` ("private.md renders at /private and private/index.md at /private/").

`/list` then showed `list/index.md`, not `list.md`. Its script sent the visitor to `/list`, which showed the same page again, without end. The folder was removed and `/list` was as before.

A folder index with no page of the same name (`post/index.md`, no `post.md`) answers at both `/post` and `/post/`.

# What the code says

- `sanitise_uri` in `lazysite-processor/pipeline.pm` turns `/list` into `list` and `/list/` into `list/index`. A request for `/list` that reaches the engine is looked up as `list.md`, and the folder is not consulted first.
- A web server that sends a folder's bare name to its slash form (Apache's `DirectorySlash`, on by default) answers `/list` with a redirect to `/list/` as soon as a folder `list/` exists in the document root, before the engine is asked. The comment in `_trailing_slash_redirect` (SM1649) already names this behaviour.
- No shipped web-server configuration sets `DirectorySlash`.

So the likely cause is the web server's redirect, which the engine never sees. That would also explain `/post` answering with the folder's index.

# What is asked

1. Confirm the cause on a lab host with the shipped Apache and Hestia configurations: a page `x.md` and a folder `x/` with an index, and what `/x` and `/x/` answer.
2. If confirmed, decide one of:
   - the shipped configurations switch the folder redirect off, so the engine answers both forms by its own rule (`/x` is `x.md`, `/x/` is `x/index.md`; a folder with no page of its name keeps answering at `/x`, which then needs the engine to send `/x` to `/x/` itself);
   - the behaviour stays and is documented: a page and a folder of one name are not supported, and the check tool reports the pair.
3. Correct the comment in `lib/Lazysite/Aliases.pm` to whatever is decided.

# The reported need

The slash form of a page's address answering is SM1649: `/list/` answers 301 to `/list` when `list.md` exists and no folder `list/` does. It is built and waits for release 0.17.22. The site needs no folder for it.

# Not checked

- The web server and its settings on the reporting site.
- What nginx alone does with the shipped configurations for a folder's bare name.
- Whether the reload loop came from the redirect pair or from the page's own script alone.

# Related

- SM1649, SM1650.
