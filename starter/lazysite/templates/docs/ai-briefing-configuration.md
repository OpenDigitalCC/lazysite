---
title: AI briefing - configuration
subtitle: Guide for AI assistants helping users configure a lazysite installation.
register:
  - sitemap.xml
---

## Who this is for

This briefs an AI assistant helping a user configure a lazysite
installation. For content authoring, see
[AI briefing - authoring](/docs/ai-briefing-authoring). For view/theme
work, see [AI briefing - layouts](/docs/ai-briefing-layouts).

## Layout

A lazysite docroot typically looks like this:

```
DOCROOT/
  lazysite/
    lazysite.conf         # site config
    nav.conf              # navigation
    layouts/              # layouts, each with nested themes/ (D013)
      LAYOUT/themes/THEME/ #   theme.json + CSS/assets
    auth/
      users               # user credentials
      groups              # group memberships
    forms/
      contact.conf        # per-form config
      handlers.conf       # the handlers a form or the schedule calls
      schedule.conf       # what the timer calls
      smtp.conf           # SMTP connection settings
    cache/                # HTML cache, extension cache
    logs/
    templates/
      registries/         # registry templates (.tt)
  manager/                # manager UI pages (if enabled)
  index.md
  [content pages]
```

## lazysite.conf

The main configuration file. Plain text, one key-value pair per line.

### Minimum

```yaml
site_name: My Site
site_url: ${REQUEST_SCHEME}://${SERVER_NAME}
```

`site_url` uses Apache CGI environment variables so the same config
works on any domain.

### Full example

```yaml
site_name: My Site
site_url: ${REQUEST_SCHEME}://${SERVER_NAME}
theme: default
nav_file: lazysite/nav.conf
search_default: true
log_level: INFO
log_format: text
manager: enabled
manager_path: /manager
auth_default: none
extensions:
  - cgi-bin/lazysite-auth.pl
  - extensions/form-handler.pl
  - extensions/audit.pl
```

### Value types

- Literal: `key: value`
- Environment variable: `key: ${REQUEST_SCHEME}://${SERVER_NAME}`
- Remote URL fetch: `key: url:https://example.com/VERSION`
- Directory scan: `key: scan:/blog/*.md sort=date desc`
  - Recursive: `scan:/gallery/**/*.md`. Each result exposes the built-in fields
    (url/title/subtitle/date/tags/path) **plus any custom front-matter key**
    (`[% p.kind %]`, `[% p.accent %]`), quotes stripped. `sort=<custom-key>`
    works and is numeric-aware (so `sort=order` gives 2 before 10).

All keys that are not reserved become TT variables in views and page
content.

## Navigation (nav.conf)

One line per item, `Label | /url`, each child indented under its parent:

```
# lazysite navigation
Home | /
About | /about
Docs | /docs
  Install | /docs/install
  Authoring | /docs/authoring
Resources
  GitHub | https://github.com/example
```

A line with no `|` is a non-clickable group heading. One level of nesting is
supported: any indented line is a child of the top-level line above it. `#` as
the first non-blank character starts a comment. The format is not YAML - a
YAML list renders as labels with no links. The `set_nav` tool takes the items
as a structure and writes this file.

An item can be offered to named viewers: end its line with `| who: @group, user`
(`set_nav`: `who` on the item). It decides who is offered the link, not who may
open the page - the page's own ACL does that. A line without it is for everyone;
a child follows its parent. `set_nav` and `read_nav` also take a `name` for a
named nav (`lazysite/navs/NAME.conf`, primary site only), placed with
`[% navs.NAME.html %]`, whose class is `nav-NAME`; see
[Configuration](/docs/configuration).

Override the path in `lazysite.conf`:

    nav_file: lazysite/docs-nav.conf

## Authentication

### Users and groups

Users in `lazysite/auth/users`:

    alice:SHA256HASHHERE
    bob:SHA256HASHHERE

