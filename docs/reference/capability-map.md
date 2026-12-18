---
title: "lazysite - capability map"
subtitle: "What a connected partner may do, and how"
brand: plain
standard-margins: true
---

**Generated file - do not edit by hand.** Produced by `tools/gen-capability-docs.pl` from `lib/Lazysite/Capabilities.pm`, the same builder behind the `describe_capabilities` endpoint. An agent with a session should call that endpoint (it also reports what THIS account holds); this doc is the static model for humans and un-authenticated readers.

## Channels

A capability is a channel (where you operate) crossed with an action (what you may do). All four channels are enforced.

ui
: Interactive manager UI over a browser cookie session.

webdav
: The /dav publishing endpoint (files, themes, layouts). Also gates the per-file ACL actions on the control API (acl-get / acl-set / acl-remove) - alongside manage_content since SM431, because a capability that lets you CREATE gated content must let you inspect and set the rule governing it, on the same surface.

api
: The token-authenticated control API (structured actions). Call `action=actions-list` for the actions THIS account may use, with the parameters each takes and where each is read from - the control API's equivalent of MCP's tools/list (SM350). This map says what you may do; that says what you may call.

mcp
: The MCP connector (Claude.ai / ChatGPT / Code tools).

## Capabilities

```datatable
columns: Capability | What it lets you do | Where
widths: 4.6cm | X | 5cm
bold: 1
tone: medium
text: 2
---
manage_content | Read and write site content (pages, assets). | webdav: write anywhere in the content namespace (within dav_scope); api: aliases-list, git-status, git-history, git-history-summary, git-show, git-restore, lang-status, site-export-primary, regenerate-registries, preview-public, acl-get, acl-set, acl-remove, data-table-acl-get, data-table-acl-set, data-table-acl-remove, brief-read, briefs-list, page-pdf, pages, page-copy, page-copy-discard, page-copies; mcp: list_files, read_file, write_file, upload_file, replace_text, copy_file, move_file, delete_file, create_page, delete_page, rename_page, list_pages, read_page, preview_page, page_status, search_files, validate_page, invalidate_cache, regenerate_registries, audit_site, create_form, get_permissions, set_permissions, remove_permissions, read_brief, list_briefs, list_versions, list_content_history, view_version, restore_version, preview_public_page, copy_page, discard_copy
write_content | Write content files where a file rule names you, over your own signed-in session. | ui: the manager API over a signed-in session, without the manager: read, list, save, mkdir, move and delete, where a file rule names you
manage_nav | Edit site navigation. | webdav: lazysite/nav.conf; api: nav-save, pages; mcp: set_nav
manage_forms | Wire forms to delivery handlers - which handlers a form calls - and configure the email and file handlers. This grant does NOT read submissions - SM652 narrowed `form-submissions` and `form-list` to `read_submissions` on every channel, so an agent that processes leads needs that capability and this one only changes how forms are wired. SM660: deleting or confirming a submission needs BOTH, because destroying what you may not read is not a coherent grant. A submitted form also raises an sysop notification of its own accord (the manager bell, plus chat where notify-xmpp is configured) naming the form and the time but never the content - so nothing needs to poll to learn that something arrived. See /docs/forms. | webdav: lazysite/forms/<name>.conf (its targets name existing handlers; not smtp.conf, handlers.conf or schedule.conf); api: form-delete, form-targets-read, form-targets-save, form-uploads-save, form-notify-save, spam-keywords-read, spam-keywords-site-save, form-spam-save, handler-list, handler-save, handler-delete, schedule-list, schedule-save, schedule-delete; mcp: bind_form, delete_form, set_form_uploads, set_form_notify, get_spam_keywords, set_site_spam_keywords, set_form_spam_keywords, list_handlers, save_handler, delete_handler, list_schedule, save_schedule, delete_schedule, read_file, write_file
manage_themes | Install and activate themes. | webdav: lazysite/layouts/<layout>/themes/<theme>/ (active theme read-only); api: theme-activate, theme-copy, theme-list, themes-for-layout, themes-list-all, artifact-manifest, artifact-validate, preview-grant, theme-delete, layouts-available, layouts-manifest; mcp: list_themes, theme_tokens, activate_theme, create_theme, copy_theme, delete_theme, install_theme
manage_layouts | Install, author and activate layouts. | webdav: lazysite/layouts/<layout>/ (active layout read-only); api: layout-activate, layout-install, layout-delete, layouts-available, layouts-manifest, artifact-manifest, artifact-validate, preview-grant, theme-list, themes-for-layout, themes-list-all; mcp: activate_layout, install_layout, delete_layout, list_layout_catalogue
manage_domains | Manage the domains this instance serves, and portable site packages. | api: domains-list, domain-add, domain-alias-add, domain-set, domain-remove, domain-preview, domain-check, remap-list, remap-save, site-backup-create, site-backup-download, site-backup-upload, site-backup-apply, site-backup-delete, site-backup-inspect, site-backup-list; mcp: list_domains, domain_set, preview_domain, site_backup, site_apply
manage_config | Read and set safe site configuration. | api: config-read, config-set, git-init, bad-url-blocks, bad-url-block, bad-url-unblock, bad-url-pattern-add, git-history-summary; mcp: list_bad_url_blocks, add_bad_url_pattern
manage_services | Switch the remote surfaces on and off (WebDAV, MCP, OAuth, the control API, the pairing-key exchange). | api: config-set
manage_users | Manage user accounts and group membership - and nothing else: not the operator (SM991). | ui: the manager Users and Groups pages, Approve (an account) on a submission whose form declares account_email; api: groups-list, group-set, group-delete, accounts-import-stage, accounts-import-remove, address-profiles; mcp: list_groups, set_group, delete_group, stage_accounts, list_address_profiles
analytics | Read sanitised, IP-anonymised visitor analytics, including which signed-in accounts visited. | api: analyse_visitors; mcp: analyse_visitors
audit | Read the append-only audit trail. SM618: THE TRAIL IS INSTANCE-WIDE and is NOT scoped by the grant that authorised the read - one instance serves many domains into one trail, so this reaches entries for OTHER sites, and every entry names the actor and carries a RAW source IP, the sysop's own manager, command-line and install sessions among them. Sanctioned instance-wide for the same reason as `purge`. Its sibling `analytics` is the sanitised, anonymised read; this one is neither, and the two sit together deliberately. | api: audit
notifications | See sysop notifications (the manager bell: new form submissions, requests awaiting a response). | ui: the notifications bell + unread badge in the manager header; api: notices; mcp: read_notices
feedback | Submit agent feedback over MCP. Off by default: the operator opts a group in so an agent may write to lazysite/feedback/ and notify the operator. | mcp: submit_feedback
read_submissions | Read form submissions over the API/MCP. A least-privilege, read-only grant for an agent that processes form leads - it does NOT include managing form configs (that is manage_forms). Off by default. | api: form-submissions, form-submission, form-list; mcp: read_form_submissions, read_form_submission, form_list
delete_submissions | Delete ANY form submission on this site, over the API/MCP. Not "delete your own" - a stored submission records no author, so this cannot be narrowed to the rows a caller created. Off by default. | api: form-submission-delete, form-submissions-delete-bulk; mcp: 
approve_accounts | Approve account requests: read the submissions of a form that declares account_email, and approve one into an account. | ui: Approve (an account) on a submission whose form declares account_email, the Submissions page, showing only the forms that declare account_email
create_sub_users | Create sub-accounts under your own account. | ui: sub-user creation
delegate_sub_user_creation | Grant sub-accounts the ability to create their own sub-users. | ui: onward delegation of sub-user creation
manage_data | Read and write the site's data tables. | api: handler-list, handler-save, handler-delete, form-targets-read, schedule-list, schedule-save, schedule-delete, data-tables, data-table, data-table-save, data-rows, data-migrate, data-rebuild, data-row-save, data-row-delete, data-export, data-import, data-table-source, data-migrate-plan, data-safety-exports, data-safety-export-read, data-safety-export-restore, data-row-switch, data-row-undo, data-row-changes, data-wizards, data-wizard, data-wizard-run, data-wizard-save, data-table-refresh; mcp: list_handlers, save_handler, delete_handler, list_schedule, save_schedule, delete_schedule, list_data_tables, describe_data_table, save_data_table, read_data_rows, migrate_data_table, rebuild_data_table, save_data_row, delete_data_row, list_data_safety_exports, read_data_safety_export, restore_data_safety_export, read_data_table_source, plan_data_migration, switch_row, undo_row_change, list_row_changes, list_wizards, run_wizard, save_wizard, refresh_data_table
write_data | Write rows in data tables that name your group, and nothing else. | api: data-row-save, data-row-delete, data-row-switch, data-row-undo, data-wizards, data-wizard, data-wizard-run
manage_briefs | Write authoring briefs - the "why" record kept beside a content file. Reading a brief is also admitted by manage_content; creating and appending to one needs this. DELETING a brief needs `purge`, not this capability, because no copy survives it. Declared by the briefs extension, so it is grantable only where that extension is installed. | api: brief-read, brief-append, briefs-migrate, briefs-list; mcp: read_brief, append_brief, list_briefs
run_jobs | Be the account the scheduler runs timed jobs as. This is not permission to DO anything in particular - a job's own action faces the ordinary capability gate unchanged, so an account holding only this can carry a job and still be refused the work. It is the separate question of whether an account may be used by the runtime at all, asked so that a job cannot be attached to an account nobody meant to carry one. A job never runs as `system`, because a timer that can call anything is a second write plane wearing a clock. Declared by the daemon extension, so it is grantable only where that extension is installed. | -
manage_connectors | Configure connectors: where site data may be sent, with what credential, by whom, how often. | api: connector-list, connector-save, connector-secret-set, connector-delete, connector-calls, handler-list, handler-save, handler-delete, form-targets-read, schedule-list, schedule-save, schedule-delete; mcp: list_handlers, save_handler, delete_handler, list_schedule, save_schedule, delete_schedule
manage_notifications | Write notification rules: notify handlers, which mail and bell people when something happens - a form is submitted, the schedule fires. Recipients may be accounts, the owners of matching rows, addresses held in a table, fixed addresses or the submitter; the engine guards technical safety (one address per recipient, queued and sent once, a per-recipient cap, an audit row each) and whether a recipient may be written to is the operator's responsibility. | api: handler-list, handler-save, handler-delete, notify-outbox-list, notify-outbox-retry; mcp: list_handlers, save_handler, delete_handler, read_notify_outbox, retry_notify_outbox
housekeeping | Destroy things the engine keeps a copy of. The RECOVERABLE tier of the housekeeping grant: a drop mints a safety export of every row before anything goes, so the object is gone and the data is not. Granting a module capability lets a partner USE that module; this is what lets them destroy inside it, which are two different decisions. | api: data-table-drop; mcp: drop_data_table
purge | Destroy things NO copy survives. The IRREVERSIBLE tier: deleting a safety export is what makes an earlier table drop permanent, and deleting a brief or a backup ends the only record there was. Held separately from `housekeeping` and not implied by it. SM577: A BACKUP STORE IS INSTANCE-WIDE - one instance serves many domains from one backups directory, so this reaches archives of OTHER sites on the same instance and a deletion is NOT scoped by the site whose grant authorised it. | ui: the manager Backups page: backup-delete (instance-wide store); api: brief-delete, data-safety-export-delete, artifact-backups-delete; mcp: delete_brief, delete_data_safety_export
audit_switch | Switch the audit trail off and on again. Always recorded: the switch-off is written to the trail, naming who, before it stops, and the switch-on as it resumes - so the gap has named edges. | api: audit-trail-set
maintenance_access | Use the site while it is in maintenance. Without this, a page request is sent to the maintenance page and the remote doors (MCP, control API, WebDAV) answer 503 until maintenance is switched off. | -
publish_copies | Publish a copy of a page over the page, over MCP or the control API. Taking, changing and discarding a copy needs manage_content; a person in the manager publishes with manage_content. Off by default. | api: page-copy-publish; mcp: publish_copy
aiforms_submit | Use the AI forms a group is offered: list them, fill one in, and read the replies on your own reports. | api: aiforms-list-forms, aiforms-get-form, aiforms-submit, aiforms-my-records, aiforms-read-record, aiforms-answer; mcp: aiforms_list_forms, aiforms_get_form, aiforms_submit, aiforms_my_records, aiforms_read_record, aiforms_answer
aiforms_manage | Define AI forms and answer them: edit the forms, read every record, reply and set the status. | ui: the AI forms page: forms, records and the reply box (/manager/aiforms-forms); api: aiforms-form-list, aiforms-list-records, aiforms-read-record-staff, aiforms-record-delete, aiforms-reply, aiforms-set-status, aiforms-agent-notes; mcp: aiforms_form_list, aiforms_list_records, aiforms_read_record_staff, aiforms_record_delete, aiforms_reply, aiforms_set_status, aiforms_agent_notes
manage_odoo | Configure the Odoo connection: the connection user's key, each grant's and scheduled binding's own Odoo account, the connection's state and the record of every call. | ui: the Odoo extension's settings and Status (Extensions); api: odoo-status, odoo-calls, odoo-secret-set, odoo-secret-clear, odoo-readcache-purge, odoo-readcache-stock-map, odoo-readcache-stock-map-set, handler-list, handler-save, handler-delete, schedule-list, schedule-save, schedule-delete; mcp: odoo_status, odoo_calls, odoo_secret_set, odoo_secret_clear, odoo_readcache_purge, odoo_readcache_stock_map, odoo_readcache_stock_map_set, list_handlers, save_handler, delete_handler, list_schedule, save_schedule, delete_schedule
settle_odoo_writes | Settle an Odoo write whose answer never came: say it was made or was not, on any run, and dismiss a run. The run's own maker may decide for their own run without this. Declared by the Odoo extension. | ui: the Unknown Odoo writes page of the Odoo extension (/manager/odoo-unknown-writes, linked from its card on Extensions - configure, /manager/extension-config); api: odoo-unknown-runs, odoo-dismiss; mcp: odoo_unknown_runs, odoo_dismiss
manage_payments | Configure payments: the mode, the provider's secrets and the payment settings of the payments extension. | ui: the payments extension's settings and Status (Extensions), the Payments page: attempts, hand-off failures, flags and the call record (/manager/payments-attempts); api: payments-status, payments-secret-set, payments-handoff-run, payments-list, payments-calls, payments-link, payments-pay-page-copy, payments-choices, payments-postings-set, payments-secret-clear; mcp: 
```

## Engine-owned paths (do not write)

These are protected - the WebDAV endpoint refuses them. Use the API or MCP tools rather than trying to edit the engine:

- lazysite/auth/**  (credentials, tokens, TOTP seeds, HMAC secret)
- lazysite/cache/** (generated HTML cache)
- lazysite/forms/smtp.conf, lazysite/forms/handlers.conf (delivery secrets)
- lazysite/manager/** (manager UI internals)
- cgi-bin/**, *.pl   (the engine scripts)

## Getting started

See [the quickstarts](quickstarts) for copy-pasteable recipes, or call the `describe_capabilities` MCP tool / `describe-capabilities` control-API action to get this map plus your own grant in one response.
