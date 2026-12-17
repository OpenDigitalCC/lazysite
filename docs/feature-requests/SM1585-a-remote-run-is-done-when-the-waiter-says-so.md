---
id: SM1585
title: "SM1585: a remote run is done when the waiter says so, not when its output lacks a word"
subtitle: "The remote scripts decide that a run on the build machine has finished by looking for the words running, timed out or still anywhere in what the waiter returns. A finished run whose own output contains one of those words is taken as unfinished: the script waits out its limit, stops a request that had already ended, and reports the run as still going. The decision is made from the waiter's own status instead."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-17
raised-by: "the lazysite dev agent, from a test-remote run during the 0.17.14 gates (December 2026) that reported still running after its files had finished"
area: tooling
status-note: "SHIPPED (next release) - remote_wait reads ced wait's header and exit (0/1 COMPLETE ended, 2 PENDING again, anything else the waiter failing: return 2, WAIT_FAULT, no stop); the five remote scripts name a waiter fault. Tests: t/tools/954, 925."
---

# What happens

`remote_wait` (`tools/remote-build-lib.sh:80`) calls `dispatcher-wait ... wait REQ SECS` and treats the run as finished only when the output does not match `running|timed out|still`, case-insensitively, anywhere in it (`remote-build-lib.sh:86`). When the run has ended, that output carries the run's own result: test names, test output and summaries. Any of those can contain one of the three words, for example a test that reports a server "still running" or a "timed out" subtest that passed.

Then:

- each wait returns at once with the finished output, the match says unfinished, and the loop runs until its limit;
- after the limit it sends `dispatcher-wait ... stop REQ` to a request that has already ended (`remote-build-lib.sh:92`);
- the script reports the run as not finished, though its result was there all along.

Every remote script uses `remote_wait`: `gate-remote.sh`, `test-remote.sh`, `integration-suite-remote.sh`, `coverage-remote.sh` and `nightly-remote.sh`.

# What is asked

1. **`remote_wait` decides from the waiter's own status**, its exit status or its own status line, never from a word anywhere in the run's output. Which signal `dispatcher-wait` gives is read from it and its tests, not assumed.
2. **A finished run is never sent `stop`.**
3. **Tests**, with a stub `dispatcher-wait`:
   - a finished run whose output contains `running`, `still` and `timed out` is taken as finished on the first wait;
   - an unfinished run is waited on and, at the limit, stopped, as now;
   - a waiter that fails is reported as such.

Ruling 370 is not touched: test tooling only. Built after 0.17.14.
