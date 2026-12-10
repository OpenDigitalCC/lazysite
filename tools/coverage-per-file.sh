#!/bin/bash
# tools/coverage-per-file.sh - what each test file covers ALONE, kept in a store filled a bit at a time (SM1549, SM1558). For the build machine only.
#
#   bash tools/coverage-per-file.sh (--tier TIER | --all | FILE...) [--budget SECS] [--jobs N] [--out STORE]
#
# Runs each test file by itself under Devel::Cover, with the CGI children instrumented the way
# tools/coverage.sh does it (PERL5OPT, so every perl process of the file writes the file's own cover DB), N
# files at a time (default 2). Only the statement, branch and condition criteria are collected (Devel::Cover sees a branch arm only while the condition criterion is on: measured, see CHANGELOG), and only the product
# code (lib/, extensions/, lazysite-processor/, tools/, skills/, scripts/, installers/ and the root scripts)
# is selected: every other file is ignored. After each file tools/coverage-extract.pl reads that DB and the
# set goes to the STORE (default tmp/coverage-per-file) AS SOON AS THAT FILE ENDS:
#
#   STORE/sets/<test file, / as __>.tsv     one row per covered item: `kind source item`
#                                           (kind line or branch; source a repository file, not t/;
#                                           item a line number, or `line:direction`)
#   STORE/sets/<test file, / as __>.stamp   what it was measured on: the sha256 of the test file and of each
#                                           source the set touches, the criteria, the result and the seconds
#
# Both are written atomically (tools/lib/CoverStore.pm), so a half-written set is never read as whole, and a
# run that is killed loses only the file in flight. The DB is deleted, so the disk stays small. A file that
# fails or times out still gets its set. STORE/status.tsv holds THIS run's `file result secs` (result pass, fail,
# timeout or extract-failed; an extract-failed file gets no set and is measured again next run); the failing
# files' output is kept in STORE/logs/. tools/coverage-unique.pl STORE ranks the current sets.
#
# WHAT IS MEASURED. --tier unit|tools|integration|journey|smoke (the t/ subdirectory), or --all (those five), or
# the files named. There is no default. Lint (t/lint) is never measured: it covers no product code, so
# nothing there could rank. The files of t/tiers/monthly.list are left out of --tier and --all (named, they run).
# A file is skipped when it is CURRENT: its test file and every source in its last set hash as they did
# when it was measured (and it was measured with the same criteria). Never-measured files go first, then
# changed ones; within each, the cheapest known (the seconds in the old stamp) first.
#
# --budget SECS: the run is given that many seconds. Before it starts each file it checks that the budget has
# room (the time since the run began is under SECS) and stops cleanly when it has none; a file already
# started finishes, within LAZYSITE_TEST_FILE_LIMIT (default 3600 under Devel::Cover). The last line says how
# many files it measured, how many were already current and how many are still to do. No --budget: no limit.
#
# THIS RUN IS FOR THE BUILD MACHINE. It refuses (exit 2) on a host whose name is in LAZYSITE_SHARED_HOSTS
# (tools/heavy-lock.sh's heavy_shared; ai-dev). tools/coverage-remote.sh sends it there. The only way to
# run it on a shared host is a deliberate LAZYSITE_HOST_SHARED=0, for a one-file proof under the heavy-run
# limits (nice 19, the pin in LAZYSITE_SUITE_CPUS, the caller's lock).
# Exit: 0 the run finished or stopped on its budget (read status.tsv for the files that failed), 2 a refusal or a bad argument.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tools/heavy-lock.sh
. "$ROOT/tools/heavy-lock.sh"

refuse() {
  echo "coverage-per-file: $1" >&2
  exit 2
}

# What Devel::Cover collects (what the ranking reads is the statement and branch items), and the product code it is to look at (a catch-all +ignore after the +select
# patterns: a file that matches no pattern is ignored). Names are relative to -dir, the checkout.
CRITERIA="statement,branch,condition"
SELECT='+select,^(?:lib|extensions|lazysite-processor|tools|skills|scripts|installers)/,+select,^[^/]+$,+ignore,.'

