---
id: SM1639
title: "SM1639: a lazysite app is AI first: bookings, purchases, product discovery, content, galleries and a shared calendar are first class"
subtitle: "The owner's direction of 23 December 2026, with their summary of what Meta asks of a connector for Muse. An AI should be able to finish what it starts on a lazysite app, including a purchase, without sending the person away."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - the owner's direction of 23 December 2026 and their summary of Meta's connector requirements for Muse. Corrects SM1631, which said Muse has no connector a site installs. Lists what lazysite has and lacks. RULED the same day: each site is its own connector; declared types after phase 1, a public tool set, checkout as tools and an edge pilot before any application are accepted."
raised: 2026-12-23
raised-by: "the owner, 23 December 2026"
area: architecture
---

# What the owner said

AI first for lazysite apps, so that bookings, purchases, product discovery, content, media galleries and a shared calendar are first class.

The owner gave this summary of what Meta publishes for Muse connectors. It is the owner's summary; the dev agent has not read Meta's own pages (see "Not checked").

- Meta publishes guidelines for building, submitting and operating API and MCP connectors for Muse. A connector turns an existing API into tools Meta AI can call. Endpoints are registered through a guided UI or MCP onboarding and tested with the developer's own testers before going live.
- It is a developer preview for a limited group of developers; one applies for early access.
- The submission asks for authorised brand assets, privacy and product terms, support and security contacts, and a developer who maintains the connector.
- It asks for the endpoint, the authentication setup, scopes and credentials (OAuth client credentials or an API key), and API or MCP documentation that classifies each tool as read or write and marks the sensitive ones.
- It asks for a dedicated test account and, for purchase tools, how to test checkout without real charges.
- Commerce: Muse should be able to finish every task the connector starts. For booking or buying that is search, availability, pricing and terms, authorisation, checkout and confirmation. Sending the user away to finish checkout does not meet the requirement. Guest checkout is supported where it exists. A payment is a sensitive write and goes through the approval step.

# This corrects SM1631

SM1631 (22 December 2026) and the note to the sites agent of the same day say that Muse "has no connector a site installs" and reads the public web only. By the owner's summary that is wrong: there is a connector programme, in preview. What SM1631 recommends for the public machine face (the registries, JSON-LD, robots.txt) still stands for any reader; the connector is a second, stronger route. A correction went to the sites inbox on 23 December 2026.

# What lazysite has today, read from the code on main (1d513962e)

MCP tools classified read or write
: `lazysite-mcp.pl` gives each tool `readOnlyHint` and `destructiveHint` from one table (`Lazysite::ControlApi::Actions::mcp_annotations`, `lazysite-mcp.pl:4598` and `:4873`). There is no marking of a tool as sensitive beyond those two.

OAuth for a connector
: `lazysite-oauth.pl` does dynamic client registration (RFC 7591, public clients), the authorisation code grant with PKCE S256, and refresh. Tokens carry one scope, `mcp`. There is no client-credentials grant.

A person's AI acting on a site
: The aiforms extension (SM1578): an approved person's AI lists a form, fills it in over MCP and hears back. It is the one place where the caller is a visitor's AI and not an account managing the site.

Bookings
: SM1544 (candidate, ruled, not built): a booking request as a form handler with an ICS feed.

Purchases
: The payments extension. A search of `extensions/payments.pl` found no MCP tool in it. The public pay page is a web page.

Not found as shipped extensions
: A product catalogue for discovery, a media gallery, a shared calendar. `extensions/` has no directory for any of them. (Not a survey of what sites have built from pages and data tables.)

# The gaps against the summary

1. **Tools are for site managers, not for a customer's AI.** Most MCP tools manage a site and need an account's capability. A connector for Muse needs tools a member of the public's AI calls: search, availability, price and terms, book or buy, confirm. Only aiforms is of that kind.
2. **No purchase can be finished over MCP.** Checkout is a web page, which is the "sending the user away" the summary rules out. Guest checkout over a tool, and a test mode with no real charge that a reviewer can use, do not exist.
3. **No "sensitive" classification.** Read and write are marked; sensitive is not, and there is no approval step of lazysite's own for a sensitive write beyond what the AI client does.
4. **One scope.** A reviewer is asked for scopes; lazysite has `mcp` only, so a connector cannot be granted "read the catalogue" without "everything this account may do over MCP".
5. **The first-class things are not declared things.** A booking, a product, a gallery and a calendar are built per site from pages, forms and tables. Nothing tells the engine "this table is the product catalogue", so no tool can be generated for it.
6. **Submission material.** Brand assets, privacy and product terms, support and security contacts, a maintainer and a test account are per connector. Whether a connector is one per site, or one for lazysite that reaches many sites, is undecided and changes all of them.

# Recommendations

1. **Rule the unit of a connector first.** Either each site is its own connector (its brand, its terms, its endpoint), or lazysite offers one connector and a site is a tenant of it. The first fits what exists (each site already has its own MCP endpoint and OAuth); the second is a hosted service lazysite does not have. Recommend the first.
2. **Make the six things declared types, as SM1631 point 1 says for faces.** A site declares that a table or a set of pages is a catalogue, a calendar, a gallery, a bookable thing. The web face, the machine face and (later) the world face are generated from the declaration. This is manifest work and belongs after refactor phase 1.
3. **A public tool set, separate from the management tools.** Read tools need no account (they return what a visitor can see). Write tools (book, buy, submit) need the person's authorisation, in the way aiforms already does it. Each is classified read, write or sensitive in the one annotations table.
4. **Checkout as tools, in the payments extension, with a test mode.** Price and terms, authorise, pay, confirm, each a tool; guest checkout where the site allows it; a test mode a reviewer can run with no charge. This is the largest piece and touches money, so it gets its own filing and review.
5. **Scopes.** Split `mcp` into at least read and write, with sensitive writes named, before any submission.
6. **Start with one pilot on the edge site,** the same way SM1631 does for the world face: one bookable thing or one product, end to end over MCP, tested with a general MCP client. Apply for the Muse preview only when the pilot completes a task without a browser.

# What is asked

Rulings on: the unit of a connector (1); declared types after phase 1 (2); the public tool set (3); checkout over tools (4); the pilot and when to apply for the preview (6). Scopes (5) follow from 3.

# Ruled

By the owner, 23 December 2026, in answer to two questions:

- The unit of a connector is each site: its own brand, terms, endpoint and test account (recommendation 1).
- Recommendations 2, 3, 4 and 6 are accepted: declared types after refactor phase 1; a public tool set separate from the management tools; checkout as tools in the payments extension with a no-charge test mode; one pilot on the edge site, and no application for the Muse preview until the pilot completes a task without a browser. Scopes (5) follow from 3.

Next: the public tool set and the checkout tools are filed as their own items, and the pilot is specified.

# Not checked

- Meta's own guideline and developer pages. A web search on 23 December 2026 found third-party articles that agree a submission route for Muse connectors now exists and that an earlier article saying there was none is out of date; it did not reach Meta's documents. The requirements above are as the owner gave them and should be read at the source before any design depends on them.
- What sites have already built for galleries, calendars and catalogues from pages and tables.
- Whether the MCP endpoint as it stands passes Meta's onboarding.

# Related

- SM1631: the three faces of a site. This filing is the machine face's public side (its point 6), made concrete.
- SM1578: AI forms, shipped.
- SM1544: booking request, candidate.
- The family organiser's favourite places (the owner, the same message) is filed to the Family HQ app's inbox, not here.
