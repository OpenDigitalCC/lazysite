---
title: "lazysite - control API actions"
subtitle: "Every action the control API dispatches, what it requires, and what it takes"
brand: plain
standard-margins: true
---

**Generated file - do not edit by hand.** Produced by `tools/gen-capability-docs.pl actions` from `lib/Lazysite/ControlApi/Actions.pm`, which `t/lint/58-action-reference-matches-the-dispatch.t` re-extracts from the dispatcher in `lazysite-manager-api.pl` and fails on any difference.

**One spelling, `extension-*`.** SM817 named the fourteen bundled units extensions - they ship in the package and the operator switches one off rather than installing it - and SM1142 removed the old spelling of their actions: a caller that sends it is told the `extension-*` name instead.

An authenticated caller should ask `action=actions-list` instead: it returns this same table already narrowed to what that account may call. This page is the static model, for humans and for readers with no credential.

## Reading the capability column

any of the listed
: hold any ONE of them and the action is available.

any authenticated
: introspection - no particular grant needed.

cookie only
: **not reachable with a token.** The manager UI calls it and an agent cannot. This is the state a caller can discover no other way, and the reason a refusal here is a boundary rather than a missing grant.

## Reading the parameters column

`query`
: read from the query string.

`body`
: read from the JSON request body.

`query_or_body`
: the action accepts either. Several read the query string and fall back to the body, so a caller sending only one of them still works.

A blank cell means the dispatcher reads no parameter of its own for that action. Where a branch hands the request to a helper that reads one internally, neither the table nor the lint can see it - so this page is accurate about what it lists rather than exhaustive per action.

## Paging

Every list that grows pages on one contract (`Lazysite::Paging`), in the manager, the control API and the connector tools. An action that takes `limit` and `cursor` in its table below is paged: accounts (`users`, sub-actions `list`, `users-detail`, `users-page`), `groups-list`, `form-submissions`, `data-rows`, `data-row-changes`, `git-history` and `git-history-summary`. The connector tools take the same two parameters (`list_groups`, `read_form_submissions`, `read_data_rows`, `list_row_changes`, `list_versions`, `list_content_history`).

`limit`
: how many entries one reply holds: a whole number from 1 to 500. Sent without a `cursor`, it starts the list; a `cursor` sent without a `limit` gets 50. A number over 500 is clamped to 500, and the reply's `limit` says what was used. Not a whole number, or 0: refused as `invalid`, `field` `limit`.

`cursor`
: the `next_cursor` of the previous reply, exactly as given. It is opaque: it names the list and a position and nothing else, carries no authority (every page is read and gated as the first was) and is not to be built or altered. A cursor that is not the list's own (another list's, a changed one, one that is no cursor) is refused as `invalid`, `field` `cursor`, and the list is not read.

`find` and `user` (accounts, sub-action `users-page` only)
: `find` is a text: the page covers only the accounts whose name contains it (a plain substring, any case, at most 100 characters, taken literally on the characters sent: no Unicode normalisation, and a space in it is a space (the Users page trims the text before it asks, the API does not); longer is refused as `invalid`, `field` `find`), paged by `limit` and `cursor`, and `total` counts the matches. A `cursor` belongs to the `find` it was given for: sent with another text, or none, it is refused as `invalid`, `field` `cursor`. `user` is one account's name: `users` holds that account's row, built as a page builds it, and is empty for a name no page lists; `limit`, `cursor` and `find` are not read with it. The reply also names the account's sub-accounts, `sub_users`, when it holds the row.

`next_cursor`
: in the reply, when entries remain past this page. Absent at the end of the list, which is how a caller knows it has reached it.

`total`
: in the reply where counting is cheap: the whole list, not the page (accounts, groups, rows, the content-history file list). Not given for a file's versions or a table's row changes, where it would mean reading the whole history.

A call with neither `limit` nor `cursor` is answered as it always was: every account, every group, the first 200 rows, the newest 500 submissions, the newest 50 (at most 200) versions and row changes, and no paging keys in the reply. Two lists keep a parameter they had: `data-rows` still takes `offset` (the same position as a cursor; send one or the other) and its reply keeps `total`. A list that changes between two pages can repeat or skip an entry at the seam. `form-submissions` pages run newest first through the whole store: the first page is the newest rows, each `next_cursor` reaches the older ones, and rows keep file order within a page. The audit trail keeps its own `page` and `per_page`.

