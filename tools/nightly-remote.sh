#!/bin/bash
# tools/nightly-remote.sh - the nightly whole suite, run on the build machine (n982).
#
#   bash tools/nightly-remote.sh
#
# On 2026-12-07 the shared dev VM wedged at 100% CPU after tools/overnight.sh had run
# the whole suite on it, unwatched, from 00:30 to 02:05. The owner ruled that the
# nightly runs on the build machine (home-tech rules W-2 to W-5). This script runs
# on the dev VM and does only light work there:
#
#   1. bundles `main` with the tags (`git bundle`, `tar`, both at nice 19 on CPUs
#      0,1), pushes the archive with dispatcher-push;
#   2. starts `build-run ARCHIVE main 4` on the build machine with
#      dispatcher-run --async (4 jobs: the build machine's own cores);
#   3. waits for it with dispatcher-wait, in waits of 300 s, for 3 hours at most
#      (then it stops the run and reports exit 124);
#   4. writes the summary to tmp/nightly/DATE.log in the main checkout. THE LAST
#      LINE IS `DATE TIME nightly: prove exit N`, which tools/overnight.sh reads.
#      N is prove's exit on the build machine; 98 when no result came back, 124
#      when the wait ran out. On a failure it reads the build machine's log with
#      build-log and writes the failing files and their first failed assertions
#      (tools/failure-digest.pl) to the log and, as the local nightly did, to
#      DATE-nightly-suite-failed-on-SHA.md in the inbox ($LAZYSITE_NIGHTLY_INBOX).
#      SM1548: it reads that log after EVERY run, a pass too, and records one row per test
#      file in the test history (tools/test-history.pl record-log; tmp/test-history/).
#
# The newest 14 logs are kept. Exit: 0 when the suite passed, 1 when it did not,
# 2 on a setup fault.
#
# Overridable: LAZYSITE_DISPATCHER_DIR, or LAZYSITE_DISPATCHER_PUSH / _RUN / _WAIT
# (the three commands), LAZYSITE_NIGHTLY_TENANT, LAZYSITE_NIGHTLY_MACHINE,
# LAZYSITE_NIGHTLY_WAIT_SECS (one wait, default 300), LAZYSITE_NIGHTLY_MAX_WAITS
# (default 36, so 3 h), LAZYSITE_NIGHTLY_PAUSE (seconds between waits, default 5).
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
COMMON=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir) || {
  echo "nightly-remote: $ROOT is not in a git repository" >&2
  exit 2
}
STATE=$(dirname "$COMMON")
DAY=$(date +%F)
DIR="$STATE/tmp/nightly"
LOG="$DIR/$DAY.log"
STAGE="$STATE/tmp/nightly-remote"
INBOX=${LAZYSITE_NIGHTLY_INBOX:-$STATE/inbox}
TENANT=${LAZYSITE_NIGHTLY_TENANT:-lazysite}
MACHINE=${LAZYSITE_NIGHTLY_MACHINE:-aidev-lzs-build-1}
DDIR=${LAZYSITE_DISPATCHER_DIR:-/srv/projects/hps-tenant/dispatcher}
PUSH=${LAZYSITE_DISPATCHER_PUSH:-$DDIR/dispatcher-push}
RUN=${LAZYSITE_DISPATCHER_RUN:-$DDIR/dispatcher-run}
WAIT=${LAZYSITE_DISPATCHER_WAIT:-$DDIR/dispatcher-wait}
INBOUND=/srv/docker-vol/lazysite/transfer/in
WAIT_SECS=${LAZYSITE_NIGHTLY_WAIT_SECS:-300}
MAX_WAITS=${LAZYSITE_NIGHTLY_MAX_WAITS:-36}
PAUSE=${LAZYSITE_NIGHTLY_PAUSE:-5}
JOBS=4
mkdir -p "$DIR" "$STAGE"

