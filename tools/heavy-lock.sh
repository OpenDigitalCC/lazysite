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
#                          $HEAVY_RUN prove $HEAVY_PROVE_EXEC -lr -j"$JOBS" t/
#                      and HEAVY_PROVE_EXEC, `--exec <tools>/test-file-limit.sh`: the per-file limit
#                      (LAZYSITE_TEST_FILE_LIMIT, default 900 s) every prove run is given.
#                      HEAVY_PROVE_RECORD (SM1548), `--formatter TestHistory`, goes after it in the whole-suite
#                      runners only: it records each file's result and time (tools/test-history.pl).
#   heavy_shared       true on a shared host, where the two-core defaults apply. The host is
#                      shared when LAZYSITE_HOST_SHARED is 1, or, with it unset, when the short
#                      hostname is one of LAZYSITE_SHARED_HOSTS (default: ai-dev). Elsewhere (an
#                      HPS build machine or lab VM: resources of its own) the job count defaults
#                      to the CPU count and there is no pin; nice and the timeout still apply.
heavy_shared() {
    case "${LAZYSITE_HOST_SHARED:-}" in
        1) return 0 ;;
        0) return 1 ;;
    esac
    local h
    h=$(hostname -s 2>/dev/null || hostname)
    case " ${LAZYSITE_SHARED_HOSTS:-ai-dev} " in
        *" $h "*) return 0 ;;
    esac
    return 1
}
heavy_jobs() {
    local d=2
    heavy_shared || d=$(nproc 2>/dev/null || echo 4)
    local j=${LAZYSITE_SUITE_JOBS:-$d}
    case "$j" in
        '' | *[!0-9]* | 0)
            echo "heavy: LAZYSITE_SUITE_JOBS must be a positive number, not '$j'" >&2
            return 2
            ;;
    esac
    echo "$j"
}
# n984: the directory this file sits in, found once when it is sourced (cwd may change later). Bash
# has BASH_SOURCE; POSIX sh (tools/coverage.sh runs under it) has only $0, the script that sources
# this file, which sits beside it.
_HEAVY_LOCK_DIR=$(cd "$(dirname "${BASH_SOURCE:-$0}")" && pwd)
heavy_limits() {
    local d=0,1
    heavy_shared || d=''
    local cpus=${LAZYSITE_SUITE_CPUS-$d}
    HEAVY_RUN=""
    [ -n "${1:-}" ] && HEAVY_RUN="timeout --kill-after=60 $1"
    command -v nice >/dev/null 2>&1 && HEAVY_RUN="$HEAVY_RUN nice -n 19"
    command -v ionice >/dev/null 2>&1 && HEAVY_RUN="$HEAVY_RUN ionice -c3"
    if [ -n "$cpus" ] && command -v taskset >/dev/null 2>&1 && taskset -c "$cpus" true 2>/dev/null; then
        HEAVY_RUN="$HEAVY_RUN taskset -c $cpus"
    fi
    # n984: every test file runs under its own limit (tools/test-file-limit.sh), so one hung file
    # is a failure that names it and not a lost night (18 November: 5 h). A runner passes this to
    # prove, unquoted: `$HEAVY_RUN prove $HEAVY_PROVE_EXEC -lr -j"$JOBS" t/`.
    # LAZYSITE_TEST_FILE_LIMIT (seconds, default 900; 3600 under Devel::Cover) overrides it.
    HEAVY_PROVE_EXEC="--exec $_HEAVY_LOCK_DIR/test-file-limit.sh"
    # SM1548: a WHOLE-SUITE runner also gives prove `$HEAVY_PROVE_RECORD`, `--formatter TestHistory`: one
    # row per test file (run kind, host, commit, file, result, tests, seconds) in the test history,
    # tmp/test-history/ of the main checkout (LAZYSITE_TEST_HISTORY overrides; empty or "off" records
    # nothing). prove loads the formatter before it reads -I, so tools/lib goes on PERL5LIB.
    local tools th common
    tools=$_HEAVY_LOCK_DIR
    # The history is an observation, never a gate: where the formatter is missing beside this script or
    # does not load (a scratch tree that copied only some tools), the run goes ahead without recording
    # and says so in ONE line on stderr. Every test still runs.
    HEAVY_PROVE_RECORD=""
    if [ ! -f "$tools/lib/TestHistory.pm" ]; then
        echo "heavy: test history recording is off: $tools/lib/TestHistory.pm is missing (every test still runs)" >&2
    elif ! perl -I"$tools/lib" -e 'require TestHistory; 1' >/dev/null 2>&1; then
        echo "heavy: test history recording is off: $tools/lib/TestHistory.pm does not load (every test still runs)" >&2
    else
        HEAVY_PROVE_RECORD="--formatter TestHistory"
        case ":${PERL5LIB:-}:" in
            *":$tools/lib:"*) ;;
            *) export PERL5LIB="$tools/lib${PERL5LIB:+:$PERL5LIB}" ;;
        esac
    fi
    if [ -n "$HEAVY_PROVE_RECORD" ] && [ -z "${LAZYSITE_TEST_HISTORY+x}" ]; then
        common=$(git -C "$tools" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
        th=""
        [ -n "$common" ] && th="$(dirname "$common")/tmp/test-history"
        export LAZYSITE_TEST_HISTORY="$th"
    fi
    return 0
}
