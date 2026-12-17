#!/bin/bash
# tools/coverage-remote.sh - the per-file coverage run (SM1549), sent to the build machine and its ranking kept.
#
#   bash tools/coverage-remote.sh --tier TIER|--all [--budget SECS] [--ref REF] [--jobs N]
#
# Per-file coverage is hours of Devel::Cover and never runs here. On ai-dev this does only light work, as
# tools/integration-suite-remote.sh does (and with the same tools/remote-build-lib.sh):
#
#   1. bundles REF (default: the branch checked out here), main and the tags, and pushes it;
#   2. starts `cover-run ARCHIVE REF JOBS TIER BUDGET` on the build machine with dispatcher-run --async. SM1558: the
#      run is given a tier (unit, tools, integration, journey or smoke, or --all for those five; there is no
#      default; lint is never measured) and a budget in seconds (--budget, default 28800). It keeps each file's
#      set in a store on the machine as the file ends, and the next run goes on from the store;
#   3. waits for it, in waits of 300 s (LAZYSITE_COVERAGE_WAIT_SECS), at most the budget and 4900 s in all
#      (LAZYSITE_COVERAGE_MAX_SECS; 4300 s are for the file in flight), then stops it;
#   4. keeps what lies between `==== unique-coverage ====` and `==== end unique-coverage ====` in its answer
#      (or, when the answer lost it, in the run's log, read back with build-log) as
#      tmp/coverage-unique/COMMIT12.tsv in the main checkout (LAZYSITE_COVERAGE_UNIQUE names another
#      directory). tools/suite-prune.pl reads the newest.
#
# THERE IS NO LOCAL FALLBACK, EVER: when the machine cannot be reached or answers nothing, nothing is run
# here and the exit says so. JOBS is the files covered at once on the machine (default 4, 1 to 8).
# Exit: 0 the ranking is stored (its path is printed), 1 the run answered but held no ranking,
# 3 the machine could not be reached or gave no answer, 4 the wait ran out (the run was asked to stop),
# 2 a bad argument. Overridable: LAZYSITE_DISPATCHER_DIR, or LAZYSITE_DISPATCHER_PUSH / _RUN / _WAIT,
# LAZYSITE_COVERAGE_TENANT, _MACHINE, _PAUSE (seconds between waits, default 5), _STAGE.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)

refuse() {
  echo "coverage-remote: $1" >&2
  exit 2
}

REF=""
JOBS=4
TIER=""
BUDGET=28800
while [ $# -gt 0 ]; do
  case "$1" in
    --ref | --jobs | --tier | --budget)
      [ $# -ge 2 ] || refuse "$1 needs a value"
      case "$1" in
        --ref) REF=$2 ;;
        --jobs) JOBS=$2 ;;
        --tier) TIER=$2 ;;
        --budget) BUDGET=$2 ;;
      esac
      shift 2
      ;;
    --all)
      TIER=all
      shift
      ;;
    -h | --help)
      sed -n '2,/^set -uo/{/^set -uo/!p;}' "$0" | sed 's/^# \?//'
      exit 0
      ;;
    *) refuse "unknown argument '$1' (see --help)" ;;
  esac
done
case "$JOBS" in [1-8]) ;; *) refuse "--jobs is 1 to 8, not '$JOBS'" ;; esac
if [ "$TIER" = lint ]; then refuse "lint is not measured: t/lint covers no product code, so there is nothing for the ranking to read"; fi
case "$TIER" in unit | tools | integration | journey | smoke | all) ;; *) refuse "name what to measure: --tier unit|tools|integration|journey|smoke, or --all (there is no default)" ;; esac
case "$BUDGET" in "" | *[!0-9]* | 0) refuse "--budget wants a positive whole number of seconds, not '$BUDGET'" ;; esac

COMMON=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || refuse "$ROOT is not in a git repository"
STATE=$(dirname "$COMMON")
if [ -z "$REF" ]; then
  REF=$(git -C "$ROOT" branch --show-current 2>/dev/null)
  [ -n "$REF" ] || refuse "no branch is checked out here: name one with --ref"
fi
SHA=$(git -C "$STATE" rev-parse --verify --quiet "refs/heads/$REF^{commit}") || refuse "no branch $REF to run"
SHA12=${SHA:0:12}
STAGE=${LAZYSITE_COVERAGE_STAGE:-"$STATE/tmp/coverage-remote"}
OUTDIR=${LAZYSITE_COVERAGE_UNIQUE:-"$STATE/tmp/coverage-unique"}
WAIT_SECS=${LAZYSITE_COVERAGE_WAIT_SECS:-300}
PAUSE=${LAZYSITE_COVERAGE_PAUSE:-5}
MAX_SECS=${LAZYSITE_COVERAGE_MAX_SECS:-$((BUDGET + 4900))}
MAX_WAITS=$((MAX_SECS / WAIT_SECS))
[ "$MAX_WAITS" -ge 1 ] || MAX_WAITS=1
mkdir -p "$STAGE" "$OUTDIR" || refuse "cannot make $STAGE and $OUTDIR"
LOG="$STAGE/coverage-remote.log"
: >"$LOG"

