#!/bin/bash
# Phase 0 isolation spike, step 1: build the lab. Run as root on the lab VM
# (aidev-lzp0-spike). Never on the shared development host.
#
# Makes: three users (the site user, another unprivileged user, the git remote's
# user), a fake site with lazysite/auth/.secret and lazysite.conf, a local bare
# git repository served over HTTP Basic on loopback, a stand-in for the pool
# worker, the root-owned package tree, and - by running the sync step, whose
# reader drops privilege - the socket and service units of two stand-in modules
# of one site (p0a: PrivateNetwork=yes; p0b: IPAddressAllow= and a work area
# that runs git through its profile and credential channel). Then it starts
# socket activation and probes each module once.
#
# Idempotent: it removes what an earlier run made first. Needs nothing beyond
# Debian's base perl, git and systemd.
set -u

# shellcheck source=common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

if [ "${1:-}" = "--self-test" ]; then
    p0_self_test
    exit $?
fi

mkdir -p "$P0_RESULTS" 2>/dev/null
P0_LOGFILE="$P0_RESULTS/spike-setup.log"
export P0_LOGFILE
: >"$P0_LOGFILE"
p0_require_root

must() {
    if ! "$@"; then
        p0_die "failed: $*"
    fi
}

rand_hex() { head -c "$1" /dev/urandom | od -An -tx1 | tr -d ' \n'; }

p0_log "setup: start (source $P0_HERE)"
p0_log "setup: $(. /etc/os-release && echo "$PRETTY_NAME"), kernel $(uname -r), $(systemctl --version | head -n 1), cgroup fs $(stat -fc %T /sys/fs/cgroup), cpus $(nproc), arch $(uname -m)"
if [ "$(stat -fc %T /sys/fs/cgroup)" != cgroup2fs ]; then
    p0_die "cgroup v2 is required (CORE 5.8.2 reads the unit's cpu.stat)"
fi
missing=''
for c in setpriv git perl systemd-run sha256sum useradd; do
    command -v "$c" >/dev/null 2>&1 || missing="$missing $c(command)"
done
for m in JSON::PP Time::HiRes MIME::Base64 Socket IO::Socket::INET POSIX; do
    perl -M"$m" -e1 2>/dev/null || missing="$missing $m(perl-modules: JSON::PP, Time::HiRes, MIME::Base64 are in the perl package)"
done
[ -z "$missing" ] || p0_die "missing packages or modules (install perl, perl-modules-5.40, git, util-linux, systemd on the bench):$missing"

p0_teardown

# ---- users
p0_log "setup: users"
for u in "$P0_SITE_USER" "$P0_OTHER_USER" "$P0_GIT_USER"; do
    must useradd --system --user-group --no-create-home --shell /usr/sbin/nologin "$u"
done
SITE_UID="$(id -u "$P0_SITE_USER")"
p0_log "setup: site user $P0_SITE_USER uid $SITE_UID, other user uid $(id -u "$P0_OTHER_USER"), git user uid $(id -u "$P0_GIT_USER")"

# ---- the package tree (root-owned, write-once in spirit)
p0_log "setup: package tree $P0_PKG"
must install -d -m 0755 "$P0_PKG/lib" "$P0_PKG/lib/Lazysite"
must install -m 0644 "$P0_HERE/../../../lib/Lazysite/Paths.pm" "$P0_PKG/lib/Lazysite/Paths.pm"
must install -d -m 0755 "$P0_PKG" "$P0_PKG/policy" "$P0_PKG/manifests" "$P0_PKG/release" "$P0_PKG/libexec" "$P0_PKG/modules"
for f in sync.pl core.pl worker.pl netsvc.pl pool.pl P0Wire.pm; do
    must install -m 0755 "$P0_HERE/$f" "$P0_PKG/$f"