## The actions

```datatable
columns: Action | Requires | Parameters
widths: 5.4cm | 4.8cm | X
bold: 1
tone: medium
---
`accounts-import-apply` | cookie only | id (body), confirm (body), mail (body), updates (body), run (body)
`accounts-import-list` | cookie only |  
`accounts-import-plan` | cookie only | id (query)
`accounts-import-remove` | manage_users | id (body)
`accounts-import-stage` | manage_users | accounts (body), csv (body)
`acl-get` | manage_content | path (query)
`acl-remove` | manage_content | path (query)
`acl-set` | manage_content | path (query_or_body), read (body), write (body), owner (body), draft (body), addresses (body), addresses_deny (body), history (body), paths (body)
`actions-list` | any authenticated |  
`address-profile-delete` | cookie only | name (body)
`address-profile-names` | cookie only |  
`address-profile-set` | cookie only | name (body), entries (body)
`address-profiles` | manage_users |  
`aiforms-agent-notes` | aiforms_manage | form (query), since (query)
`aiforms-answer` | aiforms_submit | id (body), text (body)
`aiforms-form-delete` | aiforms_manage | name (body)
`aiforms-form-list` | aiforms_manage |  
`aiforms-form-read` | aiforms_manage | name (query)
`aiforms-form-save` | aiforms_manage | form (body)
`aiforms-get-form` | aiforms_submit | form (query)
`aiforms-list-forms` | aiforms_submit |  
`aiforms-list-records` | aiforms_manage | form (query), status (query), account (query), since (query), limit (query), offset (query)
`aiforms-my-records` | aiforms_submit | form (query), status (query), since (query)
`aiforms-read-record` | aiforms_submit | id (body)
`aiforms-read-record-staff` | aiforms_manage | id (query)
`aiforms-record-delete` | aiforms_manage | id (body)
`aiforms-reply` | aiforms_manage | id (body), text (body), status (body)
`aiforms-set-status` | aiforms_manage | id (body), status (body), reference (body)
`aiforms-submit` | aiforms_submit | form (body), fields (body), agent (body)
`aiforms-template-copy` | aiforms_manage | template (body), name (body), groups (body)
`aiforms-template-list` | aiforms_manage |  
`aliases-list` | manage_content | host (query), path (query)
`analyse_visitors` | analytics | window (query), day (query), month (query), index (query), trails (query), host (query), by_host (query), by_account (query)
`artifact-backups-delete` | purge | path (query)
`artifact-manifest` | manage_themes / manage_layouts |  
`artifact-validate` | manage_themes / manage_layouts |  
`audit` | audit | user (query), target (query), start (query), end (query), page (query), per_page (query), view (query)
`audit-trail-set` | audit_switch | state (body), reason (body)
`backup-create` | cookie only | scope (query)
`backup-delete` | cookie only | name (query_or_body)
`backup-download` | cookie only | name (query)
`backup-list` | cookie only |  
`backup-restore` | cookie only | name (query), replace (query)
`bad-url-block` | manage_config | ip (query)
`bad-url-blocks` | manage_config | ip (query)
`bad-url-pattern-add` | manage_config | pattern (query_or_body)
`bad-url-unblock` | manage_config | ip (query)
`brief-append` | manage_briefs | path (query), entry (body)
`brief-delete` | purge | path (query)
`brief-read` | manage_content / manage_briefs | path (query)
`briefs-list` | manage_content / manage_briefs |  
`briefs-migrate` | manage_briefs |  
`cache-invalidate` | cookie only | path (query), host (query)
`cache-list` | cookie only |  
`channel-services` | cookie only |  
`config-read` | manage_config |  
`config-set` | manage_config | key (query_or_body), value (query_or_body)
`connector-call` | any authenticated | id (body), payload (body), row (body)
`connector-calls` | manage_connectors | connector (query), state (query), limit (query)
`connector-delete` | manage_connectors | id (body)
`connector-list` | manage_connectors |  
`connector-save` | manage_connectors | id (body), connector (body)
`connector-secret-set` | manage_connectors | id (body), secret (body)
`copy` | cookie only | path (query), to (query)
`csrf-token` | cookie only |  
`data-export` | manage_data | table (query), format (query)
`data-import` | manage_data | table (query), apply (query)
`data-migrate` | manage_data | table (query)
`data-migrate-plan` | manage_data | table (query)
`data-rebuild` | manage_data | table (query_or_body), confirm_lost (body)
`data-row-changes` | manage_data | table (query), key (query), limit (query), cursor (query)
`data-row-delete` | manage_data / write_data | table (query_or_body), key (query_or_body)
`data-row-save` | manage_data / write_data | table (query_or_body), key (query_or_body), row (body)
`data-row-switch` | manage_data / write_data | table (query_or_body), key (query_or_body), available (query_or_body)
`data-row-undo` | manage_data / write_data | table (query_or_body), change (query_or_body)
`data-rows` | manage_data | table (query), order_by (query), order (query), limit (query), offset (query), cursor (query)
`data-safety-export-delete` | purge | file (query_or_body)
`data-safety-export-read` | manage_data | file (query)
`data-safety-export-restore` | manage_data | file (query_or_body), apply (query_or_body)
`data-safety-exports` | manage_data |  
`data-table` | manage_data | table (query)
`data-table-acl-get` | manage_content | table (query)
`data-table-acl-remove` | manage_content | table (query)
`data-table-acl-set` | manage_content | table (query_or_body), owner (body), read (body), write (body)
`data-table-drop` | housekeeping | table (query_or_body), confirm (body)
`data-table-refresh` | manage_data | table (query_or_body)
`data-table-save` | manage_data | table (query_or_body), descriptor (body)
`data-table-source` | manage_data | table (query)
`data-tables` | manage_data |  
`data-wizard` | manage_data / write_data | wizard (query)
`data-wizard-run` | manage_data / write_data | wizard (query_or_body), key (query_or_body), answers (body), save (body)
`data-wizard-save` | manage_data | wizard (query_or_body), definition (body)
`data-wizards` | manage_data / write_data |  
`delete` | cookie only | path (query)
`describe-capabilities` | any authenticated |  
`display-names` | any authenticated | logins (query_or_body)
`domain-add` | manage_domains | host (body), content_root (body), site_url (body), site_name (body), theme (body), layout (body), nav_file (body), search_default (body), lang (body), lang_group (body), allowed_groups (body), seed (body)
`domain-alias-add` | manage_domains | host (body), alias_of (body), site_url (body), site_name (body), theme (body), layout (body), nav_file (body), search_default (body), lang (body), lang_group (body)
`domain-check` | manage_domains | host (query)
`domain-preview` | manage_domains | host (query)
`domain-remove` | manage_domains | host (body), purge (body)
`domain-set` | manage_domains | host (body), key (body), value (body)
`domains-list` | manage_domains |  
`extension-action` | cookie only | extension (query), script (body), action_id (body), params (body)
`extension-disable` | cookie only | script (body)
`extension-enable` | cookie only | script (body)
`extension-list` | cookie only |  
`extension-read` | cookie only | extension (query), script (body)
`extension-save` | cookie only | extension (query), script (body), values (body), add (body)
`file-download` | cookie only | path (query)
`file-upload` | cookie only | path (query)
`file-zip-download` | cookie only |  
`form-delete` | manage_forms | form (query_or_body), confirm (body)
`form-list` | read_submissions |  
`form-notify-save` | manage_forms | form (query_or_body), notify (body)
`form-spam-save` | manage_forms | form (query_or_body), site_spam_keywords (body), spam_keywords (body), spam_own_domain (body)
`form-submission` | read_submissions | file (query), id (query)
`form-submission-approve` | cookie only | file (query_or_body), id (body)
`form-submission-confirm` | cookie only | file (query_or_body), id (body)
`form-submission-delete` | delete_submissions | file (query_or_body), id (body)
`form-submissions` | read_submissions | form (query), file (query), limit (query), cursor (query)
`form-submissions-delete-bulk` | delete_submissions | file (query_or_body), ids (body)
`form-targets-read` | manage_forms / manage_data / manage_connectors | form (query)
`form-targets-save` | manage_forms | form (query_or_body), handlers (body), targets (body)
`form-uploads-save` | manage_forms | form (query_or_body), uploads (body), max_kb (body), max_files (body), accept (body)
`git-history` | manage_content | path (query), limit (query), cursor (query)
`git-history-summary` | manage_content / manage_config | limit (query), cursor (query)
`git-init` | manage_config |  
`git-restore` | manage_content | path (query), sha (query)
`git-show` | manage_content | path (query), sha (query)
`git-status` | manage_content |  
`group-delete` | manage_users | group (body)
`group-set` | manage_users | group (body), caps (body)
`groups-list` | manage_users | limit (query), cursor (query)
`handler-delete` | manage_forms / manage_data / manage_connectors / manage_notifications / manage_odoo | id (body)
`handler-list` | manage_forms / manage_data / manage_connectors / manage_notifications / manage_odoo |  
`handler-save` | manage_forms / manage_data / manage_connectors / manage_notifications / manage_odoo | id (body), type (body), name (body), enabled (body), domain (body)
`key-revoke` | cookie only |  
`keys-list` | cookie only |  
`lang-status` | manage_content | group (query)
`layout-activate` | manage_layouts | layout (query), theme (query), host (query)
`layout-delete` | manage_layouts | layout (query), path (query)
`layout-install` | manage_layouts |  
`layouts-available` | manage_themes / manage_layouts |  
`layouts-install` | cookie only |  
`layouts-manifest` | manage_themes / manage_layouts |  
`layouts-release-contents` | cookie only | tag (query)
`layouts-releases` | cookie only |  
`layouts-repo-get` | cookie only |  
`layouts-repo-set` | cookie only | value (body)
`list` | cookie only | path (query)
`lock` | cookie only | path (query)
`me` | cookie only |  
`me-2fa-confirm` | cookie only | code (body)
`me-2fa-disable` | cookie only | current_password (body), code (body)
`me-2fa-enrol` | cookie only | current_password (body)
`me-notices` | cookie only |  
`me-notices-seen` | cookie only | id (body), dismiss (body)
`me-passkey-add` | cookie only | id (body), client_data (body), authenticator_data (body), public_key (body), alg (body), label (body)
`me-passkey-begin` | cookie only | current_password (body), assertion (body)
`me-passkey-remove` | cookie only | id (body)
`me-passkeys` | cookie only |  
`me-password` | cookie only | current_password (body), new_password (body)
`me-phone` | cookie only | phone (body)
`me-push` | cookie only |  
`me-push-subscribe` | cookie only | endpoint (body)
`me-push-unsubscribe` | cookie only | endpoint (body)
`me-recovery-codes` | cookie only | current_password (body), code (body)
`me-session-revoke` | cookie only | sid (body)
`me-sessions` | cookie only |  
`me-sign-out-everywhere` | cookie only |  
`migrate-to-local` | cookie only | path (query)
`mkdir` | cookie only | path (query)
`move` | cookie only | path (query), to (query)
`nav-read` | any authenticated | host (query), name (query)
`nav-save` | manage_nav | items (body), host (query_or_body), name (query_or_body)
`notices` | notifications |  
`notices-seen` | cookie only | id (query), dismiss (query)
`notify-outbox-list` | manage_notifications | rule (query), id (query)
`notify-outbox-retry` | manage_notifications | rule (body), id (body)
`odoo-bindings` | any authenticated |  
`odoo-calls` | manage_odoo | binding (query), limit (query)
`odoo-confirm` | any authenticated | plan (body)
`odoo-dismiss` | settle_odoo_writes | run (body), reason (body)
`odoo-readcache-purge` | manage_odoo | what (body)
`odoo-readcache-stock-map` | manage_odoo |  
`odoo-readcache-stock-map-set` | manage_odoo | map (body)
`odoo-resume` | any authenticated | run (body), assume_done (body), assume_not_done (body)
`odoo-run` | any authenticated | binding (body), params (body)
`odoo-secret-clear` | manage_odoo | grant (body), scheduled (body)
`odoo-secret-set` | manage_odoo | secret (body), grant (body), scheduled (body), login (body)
`odoo-status` | manage_odoo |  
`odoo-unknown-runs` | settle_odoo_writes |  
`page-copies` | manage_content |  
`page-copy` | manage_content | path (query)
`page-copy-discard` | manage_content | path (query)
`page-copy-publish` | publish_copies | path (query), via (query)
`page-pdf` | manage_content | path (query)
`pages` | manage_content / manage_nav |  
`payments-calls` | manage_payments | attempt (query), kind (query), outcome (query), limit (query)
`payments-choices` | manage_payments |  
`payments-handoff-run` | manage_payments |  
`payments-link` | manage_payments | order (body), website (body)
`payments-list` | manage_payments | state (query), handoff (query), flag (query), order (query), limit (query), offset (query)
`payments-pay-page-copy` | manage_payments |  
`payments-postings-set` | manage_payments | payment_method_line_id (body), journal_id (body)
`payments-secret-clear` | manage_payments | mode (body), kind (body)
`payments-secret-set` | manage_payments | mode (body), kind (body), secret (body)
`payments-status` | manage_payments |  
`preview` | cookie only | path (query), theme (query)
`preview-clear` | cookie only |  
`preview-grant` | manage_themes / manage_layouts |  
`preview-public` | manage_content | path (query)
`principals` | cookie only |  
`protected-sections` | cookie only | path (query)
`publictools-form-fields` | any authenticated | page (query)
`publictools-list-tables` | any authenticated |  
`publictools-read-page` | any authenticated | page (query)
`publictools-read-table` | any authenticated | table (query), limit (query), offset (query)
`publictools-search` | any authenticated | q (query)
`publictools-site` | any authenticated |  
`publictools-submit-form` | any authenticated | page (body), fields (body)
`read` | cookie only | path (query)
`recent-changes` | cookie only | window (query)
`regenerate-registries` | manage_content |  
`remap-list` | manage_domains |  
`remap-save` | manage_domains | host (body), rules (body)
`renew-lock` | cookie only | path (query)
`rotate-auth-secret` | cookie only |  
`save` | cookie only | path (query), content (body), mtime (body)
`schedule-delete` | manage_forms / manage_data / manage_connectors / manage_odoo | id (body)
`schedule-list` | manage_forms / manage_data / manage_connectors / manage_odoo |  
`schedule-save` | manage_forms / manage_data / manage_connectors / manage_odoo | id (body), handler (body), every (body), payload (body), enabled (body)
`session-revoke` | cookie only |  
`sessions-list` | cookie only |  
`site-backup-apply` | manage_domains |  
`site-backup-create` | manage_domains | host (query_or_body), data_tables (body)
`site-backup-delete` | manage_domains | name (query_or_body)
`site-backup-download` | manage_domains | name (query_or_body)
`site-backup-inspect` | manage_domains | name (query), host (query)
`site-backup-list` | manage_domains |  
`site-backup-upload` | manage_domains |  
`site-export-primary` | manage_content | data_tables (body)
`spam-keywords-read` | manage_forms | form (query)
`spam-keywords-site-save` | manage_forms | words (body)
`start-page` | cookie only | username (query)
`start-page-set` | cookie only | username (body), value (body)
`theme-activate` | manage_themes | theme (query), host (query)
`theme-copy` | manage_themes | path (query), new_name (body), layout (body)
`theme-delete` | manage_themes | path (query)
`theme-list` | manage_themes / manage_layouts |  
`theme-upload` | cookie only | filename (query)
`themes-for-layout` | manage_themes / manage_layouts | layout (query)
`themes-list-all` | manage_themes / manage_layouts |  
`unlock` | cookie only | path (query)
`user-revoke` | cookie only |  
`users` | cookie only | limit (query), cursor (query)
`version` | cookie only |  
`whoami` | any authenticated | extensions (query)
---
```
