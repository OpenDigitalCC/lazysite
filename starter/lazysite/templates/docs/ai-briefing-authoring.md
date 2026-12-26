---
title: AI briefing - content authoring
subtitle: Guide for AI assistants helping users write content on a lazysite site.
register:
  - sitemap.xml
---

## Who this is for

This document briefs an AI assistant helping a user author content on
a lazysite site. It covers the page format, front matter, Markdown
extensions, and URL conventions. For view/theme authoring, see
[AI briefing - layouts](/docs/ai-briefing-layouts). For configuration, see
[AI briefing - configuration](/docs/ai-briefing-configuration). For how a page
fits the content/layout/theme model - and why ordinary pages must not use raw
mode - read [AI briefing - building sites](/docs/ai-briefing-building-sites)
first.

## Page format

Every page is a plain text file ending in `.md`. Pages begin with a
YAML front matter block delimited by `---`, followed by the page body
in Markdown:

```markdown
---
title: Page Title
subtitle: Optional subtitle shown below title
register:
  - llms.txt
  - sitemap.xml
---

Page content in Markdown.
```

The content body is converted to HTML and inserted into the site's
view template at `[% content %]`. The view wraps it with navigation,
header, and footer.

## Front matter keys

`title`
: Page title. Required for most pages. Used in the `<title>` tag and
  the page `<h1>`. The browser `<title>` renders as "page title - site
  name", so on the **home page** make this differ from `site_name` in
  `lazysite.conf` - an identical title and site name read as
  "My Site - My Site".

`subtitle`
: Short description shown below the title. Optional. It also supplies the
  page's `<meta name="description">` and its description in `llms.txt`, unless
  `meta_desc` overrides them.

`meta_desc`
: The page's `<meta name="description">` and its `llms.txt` description,
  **without printing anything on the page**. Optional; falls back to
  `subtitle`.

  Use it on a page whose design does not want a visible subheading - a page
  with a hero section, for instance, where a subtitle renders directly above
  the hero. Before this existed the author had to choose between a subheading
  they had not designed for and no description at all for search engines and
  AI clients, and the page most likely to face that choice is the home page.

`meta_title`
: The `<title>` tag, when it should differ from the on-page title. Optional;
  falls back to `title`.

`ttl`
: Cache TTL in seconds. The page regenerates after this interval rather
  than on `.md` file edit. Example: `ttl: 300`.

`register`
: List of registry files the page appears in. Values match template
  filenames in `lazysite/templates/registries/` without the `.tt`
  extension. Common values: `llms.txt`, `sitemap.xml`, `feed.rss`,
  `feed.atom`.

`date`
: Publication date in `YYYY-MM-DD` format. Used in feed entries.
  Falls back to file mtime if not set.

`tt_page_var`
: Page-scoped Template Toolkit variables. Supports `url:` (remote text),
  `scan:` (page list), `json:` (local JSON file -> decoded data structure), and
  `${ENV}` prefixes. Page variables override site variables.

```yaml
tt_page_var:
  hero_image: /img/landing.jpg
  latest_release: url:https://raw.githubusercontent.com/example/repo/main/VERSION
  blog_posts: scan:/blog/*.md sort=date desc
  matrix: json:/data/comparison.json   # then [% FOREACH r IN matrix.rows %]…[% END %]
```

Any OTHER top-level key is yours. A scan of the page can read it as
`[% p.status %]`, and the page's own layout reads the same value as
`[% page_status %]` - one fact, written once, usable in both places. Values
arrive HTML-escaped, which is why they are prefixed rather than bare: it keeps
them from colliding with a site variable and guarantees every layout emits them
safely without needing a `| html` filter. Scalars only; use `tt_page_var` when
you want a list or a structure.

A field named like a template keyword (`mod`, `div`, `and`, `or`, `not`) cannot be
read as `p.mod`, because the template language takes the word as an operator; read
it as `p.item('mod')`.

```yaml
---
title: Ship the loader
status: in-progress          # [% p.status %] in an index, [% page_status %] here
owner: alice
---
```