done
must install -m 0755 "$P0_HERE/askpass-fd.pl" "$P0_PKG/libexec/askpass-fd"
must install -m 0644 "$P0_HERE/data/policy.json" "$P0_PKG/policy/modules.json"
must install -m 0644 "$P0_HERE/data/exec-profiles.json" "$P0_PKG/policy/exec-profiles.json"
for m in $P0_MODS; do
    must install -m 0644 "$P0_HERE/data/manifest-$m.json" "$P0_PKG/manifests/$m.json"
    must install -d -m 0755 "$P0_PKG/modules/$m/1.0"
    must install -m 0755 "$P0_HERE/worker.pl" "$P0_PKG/modules/$m/1.0/worker.pl"
    must install -m 0644 "$P0_HERE/P0Wire.pm" "$P0_PKG/modules/$m/1.0/P0Wire.pm"
done
{
    printf '{"modules":{'
    sep=''
    for m in $P0_MODS; do
        w="$(sha256sum "$P0_PKG/modules/$m/1.0/worker.pl" | cut -d' ' -f1)"
        p="$(sha256sum "$P0_PKG/modules/$m/1.0/P0Wire.pm" | cut -d' ' -f1)"
        printf '%s"%s":{"version":"1.0","files_sha256":{"worker.pl":"%s","P0Wire.pm":"%s"}}' "$sep" "$m" "$w" "$p"
        sep=','
    done
    printf '}}\n'
} >"$P0_PKG/release/modules.json"

# ---- the fake site
p0_log "setup: fake site $P0_ROOT/site"
S="$P0_ROOT/site"
LZ="$(p0_lz "$S")"
SECRET_VAL="P0-SECRET-$(rand_hex 16)"
CONF_CANARY="P0-CONF-$(rand_hex 16)"
GIT_TOKEN="$(rand_hex 20)"
must install -d -m 0755 "$P0_ROOT"
must install -d -m 0755 -o "$P0_SITE_USER" -g "$P0_SITE_USER" "$S" "$S/public"
must install -d -m 2775 -o "$P0_SITE_USER" -g "$P0_SITE_USER" "$LZ" "$LZ/auth" "$LZ/modules" "$LZ/modules/p0a" "$LZ/modules/p0b"
must install -d -m 0755 -o "$P0_SITE_USER" -g "$P0_SITE_USER" "$P0_ROOT/audit" "$P0_ROOT/fixtures"
printf '%s\n' "$SECRET_VAL" >"$LZ/auth/.secret"
printf '%s\n' "$GIT_TOKEN" >"$LZ/auth/p0b.git-token"
{
    printf 'site_name: P0 spike site\n'
    printf 'p0_canary: %s\n' "$CONF_CANARY"
    printf 'p0b_hosts: 127.0.0.2, 127.0.0.1, localhost, 169.254.169.254, 10.9.9.9\n'
} >"$LZ/lazysite.conf"
printf 'area of p0a\n' >"$LZ/modules/p0a/data.txt"
printf 'area of p0b\n' >"$LZ/modules/p0b/data.txt"
printf '# P0 spike home page\n' >"$S/public/index.md"
cat >"$LZ/modules.registry.json" <<'EOF'
{"modules":[
 {"id":"p0a","enabled":true},
 {"id":"p0b","enabled":true},
 {"id":"p0z","enabled":true},
 {"id":"../etc","enabled":true},
 {"id":"Evil","enabled":true},
 {"id":"p0-off","enabled":false}
]}
EOF
chown -R "$P0_SITE_USER:$P0_SITE_USER" "$S"
chmod 2775 "$LZ" "$LZ/auth" "$LZ/modules" "$LZ/modules/p0a" "$LZ/modules/p0b"
chmod 0600 "$LZ/auth/.secret" "$LZ/auth/p0b.git-token"
chmod 0660 "$LZ/lazysite.conf" "$LZ/modules.registry.json" "$LZ/modules/p0a/data.txt" "$LZ/modules/p0b/data.txt"

