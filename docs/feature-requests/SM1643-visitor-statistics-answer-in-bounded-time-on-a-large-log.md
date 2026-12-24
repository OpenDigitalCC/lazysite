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
status-note: "SHIPPED (next release) - the visitor sets and waiting trail visits leave the cache core; an idle call saves nothing; by_account decodes only account lines; the page reads to the end, paced. Review: a cache lock; a cache file that cannot be read is an error, never an empty set; the split core is v3 (a downgrade re-reads). 2M lines: idle scan 4 s, by_account 8 s. Not done: by_host (456 s)."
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

- **The cache is split.** A day's `ips` and `cls_ips` are one text file in `cache/stats-export-sets/` (`<day>.<time>.<pid>.<seq>.set`: a header line `lzsets<TAB>1`, then `i<TAB>token` and `c<class><TAB>token`, then `end<TAB>count`); the core `stats-export.json` names it in `setf`. A call loads the sets of the days it tallies into, or counts across (the window, a rollup), and writes a day's file, under a new name, only when it changed the day. The visits waiting for their trail file are written the same way (`trails-<day>...jsonl`, listed in `trailf`) and the flush reads them back as text, so nothing is decoded to be encoded again. A file the core names that cannot be read whole is an error and never an empty set (see the review below). Files the saved core does not name are removed under the lock once an hour old.
- **An old cache is read.** A cache a main release wrote (sets inline in the buckets) is adopted whole and the next save moves the sets out; no figure changes.
- **A call that changed nothing saves nothing.** Every place that changes the core sets a flag; `_finish_ingest` saves only if it is set, if lines were read, or if the cache is not on disk. An idle call does not rewrite the current month's rollup (its `generated` stays at the last call that changed something).
- **by_account decodes only the lines that carry an account** (`"u":` in the text), and takes a flat, ASCII line with no escape apart by member name in one pass; any other line (nested, escaped, non-ASCII, a member twice, a member of another type) is decoded as before.
- **The page reads to the end.** No round limit. Each step shows "X of Y (P%)" read (the answer carries `ingest.total_bytes`), an older extension without it shows lines read and bytes left. A step that reads no line stops the loop; so do five steps in a row that leave the bytes still to read no smaller. Two steps are at least 250 ms apart. If the loop stops, the page says how much was read and that the figures are not all of the log. The accounts request is made once, after the read is whole (it ran beside the refresh before, so two calls wrote the cache).
- New counters in `work`: `set_files_read`, `set_files_written`, `cache_saves`, `summary_lines_decoded`.

# Results on the VM

Same log, same VM, default budget (10 s). Main is `1d513962e`; this change is `592215d6d`. The figures were not measured again after the review's changes (the lock, the checks on every file the core names, the files read before anything is written); what they add to a call is one `flock`, one `open` and `close` of each file the core names (up to about 400 set files) and the same reads made earlier, so no timing above is expected to move, and none was re-measured.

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

# From the independent review

The split cache has no lock, and main had none either; but main's cache was one file, so last writer wins was consistent. With the sets and trails in their own files, two overlapping calls (a second tab, the daily `--no-budget` job beside a page call, an API `analyse_visitors` call) could produce wrong figures and write them to the durable day and month files. All in `extensions/stats.pl` unless said.

