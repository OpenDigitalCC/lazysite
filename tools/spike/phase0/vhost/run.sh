#!/bin/bash
# tools/spike/phase0/vhost/run.sh - MIGRATION phase 0 item 5, the vhost half: does each shipped
# Apache and nginx template (and the container's nginx.conf) refuse /lazysite/ before it serves a
# file (CORE 5.15)? Read README.md beside this file first.
#
#   tools/spike/phase0/vhost/run.sh [--out DIR] [--work DIR] [--only ID,ID] [--states no-acl,acl] [--keep] [--self-test]
#
# Run it as an ordinary user (user debian on the lab VM), from a checkout of the commit to check.
# It installs a scratch site with tools/bench/phase0/p0-install.pl, plants canary files, and for each
# template renders it, starts the web server (and the pool or fcgiwrap it expects) on a loopback port
# as this user, sends the requests, records who answered, and stops everything. Results go to
# DIR/vhost-results.tsv, with logs under DIR/logs and the rendered configuration under DIR/conf
# (default DIR: $P0_RESULTS/vhost-<UTC time>). No root, no network beyond 127.0.0.1, no curl.
# The whole run ends by itself in under 5 minutes (a timeout re-executes this script) and a trap ends
# every server it started on every exit path.
#
#   --self-test   files present, bash -n, perl -c, the helper's own self-test (renders every template
#                 and classifies canned answers). Starts nothing, writes nothing outside a temporary
#                 directory it removes.
set -u

P0V_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
P0V_ROOT="$(cd "$P0V_HERE/../../../.." && pwd)"
P0V_MAX_SECONDS=270
P0V_WORK=""
P0V_KEEP=0

p0v_log() {
    printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2
}

# The self-test: nothing is started.
p0v_self_test() {
    local rc=0 f
    for f in run.sh vhost-check.pl P0Trace.pm README.md; do
        if [ ! -f "$P0V_HERE/$f" ]; then
            printf 'MISSING %s\n' "$f"
            rc=1
        fi
    done
    for f in tools/bench/phase0/p0-install.pl tools/lib/InstallRig.pm tools/build-manifest.pl install.pl; do
        if [ ! -f "$P0V_ROOT/$f" ]; then
            printf 'MISSING %s\n' "$f"
            rc=1
        fi
    done
    for f in installers/apache/vhost-cgi.conf.example installers/apache/vhost-fcgi.conf.example installers/apache/vhost-one-rule.conf.example installers/apache/vhost-one-rule-pool.conf.example installers/nginx/vhost-cgi.conf.example installers/nginx/vhost-fcgi.conf.example installers/nginx/vhost-one-rule.conf.example installers/nginx/vhost-one-rule-pool.conf.example installers/docker/nginx.conf; do
        if [ ! -f "$P0V_ROOT/$f" ]; then
            printf 'MISSING template %s\n' "$f"
            rc=1
        fi
    done
    if ! bash -n "$P0V_HERE/run.sh"; then
        printf 'SYNTAX run.sh\n'
        rc=1
    fi
    if ! perl -I"$P0V_HERE" -c "$P0V_HERE/vhost-check.pl" >/dev/null 2>&1; then
        printf 'SYNTAX vhost-check.pl\n'
        rc=1
    fi
    if ! perl -I"$P0V_HERE" -c "$P0V_HERE/P0Trace.pm" >/dev/null 2>&1; then
        printf 'SYNTAX P0Trace.pm\n'
        rc=1
    fi
    if ! perl "$P0V_HERE/vhost-check.pl" --self-test; then
        printf 'FAILED vhost-check.pl --self-test\n'
        rc=1
    fi
    for f in perl diff dpkg-query; do
        if ! command -v "$f" >/dev/null 2>&1; then
            printf 'WARN %s not found here (needed on the lab VM)\n' "$f"
        fi
    done
    for f in /usr/sbin/apache2 /usr/sbin/nginx /usr/sbin/fcgiwrap; do
        if [ ! -x "$f" ]; then
            printf 'NOTE %s is not installed here (the lab VM needs apache2-bin, nginx and fcgiwrap)\n' "$f"
        fi
    done
    if [ "$rc" = 0 ]; then
        printf 'self-test ok\n'
    fi
    return "$rc"
}