# ---- the git remote and its HTTP front
p0_log "setup: bare repository and credentials"
must install -d -m 0755 "$P0_STATE" "$P0_ETC"
must install -d -m 0755 -o "$P0_GIT_USER" -g "$P0_GIT_USER" "$P0_ROOT/remote"
must git init -q --bare "$P0_ROOT/remote/p0.git"
must git -C "$P0_ROOT/remote/p0.git" config http.receivepack true
chown -R "$P0_GIT_USER:$P0_GIT_USER" "$P0_ROOT/remote"
printf 'p0b-bot:%s\n' "$GIT_TOKEN" >"$P0_ETC/httpd.cred"
chown "root:$P0_GIT_USER" "$P0_ETC/httpd.cred"
chmod 0640 "$P0_ETC/httpd.cred"
: >"$P0_STATE/httpd.log"
chown "$P0_GIT_USER:$P0_GIT_USER" "$P0_STATE/httpd.log"
chmod 0644 "$P0_STATE/httpd.log"

# ---- the empty root directories of the worker views (mount points only)
for m in $P0_MODS; do
    R="$P0_ROOT/roots/$m"
    must install -d -m 0755 "$R" "$R/proc" "$R/sys" "$R/dev" "$R/tmp" "$R/var" "$R/var/tmp" "$R/run" "$R/usr" "$R/etc" "$R/etc/ssl" "$R/etc/ssl/certs" "$R/var/lib" "$R/var/lib/private" "$R/code"
    # a work directory only where the manifest grants a work area (MODULE-SPEC ST-9)
    if grep -q '"work": true' "$P0_HERE/data/manifest-$m.json"; then
        must install -d -m 0755 "$R/work"
    fi
    for l in bin sbin lib lib64; do
        if [ -L "/$l" ]; then
            ln -s "usr/$l" "$R/$l"
        fi
    done
done

# ---- the stand-ins for the pool worker and the git remote
p0_log "setup: pool stand-in and remote units"
cat >"$P0_UNITDIR/lazysite@$P0_SITE.service" <<EOF
[Unit]
Description=Phase 0 spike: pool worker stand-in of site $P0_SITE (the unit the sync step reads User= from)

[Service]
User=$P0_SITE_USER
Group=$P0_SITE_USER
Environment=P0_POOL_SECRET=$CONF_CANARY-pool
ExecStart=/usr/bin/perl $P0_PKG/pool.pl
Restart=on-failure
EOF
cat >"$P0_UNITDIR/p0spike-net.service" <<EOF
[Unit]
Description=Phase 0 spike: loopback listeners (ping on 127.0.0.2/3:18080, git over HTTP on 127.0.0.2:18081)

[Service]
User=$P0_GIT_USER
Group=$P0_GIT_USER
Environment=P0_REPOS=$P0_ROOT/remote P0_CRED=$P0_ETC/httpd.cred P0_HTTPLOG=$P0_STATE/httpd.log
ExecStart=/usr/bin/perl $P0_PKG/netsvc.pl
Restart=on-failure
EOF
cat >"$P0_UNITDIR/lazysite-modworkers-$P0_SITE.service" <<EOF
[Unit]
Description=Phase 0 spike: module worker sync step for site $P0_SITE

[Service]
Type=oneshot
ExecStart=/usr/bin/perl $P0_PKG/sync.pl --sync $P0_SITE --site-root $S
EOF
cat >"$P0_UNITDIR/lazysite-modworkers-$P0_SITE.path" <<EOF
[Unit]
Description=Phase 0 spike: run the sync step when the registry of $P0_SITE changes

[Path]
PathChanged=$LZ/modules.registry.json
Unit=lazysite-modworkers-$P0_SITE.service

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
must systemctl start p0spike-net.service "lazysite@$P0_SITE.service"

# ---- the sync step writes the module units, then socket activation starts
p0_log "setup: sync step (reader drops to uid $SITE_UID)"
if ! perl "$P0_PKG/sync.pl" --sync "$P0_SITE" --site-root "$S" --force >>"$P0_LOGFILE" 2>&1; then
    p0_die "sync step failed; see $P0_LOGFILE"
fi
cat "$P0_STATE/sync.log" >>"$P0_LOGFILE"
systemctl start "lazysite-modworkers-$P0_SITE.path"