To build a data-driven table/matrix from a JSON file, use `json:` - it gives the
body a real data structure to loop. (`[% USE JSON %]` needs the optional
Template::Plugin::JSON module, which is not bundled; prefer `json:`.)

`raw`
: `raw: true` outputs the converted body without the view wrapper.
  Useful for fragments, AJAX partials, or API-style endpoints.

`api`
: `api: true` serves the page as a JSON API endpoint. Default content
  type is `application/json; charset=utf-8`. Combine with
  `tt_page_var` and `query_params` for dynamic JSON.

`content_type`
: Overrides the HTTP Content-type header for a raw/api data artifact.
  Example: `content_type: text/csv; charset=utf-8`. Script-capable types
  (`text/html`, `application/xhtml+xml`, `image/svg+xml`) are refused on a
  raw/api page (downgraded to `text/plain` at serve time) because such a
  page is served verbatim and unescaped - serve HTML through a layout, or
  as a static file.

`layout`
: Per-page layout override - names a layout under `lazysite/layouts/`.
  Useful for previewing a staged layout on one page before activation.

`auth`
: Authentication requirement. `required`, `optional`, or `none`
  (default). Never `manager` on a content page: it refuses the page to
  everyone.

`auth_groups`
: List of group names, as a block list or inline (`[a, b]`). User must be
  signed in and in one of them, whatever `auth:` says (on a paid page, the
  members who skip payment). A value that is not a list of group names (a bare name,
  `[]`) refuses the page to everyone - run `lazysite validate`.

`payment`
: Payment requirement for the x402 payment flow. See
  [Payment](/docs/payment).

`query_params`
: List of accepted URL query parameter names. Matched parameters are
  available as `[% query.NAME %]` and bypass the cache. Values arrive
  HTML-escaped; one used as a whole `href`, `src` or `action` is written
  `[% query.NAME | url_safe %]`, which passes paths and http, https,
  mailto and tel URLs unchanged and turns any other scheme into `#`.

`tags`
: Tags for page scan results. YAML list, comma-separated, or single
  value.

`search`
: `true` or `false`. Controls whether the page appears in search.
  Defaults to the site's `search_default` setting.

`form`
: Enables form processing for the page and names the form. Requires a
  matching `lazysite/forms/NAME.conf`.

`camera`, `geolocation`, `microphone` and the other browser features
: Every response sends a `Permissions-Policy` header that DENIES these
  browser features to every page: `accelerometer`, `browsing-topics`,
  `camera`, `display-capture`, `geolocation`, `gyroscope`, `magnetometer`,
  `microphone`, `midi`, `payment`, `usb`, `xr-spatial-tracking`. Under
  `geolocation=()` a script cannot even ask for the visitor's position - the
  browser refuses before the visitor is asked - so a page that needs one of
  them must say so. Write `<feature>: self` in the page's front matter
  (`geolocation: self`, `microphone: self`): that page alone then sends
  `<feature>=(self)` over https, and every other feature, and every other page,
  stays denied. Over plain http the key is ignored, because browsers offer
  these features on a secure connection only. `self` is the one value that
  grants; `none` or leaving the key out keeps the feature denied. Any other
  value, and a `<key>: self` that is not one of the names above
  (`geolocaton: self`), is reported by `lazysite validate` and validate_page,
  and grants nothing. The key is read from the front matter only, and the
  browser still asks the visitor before the feature starts. Two features
  cannot be asked for, and stay denied on every page: `payment`, because
  `payment:` is the paid-page key above, and `browsing-topics` (the Topics API,
  an interest profile of the visitor), because lazysite installs no trackers.
  These names are reserved keys, not page variables.
  page_status lists what a page allows (`permissions`), and so does the
  editor's status bar.

## Markdown elements

### Headings

`# H1` is reserved - the page title is rendered by the view template.
Start content headings at `##`.

### Text, links, lists

