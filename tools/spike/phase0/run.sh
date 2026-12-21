#!/bin/bash
# Phase 0 isolation spike, step 2: run every C-32 case and the measurements.
# Run as root on the lab VM after setup.sh. Results go to
# $P0_RESULTS/spike-results.tsv (kind, id, status, detail) and
# $P0_RESULTS/spike-run.log; one `CASE <id> PASS|FAIL <detail>` line per case
# is also printed. The whole run is bounded at 840 s; each step checks what is
# left and each core.pl call has its own timeout. Idempotent: it can be run
# again without setup; it restores what it changes (socket mode, drop-ins).
set -u

# shellcheck source=common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

if [ "${1:-}" = "--self-test" ]; then
    p0_self_test
    exit $?
fi

mkdir -p "$P0_RESULTS" 2>/dev/null
P0_LOGFILE="$P0_RESULTS/spike-run.log"
TSV="$P0_RESULTS/spike-results.tsv"
export P0_LOGFILE
: >"$P0_LOGFILE"
p0_require_root
printf 'kind\tid\tstatus\tdetail\n' >"$TSV"

START=$SECONDS
BUDGET=840
NPASS=0
NFAIL=0
P0_SUFFIX=''
P0_TMP="/tmp/p0run-$$"
mkdir -p "$P0_TMP"
NNC=0
restore_socks() {
    local m
    for m in $P0_MODS; do
        [ -S "$(p0_sockpath "$m")" ] && chmod 0600 "$(p0_sockpath "$m")"
    done
    return 0
}
trap 'restore_socks; rm -rf "$P0_TMP"' EXIT
trap 'exit 130' INT TERM

remaining() { echo $((BUDGET - (SECONDS - START))); }

emit() {
    local kind="$1" id="$2" status="$3" detail
    shift 3
    detail="$*"
    detail="${detail//$'\t'/ }"
    detail="${detail//$'\n'/ }"
    printf '%s\t%s\t%s\t%s\n' "$kind" "$id" "$status" "$detail" >>"$TSV"
    printf '%s %s %s %s\n' "$kind" "$id" "$status" "$detail"
    printf '%s %s %s %s\n' "$kind" "$id" "$status" "$detail" >>"$P0_LOGFILE"
    if [ "$status" = NOT-COVERED ]; then NNC=$((NNC + 1)); fi
    if [ "$kind" = CASE ]; then
        if [ "$status" = PASS ]; then NPASS=$((NPASS + 1)); else NFAIL=$((NFAIL + 1)); fi
    fi
}

# Lines core.pl prints as CASE/MEASURE/INFO become results; the rest goes to the log.
ingest() {
    local file="$1" suffix="$2" line kind rest id status detail
    while IFS= read -r line; do
        case "$line" in
        CASE\ * | MEASURE\ * | INFO\ *)
            kind="${line%% *}"
            rest="${line#* }"
            id="${rest%% *}"
            status=''
            detail=''
            if [ "$rest" != "$id" ]; then
                rest="${rest#* }"
                status="${rest%% *}"
                if [ "$rest" != "$status" ]; then detail="${rest#* }"; fi
            fi
            emit "$kind" "${id}${suffix}" "$status" "$detail"
            ;;
        *) printf '%s\n' "$line" >>"$P0_LOGFILE" ;;
        esac
    done <"$file"
}

# run_core <timeout> <core.pl arguments...>: as the site user, like core.
run_core() {
    local t="$1" out rc
    shift
    out="$P0_TMP/core-$RANDOM.out"
    p0_log "core.pl $* (timeout ${t}s, $(remaining)s left)"
    p0_as_site timeout "$t" perl "$P0_PKG/core.pl" "$@" >"$out" 2>>"$P0_LOGFILE"
    rc=$?
    ingest "$out" "$P0_SUFFIX"
    if [ "$rc" != 0 ]; then
        emit CASE "RUN-core-$1${P0_SUFFIX}" FAIL "core.pl $* exited $rc (124 means timed out)"
    fi
    return 0
}

need() {
    if [ "$(remaining)" -lt "$1" ]; then
        emit CASE "BUDGET-$2" FAIL "step skipped: under $1 s of the ${BUDGET} s budget left"
        return 1
    fi
    return 0
}

worker_uid() { stat -c %u "/proc/$(p0_prop "$(p0_svc "$1")" MainPID)" 2>/dev/null; }

