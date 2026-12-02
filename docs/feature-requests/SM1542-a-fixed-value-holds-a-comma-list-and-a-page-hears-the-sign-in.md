---
id: SM1542
title: "SM1542: an Odoo binding's fixed value may hold commas, and a page is told when the Odoo sign-in completes"
subtitle: "Two small asks from the BOOM Lab demo shop: a quoted value in a name=value list, and a lazysite-odoo:signed-in event."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-01
raised-by: "the OOM agent (boom), building the demo shop on lazysite main (inbox 2026-12-01); decided by the release manager (n964)"
area: odoo
status-note: "SHIPPED (PENDING): BUILT on claude/n964-odoo-demo-shop-asks (for the release after 0.17.11). R1 `_split_pairs` in extensions/odoo/lib/Lazysite/Odoo/Binding.pm; R2 extensions/odoo/assets/lazysite-odoo.js. t/unit/odoo/267, 268."
---

# What was seen

R1
: `fixed: model=res.partner,fields=name,street,city` is refused with `'street' is not name=value`: the list is
  split on commas first, so a value that is itself a comma list cannot be fixed. boom's `core.read` takes
  `fields` as one comma-separated text, so a binding could not pin its field list; the lab passed `fields` as a
  request parameter, which lets a page widen what it reads within what Odoo allows the person.

R2
: After the Odoo sign-in (`data-ls-odoo-signin`) the helper reloads the page's `data-ls-odoo` regions and
  nothing else. A page with work of its own at sign-in (the shop turns the browser basket into the customer's
  quotation) had no hook, so it called `LazysiteOdoo.prompt()` itself and re-implemented the handling.

# What is asked, and what was built

R1: a quoted value
: A value may be written in double quotes, and inside them a comma is part of the value:
  `fixed: model=res.partner, fields="name,street,city"`. Inside the quotes `\"` is a quote and `\\` a
  backslash; any other backslash, an unterminated quote, text after the closing quote and an empty quoted value
  are refused, naming the field. A value not in quotes is read exactly as before, so every saved binding means
  what it meant (the existing binding tests are unchanged). The value's own check applies to the text inside
  the quotes. The parser is `_split_pairs` and serves every `name=value` list the binding parses: `fixed` (any
  value), `params` and `file_params` (their values are parameter names, which never hold a comma, so a quoted
  value is read but a comma in one is still refused). The binding is stored and read as text by the handler
  store, so the editor, the control API, MCP `save_handler` and `lazysite-handlers.pl` save and read the quoted
  form back unchanged. The Fixed parameters note in the editor and `docs/odoo` say it.

R2: the event
: Once a sign-in has succeeded, the helper dispatches a `CustomEvent` named `lazysite-odoo:signed-in` on
  `document`: through the sign-in button after the page's regions are read again (before the page leaves for a
  `data-ls-odoo-next` address), and straight away for any other successful `LazysiteOdoo.prompt()`, a page's own
  included. `detail` is `{name}`, the display name the helper already shows; never a login, a credential, a code or
  a token. It fires once per successful sign-in (the password step of a two-factor sign-in fires nothing; the
  code step that succeeds fires once) and never on a refused or cancelled one. A listener that throws does not
  undo the sign-in. `docs/odoo` and `docs/app` say it, with a three-line example.

# What a build must keep true

- Every binding that parsed before parses to the same pairs.
- No credential reaches the event's `detail`.
- t/unit/odoo/267 (the quoting, its refusals, the unquoted forms unchanged, and the editor's save and read-back)
  and t/unit/odoo/268 (the event, in node) fail on main.

Filed by the lazysite developer agent.
