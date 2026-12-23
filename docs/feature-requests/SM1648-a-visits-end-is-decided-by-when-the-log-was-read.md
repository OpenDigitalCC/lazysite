---
id: SM1648
title: "SM1648: a visit's end is decided by when the log was read, so the journey figures of a backlog depend on where each step stopped"
subtitle: "Visits left open at the end of a read are closed against the wall clock. A visit of an earlier day that a line budget cuts in two is counted as two visits."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - found during SM1643. The sweep that ends quiet visits compares a visit's last line with the present time, at the end of every read. Reading an old log in steps splits a visit that crosses a step; two reads a second apart can differ by one visit. Old and new code behave alike. Not specified or built."
raised: 2026-12-23
raised-by: "the lazysite dev agent, from the SM1643 build and its tests, 23 December 2026"
area: extensions
---

# What happens

A visit ends after thirty minutes of silence. `_sessionise` applies that to the log's own times: a line more than thirty minutes after the visitor's last starts a new visit. `_close_stale_sessions` (`extensions/stats.pl:2393`) applies it to the clock: at the start and the end of every read (`_tally_batch`, `extensions/stats.pl:2716` and `:2961`) it closes each open visit whose last line is more than thirty minutes before now.

That is right for a live site read every few minutes. For a backlog it is not:

- A log is read in steps (a line or time budget, SM1618). When a step ends, every visit still open belongs to a day long past, so the sweep closes all of them. A visitor whose next page is the first line of the next step starts a new visit there. One visit is counted as two: two entries, two exits, a depth of 1 and 1 where it was 2.
- The figures of the same log therefore depend on the budget and on where each step happened to stop. A recount (`--recount --apply`) with a different budget gives different journey figures.
- Two reads of the same lines a moment apart can differ by one visit, when a visit's thirty minutes run out between them.

Page views, visitors, classes and bytes are not affected: only what is derived from visits (entry, exit, depth, the paths between pages, and the trails).

# How it was seen

- By reading the sweep, during the SM1643 build. The SM1643 comparison test (`t/unit/extensions/1644-the-split-cache-moves-no-figure.t`) runs the old and the new code with the same budget, so both split the same visits and agree; it does not show the split.
- The same test failed once on the build machine in one comparison of its run: the reference code was asked first and the new code just after, and the second answer had one more closed visit (`journeys.depth.1` 2545 against 2546). The next comparison agreed. That is what a visit running out of its thirty minutes between the two calls gives; the cause was not proved another way.

The code before SM1643 and after it behave the same here.

# What is asked

1. A visit of a day already past ends by the log's own times only. The clock sweep applies to the present day's visits, which is the case it was written for (SM336).
2. A visit open at the end of a step is carried to the next step, as today's are, and closed when the read passes thirty minutes of log time after it or reaches the end of that visitor's day.
3. A test that reads one log whole and in steps of several sizes and gets the same journey figures and trails.

# Open points

- Whether the durable day files already written from stepped reads are recounted on upgrade, or left and corrected by the operator's recount.
- The size of the open-visit state carried between steps on a large day (it is bounded today by the sweep).

# Not checked

- How large the effect is on a real site. It is at most the visits open at the end of each step of a backlog read.
- No test here reads one log whole and in steps and compares the journey figures; the split is read from the code.
