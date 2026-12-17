---
id: SM1586
title: "SM1586: a gate after a test-only change runs the tests that changed, and takes the rest from the last pass"
subtitle: "A change that touches only test files cannot change how the code behaves, yet the gate runs the whole suite again for it. When the gated commit differs from a commit whose suite passed, for the same version and channel, only in test files, the gate runs those files and every lint, and takes the rest of the suite's result from that pass, naming it."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-17
raised-by: "the lazysite dev agent, from the 0.17.14 gates of 16 December 2026, where n1003, a change to three test files, waited for a whole-suite gate"
area: tooling
---

# What happens

The gate stores a suite pass keyed by tree, version and channel, and reuses it only for the same tree. A commit that changes nothing but test files has a new tree, so the gate runs the whole suite again: on 16 December 2026, n1003 changed three test files (`t/tools/919`, `t/tools/680`, `t/integration/285`) and needed the full suite to gate.

A test file is not part of the product. Changing one changes what is checked, not what runs on a site. The other files' results on the last passing tree still hold for the new one.

# What is asked

1. **A test-only change is recognised.** The gated commit differs from a commit with a stored suite pass, for the same version and channel, only in files under `t/` that are test files (`*.t`). Anything else in the difference, including `t/lib/`, fixtures, `t/tiers/` lists or any file outside `t/`, means the whole suite runs, as now.
2. **The gate then runs:**
   - every changed or added test file;
   - every lint (`t/lint/`), since a lint reads the whole tree.

   A removed test file is named in the record.
3. **The rest of the result comes from the stored pass**, and the receipt and the suite line say so: the base commit, the files run, and that the rest was taken from the base. A pass that needed a re-run (n1002) is not a base, as now.
4. **Tests**, through the release rig:
   - a test-only change runs only its files and the lints, and passes;
   - a change to `t/lib/` or to code runs the whole suite;
   - a changed test that fails fails the gate;
   - no stored pass for the same version and channel runs the whole suite.

# Not asked

- **Picking tests by the code a change touches.** That needs a reliable map from code to tests, which the suite does not have; SM1558 works towards it.

Ruling 370 is not touched: test tooling only. Built after 0.17.14.