# Ends what a killed run left (process groups recorded in the ledger), then removes the scratch site.
p0v_cleanup() {
    if [ -n "$P0V_WORK" ] && [ -f "$P0V_WORK/run/pgids" ]; then
        perl "$P0V_HERE/vhost-check.pl" --reap "$P0V_WORK/run/pgids"
    fi
    if [ -n "$P0V_WORK" ] && [ "$P0V_KEEP" = 0 ]; then
        rm -rf "$P0V_WORK"
    elif [ -n "$P0V_WORK" ]; then
        p0v_log "kept the scratch site: $P0V_WORK"
    fi
}
p0v_args=("$@")

out=""
only=""
states=""
selftest=0
while [ $# -gt 0 ]; do
    case "$1" in
        --out) out="$2"; shift 2 ;;
        --work) P0V_WORK="$2"; shift 2 ;;
        --only) only="$2"; shift 2 ;;
        --states) states="$2"; shift 2 ;;
        --keep) P0V_KEEP=1; shift ;;
        --self-test) selftest=1; shift ;;
        -h | --help) sed -n '2,19p' "$0"; exit 0 ;;
        *) echo "run.sh: unknown argument: $1" >&2; exit 2 ;;
    esac
done

if [ "$selftest" = 1 ]; then
    p0v_self_test
    exit $?
fi

# Bounded: re-execute under timeout, once.
if [ -z "${P0V_TIMED:-}" ]; then
    export P0V_TIMED=1
    exec timeout -k 30 "$P0V_MAX_SECONDS" bash "$0" "${p0v_args[@]}"
fi

if [ "$(id -u)" = 0 ]; then
    echo "run.sh: run as an ordinary user, not root (the check is of what an unprivileged server does)" >&2
    exit 2
fi

stamp="$(date -u +%Y%m%dT%H%M%SZ)"
[ -n "$out" ] || out="${P0_RESULTS:-$HOME/p0/results}/vhost-$stamp"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
if [ -z "$P0V_WORK" ]; then
    P0V_WORK="$(mktemp -d /var/tmp/lazysite-p0vhost.XXXXXX)"
else
    # A directory this script did not create is never touched, and never removed on exit.
    if [ -e "$P0V_WORK" ]; then
        echo "run.sh: --work $P0V_WORK exists; give a path that does not, or leave --work out" >&2
        P0V_WORK=""
        exit 2
    fi
    mkdir -p "$P0V_WORK"
    P0V_WORK="$(cd "$P0V_WORK" && pwd)"
fi
mkdir -p "$P0V_WORK/run"
trap p0v_cleanup EXIT
trap 'exit 143' INT TERM HUP

export P0_COMMIT="${P0_COMMIT:-unknown}"
if [ "$P0_COMMIT" = unknown ] && [ -e "$P0V_ROOT/.git" ] && command -v git >/dev/null 2>&1; then
    P0_COMMIT="$(git -C "$P0V_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
fi
p0v_log "vhost check $stamp: commit $P0_COMMIT; scratch $P0V_WORK; results $out"

# 1. the scratch site (bounded: 120 s)
if ! timeout 120 perl "$P0V_ROOT/tools/bench/phase0/p0-install.pl" --root "$P0V_ROOT" --work "$P0V_WORK/install" >"$out/install.log" 2>&1; then
    p0v_log "the install failed or timed out; see $out/install.log"
    tail -n 5 "$out/install.log" >&2
    exit 1
fi

# 2. the check, with what is left of the time
budget=$((P0V_MAX_SECONDS - SECONDS - 45))
if [ "$budget" -lt 60 ]; then
    budget=60
fi
rc=0
perl "$P0V_HERE/vhost-check.pl" --env "$P0V_WORK/install/env.json" --out "$out" --work "$P0V_WORK/run" --only "$only" --states "$states" --budget "$budget" || rc=$?
if [ -f "$out/vhost-results.tsv" ]; then
    perl "$P0V_HERE/vhost-check.pl" --summary "$out/vhost-results.tsv" | tee "$out/summary.md"
fi
p0v_log "done (exit $rc) in ${SECONDS}s: $out"
exit "$rc"