# --- one file (the worker; xargs starts it, N at a time) -------------------------------------------
if [ "${1:-}" = --one ]; then
  file=$2
  id=${file//\//__}
  # The budget: nothing is started once it is spent.
  if [ -n "${COVER_DEADLINE:-}" ] && [ "$(date +%s)" -ge "$COVER_DEADLINE" ]; then
    echo "$file" >>"$COVER_OUT/notrun.list"
    exit 0
  fi
  db="$COVER_OUT/db/$id"
  rm -rf "$db"
  mkdir -p "$COVER_OUT/sets" "$COVER_OUT/logs"
  log="$COVER_OUT/logs/$id.log"
  part="$COVER_OUT/sets/.$id.tsv.part"
  start=$(date +%s)
  heavy_limits "$((${LAZYSITE_TEST_FILE_LIMIT:-3600} + 300))"
  root_real=$(cd "$ROOT" && pwd -P)
  # shellcheck disable=SC2086  # HEAVY_RUN is a list of words (tools/heavy-lock.sh)
  PERL5OPT="-MDevel::Cover=-db,$db,-silent,1,-dir,$root_real,-coverage,$CRITERIA,$SELECT" \
    LAZYSITE_TIER=all $HEAVY_RUN prove $HEAVY_PROVE_EXEC -l "$file" >"$log" 2>&1 </dev/null
  rc=$?
  secs=$(($(date +%s) - start))
  result=pass
  if [ "$rc" != 0 ]; then
    result=fail
    if [ "$rc" = 124 ] || [ "$rc" = 137 ] || grep -q 'ran past its' "$log"; then result=timeout; fi
  fi
  find "$db" -name '*.lock' -type f -delete 2>/dev/null
  if perl "$ROOT/tools/coverage-extract.pl" "$db" "$part" "$ROOT" >>"$log" 2>&1; then
    if ! perl "$ROOT/tools/coverage-store.pl" save "$COVER_OUT" "$ROOT" "$file" "$part" "$result" "$secs" >>"$log" 2>&1; then
      rm -f "$part"
      result=extract-failed
    fi
  else
    rm -f "$part"
    result=extract-failed
  fi
  rm -rf "$db"
  [ "$result" = pass ] && rm -f "$log"
  printf '%s\t%s\t%s\n' "$file" "$result" "$secs" >>"$COVER_OUT/status.tsv"
  exit 0
fi

JOBS=2
OUT=$ROOT/tmp/coverage-per-file
BUDGET=""
TIER=""
ALL=0
FILES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --jobs | --out | --tier | --budget)
      [ $# -ge 2 ] || refuse "$1 needs a value"
      case "$1" in
        --jobs) JOBS=$2 ;;
        --out) OUT=$2 ;;
        --tier) TIER=$2 ;;
        --budget) BUDGET=$2 ;;
      esac
      shift 2
      ;;
    --all)
      ALL=1
      shift
      ;;
    -h | --help)
      sed -n '2,/^set -uo/{/^set -uo/!p;}' "$0" | sed 's/^# \?//'
      exit 0
      ;;
    -*) refuse "unknown argument '$1' (see --help)" ;;
    *)
      FILES+=("$1")
      shift
      ;;
  esac
done
case "$JOBS" in '' | *[!0-9]* | 0) refuse "--jobs wants a positive whole number, not '$JOBS'" ;; esac
if [ -n "$BUDGET" ]; then
  case "$BUDGET" in '' | *[!0-9]* | 0) refuse "--budget wants a positive whole number of seconds, not '$BUDGET'" ;; esac
fi
if [ "$TIER" = lint ]; then
  refuse "lint is not measured: t/lint covers no product code, so there is nothing for the ranking to read (it is judged by the test history)"
