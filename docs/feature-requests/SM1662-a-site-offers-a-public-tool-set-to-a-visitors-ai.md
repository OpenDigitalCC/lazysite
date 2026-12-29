---
id: SM1662
title: "SM1662: a site offers a public tool set to a visitor's AI, apart from the tools that manage the site"
subtitle: "Read tools that return what a visitor with no account can see, write tools held to the limits of the web forms, each classified read, write or sensitive, behind a switch that is off until the operator turns it on."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (0.17.23): steps 1 to 5 (the PUBLIC gate, the mcp_public switch, the publictools read tools, its form tool, token scopes and bounded registration). Built since and waiting for a release: step 6, a tool that lists a form's fields (ruled 28 December 2026). Step 5 and the read limits stand as built."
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

# Point 5: what two platforms ask, read at the source (27 December 2026)

Two publishers' own pages were read on 27 December 2026 through a page fetch. Each bullet is what the page says; a thing the page does not say is listed as such.

## Meta: the Muse connector guidelines

`https://platform.muse.ai/docs`, "Muse - Connector Guidelines - Meta", one page, sections 1 to 7, no date or version beyond "© 2026 Meta". The page does not call the programme a preview.

- **Classification (3.2).** Every tool is a read, a write or a sensitive write. A read changes nothing. A sensitive write is an irreversible or consequential action; a purchase and sending an email are the page's examples. A tool that both reads and writes is a write. A send, share, publish or payment is never placed in a tool described as a read or a routine edit. A tool's description is factual and tells the assistant nothing about its rules, about competitors or about what to recommend.
- **Approval (3.3, 3.4).** A sensitive write is approved by the person every time, and cannot be set to always allow. An approval covers the action and the details shown; if the price, recipient or scope changes afterwards, a new approval is needed. Nothing is added to an order without authorisation.
- **Completion (1.1, 2).** A connector covers the task to its end: checkout where needed, and confirmation. Sending the person to a web page to finish the whole checkout does not meet it. Sign-in and payment verification may need the person, and progress is kept so the assistant can resume. Guest checkout is supported where the product has it. Follow-up tasks (status, changes, cancellation, returns, refunds) are supported where the product offers them.
- **Before a commitment (4.5, 2).** The answer gives the seller, the full price and currency, recurring charges, key terms and the cancellation or refund policy. A lower price is not advertised with mandatory fees added at checkout.
- **Confirmation (2, 4.5).** Success is reported only when the provider has confirmed both the order and the payment, with a confirmed reference. A checkout link, a basket or a pending request is not called a confirmed order. Before a retry the original's status is checked, and duplicates are prevented. A receipt or an equal record is given, and a route to support, disputes and refunds.
- **Value (1.2).** A connector improves on the browser by better information, account access, more reliable actions or fewer steps. A read-only connector can qualify. A wrapper around public pages, or a list of links, is not enough.
- **Data (4.2 to 4.4).** The minimum data for each tool; kept only as long as needed; each person's data kept apart; no credential, payment data or secret in a prompt, a tool description or answer, a URL, analytics or a log.
- **Submission and review (5, 6).** A connector lists at most 200 tools. The submission gives the endpoint, the authentication setup, the scopes asked for and credentials; documentation for each tool with its inputs and outputs, its read, write or sensitive class, permissions, side effects, errors and rate limits; business verification; a data processing questionnaire; and a test account that reaches every tool and does not depend on a code by SMS or email, a link by email or an interactive second factor. For a transaction tool it explains how checkout is tested without a real charge. The review is a risk assessment, a review of each tool's class, and an end-to-end test that checks a sensitive write asks for approval every time. Meeting the guidelines does not guarantee approval.
- **Not on the page:** the transport, an MCP specification revision, discovery endpoints, whether an endpoint with no authentication is accepted, the OAuth grant or registration, whether scopes must be enforced for each tool, tool naming, the MCP annotation fields, rate limit values, an error format, and testing with one's own testers before going live.

## Anthropic: the Claude connector directory

`https://claude.com/docs/connectors/building`, `.../building/submission`, `.../building/review-criteria` and `.../building/authentication`, no date on any. The directory's terms and policy are on another host and were not read.

- **Endpoint.** A remote server at an `https://` address, on Streamable HTTP; the older HTTP with SSE is being retired.
- **No authentication is accepted** for public data: the submission checklist says OAuth 2.0 where tools act on a person's account, "or no authentication for public data". With OAuth: PKCE S256, discovery from a `401` with `WWW-Authenticate: Bearer resource_metadata=...`, and registration by a client ID metadata document or dynamic registration.
- **Tools.** Every tool has a `title` and the hint that applies, `readOnlyHint: true` for a read and `destructiveHint: true` for a tool that changes or deletes. A name is at most 64 characters. One tool that takes both safe and unsafe methods is rejected. A description says exactly what the tool does and when to call it, and does not promote a product or tell the assistant to call other tools. A tool answer is limited to about 150,000 characters and a call to 240 seconds in the hosted apps.
- **Money.** The review criteria list as not accepted a connector that transfers "money, cryptocurrency, or other financial assets". Nothing else is said about purchases. Whether a checkout tool counts as a transfer of money is not stated.
- **Confirmation.** The client may use the hints to decide when to ask the person; the pages state no rule for a purchase.
- **Data.** No conversation data beyond what the tool needs; the server calls its own service, and its domain should match it.
- **Submission.** A documentation address, a privacy policy address, a support contact and an icon; every tool run through the MCP Inspector or as a custom connector first. A test account is asked for only in the fuller review.

## What this changes in the specification

1. **Three classes that are published and true.** Asked item 4 stands, and is stricter than written: every public tool is a read, a write or a sensitive write; a tool that reads and writes is a write; the class is in the annotations table, in the tool's documentation and in the MCP hints (`title`, `readOnlyHint`, `destructiveHint`). A test holds the three together for every public tool.
2. **A payment start is a sensitive write and carries what it commits to.** The answer that precedes it gives seller, full price, currency, recurring charges, terms and the refund policy; the start names the amount it was approved for by reference to the priced basket, and is refused when the basket's price has changed since (SM1663 already refuses an amount in the call; the changed-price refusal is added there).
3. **Confirmed means settled.** A confirmation tool answers confirmed only for a settled payment, with a reference; a pending payment is answered as pending. A second start with the same key answers the first (SM1663 has this).
4. **No link in place of an answer.** A public read tool returns the content, not an address to browse to. The page tool returns the page's text.
5. **Names and limits.** A public tool's name is at most 64 characters; a site's public set stays far below 200; no public tool takes a method parameter.
6. **A test mode that charges nothing** is already ruled for SM1663 (the simulated provider), and is what Meta's submission asks to be explained.
7. **Nothing in a log, an address or an answer that is a secret or payment data.** The audit line for a public call carries the address and the tool, not the arguments of a payment.
8. **The public caller with no token is accepted by one platform and not addressed by the other.** The ruling of 25 December stands. A site that applies to Meta may need to give its test caller a credential; that is for the application, not for this build.