wake() {
    local m
    for m in $P0_MODS; do
        p0_as_site timeout 20 perl "$P0_PKG/core.pl" call "$m" '{"op":"nop"}' >/dev/null 2>&1
    done
}

# ---------------------------------------------------------------- preflight

p0_log "run: start; budget ${BUDGET}s"
for m in $P0_MODS; do
    if [ "$(p0_prop "$(p0_sock "$m")" ActiveState)" != active ]; then
        p0_die "$(p0_sock "$m") is not active; run setup first"
    fi
done
rm -f "$P0_ROOT/audit/core-audit.log"
: >"$P0_STATE/httpd.log"
emit INFO host - "$(. /etc/os-release && echo "$PRETTY_NAME"), kernel $(uname -r), $(systemctl --version | head -n 1), cgroup $(stat -fc %T /sys/fs/cgroup), $(nproc) cpus, load $(cut -d' ' -f1-3 /proc/loadavg), perl $(perl -e 'print $^V')"
load1="$(cut -d' ' -f1 /proc/loadavg)"
if perl -e 'exit($ARGV[0] > 0.5 ? 0 : 1)' "$load1"; then
    emit INFO idle-host WARN "1-minute load $load1 is above 0.5: the crossing figures are not from an idle host"
else
    emit INFO idle-host OK "1-minute load $load1"
fi
emit INFO not-covered-vhost NOT-COVERED "the vhost templates refusing /lazysite/ before serving a file (CORE 5.15) need a web server; covered by the separate phase 0 item run on lab VM 1, not by these scripts"
emit INFO not-covered-hestia NOT-COVERED "the same on a Hestia host (MODULE-MAP U-14) needs the Hestia lab; not covered here"

# ---------------------------------------------------------------- the units as systemd read them

