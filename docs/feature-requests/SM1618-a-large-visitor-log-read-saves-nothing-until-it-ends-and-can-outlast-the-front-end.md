---
id: SM1618
title: "SM1618: a large visitor-log read saves its progress only at the end, so a read that outlasts the front end's timeout is lost"
subtitle: "On a multi-domain instance running 0.17.2, `analyse_visitors` answered 504 after 30.3 s, and the next call answered in full after 29.7 s. The ingest reads every new line in one pass and writes its byte offsets once, after the last file."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-20
raised-by: "the sites agent, sites.lazysite.io on 0.17.2, 20 December 2026"
area: performance
status-note: "SHIPPED (next release) - stats.pl reads the visitor log in bounded steps (ingest_seconds, default 10; ingest_max_lines): offsets and cache saved when the budget is spent, reply says partial with the bytes and files remaining, no day finalised mid-read. The Visitor statistics page repeats refresh while partial (up to 30 steps, with progress). Overlapping calls: last writer wins."
---

# What happens

Measured over the control API with a token on a multi-domain instance running 0.17.2, on 20 December:

- `analyse_visitors` with `window=24h` answered 504 Gateway Timeout, as an HTML page, after 30.3 s.
- The next call, `window=7d`, answered in full after 29.7 s (528 KB). A read straight after another was about as slow.
- A refused call (`index=1`) took 0.9 s.
- The Visitor statistics page runs the `refresh` extension action (`starter/manager/stats.md:81`-`:83`), which was not timed; the same timeout is the likely cause, since an HTML answer gives the parser message the page showed (SM1616).

Several domains share the instance, and about 9,000 WebDAV requests were made to it that day; whether they are what took the report past 30 s is not known. The change in `extensions/stats.pl` between 0.17.2 and 0.17.20 is one commit (2c7d0bfbf, about `--describe`), so the ingest is as it was.

The ingest on main (`extensions/stats.pl`): the `analyse_visitors` path loads the cache once (`:3240`), the first-party ingester `_export_ingest_first_party` (`:3349`) reads each day file from its saved byte offset to the end of the file (`:3366`-`:3377`; the offset moves only in `$cache->{files}{$base} = $pos` after a file is read, `:3444`), tallies the whole batch (`_tally_batch`, `:3446`), and `_save_export_cache($cache)` runs once, after every file (`:3556`). The page's `refresh` path (`scan_first_party`, `:1194`-`:1211`; `scan_stats`, `:1352`-`:1372`) has the same shape: one load, one ingest of everything new, one save. The server-log ingester does the same with a single offset (`:3305`-`:3340`). So a read cut off by the front end's limit, or killed with its request, saves nothing: the next call starts from the same offsets and meets the same work. Whether a run that is cut off keeps its progress is therefore known for this code: it does not. The refresh also rebuilds the day rollups and the report (`_persist_durable`, `_day_rollup`), which the timings above include.

# What is asked

1. The ingest works in bounded steps that save their progress: a time or line budget per call (for example 10 s, or a fixed number of lines), the cache and offsets written when the budget is spent, and the reply saying that the read is partial and how much remains, so a first or large read finishes over a few calls, each under the front end's limit. The page shows the partial state and asks again, or the extension runs the ingest as a background job and the page reads what it has.
2. A read that finds nothing new answers quickly and unchanged (the 0.9 s class), whatever the log's size.
3. Tests: a log larger than the budget is read over several calls, each call's offsets saved, the last answer equal to a single unbounded read; and a call stopped part way (the budget spent) leaves a cache the next call continues from.
4. What the page shows when the answer is not JSON is SM1616.

# Order

Medium. A site with a long unread log, or several domains on one instance, meets it on the first read after a gap.
