---
id: SM1525
title: "SM1525: functions the manager has no screen for"
subtitle: "About 75 site functions reach the control API, MCP or the CLI and no manager page; ten are worth a screen, and the release manager has ruled that remaps and site backup download get one."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-29
raised-by: "the developer agent, from a read-only audit of the manager pages against the control API, MCP and CLI on main 9d565ab3f"
area: manager
status-note: "SHIPPED (0.17.10): R1 and R2 built (ruling 312): a manager page for the URL remapper, and the Backups package rows call site-backup-download. R3-R10 await the release manager's priority."
---

# What was seen

A read-only audit on main 9d565ab3f (0.17.8) listed every function a site user or sysop can call
through the control API (206 core actions, 13 extension actions), MCP (115 tools), the users tunnel
(39 verbs) and the site-user CLI (73 subcommands), and matched each against the action names the
manager pages under `starter/manager` call.

About 75 distinct functions have no caller in the manager and no equivalent under another name: 34
core control-API actions, 10 MCP-only tools, 10 of the 13 extension actions, 9 users verbs and 12
CLI-only subcommands. No manager page calls an action that does not exist.

An absence is a text search that found no caller (patterns and paths in the audit working file,
`tmp/ui-audit-2026-11-29.md`); a page that builds an action name from pieces would be missed.

# Deliberate absences

These stay out of the manager, as recorded:

- `acl purge-history`, `site-move` (export, import, rehost) and `backups --restore-full`: a command
  and not a button, because the package carries accounts and secrets (lazysite-cli.pl around line 164).
- `accounts-import-stage` (SM1053): the manager has the review half only.
- `payments` actions (SM1158) and `audit-trail-set` (N13-04): operator acts kept off MCP; no UI ruling.

# Oddity

`t/lint/23-mcp-api-action-parity.t` says `page-copies` and `data-wizard` exist "for the manager", and
no manager page calls either. Either a page reaches them in a way the search did not find, or the
comment is out of date.

# What is asked

R1
: Remaps get a manager page: list and save the host-redirect rules (`remap-list`, `remap-save`).
  SM802 keeps them off MCP; it does not keep them off the manager (ruling 312). Operator only.

R2
: The Backups page downloads a site package (`site-backup-download`), beside create, inspect,
  upload, apply and delete. SM263 keeps it off token clients; the cookie manager gets it (ruling 312).

R3
: The Data page lists, reads, restores and deletes the safety exports a rebuild or migrate writes
  first (`data-safety-exports`, `-read`, `-restore`, `-delete`). The page already names the export
  after a rebuild and offers no way back to it.

R4
: The Data page drops a table (`data-table-drop`), with the destructive confirmation the action
  already declares.

R5
: The forms pages delete a form (`form-delete`) and set its upload rules (`form-uploads-save`).
  With SM1523 (a delete leaves files behind).

R6
: The Files or Edit page turns content history on (`git-init`) where it is off.

R7
: The Edit page offers a PDF of the page (`page-pdf`).

R8
: The Edit page checks a page without saving (the `validate_page` rules), and a site audit
  (`audit_site`) is reachable from the manager.

R9
: The Files page searches content and replaces text across files (`search_files`, `replace_text`).

R10
: The Cache page regenerates the registries (`regenerate-registries`) beside Clear cache.

R11
: Each of R1-R10 is reached only by the capability its action already requires; a page adds no
  grant.

Not asked: `audit-trail-set`, payments, Odoo status and secret actions, briefs and `connector-call`
in the manager. They are listed in the audit for a later ruling.

Filed by the lazysite developer agent (n903).
