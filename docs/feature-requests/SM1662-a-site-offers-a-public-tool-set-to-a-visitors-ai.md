---
id: SM1662
title: "SM1662: a site offers a public tool set to a visitor's AI, apart from the tools that manage the site"
subtitle: "Read tools that return what a visitor with no account can see, write tools held to the limits of the web forms, each classified read, write or sensitive, behind a switch that is off until the operator turns it on."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - filed from the owner's ruling on SM1639 of 23 December 2026 (a public tool set separate from the management tools). States what exists, what is asked, three things the door needs first, and five points for the owner. Not specified or built."
raised: 2026-12-24
raised-by: "the lazysite dev agent, from the owner's ruling on SM1639, 23 December 2026"
area: architecture
---

# Where this comes from

SM1639, ruled by the owner on 23 December 2026: a public tool set separate from the management tools; scopes follow from it. This filing is that item.

# What exists, read from the code on main (1d513962e)

- Every tool call needs a verified account. `tools/call` authenticates before it looks up the tool name and answers 401 with no user (`lazysite-mcp.pl:5025` to `:5037`). `tools/list` with no caller shows two tools, `whoami` and `describe_capabilities`, and neither can be called without a token.
- An extension adds tools through the `api_actions` hook (`lib/Lazysite/Extensions/Hooks.pm:151`). A row's gate is a list of capabilities or `ALWAYS`, and `ALWAYS` means any authenticated caller (`lib/Lazysite/ControlApi/Actions.pm:31`). There is no row for a caller with no account.
- Tools are classified in one table: read only, destructive, open world, changes access (`Actions.pm:1376`). There is no "sensitive".
- OAuth issues one scope, `mcp`. It is written into the token answer and the metadata; no code was found that checks a scope.
- The one path where the caller is a person's AI is the aiforms extension (SM1578), and its callers are accounts an operator made. Its filing says nothing is anonymous.
- What a reader with no account can already fetch over the web: `llms.txt`, `sitemap.xml` and the feeds; `/search-index` (a JSON list of searchable pages) and `/search-results?q=`; a public page's source at `/page.md`; tables marked `public` through `lazysite-data.pl`; JSON-LD built from public tables; `/.well-known/ai-partner`.
- A web form already takes a submission from a visitor with no account, under the form handler's own rate limit for each address.

# What is asked

1. **A public caller.** A request with no token may call a tool that is declared public, and no other. The `api_actions` hook gains one gate value for it, with a stated reason as `ALWAYS` has. It is a generic hook value and names no extension (ruling 370).
2. **Read tools over what is already public.** Search the site; read a page; list and read public tables; read the site's organisation entry. Each returns exactly what the web face returns to a visitor with no account, through the same gates, so a page or table that is not public cannot be reached by a tool.
3. **Write tools at the web's level.** Submitting a form that a visitor may submit on the web, through the same handler, validation, spam checks and rate limits. Nothing a visitor cannot do on the web becomes possible over a tool.
4. **Sensitive.** A fourth classification in the one annotations table, published with the others. A payment is the first sensitive tool (SM1663).
5. **Scopes that are checked.** At least: the present `mcp` scope for an account's tools, a public read scope and a public write scope. A token is refused for a tool outside its scope.
6. **A switch.** Off by default. The operator turns the public tool set on for a site and sees which tools it offers. `/.well-known/ai-partner` says whether it is on.
7. **Extensions supply their own public tools** through the hook: a booking request (SM1544), a basket and checkout (SM1663), a gallery, a calendar. The declared types of SM1639 point 2 come after refactor phase 1; until then each tool is written by its extension.

# What the door needs first

These are how the door behaves today for accounts. They become limits once a caller needs no account.

- **A rate limit at the MCP door.** None was found. A public caller needs one for each address and one for the site, counted the way `Lazysite::Egress::within_caps` callers count.
- **Client registration.** Dynamic registration is open: it requires a redirect address and nothing else, with no limit on the number of clients found. With accounts behind every token that costs little; a public scope needs a limit and a check of the address.
- **The audit log for a caller with no account.** It writes an empty user. A public call needs the address and the tool recorded so abuse can be traced and limited.

# Points for the owner

1. Whether a write with no identity is allowed at all (a form submission, as on the web), or every public write needs the person identified first. The dev agent recommends allowing what the web allows, form by form, chosen by the operator.
2. Whether the public read tools are an extension or part of core. Ruling 370 points to an extension that supplies them through the hook, with core gaining only the public gate value and the scope check.
3. Whether the public tools answer on the present MCP address or on one of their own. The dev agent recommends the present address: one endpoint for a connector, with the caller's class deciding what it lists.
4. Default limits for a public caller. The dev agent recommends starting from the form handler's limits and the payment start's (10 for each visitor and 200 for the site in an hour).
5. Whether any AI platform's requirements should be read at the source before this is specified. SM1639 records that Meta's own pages were not read.

Ruled by the owner on 25 December 2026, on point 1: a visitor's AI with no identity may do what an anonymous visitor's browser can, public forms included, under the same rate limits and spam checks ("Yes, as a browser can"). Points 2 to 5 are open.

Ruled by the owner on 27 December 2026, on points 2 to 5. Point 2: the public read tools are an extension, and core gains only the public gate value and the scope check ("An extension"). Point 3: the public tools answer on the present MCP address, and the caller's class decides what it lists ("Present address"). Point 4: the default limits for a public caller start from the form handler's and the payment start's, 10 for each visitor and 200 for the site in an hour, and the operator can change them ("Form and payment limits"). Point 5: the AI platforms' own requirements are read at the source before this is specified ("Read first"). No point is open.

# Not checked

- Meta's or any other platform's connector requirements at the source.
- Whether an MCP client in general use will call a tool with no token, or always starts the OAuth flow.
- The MCP specification's own names for a sensitive tool, if it has one.

# Related

- SM1639 (AI first), SM1631 (three faces), SM1578 (AI forms), SM1544 (booking request), SM1663 (checkout as tools), SM1664 (the pilot).
