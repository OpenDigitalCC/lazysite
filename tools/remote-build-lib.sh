#!/bin/bash
# tools/remote-build-lib.sh - the dispatcher calls a run on the build machine is made of (n982, SM1545).
#
# SOURCE it; it defines functions and runs nothing. tools/nightly-remote.sh (the nightly suite) and
# tools/gate-remote.sh (the release gate) both use it, so the push, the asynchronous start, the
# bounded wait and the log read exist once.
#
# The caller sets, before calling:
#   LOG     a file the calls append their output to
#   say()   a function that writes one line to the caller's own log
# and calls remote_init TENANT MACHINE first. The dispatcher commands are
# LAZYSITE_DISPATCHER_PUSH / _RUN / _WAIT, or LAZYSITE_DISPATCHER_DIR holding dispatcher-push,
# dispatcher-run and dispatcher-wait. THE TESTS NAME STAND-INS; nothing here is called for real
# by a test.
#
#   remote_init TENANT MACHINE   sets PUSH RUN WAIT INBOUND ENTRY and the names it was given
#
# ENTRY is the program the machine's agent runs a build-host script through: `lazysite-run`
# on aidev-ctr-1, which is the only script the tenant's machines.conf lists for lazysite there
# (a bare `gate-run` is refused "machines.conf does not list"). remote_start and remote_fetch_log
# put it before the script's name. LAZYSITE_REMOTE_ENTRY overrides it; an empty value calls the
# script by its own name, as the old build machine did. dispatcher-wait takes a request id and
# needs no entry.
#   remote_heavy                 sets HEAVY, the prefix of a heavy LOCAL step: nice 19 on CPUs 0,1
#   remote_push FILE NAME        pushes FILE to the machine's inbound directory as NAME; 1 on a fault
#                                (PRC holds the dispatcher's exit)
#   remote_start CMD ARGS...     runs CMD on the machine with --async; sets REQ; 1 when no request id
#   remote_wait REQ SECS MAX PAUSE
#                                waits in waits of SECS, MAX times at most, PAUSE seconds between;
#                                0 and RESULT set when it ended, 1 when it did not (the run was then
#                                asked to stop), 2 when the waiter itself failed (WAIT_FAULT says
#                                how; the run was not asked to stop, and its state is not known)
#   remote_fetch_log ID TOTAL OUT
#                                reads the machine's build-log of run ID, TOTAL lines, into OUT
# shellcheck disable=SC2034  # PUSH, RUN, WAIT, INBOUND, PRC, REQ, RESULT and WAIT_FAULT are read by the sourcing script

remote_init() {
  TENANT=$1
  MACHINE=$2
  DDIR=${LAZYSITE_DISPATCHER_DIR:-/srv/projects/hps-tenant/dispatcher}
  PUSH=${LAZYSITE_DISPATCHER_PUSH:-$DDIR/dispatcher-push}
  RUN=${LAZYSITE_DISPATCHER_RUN:-$DDIR/dispatcher-run}
  WAIT=${LAZYSITE_DISPATCHER_WAIT:-$DDIR/dispatcher-wait}
  INBOUND=/srv/docker-vol/lazysite/transfer/in
  ENTRY=()
  local entry=${LAZYSITE_REMOTE_ENTRY-lazysite-run}
  [ -z "$entry" ] || ENTRY=("$entry")
}

# The heavy local steps run at nice 19 on CPUs 0,1 (W-2).
remote_heavy() {
  HEAVY=()
  command -v nice >/dev/null 2>&1 && HEAVY+=(nice -n 19)
  if command -v taskset >/dev/null 2>&1 && taskset -c 0,1 true 2>/dev/null; then
    HEAVY+=(taskset -c 0,1)
  fi
  return 0
}

remote_push() {
  local out
  out=$("$PUSH" "$TENANT" "$MACHINE" "$1" "$INBOUND/$2" 7450 1800 2>&1 </dev/null)
  PRC=$?
  echo "$out" | grep -E 'Sent|Recvd|SHA-256|Error|in use' >>"$LOG"
  if [ "$PRC" != 0 ] || echo "$out" | grep -qE 'Error|in use'; then
    return 1
  fi
  return 0
}

remote_start() {
  local out
  out=$("$RUN" --async "$TENANT" "$MACHINE" "${ENTRY[@]}" "$@" 2>&1 </dev/null)
  echo "$out" >>"$LOG"
  REQ=$(echo "$out" | grep -oE 'req[: ]+[0-9a-f]{8,64}' | grep -oE '[0-9a-f]{8,64}$' | head -n 1)
  [ -n "$REQ" ] || REQ=$(echo "$out" | grep -oE '\b[0-9a-f]{16}\b' | head -n 1)
  [ -n "$REQ" ]
}

# MAX waits of SECS, a pause between them (W-5), no more.
#
# The waiter's own answer decides (SM1585), never a word in the run's output. dispatcher-wait hands
# on ctrl-exec's `ced wait`, which prints a header `Request REQ  (script: S)  [COMPLETE|PENDING]`
# and exits 0 when the run ended and every host passed, 1 when it ended and a host failed, 2 when
# it is still pending. dispatcher-wait's own refusals, an unknown request and a failed docker exec
# exit 1 or another code with no such header. So: COMPLETE with 0 or 1 is the run's end, PENDING
# with 2 is a wait to repeat, and anything else is the waiter failing.
remote_wait() {
  local req=$1 secs=$2 max=$3 pause=$4 n=0 out rc state
  RESULT=''
  WAIT_FAULT=''
  while [ "$n" -lt "$max" ]; do
    n=$((n + 1))
    rc=0
    out=$("$WAIT" "$TENANT" "$MACHINE" wait "$req" "$secs" 2>&1 </dev/null) || rc=$?
    state=$(printf '%s\n' "$out" | sed -n "s/^Request $req  (script: .*)  \[\(COMPLETE\|PENDING\)\]\$/\1/p" | head -n 1)
    case "$rc:$state" in
      0:COMPLETE | 1:COMPLETE)
        RESULT=$out
        return 0
        ;;
      2:PENDING) ;;
      *)
        printf '%s\n' "$out" >>"$LOG"
        WAIT_FAULT="the waiter failed (dispatcher-wait exit $rc, ${state:-no} request header): $(printf '%s\n' "$out" | grep -v '^[[:space:]]*$' | tail -n 1)"
        return 2
        ;;
    esac
    [ "$pause" = 0 ] || sleep "$pause"
  done
  "$WAIT" "$TENANT" "$MACHINE" stop "$req" >>"$LOG" 2>&1 </dev/null
  return 1
}

# The build machine's log, read back with build-log in chunks of 1000 lines (at most 40 chunks).
remote_fetch_log() {
  local id=$1 total=$2 out=$3 start=1 chunks=0
  : >"$out"
  if [ -n "$id" ] && [ "${total:-0}" -gt 0 ]; then
    while [ "$start" -le "$total" ] && [ "$chunks" -lt 40 ]; do
      "$RUN" "$TENANT" "$MACHINE" "${ENTRY[@]}" build-log "$id" "$start" 1000 2>&1 </dev/null |
        grep -v -e '^==> ' -e '^Wide character' >>"$out"
      start=$((start + 1000))
      chunks=$((chunks + 1))
      [ "${PAUSE:-5}" = 0 ] || sleep 1
    done
  fi
  return 0
}
