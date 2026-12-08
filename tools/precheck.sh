#!/bin/bash
# tools/precheck.sh - the targeted check on each commit and handoff (SM949, SM1061).
#
# Most handoff re-runs were knowable in seconds - a tidy alignment, a lint, a
# file that does not compile - and were found after a six-minute suite. This runs
# what catches them, on what the branch changed, and stops the handoff early:
#   1. compile every changed .pl/.pm/.t
#   2. every lint, with the two perlcritic lints narrowed to changed files
#   3. the tests that name a changed file
#   4. the tests that cover each area the change touches (SM1061,
#      tools/precheck-areas.pl) - since SM1061 this is the handoff's test run;
#      the whole suite is on demand (tools/suite.sh), for a release, and nightly
#   SM1550: with LAZYSITE_PRECHECK_HANDOFF=1 (tools/handoff.sh sets it) the selection is the handoff's:
#      ALL of t/lint/, plus the tests the change reaches, widened to the whole suite when a changed
#      path is under lib/ or t/lib/, is a runner or test harness file, or is one the map does not
#      know (precheck-select.sh --widen). It is printed with each test's reason and written to
#      tmp/handoff-selection.txt and, beside the test history, to selections/COMMIT.txt there, so a
#      reviewer sees what ran and `test-history.pl map-faults` can check the map against a full run.
# Usage: tools/precheck.sh [--jobs N] [BASE]   (default main). Exit non-zero on any failure.
# The test run is `prove -j2` unless told otherwise (SM1199, n983): --jobs N, or
# LAZYSITE_PROVE_JOBS=N, sets it; the flag wins; LAZYSITE_SUITE_JOBS is the fallback. Never above 2 on
# the shared dev VM.
set -u
cd "$(dirname "$0")/.." || exit 2
# The log goes to tmp/, which is ignored: a fresh worktree has none, and the
# redirect below failed there before prove ran (t/tools/150).
mkdir -p tmp
# n983 (home-tech W-2 to W-5): two jobs, at nice 19 pinned to CPUs 0,1 under a timeout, by default
# (tools/heavy-lock.sh); LAZYSITE_PROVE_JOBS / --jobs still set the count, for a machine of its own.
# shellcheck source=tools/heavy-lock.sh
. tools/heavy-lock.sh
JOBS=${LAZYSITE_PROVE_JOBS:-$(heavy_jobs)} || exit 2
heavy_limits "${LAZYSITE_PRECHECK_LIMIT:-2h}"
if [ "${1:-}" = "--jobs" ]; then
  JOBS=${2:-}
  shift
  [ $# -gt 0 ] && shift
fi
case "$JOBS" in
  '' | *[!0-9]* | 0)
    echo "precheck: --jobs / LAZYSITE_PROVE_JOBS wants a positive whole number, not '$JOBS'" >&2
    exit 2
    ;;
esac
BASE=${1:-main}
RC=0
CHANGED=$(git diff --name-only "$BASE"...HEAD; git diff --name-only HEAD)
CHANGED=$(printf '%s\n' $CHANGED | sort -u)
# Files the branch deleted or renamed away are in the diff too; there is nothing
# of them to compile or run, and prove dies on a test that is not there.
# SM1081: t/vendor/ is OOM's own code, held to its MANIFEST by t/lint/261; its test doubles need OOM's library
# on the path and do not compile standalone, so they are not compiled here.
PERL=$(printf '%s\n' $CHANGED | grep -E '\.(pl|pm|t)$' | grep -v '^t/vendor/' | while read -r f; do [ -f "$f" ] && echo "$f"; done || true)

