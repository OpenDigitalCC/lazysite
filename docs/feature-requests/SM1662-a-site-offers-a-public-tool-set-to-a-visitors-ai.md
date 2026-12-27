---
id: SM1662
title: "SM1662: a site offers a public tool set to a visitor's AI, apart from the tools that manage the site"
subtitle: "Read tools that return what a visitor with no account can see, write tools held to the limits of the web forms, each classified read, write or sensitive, behind a switch that is off until the operator turns it on."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - filed from the owner's ruling on SM1639 of 23 December 2026 (a public tool set separate from the management tools). States what exists, what is asked, and three things the door needs first. All five points are ruled; Meta's and Anthropic's connector pages were read on 27 December. Not specified or built."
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

# Not checked

- Any platform other than these two.
- The Claude directory's terms and policy, and its seven compliance acknowledgments.
- Whether an MCP client in general use will call a tool with no token, or always starts the OAuth flow (SM1664 point 2 proposes a client; the pilot shows it).
- Whether the present MCP endpoint passes either platform's onboarding.

# Related

- SM1639 (AI first), SM1631 (three faces), SM1578 (AI forms), SM1544 (booking request), SM1663 (checkout as tools), SM1664 (the pilot).
