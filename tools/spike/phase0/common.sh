#!/bin/bash
# Phase 0 isolation spike: names, paths and helpers shared by setup.sh, run.sh
# and teardown.sh. Sourced, never run. Bash only; set -u in the callers.

P0_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
P0_ROOT=/srv/p0spike
P0_PKG=/usr/local/share/p0spike
P0_SITE=p0site
P0_MODS="p0a p0b"
P0_STATE=/var/lib/p0spike
P0_ETC=/etc/p0spike
P0_UNITDIR=/etc/systemd/system
P0_RESULTS="${P0_RESULTS:-/home/debian/p0/results}"
P0_SITE_USER=p0site
P0_OTHER_USER=p0other
P0_GIT_USER=p0git
P0_SOCKDIR="/run/lazysite/mod/$P0_SITE"

export P0_ROOT P0_SITE P0_MODS

p0_log() {
    local line
    line="$(date -u +%Y-%m-%dT%H:%M:%SZ) $*"
    printf '%s\n' "$line" >&2
    if [ -n "${P0_LOGFILE:-}" ]; then
        printf '%s\n' "$line" >>"$P0_LOGFILE"
    fi
}

p0_die() {
    p0_log "FATAL: $*"
    exit 2
}

p0_require_root() {
    if [ "$(id -u)" != 0 ]; then
        p0_die "must run as root (the lab entry runs spike/setup, spike/run and spike/teardown as root)"
    fi
}

p0_svc() { printf 'lazysite-mod-%s--%s.service' "$P0_SITE" "$1"; }
p0_sock() { printf 'lazysite-mod-%s--%s.socket' "$P0_SITE" "$1"; }
p0_sockpath() { printf '%s/%s.sock' "$P0_SOCKDIR" "$1"; }

# Run a command as the site user (what core is) or as another uid.
p0_as_site() {
    setpriv --reuid="$P0_SITE_USER" --regid="$P0_SITE_USER" --init-groups env P0_ROOT="$P0_ROOT" P0_SITE="$P0_SITE" "$@"
}
p0_as_user() {
    local u="$1"
    shift
    setpriv --reuid="$u" --regid="$u" --clear-groups env P0_ROOT="$P0_ROOT" P0_SITE="$P0_SITE" "$@"
}

p0_prop() { systemctl show -p "$2" --value "$1" 2>/dev/null; }

# The engine tree of a site, asked of Lazysite::Paths (installed beside the spike by setup.sh).
p0_lz() { perl -I"$P0_PKG/lib" -MLazysite::Paths=lazysite_dir -e 'print lazysite_dir($ARGV[0])' "$1"; }

