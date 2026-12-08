#!/bin/bash
# tools/precheck-select.sh - the tests a change selects (SM949, SM1061, SM1454).
#
#   tools/precheck-select.sh [--keep-slow] [--widen] [--why] FILE...   # one test path a line, sorted
#
# The one place the precheck's test selection lives, so tools/precheck.sh (the
# handoff) and a patch gate (tools/patch-plan.sh, SM1454) choose the same tests
# for the same change and cannot drift apart. It reads the tree it sits in, so
# `bash STAGE/tools/precheck-select.sh` selects from STAGE's tests.
#
#   - every changed test file that is not a lint (the lints always run whole);
#   - the tests that name a changed file, by its file name, or a module by its
#     package name (stems matched half the suite; full names do not);
#   - the tests that cover each AREA a change touches (tools/precheck-areas.pl).
#
# Tests measured over 20 s (2026-10-07, prove --timer at -j4) are left out - the
# handoff is for what can be known in minutes; the whole suite runs them nightly
# and for a release. --keep-slow keeps the ones the change selects: a patch gate
# has no nightly behind it. t/unit/tools/76 is ~80 s whenever
# tools/coverage-inputs.pl has changed (its PPI cache is keyed on that file).
#
# FILE names are as `git diff --name-only` prints them: relative to the root, no
# spaces. A file that no longer exists (deleted, renamed away) selects nothing
# by name, and prove dies on a test that is not there, so it is skipped.
#
# SM1550: --why prints each test with the reason it was chosen, `TEST<TAB>REASON`. --widen
# (the handoff's) selects the WHOLE suite, slow files too, when a changed path is under lib/ or
# t/lib/, is a runner or test harness file, or is one the map knows nothing of
# (tools/precheck-areas.pl --widen); with --why it first says so, a line `# widened to the whole
# suite: PATH is REASON` for each such path. Without --widen the selection is as it was.
# shellcheck disable=SC2086  # CHANGED, RELATED and AREA are lists of file names, split on purpose
set -u
cd "$(dirname "$0")/.." || exit 2
KEEP_SLOW=0
WHY=0
WIDEN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --keep-slow) KEEP_SLOW=1; shift ;;
    --why) WHY=1; shift ;;
    --widen) WIDEN=1; shift ;;
    *) break ;;
  esac
done
CHANGED=$(printf '%s\n' "$@" | sort -u | grep . || true)

# Emit the selection as `TEST<TAB>REASON` lines, then print it as asked.
emit() {
  if [ "$WHY" = 1 ]; then
    cat
  else
    cut -f1
  fi
}

# SM1550: a path that widens the selection to the whole suite, and why.
if [ "$WIDEN" = 1 ]; then
  WIDE=$(perl tools/precheck-areas.pl --widen $CHANGED) || {
    echo "precheck-select: tools/precheck-areas.pl failed" >&2
    exit 1
  }
  if [ -n "$WIDE" ]; then
    FIRST=$(printf '%s\n' "$WIDE" | head -n 1 | cut -f1)
    [ "$WHY" = 1 ] && printf '%s\n' "$WIDE" | awk -F'\t' '{ print "# widened to the whole suite: " $1 " is " $2 }'
    find t -name '*.t' | sort | awk -v p="$FIRST" '{ print $0 "\twhole suite: " p " widened it" }' | emit
    exit 0
  fi
fi

# A changed .t that is there to run. t/vendor/ is OOM's own code (SM1081).
OWN=$(printf '%s\n' $CHANGED | grep -E '^t/.*\.t$' | grep -v -e '^t/vendor/' -e '^t/lint/' | while read -r f; do [ -f "$f" ] && echo "$f"; done || true)

# TEST<TAB>REASON, every way a test is chosen; the first reason a test is given is kept.
SEL=""
for f in $OWN; do
  SEL="$SEL$f	is a changed test
"
done
for f in $CHANGED; do
  [ -f "$f" ] || continue
  case "$f" in t/*) continue ;; esac
  pat=$(basename "$f")
  case "$f" in lib/*.pm) pat="$pat
$(echo "${f#lib/}" | sed 's#/#::#g; s#\.pm$##')" ;; esac
  for t in $(grep -rlF --include='*.t' -e "$pat" t/unit t/integration t/tools 2>/dev/null); do
    SEL="$SEL$t	names $f
"
  done
done

# SM1061: and the tests that cover each AREA the change touches, from the one
# declared map (tools/precheck-areas.pl; t/lint/255 keeps it complete). A test
# can break without naming a changed file - t/unit/processor/101 did, on a
# change to lazysite-processor/sources.pm.
AREA=$(perl tools/precheck-areas.pl --why $CHANGED) || {
  echo "precheck-select: tools/precheck-areas.pl failed" >&2
  exit 1
}
SEL=$(printf '%s\n%s\n' "$SEL" "$AREA" | grep . | awk -F'\t' '!seen[$1]++' | sort -t'	' -k1,1)

if [ "$KEEP_SLOW" = 0 ]; then
  SLOW='t/tools/60-coverage-cannot-report-what-it-did-not-measure.t
t/smoke/01-all-starter-pages.t
t/tools/01-build-manifest.t
t/tools/03-install-pl.t
t/unit/extensions/41-a-composed-document-is-refused-not-quietly-shortened.t
t/tools/36-check-verifies-install-dirs.t
t/tools/35-install-dirs-declared.t
t/tools/31-webserver-glue.t
t/unit/tools/76-the-coverage-skip-actually-fires.t'
  SEL=$(printf '%s\n' "$SEL" | awk -F'\t' -v slow="$SLOW" 'BEGIN { n = split(slow, a, "\n"); for (i = 1; i <= n; i++) s[a[i]] = 1 } !($1 in s)')
fi
printf '%s\n' "$SEL" | grep . | emit || true
exit 0