fi
case "$TIER" in
  '' | unit | tools | integration | journey | smoke) ;;
  *) refuse "--tier is one of unit, tools, integration, journey, smoke, not '$TIER'" ;;
esac
if [ -n "$TIER" ] && [ "$ALL" = 1 ]; then refuse "--tier and --all are alternatives"; fi
if [ ${#FILES[@]} -gt 0 ] && { [ -n "$TIER" ] || [ "$ALL" = 1 ]; }; then refuse "name a tier (or --all) or test files, not both"; fi
if [ -z "$TIER" ] && [ "$ALL" = 0 ] && [ ${#FILES[@]} -eq 0 ]; then
  refuse "name what to measure: --tier unit|tools|integration|journey|smoke, or --all, or test files (there is no default)"
fi
for f in "${FILES[@]}"; do
  case "$f" in t/lint/*) refuse "lint is not measured: $f covers no product code, so there is nothing for the ranking to read" ;; esac
done

if heavy_shared; then
  refuse "this host ($(hostname -s 2>/dev/null || hostname)) is shared: a per-file coverage run is for the build machine only (tools/coverage-remote.sh sends it there)"
fi
command -v xargs >/dev/null 2>&1 || refuse "xargs is needed"
perl -MDevel::Cover::DB -e 1 2>/dev/null || refuse "Devel::Cover is not installed here"

cd "$ROOT" || exit 2
mkdir -p "$OUT/sets" "$OUT/db" "$OUT/logs" || refuse "cannot make $OUT"
OUT=$(cd "$OUT" && pwd)
: >"$OUT/status.tsv"
: >"$OUT/notrun.list"
# A run that was killed may have left the half of a set; it is never read, and is removed here.
rm -f "$OUT"/sets/.*.part

if [ ${#FILES[@]} -eq 0 ]; then
  if [ -n "$TIER" ]; then
    mapfile -t FILES < <(perl "$ROOT/tools/coverage-store.pl" list "$ROOT" "$TIER")
  else
    mapfile -t FILES < <(perl "$ROOT/tools/coverage-store.pl" list "$ROOT")
  fi
fi
[ ${#FILES[@]} -gt 0 ] || refuse "no test files"

# What is current is skipped; the rest is measured never-measured first, then changed, cheapest known first.
read -r N_CURRENT N_NEW N_STALE < <(printf '%s\n' "${FILES[@]}" | perl "$ROOT/tools/coverage-store.pl" plan "$OUT" "$ROOT" "$OUT/todo.list") ||
  refuse "cannot read the store $OUT"
N_TODO=$((N_NEW + N_STALE))

START=$(date +%s)
if [ -n "$BUDGET" ]; then
  COVER_DEADLINE=$((START + BUDGET))
  export COVER_DEADLINE
else
  unset COVER_DEADLINE
fi
echo "coverage-per-file: ${#FILES[@]} file(s): $N_CURRENT current, $N_NEW never measured, $N_STALE changed; $JOBS at a time, into $OUT${BUDGET:+, a budget of $BUDGET s}"
export COVER_OUT=$OUT
if [ "$N_TODO" -gt 0 ]; then
  xargs -d '\n' -n 1 -P "$JOBS" bash "$0" --one <"$OUT/todo.list"
fi
rmdir "$OUT/db" 2>/dev/null
MEASURED=$(wc -l <"$OUT/status.tsv")
LEFT=$(wc -l <"$OUT/notrun.list")
rm -f "$OUT/notrun.list" "$OUT/todo.list"
if [ "$LEFT" -gt 0 ]; then echo "coverage-per-file: the budget of $BUDGET s is spent; the rest waits for the next run"; fi
echo "coverage-per-file: done; measured $MEASURED, already current $N_CURRENT, still to do $LEFT; $(grep -vc "$(printf '\tpass\t')" "$OUT/status.tsv") not passing (status.tsv in $OUT)"
exit 0
