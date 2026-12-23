---
id: SM1633
title: "SM1633: a signed-in request decodes the group store once per identity of the file"
subtitle: "SM1622 held the store-fault gate's verdict, so an anonymous request no longer decodes groups-settings.json. A signed-in request still decoded the whole store 51 times and read auth/groups 18 times to render one page, because the manager capabilities are asked one by one."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - a signed-in request decoded the group store 51 times and read auth/groups 18 times; a pooled worker now holds both by the file's identity and hands each caller a copy. Probe, 50 requests: 0 decodes, 0 reads, render 158.7 to 17.6 ms. t/integration/1620."
raised: 2026-12-23
raised-by: "lazysite developer agent, the SM1622 follow-up"
area: performance
---

# What was measured

One pooled worker (one process, `handle_one_request()` as the accept loop runs it), a scratch site with `server_timing: on`, a group store of 22 groups and a groups file with one nesting. One signed-in request (a proxy identity in `site-admins`, which reaches `ch-ui` through the nesting) to a `nocache` page, so the page is rendered and the manager capabilities are asked (`_render_manager_facts`, `render.pm`, 14 capabilities in a loop). The probe counts calls of `JSON::PP::decode_json` on the store's text and opens of `auth/groups`, and reads the Server-Timing phases. It is kept in the builder's scratch directory, not committed. Same host, same store, before and after, the median of 50 requests:

| Per signed-in request | Before | After |
|---|---|---|
| JSON decodes of `groups-settings.json` | 51 | 0 (1 on the first request after the file changes) |
| reads of `auth/groups` | 18 | 0 (1 on the first request after the file changes) |
| Server-Timing `config` | 1.38 ms | 1.28 ms |
| Server-Timing `render` | 158.70 ms | 17.64 ms |
| wall time of the request | 161.41 ms | 20.07 ms |

# What it was

Each of these decoded `lazysite/auth/groups-settings.json` with the pure-Perl JSON::PP on every ask:

- `_groups_grant_cap` (`acl.pm`), once per capability, from `render.pm` (14 in a loop), `_is_manager` (`auth.pm`), `gates.pm` and `extensions.pm`; and inside it `_group_closure`, which called `_group_settings` and `_group_membership_map` again each time;
- `_group_settings` (`acl.pm`), also from `_cap_groups`;
- `_site_grants_manager` (`auth.pm`);
- `_group_membership_map` (`acl.pm`), which opened and parsed `lazysite/auth/groups` on every call.

# Known limits

- Each ask copies the whole store (three or four copies per capability ask). That is cheap beside a decode and not free for a store of thousands of groups; a reading path without the copy is a possible later step, not built.
- A worker holds each site's file text, decoded store and parsed groups map for its life.
- A stamp with no fraction is taken as a coarse filesystem, and its copy is re-read until the stamp is 2 s old (`_conf_racy`).
- The figures above are from one host and one store.

# What is asked

The same hold SM1622 gave the store-fault gate, for these readers: decode the store and parse the groups file once per identity of each file in a pooled worker, and hand every caller a new copy, never the held structure. Absent, unreadable, undecodable and non-object files answer exactly as before, including the WARN line `_site_grants_manager` logs on every request that asks.
