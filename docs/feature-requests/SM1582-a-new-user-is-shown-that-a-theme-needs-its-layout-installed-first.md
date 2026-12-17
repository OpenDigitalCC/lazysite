---
id: SM1582
title: "SM1582: a new user is shown that a theme needs its layout installed first"
subtitle: "A site starts with no layout, and a theme is for a named layout. A new user learns this only when the upload is refused with 'Theme targets missing layout(s): default', which says what is missing but not what to do. The refusal names the remedy, the upload can install the layout too, and the Appearance page says first that a layout comes before a theme."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-15
raised-by: "the owner, 15 December 2026, after a site builder's local install refused a theme for a layout it did not have, and the builder took it for a fault in their setup (RI-003's follow-up)"
area: manager
status-note: "SHIPPED (next release) - refusal kind missing-layout with missing, offered (one 5 s manifest read), install_with, next; Appearance page: empty-state note, Upload off, offer then two calls. Docker guide lines go with SM1580. Tests: t/unit/processor/17, t/unit/mcp/61, t/unit/manager/06 and 1582."
---

# What happens

A new site has no layout. Layouts are installed from the layouts repository (`layouts_repo` in `lazysite.conf`, by default `OpenDigitalCC/lazysite-layouts`) on Setup > Appearance > layouts (`action_layouts_install`, `action_layout_install` in `lib/Lazysite/Manager/Layouts.pm`). A theme's `theme.json` names the layouts it is for, and the upload refuses a theme whose layout is not installed (`lib/Lazysite/Manager/Themes.pm:2305` onwards):

    Theme targets missing layout(s): default

The sentence names what is missing and nothing else: not that a layout is installed separately, not where, and not whether the repository has it. A site builder who met it on 15 December 2026 took it for a fault in how they had set up their copy, and asked the owner where a default layout should come from. Nothing earlier in the Appearance page says that a layout comes before a theme.

# What is asked

1. **The refusal says what to do.** It names each missing layout, says it is installed on Setup > Appearance > layouts, and says whether the configured repository offers it. It carries a kind of its own (for example `missing-layout`) and the missing names as a field, so the page and an agent can act on it (lint 115's rule: a refusal says what it refused and what to do).
2. **The upload can install the layout too.** When every missing layout is in the repository, the refusal on the page offers to install it and then the theme, in one step, for a caller who holds `manage_layouts` as well as `manage_themes`. A caller without `manage_layouts` is told who can install it. Over the API and MCP the same offer is a field of the refusal, not a silent install.
3. **The Appearance page shows the state first.** With no layout installed, it opens with that: install a layout, then add themes. The upload panel names the installed layouts a theme may target.
4. **The getting-started text says it in order:** SM1580's Docker quick start ends with installing a layout and then a theme.
5. **Tests:** the refusal's text, kind and field for a missing layout that the repository has and one it does not (a stand-in repository); the one-step install with both grants, and the refusal without `manage_layouts`; the empty-state message on a site with no layout.

Ruling 370 holds: manager code and pages only, no new hook. Built after 0.17.14, with SM1577, whose extraction fix the layout install also needs on a host whose temporary directory is behind a link.
