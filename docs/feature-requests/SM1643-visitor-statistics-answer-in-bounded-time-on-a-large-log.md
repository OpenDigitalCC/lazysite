---
id: SM1643
title: "SM1643: the visitor statistics take longer with every line of the log already read, so a log of two million lines is read in 74 requests and its by_account window answers 504"
subtitle: "On a 2,000,000-line log, each step of the read took 13.3 s at first and 43.4 s at most, the scan and the index took 30 s with nothing left to read, and the 30-day window with by_account=1 answered 504 after 120 s. The cache, decoded and written whole by every call, was 18.3 MB."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-23
raised-by: "the lazysite testing agent, edge test of 0.17.21, 23 December 2026"
area: performance
status-note: "SHIPPED (next release) - the visitor sets and the visits waiting for their trail file leave the cache's core; a call that changed nothing saves nothing; by_account decodes only the account lines; the page reads to the end with no round limit. 2M lines: idle scan and index 4 s, by_account 8 s, a step 15 s. Not done: by_host (456 s)."
---

# What happens

The report (edge test of 0.17.21, default budget 10 s): 2,000,000 lines in 455 MB, 20 daily files of 100,000 lines, 20,000 visitor tokens a day, 500 paths.

- The scan took 74 requests of 24,000 to 30,000 lines. They took 13.3 s at first and 43.4 s at most.
- With nothing left to read, the scan and the index request took 30 to 31 s each.
- `analyse_visitors&window=30&by_account=1` answered 504 after 120 s.
- `cache/stats-export.json` was 18.3 MB.
- The page repeats the refresh at most 30 rounds, so it stopped at 30 of the 74.

# Phase A: the measurement

The generator, probe and bench are in `tools/spike/sm1643/` (`genlog.pl`, `probe.pl`, `bench.pl`, `phase-table.pl`, `compare-answers.pl`). Run on the lab VM with the log written to match the report (2,000,000 lines, 20 days, 20,000 tokens, 500 paths; 1 line in 40 carries an account, so that by_account has something to count), with main's `stats.pl` (1d513962e) at the default budget. The three figures reproduce:

| Figure | Report | Reproduced on main |
|---|---|---|
| steps to read the log | 74, each 24-30k lines | 71, each 26-31k lines |
| a step | 13.3 s first, 43.4 s at most | 11.5 s first, 36.6 s at most |
| the scan, nothing left | 30-31 s | 23.5 s (25.3 s the second time) |
| the index, nothing left | 30-31 s | 22.8 s |
| 30-day window, by_account=1 | 504 after 120 s | 474 s |
| cache file | 18.3 MB | 18.5 MB |

What a step spends, by phase, in seconds, at the step that had read 200,000, 1,000,000 and 1,950,000 lines in all (main, `1d513962e`; the read itself is bounded at 10 s of the call and is the same each time):

| Phase | 200k | 1M | 2M |
|---|---|---|---|
| load the cache (`_load_export_cache`, `stats.pl:1576`: JSON::PP decode of the whole file) | 2.74 | 12.89 | 21.28 |
| read and parse the new lines | 9.60 | 9.16 | 9.16 |
| tally (`_tally_batch`, `:2708`) | 1.04 | 0.96 | 1.15 |
| save the cache (`_save_export_cache`, `:1638`: encode of the whole) | 0.60 | 2.25 | 4.05 |
| window view (`_page_view_from_buckets`, `:1239`) | 0.05 | 0.38 | 0.62 |
| whole call | 14.15 | 25.96 | 36.57 |
| outside the read | 4.55 | 16.80 | 27.41 |
| cache bytes on disk | 3.6 M | 12.7 M | 22.2 M |

The read budget (`_ingest_budget`, `:3497`; `_budget_spent`, `:3510`) covers only the read loop. Everything that grows is outside it.

# The cause

