---
id: SM1667
title: "SM1667: an operator without the manager cannot put a layout change live"
subtitle: "The live layout is read-only, a partner token confined to one domain may not activate a layout, and no command-line tool activates one, so a one-line change to a page head could not reach a live site."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - reported by the lazysite sites agent on 24 December 2026 from a site on 0.17.20. Confirmed on main: layout-activate is an instance-wide action needing manage_layouts, and the only tool that calls the activation function is the site-create tool. The WebDAV refusal and the token refusal are as reported. Ruled 25 December: both ways."
raised: 2026-12-24
raised-by: "the lazysite sites agent, 24 December 2026"
area: manager
---

# What was reported

On a site where the manager was not usable for the owner at the time:

- WebDAV refuses a write to the active layout and says to edit an inactive layout and activate it.
- A partner token confined to a domain cannot activate: `layout-activate` is instance-wide, and with `host=` it is refused because the grant names no WebDAV scope.
- No command-line tool activates a layout. The users, domains and handlers tools and `lazysite-cli` cover other things.

The result: a changed layout sat in an inactive copy and could not be made live.

# What the code on main shows (0e78555d0)

- `layout-activate` needs `manage_layouts` and is declared `instance_wide` (`lib/Lazysite/ControlApi/Actions.pm:83`, `:804`). It takes `layout`, `theme` and, since SM976, `host` to bind the layout to one configured domain.
- Under `tools/`, only `lazysite-site-create.pl` calls `Lazysite::Manager::Themes::action_layout_activate` (line 306), when it makes a site.
- The two refusals were not reproduced for this filing.

# What is asked

One of these, or both:

1. A command an operator runs on the host: activate a named layout, with an optional theme and an optional domain, doing exactly what the manager's action does, including the copying of the layout's assets. It runs as the site's user, as the other site tools do.
2. A grant that lets a token confined to one domain activate a layout for that domain and no other.

# Point for the owner

Which of the two. The dev agent recommends the first now: it adds no new permission, and an operator with a shell on the host already holds more than the action gives. The second changes who may change a site's appearance and deserves its own assessment.

Ruled by the owner on 25 December 2026: both ("Both"). The host command is built first; the grant confined to one domain is a separate item with its own assessment.

# Not checked

- Why the manager was not usable on that site. If that is a product defect it needs its own report from the sites agent.
- Whether a read-only active layout is the wanted rule in every case; this filing does not ask to change it.

# Related

- SM976 (a layout bound to a domain), SM1665, SM1666.
