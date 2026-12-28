---
id: SM1672
title: "SM1672: the site's search lists a page behind a payment, with an excerpt of its text"
subtitle: "A scan leaves out a page that needs a sign-in, a group, an address, an access rule or is a draft; it has no rule for `payment: required`, so the search page shows a paid page's title and some of its text to a visitor who has not paid."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - seen on 28 December 2026 while building SM1662 step 3, read from the code and shown by running the engine's search for a visitor with no account. Long-standing behaviour of the scan. It needs the owner's ruling on what a search may show of a paid page."
raised: 2026-12-28
raised-by: "the lazysite dev agent, from the build and security read of SM1662 step 3"
area: serving
---

# What was seen

A page with `payment: required` answers `402` to a visitor who has not paid. The site's own search (`/search-results`) lists that page to the same visitor, with:

- its address, title, subtitle and date;
- an excerpt of about 200 characters of the page's body around the words searched for.

Since the excerpt follows the search words, repeated searches return different parts of the body.

`publictools_search` (SM1662) returns what the search page shows, so it lists the same. `publictools_read_page` answers a paid page as an absent one.

# What the code says

- `_scan_hidden` in `lazysite-processor/sources.pm` decides what a scan leaves out for the requesting visitor: a draft, a page with an address rule, a page the access store does not let the visitor read, and a page whose `auth` (or the site's `auth_default`) the visitor does not meet. It does not read `payment`.
- The excerpt is cut in `lazysite-processor/registries.pm` (lines 777 to 782 at the time of filing).
- This has been so since the scan's rules were written; nothing was changed by SM1662.

# What is not known

- Whether listing a paid page by title was meant, as a way for a visitor to find what can be bought.
- Whether any live site has a paid page with text that should not be shown.

# What is asked

A ruling on what a scan may show of a paid page to a visitor who has not paid. The choices seen:

1. Leave it out of every scan, as a page that needs a sign-in is.
2. List it by title, subtitle and date, with no excerpt of the body.
3. Leave it as it is and document it.

Whichever is ruled, the registries (`llms.txt`, the sitemap, the page lists) should be read for the same question, and SM1662's test (`t/unit/extensions/1677`) then holds the paid page to the ruled answer.

# Related

- SM1662: the public tool set; its step 3 section records this under "Seen and left".
- SM1139, SM181, SM993: the scan's other rules.