Two things for the owner to know, not to rule now:

- **Refunds and cancellations.** Meta asks for them "where your product offers them". SM1663 leaves them out by the ruling of 27 December; a later item adds them before an application to Meta.
- **The Claude directory and a checkout tool.** Its criteria do not accept a connector that transfers money. A site with checkout tools may not be listable there; it can still be added by a person as a custom connector. This does not change the build.

# Specification (27 December 2026)

Written from the rulings of 25 and 27 December and the two platforms' pages above. The code facts are from a read of main at db75a9223 by a search agent on 27 December 2026; each is re-read where it is changed, and the line numbers are a guide.

## How the door works today

- `tools/call` verifies the bearer before it looks the tool up, and answers `401` with no user (`lazysite-mcp.pl`, `verify_bearer` then `send_401`, about lines 5029 to 5047). The order is deliberate (SM521): a name that exists and one that does not answer alike.
- `tools/list` with no caller lists `whoami` and `describe_capabilities` (`%INTROSPECTION_TOOLS`, `tool_list`).
- An extension's row with `gate => 'ALWAYS'` becomes a tool that needs the `mcp` capability and nothing else; it still needs a verified account (`declared_tools` in `lib/Lazysite/ControlApi/Actions.pm`, `_tool_callable`).
- A row's keys are a fixed set (`%ROW_KEY`, `lib/Lazysite/Extensions/Hooks.pm`), checked when the hook index is built and again when the row is declared. There is no key for a title, and none for sensitive.
- A token record holds `partner`, `exp`, `refresh_hash` and `refresh_exp` (`lib/Lazysite/Auth/OAuth.pm`). `scope => 'mcp'` is a literal in the token answer; nothing stores or compares it.
- `send_401` writes no audit line.
- The visitor's address has one reader, `Lazysite::Util::request_address` with the site's `trusted_proxies`.
- `/.well-known/ai-partner` is built by `_ai_partner_doc` (`lazysite-processor/output.pm`); no hook adds to it.
- The rules for what a visitor with no account may read live in the processor's parts (`_scan_hidden`, `check_auth`, `_source_alternate`, `resolve_scan`). They have no twin in the `Lazysite::` tree, and ADR 0001 keeps it so. Tables do: `Lazysite::Data::Access::may_read`.

## Core: six generic changes, none naming an extension

**C1. A gate value `PUBLIC`.** An `api_actions` row may say `gate => 'PUBLIC'` with a `public_reason`, as `ALWAYS` has `always_reason`. A `PUBLIC` row must have `mcp`, `title`, `description` and `input_schema`. Two new row keys: `title` (one line, at most 80 characters) and `sensitive` (0 or 1; needs `mutates`). The tool name is at most 64 characters. Both validators (`_validate_api_actions`, `declare_action`) refuse a row that breaks these. On the control API a `PUBLIC` row behaves as `ALWAYS`: a verified caller, as today.

**C2. A switch, `mcp_public`, in `lazysite.conf`, off by default.** With it off every answer of the door is byte for byte what it is today, and a test holds that. `/.well-known/ai-partner` gains one key, `public_tools`, true or false, from the switch.

**C3. The public caller at the door.** With the switch on:

- `tools/list` with no bearer lists the two introspection tools and every `PUBLIC` tool of an enabled extension. A verified account with `mcp` sees them too.
- `tools/call` with **no bearer at all**, naming a `PUBLIC` tool of an enabled extension, runs it. Any other name answers the `401` of today, the same for a tool that exists and one that does not. The public names are the ones `tools/list` already publishes, so nothing new can be learned from the difference.
- A request that **carries a bearer that does not verify** answers `401` as today and is never run as public. A broken credential is not quietly made anonymous.
- The handler's context is `user => ''`, `caps => {}`, `groups => []`, `reach => {}`, `public => 1`, `ip`, `channel => 'mcp'`. No account's groups are loaded. A verified account calling a `PUBLIC` tool gets the same context with its `user`; the handler grants it nothing more.
- The maintenance answer, argument validation and the disabled-extension refusal apply as for any tool.

**C4. A limit at the door, and an audit line.** Before a public call runs, core counts the calls of the last hour for the caller's address and for the site, by class, and refuses through `Lazysite::Egress::within_caps` with a refusal of kind `rate`. Defaults, in `lazysite.conf`, changeable by the operator:

- a write or a sensitive write: 10 for each address and 200 for the site in an hour (as ruled);
- a read: 120 for each address and 2,000 for the site in an hour (see the first point below).

A call that reaches the count, a read included, writes one line to the audit log: empty user, action `public-call`, the tool, the address, `ok` or `fail`, origin `mcp`. A refusal by the limit is written once for an address in an hour. Arguments are not written. The count is kept in a file of the engine's own under `lazysite/`, written under a lock and pruned by the hour; a count that cannot be read refuses the call.

**C5. Classes published and held true.** The annotations table gains `sensitive`. `tools/list` publishes for every tool `title` where the row has one, and for a sensitive tool `destructiveHint: true` and `sensitiveHint: true`. A tool with `mutates` is never published as read only. A lint holds: every `PUBLIC` row has a title and a class, and no `PUBLIC` row takes a parameter named `method`.

**C8. A refusal may say it can be retried.** The door marks every refusal as not to be retried unless its kind is in a fixed list. A handler's refusal may carry `retryable`, and the handler's value wins over the door's own. The door's own limit refusal (C4) is retryable. Found by the review of SM1663; built with C3.

## Core, second step: scopes and registration

**C6. A scope that is stored and checked.** A token record gains `scope`. The authorisation request may ask for `mcp`, `public:read` or `public:write`; a record with none is `mcp`. At `tools/call` a token's scope must cover the tool: `mcp` covers the account's tools and the public ones, `public:write` the public tools, `public:read` the public reads. Outside its scope the call is refused with a named refusal. The metadata lists the three. A caller with no token needs no scope; these exist for a platform that insists on a credential.

**C7. Registration is bounded.** Dynamic client registration refuses a redirect address that is neither `https` nor a loopback address, refuses past a number of registrations from one address in an hour and past a total for the site, and writes its audit line as today.

C6 and C7 are built after C1 to C5 and the extension, and are not needed by the pilot.

## The extension: `publictools`

Off by default, as every extension. It declares `PUBLIC` rows and holds no rule of its own about what is public.

**How it reads.** It asks the site's own engine, as a child process, the request an anonymous browser would make: no cookie, no credential, the caller's address as the peer. What comes back is by construction what the web face returns, through the page's own gates, the ACL store, drafts and `search: false`. A page that answers anything but `200` to that request is answered as not found, with no reason. This keeps one copy of the rules, in the processor, and loads nothing of the processor into the manager's process.

