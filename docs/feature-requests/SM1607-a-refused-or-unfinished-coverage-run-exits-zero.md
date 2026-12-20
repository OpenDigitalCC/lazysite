---
id: SM1607
title: "SM1607: a refused or unfinished coverage run exits 0 without --check"
subtitle: "When `.coverage.lock` is held, `tools/coverage.sh` prints \"refusing to share cover_db\" and exits 0. A group whose tests failed, with \"did not finish\" in its report, also exits 0."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - a refusal (lock, heavy lock, cover_db still written) exits 5; a suite that did not pass exits 3 with or without --check (it fell off the end as 0 without). The codes are in coverage.sh --help and docs/development.md. Test: tools/1607 (real scripts, stand-in prove and cover)."
raised: 2026-12-19
raised-by: "the lazysite testing agent, the coverage run on 0.17.17, lab machine lazysite-dev-1, 19 December 2026"
area: tooling
---

# What happens

Without `--check`, `tools/coverage.sh` exits 0 when it refuses to run because another run holds `.coverage.lock`, and when the instrumented suite did not finish. A caller (a script, an agent, the nightly) reads 0 as "measured" and keeps numbers that describe nothing, or no numbers at all.

# What is asked

1. A refusal exits non-zero (a distinct code, as the gate's own refusals do).
2. A run whose suite did not finish exits non-zero, with or without `--check`; `--check` keeps its meaning of also failing below a floor.
3. The exit codes are written in the tool's usage text and in `docs/development.md`.
4. Tests for both.

# Order

A fix; small.
