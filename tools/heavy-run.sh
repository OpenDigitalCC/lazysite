#!/bin/bash
# tools/heavy-run.sh - run ONE heavy command inside the shared dev VM's limits (n983).
#
#   bash tools/heavy-run.sh [--limit TIME] COMMAND [ARGS...]
#
# For callers that cannot source tools/heavy-lock.sh (Perl, make): execs COMMAND under
# `timeout` (TIME, default LAZYSITE_HEAVY_LIMIT or 3h), `nice -n 19`, `ionice -c3` and
# `taskset -c $LAZYSITE_SUITE_CPUS` (default 0,1; empty: no pin). It sets no job count and
# takes no lock: the caller passes -j"$(heavy_jobs)" or its own -j2, and holds the lock.
set -uo pipefail
LIMIT=${LAZYSITE_HEAVY_LIMIT:-3h}
if [ "${1:-}" = "--limit" ]; then
    LIMIT=${2:-}
    shift
    [ $# -gt 0 ] && shift
fi
if [ $# -eq 0 ] || [ -z "$LIMIT" ]; then
    echo "usage: tools/heavy-run.sh [--limit TIME] COMMAND [ARGS...]" >&2
    exit 2
fi
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tools/heavy-lock.sh
. "$HERE/heavy-lock.sh"
heavy_limits "$LIMIT"
# n984: a prove run gives every test file its own time limit (tools/test-file-limit.sh).
if [ "$1" = prove ]; then
    shift
    # `--exec` stops prove passing its -I DIR to the test file; hand each one to the wrapper as an
    # absolute -I in HARNESS_PERL_SWITCHES instead (tools/test-file-limit.sh).
    prev=""
    for a in "$@"; do
        d=""
        if [ "$prev" = -I ]; then
            d=$a
        else
            case "$a" in -I?*) d=${a#-I} ;; esac
        fi
        prev=$a
        if [ -n "$d" ]; then
            case "$d" in /*) ;; *) d="$PWD/$d" ;; esac
            export HARNESS_PERL_SWITCHES="${HARNESS_PERL_SWITCHES:+$HARNESS_PERL_SWITCHES }-I$d"
        fi
    done
    # shellcheck disable=SC2086  # HEAVY_PROVE_EXEC is a list of words
    set -- prove $HEAVY_PROVE_EXEC "$@"
fi
# shellcheck disable=SC2086  # HEAVY_RUN is a list of words (tools/heavy-lock.sh)
exec $HEAVY_RUN "$@"
