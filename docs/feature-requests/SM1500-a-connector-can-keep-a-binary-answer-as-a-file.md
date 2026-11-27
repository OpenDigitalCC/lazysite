---
id: SM1500
title: "SM1500: a connector can keep a binary answer as a file"
subtitle: "A connector setting streams the response body to a file in a directory the caller names, checked for type and size, so a download such as a PDF is an answer a connector can hold."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n882 review, filed by the release manager's ruling 293"
area: integrations
status-note: "CANDIDATE, filed 2026-11-27 (ruling 293). Nothing built."
---

# What is asked

Part of the PDF-through-a-connector filings, SM1500 to SM1505 (the n882 review; ruling 293). This is
the one generic change the framework needs: the PDF extension carries no HTTP client of its own, and
the connector type learns to keep a binary answer as a file. A connector setting `answer: file`, with
`answer_max_kb` and `answer_types` (for example `application/pdf`).

Any download uses it: a report, an image, a PDF.

# What is in core today

In `lib/Lazysite/Manager/Connectors.pm` (re-checked on main):

- `call()` (line 656) builds a `LWP::UserAgent` with `max_redirect => 0` and
  `max_size => $ANSWER_CAP` (lines 826-831); `$ANSWER_CAP` is 64 KB (line 77).
- `_answer_of` (line 968) reads `decoded_content` as text, cuts it to the cap (line 977) and decodes
  JSON when the type says so. A PDF is binary and usually over 64 KB. LWP's `max_size` truncates the
  body and still reports success (LWP's documented behaviour, not run here), so the call would record
  `answered` with a corrupt PDF as a string.
- The only place an answer goes is a row's `answer` column or the refreshed source table
  (`_keep_answer`, lines 1018-1034), or memory. No streaming of a body in either direction; the
  request body is built in memory (lines 834-838).
- A call is recorded in `calls.jsonl` with `http`, `ms` and the data class (lines 873-884), never
  payload or answer. A 3xx is a recorded failure (line 849).

# What changes

- A connector setting `answer: file` (default `text`, today's behaviour), `answer_max_kb` (a whole
  number, bounded) and `answer_types` (a list of media types).
- `call()` takes the directory from its caller. The body streams to a file there (LWP
  `:content_file`), never into memory or a table. A response over the cap is `failed` and the partial
  file is removed. A type outside the declared list is `failed` and the file is removed.
- `call()` returns `{file, bytes, type, sha256}`. The call record notes bytes and type, never the
  content.
- The connector's validation (lines 203-230) accepts the three keys and refuses a combination that
  names `answer_table` with `answer: file`.
- The Connectors page shows the setting; the user doc where connectors are described says that the
  file is the caller's to place and that the engine never serves it.

# What stays

The egress gate, the secret store, the rate cap, the 1 to 60 s timeout, no redirects, no retries and
the call record are untouched. A text connector behaves as before. The request side is unchanged: a
flat hash of text values and the one `files` list.

# Guard tests

Against a loopback fixture service on 127.0.0.1 (the API passes no test until its P1, ruling 293):
a small PDF is kept with the right bytes, type and sha256; a body over the cap fails and leaves no
file; a wrong type fails and leaves no file; a 3xx fails. Each fails against the old code, where the
PDF arrives as a truncated string. The existing connector tests stay green: `t/unit/manager/159`,
`163` and `164`, and lints 112 and 120 (a timeout declares what it bounds).

# Size, order and dependencies

Size M. Order 1. No dependency on another SM filing. Parallel to SM1501. SM1502 follows it.

# ADR 0007

Yes. A remote body is written to disk: the new-external-interface trigger fires. A `docs/SECURITY.md`
register entry is written at build time, with the marker "awaiting the release manager's
confirmation" in Assessment and verdict (lint 594), covering the directory the caller names, the type
and size checks and the removal of a partial file.