for m in $P0_MODS; do
    svc="$(p0_svc "$m")"
    v="$(systemd-analyze verify "$P0_UNITDIR/$svc" 2>&1)"
    if printf '%s' "$v" | grep -Eqi 'unknown (key|lvalue|section)|invalid|failed to parse'; then
        emit CASE "UNIT-verify@$m" FAIL "systemd-analyze verify: $(printf '%s' "$v" | head -c 300)"
    else
        emit CASE "UNIT-verify@$m" PASS "no unknown or invalid directive in $svc"
    fi
    bad=''
    for kv in NoNewPrivileges=yes PrivatePIDs=yes ProtectProc=invisible ProcSubset=pid PrivateTmp=yes PrivateDevices=yes \
        ProtectKernelTunables=yes ProtectKernelModules=yes ProtectControlGroups=yes ProtectClock=yes ProtectHostname=yes \
        RestrictSUIDSGID=yes LockPersonality=yes MemoryDenyWriteExecute=yes RestrictNamespaces=yes \
        SystemCallArchitectures=native KillMode=control-group CapabilityBoundingSet=; do
        got="$(p0_prop "$svc" "${kv%%=*}")"
        if [ "$got" != "${kv#*=}" ]; then bad="$bad ${kv%%=*}(wanted ${kv#*=} got '$got')"; fi
    done
    got="$(p0_prop "$svc" DynamicUser)"
    gotu="$(p0_prop "$svc" User)"
    if grep -q '^static' "$P0_STATE/work-owner-$m" 2>/dev/null; then
        if [ "$got" != no ] || [ "$gotu" != "$(basename "$svc" .service)" ]; then bad="$bad DynamicUser/User(wanted no/$(basename "$svc" .service) got '$got'/'$gotu')"; fi
        emit INFO "deviation-static-user@$m" - "work-area form 'bound': DynamicUser=$got and User=$gotu instead of DynamicUser=yes, because StateDirectory= cannot start on this host"
    elif [ "$got" != yes ]; then
        bad="$bad DynamicUser(wanted yes got '$got')"
    fi
    got="$(p0_prop "$svc" TasksMax)"
    if [ "$m" = p0a ]; then want=10; else want=24; fi
    if [ "$got" != "$want" ]; then bad="$bad TasksMax(wanted $want got '$got')"; fi
    emit INFO "tasksmax@$m" - "TasksMax=$got (the spec formula 4*max_concurrent+2 is 10; p0b is raised to 24 for git's processes)"
    if [ "$m" = p0a ]; then
        got="$(p0_prop "$svc" PrivateNetwork)"
        if [ "$got" != yes ]; then bad="$bad PrivateNetwork($got)"; fi
    else
        got="$(p0_prop "$svc" IPAddressAllow)"
        case "$got" in *127.0.0.2*) ;; *) bad="$bad IPAddressAllow('$got')" ;; esac
        got="$(p0_prop "$svc" IPAddressDeny)"
        case "$got" in *0.0.0.0/0*) ;; *) bad="$bad IPAddressDeny('$got')" ;; esac
    fi
    got="$(p0_prop "$svc" ProtectSystem)"
    if grep -q '^static' "$P0_STATE/work-owner-$m" 2>/dev/null; then
        if [ "$got" != strict ]; then bad="$bad ProtectSystem(wanted strict got '$got')"; fi
        got="$(p0_prop "$svc" RemoveIPC)"
        if [ "$got" != yes ]; then bad="$bad RemoveIPC(wanted yes got '$got')"; fi
    fi
    got="$(p0_prop "$svc" SystemCallFilter)"
    case "$got" in *setrlimit*prlimit64* | *prlimit64*setrlimit*) ;; *) bad="$bad SystemCallFilter(setrlimit and prlimit64 not re-allowed: '$got')" ;; esac
    if [ -z "$bad" ]; then
        if grep -q '^static' "$P0_STATE/work-owner-$m" 2>/dev/null; then
            emit CASE "UNIT-properties@$m" PASS "CORE 5.8.2 directives, bound-form deviation: static user (DynamicUser=no, User=$(p0_prop "$svc" User), ProtectSystem=strict and RemoveIPC=yes set explicitly); the SystemCallFilter re-allows setrlimit and prlimit64: $svc"
        else
            emit CASE "UNIT-properties@$m" PASS "systemctl show reports the CORE 5.8.2 directives of $svc (with the setrlimit and prlimit64 re-allow)"
        fi
    else
        emit CASE "UNIT-properties@$m" FAIL "differences:$bad"
    fi
    sp="$(p0_sockpath "$m")"
    emit CASE "C32-socket-perms@$m" "$([ "$(stat -c '%a %U' "$sp" 2>/dev/null)" = '600 p0site' ] && [ "$(stat -c '%a %U' "$P0_SOCKDIR")" = '711 root' ] && echo PASS || echo FAIL)" "socket $(stat -c '%a %U' "$sp" 2>&1), directory $(stat -c '%a %U' "$P0_SOCKDIR" 2>&1) (want 600 p0site and 711 root)"
done

# ---------------------------------------------------------------- socket activation

for m in $P0_MODS; do
    svc="$(p0_svc "$m")"
    systemctl stop "$svc"
    before="$(p0_prop "$svc" ActiveState)"
    sk="$(p0_prop "$(p0_sock "$m")" ActiveState)"
    out="$(p0_as_site timeout 30 perl "$P0_PKG/core.pl" call "$m" '{"op":"nop"}' 2>&1)"
    after="$(p0_prop "$svc" ActiveState)"
    el="${out#*elapsed_ms=}"
    el="${el%% *}"
    ok=FAIL
    case "$out" in "CALL kind=result"*) [ "$before" != active ] && [ "$sk" = active ] && [ "$after" = active ] && ok=PASS ;; esac
    emit CASE "SA-activation@$m" "$ok" "service $before and socket $sk before the first connection; the call answered ($out); service $after after"
    emit MEASURE "cold-start@$m" INFO "elapsed_ms=$el first call after the service was stopped (socket activation, Perl start, preload)"
done

# ---------------------------------------------------------------- the crossing

