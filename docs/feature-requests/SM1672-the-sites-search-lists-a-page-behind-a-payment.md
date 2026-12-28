---
id: SM1672
title: "SM1672: the site's search lists a page behind a payment, with an excerpt of its text"
subtitle: "A scan leaves out a page that needs a sign-in, a group, an address, an access rule or is a draft; it has no rule for `payment: required`, so the search page shows a paid page's title and some of its text to a visitor who has not paid."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - ruled list, no excerpt: a paid page is still listed by search, /search-index and scan: lists with title, subtitle and date; no excerpt is cut and its body is not matched (title, subtitle, tags only), for every visitor, one who has paid included. Test: processor/1679."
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

# Ruled

The owner ruled on 28 December 2026: "List, no excerpt". A page marked `payment: required` still appears in the site's search results with its title, subtitle and date, so it can be found and bought. No text of its body is shown to a caller who has not paid.

# Built

Built on the branch `claude/sm1672-search-lists-a-paid-page-without-its-text`. The change is in one place, `resolve_scan` (`lazysite-processor/registries.pm`), the one function that cuts a body excerpt and scores a page for a search.

- A page whose front matter says `payment: required` is given an empty `excerpt` and an empty `snippet`. The page object keeps its `title`, `subtitle`, `date`, `tags` and its own front-matter keys.
- What a paid page is matched on is therefore its title, its subtitle and its tags. Its body, and the headings in it, are not matched: a match only the body gives would show that the body holds the words. A word held only by the body finds nothing.
- The same function builds the `/search-index` JSON (a scan of every searchable page) and every `scan:` list, so a template's `p.excerpt` of a paid page is empty there too, and the starter's browser search (`website/search.md`, which filters the index on its fields) matches a paid page on title, subtitle, tags and address only.
- A caller who HAS paid is shown no excerpt either. The payment check (`check_payment` in `gates.pm`) needs the request's identity, the site's payment header names and the front matter's bypass groups, and the scan holds none of them; no payment check was built for the scan. A scan can also be written to a cached page, which would then carry one reader's paid text to the next.
- `extensions/publictools.pl`: the extension's description and the search tool's description now say a page behind a payment is listed by its title only and cannot be read.
- Documents: `CHANGELOG.md`, `docs/SECURITY.md` (the public tools entry), `docs/FEATURES.md`, and the payment manual page (`starter/lazysite/templates/docs/payment.md`).
- Tests: `t/unit/processor/1679-search-lists-a-paid-page-by-its-title-and-shows-none-of-its-text.t` (a body-only word finds the ordinary page and not the paid one; title, subtitle and tag words find the paid page with its title, subtitle and date and none of its body anywhere in the answer; `/search-index` holds none of its body; a caller sending the payment proof gets no excerpt) and `t/unit/extensions/1677-...` (the tool's answer for the paid page).

Seen and left:

- The registries (`scan_pages`: `sitemap.xml`, `llms.txt`, the feeds, the page lists) carry no body text of any page, only front-matter fields (title, subtitle, `meta_desc`, date, tags, author, custom keys the author wrote), so a paid page appears in them with what its author wrote for display. `payment` and the other engine-private keys are not published. Left as it is.
- The source alternate (`/page.md`, and the `src_link` in `llms.txt`) is answered after the payment check, so a visitor who has not paid gets the `402`, not the text. Not changed.
- `publictools_read_page` asks for the page's `.md` and gets the `402`, so it is answered as an absent page. Not changed.
- The manager's `preview_public` MCP tool renders a page as an anonymous visitor and returns an excerpt of the answer; it needs a manager's capability and shows the `402` page for a paid one. Not changed.
- A paid page's address is listed (it has to be, to be bought).
- A paid page whose author put sensitive words in its subtitle or a custom key has published them; the rule leaves the author's display fields alone, as ruled.
- Not checked: a site whose own templates print `p.excerpt` of a scan by another route (the field is now empty for a paid page there too), and the `lazysite-sites` multi-domain scan roots beyond the one the test uses.

# Related

- SM1662: the public tool set; its step 3 section records this under "Seen and left".
- SM1139, SM181, SM993: the scan's other rules.

# Verified from the code alone (28 December 2026)

A separate verifier read the change and ran the engine on a scratch site, without reading this filing.

- Fifteen spellings of a paid page were tried against the 402 gate. Wherever the gate charges, the listing shows the title only or leaves the page out; a body word finds none of them. An indented `payment:` line is no payment key to the gate either, so that page is ordinary to both.
- With the guard removed in a scratch copy, test 1679 failed all four subtests and test 1677 three of eighteen.
- **A page rendered before the upgrade.** The search index and results are cached renders. An upgrade through the installer marks them stale, and the verifier saw the body text gone after it. On a site with no `.install-state.json` (a development checkout) the old render, with the body text, is served until its source or configuration changes or its 3600 seconds run out. A persistent worker keeps the old engine until it is restarted. Left as it is.
- Not checked: a private-twin store page, and an extension that builds its own list from the scan.