# SM1369 X7: an in-tree extension's payload lib (extensions/<id>/lib) holds its own
# modules, which `use` one another; compiled with those libs on @INC, as a test has
# them (TestHelper) and as core reaches them (Lazysite::Extensions::require_payload).
INC="-Ilib -It/lib"
for d in extensions/*/lib; do
  [ -d "$d" ] && INC="$INC -I$d"
done

for f in $PERL; do
  [ -f "$f" ] || continue
  # shellcheck disable=SC2086  # INC is a list of -I words
  perl $INC -c "$f" >/dev/null 2>&1 || { echo "precheck: does not compile: $f"; RC=1; }
done

# The tests the change selects: those that name a changed file, the changed tests
# themselves, and those that cover each AREA it touches (SM1061). One selection,
# tools/precheck-select.sh, shared with a patch gate (SM1454). It leaves out the
# tests measured over 20 s (2026-10-07, prove --timer at -j4): the whole suite
# still runs every one, nightly and for a release; the pre-check is for what can
# be known in minutes.
HANDOFF=${LAZYSITE_PRECHECK_HANDOFF:-0}
WIDEN=""
[ "$HANDOFF" = 1 ] && WIDEN="--widen"
# shellcheck disable=SC2086
SELECTION=$(bash tools/precheck-select.sh --why $WIDEN $CHANGED) || { echo "precheck: tools/precheck-select.sh failed"; RC=1; }
# The lints are named once, below: a widened selection lists them too.
SELECTION=$(printf '%s\n' "$SELECTION" | grep -v '^t/lint/')
RELATED=$(printf '%s\n' "$SELECTION" | grep -v '^#' | cut -f1)
# SM1550: a widened handoff selection is the whole suite, and that part runs on the build machine
# (tools/handoff.sh): here, the lints only. RELATED stays whole, for the record.
RUN_RELATED=$RELATED
if [ "$HANDOFF" = 1 ] && printf '%s\n' "$SELECTION" | grep -q '^# widened'; then
  RUN_RELATED=""
fi

# The three changelog lints read the whole 1 MB CHANGELOG (lint 53 alone ~57 s);
# they matter only when it changed.
LINTS=$(ls t/lint/*.t)
# SM1550: a handoff runs ALL of t/lint/.
if [ "$HANDOFF" != 1 ] && ! printf '%s\n' $CHANGED | grep -qx CHANGELOG.md; then
  LINTS=$(printf '%s\n' $LINTS | grep -vE '^t/lint/(53|65|75)-')
fi

# SM1550: print the selection and keep it, so a reviewer sees what ran (handoff only).
if [ "$HANDOFF" = 1 ]; then
  COMMIT=$(git rev-parse --short=12 HEAD)
  BRANCH=$(git branch --show-current)
  MB=$(git merge-base "$BASE" HEAD 2>/dev/null || echo unknown)
  NLINT=$(printf '%s\n' $LINTS | grep -c .)
  NREL=$(printf '%s\n' $RELATED | grep -c . || true)
  {
    echo "# handoff selection: the tests this branch's changed files reach (tools/precheck.sh, SM1550)"
    echo "branch: $BRANCH"
    echo "commit: $COMMIT"
    echo "base: $BASE"
    echo "merge-base: $MB"
    echo "changed: $(printf '%s\n' $CHANGED | grep -c .)"
    printf '%s\n' "$SELECTION" | grep '^#' || true
    printf '%s\n' $LINTS | awk '{ print $0 "\ta lint: all of t/lint/ always runs" }'
    printf '%s\n' "$SELECTION" | grep -v '^#' | grep . || true
  } > tmp/handoff-selection.txt
  echo "==> selection: $NLINT lints (all of t/lint/) + $NREL reached tests ($BRANCH $COMMIT against $BASE, merge base $MB)"
  printf '%s\n' "$SELECTION" | grep '^#' | sed 's/^# /    /' || true
  if printf '%s\n' "$SELECTION" | grep -q '^# widened'; then
    echo "    every test file is in the selection: see tmp/handoff-selection.txt"
    echo "    the whole-suite part runs on the build machine (tools/handoff.sh); the lints run here"
  else
    printf '%s\n' "$SELECTION" | grep -v '^#' | grep . | awk -F'\t' '{ print "    " $1 "  (" $2 ")" }' || true
  fi
  case "${LAZYSITE_TEST_HISTORY:-}" in
    '' | off) ;;
    *)
      if mkdir -p "$LAZYSITE_TEST_HISTORY/selections" 2>/dev/null && cp tmp/handoff-selection.txt "$LAZYSITE_TEST_HISTORY/selections/$COMMIT.txt" 2>/dev/null; then
        echo "    recorded in $LAZYSITE_TEST_HISTORY/selections/$COMMIT.txt and tmp/handoff-selection.txt"
      else
        echo "    recorded in tmp/handoff-selection.txt; the history store ($LAZYSITE_TEST_HISTORY) could not be written"
      fi
      ;;
  esac
fi

export LAZYSITE_LINT_FILES
LAZYSITE_LINT_FILES=$(printf '%s\n' $PERL | grep -v '^t/' | tr '\n' ' ')
# SM1548: the files it runs go in the test history (tools/test-history.pl); a handoff says branch.
export LAZYSITE_TEST_RUN_KIND="${LAZYSITE_TEST_RUN_KIND:-local}"
# shellcheck disable=SC2086
# shellcheck disable=SC2086  # HEAVY_RUN is a list of words (tools/heavy-lock.sh)
if ! $HEAVY_RUN prove $HEAVY_PROVE_EXEC $HEAVY_PROVE_RECORD -l -j"$JOBS" $LINTS $RUN_RELATED > tmp/precheck.log 2>&1; then
  echo "precheck: FAIL - tmp/precheck.log"
  grep -E "^#   Failed test|\(Wstat|^# TIDY" tmp/precheck.log | head -15
  RC=1
else
  grep -E "^Files=" tmp/precheck.log
fi
exit "$RC"