1. **The whole cache is decoded and encoded by every call.** The file is mostly the per-day visitor sets (`ips`, and `cls_ips` per class: one hash key per visitor per day) and, while the read is partial, the visits waiting for their trail file (`$cache->{trails}`, `:2532`, flushed only when the read is whole, `:3537`). JSON::PP does about 1 MB/s here, so the load took 21 s and the save 4 s at 2M lines, and the call that read ten seconds of log spent 27 more on what earlier calls had read.
2. **A call that changed nothing writes the cache again** (`_finish_ingest`, `:3537`), and every call that is not partial rewrites the current month's rollup (`_persist_durable`, `:1922`; `_month_rollup`, `:1865`, unions every day's visitor set of the month). That is the 22-30 s of an idle scan or index.
3. **`_by_account_summary` (`:3204`) and `_by_host_summary` (`:3156`) decode every line of the window's raw logs** with JSON::PP: 2,000,000 decodes in 459 s of the 474 s.
4. **The page stops at 30 rounds** (`STATS_MAX_ROUNDS`).

# What changed

`extensions/stats.pl` and `starter/manager/stats.md`. Nothing in core. One extension, no new dependency.

- **The cache is split.** A day's `ips` and `cls_ips` are one text file in `cache/stats-export-sets/` (`<day>.<time>.<pid>.<seq>.set`; `i<TAB>token`, `c<class><TAB>token`); the core `stats-export.json` names it in `setf`. A call loads the sets of the days it tallies into, or counts across (the window, a rollup), and writes a day's file, under a new name, only when it changed the day. The visits waiting for their trail file are written the same way (`trails-<day>...jsonl`, listed in `trailf`) and the flush reads them back as text, so nothing is decoded to be encoded again. A core that names a missing file is discarded and rebuilt from the logs, like any unreadable cache. Files nothing names are removed after an hour.
- **An old cache is read.** A cache a main release wrote (sets inline in the buckets) is adopted whole and the next save moves the sets out; no figure changes.
- **A call that changed nothing saves nothing.** Every place that changes the core sets a flag; `_finish_ingest` saves only if it is set, if lines were read, or if the cache is not on disk. An idle call does not rewrite the current month's rollup (its `generated` stays at the last call that changed something).
- **by_account decodes only the lines that carry an account** (`"u":` in the text), and takes a flat, ASCII line with no escape apart by member name in one pass; any other line (nested, escaped, non-ASCII, a member twice, a member of another type) is decoded as before.
- **The page reads to the end.** No round limit. Each step shows "X of Y (P%)" read (the answer carries `ingest.total_bytes`), an older extension without it shows lines read and bytes left. A step that reads no line stops the loop. If the loop stops, the page says how much was read and that the figures are not all of the log. The accounts request is made once, after the read is whole (it ran beside the refresh before, so two calls wrote the cache).
- New counters in `work`: `set_files_read`, `set_files_written`, `cache_saves`, `summary_lines_decoded`.

# Results on the VM

Same log, same VM, default budget (10 s). Main is `1d513962e`; this change is `592215d6d`.

| | main | this change |
|---|---|---|
| a step, outside the read, 200k lines read | 4.55 s | 2.53 s |
| a step, outside the read, 1M | 16.80 s | 3.91 s |
| a step, outside the read, 2M | 27.41 s | 5.65 s |
| a step, whole call, at 2M | 36.57 s | 14.93 s |
| the slowest step | 36.6 s | 15.1 s |
| the scan, nothing left | 23.5 s | 4.2 s |
| the index request, nothing left | 22.8 s | 4.2 s |
| 30-day window, by_account=1 | 474 s | 8.0 s |
| 30-day window | 22.6 s | 4.6 s |
| 7-day window | 22.4 s | 2.9 s |
| a day, a month, one day's trails | 29-32 s | 4.1-4.8 s |
| by_host=1 | 563 s | 456 s |
| the round-limit | 30 | none |

Targets:

