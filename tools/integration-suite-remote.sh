#!/bin/bash
# tools/integration-suite-remote.sh - the overnight integration tree's whole suite, run on the build machine (n989).
#
#   bash tools/integration-suite-remote.sh --ref BRANCH --result FILE --out-log FILE --log FILE [--max-secs N] [--jobs N] [--tier monthly]
#
# tools/integration.pl merges the night's queued stacks onto main on this host (light git work),
# keeps the tip as a branch (review/assess/integration), and calls this for the ONE heavy step:
# the whole suite of that tip. Home-tech rules W-2 to W-5 and the owner's ruling of 2026-12-07:
# the suite runs on the build machine, with no ai-dev limit. This script, on ai-dev, does only
# light work, as tools/nightly-remote.sh does for main:
#
#   1. bundles BRANCH, main and the tags (`git bundle`, `tar`, nice 19 on CPUs 0,1), and pushes it;
#   2. starts `build-run ARCHIVE BRANCH JOBS` on the build machine with dispatcher-run --async;
#   3. waits for it with dispatcher-wait in waits of 300 s, --max-secs in all (then it stops it);
#   4. reads the machine's prove log back with build-log (OUT-LOG), a pass too.
#
# --tier monthly (SM1549) runs ONLY the files of t/tiers/monthly.list on the machine (build-run gets `monthly`
# as its fourth word); without it the suite is every file except those. The list is empty until the release
# manager moves files into it.
#
# The dispatcher calls are tools/remote-build-lib.sh's, shared with nightly-remote.sh and gate-remote.sh.
# THERE IS NO LOCAL FALLBACK: when the machine cannot be reached, or answers nothing, the suite is NOT
# run here; the result says so, and the caller fails the night.
#
# FILE (--result) is written last, as `key=value` lines:
#   status       ok (prove exit 0), failed (prove exit not 0), timeout (the wait ran out and the run was
#                stopped), unreachable (the push or the start failed), noresult (no `prove exit` line came
#                back), setup (the bundle could not be made)
#   machine      the build machine
#   run          the build machine's run id (empty when none was named)
#   prove_exit   prove's exit on the build machine (empty unless status is ok or failed)
#   reason       one line of plain words, for the report
# --log FILE is the caller's log, which the dispatcher calls append to.
#
# Exit: 0 status ok, 1 failed, 4 timeout, 3 anything else (the suite did not run to an answer), 2 a bad argument.
# Overridable: LAZYSITE_DISPATCHER_DIR, or LAZYSITE_DISPATCHER_PUSH / _RUN / _WAIT (the three
# commands), LAZYSITE_INTEGRATION_TENANT, _MACHINE, _WAIT_SECS (one wait, default 300),
# _PAUSE (seconds between waits, default 5). _STAGE (where the bundle is made;
# tools/handoff.sh gives each worktree its own, SM1550).
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)

refuse() {
  echo "integration-suite-remote: $1" >&2
  exit 2
}

REF=""
RESULT_FILE=""
OUT_LOG=""
LOG=""
MAX_SECS=10800
JOBS=4
TIER=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ref | --result | --out-log | --log | --max-secs | --jobs | --tier)
      [ $# -ge 2 ] || refuse "$1 needs a value"
      case "$1" in
        --ref) REF=$2 ;;
        --result) RESULT_FILE=$2 ;;
        --out-log) OUT_LOG=$2 ;;
        --log) LOG=$2 ;;
        --max-secs) MAX_SECS=$2 ;;
        --jobs) JOBS=$2 ;;
        --tier) TIER=$2 ;;
      esac
      shift 2
      ;;
    -h | --help)
      sed -n '2,/^set -uo/{/^set -uo/!p;}' "$0" | sed 's/^# \?//'
      exit 0
      ;;
    *) refuse "unknown argument '$1' (see --help)" ;;
  esac
done
[ -n "$REF" ] && [ -n "$RESULT_FILE" ] && [ -n "$OUT_LOG" ] && [ -n "$LOG" ] || refuse "--ref, --result, --out-log and --log are all needed"
case "$TIER" in "" | monthly) ;; *) refuse "--tier is monthly, or leave it out for the whole suite" ;; esac
case "$MAX_SECS$JOBS" in '' | *[!0-9]*) refuse "--max-secs and --jobs want whole numbers" ;; esac

COMMON=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || refuse "$ROOT is not in a git repository"
STATE=$(dirname "$COMMON")
STAGE=${LAZYSITE_INTEGRATION_STAGE:-"$STATE/tmp/integration-remote"}
WAIT_SECS=${LAZYSITE_INTEGRATION_WAIT_SECS:-300}
PAUSE=${LAZYSITE_INTEGRATION_PAUSE:-5}
MAX_WAITS=$((MAX_SECS / WAIT_SECS))
[ "$MAX_WAITS" -ge 1 ] || MAX_WAITS=1
mkdir -p "$STAGE" "$(dirname "$RESULT_FILE")" "$(dirname "$OUT_LOG")"
: >"$OUT_LOG"
rm -f "$RESULT_FILE"