- **F1. A set file could vanish mid-call and read as an empty set.** A save removes the files its core no longer names; another call that loaded the old core read a day's file lazily and `_read_sets_file` answered an empty set on ENOENT, so the call answered with visitors too low, could write a set file of its own tokens only, and could write a day, month or closed day's final file from the emptied sets. Two parts.
  - (a) **The lock** (`_under_cache_lock`, `:1787`; `_lock_exclusive`, `:1740`): one exclusive `flock` on `cache/stats-export.lock`, made with the cache's mode (the umask's) and never removed, taken before the core is loaded and held until the answer is built (the save and the sweep included) by every call that loads the cache: the export (every selector), the page's scan, the repair. **The bound** (`_lock_bound`, `:1774`) is a quarter of `ingest_seconds` (10 by default), from 1 to 5 seconds: 2 seconds by default. The daily job and the repair, which have no budget, wait up to 60 seconds. **A call that cannot get it in time** ingests nothing and writes nothing (`$BUSY`: no ingest, no form fold, no persist, no save, no sweep) and answers from what is saved in the shape the page already repeats on: `partial: true`, `ingest.busy: true`, `remaining_bytes` from the sizes against the saved offsets, and a note saying another read is in progress. It first tries a non-blocking shared lock for its reads; a flock cannot be shared while another call holds it exclusively, so in the usual case (a writer holds it) the saved files are read with no lock, which (b) makes safe. The repair does nothing and says so when it cannot get the lock in a minute (not covered by a test: it would wait the minute). No call takes the lock shared for its whole run: even a window view with nothing to ingest may write today's day file, so every call that loads the cache takes the exclusive lock, and the shared lock is only the busy call's attempt above.
  - (b) **A file the core names that cannot be read whole is a failed load**, with or without the lock (`_load_export_cache`, `:1661`; `_adopt_sets`, `:1863`; `_read_sets_file`, `:1936`; `_read_trail_rows`, `:3223`). The load opens every file the core names (so one that is missing, or that mode 000 stops, fails the load at once); a set file is read whole, header, records and closing count, and a trail file row by row. A failure reloads the core once (`_load_export_cache` twice; `_under_cache_lock` the whole call twice) and then answers with an error saying what could not be read and that the logs rebuild the cache, writing nothing. A call also reads every set and trail file it will need **before it writes anything** (`_persist_durable`'s `@write_days` and `@write_mons`, `_preload_window_sets`, `_trails_preload`), so a failed read stops it with no day, month, trail, set or core file written.
- **F2. A stale core named files another call had removed, and the next load discarded the whole cache.** The load now never discards for a missing file (F1b: an error and the cache kept); only a core that cannot be parsed is discarded. The trail files a flush has consumed are removed only after the core that no longer names them is saved (`_unlink_trail_files`, `:3251`, queues them; `_save_export_cache`, `:2117`, removes them after the core write), as the replaced set files were. I do not keep a discard-and-rebuild for any other state: a core that is unparseable, or has a `v` that is neither 1, 2, 3 nor 4, is still discarded as main does.
- **F3. A downgrade met a split core as an empty cache.** The core is written as `v` 3 (first-party; 4 for the server-log shape) and read back as 2 (1) (`_split_version`, `:1654`; `_load_export_cache_once`, `:1677`). Main (`_known_cache_shape`) accepts 1 and 2 only, so on meeting 3 or 4 it finds no known shape, starts a fresh cache and reads the log again from the start, writes a core of its own, and gives its own figures (`1644` runs main's copy against a core this code wrote: step for step, then every request, it answers what it answers on a site it alone has read, and its first step reads a whole step from the start of the log). The cost of a downgrade is that full re-read, and two things the second review showed: the released code appends the re-read visits to a day trail file already written (13 visits became 26 in its probe), and it rebuilds the index from the retained logs only, so days older than the log retention leave the index and closed days lose their final mark. The counts for days still in the logs are right. The repair (`--recount --apply`) rewrites the trail files for the days it covers. The fixture's downgrade case hands over while the read is still partial, so it does not see the doubled trails. On the upgrade again this code adopts main's cache (`v` 1 or 2, sets inline) and removes the set and trail files left beside it (`$LEFTOVERS`, `_sweep_set_files`, `:2051`); the test checks the answers equal main's own and that every file left in the sets folder is named by the new core.
- **F4. The orphan sweep went by mtime against the clock.** It now runs only under the exclusive lock (`$LOCK{held}`), after the core is saved, and removes only files the saved core does not name; the age of an hour stays as a second guard for what a crashed call left (a file whose core never reached the disk). A named file is never removed, so a clock that steps forward cannot cost a set (tested: every named file two hours old stays; an old unnamed file goes; a fresh unnamed one stays; a call without the lock sweeps nothing).
- **F5. A set file now has a header and a count.** The first line is `lzsets<TAB>1` and the last `end<TAB>N` (N records). An unknown header, a line that is no record, a file that stops short of its count line or goes on after it, or one that cannot be opened is a failed load (F1b). Tested: an unknown version, no header, cut mid-line, cut at a line, a wrong count, a line that is no record, an empty file, mode 000 (as a user that is not root), a directory in the file's place; each is an error, nothing is written, and with the file back the figures are as they were.
- **F6. The page could ask without pause.** `starter/manager/stats.md`: two steps are at least 250 ms apart (`STATS_STEP_GAP`); five steps in a row that leave the bytes still to read no smaller stop the repeat and say so (`STATS_STALL_STEPS`); a `busy` answer is shown as "Another read of the visitor log is in progress", repeated every 3 seconds (`STATS_BUSY_GAP`) and stops after 40 in a row (`STATS_BUSY_STEPS`). Tested in the node harness with a fake clock (every wait is recorded and run at once).
- **F7. The by-name reader accepted two shapes the decoder refuses.** A number with a leading zero, and a CR or LF inside a line (a raw CR in a string). `_account_fast` (`:3847`) now takes neither and leaves them to the decoder. `1646` runs the reviewer's probe set and 600 seeded mutations of a valid line through the reader and the decoder and compares what the summary reads (t, ch, u, h, ua); `1644` has the two lines in its fixture.

The tests of the review: `1645-overlapping-calls-and-a-lost-file-cannot-lower-a-figure.t` (F1, F2, F4, F5, driving the interleavings with a test seam, `LAZYSITE_STATS_TEST_PAUSE`, read once by the extension: at a named point the call writes `<prefix>.reached` and waits for `<prefix>.go`; unset, nothing changes), `1646-the-by-account-fast-reader-agrees-with-the-decoder.t` (F7), and in `1644` the downgrade and upgrade (F3), the lost set file (an error and not a discard) and three more fixture days (a month boundary, each side of the window's edge, a day of 2,100 visitors against the cap of 2,000 trails). Not added to the fixture: a day boundary that falls on a step, the 400-day keep, a log rotated in mid-read, the server-log ingester.

# From the second review (of the fix round)

A second independent review read the fix round alone. It drove a busy call against a set file replaced under it and got the new consistent figure, never a lower one, and found no write reachable from a busy call. What it found, and what was done:

- The downgrade statement was wrong for the trails and the index; F3 above is corrected.
- A lock file this call could not open for writing (made by another unix user) meant the call ran with no lock and said nothing. The file is now also tried read-only, which a flock accepts; a lock that cannot be had at all is said once on STDERR and the call goes on without one, as every call did before the lock existed. An unreadable set file is still a failed load, so a figure cannot come out low.
- A `flock` failing for a reason other than "held by another" (a filesystem without it) read as busy for ever. Only contention waits now; anything else is the no-lock case above.
- The wait used whole seconds, so a bound of 1 s could end after 0.1 s. It uses the high-resolution clock.
- The daily job reported success when it had waited its minute and been busy. `stats_rollup` (`lib/Lazysite/Daemon/Jobs.pm`) now reports that nothing was rolled up.
- Left: the work counters double across the one retry (they are not figures); a core that names a vanished file stays an error until the operator removes the cache, which loses the buckets older than the log retention. A repair of the one day would be better and is not built.

Re-measured on the VM after the fix round (117ba5588, same log, 200 distinct accounts): the scan with nothing to read 4.35 s, the index 4.31 s, the 30-day window with by_account 6.75 s, window 30 4.58 s, window 7 2.40 s, by_host 458.66 s. The lock did not move the figures. The fixes of this section were made after that run and were not measured or reviewed again.

# Tests

- `t/unit/extensions/1644-the-split-cache-moves-no-figure.t`: main's `stats.pl` (a byte copy in `t/unit/extensions/1643-reference/`) and this one run side by side on the same fixtures; every partial step and every request the page sends (scan, index, windows, a domain, by_account, by_host, a day, a month, trails, the trails action) compared, through a whole read, an append, a repair, a migration from a main-written cache, a downgrade and an upgrade again, and a cache that lost a set file. The fixture has the account lines the by-name reader must refuse.
- `t/unit/extensions/1643-a-call-costs-what-it-read-not-what-came-before.t`: counts, not times. Each partial call of a 14-day read writes one set file and the core once, reads at most the two files its window needs, and leaves no visits in the core; an idle call writes nothing and the core is the same bytes; by_account decodes only the lines with an account.
- `t/unit/manager/1643-the-stats-page-reads-the-whole-log-in-one-open.t`: the page script under node. `1618-...` (the earlier page test) no longer pins the 30-round cap.
- `t/unit/extensions/1665-overlapping-calls-and-a-lost-file-cannot-lower-a-figure.t` (numbered 1645 until the robots extension's test took that number) and `1646-the-by-account-fast-reader-agrees-with-the-decoder.t`: the review's tests (above); `1618-...` and `08-...` now expect the split core's `v` 3.
- Each was made to fail once (a copy broken, seen red, restored, `cmp`): loading every day's sets; saving on every call; decoding every line; the by-name reader without its checks; a set file without one class; the trail rows cut; the round limit put back; the old cache not adopted. For the review: the lock not honoured (`1645` F1a and F4); a set file that cannot be opened read as an empty set (`1645` F1b); the trail files removed at the flush and not after the core (`1645` F2); the sweep ignoring what the core names (`1645` F4); the set header not checked (`1645` F5); a trail row cut not noticed (`1645` F2); the leading zero and the carriage return let through (`1646`, each); the page's pace and limits set to nothing (`1643` page test, F6); the core written as `v` 2 (`1644`, F3).
- `t/unit/extensions/17-...` asserted the trails writer was `_write_json_atomic`; it now asserts the checked file writer (the document is put together from the rows' own text).

# Not done

- **by_host** still decodes every line of the window, with no budget (456 s at 2M lines). The Visitor statistics page does not send it; the control API's `analyse_visitors` does when asked. It was out of the targets and was not changed; the coordinator files it separately.
- **The window view still grows with the days read** (0.14 s at 200k lines to 2.1 s at 2M): it loads and unions the sets of every day of the window. To remove it, a window's visitor count would have to be held as a mergeable sketch per day rather than a set, which changes the figure; it was not done.
- **The core still holds every kept day's bucket** (up to 400 days), about 23 KB a day on this log, and its JSON::PP decode (1.4 to 1.6 s) is in every call. A bucket per file would remove it.
- **The read loop's JSON::PP parse** (9 s of the 10) is unchanged: this log is read at 3,000 lines/s.
- **Journey figures depend on where partial steps end** (to be filed separately; the same on main). The closing of a visit is measured against the clock, so on a historical log every open visit is closed at the end of each step, and the journey figures (entry, exit, depth, the trails) depend on where the steps end. Main does this too. T4 on the VM was compared with the same line budget for both (`ingest_max_lines: 28000`); with the time budget the steps end at different lines in every run, and the journey figures of two runs of the same code differ.
- The current month's rollup keeps the `generated` of the last call that changed something.
- Needs no migration run: both formats are read.
