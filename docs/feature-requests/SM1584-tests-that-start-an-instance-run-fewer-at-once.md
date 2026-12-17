---
id: SM1584
title: "SM1584: the test files that start an instance run fewer at once, and the rest run at full width"
subtitle: "About 115 of the suite's 2,145 files start a server, a pool, Apache or nginx of their own, and their timing checks fail when many run beside each other. n1000 capped the whole gate at three files at once to hold them. This filing marks those files as one group, runs that group at most two at a time, and runs every other file at the machine's full width, so the gate gets its speed back and the timing checks hold."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-15
raised-by: "the owner, 15 December 2026, after three 0.17.14 gates in a row failed timing checks at six files at once on aidev-ctr-1"
area: tooling
---

# What happens

The build machine gives the gate one job per CPU (`LAZYSITE_SUITE_JOBS=6`). At six files at once, three 0.17.14 gates in a row failed different timing checks:

- a pool that took 6 s to stop against a 3 s bound (`t/integration/830`);
- a CGI's `cpu_ms` above its baseline (`t/tools/778`);
- a file killed at the 900 s per-file limit (`t/tools/873`).

Each passed alone on the same machine within 85 s (`test-files`, run 20261215T175309Z-a24a437d036e). The files that failed start servers or pools, and each of those starts child processes of its own, so six such files at once ask far more of the machine than six CPUs.

n1000 capped the whole gate at three files at once (`LAZYSITE_GATE_JOBS_MAX`). That holds the timing checks, but it slows the other ~2,000 files, which start nothing and would run safely at six.

A count by name (matching `lazysite-server.pl`, `lazysited`, the pool helpers, `apache2` and `nginx` in `t/`) finds about 115 such files. The count is a starting point, not the list.

# What is asked

1. **One list of the files that start an instance**, `t/tiers/instance.list`, in the form of `t/tiers/monthly.list`. A lint keeps it whole: a test file that starts a server, a pool, Apache or nginx and is not on the list fails the lint, naming the file and how it was recognised. The list is made from that rule, then checked by hand.
2. **The gate runs the two groups at different widths:**
   - every file not on the list at the full width (`LAZYSITE_SUITE_JOBS`);
   - the listed files at most `LAZYSITE_INSTANCE_JOBS` at once (default 2).

   Both groups run in the one gate and land in the one result, the test history and the suite-pass record as now. Whether this is two `prove` runs or one with prove's scheduling rules (`--rules`) is the build's choice, measured on the build machine. The summary line `release.sh` reads stays the same.
3. **n1000's cap then applies to the instance group only.** The rest of the gate is no longer held to three.
4. **`tools/suite.sh`, `tools/precheck.sh` and `test-files` take the same grouping**, so a run on ai-dev meets the same conditions as the gate.
5. **Proof:**
   - a stub `prove` shows each group run at its own width;
   - a file on the list and a file off it each land in the result;
   - the lint fails for an unlisted file that starts a server.

   Measure on aidev-ctr-1 before and after: the wall time of an edge gate, and the timing checks of 830, 778 and 873 in a nightly run (an edge gate no longer runs them; see below).

# With the soak and packaging tiers (n1004)

Since n1004 an edge or beta gate leaves `t/tiers/soak.list` and `t/tiers/packaging.list` to the nightly. The three files above are among them: 830 and 778 in soak, 873 in packaging. The 16 December 2026 edge gate, the first without them, ran in 1 h 43 min at three files at once.

- **`t/tiers/instance.list` is a width group, not a skip tier.** A file may be on it and on soak or packaging: the group says how many run at once wherever the file runs, and the tiers say where it runs. Lint 1004's one-list rule covers the skip tiers (soak, packaging, monthly) only, and the instance list stays outside it.
- **The grouping applies to every run**, the nightly included, which runs both tiers and the instance files on them. In an edge gate it covers the instance files the tiers leave in.
- **Whether n1000's cap of three is still needed on edge** is measured, not assumed: an edge gate with the cap and one at full width for the files off the list.

# Not asked

- **Sharing one instance between test files.** Each instance-starting file builds its own site (config, accounts, rules, extensions), and many change it as they run. On a shared instance one file's leftovers could break the next, and the failure would depend on the order the files ran in.
- **Changing the timing bounds of 830, 778 or 873.** They hold when the files run at a sane width; the width is the fault.

Ruling 370 is not touched: test tooling only. Built after 0.17.14.