```datatable
columns: Tool | Class | What it asks | What it returns
widths: 4.2cm | 1.8cm | 4.5cm | X
bold: 1
---
`publictools_search` | read | `/search-results` data for `q`, by the engine's own scan | at most 20 hits: address, title, description, date
`publictools_read_page` | read | `<page>.md`, the source alternate | title, subtitle, date, author and the prose, cut at a stated length with a mark that it was cut
`publictools_list_tables` | read | the tables marked public | name and columns of each
`publictools_read_table` | read | `Lazysite::Data::Tables::resolve_binding` as a caller with no user and no groups | rows, with a row limit and a mark that more exist
`publictools_site` | read | the site's organisation entry and `site_url` | name, address, contact as published in the site's JSON-LD
`publictools_submit_form` | write | a POST to the form handler as a browser makes it | the handler's answer: accepted, held for confirmation, or refused with the field
```

- A read returns content, never only a link. Each answer carries the page's address as a field beside the content.
- `publictools_submit_form` reaches only a form the operator lists in the extension's settings. The handler's validation, spam checks, confirmation step and rate limit apply unchanged, counted against the caller's address. The door's write limit applies first.
- No tool takes a file path, a method or an address outside the site.
- Answers are cut to a stated size, well below a client's limit for a tool answer.

Extensions add their own `PUBLIC` rows through the same hook: the payments extension's price, start, status and confirmation (SM1663), a booking request (SM1544).

## Order of building, each with its own test seen red first

1. C1 and C5: the gate value, the two row keys, the validators, the annotations, the lint.
2. C2, C3 and C4: the switch, the public caller, the limit, the audit line, the `public_tools` key.
3. The extension's five read tools.
4. `publictools_submit_form`.
5. C6 and C7.

Each is its own branch, reviewed by a separate verifier from the code alone. Steps 1 to 4 are what the pilot (SM1664) needs.

## What a test must show

- Switch off: every door answer equals today's, compared whole.
- No bearer and a public tool: it runs. No bearer and a tool that is not public, and a name that does not exist: the same `401`.
- A bearer that does not verify and a public tool: `401`.
- A page with `auth`, `auth_groups`, a payment, an address rule, an ACL rule, a draft, and `search: false`: none is found by search or read by `publictools_read_page`. A table not marked public is not listed or read.
- The eleventh write in an hour from one address is refused; so is the write past the site's limit; a count that cannot be read refuses.
- The audit log holds one line for each public call, with the address and the tool and no argument.
- A form not listed in the settings cannot be submitted; a listed form's own limit still refuses.
- With the extension off, each of its tools says the extension is off.

## Points for the owner

1. **A separate limit for reads.** The ruling gives 10 for each visitor and 200 for the site in an hour. Applied to every call, the pilot's own task (search, read, basket, read, start, several status checks, confirmation) passes ten. This specification applies the ruled figures to writes and sets 120 and 2,000 for reads. If the ruled figures are meant for every call, the pilot needs them raised on the edge site.
2. **Scopes after the pilot.** C6 and C7 are placed last, since a caller with no token needs no scope. If they are wanted before any public tool is switched on anywhere, they move ahead of step 2.

# Built on 27 December 2026: step 1 (C1 and C5)

Built on the branch `claude/sm1662-an-extension-tool-can-be-declared-public`. Who may list or call a tool is unchanged, and `tools/list` carries a new `sensitiveHint` field on every tool. For a caller with no account: `tools/list` with no bearer lists the two introspection tools, and `tools/call` with no bearer answers the `401` of today, the same for a public tool, a capability tool and a name that does not exist.

Built:

- A gate value `PUBLIC` on an `api_actions` row, with a `public_reason`, in `_validate_api_actions` (`Lazysite::Extensions::Hooks`) and in `declare_action` (`Lazysite::ControlApi::Actions`, the second wall). A `PUBLIC` row must have `mcp`, `title`, `description` and `input_schema`, takes no `cookie_cap` and no parameter named `method`; `public_reason` without `PUBLIC` and `always_reason` with it are refused.
- Row keys `title` (one line, 1 to 80 characters, no control character, only on a row with `mcp`) and `sensitive` (0 or 1, needs `mutates`). A tool name of more than 64 characters is refused on every row.
- A `PUBLIC` row is gated as an `ALWAYS` row on both doors: `%GATE` holds `ALWAYS`, `caps` is empty, so a verified account is needed and on the MCP door the `mcp` capability. `declared_tools` carries `public`, `title` and `sensitive` on the tool for the next step.
- The annotations table (`mcp_annotations`, the default row and the comment on `%OWN_ANNOTATE` in `lazysite-mcp.pl`) has a fifth slot, `sensitive`. `tools/list` publishes `title` (as the tool's and as `annotations.title`) where the row has one, `sensitiveHint` on every tool, and `destructiveHint: true` on a sensitive tool. A tool with `mutates` is not published read only; the test holds it.
- Lint `t/lint/1037` holds every `PUBLIC` row to a title, a `public_reason`, no `sensitive` without `mutates`, and no `method` parameter, and proves itself on fixture rows.
- Tests: `t/unit/extensions/1662`. Pins of the annotation shape in `t/unit/extensions/72`, `t/unit/lib/200` and `t/unit/manager/112` gain the fifth slot. `t/unit/odoo/136` now asserts that every Odoo tool carries `sensitiveHint`, false, then sets it aside so the rest is compared with the 0.16.7 capture as it was.

Not built: C2, C3, C4, C6, C7, C8 and the extension. No shipped extension declares a `PUBLIC` row.

Seen and left:

- `Lazysite::Extensions::Declared::check_declared` reads a gate only when it is a list of capabilities, so it needed no change for `PUBLIC`.
- `sensitive` is a declared row's flag only: core's own actions carry `0` in the fifth slot, and a core action cannot declare it.
- Lints 14 and 23 class a declared row with no capability by its `always_reason`, so the first shipped `PUBLIC` row will need them extended, with `public_reason` held to the same length check. That belongs to step 2.
- The brief's wording for the lint, "has both no `mutates` and `sensitive`", was read as `sensitive` without `mutates`, since a plain read has neither and is a valid class.

# Built on 27 December 2026: step 2 (C2, C3, C4, C8)

Built on the branch `claude/sm1662-a-caller-with-no-account-may-call-a-public-tool`, on top of step 1. With `mcp_public` off (the default) every answer of the door is what it was; `t/unit/mcp/1675-the-door-with-the-public-switch-off-answers-as-before.t` holds thirty-two answers whole, captured from the unchanged door in the branch's first commit.

Built:

- C2. The switch `mcp_public` in `lazysite.conf`, read by `Lazysite::Util::service_enabled` as `mcp_enabled` is. `/.well-known/ai-partner` (`_ai_partner_doc`) gains `public_tools`, true or false, read by `_conf_flag_enabled` as its other flags are, so the processor loads nothing of the `Lazysite::` tree. The `initialize` instructions and `modes.mcp` gain a sentence only when the switch is on; with it off their text is as it was, and it is true.
- C3. In `lazysite-mcp.pl`: the loader copies `public` and `sensitive` to the tool, and a `public_enabled` closure that asks `Lazysite::Extensions::Declared::action_enabled` (new; `run_action` uses the same `_extension_state`). `tools/list` with no `Authorization` header lists the public tools of enabled extensions with their real descriptions; an account's listing is unchanged, and so is the listing for a header that does not verify. `tools/call` with no header, naming a public tool of an enabled extension, runs `_public_call`; every other request with no verified account is the one `send_401`, and any header sent that does not verify (tested on the header, not on the outcome, so `0` and an empty-looking `Bearer` count) is never public. The handler is run through `_run_declared` with `user => ''`, `caps => {}`, `groups => []`, `reach => {}`, `public => 1`, the address and `mcp`.
- C4. `lib/Lazysite/PublicCalls.pm` (new; own test) counts the last hour for the address (an IPv6 address by its /64) and the site, by class, in `lazysite/logs/public-calls.tsv` under a sidecar lock, and refuses through `within_caps`. Settings `mcp_public_write_per_address_hour` 10, `mcp_public_write_per_hour` 200, `mcp_public_read_per_address_hour` 120, `mcp_public_read_per_hour` 2000, whole numbers 1 to 100000, else the default (said in the log once an hour). A counter that cannot be read or written refuses with kind `cannot-tell`. The refusal for a limit is a JSON-RPC error with `data.kind` `rate`, `retryable` true and `retry_after`. One `public-call` audit line for each call that reaches the count (one that ran, one the handler refused, one refused for its arguments, a crash); the refusal by a limit is written once for an address, class and hour, and a count that cannot be taken once an hour. Not written: a call refused for maintenance, for `instance_wide` or for arguments that are not an object, a `401`, and anything with `audit_trail: off`. The module is listed under the `logs` store in `Lazysite::Stores`.
- C8. `_tool_answer` takes a handler's `retryable` (0 or 1) over the door's rule by kind; any other value is ignored and the rule stands. The account path shares the function.
- Lint 23 classes a declared row with no capability by its `always_reason` or its `public_reason`, held to the same length, with the classing shown on fixture rows. Lint 14 reads no reason: it reads the gate tables, in which a `PUBLIC` row is `ALWAYS`, so it needed no change.
- Documents: `docs/SECURITY.md` (a register entry), `docs/FEATURES.md` (Part VII), `ai-connector-tools.md` (a section "Public tools") and `ai-connector-setup.md`.

Every per-account gate between `verify_bearer` and the run, and what the public caller gets:

```datatable
columns: Gate | For the public caller
widths: 5cm | X
bold: 1
---
The interactive manager account (`manager_ui` and `ui`) | Cannot apply: there is no account and no capability.
The `mcp` channel capability | Replaced by the test that the tool is public and its extension is on.
The tool's capability (`cap`, `cap_also`, `cap_path`) | Cannot apply: a `PUBLIC` row has no capability, so `declared_tools` gives `cap` undef; a declared tool has no `cap_also` or `cap_path`.
The path-aware gate and the carve-outs (`path_aware`, `path_args`) | Cannot apply: a declared tool is never `path_aware` and declares no `path_args`.
The scope pass (`dav_scopes`, `$CALL_SCOPES`) | Cannot apply for the same reason; `$CALL_SCOPES` is set to an empty list, so a walk that reads it reaches no domain.
`instance_wide` | Applied: refused for the public caller, before the count, with `-32002` and no audit line.
The data and file globals (`CALLER_SCOPES`, `CALLER_CONFINED`, `CALLER_CAPS`, `token_caps`) | Applied: set to a confined caller with no scope and no capability.
`setup_context` | Called with an empty user. It sets, for nobody: `Manager::Files` (`DOCROOT`, `LOCK_DIR`, `auth_user` empty, `action`), `Themes`, `Nav`, `Layouts`, `Domains`, `Data` (`DOCROOT`, `auth_user` empty), `Common` (`DOCROOT`, `action`), `SitePackage`, `Extensions`, `Notices`, `Handlers`, `Artifact` (each its root) and the access module (`DOCROOT`, `auth_user` empty, `token_auth` 1: never an operator). `@user_groups` is emptied after it. No account's settings are loaded and the users tool is not run. A verifier found the first build left the access module's `token_auth` unset, so `_is_operator` and `may_read_any_rule` answered yes; a test now holds 0 and 0 on a site with and without a manager group.
`validate_args` | Applied, after the count (so a call with bad arguments spends the budget and is logged), with a constant detail in the audit line.
The maintenance answer | Applied with no capability held, before the count.
```

Not built: C6, C7, any extension.

The per-address count is only as true as `trusted_proxies`; see the point for the owner under Seen and left.

Seen and left:

- The brief's order for the run was validate, maintenance, then the handler. The count is placed before validation so a flood of calls with bad arguments is counted and logged as any other; maintenance and `instance_wide` refusals come before the count, and write no audit line. Whoever reviews this may want either ordering held by a test; the present one is.
- The filing's C3 says a verified account calling a `PUBLIC` tool gets the same context as the public caller, with its `user`. The step's brief says unchanged path. It is unchanged: that account's context has no `public` key and carries its groups and reach.
- `Lazysite::Extensions::Hooks::call_hook` logs a handler's death message at WARN; a handler that puts its argument in its own `die` text writes it there. For a public caller the answer says only that the tool cannot run now.
- The 401 for a header that is present is decided by whether `HTTP_AUTHORIZATION` or `REDIRECT_HTTP_AUTHORIZATION` holds anything. `verify_bearer` and `send_401` use `||`, so a header of `0` is read there as none; the door's new test does not.
- `public_tools` in ai-partner is true only when `mcp_enabled` and `mcp_public` are both on (a verifier's point; the first build followed the switch alone). With `mcp_enabled` off a POST to the endpoint is a 200 with -32601, not a 404.
- For the owner: the per-address count reads the one address reader, `Lazysite::Util::request_address`, which under the default trust set believes `X-Forwarded-For` from any private peer. A site whose web server reaches the engine from a private address that is not its proxy must set `trusted_proxies`, or a visitor can change the address it is counted under, the per-address limit is evaded and only the site limit holds. A test pins both halves (a public peer's header is ignored, a private peer's believed); the manual and `docs/SECURITY.md` say it. Whether the default trust set should stay is the owner's.
- `log_event` now makes every control character in an extra's value a space and cuts a value at 1000 characters; a public call's hook death is logged with no death text. A public tool counts as open only when `Hooks::hook_ready` (shared with `call_hook`) says it would run.
- A counter's torn last line is dropped, a read error or a file over 16 MiB refuses, the lock is waited ten seconds and then a retryable `busy`, the settings' maximum is 100000, and the counter's log lines are written once an hour.
- `params` that is not an object is refused with -32602 for every method before authentication.
- `audit_trail: off` also stops the `public-call` lines.
- Left by the second security read, each smaller than a fault that holds the step: a public tool whose module does not compile is still listed and counted, and answers `cannot run now` (readiness cannot know without loading it); the once-an-hour record of what was logged is rewritten with no lock, so calls at one moment can say a line more than once an hour; `log_event` cleans C0 controls and DEL only, so U+0085, U+009B and U+2028 pass in an account's death text; a held counter lock keeps a worker up to ten seconds for each public call; and `call_hook` reads `public` from its last argument, so a sign-in provider's session record with a truthy `public` field would lose its death text in the log.
- Uncertain tests do not skip: the one line the door writes when a tool's run dies (`tool died`) cannot be provoked through a handler, since the loader catches a handler's death, so the test reads the source of `_public_call` for it.

# Not checked

- Any platform other than these two.
- The Claude directory's terms and policy, and its seven compliance acknowledgments.
- Whether an MCP client in general use will call a tool with no token, or always starts the OAuth flow (SM1664 point 2 proposes a client; the pilot shows it).
- Whether the present MCP endpoint passes either platform's onboarding.

# Related

- SM1639 (AI first), SM1631 (three faces), SM1578 (AI forms), SM1544 (booking request), SM1663 (checkout as tools), SM1664 (the pilot).

# Built on 28 December 2026: step 3 (the `publictools` extension's five read tools)

Built on the branch `claude/sm1662-the-publictools-extension-reads-what-a-visitor-can`, on top of step 2. Core is not changed. With the extension off (the default), or with `mcp_public` off, nothing in the door changes; with both on, a caller with no account may call the five tools.

Built:

- `extensions/publictools.pl` and its payload `extensions/publictools/lib/Lazysite/Publictools/`: a contract extension, off by default, with five `PUBLIC` rows (`publictools_search`, `publictools_read_page`, `publictools_list_tables`, `publictools_read_table`, `publictools_site`), each a read with a title and a `public_reason`. Four settings in `lazysite/publictools.conf`, each with a default and a hard maximum, a value outside it reported as a fault and never replaced by a guess: page text 20000 characters (at most 100000), rows 50 (200), child time 10 seconds (30), child output 1024 KB (4096).
- The two page tools run the site's own engine as a child process, found by `Lazysite::Paths::find_processor` (no third finder): a GET of `/search-results?q=` or `<page>.md`, no cookie, no credential, `REMOTE_ADDR` the caller's address. The child's environment is a new hash made from an allow-list, never the door's with names removed. List-form exec, its own process group, a time limit, a cap on the bytes read, kill and reap. Anything but a `200` (and, for a read, a `text/markdown` answer) is `not-found` with a fixed sentence; a redirect is not followed. A page address is validated before anything runs and is only ever a request path.
- The table tools ask `Lazysite::Data::Access::may_read` with `{ user => '', groups => [] }`, which is what a page binding asks of a visitor, then `resolve_binding` with the same identity, so the table's `public`, its read list, its row condition and its dated-row window apply; the data extension must be on. A table that cannot be read answers as one that does not exist. Rows carry the declared columns only.
- `publictools_site` returns the organisation entry (`Lazysite::Data::StructuredData::organisation`, from the site's own details, under the rule the page's JSON-LD uses) and `site_url`.
- Every answer is bounded, and every tool answers a verified account as it answers the public.
- Documents: the security register, the features list, the connector manuals. The payload is classified in `dist/config/classification.json`; lint 98's token-reachable count moves from 174 to 179 for the five rows.
- Test: `t/unit/extensions/1677-the-public-tools-read-what-a-visitor-with-no-account-can-read.t`, against the real door and the real engine; ten sabotages, each seen red and restored.

Not built: `publictools_submit_form` (step 4), C6 and C7.

Seen and left:

- **A page behind a payment IS found by the engine's search**, which the specification's "none is found by search" says it is not. `_scan_hidden` (`lazysite-processor/sources.pm`) leaves out `auth`, `auth_groups`, an ACL read list, an address rule, a draft and, by the filter, `search: false`; it has no test for `payment: required`. The starter's `/search-results` therefore shows a paid page's title and an excerpt of its text to a browser with no account (the page itself answers `402`), and `publictools_search` returns what that page shows. The extension was not made to differ from the engine, and its test leaves the paid page out of the search assertion with a comment; reading the paid page is held to answer as an absent page. The change is in the scan, which is core and was not part of this step. It is filed as SM1672 for a ruling. The tool's own descriptions say that a paid page may be listed and cannot be read.
- The brief said a table has "hidden columns" that apply as on a page. A descriptor has no such thing: it has `where:` (the row condition), and a page binding returns every column of a row, the stamp columns (`created_by`, `created_at`) among them when `timestamps` is on. The tool returns the declared columns only, which leaves those out; that choice is the extension's, not the page's.
- A draft is declared in the ACL store (`"draft": true` on an entry), not in a page's front matter; a page with `draft: true` in its front matter is an ordinary page.
- Search reads the starter's result markup. A site that changed `search-results.md`'s markup gets no hits, not a wrong answer.
- A search with a quoted or accented term, an ampersand or a space travels percent-encoded; a term with a control character (a newline included) is refused before any child runs.
- The engine writes its own log lines for the child's request (a refusal by address names the request path). The path is validated to safe characters; the search term is not logged by the engine at the default level (shown by the test). The extension writes nothing.
- A verified account's call runs the same code with `ctx.user` set; nothing reads it. A change that did would be caught by the account-as-public subtest and the sabotage of passing the name to the engine.
- Left by the security read of this step, none a fault that holds it: the source alternate returns a public page's text as authored, so template conditions and comments in it come back, as they do to a browser that asks for `/page.md`; nothing bounds how many engine processes public calls start at one moment beyond the hourly counts and the web server's own worker limit; an absent page answers some tens of milliseconds slower than a gated one, which tells a caller only that the page exists, as the web's own `302`, `402` and `403` do; and a child that starts a session of its own would escape the group kill (not probed).

# Built on 28 December 2026: step 4 (`publictools_submit_form`)

Built on the branch `claude/sm1662-a-visitors-ai-submits-a-form-the-operator-listed`, on top of step 3. Core is not changed, and neither is the form handler (`extensions/form-handler.pl`): the tool is one more client of it, and every rule the handler applies to a browser applies to the tool. With the extension off (the default), `mcp_public` off, or no form listed, nothing a caller can do changes.

Built:

- One more `PUBLIC` row in `extensions/publictools.pl`, `publictools_submit_form`: `mutates` (class write, so the door's write limit is charged before it runs), not `sensitive`, with a title and a `public_reason`. Arguments `page` and `fields`, no other. A new setting, `publictools_forms` in `lazysite/publictools.conf`: the names of the forms offered, empty by default (the tool then answers every call as a page that does not exist and runs no child), at most 50 names of letters, digits, `_` and `-`; a malformed list is a reported fault, as the other settings are (`cannot-tell`).
- The tool makes a browser's two requests as child processes (`Lazysite::Publictools::Child`, extended with a POST: a method, a content type, a body as the child's STDIN through an unnamed temporary file, an `Accept`; the allow-list, the time limit, the output cap and the group kill are unchanged). First the rendered page, anonymous, through the engine; anything but a `200` of `text/html` is the same `not-found` step 3 gives. From its HTML it takes the form's hidden `_form`, `_page`, `_ts`, `_tk` and its action. Then it waits until the token is three seconds old (a sleep of at most four seconds), and posts to the form handler, found by `Lazysite::Extensions::locate` as the handler's other callers find it, the protocol fields exactly as the page gave them, `_hp` empty and the caller's fields. No cookie, no `Authorization`, no forwarded header; `REMOTE_ADDR` is the caller's address as the door worked it out; `HTTP_ACCEPT` asks for JSON.
- `fields` is validated before anything runs: an object of at most 50 fields, a name of `[A-Za-z0-9][A-Za-z0-9_.-]{0,63}` (so no name begins with an underscore and the caller cannot set `_hp`, `_form`, `_ts`, `_tk` or `_page`), a value a text of at most 5000 characters with no control character but tab and line breaks, the whole at most 50000 characters; a number, boolean, list or null is refused. One fixed sentence that repeats no argument. `page` goes through the same function as `publictools_read_page`.
- A page with no engine form is refused `no-form`, with more than one `several-forms`, with an action that is not exactly `/cgi-bin/form-handler.pl` (method POST) `unavailable`, all with fixed sentences and before any POST. A form whose `_form` is not in the list is `not-found`, the same answer as an absent page (compared whole in the test); so is a gated page.
- The answer is `accepted`; `held` (a confirmation message was sent, nothing is delivered until its link is followed); or a refusal of kind `invalid` (with `field`, the field the handler named, and its sentence), `rate` (with `retry_after` in minutes and `retry_unit`), `maintenance` or `unavailable`. A token failure is the tool's fault and is `unavailable` and retryable. A POST that timed out is `unavailable` and not retryable (it may have been delivered). The token, the handler's raw output, a header and a redirect target are never returned.
- Documents: the security register, the features list, the connector manuals, one CHANGELOG line. Lints 58, 92 and 98 name the sixth row (98's token-reachable count moves from 179 to 180). Test 1677's `tools/list` assertion names six tools.
- Test: `t/unit/extensions/1678-a-visitors-ai-submits-a-listed-form-as-a-browser-would.t`, against the real door, the real engine and the real form handler, with a stub engine and a stub handler where the child itself is under test; four sabotages, each seen red and restored.

Not built: C6 and C7 (step 5).

Points for the owner:

- The tool waits about three seconds in a worker for each submission. The handler refuses a submission younger than three seconds, and the tool does not change that. One worker is held for the wait; the door's write limit (10 an address and 200 a site an hour) bounds how often.
- A form's fields are learned by reading its page (`publictools_read_page` returns its text, with the form block). The tool does not describe a form.
- File uploads are not offered, and a form's own hidden fields (a `type: hidden` field the author gave a value) are not sent: the tool posts the protocol fields and what the caller sent.

Seen and left:

- The brief said a page with more than one form is refused. Every page the starter's layout renders holds the layout's own search `<form action="/search-results">`, so counting every `<form>` would refuse every page. The tool counts the forms the engine wrote, which are those that hold the hidden `_form` field; other forms are ignored and nothing is posted to them.
- The brief names a refusal kind `spam`. The handler never refuses for spam: a suspect submission is stored, flagged as quarantined, and answered as accepted, as a browser is thanked. So `spam` is never returned and a quarantined submission is `accepted`. The handler's honeypot and token refusals say only "An error occurred", the sentence every non-`USER:` rejection carries (a missing method, a form that is not configured too), so those are answered `unavailable` and retryable.
- The handler's JSON carries a sentence and no code (its no-JavaScript redirect carries the code). The tool matches the sentence whole against the handler's own table (`%REFUSAL_SAID`), and the test reads that table from the handler's source and fails if a code is added that it has not decided. A sentence that matches none is `unavailable`. Asking for the redirect form instead would give exact codes but not the sentence; the brief chose JSON.
- `retry_after` is in minutes, as the brief says, and says so in `retry_unit`; the door's own `retry_after` on its rate error is in seconds.
- The setting is `publictools_forms`, not `forms`: every other key of this extension begins with `publictools_`, and the brief's `forms` was given the same prefix.
- In maintenance the door refuses a public call before the tool runs (`send_maintenance`), so the handler's own maintenance refusal is reached only if maintenance begins between the door's check and the handler's. The test holds the door's refusal (no child, nothing stored) and the mapping of the handler's maintenance sentence separately.
- A checklist's quantity fields (`field~qty~option`) cannot be sent, because a name holds no `~`.
- Left by the security read of this step, none a fault that holds it: a call holds one web worker for the wait and two engine processes, and only the hourly counts (10 an address, 200 a site) bound how many at once; the handler's "An error occurred" is answered retryable, though the handler says it for any unexpected failure too, so a retry after a failure part-way through delivery could deliver twice (not shown); and a confirmation form mails whatever address the caller names, bounded by the form's own limit and the door's, which is no wider than a browser has.
- Two things about the form handler itself, seen by a direct POST and unchanged by this work, are filed as SM1673: its time token is bound to no form or page, and it answers with its extension switched off.

# Built on 28 December 2026: step 5 (C6 and C7)

Built on the branch `claude/sm1662-a-tokens-scope-is-stored-and-checked`, on top of step 4. With no scope asked, every token and every request behaves as it did: the whole flow is held against golden answers captured before any change (`t/unit/oauth/06`), and a store written by the earlier code works unchanged.

Built:

- **C6, asking.** The authorisation request's `scope`: absent or empty is `mcp`; one of `mcp`, `public:read`, `public:write`; or a space-separated list of known ones, granted as the widest (`mcp` over `public:write` over `public:read`). Anything else is `invalid_scope`, answered by a redirect to the registered address with `error=invalid_scope` and the state (RFC 6749 4.1.2.1), after the client and address are checked, so an unknown client or address is still `invalid_client` or `invalid_redirect_uri` with no redirect. The consent page says in plain words what the scope allows and carries it as a hidden field; the post checks it again.
- **C6, storing.** The code, token and refresh record carry the scope (the refresh token is a field of the token record). A refresh keeps it. A `scope` on a refresh request is honoured only when it is the grant's own; a wider one, a narrower one, or one that is not a scope is `invalid_scope` and the refresh token is not spent. Narrower is refused rather than honoured for that access token alone: that needs a second scope on the record, read by the door, which is more than it is worth. The token answer states the granted scope. A record with no `scope` is `mcp`; a record whose `scope` is present and is not one of the three (a null, a list, another case) is no access: `validate_token` and `validate_token_scope` answer nothing, a code redeems nothing, a refresh token is `invalid_grant`, and the door answers the 401 of an unknown token. `validate_token` answers for `mcp` only; the door asks `validate_token_scope`.
- **C6, the door.** `lazysite-mcp.pl`: `verify_bearer` sets the scope of the verified token (a static `user:token` bearer is `mcp`). `tools/list` for a `public:*` token lists the two introspection tools and the public tools of extensions that are on (for `public:read`, those that are read and not sensitive), with `mcp_public` on. `tools/call` runs a covered public tool through `_public_call` (so: no user, no capability, no group, no reach, `public` set, the request address, the same hourly counts, the same `public-call` audit line, the same refusals for an instance-wide row, bad arguments and maintenance). Every other name gets one answer: code -32002, `data.kind` `scope`, `data.scope`, `retryable` false, a sentence naming the scope the token holds. A tool that exists and is not public, one that does not exist, a public one the scope does not cover, and any public tool while `mcp_public` is off, answer the same, whole. The introspection tools answer a `public:*` token with `public`, its `scope`, the tools it may call and a note, and nothing of the account. The account behind a `public:*` token must still verify as a live partner at each call, as any OAuth token must.
- **C6, elsewhere.** The only program that turns an OAuth token into an account is the MCP door. The control API (`lazysite-manager-api.pl`), WebDAV (`lazysite-dav.pl`) and the sign-in CGI's token rotation (`lazysite-auth.pl`) read an `lzs_` credential from Basic authentication and never read the OAuth store; `t/unit/oauth/09` runs each with a `public:*` token as Bearer and as Basic and holds that it is answered as a bad credential. The metadata lists the three scopes (the protected-resource document gains `scopes_supported`; nothing else in either changes). The keys list (`keys-list`, the Sessions page) shows each live grant's scopes (`oauth_scopes`, from `partner_grants`).
- **C7.** `register_client` (now `register_client( $uris, $name, $ip )`; it returns the id, or undef and a refusal) holds the bounds: a redirect address is https with a host, or http on `127.0.0.1`, `[::1]` or `localhost`, printable ASCII, at most 512 characters, no fragment, no user information, a port in range; at most five addresses; a name at most 100 characters with no control character; the CGI refuses a body past 16 KiB. `invalid_redirect_uri` or `invalid_client_metadata`. Settings in `lazysite.conf`, read as step 2's are (a value out of range takes the default, said once an hour in the log): `oauth_register_per_address_hour` (10, at most 100; an IPv6 address counts by its /64), `oauth_register_total` (500, at most 5000), `oauth_register_unused_days` (7, at most 365). Past the first, HTTP 429; past the second, 503; each with a fixed OAuth error body (`temporarily_unavailable`) that holds nothing the client sent. The count and the write are done under the store's lock; a store that is there and will not open or decode, or has no map of clients, refuses with 503 and is not written. At the total, clients that never completed an authorisation and are older than the age are pruned first; a client is known never to have completed one only when it carries `reg_addr` (written at registration by this change) and no `authorised` (written when its code is redeemed); a client from before this change is never pruned, because a token record does not name its client. The audit line of a registration is as it was; a refusal by a bound writes one line an hour for an address and kind (`refused: address limit`, `site limit`, `invalid registration`, `registrations cannot be counted`), from marks kept in the store and held to 200, with no text the client sent.
- Documents: the security register, the features list, the architecture note, the connector manual, one CHANGELOG line.
- Tests: `t/unit/oauth/06` to `09` and `t/unit/mcp/1676`. Seen red against the code before the change (06 passed before, by design: it was captured from that code): 07 stopped at its fourth test for want of the new functions, 08 failed 9 of its first 10, 09 failed 2 of 7 (a `public:read` token wrote a page; `validate_token` answered for it) and 1676 failed 10 of 13. Two sabotages, each seen red and restored byte-identical: the `public:read` class check taken out of the door (1676, four subtests), and `validate_token` answering for every scope with the refresh scope comparison removed (07 and 09).

Points for the owner:

- C7 refuses a custom scheme, as the specification says (neither `https` nor a loopback address). A native client that registers one (Cursor registers a `cursor://` address, and VS Code a `vscode://` one, as far as is known; nothing in the repository or its documents names either) is refused with `invalid_redirect_uri`. The brief asked for a stop if a connector in use would be refused; none the repository documents is (Claude.ai and ChatGPT register https addresses, Claude Code and Desktop use a static bearer).
- A client registered before this change is never pruned; a site that already holds 500 refuses new registrations until `oauth_register_total` is raised (at most 5000) or the operator removes clients.
- The hard maxima (100 an address an hour, 5000 clients, 365 days) are mine; the specification gave only the defaults.

Seen and left:

- The Sessions page did not show OAuth grants at all (`partner_grants` fed `keys-list` fields no page read); it now shows each grant's scopes as tags on the account's row.
- The store's other writers (`mint_code`, `redeem_code`, `issue_token`, `refresh_access`) read and write the store without the lock the registration count uses, as before; two writes at one moment can lose one. Registration holds its own lock across its read and write only.
- `t/unit/oauth/05` called `register_client` with a hash where the list of addresses belongs; it now passes a list, which the bounds require.
- A client in the middle of a consent screen whose registration is older than the age and never completed an authorisation can be pruned if the total is reached at that moment; its connector registers again.
- A native client's refresh with a narrower `scope` (some send it) is refused as `invalid_scope` and not honoured.

After the security read of step 5 (fixed in the same branch; `t/unit/oauth/10`):

- The store was written without `->utf8` and read as UTF-8, so one anonymous registration with a name such as `café` (a letter up to U+00FF and none above) made `oauth.json` undecodable, and with C7 every later registration a 503. The store is now written as UTF-8; no other program reads or writes it. The client-name check now also refuses C1 controls (U+0080 to U+009F), U+2028 and U+2029. A zero-byte `oauth.json` is an empty store again (a file with content that will not decode is still a fault, 503). A refresh whose new record cannot be read back answers `server_error` and states no scope; that branch needs a race to reach, so no test drives it.
- A consent POST with the hidden `scope` field removed is granted `mcp`, as an authorisation that asks no scope is.
- Refresh tokens are not bound to a client, as before.
- A site that already holds more clients than `oauth_register_total` from before this change refuses every new registration until the operator raises the total or removes clients, because clients without the marks are never pruned.
- 500 registrations from 50 addresses inside an hour fill the default total for seven days, since an unused client is pruned only after `oauth_register_unused_days`.
- Custom-scheme redirect addresses are refused: `cursor://...`, `vscode://...`, `com.example.app:/callback` and the `urn:ietf:wg:oauth:2.0:oob` form. Whether native clients that use them must be admitted is the owner's decision.

# Built on 28 December 2026: step 6 (`publictools_form_fields`)

Built on the branch `claude/sm1662-a-visitors-ai-reads-a-forms-fields-before-it-submits`, on top of SM1673. Core, the form handler and the engine are not changed. The tool is the owner's ruling "Add a field listing now", made on step 4.

Built:

- One more `PUBLIC` row, `publictools_form_fields`: a read (no `mutates`, not `sensitive`) with a title and a `public_reason`; the one argument is `page`, checked by the function `publictools_submit_form` uses. Its description says the caller fills the fields with `publictools_submit_form` and that uploads are not offered.
- The front of `publictools_submit_form` (configuration, the operator's list, the handler-on check, the page fetched anonymously, one engine form, its listing, its own action and its token) is now one function, `_open_form`, which both tools call. The refusals are therefore the same words, and a test compares each byte for byte: absent, not listed, gated, no form, two forms, another host's action, nothing listed, the handler off, a bad address.
- The rules come from `lazysite/forms/<form>.rules`, the file the engine writes at render and `validate_fields` in the form handler reads. A field there carries `name`, `required`, `file`, `type`, `pattern`, `max`, `min`, `bound` (length or value), `options`, `choice` and `qty`; it carries no label, which is taken from the page. A hidden field, a file field, a name that begins with an underscore, a name a caller could not send and a repeated name are not listed. The answer is `form`, `rules_declared`, `fields`, `count` and `truncated`; a field has `name`, `label`, `type`, `required` and, where declared, `max_length`, `min`, `max`, `pattern`, `choices`, `multiple` and `quantities`.
- Bounds: 50 fields, a label of 100 characters, a pattern of 300 (left out with a mark when longer), 30 choices of 100 characters (a longer one is left out with a mark, never cut), the whole at 60000 bytes. No wait, no child beyond the one page fetch, no setting.
- Test `t/unit/extensions/1694-a-visitors-ai-reads-a-forms-fields-before-it-submits.t`: a submission built from the listing alone is accepted by the real handler, and one that breaks a listed length, a listed least or a listed choice, or leaves a required field empty, is refused for that field. Lints 58, 92 and 98 name the seventh row (98's token-reachable count moves from 180 to 181).

Seen and left:

- The rules file has no label and no textarea mark, so the label is read from the page and a text area is listed as `text` with the handler's length of 1000. Where the page and the rules file differ in a field name or a choice, the file is not used and the page is listed alone.
- A form with no rules file (a page not rendered since the upgrade, or a draft) enforces nothing at the handler; it is listed from its page alone, with `rules_declared` false and no `required` or limit.
- A chooser with no options and not required has no entry in the rules file, so it is not listed; the handler enforces nothing on it.
- Second pass, after the verifier's read: the rules file is keyed by form name and written by whichever page rendered last, so it is used only when its `page` is the one source the engine serves the address from (`/x` is `x.md` alone, never `x/index.md`) and its `page_root` is the content root of the host asked for, read as the engine reads it; otherwise the listing is from the page alone with `rules_declared` false. The engine behaviour is filed as SM1678 and not changed. A third pass found that the first check (a `page` entry from either of two sources, and no content-root comparison) let a gated page's fields through in three cases, each shown with the real engine: `x.md` against `x/index.md`, `index.md` against `index/index.md`, and a second host with a content root of its own (`t/unit/extensions/1695`). A fourth pass found a page with two same-named blocks, one inside `[% IF authenticated %]`: the file held the hidden block, and the tool listed its field and choices. The page is now the authority for what is listed (its own form's fields and choices); the file is used only when every name it holds equals every name the page form carries (repeats, hidden, file and underscore names included) and each chooser's choices equal the page's, and then adds only required, type, length, least, most, pattern, multiple and quantities. A fifth pass made the page scan one linear pass (an eighth pass read a tag one attribute at a time, so there is no tag bound, used the HTML white space only, made a scan that stops early refuse the page, and made every cap mark the form; no bound on a form's size beyond the page's own; a sixth pass read title, xmp, iframe, noembed, noframes and plaintext as raw text, and a seventh built the form's model as the page is read, with caps of 500 fields, 2,000 names and 1,000 choices, so that a 4 MB page grows the process by under 1 MB where it grew it by 840 MB and more; the time on 1 MB of unclosed tags was minutes and is under a second), counted the answer in UTF-8 bytes, listed a chooser's option values when no rules are used, and made the page read as a browser does (nothing in a template, script, noscript or textarea text; quoted `>`, unquoted attributes and entities in names). The submit tool sends one text for each field: a checklist is its options joined by `; `, each with `=N` after it under `quantities`. Residue, left:  two same-named form blocks on one page with the same field names and choices, one hidden from the anonymous viewer, could still give the hidden block's required, type, length, least, most, pattern, multiple or quantities for a field the page shows. Closing it was judged not cheap (no sign in the file; counting blocks needs a second request and misses includes, components and layouts).
- A listing states only what the handler enforces: a pattern the handler ignores (one `html_pattern_problem` flags, or one that does not compile) is not listed; a pattern or a choice that cleaning or cutting would change is left out (`pattern_omitted`, `choices_truncated`); a type is named only where `validate_fields` checks it (`email`, `url`, `number`), so `tel`, `date`, `time` and `password` are `text` (a telephone field's own pattern is listed).
- The form's conf (`lazysite/forms/<form>.conf`) is never read by this tool. Its keys, all left out because none is about a field a visitor fills: `targets` (delivery), `upload_max_kb`, `upload_max_files`, `upload_accept` (uploads are not offered), `rate_limit`, `timestamp_window`, `quarantine`, `spam_keywords`, `spam_url_threshold`, `spam_own_domain`, `site_spam_keywords`, `email_check`, `notify`, the `acknowledge_*` keys and `verify_*` keys (mail templates and the hold), `submitter_per_destination_hour` and `submitter_per_site_hour`; and the form secret in `lazysite/forms/.secret`. The conf's key set was read from the handler and the modules it loads, not from a schema.

# Ruled on 28 December 2026

Ruled by the owner, asked point by point:

- **Custom-scheme return addresses** (`cursor://`, `vscode://` and the like) stay refused at registration ("Keep refusing"). A need shown by a real client in the pilot becomes its own assessed item.
- **The cap on self-registered clients** stands as built: 500 for a site, the operator's to raise ("Accept as built").
- **A token store that cannot be decoded** answers 503 until the operator removes the file ("Yes, 503"), by ruling 206.
- **The public read limits** stand at 120 an hour for a visitor and 2,000 for the site ("Accept 120 / 2,000").
- **The per-visitor limit and `trusted_proxies`.** Accepted and documented as built. The owner adds, in their own words: "using profiles, the user could choose to modify thir private range for the profile used for visitor limits". Filed as SM1675.
- **Step 4.** The three-second hold of a worker for each submission and the absence of uploads are accepted. A tool answer that lists a form's fields is added before release ("Add a field listing now"); it is built as its own step after SM1673, which changes the same files.
- **The platforms.** Refunds and cancellations over tools are their own item, built before any application to Meta. Checkout tools go ahead, and a listing in the Claude directory is not a goal for a site that sells ("Accept both").
- **SM1672 and SM1673** are ruled in their own filings: search lists a paid page without its text, and both faults of the form handler are fixed.
