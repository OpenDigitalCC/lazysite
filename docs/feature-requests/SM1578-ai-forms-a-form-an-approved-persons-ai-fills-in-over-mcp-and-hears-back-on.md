---
id: SM1578
title: "SM1578: AI forms - a form an approved person's AI fills in over MCP, and hears back on"
subtitle: "A general-purpose extension: a site declares a form as instructions plus structured fields, and an approved person's AI fetches the instructions, collects the answers in rounds, and submits a record into a store, with its own account of what would improve the software. The site answers on the record, the person is told, and their AI reads the reply. Bug reports for each project are the first use. It replaces the core submit_feedback tool."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-15
raised-by: "the owner, 15 December 2026, after a bug report arrived as a free-text email without the error text that would have explained it"
area: extensions
status-note: "SHIPPED (next release): built on the plan of 2026-12-17 in five slices - the aiforms extension (list and get a form, submit with refusal of secrets, per-account limits, thread with reply, status and answer, templates and manager page), and the core submit_feedback tool and feedback capability removed. t/unit/aiforms/01-22."
---

# Why

A bug report today arrives as an email. The reporter's AI has already done most of the work, but nothing told it what to collect. The 15 December report on theme uploads under macOS gave a cause the code does not support, and left out the error text that would have shown the real one (SM1577).

The owner wants a way for a known person's AI to send a structured report to a listening lazysite, for each project (lazysite, ctrl-exec and others), and to hear back. It is like the Q&A on the owner's intranet, so the owner asks for it as a general-purpose MCP form, and not a bug tracker: bug reports are the first form, and the same mechanism serves other AI integrations not yet thought of. The direction is an AI-first intranet.

# What exists

- `submit_feedback` (MCP, `lazysite-mcp.pl:2448`, `_submit_feedback` at `:4193`) writes a file into `lazysite/feedback/` and notifies the operator. It is unlocked by the core `feedback` capability (`lib/Lazysite/Capabilities.pm:679`), off by default. It takes free text and gives nothing back.
- Accounts, groups, capabilities, claim links, the OAuth server and control-API tokens identify a person and their AI.
- The form handler takes a request from a visitor; data tables store rows; `notify-xmpp` and `form-smtp` send notices.

# What is asked

## 1. An extension, and submit_feedback leaves the core

1. The feature is an extension (ruling 370). It declares its own capabilities, MCP tools, store and manager page. The core gains at most a generic hook if one is missing.
2. `submit_feedback` and the `feedback` capability are removed from the core: the tool, its handler, the capability, its entries in the capability map, the connector-tools page and the groups page. The upgrade says what became of a site's existing `lazysite/feedback/` files and of groups that held `feedback`.

## 2. A form is declared, not coded

3. A site defines any number of forms in the extension's manager page, each with: a name; the instructions an AI is given (what to collect, how to ask, what to leave out); the fields, each with a type and whether it is required; and who may submit (the groups that hold that form's capability).
4. Bug reports are the first form, shipped as a template a site can copy, one per project. The fields include version and channel, install type, operating system, exact error text, steps to reproduce, a log excerpt, and whether it happens on the current stable release.

## 2a. The calling agent is interviewed too

4a. A form may carry a second part addressed to the AI itself, not its person: what would improve the software, what general problems it met while working with it (documentation, install, errors, tools), and what it had to work around. The bug report template carries one. The owner's reason: the agent that has just worked through a problem sees what made it hard, and that goes a long way to improving the experience.
4b. The agent's answers are stored with the record, marked as the agent's, apart from the person's report, and can be read across records, so a problem many agents name stands out.

## 3. The AI goes round until the record is complete

5. Over MCP, an AI can list the forms it may use and fetch one form's instructions and fields.
6. A submit is checked against the fields. One that is incomplete or wrong is refused, naming each missing or bad field, so the AI asks its person again and resubmits. Only a complete record is stored.
7. The instructions tell the AI to leave out secrets. The submit refuses text that matches a key or credential pattern, naming the field.

## 4. Approved people only

8. Nothing is anonymous. A person asks for access through a request form; the owner approves people they know. Approval makes an account in the form's group and sends the usual claim link. The person's AI then connects over MCP with OAuth or a control-API token.
9. Access is per account. It can be withdrawn at any time, and every record names the account that sent it.

## 5. The record is a thread, and the caller hears back

10. Each record has a status (for example received, asking, accepted, filed as an item, closed) and a thread of replies.
11. The site answers on the record from the manager page or over MCP. A reply, or a change of status, sends a notice to the person who sent the record, by the means their account has (email first).
12. The sender's AI reads its own records, their status and the thread over MCP, and can answer a question asked on the thread. It sees no one else's records.
13. A new record or answer notifies the site's operator (XMPP or email, as the site has set up).

## 6. Records are data

14. A record's text is stored and shown, and never run or followed as an instruction, by the site or by an agent that reads it. Sizes are limited; the first version takes text only, no attachments.
15. Submits are rate-limited per account.

# Scope and order

Built after 0.17.14 is cut. The plan names the extension's id, its store, its MCP tools and how its records reach the developer agent's triage. The intranet Q&A it resembles is examined in the plan, so the two can share one mechanism.
