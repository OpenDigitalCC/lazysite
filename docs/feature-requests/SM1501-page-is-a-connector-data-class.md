---
id: SM1501
title: "SM1501: page is a connector data class"
subtitle: "A connector's data class can say that page content leaves the site, so the call record and the Connectors page name what is sent, including a gated or draft page."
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
data class of a connector gains a fourth kind, `page`, for a call that sends the content of a page.
A gated or draft page may go to the service under the same read authority `page-pdf` applies today
(ruling 293); the class makes that visible to the operator and in the record.

# What is in core today

- `lib/Lazysite/Manager/Connectors.pm:230`: `data_class` is `form`, `row` or `fixed`; any other value
  is saved as `form`. Page content is none of the three, so the call record (lines 873-884) names
  the wrong class for a page.
- `page-pdf` reads a gated or draft page through the private store by the `resolve` callback
  (`extensions/pandoc.pl:352`, SM738) and asks each part the same `read` question
  (`lib/Lazysite/Manager/PagePdf.pm:104-110`).

# What changes

- `data_class` accepts `page`. An unknown value is refused at save rather than turned into `form`.
- The call record carries `page`. The Connectors page and its card say, in plain words, that page
  content leaves the site, and the dialog asks for it when the connector is made for the PDF service.
- The docs say that the service is operated by the site's operator or a party they trust, and that a
  gated or draft page is sent to it when the caller may read it.

# What stays

The three existing classes, the modes, the `callers` groups and `manage_connectors`, the rate cap.
The class is a label for the operator and the record; the read authority stays with the caller of
the connector (SM1502).

# Guard tests

A connector saved with `data_class: page` keeps it and records it; an unknown class is refused. The
connector page tests `t/unit/manager/123`, `125` and `161` stay green with the new wording.

# Size, order and dependencies

Size S. Order 1, parallel to SM1500. No dependency. SM1502 follows it.

# ADR 0007

No trigger fires on its own: the label adds no interface and no processing. The processing it names
(page content, gated and draft pages, leaving the site) is assessed in SM1502's register entry.