- **T1.** Time outside the read at 2M against 200k: +3.1 s (2.53 s to 5.65 s; 2.7 s in an earlier run of the same code). A little over the 3 s asked in one of the two runs; the growth left is the window view, which loads and unions the sets of every day of a 30-day window and so grows with the days read. A default-budget call answers in under 20 s (15 s at the most).
- **T2.** Met: the scan 4.2 s, the index 4.2 s, the 30-day window with by_account 8.0 s.
- **T3.** Met, and tested with the page's own script (`t/unit/manager/1643-...`): 74 partial answers then a whole one are 75 requests, each shows a percentage, the last clears it; an error or a stalled read says how much was read and that it is not all.
- **T4.** Met, with one thing that cannot be compared. On the fixture (`1644`): every partial step and every request the page sends is the same as main's (more than 70 compared), with the trail order ignored. On the VM, main (`1d513962e`) and this change read the same 2,000,000-line log with the same line budget (`ingest_max_lines: 28000`, no time limit), and 10 of the 12 answers are the same, value for value: the scan (twice), the index, the 30-day window, the 7-day window, the window with by_account, by_host, a day (two), a month. The other two are the trails of a day and the trails action: a day keeps its first 2,000 visitors in the order their visits close, and the closing sweep walks a hash (`_close_stale_sessions`), so which 2,000 are kept depends on Perl's per-process hash order, in main as in this change (read from the code; main was run once on the VM with this budget); they cannot be compared on a log with more visitors a day than that.

# Tests

- `t/unit/extensions/1644-the-split-cache-moves-no-figure.t`: main's `stats.pl` (a byte copy in `t/unit/extensions/1643-reference/`) and this one run side by side on the same fixtures; every partial step and every request the page sends (scan, index, windows, a domain, by_account, by_host, a day, a month, trails, the trails action) compared, through a whole read, an append, a repair, a migration from a main-written cache and a cache that lost a set file. The fixture has the account lines the by-name reader must refuse.
- `t/unit/extensions/1643-a-call-costs-what-it-read-not-what-came-before.t`: counts, not times. Each partial call of a 14-day read writes one set file and the core once, reads at most the two files its window needs, and leaves no visits in the core; an idle call writes nothing and the core is the same bytes; by_account decodes only the lines with an account.
- `t/unit/manager/1643-the-stats-page-reads-the-whole-log-in-one-open.t`: the page script under node. `1618-...` (the earlier page test) no longer pins the 30-round cap.
- Each was made to fail once (a copy broken, seen red, restored, `cmp`): loading every day's sets; saving on every call; decoding every line; the by-name reader without its checks; a set file without one class; the trail rows cut; the round limit put back; the old cache not adopted.
- `t/unit/extensions/17-...` asserted the trails writer was `_write_json_atomic`; it now asserts the checked file writer (the document is put together from the rows' own text).

# Not done

- **by_host** still decodes every line (456 s at 2M lines). The Visitor statistics page does not send it; the control API's `analyse_visitors` does when asked. It was out of the targets and was not changed.
- **The window view still grows with the days read** (0.14 s at 200k lines to 2.1 s at 2M): it loads and unions the sets of every day of the window. To remove it, a window's visitor count would have to be held as a mergeable sketch per day rather than a set, which changes the figure; it was not done.
- **The core still holds every kept day's bucket** (up to 400 days), about 23 KB a day on this log, and its JSON::PP decode (1.4 to 1.6 s) is in every call. A bucket per file would remove it.
- **The read loop's JSON::PP parse** (9 s of the 10) is unchanged: this log is read at 3,000 lines/s.
- **A figure that depends on the steps.** The closing of a visit is measured against the clock, so on a historical log every open visit is closed at the end of each step, and the journey figures (entry, exit, depth, the trails) depend on where the steps end. Main does this too. T4 on the VM was compared with the same line budget for both (`ingest_max_lines: 28000`); with the time budget the steps end at different lines in every run, and the journey figures of two runs of the same code differ.
- The current month's rollup keeps the `generated` of the last call that changed something.
- Needs no migration run: both formats are read.