lazysite renders original-style Markdown (Text::MultiMarkdown), not
GitHub-flavoured Markdown. Internal links should be extensionless:
`[Docs](/docs/authoring)` not `[Docs](/docs/authoring.html)`.

### Coming from GitHub Markdown

Lists follow the original Markdown rules. Write them this way:

- **A blank line before a list.** A list straight after a paragraph line
  renders as text in that paragraph.
- **Four spaces to nest.** A sub-item indented two spaces is not nested.
- **Something between two lists.** Two lists in a row merge, even with a blank
  line between them: the second lands inside the last item of the first. Put a
  line of text between them, or an HTML comment line `<!-- -->`.
- **No task boxes or strikethrough syntax.** `- [ ]` shows its brackets and
  `~~text~~` stays as text; write `<del>text</del>`, and a list without boxes.
- **Bare URLs are not links.** Write `<https://example.com>` or
  `[text](https://example.com)`.

Pipe tables and fenced code blocks work as on GitHub. Converting pages
imported from a GitHub site in bulk, and a check that names a list after a
paragraph line, are planned (SM1507); until then, fix the source by hand.

### Tables

Standard GFM pipe tables are supported.

### Code blocks

Fenced code blocks with language identifiers produce highlighted output:

    ```bash
    curl https://example.com/
    ```

Inline code and fenced code blocks are protected from Template Toolkit
processing - `[% tags %]` inside code appear literally.

## Fenced divs

Wrap content in a named CSS class:

    ::: classname
    Content here. Standard Markdown works inside.
    :::

Produces `<div class="classname">...</div>`. Class names must contain
only word characters and hyphens.

Common classes in the default theme:

- `widebox` - full-width coloured band
- `textbox` - 60% width highlighted box
- `marginbox` - pull quote in the margin
- `examplebox` - evidence or example highlight

### Content components

