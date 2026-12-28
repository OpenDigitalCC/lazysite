---
id: SM1664
title: "SM1664: the AI first pilot: one task, end to end over tools, on the edge site"
subtitle: "What the pilot is, what must exist before it, how it is run and what counts as passing. No application to any AI platform's programme is made before it passes."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - the pilot the owner accepted on SM1639 (23 December 2026): one bookable thing or one product, end to end over MCP on the edge site, with a general MCP client; no application for the Muse preview before it completes a task without a browser. Specified here; depends on SM1662 and SM1663. Purchase first (ruled); the client proposed is the MCP Inspector in its command-line mode."
raised: 2026-12-24
raised-by: "the lazysite dev agent, from the owner's ruling on SM1639, 23 December 2026"
area: architecture
---

# Where this comes from

SM1639, ruled by the owner on 23 December 2026: one pilot on the edge site, and no application for the Muse preview until the pilot completes a task without a browser.

# The task

One product bought, from search to confirmation, by a general MCP client with no account on the site and no browser:

1. find the product by searching the site;
2. read its page, price and terms;
3. put it in a basket and read the basket back;
4. start the payment with a key of the client's own;
5. read the status until it is settled;
6. read the confirmation.

A booking request (SM1544) is the alternative task. It is not built, so the pilot starts with a purchase.

# What must exist first

- SM1662: the public caller, the read tools, the sensitive classification, the scope check, the limit at the door, the switch.
- SM1663: the price, start, status and confirmation tools, and the test mode that charges nothing.
- A product on the edge site that the tools can reach. Until the declared types of SM1639 point 2 exist, the site wires it by hand.

# How it is run

- The release that carries SM1662 and SM1663 is built and passes its gate.
- The sites agent sets the edge site up: the public tool set on, the payments extension in test mode, one product. The request goes to the sites inbox when the build exists.
- The tester agent runs the task with a general MCP client and reports. The request goes to the testing inbox when the edge site is ready.
- The dev agent does no edge work.

# What counts as passing

- All six steps complete with no browser and no account.
- No charge is made, and every payment answer says it is a test.
- A second start with the same key answers the first attempt.
- A call with an amount in it is refused.
- A tool not declared public answers as it does today for a caller with no token.
- A page and a table that are not public cannot be read by any public tool.
- The limits refuse the call after the limit, for one address and for the site.
- The audit log shows each call with its address and tool.
- With the switch off, the site answers as it does today.

# What the pilot does not show

- A real charge, or a payment method reaching a provider without a web page (the open question of SM1663).
- That any AI platform's onboarding accepts the endpoint.
- Bookings, galleries, calendars.

# Points for the owner

1. Purchase first, as written, or wait for the booking request (SM1544) and pilot that.
2. Which general MCP client the tester uses. The dev agent has not checked which clients call a tool with no token.

Ruled by the owner on 25 December 2026, on point 1: the purchase is piloted first ("Purchase first"). Point 2 is open.

Ruled by the owner on 27 December 2026, on point 2: the dev agent checks which general MCP clients call a tool with no token, then proposes a named client to the owner before the pilot ("I check, then propose"). The client is not chosen yet.

# Point 2: what was checked, and the client proposed (27 December 2026)

Read on 27 December 2026, each at its publisher's own page:

- The MCP specification, authorization page, revisions 2025-06-18 and 2026-07-28 (`modelcontextprotocol.io/specification/.../basic/authorization`). Both say authorization is optional for an MCP implementation. A server that needs it answers `401` with a `WWW-Authenticate` header, and the client starts its sign-in from that answer. The pages describe a first request "without token"; they do not say in so many words that a client goes on calling tools with no token when no `401` comes. That is the reading taken here, and the pilot is what shows it.
- The MCP Inspector's README and its command-line README (`github.com/modelcontextprotocol/inspector`). It is the protocol project's own test client. It has a mode with no browser, `--cli`. The README gives, for a remote server, `npx @modelcontextprotocol/inspector --cli https://my-mcp-server.example.com/mcp --method tools/list`, and `--transport http` for an address that does not end in `/mcp`. A tool is called with `--method tools/call --tool-name NAME --tool-arg key=value` (the README's example of a call is against a local server; its options table gives the same options for any target). A header is an option (`--header`), not a requirement. `--stored-auth-only` makes it fail with `auth_required` where it would otherwise start an interactive sign-in. The README asks for Node 22.23.4, 24.22.1 or 26.12.1 and later, stated for its development setup. It states no version or release date.
- The Claude Code MCP page (`code.claude.com/docs/en/mcp`). A remote server is added with `claude mcp add --transport http NAME URL`, and a header is optional. The page documents no command that calls one named tool from a shell; a tool is reached through a session with the model.

Proposed: the MCP Inspector in `--cli` mode, with `--stored-auth-only`.

- It is written by the protocol's own project and not by this one, so a pass shows the endpoint is read by a client the product did not shape.
- It needs no browser and no model: each of the six steps of the task is one command with a named tool and named arguments, and the output can be kept. A client that works through a model adds the model's own choices to every step.
- With `--stored-auth-only`, a tool the site has not declared public fails as `auth_required` and nothing interactive starts, which is the pass condition "a tool not declared public answers as it does today for a caller with no token".

What it needs: Node of one of the versions above, and the package from the public registry. The development host has Node 20.19.2, so the tester runs it where a newer Node can be had (the build machine's image or a lab machine); that is a request to make when the build exists.

A second run with a client that works through a model (Claude Code with the server added, no header) is worth having after the first passes: it shows that a model finds and orders the tools from their descriptions. It is not the pilot's pass condition.

Not shown: that the Inspector, given a server that answers no `401`, calls a tool with no `Authorization` header. Nothing was run. The first step of the pilot shows it, and the server's audit log shows what the request carried.

For the owner: the client is the MCP Inspector in `--cli` mode unless ruled otherwise.

Ruled by the owner on 28 December 2026: the MCP Inspector in its command-line mode is used first, and a person's assistant (a custom connector in Claude) is tried after it passes ("Inspector first").

# Related

- SM1639, SM1662, SM1663, SM1631 (whose world-face pilot is separate).