say() { echo "$(date '+%F %T') coverage-remote: $*" >>"$LOG"; }
stop() {
  say "$2"
  echo "coverage-remote: $2 (log: $LOG)" >&2
  exit "$1"
}

# shellcheck source=tools/remote-build-lib.sh
. "$ROOT/tools/remote-build-lib.sh"
remote_init "${LAZYSITE_COVERAGE_TENANT:-lazysite}" "${LAZYSITE_COVERAGE_MACHINE:-aidev-ctr-1}"
remote_heavy

ARCHIVE="coverage-$SHA12.tar.gz"
rm -rf "$STAGE/bundle"
mkdir -p "$STAGE/bundle"
rm -f "$STAGE"/coverage-*.tar.gz
say "$REF at $SHA12, per-file coverage on $MACHINE (cover-run $ARCHIVE $REF $JOBS $TIER $BUDGET, wait at most $((WAIT_SECS * MAX_WAITS)) s)"

REFS=()
if git -C "$STATE" rev-parse --verify --quiet refs/heads/main >/dev/null; then REFS+=(refs/heads/main); fi
REFS+=("refs/heads/$REF")
"${HEAVY[@]}" git -C "$STATE" bundle create -q "$STAGE/bundle/coverage.bundle" "${REFS[@]}" --tags >>"$LOG" 2>&1 ||
  stop 3 "git bundle of $REF failed; the coverage run did NOT run (not on this machine either)"
"${HEAVY[@]}" tar -C "$STAGE/bundle" -czf "$STAGE/$ARCHIVE" coverage.bundle ||
  stop 3 "tar of the bundle failed; the coverage run did NOT run (not on this machine either)"

remote_push "$STAGE/$ARCHIVE" "$ARCHIVE" ||
  stop 3 "the build machine $MACHINE could not be reached: the push of $ARCHIVE failed (exit $PRC); the coverage run did NOT run, here or there"
remote_start cover-run "$ARCHIVE" "$REF" "$JOBS" "$TIER" "$BUDGET" ||
  stop 3 "the build machine $MACHINE could not be reached: cover-run did not name a request id; the coverage run did NOT run, here or there"
say "cover-run started, request $REQ"

WRC=0
remote_wait "$REQ" "$WAIT_SECS" "$MAX_WAITS" "$PAUSE" || WRC=$?
[ "$WRC" != 2 ] || stop 4 "$WAIT_FAULT; the state of request $REQ on $MACHINE is not known"
[ "$WRC" = 0 ] || stop 4 "the coverage run was still going on $MACHINE after $((WAIT_SECS * MAX_WAITS)) s; asked it to stop request $REQ"

BEGIN='^==== unique-coverage ====$'
END='^==== end unique-coverage ====$'
# block TEXT-FILE: the rows between the markers.
block() { sed -n "/$BEGIN/,/$END/p" "$1" | sed -e '1d' -e '$d'; }

ANSWER="$STAGE/answer.txt"
printf '%s\n' "$RESULT" | grep -v -e '^Wide character' >"$ANSWER"
ID=$(sed -n 's/^run: \([0-9]\{8\}T[0-9]\{6\}Z-[0-9a-f]*\).*/\1/p' "$ANSWER" | head -n 1)
TOTAL=$(sed -n 's/^log: \([0-9][0-9]*\) lines.*/\1/p' "$ANSWER" | head -n 1)
if ! grep -q "$END" "$ANSWER"; then
  # The answer may have lost the ranking: it is also the end of the run's log.
  if [ -n "$ID" ] && [ "${TOTAL:-0}" -gt 0 ]; then
    remote_fetch_log "$ID" "$TOTAL" "$STAGE/log.txt"
    cp "$STAGE/log.txt" "$ANSWER"
  fi
fi
grep -q "$END" "$ANSWER" || stop 3 "no unique-coverage block came back from $MACHINE for request $REQ (run ${ID:-unnamed}); nothing was stored and nothing ran here"
block "$ANSWER" >"$STAGE/block.tsv"
[ -s "$STAGE/block.tsv" ] || stop 1 "the coverage run on $MACHINE (run ${ID:-unnamed}) ranked no test files; nothing was stored"
mv "$STAGE/block.tsv" "$OUTDIR/$SHA12.tsv"
say "stored $(wc -l <"$OUTDIR/$SHA12.tsv") files, run ${ID:-unnamed}"
echo "$OUTDIR/$SHA12.tsv"
exit 0
