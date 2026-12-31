---
id: SM1720
title: "SM1720: a site's own feed page is counted in the statistics"
subtitle: "A feed served from a site page receives thousands of requests a day and the statistics show none of them. The sites agent asks for a count per feed path with its status split, the subscriber figures aggregators send, and a line in the briefing."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - asked by the sites agent on 30 December 2026, at the owner's request that the site report carries feed figures. Planned before the 0.18.0 stable. Nothing is designed or built."
raised: 2026-12-30
raised-by: "the sites agent, from a live site running 0.17.23, at the owner's request, 30 December 2026"
area: stats
---

# What was seen

The sites agent's note, 30 December 2026, from a site running 0.17.23. The figures are the note's. I did not repeat them.

The site serves its feed from a site page (`api: true`, `content_type: application/rss+xml`), with aliases from the feed's older addresses. The host's access log shows 3,900 to 5,200 feed requests a day over three days. The statistics for one of those days hold none of them:

- `registry_by` holds only the engine's own files;
- `top_pages` has no feed path;
- the 1,636 requests that day to an old feed address that answered 404 are not in `not_found`.

So the only feed figures come from reading the access log on the host by hand.

# What was asked

1. **Count a feed page.** A page whose content type is a feed (RSS or Atom) is counted beside pageviews, as `registry_by` counts the engine's own feeds: per path, with the status split (200, 304, redirect, 404), including an alias that redirects to it.
2. **Keep the subscriber figures.** Aggregators put a subscriber count in their user agent. Keep it as a per-day maximum per service in the day rollup. These are counts, not people.
3. **Say it in the briefing.** `ai-briefing-stats` says where a feed request is counted, or that it is not.

# What I did not check

The filing is written from the note. I read no statistics code for it: how `registry_by` decides what it counts, why a page with `api: true` is left out of `top_pages`, and why the 404s were missing from `not_found` are all unread. Which content types count as a feed, and which aggregators' user-agent forms are recognised, are for the design.

# Points for the owner to rule

None are put here.
