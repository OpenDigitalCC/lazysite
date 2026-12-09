#!/usr/bin/env bash
# tools/soak.sh - the load and soak tier (SM1555): drives a real install (the pool, the front door
# and nginx) for a bounded time with concurrent requests while it TERMs a worker, restarts the pool
# and lets a request time out, and counts lost or wrong answers and leaked processes.
#
#   tools/soak.sh [--seconds N] [--concurrency N] [--seed N] [--log FILE]   the real soak
#   tools/soak.sh --dry-run [--seconds N]                                    a few seconds, one request at a time
#
# THE BUILD MACHINE ONLY. A real soak is heavy by design (20 minutes, 8 clients), and ai-dev is a
# shared dev server that overheats under load (2026-12-07), so on a shared host (tools/heavy-lock.sh
# heavy_shared: LAZYSITE_HOST_SHARED=1, or the hostname in LAZYSITE_SHARED_HOSTS, default ai-dev) this
# REFUSES, exit 2, naming why. The one mode a shared host may run is --dry-run, which forces
# concurrency 1 and at most 10 seconds, with a pause between requests: it proves the driver, not the
# install. Like tools/bench-surfaces.sh it constrains itself (nice 19, ionice, and on a shared host a
# pin to the two cores) under a timeout, and tools/soak.pl refuses to run without that.
#
# Exit 0 PASS, 1 FAIL, 2 a refusal or a set-up failure. The last line is the log line build-run's
# record-log reads (soak/soak), see docs/development.md.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tools/heavy-lock.sh
. "$here/heavy-lock.sh"

dry=0
seconds=1200
prev=''
for a in "$@"; do
    case "$a" in
        --dry-run) dry=1 ;;
        --seconds=*) seconds=${a#--seconds=} ;;
    esac
    [ "$prev" = --seconds ] && seconds=$a
    prev=$a
done

if [ "$dry" = 0 ] && heavy_shared; then
    echo "soak: refusing to run a real soak on $(hostname -s): this host is shared (LAZYSITE_HOST_SHARED=1, or the hostname is in LAZYSITE_SHARED_HOSTS, default ai-dev) and a soak is a load run. It runs on the build machine; here only --dry-run is allowed (one request at a time, at most 10 seconds)." >&2
    exit 2
fi

case "$seconds" in
    '' | *[!0-9]* | 0)
        echo "soak: --seconds must be a positive number, not '$seconds'" >&2
        exit 2
        ;;
esac

# The timeout: the run, and a margin for the set-up and the teardown.
limit=$((seconds + 600))
[ "$dry" = 1 ] && limit=180
heavy_limits "${limit}s"

if [ "$dry" = 1 ]; then
    export SOAK_CONSTRAINED=dry
else
    export SOAK_CONSTRAINED=real
fi
# shellcheck disable=SC2086
exec $HEAVY_RUN perl "$here/soak.pl" "$@"
