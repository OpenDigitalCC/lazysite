# remap - URL remapper

Per-domain prefix redirects for a site that replaced another on the same
hostname, while links to the old site are still in circulation (notifications,
invoices, helpdesk tickets).

## What it does

- Rules live in `lazysite/remap/rules.conf`, one per line:
  `<host> <prefix> <destination> [301|302]`. File order is match order.
- A rule answers only when nothing else did: a route, a real page, a static file
  and an alias all win (`request.unmatched`, ordered after `aliases`).
- A prefix matches on a segment boundary: `/web` matches `/web` and
  `/web/login`, never `/website-terms`. The path remainder and the query are
  kept.
- The destination always comes from the rules, never from the request.
- Each redirect is recorded in the first-party access log (`rr` field); the
  manager page shows how often each rule was followed and when it was last used.
  When the last-used date stops moving, the rule can go.

## Operator steps

1. Enable "URL remapper" on the Extensions page (it is off by default).
2. Open Manager, URL remapper (needs `manage_domains`), choose a registered
   domain and add rules.

## Interface

| Kind | Name | Gate |
|---|---|---|
| Action | `remap-list` | `manage_domains` |
| Action | `remap-save` (mutates; audited by the core) | `manage_domains` |
| Manager page | `/manager/remap` | `manage_domains` |
| Hook | `request.unmatched` | - |
| Storage | `lazysite/remap/` (backup: full) | - |
| Access-log field | `rr` | - |

A scoped token may name only registered domains inside its scope; a token with
no scope reaches no domain (SM975).

## Manager page

`manager/remap.md` is the page shipped today as `starter/manager/remap.md`,
moved unchanged: it already calls `remap-list` and `remap-save` by name.
