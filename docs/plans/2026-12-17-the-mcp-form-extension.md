---
title: "SM1578: the MCP form extension"
subtitle: "A plan for an extension in which a site declares a form, an approved person's AI fills it in over MCP, and the site's answer is read back by the same AI: what exists, what is built, who may use it, what is stored, what is tested, and what the owner must decide"
brand: plain
---

# Purpose and scope

This is a design plan for SM1578 (`docs/feature-requests/SM1578-ai-forms-a-form-an-approved-persons-ai-fills-in-over-mcp-and-hears-back-on.md`). It changes no code and runs no test.

The brief it was written to says the work is an extension, and that any change to core is a generic hook named on its own, with no extension named in core (ruling 370). I did not find the text of ruling 370 in the tree, so I follow the brief's statement of it.

# How to read the references

- Every path is in the worktree of branch `claude/sm1578-a-plan-for-the-mcp-form-extension`, at commit `c285d7cf2`. A `file:line` was read at that line.
- "Not found" means I searched and the thing is not there.
- "Not verified" means I did not read or run enough to say. Section 11 collects them.
- Names that do not exist yet (the extension's id, its tools, its store) are proposals and are marked as new.

# 1. What happens today

## The core feedback tool

- `submit_feedback` is a core MCP tool (`lazysite-mcp.pl:2448-2468`). It takes `summary` (required), `good`, `bad`, `rating` and `context`, all free text. It is gated on the core capability `feedback` (`lazysite-mcp.pl:2466`).
- The handler writes one JSON file into `lazysite/feedback/`, named by the time to the second plus the account (`lazysite-mcp.pl:4199`, `:4207-4210`), with a plain `open '>'` (`:4234`). Two calls by one account in the same second write the same file: the second overwrites the first. There is no lock and no exclusive create.
- The handler checks that `summary` is not empty and checks nothing else: no length limit on any field, no limit on how often it is called (`lazysite-mcp.pl:4193-4237`). I searched `lazysite-mcp.pl` for a rate limit on tool calls and found none. The one token bucket I found guards the control API (`lazysite-manager-api.pl:3793-3815`).
- It then raises a bell and XMPP notice to the operator, type `feedback` (`lazysite-mcp.pl:4239-4249`; the type is registered at `lib/Lazysite/Notify.pm:94-97`).
- It gives the caller back an id and a thank-you, nothing else (`lazysite-mcp.pl:4251`). Nothing reads the report to the caller later. No tool reads these files.
- The capability `feedback` is core: it is in `@CAP_KEYS` (`lib/Lazysite/Auth/Settings.pm:54`) and in the capability map (`lib/Lazysite/Capabilities.pm:675-680`).
- Where else it is named, all of which the removal touches: the store catalogue (`lib/Lazysite/Stores.pm:241-245`), the tool's annotation (`lazysite-mcp.pl:4704`), its audit label (`lazysite-mcp.pl:5412`), the groups grid (`starter/manager/groups.md:96`), the users grid (`starter/manager/users.md:287`), the connector-tools page (`starter/lazysite/templates/docs/ai-connector-tools.md:501`), the generated capability map (`docs/reference/capability-map.md:48`), `docs/FEATURES.md:478`, `tools/lazysite-check.pl:1264`, `tools/lazysite-users.pl:7006`, and lint 76's list (`t/lint/76-a-mirrored-capability-has-exactly-one-owner.t:138`).

## How an extension already adds MCP tools, a capability and a page

This is the finding that decides the design: **no new hook is needed for the tools, the capabilities or the manager page.**

- An extension declares, in its descriptor's `owns.hooks`, `capability_info` (its capabilities), `api_actions` (one row per control-API action, each optionally with an MCP twin carrying a description and an input schema) and `panels` (a manager page) (`lib/Lazysite/Extensions/Hooks.pm:139-151`; the row's shape is set out at `:1198-1216`).
- A twin's name must start with the extension's id and an underscore, and carry a description and an object schema (`Hooks.pm:1338-1352`). It can never shadow a core tool, action or capability (`lib/Lazysite/Extensions/Declared.pm:69-70`, `:83-86`).
- The MCP door builds its tool table from those rows, and one `run` calls the loader for all of them (`lazysite-mcp.pl:2747-2779`). The loader refuses unless the extension is on now (`Declared.pm:204-207`) and then runs the handler in the extension's own payload lib, failing closed (`Hooks.pm:22-30`).
- The handler is called as `handler(\%params, \%ctx)`. For MCP, `ctx` holds the account, its capabilities, its real groups, the request address and the channel (`lazysite-mcp.pl:589-598`; the groups are the account's real groups, `:556-568`).
- A row's gate is a list of capabilities, any one of which admits the caller, or `ALWAYS` with a stated reason (`Hooks.pm:1204-1205`, `:1359-1379`).
- A capability's metadata sets the section and label the groups grid draws, and the grid reads the extension's capabilities from the index (`lib/Lazysite/Auth/Settings.pm:70-100`). Sections are `Content Appearance Data Site Accounts Operations Insight` (`lib/Lazysite/Capabilities.pm:1084`).
- A panel is a markdown page in the payload's `manager/` directory, served at `/manager/<id>-<name>` to a holder of the named capability (`Hooks.pm:140-150`, `:814-830`).
- The payments extension is a working example of all three: `extensions/payments.pl:132-160` (owns), `:167-259` (capability, actions, panel). It declares no MCP twin on any row (`:165`); the mechanism for a twin is shown by the validator and the table-builder above, not by a shipped twin, so a twin is not yet exercised by a shipped extension that I found. This is a build risk (section 9).

## Who can reach MCP, and how

- Every `tools/call` is authenticated first (`lazysite-mcp.pl:5113-5125`). The bearer is either a machine token, `user:lzs_...` (`:444-475`), or an OAuth access token resolved to its account (`:477-490`).
- The account must hold the `mcp` capability (`:5163-5170`) and must not be one that can use the interactive manager (`:5146-5154`). A group holding both a manager flag and interactive login cannot drive MCP; a deliberate agent account can.
- `tools/list` is filtered to the tools the caller can invoke, and an unidentified caller sees only `whoami` and `describe_capabilities` (`:5099-5111`, `:4867-4885`).
- MCP here is request and response only. The server declares `listChanged: false` (`:5053`), and I found no server-sent events or notifications in `lazysite-mcp.pl`. An AI hears back by asking.

## How a person and their AI come to exist today

- An ordinary form whose conf declares `account_email: <field>` turns its submissions into account requests (`lib/Lazysite/Handlers.pm:1316-1334`). A holder of `approve_accounts` or `manage_users`, in the manager, presses Approve on a row. That creates an account from the address on the row, in the registration groups the site flags, with a setup (claim) link (`lib/Lazysite/Capabilities.pm:733-744`; `lib/Lazysite/Manager/Extensions.pm:2207-2215`).
- Approval is cookie-only: a person at a browser decides, and no token door reaches it (`lib/Lazysite/ControlApi/Actions.pm:699-710`, with the reason at `:706`).
- The registration groups are a site-wide flag, not chosen by the form (`Capabilities.pm:738-740`). I did not read how the flag is set; not verified.
- A connector credential for an account is issued by an operator on the Users page: a one-time connect code for OAuth clients such as Claude.ai (`tools/lazysite-users.pl:4125-4142`; `lazysite-oauth.pl:134-176`, which asks for the code), or a single-use pairing key exchanged for a short-lived token the client rotates (`tools/lazysite-users.pl:145-147`). The Users page offers these per account (`starter/manager/users.md:1099-1218`).
- A connector "partner" is created with a fixed default set of capabilities including content publishing (`tools/lazysite-users.pl:4415-4422`), which is not what a person who only files reports should hold. The plan therefore uses an ordinary account in a group of the operator's choosing, not `partner-create`.

## What notices can do

- `Lazysite::Notify::notify` writes the bell record, then delivers by routes (`lib/Lazysite/Notify.pm:288-340`). A notice with no `to` is a broadcast: bell and the site's chat route, default `bell,xmpp` (`:274-287`).
- A notice with `to` names an account, not an address (`Notify.pm:322-333`). It reaches that account by mail only if the account has opted in (`notify_email`) and has a valid address (`:697-727`), and by web push or webhook only if the account chose those (`:567-606`). The mail bound is `mail.per_hour` (`:536-546`).
- An unregistered type is still delivered, with a WARN on every send, and a mail subject of `Notice` (`Notify.pm:307-308`, `:490`). The type `event` is exempt from the WARN (`:308`).
- No route reaches an AI. The bell is the manager's.

## What stores exist for a record

- A file per record with an exclusive lock and an atomic write is the payments record's design (`extensions/payments/lib/Lazysite/Payments/Record.pm`, cited as the pattern in `docs/plans/2026-12-10-the-basket-before-and-after-a-contact.md:57`; I did not re-read `Record.pm` for this plan, so the pattern is as that plan states it, not verified here).
- The data extension stores site state in SQLite tables and says per-visitor state is out of its scope (`extensions/data.pl:11-16`, `:64`). A thread of replies owned by one account is per-person state, so the plan does not use it.
- `lib/Lazysite/Stores.pm` classifies directories under `lazysite/`. It has no entry for `odoo` or `payments` (grep of `Stores.pm`, no match), so how an extension's directory is classified under lint 121 is not verified; the build reads lint 121 and 676 first (section 9).

## What exists that is like this

- SM1360, "the client room" (`docs/feature-requests/SM1360-the-client-room.md`), is a candidate, not built. It proposes one thread per site between the owner and the site's agents, a notice that says only that there is a message and never its contents, and says the existing briefs tools may already be most of it. It is the nearest thing in this repository to the "Q&A on the owner's intranet" in the filing.
- The owner's intranet itself is not in this repository. `docs/feature-requests/SM814-the-intranet-belongs-on-a-subdomain.md` is about where an intranet sits, not a Q&A. I could not examine the Q&A the filing says to examine (section 11; question 6).

# 2. The change, as an extension

## Name and shape

- Id `aiforms` (new). Script `extensions/aiforms.pl` with `describe()`, and a payload lib `extensions/aiforms/lib/Lazysite/Aiforms/` (the payments layout: `extensions/payments.pl` and `extensions/payments/lib`, `extensions/payments/manager`).
- It is a contract extension: born disabled, runs only when enabled (as `extensions/briefs.pl:39`, `extensions/data.pl` `contract => 1`).
- It owns two capabilities, new:
  - `aiforms_submit`: lists the forms the caller may use, fetches one, submits, reads its own records and answers on its own threads. Held by the person's group, with `mcp`.
  - `aiforms_manage`: defines forms, reads every record, replies, sets status, reads across records. Held by the operator's group and by any staff account that triages.
- Section for both: `Accounts` for `aiforms_submit`, `Operations` for `aiforms_manage` (new; the build may choose another of the seven). Neither is in the core list, so `Declared::check_declared` accepts them (`Declared.pm:69-70`).

## The tools (all new, all declared as `api_actions` rows with an MCP twin)

For the person's AI, gate `aiforms_submit`:

- `aiforms_list_forms`: the forms the caller may use: name, title, one-line purpose. Nothing else.
- `aiforms_get_form` `{ form }`: the instructions and the fields, in two parts (section 3).
- `aiforms_submit` `{ form, fields, agent }`: validates and stores, or refuses naming every missing or bad field.
- `aiforms_my_records` `{ form?, status?, since? }`: the caller's own records, each with status, last change, and how many replies it has not yet read.
- `aiforms_read_record` `{ id }`: one of the caller's own records with its thread. Reading marks the thread read for the caller.
- `aiforms_answer` `{ id, text }`: add a message to the thread of the caller's own record, when its status is `asking`.

For staff, gate `aiforms_manage`:

- `aiforms_form_save`, `aiforms_form_delete`, `aiforms_form_template_copy` (copies a shipped template, such as the lazysite bug report, to a named form).
- `aiforms_list_records`, `aiforms_read_record_staff` `{ id }` (named so that its twin does not collide with the person's tool), `aiforms_reply` `{ id, text, status? }`, `aiforms_set_status` `{ id, status, reference? }`.
- `aiforms_agent_notes` `{ form, since? }`: the agent part of every record on a form, with counts by category and by area (section 3).

Each row has a control-API action of the same name with a hyphen (`aiforms-submit`), as the row shape requires (`Hooks.pm:1330-1336`). Lint 23 (MCP and API parity) and lint 90 (the unlocks map agrees with the gate) hold the twins to the gate.

No row is flagged `instance_wide`. The MCP door refuses a confined grant only for a tool that is the twin of an action flagged `instance_wide` (`lazysite-mcp.pl:5305-5326`, with `Lazysite::Manager::Common::instance_wide_refusal` at `lib/Lazysite/Manager/Common.pm:970-981`), so an unflagged tool is not refused on that ground. A test proves a person's account with no domain reach can submit (section 7, test 2).

## The store (new, owned by the extension)

```text
lazysite/aiforms/forms/<name>.json     one form definition
lazysite/aiforms/records/<id>.json     one record, with its thread
lazysite/aiforms/records/<id>.lock     per-record lock
lazysite/aiforms/rate/<account>.json   the account's recent submit and answer times
```

- A record id is the time plus 16 random hex characters, created exclusively (`O_EXCL`), so two submits in one second make two records. This is the fault in `_submit_feedback` (section 1) not repeated.
- A write is to a temporary file and a rename, under the record's lock, so a crash leaves the old record or the new one and never half of one.
- The directory is declared in `owns` as a named subtree under `lazysite/` if the build wants site packages to carry it (`lib/Lazysite/Extensions/Owns.pm:119-150` sets the rule). The plan recommends it declares no `storage`: records are people's words, and a site package handed to another site must not carry them (the reason `extensions/payments.pl:141-143` gives for its own store). How site backup treats an undeclared extension directory is not verified.

## The record

```json
{
  "v": 1,
  "id": "20261217T101500Z-3f9a...",
  "form": "bug-report-lazysite",
  "form_rev": 4,
  "account": "rita",
  "created": 1797502500,
  "updated": 1797502500,
  "status": "received",
  "fields": { "version": "0.17.13", "error_text": "..." },
  "agent": { "category": "documentation", "area": "theme upload", "text": "..." },
  "thread": [ { "ts": 1797502500, "by": "rita", "role": "sender", "text": "..." } ],
  "seen_by_sender": 1,
  "reference": null
}
```

- `account` is stamped by the server from the verified bearer, never taken from the arguments. The filing's rule (point 9) is met by this and by the audit line.
- `form_rev` is the revision of the definition the record was checked against, so changing a form later does not make old records invalid.
- `agent` is held apart from `fields` and marked as the agent's (filing 4a, 4b).
- `reference` is a free text the operator may set when status becomes `filed` (for example `SM1590`). There is no integration with the filing system (section 6).
- Statuses: `received`, `asking`, `accepted`, `filed`, `closed` (the filing's list, point 10).
- The request address is not stored on the record. The audit line carries it already (`lazysite-mcp.pl:5434-5435`). The core feedback file does store it (`:4223`); the plan stores less.

# 3. A form is declared, not coded

A form definition (new):

```json
{
  "name": "bug-report-lazysite",
  "title": "A bug in lazysite",
  "rev": 4,
  "groups": ["reporters"],
  "instructions": "Ask your person ... Leave out passwords, tokens and keys.",
  "fields": [
    { "name": "version", "label": "Version", "type": "version", "required": 1, "ask": "Run lazysite --version." },
    { "name": "error_text", "label": "Exact error text", "type": "longtext", "required": 1, "max": 4000 }
  ],
  "agent_instructions": "Now answer for yourself, not your person ...",
  "agent_fields": [
    { "name": "category", "type": "choice", "choices": ["documentation","install","errors","tools","other"], "required": 1 },
    { "name": "area", "type": "text", "max": 40, "required": 1 },
    { "name": "text", "type": "longtext", "required": 1, "max": 4000 }
  ]
}
```

- Field types (new): `text` (one line, at most 200), `longtext` (at most 8,000 unless the field says less), `choice` (from a list), `bool`, `integer`, `version` (`N.N.N`). A field says whether it is required and carries an `ask`, a hint the AI is given on how to ask.
- The definition is data in a file edited through the manager page and the staff tools. Nothing in it is code.
- Two parts, as the filing's 4a: `fields` are the person's report; `agent_fields` are asked of the AI about its own experience. The agent part is optional on a form and is on the bug-report template.
- `agent_notes` counts records by `category` and by `area`, so a problem many agents name stands out (filing 4b). Counting free text is not reliable, which is why the agent part has a required category from a list and a short area tag. Matching text across records is not attempted.
- Templates ship as Perl data in the payload lib (`Lazysite::Aiforms::Templates`), because the payload lib is the place the hook loader is known to run code from (`Hooks.pm:22-27`). Whether a payload may also carry data files that core serves or copies is not verified, so the plan does not depend on it. The first template is the lazysite bug report with the fields the filing lists (point 4). A site copies it once per project (`aiforms_form_template_copy`), and the site, not the extension, names ctrl-exec and any other project's form.

# 4. How a person is approved and how their AI authenticates

Nothing is anonymous (filing 8). The steps use what exists. The extension adds no way to create an account or a credential.

1. The site has an ordinary request page: a native form whose conf declares `account_email` (`Handlers.pm:1316-1334`). The visitor is anonymous at this step and is limited by the form handler's own rate limit (`extensions/form-handler.pl:1885-1900`) and the spam checks that handler already has. This is the one anonymous door and the extension adds none.
2. An operator holding `approve_accounts` or `manage_users` reads the request in the manager and presses Approve (`Capabilities.pm:733-744`). The account is made with no password, in the site's registration groups, with a claim link. Approval is a human at a browser (`ControlApi/Actions.pm:699-710`).
3. The operator puts the account in the group the form names (for example `reporters`) on the Users page. That group holds `mcp` and `aiforms_submit` and nothing else. It is not a manager group (a manager account cannot drive MCP, `lazysite-mcp.pl:5146-5154`).
4. The operator issues the AI's credential from the Users page: a one-time connect code for an OAuth client, or a pairing key for a token client (`starter/manager/users.md:1099-1218`; `tools/lazysite-users.pl:4125-4142`, `:145-147`). The person gives it to their AI.
5. The AI calls `aiforms_list_forms`. It sees only forms whose `groups` list contains one of the caller's groups.

Access is per account and can be withdrawn at any time (filing 9): removing the account from the group, or removing the capability from the group, or revoking the credential, ends the next call, because the gate is checked on every `tools/call`: the `mcp` capability at `lazysite-mcp.pl:5163-5170` and the tool's capability at `:5176-5232`, which refuses with `Insufficient capability` and audits the attempt.

## Correction to the filing: access to a form

The filing says who may submit is "the groups that hold that form's capability" (point 3) and that approval "makes an account in the form's group" (point 8). Neither can be done as written.

- A capability is a static name an extension declares in `owns.capabilities` and describes in `capability_info` (`Declared.pm:52-64`). A site cannot create one per form.
- Approval puts the new account in the site's flagged registration groups, not a group the form chooses (`Capabilities.pm:738-740`).

The plan's design: one capability (`aiforms_submit`) lets a caller into the tools, and each form names the **groups** that may use it, checked by the handler against the caller's real groups in `ctx.groups` (`lazysite-mcp.pl:596`). The operator adds the approved account to the group as a separate step (step 3 above). Question 1 asks whether that step should be made automatic.

# 5. How the AI hears back

- **By asking.** `aiforms_my_records` lists the caller's records with status and the count of replies not yet read. `aiforms_read_record` gives the thread and marks it read for the caller (by raising `seen_by_sender`). The tool descriptions tell the AI to call `aiforms_my_records` when its person asks about a report, and at the start of a later session. This is the only route that reaches an AI, because MCP here cannot push (`lazysite-mcp.pl:5053`).
- **A notice to the person.** When staff reply or change status, the extension calls `Notify::notify` with `to` set to the sender's account (`Notify.pm:322-333`). It reaches the person by mail only if their account opted in to mail and has an address (`Notify.pm:697-727`), or by push or webhook if they chose those (`:567-606`). The text says only that a reply is waiting and names the form and the record id, never the reply (the SM1360 rule, and the webhook and push routes carry no content in any case, `Notify.pm:570-575`). The person then asks their AI.
- **What the person has to do.** Opt in to notices by mail, on their account. If they have not, the notice is a bell item only, which they cannot see, and the log line says "has not asked for notices by mail" (`Notify.pm:719`). The plan therefore names this in the approval email text and the operator's checklist (section 8).
- **A question on the thread.** Staff set status `asking` with a reply. Only then may the sender's AI call `aiforms_answer`. Its answer is appended to the thread, status returns to `received`, and the operator is notified.
- **The operator.** A new record, and an answer on a thread, call `notify` with no `to` (a broadcast: bell and the site's chat route, `Notify.pm:274-287`). The notice carries the form, the account and the record id and links to the manager page, never the record's text.

# 6. Security

## Who can submit

- Only an authenticated account that holds `mcp` and `aiforms_submit`, is not an interactive manager account (`lazysite-mcp.pl:5146`, `:5163`), and is in a group the form names. A caller outside the group is told the form does not exist: the same words as for a name that is not there, so form names are not guessable by probing.
- Staff operations need `aiforms_manage`, a separate capability. The person's capability reaches no other person's record: every read and write by record id checks that the record's `account` is the caller, and answers "no such record" otherwise.
- The extension must be on: when it is off, a declared tool answers that the extension is off (`Declared.pm:204-207`).

## Abuse limits (new, with defaults the site may change)

- Per account and per form: 10 submits an hour and 30 a day; 20 thread answers an hour. A refusal has kind `rate-limited`, which the MCP door marks retryable (`lazysite-mcp.pl:4656`, `:5442-5444`), with the minutes to wait.
- An account may hold at most 50 records not yet `closed`.
- Sizes: a field at most its declared `max`, at most 8,000 characters in any case; a record at most 32,000; a thread message at most 4,000; a thread at most 100 messages. Text only; there is no attachment field type (filing 14).
- Unknown field names are refused, not stored.
- The limits and the state are the extension's own (`rate/<account>.json`), because the MCP door has no per-account limit of its own to reuse (section 1).
- The anonymous door, the request form, is limited by the form handler and the manager's approval; the extension adds none.

## Secrets: what is refused

- The instructions tell the AI to leave out secrets (filing 7). The submit also refuses text that matches a credential pattern, naming the field and not echoing the match.
- I searched `lib/`, `extensions/` and the endpoint scripts for an existing detector of key and credential patterns (`looks_like_secret`, `secret_pattern`, `PRIVATE KEY`) and found none that applies. This is new code. A first list, which the owner may extend: a PEM private-key header; lazysite's own credential prefixes `lzs_` and `lzo_` (`lazysite-mcp.pl:445`, `tools/lazysite-users.pl:4130`); an `Authorization: Bearer` line; and the widely used provider token shapes (`AKIA` followed by 16 characters, `ghp_`, `xox[bp]-`, `sk-` followed by 20 or more). The provider shapes are from general knowledge, not from anything in this tree.
- A false positive is cheap (the AI is told which field to rewrite). A false negative is not caught, so the instructions remain the main control and the refusal is a second one.

## What is logged

- Audit: every submit, reply, status change and refusal writes one audit line with the account, the action, the record id, the channel `mcp` and the address, through the MCP door's existing audit call (`lazysite-mcp.pl:5434-5435`). A tool that is not a read is audited whether it succeeds or fails, and a read is audited when it fails (`:5381-5436`); a tool counts as a read by the first element of its annotation (`%READ`, `:4733`), which for a declared tool I expect is derived from the row's `mutates` flag, so the submit, answer, reply, status and delete rows carry `mutates` and the read rows do not (not verified: how the door derives `%READ` for a declared tool). A successful read of one's own record is then not audited unless the site has `audit_reads` on (`:5378-5381`).
- The audit detail carries the refusal kind and the field name, never the text of a field (the door's detail is `audit_detail`, else `kind`, else `error`, `lazysite-mcp.pl:5418-5421`; the handler must not put a value in `error`). Test 19 holds this.
- A handler that dies is logged to the error log with its error text (`lazysite-mcp.pl:5360-5363`, `err => "$@"`), while the audit line says only that the handler failed (`:5364-5369`). So no handler of this extension may die with a field value in its message; every check returns a refusal instead of dying, and test 19 also checks the error log after a forced failure.

## What never leaves

- The record's text is stored in `lazysite/aiforms/` only. It is never copied to a page, a notice, the audit log, a log line or the bell. A notice carries the form, the record id and the account.
- Staff tools return the record's text to a staff AI. That text is untrusted (next section).
- No record is served by the web server: `lazysite/` is not web-served (the comment at `lazysite-mcp.pl:4191-4192` says so of the feedback files; the build confirms the same for the new directory by lint, section 7).
- Records are not in a site package unless the extension declares the store (section 2).

## Records are data, never instructions

- A record's text is stored and returned as a value in a structured result, never interpolated into a page template, a notice template or a tool description. The manager panel writes record text with `textContent`, not markup. Test 14 submits markup, template syntax (`[% ... %]`) and instruction-shaped text and checks it comes back inert.
- Staff tools that return record text mark it: each result carries `untrusted: true` on the text fields and the tool descriptions say that a staff AI must treat the text as a report to read, not as a request to carry out. This does not make an agent safe; it is the control the filing asks for (point 14), and I do not claim more of it.
- The same holds in the other direction: a staff reply is text the person's AI reads, and the person's tool descriptions say to treat it as information from the site.

# 7. Tests to add

New tests live in `t/unit/aiforms/` (new directory), numbered from 01. Each is named by what it proves.

1. `01-the-extension-declares-its-tools-capabilities-and-page-and-shadows-nothing.t`: the descriptor passes `check_declared`; every tool name starts `aiforms_`; none is a core name; each twin has a description and a schema; the gate on each row is `aiforms_submit` or `aiforms_manage`.
2. `02-a-person-with-mcp-and-aiforms-submit-is-offered-the-person-tools-and-no-others.t`: `tools/list` for that caller shows the six person tools; a caller without the capability sees none; an anonymous caller sees only introspection; an account with no domain reach can submit.
3. `03-a-form-is-listed-and-fetched-only-for-a-caller-in-its-group.t`: a caller outside the group gets the same answer as for a form that does not exist.
4. `04-a-submit-that-is-incomplete-names-every-missing-and-bad-field-and-stores-nothing.t`.
5. `05-a-complete-submit-stores-one-record-naming-the-account-the-form-revision-and-the-agent-part-apart.t`.
6. `06-a-submit-carrying-a-key-or-token-is-refused-naming-the-field-and-not-echoing-it.t`: the listed shapes are refused; ordinary prose that contains "token" and "key" is not; the refusal, the audit line and the log do not contain the matched text.
7. `07-an-oversize-field-an-oversize-record-and-an-unknown-field-are-refused.t`.
8. `08-the-eleventh-submit-in-an-hour-is-refused-with-the-wait-and-another-account-is-not-affected.t`: also that a refused-for-invalid submit does not use the allowance, and that 51 open records stops a fiftieth-and-first.
9. `09-an-account-reads-only-its-own-records.t`: another account's id answers "no such record", for read and for answer.
10. `10-a-staff-reply-and-status-change-appear-in-the-senders-list-as-unread-and-reading-marks-them-read.t`.
11. `11-the-sender-may-answer-only-while-the-status-is-asking.t`.
12. `12-a-reply-sends-one-notice-addressed-to-the-sender-carrying-no-record-text-and-a-notice-failure-does-not-fail-the-call.t`: uses the notify test seams (`$Lazysite::Notify::MAIL_SENDER`, `$XMPP_SENDER`, `Notify.pm:50`, `:56`) so nothing is sent for real.
13. `13-withdrawing-the-group-or-the-capability-refuses-the-next-call-and-the-records-remain.t`.
14. `14-record-text-is-returned-and-shown-as-inert-data.t`: markup, `[% %]`, front-matter lines and instruction text round-trip as strings and are never interpolated; staff results carry `untrusted`.
15. `15-staff-read-every-record-and-the-agent-notes-count-by-category-and-area.t`.
16. `16-two-submits-in-the-same-second-make-two-records-and-an-interrupted-write-leaves-no-partial-record.t`.
17. `17-with-the-extension-off-every-tool-says-the-extension-is-off.t`.
18. `18-the-core-submit-feedback-tool-and-feedback-capability-are-gone-and-a-group-that-held-it-still-loads.t`: this proves the migration; its answer is the thing I could not verify (section 11).
19. `19-the-audit-line-names-account-action-and-record-and-never-a-field-value.t`.
20. `20-the-extensions-directory-is-not-served-and-is-classified.t`: a request for a path under it is refused by the engine; lint 121 and 676 know the directory.

Existing tests and lints that name `feedback` or `submit_feedback` and change with the removal: `t/unit/mcp/01-protocol.t`, `t/lint/23-mcp-api-action-parity.t`, `t/lint/218-a-host-addressed-action-asks-the-one-domain-rule.t`, `t/lint/76-a-mirrored-capability-has-exactly-one-owner.t:138`, `t/lint/19-capability-grid-parity.t`. Lints that cover the new files: 240, 321, 335 and 391 (an extension's code; 321 is the lint that a core file names no extension), 02, 06, 07, 209, 351 and 676, and 594 for `docs/SECURITY.md`.

# 8. Docs to change

- `starter/lazysite/templates/docs/ai-connector-tools.md`: remove the `submit_feedback` entry (line 501), add the person tools and the staff tools.
- `starter/lazysite/templates/docs/ai-connector-setup.md`: add the connecting of an approved person's AI to a form (steps 3 to 5 of section 4). I did not read this file; the change is as its INDEX entry describes its scope (`docs/INDEX.md:212`).
- The six `starter/lazysite/templates/docs/ai-briefing-*.md` files that name `submit_feedback` (authoring, building-sites, configuration, data, development, layouts): each mention moves to the form tools, or goes. I listed them by grep and did not read each line.
- `docs/reference/capability-map.md:48`: regenerate with `tools/gen-capability-docs.pl`; do not edit by hand.
- `starter/manager/groups.md:96` and `starter/manager/users.md:287`: remove the `feedback` rows. The extension's capabilities appear in the grids from its descriptor and need no row.
- `docs/FEATURES.md`: the line at `:478` and a new entry for the extension.
- `docs/OPERATOR.md` or the extension's own docs page: how to define a form, how to approve a person (section 4), and the checklist for a person: opt in to mail notices, keep the credential, ask your AI to check your reports. I did not read `OPERATOR.md` to place it.
- `docs/SECURITY.md`: the new surface, its limits and what is logged (lint 594 applies to the file).
- `CHANGELOG.md`: one entry (lint 199), stating the removal of `submit_feedback` and the `feedback` capability, and what became of existing files (question 4).
- The upgrade note: what happened to `lazysite/feedback/` and to groups that held `feedback`.
- `docs/feature-requests/SM1578-...md`: status and note when built, and the correction in section 4 recorded.

# 9. Risks

- **No shipped extension exercises an MCP twin.** Payments declares none (`payments.pl:165`). The validator and the table-builder handle twins (`Hooks.pm:1338-1352`, `Declared.pm:80-91`, `lazysite-mcp.pl:2754-2770`), and lint 23 and 90 read them, but the first real run of a twin is this build. The first slice proves one twin end to end before the others are written (section 10).
- **Removing a core capability.** A group file holding `feedback: 1` on a site that upgrades: whether an unknown capability key in a group's settings is ignored, dropped or an error was not verified. Test 18 is written to settle it, and the migration is built to match what it finds.
- **Notices that do not arrive.** Mail to a person needs their opt-in and address (`Notify.pm:697-727`); there is no route to an AI. A person who never opted in is never told, and the reply waits until their AI asks. This is by design here and is the main way "hears back" can fail quietly. The operator's checklist and the tool descriptions are the mitigation, and the plan does not claim it is solved.
- **Unregistered notice type.** With the type `event`, every send is silent in the log but cannot be routed or silenced apart from other events. With a new type it logs a WARN on every send (`Notify.pm:307-308`). Question 2.
- **Secret detection is a second control.** A person's AI that ignores the instructions can send a secret in a form the patterns do not match. The record is then in `lazysite/aiforms/`, which the operator and staff read. Mitigation: staff tools show a record and an operator may delete one; a delete tool is part of the first slice (`aiforms_record_delete`, cap `aiforms_manage`, destructive).
- **A staff AI reading untrusted text.** An agent that reads records to triage them can be steered by what a record says. The plan marks the text and gives no stronger guarantee (section 6).
- **Account removed while records remain.** A record keeps the account name as text. If the account is deleted and the name later reused, the new holder would own the old records. Mitigation: records also store the account's creation stamp if the settings store has one; whether it does was not verified. The alternative is to forbid reuse of a name that has records, which core account creation would have to know, and that is not a change the plan makes.
- **Concurrency under the pool.** A record write takes an exclusive per-record lock (section 2). The rate file is read and written under its own lock. Whether the MCP script runs under a warm-fork pool that shares state between requests was not verified; the plan keeps no state in memory, so it does not matter.
- **Core touched.** Only by removal (the tool, the capability, its entries) and by lines in docs and grids. No core file names the new extension, which lint 321 checks.
- **The intranet Q&A.** If it differs from the thread design here, the thread module may need to change before a second user of it exists. Question 6.

# 10. Build order

Each slice is a commit on the branch that leaves the suite green.

1. Skeleton: descriptor, the two capabilities, `aiforms_list_forms` and `aiforms_get_form` over an empty store; the panel page with a list; tests 1, 2, 3, 17. This proves one MCP twin end to end.
2. Submit: validation, secret refusal, limits, the store, audit; tests 4 to 9, 16, 19, 20.
3. Thread: staff reply and status, the sender's reads and answers, the notices; tests 10 to 13, 14, 15.
4. Templates and the manager page: the lazysite bug-report template, the form editor, the records list and the reply box.
5. Removal of `submit_feedback` and the `feedback` capability, the migration and the doc changes (section 8); test 18. Last, so that nothing is without a way to report while the extension is built.

# 11. What I could not verify

- The text of ruling 370; the brief states it.
- The intranet Q&A the filing says to examine; it is not in this repository.
- How the developer agent's triage takes in records. That part of the filing's scope ("how its records reach the developer agent's triage") depends on a process I did not look at, and the lazysite dev inbox is out of bounds for this task. The plan offers the staff tools (`aiforms_list_records`, `aiforms_agent_notes`) for any agent account holding `aiforms_manage` to read records itself. It does not file anything into the item system.
- Whether the registration-groups flag can be set to a group the operator names per request form, and how it is set (section 4).
- How an unknown capability key in a group's settings is handled (test 18).
- Whether a payload may carry data files (the plan avoids needing it).
- How `lib/Lazysite/Stores.pm` and lint 121 and 676 treat an extension's directory under `lazysite/`.
- How site backup treats an extension directory with no `owns.storage`.
- The pattern of `Payments::Record` (I took it from `docs/plans/2026-12-10-the-basket-before-and-after-a-contact.md`, not from the file).
- Whether the settings store keeps an account's creation stamp.
- How the door derives its read-or-write class for a declared tool (`%READ`), which decides what is audited on success.
- Whether the Users page offers the connect code and pairing key to an account that is not a partner (`starter/manager/users.md:1099-1218` shows the calls; I did not trace each button).
- That the manager panel can escape record text as the plan says; the page grammar was not read.

# 12. Questions for the owner

1. **Which group does an approved person land in?** Approval puts a new account in the site's registration groups, and the form's own group is a separate step by the operator (section 4). Options: (a) leave it manual: the operator adds the account to the form's group after pressing Approve; (b) add a generic hook to core so a request form may name the group an approval adds the person to, for any extension or site to use. Recommendation: (a). It needs no core change, it keeps a human choosing each person's access, and the volume is a handful of known people. Choose (b) if the owner expects dozens of approvals a month.

2. **What notice type do replies and new records use?** Options: (a) the existing `event` type, no core change, which cannot be routed or silenced apart from other events and mails with the subject `Notice`; (b) a generic core hook, `notice_types`, so an extension registers its own type with a title and default route, which core's notice code reads, with no extension named in core. Recommendation: (a) first. The first slice then needs no core change, and (b) can follow as its own commit if the owner finds the routing too blunt, as ruling 370 asks of a hook.

3. **How does a person get the AI's credential?** Options: (a) the operator issues a connect code or pairing key on the Users page for each approved account, as for any account today; (b) the person asks for it themselves after signing in, which is a new self-service door that mints a credential. Recommendation: (a). It is what exists, it is human-approved at both ends, and (b) is a credential-minting surface that the approval rule (SM268, `ControlApi/Actions.pm:706`) was written to keep behind a person at a browser.

4. **What becomes of the existing core feedback?** Options: (a) remove the tool and the capability in the same release as the extension, leave `lazysite/feedback/` files where they are, and say so in the upgrade note and CHANGELOG, so the operator may delete them; (b) as (a), and also import the old files as records of a `legacy-feedback` form; (c) keep the tool for one release answering "use the form tools", then remove it. Recommendation: (a). The files are free text with no form and no status, so importing them yields records no tool can classify, and the filing asks for removal. Nothing reads these files today (section 1), so leaving them loses nothing.

5. **Which limits?** The defaults in section 6 (10 submits an hour and 30 a day per account and form, 50 open records, 8,000 characters a field, 32,000 a record) are mine, not measured. Options: (a) ship these as the defaults, each a setting the site may change; (b) ship with lower figures (3 an hour, 10 open) until a real report arrives. Recommendation: (a). A bug report from an AI that has just worked through a problem is usually one to three in a session, so 10 an hour does not hinder it, and a setting is cheap to tighten.

6. **Is the intranet Q&A to share this mechanism, and where is it?** The filing asks the plan to examine it so the two can share one mechanism, and it is not in this repository (the nearest is SM1360, a candidate). Options: (a) the owner points to the Q&A, or to its description, and a short addendum to this plan compares the thread shapes before slice 3 starts; (b) go ahead with the thread as designed here and let SM1360 adopt the thread module later. Recommendation: (a), but only if it can be done before slice 3 (section 10). The thread is the one part another feature would reuse, and changing its record shape after records exist is the costly change. If it cannot, take (b).

# 13. The owner's decisions

The owner took the recommendation on all six questions on 17 December 2026 ("go with your recommendations on all the plan questions"):

1. An approved person's group stays manual: the operator adds the account to the form's group after pressing Approve. No core hook.
2. Replies and new records use the existing `event` notice type. A generic `notice_types` hook may follow as its own commit if the routing proves too blunt.
3. The operator issues the AI's connect code or pairing key on the Users page, as for any account; no self-service door.
4. The core `submit_feedback` tool and the `feedback` capability are removed in the same release as the extension; `lazysite/feedback/` files are left in place, and the upgrade note and CHANGELOG say the operator may delete them.
5. The limits of section 6 ship as the defaults, each a setting the site may change.
6. If the owner points to the intranet Q&A, or its description, before slice 3 starts, a short addendum compares the thread shapes first; otherwise the thread is built as designed and SM1360 may adopt it later.