If the active layout ships a component by that name, a `:::` block is rendered
through it (Markdown in, layout-supplied HTML out) rather than becoming a plain
div - the way to get a hero/feature-grid/etc. without hand-writing HTML:

    ::: hero eyebrow="Generative"
    # A site that's *alive*.

    ::: actions
    [Get started](#start)
    :::
    :::

The inner Markdown is the component's `content`; `key="value"` on the opening
line are `attrs`; a nested `::: <name>` block is a named `slot`. A name with no
matching component falls back to `<div class="name">`. Available components are
layout-specific. For all-structure pages a layout may also read a front-matter
`sections:` list and compose the page from components. How to WRITE a
component, and the `sections:` shape, are in `/docs/ai-briefing-layouts`.
An opening fence with no closing `:::` is left in the page as text:
`validate_page` reports it as `component-fence-unmatched` with the line.

### oEmbed

    ::: oembed
    https://www.youtube.com/watch?v=abc123
    :::

Works with YouTube, Vimeo, SoundCloud, and any oEmbed provider.

### Content includes

Inline local or remote content at render time:

    ::: include
    partials/note.md
    :::

    ::: include
    https://raw.githubusercontent.com/owner/repo/main/CHANGELOG.md
    :::

`.md` files have their front matter stripped. Code files are wrapped in
syntax-highlighted code blocks. `.html` files are inserted bare.

Includes are single-pass - includes inside included files are not
processed.

A local include path is resolved **inside your site's content root**, and cannot
reach outside it. On a multi-domain instance that means a domain includes its own
partials and never another domain's - the confinement is not a setting you can
relax. (SM275: the shipped behaviour is stricter than earlier wording implied,
and a reader who believed the looser version would design a shared-partials
layout that cannot work.)

Use the **multi-line fenced form** above. A one-line `::: include path` is left
as literal text, not expanded. Keep consecutive includes contiguous.

### Embedded HTML

You can drop raw HTML into a page, but Markdown's block rules bite - both of
these silently mangle it:

- HTML indented **4 or more spaces** is treated as a **code block**. Keep
  embedded HTML flush to the left margin.
- HTML blocks separated by **blank lines** get wrapped in `<p>`. Keep a run of
  HTML **contiguous** - no blank lines inside it.

When a fragment is awkward to keep flush and contiguous, move it into a `.md`
**include partial** and pull it in with `::: include`; the partial's HTML is
inserted as-is. (This is also why an activation cache-clear that removes
generated `<page>.html` never touches your author partials - keep reusable
chrome in `.md`/`.html` partials.)

## Template Toolkit in page content

The page body is converted to HTML first; TT runs second, over the
rendered HTML. Site variables come from `lazysite.conf`, page variables
from `tt_page_var`. Automatic variables (`page_title`, `page_subtitle`,
`content`) are set by the processor.

```markdown
Current version: [% latest_release %]

[% IF beta %]
::: textbox
This feature is in beta.
:::
[% END %]
```

Inline code and fenced code blocks are protected from TT. Put TT tags
outside code blocks if you want them to render.

### A gallery from a JSON file (`json:`) - worked end to end (GS12)

A page can loop over structured data instead of repeating Markdown by hand.
Put the data in a local JSON file, bind it with `json:` in `tt_page_var`,
and loop with Template Toolkit in the body. The whole gallery is three
pieces, and adding a painting is one more object in the file:

`/gallery/paintings.json`:

    {
      "paintings": [
        { "title": "Harbour, dusk", "file": "harbour.jpg",
          "year": 2024, "medium": "oil on board", "sold": false },
        { "title": "Two chairs",    "file": "chairs.jpg",
          "year": 2023, "medium": "acrylic",      "sold": true }
      ]
    }

`/gallery/index.md`:

    ---
    title: Paintings
    tt_page_var:
      art: json:/gallery/paintings.json
    ---
    [% FOREACH p IN art.paintings %]
    ::: card
    <img src="/gallery/img/[% p.file %]" alt="[% p.title %]">

    **[% p.title %]** - [% p.medium %], [% p.year %][% IF p.sold %] - *sold*[% END %]
    :::
    [% END %]

**Markdown image syntax cannot carry a template expression** (SM498). The
body becomes HTML first and TT runs second, over the rendered HTML - so
`![[% p.title %]](...)` meets the image converter as raw text, fails to
match across the TT tag, and renders a literal `!` and a link instead of an
image. When any part of an image - alt or src - is templated, write the raw
`<img>` tag as above. Loops are unaffected: the fence has already become one
`<div>`, and the surrounding `[% FOREACH %]` multiplies that rendered HTML -
one card per row, as here. The same fact bounds what a loop CAN do: since
the fence is gone before TT runs, a loop cannot compute a fence's name
(`::: [% p.kind %]` is literal text, never a component) or emit a fence
conditionally - put the `[% IF %]` around the fence's CONTENT, or emit the
raw HTML the component would have produced. If the layout ships a `card` component those
blocks render through it, otherwise each becomes `<div class="card">`. The file path is resolved
against the page's content root, then the docroot, and must stay inside
the docroot; a missing or invalid file makes `art` empty (the loop renders
nothing) and the build logs a `WARN`. Values arrive as data, so they are
escaped by TT's output as text - do not wrap them in raw HTML.

`json:` is right for a list the author edits as a file. For a table that
others edit through the manager, that changes often, or that needs types,
keys and per-row access rules, bind `db:<table>` instead - see
`/docs/ai-briefing-data`. The body loop is identical.

### The theme variables resolve in a page body

`theme_assets`, `theme_name`, `theme`, `theme_css` and `layout_name` resolve in a
page body as well as in `layout.tt`. So this works, and is the right way to
reference a themed asset from a page:

```html
<img src="[% theme_assets %]/hero.jpg">
```

`theme_assets` expands to `/lazysite-assets/LAYOUT/THEME`, so the path follows
the site when its layout or theme changes. Prefer it over writing
`/lazysite-assets/<layout>/<theme>/hero.jpg` literally: a hard-coded path is
correct only until someone activates a different theme, and then it 404s with no
indication of why.

They resolve on ordinary pages, which are the ones with a layout. A **raw** page
(`raw: true` / `api: true`) has no layout, so it has no theme either and these
are empty there - which is the correct answer for a page that renders no chrome.

If the asset belongs to the design rather than to this one page, it still belongs
in the layout or the theme's CSS rather than in a page body.

**On an older engine.** Before 0.10.5 these were layout-scope only, and a page
body using one got the empty string with no error - `[% theme_assets %]/hero.jpg`
rendered as `/hero.jpg` and 404'd. If you are working against an older engine, or
reading guidance that says to write the path literally, that is why.

**No randomness primitive.** There is no random/shuffle helper in the template
context, so a "random quote" or "random image" cannot be computed per request.
Either pick one at author time, or render the set as a carousel/cycle in the
page or layout. For list-driven pages (reviews, a homepage highlight strip),
`scan:` + a `FOREACH` loop give you the data deterministically.

Markdown link URLs do not reliably resolve TT variables (the Markdown
parser processes links before TT runs). Use HTML `<a>` tags when the
href contains a TT variable:

```html
<a href="[% download_base %]/release-[% version %].tar.gz">Download</a>
```

## URL structure

Page URLs derive from file paths, always without extension:

```
DOCROOT/index.md          ->  /
DOCROOT/about.md          ->  /about
DOCROOT/docs/install.md   ->  /docs/install
DOCROOT/docs/index.md     ->  /docs/
```

Always use extensionless URLs for internal links.

## Remote pages

A `.url` file contains a single URL. The processor fetches the Markdown
from that URL, processes it through the full pipeline, and caches the
result.

    # File: docs/install.url
    https://raw.githubusercontent.com/example/repo/main/docs/INSTALL.md

The remote file should include YAML front matter. Cache TTL defaults to
one hour.

## Page scan

`scan:/path/*.md` returns an array of page metadata. Use in
`lazysite.conf` or `tt_page_var`:

```yaml
tt_page_var:
  blog_posts: scan:/blog/*.md sort=date desc
```

```markdown
[% FOREACH post IN blog_posts %]
## [% post.title %]
[% post.subtitle %] - [% post.date %]
[% post.url %]
[% END %]
```

Each item has `url`, `title`, `subtitle`, `date`, and `path`.

## Search

Pages are searchable by default. Set `search: false` in front matter to
exclude a page from search. The site default is controlled by
`search_default` in `lazysite.conf`.

## Registries

Pages declare which registry files they appear in via `register:`.
Common registries: `sitemap.xml`, `llms.txt`, `feed.rss`, `feed.atom`.

Each name maps to a Template Toolkit template in
`lazysite/templates/registries/`. Registries regenerate after their
TTL expires (default 4 hours).

Each page a registry template receives carries `modified_iso` (the file's modified
date, `YYYY-MM-DD`), `date_iso` (the page's `date:` as `YYYY-MM-DD`, empty when it
has none or says no valid date) and `author_line` (its `author:` on one line, with
brackets and format characters removed, other control and space characters turned
to a space, and cut at 200 characters), beside `url`, `title` and `meta_desc`. The
engine sets these three names, and a front-matter key of the same name is replaced.
The shipped `sitemap.xml` writes `<lastmod>` from `modified_iso`, and `llms.txt`
shows `date_iso` and `author_line` and lists dated pages first, newest first. A
site that has its own copy of either template keeps it; its entries gain the three
fields and nothing else changes. Two more are set the same way, `title_line` (the
title on one line, with square and angle brackets, backslashes, backticks and
format characters removed, cut at 200 characters) and `desc_line` (the description,
`meta_desc` else `subtitle`, on one line with backslashes, backticks and format
characters removed and its brackets kept, cut at 500); the shipped `llms.txt`
writes these and not `title` and `meta_desc`, which are unchanged. `author_line` has
the same removals as `title_line`. `src_link` is the address of the page's Markdown
source (`<folder>/index.md` for an index page, `<url>.md` for any other),
percent-encoded; the shipped `llms.txt` writes each link from it, and `url` is
unchanged.

## Tasks

### Creating a new page

1. Ask the user for: title, URL path, brief description.
2. Create a file at `DOCROOT/PATH.md` (e.g. `/docs/install` becomes
   `DOCROOT/docs/install.md`).
3. Write front matter with `title:` and optionally `subtitle:`.
4. Register in relevant feeds: `sitemap.xml`, `llms.txt`, and
   `feed.rss` or `feed.atom` if it is a dated article.
5. Write the body in Markdown, starting headings at `##`.
6. Record the page's intent with `append_brief` (MCP) or `brief-append`
   (API): purpose, sections, tone, image/content sources, and a "To change
   this page…" line. Never write a `<file>.brief` sidecar - on a site with
   the briefs extension enabled that write is refused, naming the replacement.
   The brief is the source of intent, the `.md` is the build: when the owner
   appends a change request, refactor the page to match it. See *Document
   your intent: briefs* in [AI briefing - publishing](/docs/ai-briefing-publishing)
   for the full structure and workflow.

### Changing a live page: copy, change, publish

For a change the owner should see before it goes live, work on a copy rather than
the page (SM1354):

1. `copy_page` with the page's path. The answer names the copy's path,
   `lazysite/copies/pages/<page path>`.
2. Change the copy with `write_file` or `replace_text` at that path, never the page.
3. `preview_page` at the copy's path renders it as the page would be. Show the owner.
4. Publishing needs `publish_copies`, which no role holds unless the site granted it.
   Without it, tell the owner the copy is ready to publish in the manager's editor;
   with it, `publish_copy` and report the `undo.version` it answers. A `stale-copy`
   refusal means someone changed the page since: `discard_copy`, copy again and
   redo the change.
5. A change that is not wanted: `discard_copy`. It leaves nothing behind.

### Creating a blog/news index with scan

1. Confirm blog posts live in a single directory, e.g. `/blog/`.
2. Create `DOCROOT/blog/index.md` with `tt_page_var`:

```yaml
---
title: Blog
tt_page_var:
  posts: scan:/blog/*.md sort=date desc
---

[% FOREACH p IN posts %]
## [[% p.title %]]([% p.url %])
[% p.subtitle %] - [% p.date %]
[% END %]
```

### Creating a members-only page

1. Confirm the required group name in `lazysite/auth/groups`.
2. Write the page normally, then set:

```yaml
---
title: Members area
auth: required
auth_groups:
  - members
---
```

Protected pages are never cached.

### A member app that saves files (`write_content`)

For an app whose users write content files, such as a blog whose authors are
members and never use the manager. The operator does two things, and the app's
page script does the rest:

1. The operator grants the authors' group `write_content` (Groups page), and
   **not** `ui`.
2. The operator sets a rule on the folder the authors write, naming the group in
   its write list (for example `{"write":["@authors"]}` on `post`). A path no rule
   governs is refused to them, and a new file follows its folder's rule.

The page script, running in the signed-in author's browser on the site's own
origin:

```js
const api = '/cgi-bin/lazysite-manager-api.pl';
const { token } = await (await fetch(api + '?action=csrf-token')).json();
const r = await fetch(api + '?action=save&path=/post/hello.md', {
  method: 'POST',
  headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': token },
  body: JSON.stringify({ content: '---\ntitle: Hello\n---\n\nFirst post.\n' }),
});
const answer = await r.json();   // { ok: 1, ... } or { ok: 0, kind, error }
```

The same door serves `read`, `list`, `mkdir`, `move` (`&to=`) and `delete`, each
with `path` in the query string. Every other action answers that the account does
not have manager access. A `list` (no `path` lists the site's root) shows only the
entries an access rule governs and lets the author read, each `path` ready to pass
to `read` or `save`; an entry no rule governs is left out, so give the folders the
app browses a rule. Paths are the site's own: on a domain with its own content
root, `/post/hello.md` is that domain's post, and the answer's `path` names the
file the engine wrote. A refusal says why: `kind: permission` when no rule names
the author, or when no rule governs the path.
