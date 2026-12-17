#!/bin/bash
# tools/test-remote.sh - named test files, run on the build machine (n998).
#
#   tools/test-remote.sh [--commit REF] FILE...
#
# Runs ONLY the named test files (1 to 30 paths, each t/....t) of a commit (REF defaults to main) on
# aidev-ctr-1, in lazysite's build image, with `test-files` (tools/build-host/bin). For a test that
# fails only there: one file in minutes, not a gate of two hours. This script, on ai-dev, does only
# light work:
#
#   1 bundle   `git bundle` of the commit's branch, main and the tags, and `tar` (nice 19, CPUs 0,1)
#   2 push     dispatcher-push of the archive to the build machine
#   3 start    `test-files ARCHIVE SHA FILE...` with dispatcher-run --async
#   4 wait     dispatcher-wait, in waits of 300 s, 12 at most (then the run is stopped)
#   5 result   the answer is written to tmp/test-remote/result.txt and printed
#
# THIS SCRIPT NEVER STANDS IN FOR A GATE: it writes no receipt and no suite-pass record, takes no gate
# lock here, and a pass of it is not a gate pass. The build machine refuses it while a gate runs.
# The build machine's log of the run is read with build-log (the run id is the answer's first line).
#
# Exit: the `test-files exit N` code of the answer, 1 when no such line came back or a step failed,
# 2 refused before starting.
# Overridable: LAZYSITE_DISPATCHER_DIR, or LAZYSITE_DISPATCHER_PUSH / _RUN / _WAIT (the three
# commands), LAZYSITE_TEST_REMOTE_TENANT, _MACHINE, _WAIT_SECS (default 300), _MAX_WAITS (12),
# _PAUSE (seconds between waits, 5).
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export GIT_TERMINAL_PROMPT=0

refuse() {
  local line
  for line in "$@"; do echo "test-remote: $line" >&2; done
  exit 2
}

COMMIT_REF=main
FILES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --commit | --ref)
      [ $# -ge 2 ] || refuse "$1 needs a value"
      COMMIT_REF=$2
      shift 2
      ;;
    -h | --help)
      sed -n '2,/^set -uo/{/^set -uo/!p;}' "$0" | sed 's/^# \?//'
      exit 0
      ;;
    -*) refuse "unknown flag '$1' (see --help)" ;;
    *)
      FILES+=("$1")
      shift
      ;;
  esac
done
[ "${#FILES[@]}" -ge 1 ] || refuse "name at least one test file, t/....t"
[ "${#FILES[@]}" -le 30 ] || refuse "at most 30 test files, not ${#FILES[@]}"
for f in "${FILES[@]}"; do
  if ! [[ "$f" =~ ^t/[A-Za-z0-9._/-]+\.t$ ]] || [[ "$f" =~ (^|/)\.\.(/|$) ]]; then
    refuse "not a test file path (t/....t, no ..): '$f'"
  fi
done

# The state is in the main checkout, wherever the code runs from, as gate-remote.sh has it.
COMMON=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || refuse "$ROOT is not in a git repository"
STATE=$(dirname "$COMMON")
STAGE="$STATE/tmp/test-remote"
WAIT_SECS=${LAZYSITE_TEST_REMOTE_WAIT_SECS:-300}
MAX_WAITS=${LAZYSITE_TEST_REMOTE_MAX_WAITS:-12}
PAUSE=${LAZYSITE_TEST_REMOTE_PAUSE:-5}

mkdir -p "$STAGE" || refuse "cannot make $STAGE"
LOG="$STAGE/test-remote.log"
: >"$LOG"
say() { echo "$(date '+%F %T') test-remote: $*" | tee -a "$LOG"; }
fail() {
  say "FAILED at step $1: $2"
  exit 1
}

# shellcheck source=tools/remote-build-lib.sh
. "$ROOT/tools/remote-build-lib.sh"
remote_init "${LAZYSITE_TEST_REMOTE_TENANT:-lazysite}" "${LAZYSITE_TEST_REMOTE_MACHINE:-aidev-ctr-1}"
remote_heavy

SHA=$(git -C "$STATE" rev-parse --verify --quiet "$COMMIT_REF^{commit}") || fail "0 resolve" "'$COMMIT_REF' does not name a commit in $STATE"
SHA12=${SHA:0:12}
ARCHIVE="test-$SHA12.tar.gz"
say "testing ${#FILES[@]} file(s) of $SHA12 on $MACHINE (test-files $ARCHIVE $SHA; wait at most $((WAIT_SECS * MAX_WAITS)) s)"

# 1. bundle and tar: main and the tags, and the commit's own branch when main does not hold it.
REFS=()
if git -C "$STATE" rev-parse --verify --quiet refs/heads/main >/dev/null; then REFS+=(refs/heads/main); fi
if [ "${#REFS[@]}" -eq 0 ] || ! git -C "$STATE" merge-base --is-ancestor "$SHA" refs/heads/main 2>/dev/null; then
  BR=$(git -C "$STATE" for-each-ref --contains "$SHA" --format='%(refname)' refs/heads | head -n 1)
  [ -n "$BR" ] || fail "1 bundle" "$SHA12 is on no branch, so a bundle cannot carry it; put it on a branch first"
  REFS+=("$BR")
fi
rm -rf "$STAGE/bundle"
mkdir -p "$STAGE/bundle"
rm -f "$STAGE"/test-*.tar.gz
"${HEAVY[@]}" git -C "$STATE" bundle create -q "$STAGE/bundle/test.bundle" "${REFS[@]}" --tags >>"$LOG" 2>&1 \
  || fail "1 bundle" "git bundle failed (see $LOG)"
"${HEAVY[@]}" tar -C "$STAGE/bundle" -czf "$STAGE/$ARCHIVE" test.bundle || fail "1 bundle" "tar failed"

# 2. push
remote_push "$STAGE/$ARCHIVE" "$ARCHIVE" || fail "2 push" "dispatcher-push of $ARCHIVE to $MACHINE failed (exit $PRC; see $LOG)"

# 3. start test-files asynchronously
remote_start test-files "$ARCHIVE" "$SHA" "${FILES[@]}" || fail "3 start" "test-files did not name a request id (see $LOG)"
say "test-files started, request $REQ"

# 4. wait
WRC=0
remote_wait "$REQ" "$WAIT_SECS" "$MAX_WAITS" "$PAUSE" || WRC=$?
[ "$WRC" != 2 ] || fail "4 wait" "$WAIT_FAULT; the state of request $REQ on $MACHINE is not known"
[ "$WRC" = 0 ] || fail "4 wait" "still running after $((WAIT_SECS * MAX_WAITS)) s; asked $MACHINE to stop request $REQ"

# 5. the answer
printf '%s\n' "$RESULT" >"$STAGE/result.txt"
cat "$STAGE/result.txt"
RC=$(sed -n 's/^test-files exit \([0-9][0-9]*\).*/\1/p' "$STAGE/result.txt" | head -n 1)
if [ -z "$RC" ]; then
  say "no 'test-files exit' line came back for request $REQ (see $STAGE/result.txt)"
  exit 1
fi
say "test-files exit $RC; the answer is $STAGE/result.txt"
exit "$RC"