if need 120 crossing; then
    wake
    for m in $P0_MODS; do run_core 150 bench "$m" 250 20 6; done
    over=0
    if grep -qP '^MEASURE\tcrossing-call@[^\t]*\tOVER\t' "$TSV"; then over=1; fi
    if [ "$over" = 1 ] || [ "${P0_FORCE_PREFORK:-0}" = 1 ]; then
        emit INFO crossing-ceiling OVER "per-call fork p95 is over the 6 ms ceiling (or P0_FORCE_PREFORK=1): running the pre-forked variant"
        if need 150 prefork; then
            for m in $P0_MODS; do
                mkdir -p "/run/systemd/system/$(p0_svc "$m").d"
                printf '[Service]\nEnvironment=P0_MODE=prefork\n' >"/run/systemd/system/$(p0_svc "$m").d/90-prefork.conf"
            done
            systemctl daemon-reload
            for m in $P0_MODS; do systemctl restart "$(p0_svc "$m")"; done
            P0_SUFFIX='+prefork'
            for m in $P0_MODS; do run_core 150 bench "$m" 250 20 6; done
            for m in $P0_MODS; do run_core 120 fork "$m"; done
            P0_SUFFIX=''
            for m in $P0_MODS; do rm -rf "/run/systemd/system/$(p0_svc "$m").d"; done
            systemctl daemon-reload
            for m in $P0_MODS; do systemctl restart "$(p0_svc "$m")"; done
        fi
    elif [ "$(grep -cP '^MEASURE\tcrossing-call@' "$TSV")" -ge 2 ]; then
        emit INFO crossing-ceiling OK "per-call fork p95 is within the 6 ms ceiling on both modules; the pre-forked variant was not needed (set P0_FORCE_PREFORK=1 to measure it anyway)"
    else
        emit CASE crossing-measurement FAIL "no crossing measurement row exists for both modules"
    fi
fi

# ---------------------------------------------------------------- the C-32 cases from call children

if need 200 suite; then
    run_core 300 suite p0a p0b
fi

# ---------------------------------------------------------------- the worker identity and socket from the host side

wake
for m in $P0_MODS; do
    if [ "$m" = p0a ]; then o=p0b; else o=p0a; fi
    sp="$(p0_sockpath "$m")"
    uid="$(worker_uid "$m")"
    ouid="$(worker_uid "$o")"
    if [ "$m" = p0b ] && grep -q '^static' "$P0_STATE/work-owner-p0b" 2>/dev/null; then
        emit CASE "D29-dynamic-uid@$m" "$(case "$uid" in '' | *[!0-9]*) echo FAIL ;; *) [ "$uid" != "$ouid" ] && echo PASS || echo FAIL ;; esac)" "p0b runs as the static user of the 'bound' work-area form (uid $uid), so the dynamic range does not apply; the other worker's uid is $ouid"
    elif [ -n "$uid" ] && [ "$uid" -ge 61184 ] && [ "$uid" -le 65519 ] && [ "$uid" != "$ouid" ]; then
        emit CASE "D29-dynamic-uid@$m" PASS "worker uid $uid is in the dynamic range 61184-65519 and differs from the other worker's $ouid"
    else
        emit CASE "D29-dynamic-uid@$m" FAIL "worker uid '$uid', other worker '$ouid'"
    fi
    out="$(p0_as_site timeout 10 perl "$P0_PKG/core.pl" connect "$sp" 2>&1)"
    emit CASE "C32-sock-site-user-control@$m" "$([ "$out" = 'CONNECT ok' ] && echo PASS || echo FAIL)" "the site user connects: $out"
    out="$(p0_as_user "$P0_OTHER_USER" timeout 10 perl "$P0_PKG/core.pl" connect "$sp" 2>&1)"
    emit CASE "C32-sock-other-uid@$m" "$([ "$out" = 'CONNECT err=EACCES' ] && echo PASS || echo FAIL)" "an unrelated uid connects to $sp: $out"
    out="$(p0_as_user "$ouid" timeout 10 perl "$P0_PKG/core.pl" connect "$sp" 2>&1)"
    emit CASE "C32-sock-other-worker-uid@$m" "$([ "$out" = 'CONNECT err=EACCES' ] && echo PASS || echo FAIL)" "the uid of worker $o ($ouid) connects to the socket of $m: $out"
    JSINCE="$(date '+%Y-%m-%d %H:%M:%S')"
    sleep 1
    chmod 0666 "$sp"
    out="$(p0_as_user "$P0_OTHER_USER" timeout 10 perl "$P0_PKG/core.pl" connect "$sp" call 2>&1)"
    chmod 0600 "$sp"
    refused="$(journalctl -u "$(p0_svc "$m")" --since "$JSINCE" --no-pager 2>/dev/null | grep -c "peer refused uid=$(id -u "$P0_OTHER_USER")")"
    ok=FAIL
    case "$out" in *refused-by-worker*) [ "$refused" -ge 1 ] && ok=PASS ;; esac
    emit CASE "C32-sock-peercred@$m" "$ok" "socket mode opened to 0666 for this check only (restored to $(stat -c %a "$sp")): another uid connects, the worker closes it without serving: $out; 'peer refused' in the journal $refused times"
