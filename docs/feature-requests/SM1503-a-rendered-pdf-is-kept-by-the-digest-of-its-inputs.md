---
id: SM1503
title: "SM1503: a rendered PDF is kept by the digest of its inputs"
subtitle: "For the connector engine the cached PDF is named by a digest of the composed request, so a restore that back-dates a source can no longer serve a stale file."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n882 review, filed by the release manager's ruling 293"
area: integrations
status-note: "CANDIDATE, filed 2026-11-27 (ruling 293). Nothing built."
---

# What is asked

Part of the PDF-through-a-connector filings, SM1500 to SM1505 (the n882 review; ruling 293). With
the connector engine, a rendered PDF is found by the sha256 of the composed request, not by file
dates.

# What is in core today

- `extensions/pandoc.pl:306-310`: the cache file is `lazysite/cache/pdf/<flattened path>.pdf`.
- Lines 431-435: the file is served when it is not older than the newest of the page, its parts and
  every file one or two levels below the brand folder (`_newest_mtime`, lines 273-296; SM706).
- SM706 recorded the one case a date gets wrong: a restore that back-dates a source. The honest
  answer there was a rebuild by hand, with the `clear` action (`extension_clear`, line 673).

# What changes

- The key is sha256 over the composed request: sources in order, brand name, template, metadata and
  each asset's name with its sha256. The file is stored as `<flat>.<digest16>.pdf` and the older file
  for that page is removed.
- For `engine: connector` only. The date comparison stays for `local`, where the brand folder is an
  input on disk.
- A change inside the service (a new wrapper, new brand files) is not in the key. The cached file is
  then older than the service until `clear` empties it. The wrapper version is shown on Status
  (SM1504). The API's single toolchain stamp, if it publishes one, is adopted later. No version check
  is made on every render (ruling 293).

# What stays

`clear`, which empties `cache/pdf`; the cache directory under the engine tree that nothing serves;
the stream through `Manager::Upload::stream_attachment`.

# Guard tests

A source change, a part change, a brand change and a changed image each give a new file and remove
the old; the same inputs with an older modification time still serve the cached file, and a back-dated
restore with different content does not (this fails against the date comparison); `clear` empties
both name forms. `t/unit/extensions/40` to `44` stay green.

# Size, order and dependencies

Size S. Order 4. Follows SM1502 and may be built inside it.

# ADR 0007

No trigger fires: the same file is kept in the same place for the same callers.