# Everything setup made, in reverse order. Idempotent; silent when nothing exists.
p0_teardown() {
    local f u
    p0_log "teardown: stopping and removing units"
    for f in lazysite-modworkers-$P0_SITE.path lazysite-modworkers-$P0_SITE.service; do
        systemctl stop "$f" 2>/dev/null
    done
    for f in "$P0_UNITDIR"/lazysite-mod-"$P0_SITE"--*.socket; do
        [ -e "$f" ] && systemctl stop "$(basename "$f")" 2>/dev/null
    done
    for f in "$P0_UNITDIR"/lazysite-mod-"$P0_SITE"--*.service; do
        [ -e "$f" ] && systemctl stop "$(basename "$f")" 2>/dev/null
    done
    systemctl stop "lazysite@$P0_SITE.service" p0spike-net.service 2>/dev/null
    rm -f "$P0_UNITDIR"/lazysite-mod-"$P0_SITE"--*.socket "$P0_UNITDIR"/lazysite-mod-"$P0_SITE"--*.service
    rm -rf /run/systemd/system/lazysite-mod-"$P0_SITE"--*.service.d
    rm -f "$P0_UNITDIR/lazysite-modworkers-$P0_SITE.path" "$P0_UNITDIR/lazysite-modworkers-$P0_SITE.service"
    rm -f "$P0_UNITDIR/lazysite@$P0_SITE.service" "$P0_UNITDIR/p0spike-net.service"
    systemctl daemon-reload 2>/dev/null
    systemctl reset-failed "lazysite@$P0_SITE.service" p0spike-net.service "lazysite-modworkers-$P0_SITE.service" "lazysite-modworkers-$P0_SITE.path" 2>/dev/null
    systemctl reset-failed "lazysite-mod-$P0_SITE--p0a.service" "lazysite-mod-$P0_SITE--p0b.service" "lazysite-mod-$P0_SITE--p0a.socket" "lazysite-mod-$P0_SITE--p0b.socket" 2>/dev/null
    p0_log "teardown: removing directories"
    rm -rf "$P0_ROOT" "$P0_PKG" "$P0_STATE" "$P0_ETC"
    # only what the spike made under /run/lazysite; the directories go only if empty
    rm -rf "$P0_SOCKDIR"
    rm -f "/run/lazysite/sync-$P0_SITE.lock" "/run/lazysite/sync-$P0_SITE.stamp"
    rmdir /run/lazysite/mod /run/lazysite 2>/dev/null
    rm -rf /var/lib/private/lazysite-mod-"$P0_SITE"--* /var/lib/lazysite-mod-"$P0_SITE"--* 2>/dev/null
    p0_log "teardown: removing users"
    for u in "$P0_SITE_USER" "$P0_OTHER_USER" "$P0_GIT_USER" "lazysite-mod-$P0_SITE--p0b"; do
        if id -u "$u" >/dev/null 2>&1; then
            userdel "$u" 2>/dev/null || p0_log "teardown: userdel $u failed (processes left?)"
        fi
        if getent group "$u" >/dev/null 2>&1; then
            groupdel "$u" 2>/dev/null
        fi
    done
    p0_log "teardown: done"
    return 0
}

# Syntax and input checks shared by the three --self-test modes. Starts nothing.
p0_self_test() {
    local rc=0 f
    for f in common.sh setup.sh run.sh teardown.sh; do
        if [ ! -f "$P0_HERE/$f" ]; then
            printf 'MISSING %s\n' "$f"
            rc=1
        elif ! bash -n "$P0_HERE/$f"; then
            printf 'SYNTAX %s\n' "$f"
            rc=1
        fi
    done
    for f in worker.pl core.pl sync.pl netsvc.pl pool.pl askpass-fd.pl P0Wire.pm; do
        if [ ! -f "$P0_HERE/$f" ]; then
            printf 'MISSING %s\n' "$f"
            rc=1
        elif ! perl -I"$P0_HERE" -c "$P0_HERE/$f" >/dev/null 2>&1; then
            printf 'SYNTAX %s\n' "$f"
            rc=1
        fi
    done
    if [ ! -f "$P0_HERE/data/expected-cases.txt" ]; then
        printf "MISSING data/expected-cases.txt\n"
        rc=1
    fi
    for f in exec-profiles.json policy.json manifest-p0a.json manifest-p0b.json; do
        if [ ! -f "$P0_HERE/data/$f" ]; then
            printf 'MISSING data/%s\n' "$f"
            rc=1
        elif ! perl -MJSON::PP -e 'local $/; open my $h, "<", $ARGV[0] or exit 1; JSON::PP->new->decode(<$h>)' "$P0_HERE/data/$f" 2>/dev/null; then
            printf 'JSON data/%s\n' "$f"
            rc=1
        fi
    done
    for f in systemctl setpriv git perl sha256sum systemd-run useradd userdel journalctl; do
        if ! command -v "$f" >/dev/null 2>&1; then
            printf 'WARN %s not found here (needed on the lab VM)\n' "$f"
        fi
    done
    if [ "$rc" = 0 ]; then
        printf 'self-test ok\n'
    fi
    return "$rc"
}