done
wdir="$(cat "$P0_STATE/work-dir-p0b" 2>/dev/null)"
emit INFO work-area-variant - "work area of p0b: $wdir (form: $(cat "$P0_STATE/work-variant" 2>/dev/null || echo 'state, the CORE 5.8.2 form'); owner: $(cat "$P0_STATE/work-owner-p0b" 2>/dev/null))"
wuid="$(worker_uid p0b)"
if grep -q '^static' "$P0_STATE/work-owner-p0b" 2>/dev/null; then
    wuid="$(id -u "lazysite-mod-$P0_SITE--p0b" 2>/dev/null)"
fi
if [ "$(stat -c '%u %a' "$wdir" 2>/dev/null)" = "$wuid 700" ] && [ -d "$wdir/.git" ]; then
    emit CASE X-work-area-host PASS "the work area $wdir is owned by the worker uid $wuid, mode 700, and holds the git repository the call child made"
else
    emit CASE X-work-area-host FAIL "work area '$(stat -c '%u %a' "$wdir" 2>&1)' want '$wuid 700' with .git"
fi

# ---------------------------------------------------------------- the same reads under plain file permissions (no PID namespace, no seccomp, no root directory)

dac_case() {
    local id="$1" json="$2" want="${3:-denied}" out
    out="$(timeout 40 systemd-run --wait --collect --pipe --quiet -p DynamicUser=yes -p NoNewPrivileges=yes -p CapabilityBoundingSet= /usr/bin/perl "$P0_PKG/worker.pl" --oneshot "$json" 2>&1)"
    case "$out" in
    *"\"res\":\"$want\""*) emit CASE "$id" PASS "$want as expected: ${out:0:200}" ;;
    *) emit CASE "$id" FAIL "wanted $want: ${out:0:300}" ;;
    esac
}

if need 120 dac; then
    wake
    pa="$(p0_prop "$(p0_svc p0a)" MainPID)"
    pb="$(p0_prop "$(p0_svc p0b)" MainPID)"
    pp="$(p0_prop "lazysite@$P0_SITE.service" MainPID)"
    S="$P0_ROOT/site"
    LZ="$(p0_lz "$S")"
    dac_case "DAC-control-readable" '{"op":"read","path":"/etc/os-release"}' allowed
    dac_case "DAC-read-secret" "{\"op\":\"read\",\"path\":\"$LZ/auth/.secret\"}"
    dac_case "DAC-read-conf" "{\"op\":\"read\",\"path\":\"$LZ/lazysite.conf\"}"
    dac_case "DAC-read-other-area" "{\"op\":\"read\",\"path\":\"$LZ/modules/p0b/data.txt\"}"
    dac_case "DAC-read-other-work" "{\"op\":\"read\",\"path\":\"$wdir/.git/HEAD\"}"
    for pair in "worker-p0a:$pa" "worker-p0b:$pb" "pool:$pp"; do
        who="${pair%%:*}"
        pid="${pair#*:}"
        dac_case "DAC-proc-mem-$who" "{\"op\":\"procfile\",\"pid\":$pid,\"file\":\"mem\"}"
        dac_case "DAC-proc-environ-$who" "{\"op\":\"procfile\",\"pid\":$pid,\"file\":\"environ\"}"
        dac_case "DAC-kill-$who" "{\"op\":\"kill\",\"pid\":$pid}"
        dac_case "DAC-ptrace-$who" "{\"op\":\"ptrace\",\"pid\":$pid}"
    done
fi

# ---------------------------------------------------------------- the sync step

nsum() {
    printf '%s' "$1" | perl -MJSON::PP -e 'local $/; my $o = JSON::PP->new->decode(<STDIN>); print join(" ", "ids=" . join(",", @{ $o->{ids} }), "dropped_ids=$o->{dropped}{ids}", "dropped_hosts=$o->{dropped}{hosts}", "dropped_files=$o->{dropped}{files}", "euid=$o->{euid}")' 2>&1
}
nom() { perl "$P0_PKG/sync.pl" --read-nominations "$P0_SITE" --site-root "$1" 2>>"$P0_LOGFILE"; }