Groups in `lazysite/auth/groups`:

    admins: alice
    sysops: alice
    editors: alice, bob

Manage with the CLI:

    perl tools/lazysite-users.pl --docroot DOCROOT add alice password
    perl tools/lazysite-users.pl --docroot DOCROOT group-add alice admins

Or use the manager Users page.

### Page protection

Per-page:

```yaml
auth: required
auth_groups:
  - members
```

Site-wide default:

    auth_default: required

Custom HTTP header names (for external proxy):

    auth_header_user: Remote-User
    auth_header_groups: Remote-Groups

## Forms

Three config files work together:

`lazysite/forms/FORMNAME.conf` - per-form dispatch list (and optional upload
limits):

```yaml
targets:
  - handler: email-delivery
  - handler: local-storage     # a "file" handler is required to store uploads
# Binary uploads (images, PDFs, ...). Presence of any upload_* key enables files
# on this form; absence = the form accepts no files at all.
upload_max_files: 3            # max files per submission (default 5)
upload_max_kb: 5120            # max size of EACH file in KiB (default 5120)
upload_accept: png, jpg, pdf   # allowed extensions (default: any)
```

**How binary uploads work.** Author a file field in the page with the `file` rule
(`photo | Photo | file accept:image/* required`, `multiple` for several); the form
auto-switches to `multipart/form-data`. On submit, the handler parses the files
binary-safe, enforces the `upload_*` limits (rejecting with a specific message),
and the `file` handler stores them in a per-submission subdir **next to** the
`FORMNAME.jsonl` - `FORMNAME.files/<id>/<name>` - recording `_files` (the sanitised
names) and `_files_dir` in the submission JSON. Filenames are reduced to a safe
basename, so a path like `../../x` cannot escape the submission directory. The
JSON never contains the file bytes, only the names.

`lazysite/forms/handlers.conf` - the handlers (types `smtp`, `file`, `table`,
`connector`), made through the handler actions, where the destination decides
the capability (see [Forms](/docs/forms)):

```yaml
handlers:
  - id: email-delivery
    type: smtp
    name: Email delivery
    enabled: true
    from: webforms@example.com
    to: admin@example.com
    subject_prefix: "[Contact] "
    attach_files: false        # true = attach uploads + list them under the message

  - id: local-storage
    type: file
    name: Local file storage
    enabled: true
    path: lazysite/forms/submissions
```

`lazysite/forms/smtp.conf` - SMTP connection:

```yaml
method: sendmail
sendmail_path: /usr/sbin/sendmail
```

Or for SMTP:

```yaml
method: smtp
host: mail.example.com
port: 587
tls: starttls
auth: true
username: webforms@example.com
password_file: lazysite/forms/.smtp-password
```

## Multilingual sites (language sets)

A multilingual lazysite is a **language set**: two or more hosts that share a
`lang_group`, each a first-class domain with its *own* content root - one host
per language. The engine links them, so a layout gets a ready-made `languages`
variable (the sibling URLs for the current page) and renders a switcher plus
`hreflang` automatically.

```yaml
lang: en                 # the primary's language
lang_group: providers    # the set this host belongs to
content_root: sites/en

alias_hosts: fr.example.com
alias.fr.example.com.lang: fr
alias.fr.example.com.lang_group: providers
alias.fr.example.com.content_root: sites/fr
```

What an agent can and cannot do:

