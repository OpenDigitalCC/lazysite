---
id: SM1678
title: "SM1678: two pages that carry one form name share one rules file, so the handler enforces the rules of whichever rendered last"
subtitle: "The field rules a form is held to are written beside the form's conf, keyed by the form's name. A second page with a form of the same name writes the same file."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - found on 28 December 2026 while verifying SM1662 step 6, long-standing since SM934. Not changed and not built. The form-fields tool (SM1662 step 6) uses the file only when its page and content root are the ones asked for, and lists the page alone otherwise. Options below; the owner chooses."
raised: 2026-12-28
raised-by: "the lazysite dev agent, from the verifier's read of SM1662 step 6"
area: forms
---

# What was seen

When a page that holds a `:::form` block is rendered, the engine writes the form's field rules to `lazysite/forms/<form>.rules` (`_write_form_rules`, SM934 and SM1613). The file is named by the form's name, taken from the page's `form:` front matter. It records the page it was rendered from in its `page` entry (and `page_root` where the site has a content root), and a list of the fields with their rules.

Two pages that carry the same form name write the same file. A render that derives different bytes replaces it, so the file holds the rules of whichever page rendered last. The form handler (`validate_fields` in `extensions/form-handler.pl`) reads that file for every submission of the form, whichever page the submission came from, because the handler is told the form's name and a page address a submitter can choose, and it ties the rules to the name alone.

The verifier made two public pages with `form: probe` and different fields. After the second was rendered, the first page's form was held to the second page's rules: a field of the second page was required, and a choice of the second page was the only choice accepted. A page that needs a sign-in, a group or a payment can share a name with a public page in the same way, and a render by an account that may read it writes the file.

# What it means for the handler

- A submission from page A is validated against the rules of page B when B rendered last. A field that A shows and B does not declare is not checked; a field B marks required is demanded of a submitter who was never shown it; a chooser's offered values are B's.
- The rules change with who renders what and when, not with the form's own page. A cached page does not render, so which page wrote last depends on cache state.
- A rendering that is a draft writes nothing (SM1030), so a draft preview does not change the file.
- A form with no `.conf` of that name has no delivery, so the sharing matters only where both pages have a conf, which is one conf for the name.

This is long-standing behaviour. It is the same on main.

# What is not changed

Nothing is changed in the engine or the handler. The tool `publictools_form_fields` (SM1662 step 6) reads the file only when BOTH hold: its `page` entry is the one source file the engine serves the address from (`/x` is `x.md` and nothing else, `/` and `/index` are `index.md`; `x/index.md` is `/x/`'s, which the tool never asks for), and its `page_root` is the content root of the host asked for (none for a host without one). It also lists only the fields the fetched page's own form shows (the page is the authority for what is listed), and uses the file only when every name the file holds equals every name the page form carries (hidden, file and underscore names included; a repeat on either side is a difference), the fields a visitor fills are the same set, and each chooser's choices equal the page's option values in the same order. Otherwise, and when either cannot be established, it lists the page's own fields with `rules_declared: false` and returns nothing from the file.

What that rests on: the engine records `page` and `page_root` from the source it rendered (`_form_page_rel`), and the tool reads the host's content root as the engine does (a marked copy of `resolve_site_vars`'s alias override and `confine_content_root`, held to the engine by `t/unit/extensions/1695` for the primary host, a declared alias with a root of its own, an undeclared host and a base `content_root`). What it does not cover: two same-named form blocks on one page with the same field names and choices, one hidden from the anonymous viewer, could still give the hidden block's required, type, length, least, most, pattern, multiple or quantities for a field the page shows (the last block rendered wins in the file) (a page whose hidden block has other fields or choices is caught by the name and choice comparison, `t/unit/extensions/1695`); closing it was judged not cheap, since the file shows no sign of several blocks and counting blocks in the source needs another request and misses includes, components and layouts; and a page under a content root whose conf the tool reads differently from the engine in a shape the test does not hold.

# Options

1. **Refuse the clash at render.** A page that carries a form name another page already owns writes no rules and says so in the check and the log. Cheap, and changes no key, but leaves the second page with no rules at all.
2. **Key the file by form name and page.** The handler already receives `_page`, which a submitter chooses, so the key would have to come from the token (SM1673 binds a token to its form and page), not from the field. The handler reads the rules of the page the token was issued for. Larger: the token carries the page already, and the handler would need to resolve it.
3. **Make the form name unique by rule.** `lazysite check` and the editor warn when two pages carry one form name; the operator renames one. No engine change.
4. **Leave it,** and document that a form name belongs to one page.

# Related

- SM934: the rules file, written at render.
- SM1613: the file records its page.
- SM1673: a form's token is bound to its form and page.
- SM1662 step 6: the form-fields tool and the check on the file's `page` entry.