# ---- smoke
# One module: wait for its socket, call it once, and on failure write the unit text, status and journal.
smoke_one() {
    local m="$1" out
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        [ "$(p0_prop "$(p0_sock "$m")" ActiveState)" = active ] && break
        sleep 1
    done
    p0_log "setup: $(p0_sock "$m") is $(p0_prop "$(p0_sock "$m")" ActiveState), $(p0_svc "$m") is $(p0_prop "$(p0_svc "$m")" ActiveState) (socket activation: the service starts on the first call)"
    for _ in 1 2 3; do
        out="$(timeout 30 setpriv --reuid="$P0_SITE_USER" --regid="$P0_SITE_USER" --init-groups env P0_ROOT="$P0_ROOT" P0_SITE="$P0_SITE" perl "$P0_PKG/core.pl" call "$m" '{"op":"nop"}' 2>&1)"
        case "$out" in "CALL kind=busy"*) sleep 1 ;; *) break ;; esac
    done
    p0_log "setup: first call to $m: $out"
    case "$out" in
    "CALL kind=result"*) return 0 ;;
    esac
    p0_log "setup: $m did not answer. the unit file, status and journal follow"
    {
        printf '%s\n' "---- $P0_UNITDIR/$(p0_svc "$m")"
        cat "$P0_UNITDIR/$(p0_svc "$m")"
        printf '%s\n' "---- $P0_UNITDIR/$(p0_sock "$m")"
        cat "$P0_UNITDIR/$(p0_sock "$m")"
    } >>"$P0_LOGFILE" 2>&1
    systemctl status "$(p0_svc "$m")" --no-pager -l >>"$P0_LOGFILE" 2>&1
    journalctl -u "$(p0_svc "$m")" -n 40 --no-pager >>"$P0_LOGFILE" 2>&1
    return 1
}
fail=0
for m in $P0_MODS; do
    if ! smoke_one "$m"; then
        if [ "$m" = p0b ]; then
            p0_log "setup: FINDING: p0b does not start in the spec form (DynamicUser, RootDirectory, StateDirectory, RestrictNamespaces)"
            started=''
            for variant in nsopen bound; do
                # stop the socket too: it keeps the backlog of the timed-out smoke calls, which
                # the next worker would accept first and fill max_concurrent
                systemctl stop "$(p0_sock p0b)" "$(p0_svc p0b)" 2>/dev/null
                systemctl reset-failed "$(p0_sock p0b)" "$(p0_svc p0b)" 2>/dev/null
                if [ "$variant" = bound ]; then
                    bu="lazysite-mod-$P0_SITE--p0b"
                    if ! id -u "$bu" >/dev/null 2>&1; then
                        must useradd --system --user-group --no-create-home --shell /usr/sbin/nologin "$bu"
                    fi
                    must mkdir -p "$P0_STATE/work/p0b"
                    must chown "$bu" "$P0_STATE/work/p0b"
                    must chmod 0700 "$P0_STATE/work/p0b"
                fi
                p0_log "setup: trying work-area form '$variant'"
                P0_WORK_VARIANT="$variant" perl "$P0_PKG/sync.pl" --sync "$P0_SITE" --site-root "$S" --force >>"$P0_LOGFILE" 2>&1
                systemctl start "$(p0_sock p0b)" >>"$P0_LOGFILE" 2>&1
                if smoke_one p0b; then
                    started="$variant"
                    break
                fi
            done
            if [ -n "$started" ]; then
                p0_log "setup: FINDING: p0b started in the '$started' form (state = the spec form with StateDirectory=; nsopen = state without RestrictNamespaces=yes; bound = static user, no StateDirectory, work directory bound at /work)"
            else
                p0_log "setup: FINDING: p0b started in none of the forms state, nsopen, bound"
                fail=1
            fi
        else
            fail=1
        fi
    fi
done
if ! (exec 3<>/dev/tcp/127.0.0.2/18080) 2>/dev/null; then
    fail=1
    p0_log "setup: the loopback listener on 127.0.0.2:18080 does not answer"
    journalctl -u p0spike-net.service -n 20 --no-pager >>"$P0_LOGFILE" 2>&1
fi
if [ "$fail" != 0 ]; then
    p0_die "smoke test failed; the log has the unit status and journal. run teardown, fix, run setup again"
fi
p0_log "setup: ok"
exit 0