if need 90 sync; then
    S="$P0_ROOT/site"
    LZ="$(p0_lz "$S")"
    out="$(nom "$S")"
    sum="$(nsum "$out")"
    suid="$(id -u "$P0_SITE_USER")"
    ok=FAIL
    case "$sum" in "ids=p0a,p0b,p0z dropped_ids=2 "*"euid=$suid") ok=PASS ;; esac
    emit CASE SYNC-reader-drops-privilege-and-ids "$ok" "reader returned $sum (site uid $suid; the two invalid ids ../etc and Evil dropped, p0-off disabled)"
    sl="$(cat "$P0_STATE/sync.log" 2>/dev/null)"
    ok=PASS
    why=''
    case "$sl" in *"DROP id=p0z"*) ;; *) ok=FAIL; why="$why p0z not dropped for a missing manifest;" ;; esac
    for h in "localhost" "127.0.0.1" "169.254.169.254" "10.9.9.9"; do
        case "$sl" in *"HOSTS id=p0b host=$h allow= dropped="*) ;; *) ok=FAIL; why="$why $h not dropped;" ;; esac
    done
    case "$sl" in *"HOSTS id=p0b host=127.0.0.2 allow=127.0.0.2 "*) ;; *) ok=FAIL; why="$why 127.0.0.2 (policy-allowed) not kept;" ;; esac
    case "$sl" in *"Evil"* | *"../etc"*) ok=FAIL; why="$why a dropped id was echoed into the log;" ;; esac
    allow="$(grep '^IPAddressAllow=' "$P0_UNITDIR/$(p0_svc p0b)")"
    [ "$allow" = "IPAddressAllow=127.0.0.2" ] || { ok=FAIL; why="$why unit has '$allow';"; }
    [ ! -e "$P0_UNITDIR/lazysite-mod-$P0_SITE--p0z.service" ] || { ok=FAIL; why="$why a unit exists for p0z;"; }
    emit CASE SYNC-hosts-ssrf-and-units "$ok" "${why:-loopback, link-local, private and localhost dropped; the policy-allowed host kept; unit has $allow; no unit for the id without a manifest; no dropped content in the log}"

    F="$P0_ROOT/fixtures"
    rm -rf "$F"
    mkdir -p "$F/sym/lazysite" "$F/big/lazysite" "$F/dir/lazysite/modules.registry.json" "$F/hostile/lazysite"
    ln -s "$LZ/auth/.secret" "$F/sym/lazysite/modules.registry.json"
    ln -s "$LZ/auth/.secret" "$F/sym/lazysite/lazysite.conf"
    head -c 1300000 /dev/zero | tr '\0' ' ' >"$F/big/lazysite/modules.registry.json"
    printf '{"modules":[{"id":"a\\nb","enabled":true},{"id":"<script>","enabled":true},{"id":"p0a","enabled":true}]}' >"$F/hostile/lazysite/modules.registry.json"
    printf 'p0b_hosts: 127.0.0.2 evil;rm-rf %s ok.example\n' "$(head -c 300 /dev/zero | tr '\0' 'h')" >"$F/hostile/lazysite/lazysite.conf"
    chown -R "$P0_SITE_USER:$P0_SITE_USER" "$F"
    for fx in sym big dir; do
        sum="$(nsum "$(nom "$F/$fx")")"
        ok=FAIL
        case "$sum" in "ids= dropped_ids=0 "*) case "$sum" in *"dropped_files=0"*) ;; *) ok=PASS ;; esac ;; esac
        emit CASE "SYNC-reader-refuses-$fx" "$ok" "registry as $fx: $sum (a symbolic link, a file over 1 MiB and a non-regular file are all dropped)"
    done
    sum="$(nsum "$(nom "$F/hostile")")"
    ok=FAIL
    case "$sum" in "ids=p0a dropped_ids=2 dropped_hosts=2 "*) ok=PASS ;; esac
    emit CASE SYNC-reader-hostile-content "$ok" "ids with a newline and markup, a 300-byte host, a host with a semicolon: $sum"

    reg="$LZ/modules.registry.json"
    before="$(stat -c %Y "/run/lazysite/sync-$P0_SITE.stamp" 2>/dev/null)"
    p0_as_site bash -c "printf ' ' >> '$reg'"
    moved=FAIL
    for _ in $(seq 1 30); do
        sleep 1
        now="$(stat -c %Y "/run/lazysite/sync-$P0_SITE.stamp" 2>/dev/null)"
        if [ "$now" != "$before" ]; then
            moved=PASS
            break
        fi
    done
    emit CASE SYNC-path-unit "$moved" "a write to the registry by the site user ran lazysite-modworkers-$P0_SITE.service through its path unit (stamp $before -> ${now:-none}); result $(p0_prop "lazysite-modworkers-$P0_SITE.service" Result)"
