#!/bin/bash
# tools/bench/phase0/run.sh - the phase-0 measurements of the refactor plan
# (docs/plans/refactor/spec/MIGRATION.md, phase 0 item 2). Read README.md beside this file first.
#
#   tools/bench/phase0/run.sh [--out DIR] [--work DIR] [--n N] [--keep] [--items LIST] [--self-test]
#
# Run it as an ordinary user, on a quiet lab VM, from a checkout of the commit to measure. It
# installs that checkout with install.pl into a scratch site under --work (default: a new
# directory under /var/tmp, on a disk filesystem; /tmp may be RAM and would spoil the deny-set
# item), measures, writes DIR/results.jsonl and DIR/results.tsv (default DIR ./p0-results.STAMP),
# prints a table, and removes the scratch site unless --keep. It runs itself at nice 19.
# No item needs root; there is no root step to skip. The whole run is bounded at under 30
# minutes (each stage has a timeout) on 4 vCPUs. It makes no network access.
#
#   --n N         requests per surface (default 30); 100 or more for a figure to quote
#   --items LIST  comma list from: surfaces today mech calib (default all four)
#   --self-test   parse arguments, compile every helper, stage the checkout and ask install.pl
#                 for its plan with --dry-run, run each helper's own self-test (one pass of each
#                 mechanism, no timing kept, nothing written to a results file); exit 0 if all ran
set -euo pipefail

if [ -z "${P0_NICED:-}" ]; then
    export P0_NICED=1
    if command -v ionice >/dev/null 2>&1; then
        exec nice -n 19 ionice -c3 "$0" "$@"
    fi
    exec nice -n 19 "$0" "$@"
fi

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
stamp=$(date -u +%Y%m%dT%H%M%SZ)

out=""
work=""
n=30
keep=0
items="surfaces,today,mech,calib"
selftest=0
while [ $# -gt 0 ]; do
    case "$1" in
        --out) out="$2"; shift 2 ;;
        --work) work="$2"; shift 2 ;;
        --n) n="$2"; shift 2 ;;
        --keep) keep=1; shift ;;
        --items) items="$2"; shift 2 ;;
        --self-test) selftest=1; shift ;;
        -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
        *) echo "run.sh: unknown argument: $1" >&2; exit 2 ;;
    esac
done

if [ "$(id -u)" = "0" ]; then
    echo "run.sh: run as an ordinary user, not root (the installer's ownership steps and the pool's privilege drop would change what is measured)" >&2
    exit 2
fi
for f in install.pl tools/build-manifest.pl tools/lib/InstallRig.pm "tools/bench/phase0/p0-mech.pl"; do
    if [ ! -f "$root/$f" ]; then
        echo "run.sh: $root/$f is missing; this is not a complete lazysite checkout" >&2
        exit 2
    fi
done

export P0_VERSION
P0_VERSION=$(tr -d '[:space:]' < "$root/VERSION" 2>/dev/null || echo unknown)
export P0_COMMIT=unknown
if [ -e "$root/.git" ] && command -v git >/dev/null 2>&1; then
    P0_COMMIT=$(git -C "$root" rev-parse HEAD 2>/dev/null || echo unknown)
fi