say() { echo "$(date '+%F %T') nightly: $*" >>"$LOG"; }

# The heavy local steps run at nice 19 on CPUs 0,1 (W-2).
HEAVY=()
command -v nice >/dev/null 2>&1 && HEAVY+=(nice -n 19)
if command -v taskset >/dev/null 2>&1 && taskset -c 0,1 true 2>/dev/null; then
  HEAVY+=(taskset -c 0,1)
fi

# finish RC: the last line of the log, the retention, and the failure report.
finish() {
  local rc=$1
  say "prove exit $rc"
  find "$DIR" -maxdepth 1 -name '????-??-??.log' | sort -r | tail -n +15 | xargs -r rm -f --
  [ "$rc" = 0 ] && exit 0
  exit 1
}

# The build machine's prove log, read back with build-log in chunks of 1000 lines into $GOT.
# Arguments: the run id, the log length. SM1548: read after EVERY run, a pass too, for the
# test history; build-run is not lazysite's, so the history is made from what it logged.
GOT="$STAGE/suite-$DAY.log"
fetch_log() {
  local id=$1 total=$2 start=1 chunks=0
  : >"$GOT"
  if [ -n "$id" ] && [ "${total:-0}" -gt 0 ]; then
    while [ "$start" -le "$total" ] && [ "$chunks" -lt 40 ]; do
      "$RUN" "$TENANT" "$MACHINE" build-log "$id" "$start" 1000 2>&1 </dev/null |
        grep -v -e '^==> ' -e '^Wide character' >>"$GOT"
      start=$((start + 1000))
      chunks=$((chunks + 1))
      [ "$PAUSE" = 0 ] || sleep 1
    done
  fi
}

# SM1548: one row per test file of that log in the test history (tools/test-history.pl), kind
# nightly, the build machine's name as host. A fault here is a line in the log, never a verdict.
record_history() {
  local sha=$1
  case "${LAZYSITE_TEST_HISTORY-unset}" in off | '') return 0 ;; esac
  [ -s "$GOT" ] || {
    say "no build log came back; nothing recorded in the test history"
    return 0
  }
  perl "$ROOT/tools/test-history.pl" --store "${LAZYSITE_TEST_HISTORY:-$STATE/tmp/test-history}" record-log \
    --kind nightly --host "$MACHINE" --commit "$sha" "$GOT" 2>&1 | sed 's/^/test-history: /' >>"$LOG"
  return 0
}

# A failure: the report goes in the log BEFORE its last line, so the last line stays
# the verdict. Arguments: the exit, the sha (the build machine's log is in $GOT).
report_failure() {
  local rc=$1 sha=$2 got="$GOT" report
  [ -f "$got" ] || : >"$got"
  {
    echo "nightly: FAILED (prove exit $rc) on main at $sha; the failing files and their first failed assertions:"
    echo "file | first failed assertion | first diagnostic | class (ENV host, TEST code)"
    perl "$ROOT/tools/failure-digest.pl" "$got"
  } >>"$LOG"
  mkdir -p "$INBOX"
  report="$INBOX/$DAY-nightly-suite-failed-on-$sha.md"
  {
    echo "# Nightly suite failed on main at $sha ($DAY)"
    echo
    echo "tools/nightly-remote.sh: prove exited $rc on $MACHINE. Log: $LOG"
    echo
    echo "file | first failed assertion | first diagnostic | class (ENV host, TEST code)"
    perl "$ROOT/tools/failure-digest.pl" "$got"
  } >"$report"
  say "FAILED - filed $report"
}

SHA=$(git -C "$STATE" rev-parse --short=12 main 2>/dev/null) || {
  say "no main branch in $STATE"
  say "prove exit 98"
  exit 2
}
ARCHIVE="nightly-$SHA.tar.gz"
rm -rf "$STAGE/bundle"
mkdir -p "$STAGE/bundle"
rm -f "$STAGE"/nightly-*.tar.gz