say() { echo "$(date '+%F %T') integration-suite-remote: $*" >>"$LOG"; }

# shellcheck source=tools/remote-build-lib.sh
. "$ROOT/tools/remote-build-lib.sh"
remote_init "${LAZYSITE_INTEGRATION_TENANT:-lazysite}" "${LAZYSITE_INTEGRATION_MACHINE:-aidev-ctr-1}"
remote_heavy

ID=""
PROVE_RC=""
# done_with STATUS EXIT REASON: the result file, last, and the exit.
done_with() {
  {
    echo "status=$1"
    echo "machine=$MACHINE"
    echo "run=$ID"
    echo "prove_exit=$PROVE_RC"
    echo "reason=$3"
  } >"$RESULT_FILE.part"
  mv "$RESULT_FILE.part" "$RESULT_FILE"
  say "$3"
  exit "$2"
}

SHA=$(git -C "$STATE" rev-parse --verify --quiet "refs/heads/$REF^{commit}") || done_with setup 3 "no branch $REF to run"
SHA12=${SHA:0:12}
ARCHIVE="integration-$SHA12.tar.gz"
rm -rf "$STAGE/bundle"
mkdir -p "$STAGE/bundle"
rm -f "$STAGE"/integration-*.tar.gz

say "$REF at $SHA12, ${TIER:-whole} suite on $MACHINE (build-run $ARCHIVE $REF $JOBS${TIER:+ $TIER}, wait at most $((WAIT_SECS * MAX_WAITS)) s)"

REFS=()
if git -C "$STATE" rev-parse --verify --quiet refs/heads/main >/dev/null; then REFS+=(refs/heads/main); fi
REFS+=("refs/heads/$REF")
"${HEAVY[@]}" git -C "$STATE" bundle create -q "$STAGE/bundle/integration.bundle" "${REFS[@]}" --tags >>"$LOG" 2>&1 \
  || done_with setup 3 "git bundle of $REF failed; the suite did NOT run (not on this machine either)"
"${HEAVY[@]}" tar -C "$STAGE/bundle" -czf "$STAGE/$ARCHIVE" integration.bundle \
  || done_with setup 3 "tar of the bundle failed; the suite did NOT run (not on this machine either)"

remote_push "$STAGE/$ARCHIVE" "$ARCHIVE" \
  || done_with unreachable 3 "the build machine $MACHINE could not be reached: the push of $ARCHIVE failed (exit $PRC); the suite did NOT run, here or there"
remote_start build-run "$ARCHIVE" "$REF" "$JOBS" ${TIER:+"$TIER"} \
  || done_with unreachable 3 "the build machine $MACHINE could not be reached: build-run did not name a request id; the suite did NOT run, here or there"
say "build-run started, request $REQ"

WRC=0
remote_wait "$REQ" "$WAIT_SECS" "$MAX_WAITS" "$PAUSE" || WRC=$?
[ "$WRC" != 2 ] || done_with waiter 4 "$WAIT_FAULT; the state of request $REQ on $MACHINE is not known"
[ "$WRC" = 0 ] || done_with timeout 4 "the suite was still running on $MACHINE after $((WAIT_SECS * MAX_WAITS)) s; asked it to stop request $REQ"

echo "$RESULT" | grep -v -e '^Wide character' | tail -n 40 >>"$LOG"
PROVE_RC=$(echo "$RESULT" | sed -n 's/^prove exit \([0-9][0-9]*\).*/\1/p' | head -n 1)
ID=$(echo "$RESULT" | sed -n 's/^run: \([0-9]\{8\}T[0-9]\{6\}Z-[0-9a-f]*\).*/\1/p' | head -n 1)
TOTAL=$(echo "$RESULT" | sed -n 's/^log: \([0-9][0-9]*\) lines.*/\1/p' | head -n 1)
if [ -z "$PROVE_RC" ]; then
  done_with noresult 3 "no 'prove exit' line came back from $MACHINE for request $REQ; the suite did NOT run to an answer"
fi
remote_fetch_log "$ID" "${TOTAL:-0}" "$OUT_LOG"
if [ "$PROVE_RC" = 0 ]; then
  done_with ok 0 "the whole suite passed on $MACHINE (run ${ID:-unnamed})"
fi
done_with failed 1 "the whole suite failed on $MACHINE (prove exit $PROVE_RC, run ${ID:-unnamed})"
