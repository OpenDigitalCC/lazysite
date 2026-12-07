#!/usr/bin/env bash
# SM1083: ONE heavy lock. Source this and call: heavy_lock ROOT WHO wait|nowait
# Taken by the release gate, coverage.sh run alone and tools/suite.sh, so two
# heavy jobs never overlap. The lock lives under the git COMMON dir (shared by
# the main checkout and every worktree); a holder writes who it is beside it.
# A nested heavy job (the gate's own coverage stage) sees LAZYSITE_HEAVY_HELD=1
# and does not lock again. Returns 0 held, 3 busy (nowait), 2 cannot lock.
heavy_lock_path() {
    if [ -n "${LAZYSITE_HEAVY_LOCK:-}" ]; then
        echo "$LAZYSITE_HEAVY_LOCK"
        return 0
    fi
    local c
    c=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || c="$1/.git"
    echo "$c/lazysite-heavy.lock"
}
heavy_lock() {
    [ "${LAZYSITE_HEAVY_HELD:-}" = 1 ] && return 0
    local lock note
    lock=$(heavy_lock_path "$1")
    note="$lock.holder"
    exec 7>>"$lock" || return 2
    if ! flock -n 7; then
        echo "heavy: $2 finds the heavy lock held by: $(cat "$note" 2>/dev/null || echo unknown)" >&2
        [ "${3:-wait}" = nowait ] && return 3
        echo "heavy: $2 waiting for it." >&2
        flock 7 || return 2
    fi
    printf '%s (pid %s, since %s)\n' "$2" "$$" "$(date '+%F %T')" >"$note"
    export LAZYSITE_HEAVY_HELD=1
    return 0
}

# n983 (home-tech W-2 to W-5, 2026-12-07): the limits EVERY heavy run keeps on the shared
# dev VM, in one place. The VM wedged at 100% CPU under a `prove -j8`; so a run is at most
# two jobs, at nice 19, pinned to CPUs 0,1, under a timeout - and one at a time (heavy_lock).
#
#   heavy_jobs         prints the job count: LAZYSITE_SUITE_JOBS, default 2. Returns 2 (and
#                      says why) for a value that is not a positive number.
#   heavy_limits [T]   sets HEAVY_RUN, a string of words (POSIX sh sources this file too, so it
#                      is no array): `timeout --kill-after=60 T nice -n 19 ionice -c3 taskset
#                      -c CPUS`, each part left out where the tool is missing or cannot work
#                      (no T: no timeout). CPUS is LAZYSITE_SUITE_CPUS, default 0,1; set but
#                      empty means no pin (a machine of its own). Run a heavy command UNQUOTED
#                      so it splits (shellcheck SC2086 is disabled on that line):
#                          $HEAVY_RUN prove -lr -j"$JOBS" t/
heavy_jobs() {
    local j=${LAZYSITE_SUITE_JOBS:-2}
    case "$j" in
        '' | *[!0-9]* | 0)
            echo "heavy: LAZYSITE_SUITE_JOBS must be a positive number, not '$j'" >&2
            return 2
            ;;
    esac
    echo "$j"
}
heavy_limits() {
    local cpus=${LAZYSITE_SUITE_CPUS-0,1}
    HEAVY_RUN=""
    [ -n "${1:-}" ] && HEAVY_RUN="timeout --kill-after=60 $1"
    command -v nice >/dev/null 2>&1 && HEAVY_RUN="$HEAVY_RUN nice -n 19"
    command -v ionice >/dev/null 2>&1 && HEAVY_RUN="$HEAVY_RUN ionice -c3"
    if [ -n "$cpus" ] && command -v taskset >/dev/null 2>&1 && taskset -c "$cpus" true 2>/dev/null; then
        HEAVY_RUN="$HEAVY_RUN taskset -c $cpus"
    fi
    return 0
}
