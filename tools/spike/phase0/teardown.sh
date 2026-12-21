#!/bin/bash
# Phase 0 isolation spike, step 3: remove everything setup.sh made (units, users,
# the fake site, the package tree, state and run directories). Run as root on
# the lab VM. Idempotent: running it twice, or with nothing set up, is fine.
# The results directory is not touched.
set -u

# shellcheck source=common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

if [ "${1:-}" = "--self-test" ]; then
    p0_self_test
    exit $?
fi

mkdir -p "$P0_RESULTS" 2>/dev/null
P0_LOGFILE="$P0_RESULTS/spike-teardown.log"
export P0_LOGFILE
: >"$P0_LOGFILE"
p0_require_root
p0_teardown
left=0
for p in "$P0_ROOT" "$P0_PKG" "$P0_STATE" "$P0_ETC" "$P0_SOCKDIR"; do
    if [ -e "$p" ]; then
        p0_log "teardown: LEFT $p"
        left=1
    fi
done
for u in "$P0_SITE_USER" "$P0_OTHER_USER" "$P0_GIT_USER" "lazysite-mod-$P0_SITE--p0b"; do
    if id -u "$u" >/dev/null 2>&1; then
        p0_log "teardown: LEFT user $u"
        left=1
    fi
    if getent group "$u" >/dev/null 2>&1; then
        p0_log "teardown: LEFT group $u"
        left=1
    fi
done
for f in "$P0_UNITDIR"/lazysite-mod-"$P0_SITE"--* "$P0_UNITDIR"/lazysite-modworkers-"$P0_SITE".* "$P0_UNITDIR/lazysite@$P0_SITE.service" "$P0_UNITDIR/p0spike-net.service"; do
    if [ -e "$f" ]; then
        p0_log "teardown: LEFT $f"
        left=1
    fi
done
if [ "$left" = 0 ]; then
    p0_log "teardown: nothing of the spike remains"
fi
exit "$left"
