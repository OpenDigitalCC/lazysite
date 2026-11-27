---
id: SM1505
title: "SM1505: the local render is retired, or kept by decision"
subtitle: "After one release with the connector engine as the default, the fork, alarm, scratch directory and brand-folder code go, unless the release manager rules that sites without a network path keep it."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n882 review, filed by the release manager's ruling 293"
area: integrations
status-note: "CANDIDATE, filed 2026-11-27 (ruling 293). Nothing built."
---

# What is asked

Part of the PDF-through-a-connector filings, SM1500 to SM1505 (the n882 review; ruling 293). The
engine switch of SM1502 defaults to `local` until the API passes its P1. After that the default
becomes `connector` for one release. This filing then removes the local render, or documents it as
an option, as the release manager rules at that point.

# What is in core today

`extensions/pandoc.pl` holds the local path: `_converter_path` (line 174), the fork and list-form
`exec` of `md-to-pdf --no-viewer` (line 481), the scratch directory under `lazysite/cache`, the
`alarm` and `TERM` bound (lines 504-510, `$TIMEOUT_SECONDS` at 84), the pinned `MD_TO_PDF_BRANDS`
and the brand folder code (`_brands`, line 213; config key `brand_dir`).

# What changes

If the local render is retired: the fork, the alarm, the scratch directory, `MD_TO_PDF_BRANDS`, the
brand-folder code and its config key, the `bins` declaration and the date comparison for the cache
go, with their tests. A site on `engine: local` at upgrade is told by the quiet upgrade report that
the engine no longer exists and which connector to make (SM1478's pattern).

If kept by ruling: `local` stays as a documented option with its guards, and the filing closes with
the docs saying so.

# What stays

The control-API action, the access checks, the composition rules and the connector engine.

# Guard tests

If retired: the removed tests go with their code, `t/unit/extensions/40` is rewritten to the
remaining boundary, and a test shows a site configured `local` gets a named refusal, not a silent
switch. Lints 112 and 120 stay green.

# Size, order and dependencies

Size S. Order 6, last. Depends on SM1502 shipped and one release on `connector` as the default, and
on the release manager's ruling. The API's P1 is the external condition for flipping the default.

# ADR 0007

No trigger fires: code is removed and no new path opens.