if [ "$selftest" = "1" ]; then
    tmpbase="${TMPDIR:-/var/tmp}"
    work=$(mktemp -d "$tmpbase/lazysite-p0-selftest.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    echo "self-test: arguments ok (n=$n items=$items), root $root"
    for f in lib/P0.pm lib/P0Rss.pm lib/P0Site.pm p0-calib.pl p0-install.pl p0-surfaces.pl p0-today.pl p0-mech.pl p0-summary.pl; do
        perl -I"$here/lib" -I"$root/lib" -I"$root/tools/lib" -c "$here/$f" 2>&1 | sed "s|^|compile $f: |"
    done
    perl "$here/p0-install.pl" --root "$root" --work "$work" --dry-run
    perl "$here/p0-surfaces.pl" --self-test
    perl "$here/p0-today.pl" --self-test
    perl "$here/p0-calib.pl" --self-test
    perl "$here/p0-mech.pl" --root "$root" --scratch "$work/mech" --self-test
    perl "$here/p0-summary.pl" --self-test
    echo "SELF-TEST OK"
    exit 0
fi

[ -n "$out" ] || out="$PWD/p0-results.$stamp"
if [ -z "$work" ]; then
    work=$(mktemp -d "/var/tmp/lazysite-p0.XXXXXX")
else
    mkdir -p "$work"
fi
mkdir -p "$out"
out=$(cd "$out" && pwd)
work=$(cd "$work" && pwd)
export P0_FSTYPE
P0_FSTYPE=$(stat -f -c %T "$work" 2>/dev/null || echo unknown)
echo "phase-0 run $stamp: commit $P0_COMMIT version $P0_VERSION; work $work ($P0_FSTYPE); results $out"
case "$P0_FSTYPE" in
    tmpfs|ramfs) echo "run.sh: WARNING $work is on $P0_FSTYPE; the deny-set stat at 100,000 files is not an ext4 figure there" >&2 ;;
esac

cleanup() {
    if [ "$keep" = "0" ]; then
        rm -rf "$work"
    else
        echo "kept the scratch site: $work"
    fi
}
trap cleanup EXIT

fail_row() {
    perl -I"$here/lib" -MP0 -e 'P0::init(out => $ARGV[0]); P0::status_row($ARGV[1], "failed", $ARGV[2])' "$out" "$1" "$2"
}

has() { case ",$items," in *",$1,"*) return 0 ;; *) return 1 ;; esac; }

# 1. install (bounded: 3 minutes)
if ! timeout 180 perl "$here/p0-install.pl" --root "$root" --work "$work"; then
    fail_row install "p0-install.pl failed or timed out; nothing was measured on an installed site"
    echo "run.sh: the install failed; see above" >&2
    installed=0
else
    installed=1
fi

# 2. the installed site's surfaces and the pooled hit (10 minutes)
if has surfaces; then
    if [ "$installed" = "1" ]; then
        timeout 600 perl "$here/p0-surfaces.pl" --env "$work/env.json" --out "$out" --n "$n" || fail_row surfaces "p0-surfaces.pl failed or timed out (exit $?)"
    else
        fail_row surfaces "skipped: the install failed"
    fi
fi

# 3. today's hook mechanism, JSON and the history commit (5 minutes)
if has today; then
    if [ "$installed" = "1" ]; then
        timeout 300 perl "$here/p0-today.pl" --env "$work/env.json" --out "$out" || fail_row today "p0-today.pl failed or timed out (exit $?)"
    else
        fail_row today "skipped: the install failed"
    fi
fi

# 3b. the calibration against the repo's own benchmarks, with and without extensions (7 minutes)
if has calib; then
    if [ "$installed" = "1" ]; then
        timeout 420 perl "$here/p0-calib.pl" --env "$work/env.json" --out "$out" --n 20 || fail_row calib "p0-calib.pl failed or timed out (exit $?)"
    else
        fail_row calib "skipped: the install failed"
    fi
fi

# 4. the mechanisms alone (5 minutes); the deny-set needs about 0.5 GB of disk for 111,000 small files
if has mech; then
    mech_items="clock,ualarm,counters,dispatch,breaker,rate,tripwire,differential,optree,denyset,needs"
    avail_kb=$(df -Pk "$work" | awk 'NR==2{print $4}')
    if [ "${avail_kb:-0}" -lt 1048576 ]; then
        mech_items="clock,ualarm,counters,dispatch,breaker,rate,tripwire,differential,optree,needs"
        fail_row denyset "skipped: under 1 GB free in $work"
    fi
    timeout 300 perl "$here/p0-mech.pl" --root "$root" --scratch "$work/mech" --out "$out" --items "$mech_items" || fail_row mech "p0-mech.pl failed or timed out (exit $?)"
fi

perl "$here/p0-summary.pl" --out "$out"
echo "results: $out/results.jsonl and $out/results.tsv"