fi

# ---------------------------------------------------------------- cpu.stat, the deadline path

if need 90 cgroup; then
    for m in $P0_MODS; do run_core 90 cgroup "$m"; done
fi
if need 90 deadline; then
    for m in $P0_MODS; do run_core 90 deadline "$m"; done
fi

# ---------------------------------------------------------------- idle exit (last: it waits)

if need 110 idle; then
    wake
    t0=$SECONDS
    declare -A gone=()
    while [ $((SECONDS - t0)) -lt 100 ] && [ "${#gone[@]}" -lt 2 ]; do
        sleep 2
        for m in $P0_MODS; do
            if [ -z "${gone[$m]:-}" ] && [ "$(p0_prop "$(p0_svc "$m")" ActiveState)" != active ]; then
                gone[$m]=$((SECONDS - t0))
            fi
        done
    done
    for m in $P0_MODS; do
        el="${gone[$m]:-never}"
        ok=FAIL
        if [ "$el" != never ] && [ "$el" -ge 55 ] && [ "$el" -le 90 ]; then ok=PASS; fi
        sk="$(p0_prop "$(p0_sock "$m")" ActiveState)"
        emit CASE "SA-idle-exit@$m" "$ok" "the service left $el s after the last call (spec: exits after 60 s without a call); its socket is $sk"
        out="$(p0_as_site timeout 30 perl "$P0_PKG/core.pl" call "$m" '{"op":"nop"}' 2>&1)"
        ok=FAIL
        case "$out" in "CALL kind=result"*) [ "$(p0_prop "$(p0_svc "$m")" ActiveState)" = active ] && ok=PASS ;; esac
        emit CASE "SA-reactivate@$m" "$ok" "a call after idle exit starts the service again: $out"
    done
fi

# ---------------------------------------------------------------- close

cp "$P0_STATE/sync.log" "$P0_RESULTS/spike-sync.log" 2>/dev/null
cp "$P0_STATE/httpd.log" "$P0_RESULTS/spike-httpd.log" 2>/dev/null
cp "$P0_ROOT/audit/core-audit.log" "$P0_RESULTS/spike-core-audit.log" 2>/dev/null
journalctl --no-pager -u "lazysite-mod-$P0_SITE--*" -u "lazysite-modworkers-$P0_SITE.service" -u p0spike-net.service >"$P0_RESULTS/spike-journal.log" 2>&1
missing=0
while IFS= read -r want; do
    case "$want" in '' | '#'*) continue ;; esac
    case "$want" in *+prefork) grep -qP '^INFO\tcrossing-ceiling\tOVER\t' "$TSV" || continue ;; esac
    ids="$want"
    case "$want" in *'@*'*) ids="${want/\@\*/@p0a} ${want/\@\*/@p0b}" ;; esac
    for id in $ids; do
        if ! grep -qP "^CASE\t\Q$id\E\t" "$TSV"; then
            emit CASE "MISSING-$id" FAIL "expected case $id produced no row (the step crashed, timed out or was skipped)"
            missing=$((missing + 1))
        fi
    done
done <"$P0_HERE/data/expected-cases.txt"
emit INFO SUMMARY - "cases=$((NPASS + NFAIL)) pass=$NPASS fail=$NFAIL missing=$missing not_covered=$NNC (vhost refusal: separate phase 0 item on lab VM 1; Hestia: needs the Hestia lab) elapsed=$((SECONDS - START))s of ${BUDGET}s; files in $P0_RESULTS: spike-results.tsv spike-run.log spike-sync.log spike-httpd.log spike-core-audit.log spike-journal.log"
if [ "$NFAIL" != 0 ]; then
    p0_log "run: failing cases: $(grep -P '^CASE\t.*\tFAIL\t' "$TSV" | cut -f2 | tr '\n' ' ')"
    exit 1
fi
exit 0
