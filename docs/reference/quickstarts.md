---
title: "lazysite - agent quickstarts"
subtitle: "The sanctioned path for common jobs"
brand: plain
standard-margins: true
---

**Generated file - do not edit by hand.** Produced by `tools/gen-capability-docs.pl` from `lib/Lazysite/Capabilities.pm`, the same builder behind the `describe_capabilities` endpoint. An agent with a session should call that endpoint (it also reports what THIS account holds); this doc is the static model for humans and un-authenticated readers.

Each recipe uses the supported surfaces (WebDAV / control API / MCP) - never editing the engine directly. The capability each needs is listed; if a step is refused, call `describe_capabilities` to see what your account holds.

## Install and activate a theme

Requires: `manage_themes`

1. if no layout is installed (a theme is installed under the layouts its theme.json names, and each must be there first), call install_layout (MCP, needs manage_layouts) or POST action=layout-install (control API)
2. PUT the theme files under lazysite/layouts/<layout>/themes/<name>/ over WebDAV (or use the MCP write_file tool on those paths)
3. call activate_theme (MCP) or POST action=theme-activate (control API)

## Author and activate a layout

Requires: `manage_layouts`

1. PUT layout files (layout.tt, layout.json, components) under lazysite/layouts/<name>/ over WebDAV
2. call activate_layout (MCP) or POST action=layout-activate (control API)

## Switch the site to a different layout

Requires: `manage_layouts`

1. call list_layout_catalogue (MCP) or GET action=layouts-manifest (control API) to see what is available and installed
2. call install_layout (MCP) or POST action=layout-install (control API) - this places the layout on the site and changes NOTHING a visitor sees
3. call activate_layout (MCP) or POST action=layout-activate (control API) - this is the step that switches the live site. The response says whether the layout renders the site navigation and page body (SM337); a layout that renders no [% nav %] is activated anyway and warns, because a showcase layout is a legitimate choice
4. ONLY THEN, if the old layout is no longer wanted: delete_layout / layout-delete. Deleting the ACTIVE layout is always refused - install/activate the replacement first, never delete first

## Undo a content change (restore a recorded version)

Requires: `manage_content`

1. call list_versions (MCP) or GET action=git-history (control API) for the file - needs the site's Content history extension enabled
2. call view_version / git-show to confirm the version (content + diff against the current file)
3. call restore_version / git-restore - the historic content is saved back through the normal save path and the restore itself becomes the newest version, so nothing is lost

## Publish a page

Requires: `manage_content`

1. create the page with the MCP create_page tool, or PUT the .md over WebDAV in the content namespace
2. optionally preview_page (MCP) to confirm the render before it goes live

## Build or restyle a site from a Figma design

Requires: `manage_themes`, `manage_layouts`, `manage_content`

1. Read /docs/integrations/figma for the extraction + translation sequence
2. Connect the Figma MCP server alongside the lazysite connection; run whoami on both
3. Extract tokens/structure/screenshots via the Figma MCP (get_metadata, get_variable_defs, get_screenshot)
4. Map design tokens onto the layout vocabulary (theme_tokens) and rebuild rhythm/scale in CSS
5. Adapt the nearest layout (copy-and-stage) or scaffold a theme (create_theme)
6. Verify with preview_page before activating

## Wire a form to a handler

Requires: `manage_forms`

1. call list_handlers (MCP) or handler-list (control API) to see the handlers
2. call bind_form (MCP) or form-targets-save (control API), or PUT lazysite/forms/<name>.conf over WebDAV, naming existing handlers - never a destination
3. a handler that does not exist yet is made with save_handler / handler-save, and the destination decides the capability: manage_forms for email or file, manage_data for a table, manage_connectors for a connector

## Migrate a site (package one domain and apply it elsewhere)

Requires: `manage_domains`

1. ON THE SOURCE: call site_backup (MCP) or POST action=site-backup-create (control API) with the domain host - this writes a portable package (lazysite-site-<host>-<stamp>.tar.gz) holding that domain's content + nav + its theme/layout + a manifest. It excludes extensions, instance settings and secrets, so it is safe to hand over
2. MOVE THE PACKAGE to the target instance if different: GET action=backup-download to fetch it, then POST action=site-backup-upload (multipart) on the target to import it into that instance's backups area. Same-instance moves skip this - the package is already there
3. BEFORE APPLYING, make sure the target domain exists (register it with domain-add if needed) and, if you want a rollback point, take a backup - apply overwrites the target content root
4. ON THE TARGET: call site_apply (MCP) or POST action=site-backup-apply (control API) with the package name and the target host (omit host to apply to the default site; pass clean:true to clear the target content first). This copies the content in, installs the bundled theme/layout if the target lacks it, places the nav, and sets the target domain's presentation. The control-API action also takes a safety snapshot automatically
5. verify with a domain preview (domain-preview) or by loading the target host