- **You translate content** into an *existing* sibling content root: copy the
  source language's files to the identical paths under the other language's
  root and translate the language-bearing *values* - never the keys, paths, or
  structure. Call `whoami` to see the set (its `siblings` list gives each
  language's host and content root, and which is the source); call the
  `lang-status` control-API action to see exactly which pages are missing or
  stale, and re-translate that set.
- **You do not create a new language on your own.** Adding a language needs an
  operator: DNS + TLS for the new host (outside lazysite) and registering the
  host as a domain with its own `content_root` + `lang` + the shared
  `lang_group`. Only once that plane exists can you populate it.
- **Do not hand-build a language switcher or `hreflang`.** The layout receives
  `languages` from the engine and renders them; authoring your own would
  duplicate and drift.

## Extensions

Extensions are CGI scripts and tools that register themselves with the
manager through a `--describe` JSON protocol. Auto-discovery scans
`cgi-bin/` and `tools/` for scripts supporting `--describe`.

Enable or disable from the manager Extensions page, or pre-enable in
`lazysite.conf`:

```yaml
extensions:
  - cgi-bin/lazysite-auth.pl
  - extensions/form-handler.pl
  - extensions/audit.pl
```

## Logging

```yaml
log_level: INFO        # ERROR, WARN, INFO, DEBUG
log_format: text       # text or json
forward_audit: off        # also send audit entries to syslog
forward_diagnostics:      # blank = WARN and above; off, a level, or on
syslog_facility: daemon   # or local0..local7
```

Override at runtime with environment variables:

    LAZYSITE_LOG_LEVEL=DEBUG
    LAZYSITE_LOG_FORMAT=json

Logs go to `lazysite/logs/` (when writable) or stderr. Syslog forwarding
is best-effort (never blocks a request); the on-disk logs are the record.

## Theme activation

Themes live nested under a layout (the D013 model):
`lazysite/layouts/LAYOUT/themes/THEME/`, and the theme's `theme.json` must
list its layout in `layouts: [...]`. Activate by setting both in
`lazysite.conf`:

    layout: LAYOUT
    theme: THEME

After changing the layout or theme, clear the HTML cache so pages
regenerate - the manager / control API does this atomically with the
activation:

    find DOCROOT -name "*.html" -delete

Or use Manager > Cache > Clear all. For the full layout/theme model, see
[AI briefing - layouts](/docs/ai-briefing-layouts).

## Tasks

### Setting up authentication

1. Decide the auth mode: built-in or external proxy.
2. For built-in: create users with `tools/lazysite-users.pl`, create
   groups in `lazysite/auth/groups`, enable the auth wrapper as the
   Apache `FallbackResource`.
3. Add `auth: required` to any page that needs protection, or set
   `auth_default: required` site-wide. **This covers pages, not files.** A PDF, a
   source-less `.html` or an image has no front matter to inherit it, so a site
   set to `required` will still serve those to anyone with the path. Protect one
   by giving it a `read` list in `lazysite/auth/acls.json` (a folder entry covers
   everything beneath it); see *Protecting static files* in
   [Authentication](/docs/auth). Do not tell an operator their site is closed on
   the strength of `auth_default` alone - check what static files it publishes.
4. If the manager is enabled, make sure a group grants the `ui`
   capability (setup-sysop does this; further grants on the Groups page).

### Configuring a contact form

1. Write the page with `form: contact` in front matter and a `:::form`
   block.
2. Create `lazysite/forms/contact.conf`:

```yaml
targets:
  - handler: email-delivery
```

3. Create the handler on the Handlers page, or with `handler-save` /
   `save_handler` (see Forms above).
4. If using SMTP, set up `lazysite/forms/smtp.conf`.

### Setting up SMTP email delivery

1. Copy `lazysite/forms/smtp.conf.example` to `smtp.conf`.
2. For local delivery: keep `method: sendmail` and verify the local MTA
   accepts mail.
3. For remote SMTP: set `method: smtp`, `host`, `port`, TLS, and
   authentication. Store the password in `lazysite/forms/.smtp-password`
   with `chmod 600`.

### Enabling the manager

1. In `lazysite.conf`:

```yaml
manager: enabled
manager_path: /manager
```

2. Create the `sysops` group with at least one user:

```bash
perl tools/lazysite-users.pl --docroot DOCROOT group-add alice sysops
```

3. Visit `/manager` and sign in.