say "main at $SHA, suite on $MACHINE (build-run $ARCHIVE main $JOBS, wait at most $((WAIT_SECS * MAX_WAITS)) s)"

# 1. bundle, tar, push.
"${HEAVY[@]}" git -C "$STATE" bundle create -q "$STAGE/bundle/nightly.bundle" main --tags >>"$LOG" 2>&1 || {
  say "git bundle failed"
  say "prove exit 98"
  exit 2
}
"${HEAVY[@]}" tar -C "$STAGE/bundle" -czf "$STAGE/$ARCHIVE" nightly.bundle || {
  say "tar failed"
  say "prove exit 98"
  exit 2
}
OUT=$("$PUSH" "$TENANT" "$MACHINE" "$STAGE/$ARCHIVE" "$INBOUND/$ARCHIVE" 7450 1800 2>&1 </dev/null)
PRC=$?
echo "$OUT" | grep -E 'Sent|Recvd|SHA-256|Error|in use' >>"$LOG"
if [ "$PRC" != 0 ] || echo "$OUT" | grep -qE 'Error|in use'; then
  say "the push of $ARCHIVE failed (exit $PRC)"
  say "prove exit 98"
  exit 1
fi

# 2. start build-run, asynchronously.
OUT=$("$RUN" --async "$TENANT" "$MACHINE" build-run "$ARCHIVE" main "$JOBS" 2>&1 </dev/null)
echo "$OUT" >>"$LOG"
REQ=$(echo "$OUT" | grep -oE 'req[: ]+[0-9a-f]{8,64}' | grep -oE '[0-9a-f]{8,64}$' | head -n 1)
[ -n "$REQ" ] || REQ=$(echo "$OUT" | grep -oE '\b[0-9a-f]{16}\b' | head -n 1)
if [ -z "$REQ" ]; then
  say "build-run did not name a request id"
  say "prove exit 98"
  exit 1
fi
say "build-run started, request $REQ"

# 3. wait: MAX_WAITS waits of WAIT_SECS, a pause between them (W-5), no more.
RESULT=''
DONE=0
n=0
while [ "$n" -lt "$MAX_WAITS" ]; do
  n=$((n + 1))
  OUT=$("$WAIT" "$TENANT" "$MACHINE" wait "$REQ" "$WAIT_SECS" 2>&1 </dev/null)
  if ! echo "$OUT" | grep -qiE 'running|timed out|still'; then
    RESULT=$OUT
    DONE=1
    break
  fi
  [ "$PAUSE" = 0 ] || sleep "$PAUSE"
done
if [ "$DONE" = 0 ]; then
  "$WAIT" "$TENANT" "$MACHINE" stop "$REQ" >>"$LOG" 2>&1 </dev/null
  say "STOPPED: still running after $((WAIT_SECS * MAX_WAITS)) s; asked the build machine to stop request $REQ"
  report_failure 124 "$SHA"
  finish 124
fi

# 4. the summary, from build-run's own output.
echo "$RESULT" | grep -v -e '^Wide character' | tail -n 40 >>"$LOG"
RC=$(echo "$RESULT" | sed -n 's/^prove exit \([0-9][0-9]*\).*/\1/p' | head -n 1)
ID=$(echo "$RESULT" | sed -n 's/^run: \([0-9]\{8\}T[0-9]\{6\}Z-[0-9a-f]*\).*/\1/p' | head -n 1)
TOTAL=$(echo "$RESULT" | sed -n 's/^log: \([0-9][0-9]*\) lines.*/\1/p' | head -n 1)
if [ -z "$RC" ]; then
  say "no 'prove exit' line came back for request $REQ"
  report_failure 98 "$SHA"
  finish 98
fi
fetch_log "$ID" "${TOTAL:-0}"
record_history "$SHA"
if [ "$RC" != 0 ]; then
  report_failure "$RC" "$SHA"
fi
finish "$RC"
