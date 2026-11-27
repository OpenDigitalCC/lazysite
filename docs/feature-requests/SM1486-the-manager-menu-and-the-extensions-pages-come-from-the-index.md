---
id: SM1486
title: "SM1486: the manager menu and the extensions' pages come from the index"
subtitle: "The manager menu reads one menu row per enabled extension from the extension index, and the data, statistics and submissions pages become pages in their extensions' payloads at /manager/<id>-<name>."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n875 survey, filed by the release manager's ruling 289"
area: manager
status-note: "CANDIDATE, filed 2026-11-27 (ruling 289). Nothing built."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (the n875 survey; ruling 289). This is
step 6. An extension declares a `menu` entry (label, URL, capability, order) and its pages; core
reads both from the index.

# What is in core today

- `starter/lazysite/manager/layout.tt` (819 lines): the menu at lines 245-261 and its locked-state
  variants at 783-802 hard-code every page and its capability. The only extension test is
  `enabled_extensions.data` (lines 252 and 791), with `enabled_extensions.stats` (248 and 786).
- `starter/manager/data.md` 1,609 lines, `stats.md` 753, `submissions.md` 429 and `submission.md` 82
  (511 together) are extension pages that ship in core.
- `hooks.panels` is live: a page in an extension's payload is served at `/manager/<id>-<name>` and
  linked from the extension-config card (`lazysite-processor/extensions.pm`). A menu row is the gap.

# What moves

- A `menu` row per extension, read from the index by `layout.tt`, including the locked variant.
- The data, statistics and submissions pages into the payloads of data, stats and form-handler, served
  as `/manager/<id>-<name>`.
- No old manager URL is kept: `/manager/data` and `/manager/stats` end where the pages move, by
  SM1142's rule of no old URL (ruling 289). The upgrade note says so.

# What core keeps

The menu for core's own pages, the layout, and the panel mechanism.

# Guard tests

`tools/manager-layout-check.js` and the manager layout tests; a test that a site with an extension
off shows no entry for it and one with it on shows it with the capability's locked variant.

# Size, order and dependencies

Size M. Independent of SM1483 to SM1485. SM1492 relies on the data page having moved here.

# ADR 0007

No trigger fires: the pages keep their capability gates.
