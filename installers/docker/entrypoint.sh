#!/bin/bash
# shellcheck disable=SC2016  # the single-quoted strings are Perl programs, expanded by Perl
# lazysite container entrypoint (SM1233; SM1361, rulings 201, 205, 206, 208, 210).
#
# ONE CONTAINER, MANY SITES. The image is the engine, read-only. The sites are
# folders in one parent volume, listed in its sites.conf:
#
#   /srv/sites/sites.conf                  one line per site: NAME DOMAIN [ALIAS...]
#   /srv/sites/NAME/html                   the site's docroot
#   /srv/sites/NAME/html-lazysite          its settings, accounts, stores, keys,
#                                          logs, backups and install state
#   /srv/sites/NAME/html-lazysite-private  its protected content
#
#   entrypoint.sh run   bring every listed site up to this image, then run nginx
#                       and each site's pool and runtime until told to stop (the
#                       default). SIGHUP re-reads sites.conf: a site added is
#                       started, a site removed is stopped, a refused or crashed
#                       site is tried again - no restart (lazysite-sites).
#   entrypoint.sh <cmd>...  anything else is exec'd (a shell, a lazysite tool)
#
# EACH SITE ON ITS OWN, decided by its own install state, never by the others:
#
#   no state                  provision   a fresh site, seeded with its domain
#   older than this image     upgrade     the operator chose the image, so the
#                                         site's update channel does not veto it
#                                         (--force, in the site's audit log)
#   at this image's version   reinstall   the engine's templates, manager pages
#                                         and assets are copied in again
#                                         (ruling 205)
#   NEWER than this image     REFUSED     an older engine on newer state is a
#                                         downgrade nobody chose (ruling 205);
#                                         the restore command is printed
#
# A site whose install fails, or whose health check names a failure, is REFUSED
# too (ruling 206): it is not started, it answers 503, and `lazysite-sites
# status` and the log name it. The other sites serve. The engine runs from the
# image (install.pl --engine shared): nothing of the engine is copied into a site.
#
# EACH SITE IS ITS OWN UNIX USER (SM1361 R1; rulings 359-362). A numeric uid from
# /srv/sites/uids.conf, gid = uid, no passwd entry. This supervisor is the one root
# process, and it is not a place a site's code runs: every step that touches a site or
# runs its code goes through lazysite-spawn (the SPAWN variable), which becomes the site's
# uid for install.pl and the rest, starts the pool and the runtime as root so that they
# bind their socket and drop to the site's uid themselves, and runs nginx and the waker as
# the web server's user. This script reads nothing inside a site's folder: root holds no
# capability that would let it (no DAC_OVERRIDE), and what a site writes is not trusted.
# The files it shares with the waker and nginx are the web server's group's (umask 007).
#
# A SITE STARTS ON ITS FIRST REQUEST (SM1477; rulings 332, 333). A site that is
# already installed is not started with the container: it is `idle`, and
# lazysite-waker holds its socket (RUN/NAME.sock). The first request to it is held
# there while one instance starts, and answered when it is up; a request held
# longer than the budget gets a 503 with Retry-After. At most LAZYSITE_MAX_STARTS
# sites start at once; the rest wait their turn. A site with no request for
# LAZYSITE_IDLE_SECONDS (900) has its pool stopped and its socket held again. Its
# runtime (lazysited, which runs the scheduled jobs and sends the notices) is
# stopped with it only when the daemon extension is off for the site: a site that
# has the runtime on keeps it, so a scheduled job on an idle site still runs. A
# site named in /srv/sites/always-on.conf (lazysite-sites always-on) starts with the
# container and never stops. A site is brought to this image (install.pl) at its
# first start in this container's life, not at every wake.
# LAZYSITE_ON_DEMAND=0 starts every listed site with the container, as before.
#
# A crashed pool is restarted for that site alone, with backoff; five crashes in
# ten minutes leave it `crashed` (503) until `lazysite-sites restart NAME`. The
# container ends only when nginx or this supervisor does (ruling 208).
#
# The paths and binaries are variables only so that the test can run this
# script against stubs; the defaults are the image's.
set -u

# What this makes is the web server's group's, and nobody else's: the run directory is
# shared with the waker and nginx, which are in that group (this process is too).
umask 007

ENGINE=${LAZYSITE_ENGINE:-/usr/share/lazysite}
SITES=${LAZYSITE_SITES:-/srv/sites}
CONF=$SITES/sites.conf
REDIRECTS=$SITES/redirects.conf
RUN=${LAZYSITE_RUN_DIR:-/run/lazysite}
STATUS=$RUN/status
NGINX_DIR=${LAZYSITE_NGINX_DIR:-/tmp/nginx/sites}
# SM1629: the pool conf of each site, laid before its runtime and pool start. The place is fixed:
# $SITES/.pools (POOLS_ROOT; LAZYSITE_CONTAINER_POOLS moves it, and is for tests only). It is in the
# volume, not in $RUN: $RUN is root's and the web server's group's (mode 2770), which a site's user
# is not in, and lazysited and `lazysite check` read the conf as that user. Each site has its own
# directory, POOLS_ROOT/NAME, root's and the site's group's (0750), holding NAME.conf (0640, the same
# group): the volume's directory and POOLS_ROOT are 0711, so nobody lists the sites, and no process
# sees another site's conf. Every process started for a site is given LAZYSITE_POOLS_DIR (and
# LAZYSITE_CHECK_POOLS) naming its own directory. Nothing is read from an operator's
# LAZYSITE_POOLS_DIR: a hand-laid conf is not read here.
POOLS_ROOT=${LAZYSITE_CONTAINER_POOLS:-$SITES/.pools}
unset LAZYSITE_POOLS_DIR LAZYSITE_CHECK_POOLS
# SM1547 (items 4, 5): nginx's access log is a file here, never /dev/stdout. Docker gives the
# container's stdout and stderr to this process as pipes that are root's and mode 0600, and nginx
# runs as the web server's user, which cannot open them by path: its logs and its `nginx -t`
# failed on that. The file is the web server's group's; a root `tail` (log_forward) carries it
# to the container's stdout. nginx's error log stays `stderr`, the descriptor it inherits.
LOG_DIR=${LAZYSITE_NGINX_LOG_DIR:-${NGINX_DIR%/*}/log}
ACCESS_LOG=$LOG_DIR/access.log
TAIL=${LAZYSITE_TAIL:-tail}
LOG_MAX=${LAZYSITE_LOG_MAX_BYTES:-8388608}
PERL=${LAZYSITE_PERL:-perl}
NGINX=${LAZYSITE_NGINX:-nginx}
SPAWN=${LAZYSITE_SPAWN:-$ENGINE/installers/docker/lazysite-spawn}
PORT=${LAZYSITE_PORT_INTERNAL:-8080}
WORKERS=${LAZYSITE_WORKERS:-2}
DAEMON_RETRY=${LAZYSITE_DAEMON_RETRY:-300}
DAEMON_FAIL_WAIT=${LAZYSITE_DAEMON_FAIL_WAIT:-5}
DAEMON_LONG_RUN=${LAZYSITE_DAEMON_LONG_RUN:-60}
BACKOFF=${LAZYSITE_BACKOFF:-5}
CRASH_LIMIT=${LAZYSITE_CRASH_LIMIT:-5}
CRASH_WINDOW=${LAZYSITE_CRASH_WINDOW:-600}
POOL_WAIT=${LAZYSITE_POOL_WAIT:-60}
CURL=${LAZYSITE_CURL:-curl}
TIMEOUT=${LAZYSITE_TIMEOUT:-timeout}
# nginx's own pid file (the `pid` of nginx.conf): written once nginx can take a signal.
NGINX_PIDFILE=${LAZYSITE_NGINX_PIDFILE:-/tmp/nginx/nginx.pid}
NGINX_READY_WAIT=${LAZYSITE_NGINX_READY_WAIT:-30}
RELOAD_WANTED=0
RELOAD_LOGGED=0
RELOAD_SINCE=0
NGINX_READY_PID=0
# SM1623: the container is healthy only when nginx has loaded a block for every listed site.
# Each reconcile writes a generation number into the default server block (an
# X-Lazysite-Generation header) before it asks nginx to reload; the health location answers 503
# until $RUN/ready exists; ready_check writes that file once nginx itself reports a generation
# at least that of the first reconcile. READY_GEN counts the blocks written, READY_WANT is the
# generation that first covers every listed site, READY is 1 once the file is written.
READY_GEN=0
READY_WANT=0
READY=0
ON_DEMAND=${LAZYSITE_ON_DEMAND:-1}
IDLE_SECONDS=${LAZYSITE_IDLE_SECONDS:-900}
MAX_STARTS=${LAZYSITE_MAX_STARTS:-4}
WAKE_BUDGET=${LAZYSITE_WAKE_BUDGET:-60}
WAKE_PENDING=${LAZYSITE_WAKE_PENDING:-64}
WAKER=${LAZYSITE_WAKER:-$ENGINE/installers/docker/lazysite-waker}
ALWAYS_ON=$SITES/always-on.conf
# Where a pool binds: beside the held socket when sites start on demand, and moved
# over it once the pool accepts, so the path never has a gap.
if [ "$ON_DEMAND" = 1 ]; then POOL_RUN=$RUN/live; else POOL_RUN=$RUN; fi
TEMPLATE=$ENGINE/installers/nginx/vhost-one-rule-pool.conf.example

log() { printf 'lazysite: %s\n' "$*" >&2; }

# SM1604: the runtime's retry settings are positive whole numbers, or the default is used
# and the log says so (a delay of 0 would be the loop this setting exists to stop).
for _v in DAEMON_RETRY:300 DAEMON_FAIL_WAIT:5 DAEMON_LONG_RUN:60; do
    _n=${_v%%:*}
    _d=${_v#*:}
    if [[ ${!_n} =~ ^[1-9][0-9]*$ ]]; then continue; fi
    log "LAZYSITE_$_n='${!_n}' is not a positive whole number of seconds; using $_d"
    printf -v "$_n" '%s' "$_d"
done
unset _v _n _d
[ "$DAEMON_FAIL_WAIT" -le "$DAEMON_RETRY" ] || DAEMON_FAIL_WAIT=$DAEMON_RETRY

# SM1547 (items 1 and 3): the container holds no CAP_KILL, so root cannot signal a process of
# another user (nginx, the waker, a pool or a runtime after it dropped to its site's uid), and
# no process of another user can signal root. What this does instead:
#   - whether a process is there is read from /proc (kill -0 would be refused for another user's);
#   - a signal is sent by the process's own user: lazysite-spawn becomes that user (SETUID, which
#     the container keeps) and signals from there. Root signals its own children directly.
#   - the waker does not signal the supervisor: it writes files, and the supervisor looks for them.
# alive PID: the process exists and is not a zombie.
alive() {
    local k v
    [ -r "/proc/$1/status" ] || return 1
    while read -r k v; do
        if [ "$k" = State: ]; then
            # An explicit status: a bare `return` in a trap handler answers with the status from
            # before the trap.
            [ "${v:0:1}" != Z ] && return 0
            return 1
        fi
    done 2> /dev/null < "/proc/$1/status"
    return 1
}

# sigpid SIGNAL PID [AS]: AS is `front` (the web server's user) or a site's name; without it only
# a process of this user can be signalled. Fails when the signal was not sent.
sigpid() {
    local sig=$1 pid=$2 as=${3:-}
    local -a via
    alive "$pid" || return 1
    kill "-$sig" "$pid" 2> /dev/null && return 0
    alive "$pid" || return 1
    [ -n "$as" ] || return 1
    if [ "$as" = front ]; then via=(front --); else via=(run "$as" --); fi
    "$TIMEOUT" 10 "${SPAWNER[@]}" "${via[@]}" "$PERL" -e 'exit( kill( $ARGV[0], $ARGV[1] ) ? 0 : 1 )' "$sig" "$pid" 2> /dev/null
}

# Every background job of this shell, told SIGNAL; the web server's two, nginx and the waker, by
# its user. The jobs of a site's supervisor are its pool and runtime: told as that site.
job_signal() {    # SIGNAL
    local p
    for p in $(jobs -rp); do
        if [ "$p" = "${NGINX_PID:-0}" ] || [ "$p" = "${WAKER_PID:-0}" ]; then sigpid "$1" "$p" front; else sigpid "$1" "$p"; fi
    done
}
site_jobs_signal() {    # NAME SIGNAL
    local p
    for p in $(jobs -p); do sigpid "$2" "$p" "$1"; done
}

# The spawner, and what is asked of it (rulings 359-362).
SPAWNER=("$PERL" "$SPAWN")
spawn() { "${SPAWNER[@]}" "$@"; }
site_run() {    # NAME COMMAND...: the command, as that site's user
    local n=$1
    shift
    LAZYSITE_POOLS_DIR="$POOLS_ROOT/$n" LAZYSITE_CHECK_POOLS="$POOLS_ROOT/$n" spawn run "$n" -- "$@"
}

# The group install.pl is told is the site's, and `lazysite-sites check` expects the same: asked of
# the spawner, which is the one place that says it (SM1603).
# An empty answer is a refusal: an empty group would be passed on as "no group named".
serving_group() {    # NAME
    local g
    g=$(spawn group "$1") || return 1
    [ -n "$g" ] || return 1
    printf '%s' "$g"
}

# A site that has been brought to an image is known by a file of ours, outside its folder
# (this process reads nothing inside one); a site that has not been moved to its own uid
# yet is also known by its install state, which is readable while the folder is www-data's.
site_installed() {    # NAME
    [ -f "$SITES/.installed/$1" ] || [ -f "$SITES/$1/html-lazysite/.install-state.json" ]
}

# The version of a JSON file's top-level "version" key, or nothing. A file in a site is
# read as the site: what it holds is the site's to write.
json_version() {    # FILE [SITE]
    local -a as=()
    [ -z "${2:-}" ] || as=(site_run "$2")
    "${as[@]}" "$PERL" -MJSON::PP -e '
        local $/; open my $fh, "<", $ARGV[0] or exit 0;
        my $d = eval { JSON::PP::decode_json(<$fh>) } or exit 0;
        print $d->{version} // "";
    ' "$1"
}

image_version() {
    local v=""
    if [ -f "$ENGINE/release-manifest.json" ]; then
        v=$(json_version "$ENGINE/release-manifest.json")
    fi
    if [ -z "$v" ] && [ -f "$ENGINE/VERSION" ]; then
        v=$(tr -d '[:space:]' < "$ENGINE/VERSION")
    fi
    printf '%s' "$v"
}

# -1, 0 or 1: is version A below, at or above version B (numeric, dot by dot;
# a pre-release suffix is ignored).
vercmp() {
    "$PERL" -e '
        my @a = map { /^(\d+)/ ? $1 : 0 } split /\./, $ARGV[0];
        my @b = map { /^(\d+)/ ? $1 : 0 } split /\./, $ARGV[1];
        for my $i ( 0 .. ( $#a > $#b ? $#a : $#b ) ) {
            my $c = ( $a[$i] // 0 ) <=> ( $b[$i] // 0 );
            if ($c) { print $c; exit 0 }
        }
        print 0;
    ' "$1" "$2"
}

signal_supervisor() {
    local pid
    pid=$(cat "$RUN/supervisor.pid" 2> /dev/null) || return 0
    kill -USR1 "$pid" 2> /dev/null || true
}

status_set() {    # NAME STATE [WHY]
    mkdir -p "$STATUS"
    printf '%s\t%s\n' "$2" "${3:-}" > "$STATUS/$1.tmp"
    mv "$STATUS/$1.tmp" "$STATUS/$1"
    log "site $1: $2${3:+ - $3}"
    # A start is over when the site leaves `starting`: its slot is free, and the
    # supervisor looks for the next site waiting (SM1477).
    if [ "$2" != starting ] && [ -e "$RUN/starting/$1" ]; then
        rm -f "$RUN/starting/$1"
        signal_supervisor
    fi
}

# The sites.conf lines, as "NAME DOMAIN [ALIAS...]". A malformed line is named
# and left out; it never stops the other sites.
read_sites() {
    [ -f "$CONF" ] || return 0
    local name domains
    while read -r name domains; do
        case "$name" in '' | '#'*) continue ;; esac
        if ! [[ $name =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || [ -z "$domains" ] \
            || ! [[ $domains =~ ^[A-Za-z0-9.\ -]+$ ]]; then
            log "sites.conf: '$name $domains' is not NAME DOMAIN [ALIAS...] - left out"
            continue
        fi
        printf '%s %s\n' "$name" "$domains"
    done < "$CONF"
}

# The version of the install state a backup holds, or nothing. A backup's name
# says the version it was taken BEFORE; a reinstall's backup holds that same
# version, so only what is inside says whether this image can run it. The
# installer writes its members with their absolute names (create_backup).
backup_version() {    # BACKUP STATE_PATH SITE
    site_run "$3" tar --absolute-names -xzOf "$1" "$2" 2> /dev/null | "$PERL" -MJSON::PP -e '
        local $/; my $d = eval { JSON::PP::decode_json(<STDIN>) } or exit 0;
        print $d->{version} // "";'
}

# The restore command for a site refused as newer than this image: each backup
# that holds a version this image can run, the newest last.
restore_hint() {    # NAME STATE_VERSION IMAGE_VERSION
    local b v found=0 state=$SITES/$1/html-lazysite/.install-state.json
    # The backups are listed, and read, as the site: its folder is not root's to look in.
    while read -r b; do
        [ -n "$b" ] || continue
        v=$(backup_version "$b" "$state" "$1")
        [ -n "$v" ] || continue
        [ "$(vercmp "$v" "$3")" -le 0 ] || continue
        found=1
        log "  restore it with:  lazysite-sites restore $1 $b   (it holds $v)"
    done < <(site_run "$1" find "$SITES/$1/html-lazysite/backups" -maxdepth 1 -name 'lazysite-backup-*.tar.gz' 2> /dev/null | sort)
    if [ "$found" -eq 0 ]; then
        log "  no backup in $SITES/$1/html-lazysite/backups holds a version this image ($3) can run;"
        log "  run the site on an image at $2 or later"
    fi
}

# SM1629: what a site's pool is started with, computed once: the conf and the pool's environment both
# read these. Sets the caller's pool_docroot, pool_front, pool_cgibin, pool_socket and pool_workers
# (the caller declares them local). CONTAINER=1 is in the conf only: it says to `lazysite check` that
# the pool is the container's, and SOCKET= where its socket is.
pool_values() {    # NAME
    pool_docroot=$SITES/$1/html
    pool_front=1
    pool_cgibin=$ENGINE
    # Where it serves: an on-demand pool binds in $POOL_RUN and is moved to $RUN once it
    # accepts (site_live), so $RUN/NAME.sock is the socket a serving site has either way.
    pool_socket=$RUN/$1.sock
    pool_workers=$WORKERS
}

# SM1629: lay NAME's pool conf: its directory made (root's, the site's group's, 0750), and the conf
# written in one step (a temp file, then a rename), 0640 in the same group.
pool_conf_lay() {    # NAME DOCROOT FRONT_DOOR CGIBIN SOCKET WORKERS
    local dir=$POOLS_ROOT/$1 g tmp
    tmp=$dir/.$1.conf.$$
    g=$(serving_group "$1") || return 1
    { mkdir -p "$dir" 2> /dev/null && chgrp "$g" "$dir" && chmod 0750 "$dir"; } || return 1
    if printf 'CONTAINER=1\nDOCROOT=%s\nFRONT_DOOR=%s\nCGIBIN=%s\nSOCKET=%s\nWORKERS=%s\n' "$2" "$3" "$4" "$5" "$6" > "$tmp" 2> /dev/null \
        && chgrp "$g" "$tmp" && chmod 0640 "$tmp" && mv -f "$tmp" "$dir/$1.conf"; then
        return 0
    fi
    rm -f "$tmp"
    return 1
}

# A failed write is said once for a site's supervisor (conf_warned is its local), not at every pool restart.
pool_conf_or_warn() {    # NAME
    pool_conf_lay "$1" "$pool_docroot" "$pool_front" "$pool_cgibin" "$pool_socket" "$pool_workers" && return 0
    [ "$conf_warned" -eq 1 ] && return 0
    conf_warned=1
    log "site $1: its pool conf could not be written in $POOLS_ROOT/$1; the pool starts, but a warm-fork parent of an extension endpoint will not"
}

# A site's conf and its directory, taken away (they hold nothing else).
pool_conf_drop() {    # NAME
    rm -f "$POOLS_ROOT/$1/$1.conf" "$POOLS_ROOT/$1/.$1.conf".*
    rmdir "$POOLS_ROOT/$1" 2> /dev/null || true
}

# Bring one site to this image. 0 = serve it; 1 = refused (the status says why).
# SM1547 item 6: what the health check refused, by its own words (the FAIL lines, with the
# file a refusal names), so the status is not "a failure" and nothing more.
health_failures() {    # NAME
    local out
    local group
    # SM1629: the check reads the site's conf, as `lazysite-sites check` does, so it is laid first.
    local pool_docroot pool_front pool_cgibin pool_socket pool_workers
    pool_values "$1"
    pool_conf_lay "$1" "$pool_docroot" "$pool_front" "$pool_cgibin" "$pool_socket" "$pool_workers" || true
    group=$(serving_group "$1") || {
        printf '%s' "the site's group could not be read (lazysite-spawn group $1 said nothing)"
        return 0
    }
    out=$(site_run "$1" "$PERL" "$ENGINE/tools/lazysite-check.pl" --docroot "$SITES/$1/html" --cgibin "$ENGINE" --group "$group" 2> /dev/null \
        | grep -F ' FAIL ]' | head -n 3 | tr '\n\t' '  ')
    printf '%s' "${out:-no FAIL line was read back}"
}

install_site() {    # NAME DOMAIN
    local name=$1 domain=$2 dir=$SITES/$1
    local docroot=$dir/html state=$dir/html-lazysite/.install-state.json
    local image installed mode cmp rc uid
    image=$(image_version)
    if [ -z "$image" ]; then
        status_set "$name" refused "this image's version cannot be read from $ENGINE"
        return 1
    fi
    # The site's uid, and its folder, made its own (ruling 361: a site that was www-data's
    # is moved here, at its first start, before anything of it runs).
    if ! uid=$(spawn prepare "$name"); then
        status_set "$name" refused "its uid and folder could not be made ready - see the lines above, and run: lazysite-sites restart $name"
        return 1
    fi
    if ! site_run "$name" test -f "$state"; then
        mode=provision
    else
        installed=$(json_version "$state" "$name")
        if [ -z "$installed" ]; then
            status_set "$name" refused "its install state cannot be read ($state) - run: lazysite-sites check $name"
            return 1
        fi
        cmp=$(vercmp "$installed" "$image")
        case "$cmp" in
            -1) mode=upgrade ;;
            0) mode=reinstall ;;
            *)
                # The hint first: the state is what a reader waits on.
                log "site $name: at $installed, newer than this image ($image)"
                restore_hint "$name" "$installed" "$image"
                status_set "$name" refused "it is at $installed and this image is $image - an older engine is never run on newer state"
                return 1
                ;;
        esac
    fi
    local sgroup
    if ! sgroup=$(serving_group "$name"); then
        status_set "$name" refused "the group the site is run in could not be read (lazysite-spawn group $name said nothing) - run: lazysite-sites restart $name"
        return 1
    fi
    local args=(--docroot "$docroot" --cgibin "$ENGINE" --mode "$mode" --engine shared
        --serving-group "$sgroup")
    if [ "$mode" = provision ]; then
        args+=(--domain "$domain")
    fi
    if [ "$mode" = upgrade ]; then
        args+=(--force)
    fi
    log "site $name: $mode"
    site_run "$name" "$PERL" "$ENGINE/install.pl" "${args[@]}" >&2
    rc=$?
    case "$rc" in
        0) ;;
        4)
            status_set "$name" refused "installed, and its health check named a failure: $(health_failures "$name") - run: lazysite-sites check $name"
            return 1
            ;;
        *)
            status_set "$name" refused "install.pl $mode failed (exit $rc) - see the lines above, and run: lazysite-sites check $name"
            return 1
            ;;
    esac
    if [ "$mode" = provision ]; then
        log "site $name has no account yet: lazysite-sites sysop $name NAME"
    fi
    mkdir -p "$SITES/.installed" && : > "$SITES/.installed/$name"
    return 0
}

# nginx: one server block per site, from the one-rule pool template, or a 503
# for a site that is not serving.
vhost_serve() {    # NAME DOMAIN [ALIAS...]
    local name=$1
    shift
    # The template's comments are its documentation, and name the placeholders.
    # When sites start on demand, a second access log of one byte a request is what
    # lazysite-waker reads the last request's time from (nginx.conf names its format).
    local -a activity=()
    if [ "$ON_DEMAND" = 1 ]; then
        activity=(-e "/^[[:space:]]*access_log [^ ]*access\\.log;/a\\    access_log $RUN/activity/$name.log lazysite_activity;")
    fi
    sed -e '/^[[:space:]]*#/d' \
        -e "s#server_name __DOMAIN__;#server_name $*;#" \
        -e "s#/run/lazysite/__DOMAIN__\.sock#$RUN/$name.sock#" \
        -e "s#/var/log/nginx/__DOMAIN__\.access\.log#$ACCESS_LOG#" \
        -e "s#/var/log/nginx/__DOMAIN__\.error\.log#stderr#" \
        -e "s#__DOCROOT__#$SITES/$name/html#g" \
        -e "s#__PORT__#$PORT#g" \
        "${activity[@]}" "$TEMPLATE" > "$NGINX_DIR/$name.conf.tmp" || return 1
    if grep -q '__[A-Z]*__' "$NGINX_DIR/$name.conf.tmp"; then
        log "site $name: the vhost template left a placeholder unfilled"
        rm -f "$NGINX_DIR/$name.conf.tmp"
        return 1
    fi
    mv "$NGINX_DIR/$name.conf.tmp" "$NGINX_DIR/$name.conf"
}

vhost_refuse() {    # NAME DOMAIN [ALIAS...]
    local name=$1
    shift
    # Its logs named, as every block this writes names them: a block without one
    # inherits nginx's compiled-in /var/log/nginx/access.log, which the
    # read-only root cannot open - the reload was refused, the old
    # configuration kept, and the site answered the default server's 404.
    printf 'server {\n    listen %s;\n    server_name %s;\n    default_type text/plain;\n    access_log %s;\n    error_log stderr;\n    add_header X-Lazysite-Site-State refused always;\n    return 503 "This site is not serving. Its operator: lazysite-sites status\\n";\n}\n' \
        "$PORT" "$*" "$ACCESS_LOG" > "$NGINX_DIR/$name.conf"
}

# SM1361: a host that moved to its own domain answers 301 to the new one, from
# sites.conf's neighbour redirects.conf ("OLDHOST NEWHOST" per line). Behind the
# operator's TLS proxy the new address is https.
vhost_redirects() {
    local old new f
    for f in "$NGINX_DIR"/redirect-*.conf; do [ -e "$f" ] && rm -f "$f"; done
    [ -f "$REDIRECTS" ] || return 0
    while read -r old new; do
        case "$old" in '' | '#'*) continue ;; esac
        if ! [[ $old =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || ! [[ $new =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]]; then
            log "redirects.conf: '$old $new' is not OLDHOST NEWHOST - left out"
            continue
        fi
        printf 'server {\n    listen %s;\n    server_name %s;\n    access_log %s;\n    error_log stderr;\n    return 301 https://%s$request_uri;\n}\n' \
            "$PORT" "$old" "$ACCESS_LOG" "$new" > "$NGINX_DIR/redirect-$old.conf"
    done < "$REDIRECTS"
}

vhost_default() {
    # SM1623: health is 503 until $RUN/ready exists (written by ready_check, after nginx has
    # loaded the blocks of every listed site). The generation header is on every answer.
    printf 'server {\n    listen %s default_server;\n    server_name _;\n    add_header X-Lazysite-Site-State none always;\n    add_header X-Lazysite-Generation %s always;\n    location = /lazysite-health { if (!-f %s/ready) { return 503; } return 204; }\n    location / { return 404; }\n    access_log %s;\n    error_log stderr;\n}\n' \
        "$PORT" "$READY_GEN" "$RUN" "$ACCESS_LOG" > "$NGINX_DIR/00-default.conf.tmp" \
        && mv "$NGINX_DIR/00-default.conf.tmp" "$NGINX_DIR/00-default.conf"
}

# Ruling 206: a configuration nginx will not load is a fault, never a silence.
# A HUP alone told nobody when nginx refused the new blocks and served the old
# ones: the sites it had just refused answered as though they were not there.
# So the configuration is tested first; a refusal is logged with nginx's own
# words, kept in run/nginx-config for `lazysite-sites status` to name, and the
# running configuration is left as it was.
#
# n971: and a reload is only ever signalled to an nginx that can take it. nginx installs its
# signal handlers after it has read its configuration, and only then writes its pid file
# (NGINX_PIDFILE, the `pid` of nginx.conf); a HUP before that kills it with the default
# action, and the container stops every site. So the signal goes to the pid read from that
# file, once the file names nginx's own process (the one started here, or a child of it); a
# reload asked for earlier is kept, and sent by the main loop as soon as the file appears.
#
# Sets NGINX_READY_PID and returns 0 once nginx's pid file names nginx's own process.
nginx_ready() {
    local p stat
    [ "$NGINX_PID" -gt 0 ] || return 1
    p=$(cat "$NGINX_PIDFILE" 2> /dev/null) || return 1
    case "$p" in '' | *[!0-9]*) return 1 ;; esac
    alive "$p" || return 1
    if [ "$p" -ne "$NGINX_PID" ]; then
        stat=$(cat "/proc/$p/stat" 2> /dev/null) || return 1
        stat=${stat##*) }
        # shellcheck disable=SC2086
        set -- $stat
        [ "${2:-}" = "$NGINX_PID" ] || return 1
    fi
    NGINX_READY_PID=$p
    return 0
}

# Sends the HUP that was asked for, if nginx is ready for it. Otherwise it is kept, and said
# once, by name, if nginx is still not ready after NGINX_READY_WAIT seconds. Never signals a
# pid nginx has not named itself.
nginx_signal() {
    [ "$RELOAD_WANTED" -eq 1 ] || return 0
    if nginx_ready; then
        RELOAD_WANTED=0
        RELOAD_LOGGED=0
        sigpid HUP "$NGINX_READY_PID" front || true
        return 0
    fi
    if [ "$RELOAD_LOGGED" -eq 0 ] && [ $((SECONDS - RELOAD_SINCE)) -ge "$NGINX_READY_WAIT" ]; then
        RELOAD_LOGGED=1
        log "nginx has not written its pid file $NGINX_PIDFILE in ${NGINX_READY_WAIT}s; the reload waits for it and nothing is signalled"
    fi
    return 0
}

nginx_reload() {
    local out
    # $RUN/nginx.pid is the pid of the nginx this supervisor started (no reader but this one);
    # without it no nginx was started, and there is nothing to reload.
    [ -s "$RUN/nginx.pid" ] || return 0
    # `nginx -t` makes the temp directories nginx then uses, so it is run as nginx is.
    if ! out=$("$TIMEOUT" 30 "${SPAWNER[@]}" front -- "$NGINX" -t -q 2>&1); then
        out=$(printf '%s' "$out" | tr '\n' ' ')
        printf 'refused\t%s\n' "$out" > "$RUN/nginx-config"
        log "nginx refused the new configuration and still serves the last one it loaded: $out"
        return 1
    fi
    rm -f "$RUN/nginx-config"
    [ "$RELOAD_WANTED" -eq 1 ] || RELOAD_SINCE=$SECONDS
    RELOAD_WANTED=1
    nginx_signal
}

# nginx's own address, for probing it from inside the container.
probe_url() {
    case "$PORT" in
        *:*) printf 'http://%s/' "$PORT" ;;
        *) printf 'http://127.0.0.1:%s/' "$PORT" ;;
    esac
}

# Is a starting site live? 0: its pool accepts on its socket and nginx serves
# its own block for its host (no X-Lazysite-Site-State header, which only the
# 503 and the default blocks send). 1: the pool exited. 2: the pool did not
# accept within POOL_WAIT seconds. 3: nginx refused the configuration, or did
# not serve the block in time. For 2 and 3 the reason is left in
# run/live-NAME.
site_live() {    # NAME POOLPID HOST
    local name=$1 pid=$2 host=$3 i hdr limit=$((POOL_WAIT * 10))
    for ((i = 0; i < limit; i++)); do
        alive "$pid" || return 1
        # Bounded: a pool that listens and never accepts fills its backlog, and
        # a bare connect then waits for ever.
        if "$TIMEOUT" 3 "$PERL" -MIO::Socket::UNIX \
            -e 'exit( IO::Socket::UNIX->new( Peer => $ARGV[0], Timeout => 2 ) ? 0 : 1 )' \
            "$POOL_RUN/$name.sock" 2> /dev/null; then
            break
        fi
        sleep 0.1
    done
    if [ "$i" -ge "$limit" ]; then
        printf 'its pool did not accept connections on %s within %ss' "$POOL_RUN/$name.sock" "$POOL_WAIT" > "$RUN/live-$name"
        return 2
    fi
    if [ "$ON_DEMAND" = 1 ]; then
        # SM1477: the pool takes the held socket's path in one step (a rename
        # replaces it, so there is no instant with no socket there), and the waker
        # then relays what it held to it. The server block was loaded when the site
        # was listed, so there is nothing to reload.
        if ! mv -f "$POOL_RUN/$name.sock" "$RUN/$name.sock"; then
            printf 'its socket could not be moved to %s' "$RUN/$name.sock" > "$RUN/live-$name"
            return 2
        fi
        rm -f "$RUN/guard/$name"
    elif ! nginx_reload; then
        printf 'nginx refused the configuration that serves it (lazysite-sites status names why)' > "$RUN/live-$name"
        return 3
    fi
    for ((i = 0; i < 300; i++)); do
        alive "$pid" || return 1
        hdr=$("$CURL" -s -m 5 -o /dev/null -D - -H "Host: $host" "$(probe_url)" 2> /dev/null)
        if [ -n "$hdr" ] && ! printf '%s\n' "$hdr" | grep -qi '^X-Lazysite-Site-State:'; then
            return 0
        fi
        sleep 0.1
    done
    printf 'nginx did not serve its block for %s within 30s' "$host" > "$RUN/live-$name"
    return 3
}

# A pool told to stop: up to 30 s for it to go, then it is ended.
reap_pool() {    # PID NAME
    local pid=$1 i
    for ((i = 0; i < 300; i++)); do
        alive "$pid" || break
        sleep 0.1
    done
    sigpid KILL "$pid" "$2" || true
    wait "$pid" 2> /dev/null || true
}

# Does the site's runtime have a reason to run (the daemon extension is on)?
# lazysited itself answers, so the answer is the one it would act on.
daemon_wanted() {    # NAME
    LAZYSITE_POOLS_DIR="$POOLS_ROOT/$1" LAZYSITE_CHECK_POOLS="$POOLS_ROOT/$1" "$TIMEOUT" 60 "${SPAWNER[@]}" daemon "$1" -- "$PERL" "$ENGINE/tools/lazysited.pl" --docroot "$SITES/$1/html" --wanted > /dev/null 2>&1
}

# One site's pool and runtime, supervised. Runs in its own background process
# (its pid is $RUN/sites/NAME.pid); TERM stops both. When sites start on demand
# (SM1477) it also brings the site to this image at its first start in this
# container's life, and on USR1 stops the pool (the site went idle) and waits,
# with the runtime still up when the site has the daemon extension on, for USR2
# (the site is wanted again); with the extension off it ends.
site_supervisor() {    # NAME DOMAIN [ALIAS...]
    local name=$1
    local docroot=$SITES/$1/html
    local pool=0 daemon=0 stopping=0 idling=0 resume=0 rc now
    # SM1629: what the pool is started with, computed once: the conf and the pool's environment both
    # read these.
    local pool_docroot pool_front pool_cgibin pool_socket pool_workers conf_warned=0
    pool_values "$name"
    local -a crashes=()
    rm -f "$RUN/runtime/$name" "$RUN/backoff/$name"
    # TERM stops every job this process has started, by the job table and not by $pool and
    # $daemon: a signal that arrives between `&` and the `pool=$!` that follows would find
    # the variable still 0, and the pool and the runtime would outlive this process (n966).
    # shellcheck disable=SC2064,SC2016
    trap 'stopping=1; site_jobs_signal "$name" TERM' TERM INT
    trap 'idling=1; [ "$pool" -gt 0 ] && sigpid TERM "$pool" "$name"' USR1
    trap 'resume=1' USR2

    if [ "$ON_DEMAND" = 1 ] && [ ! -e "$RUN/installed/$name" ]; then
        if ! install_site "$name" "$2"; then
            shift
            rm -f "$RUN/guard/$name"
            vhost_refuse "$name" "$@"
            nginx_reload
            return 0
        fi
        : > "$RUN/installed/$name"
        [ "$stopping" -eq 1 ] && return 0
    fi
    [ "$stopping" -eq 1 ] && return 0

    # SM1629: laid before the runtime starts too: lazysited asks pool_conf_for for the conf of the site.
    pool_conf_or_warn "$name"

    (
        # shellcheck disable=SC2016
        trap 'site_jobs_signal "$name" TERM; exit 0' TERM INT
        # SM1604: a runtime that fails soon after it starts is tried again after a delay that
        # doubles (DAEMON_FAIL_WAIT, 5 s, up to DAEMON_RETRY), so a fault that a retry cannot
        # mend is not tried every five seconds for ever, per site; one that ran for
        # DAEMON_LONG_RUN seconds (60) starts the delay again, and so does `lazysite-sites
        # restart NAME`, which ends this supervisor: RUN/backoff/NAME tells it there is a delay.
        local wait_s=$DAEMON_FAIL_WAIT began
        while :; do
            began=$SECONDS
            LAZYSITE_POOLS_DIR="$POOLS_ROOT/$name" LAZYSITE_CHECK_POOLS="$POOLS_ROOT/$name" "${SPAWNER[@]}" daemon "$name" -- "$PERL" "$ENGINE/tools/lazysited.pl" --docroot "$docroot" &
            child=$!
            wait "$child"
            rc=$?
            if [ $((SECONDS - began)) -ge "$DAEMON_LONG_RUN" ]; then
                wait_s=$DAEMON_FAIL_WAIT
                rm -f "$RUN/backoff/$name"
            fi
            # Ruling 218 (SM1417): exit 4 is lazysited refusing because a
            # service state file under the site's daemon/ cannot be told. A
            # restart cannot repair a file, so the runtime stays down - named
            # in the log and in `lazysite-sites status` - until it is repaired
            # and the site restarted. The pool serves on.
            if [ "$rc" -eq 4 ]; then
                printf 'down\tits runtime refused: a state file in %s cannot be read - see lazysite-sites check %s, repair the file, then lazysite-sites restart %s\n' \
                    "$SITES/$name/html-lazysite/daemon" "$name" "$name" > "$RUN/runtime/$name"
                log "site $name: its runtime (lazysited) refused, exit 4: a state file in $SITES/$name/html-lazysite/daemon cannot be read; it is not restarted - repair the file, then: lazysite-sites restart $name"
                exit 0
            fi
            if [ "$rc" -eq 0 ]; then
                rm -f "$RUN/backoff/$name"
                sleep "$DAEMON_RETRY" &
            else
                mkdir -p "$RUN/backoff" && : > "$RUN/backoff/$name"
                sleep "$wait_s" &
                wait_s=$((wait_s * 2))
                [ "$wait_s" -le "$DAEMON_RETRY" ] || wait_s=$DAEMON_RETRY
            fi
            child=$!
            wait "$child"
        done
    ) &
    daemon=$!

    local delay=$BACKOFF
    while :; do
        # Told to stop before this pool was started (or while the last one was): none starts.
        [ "$stopping" -eq 1 ] && break
        # The spawner makes USER (the site's uid:gid) and GROUP (the web server's) the
        # pool's: a pool is started no other way, and never for a name with no uid.
        # SM1512 R2 (n969): RELAY_NICE reaches the launcher and is applied to a relay's child. CPU_QUOTA and
        # MEMORY_MAX are passed so the launcher can check them and say they are ignored: there is no systemd here.
        # SM1629: one source for the conf and the pool's environment.
        pool_conf_or_warn "$name"
        ( export DOCROOT="$pool_docroot" FRONT_DOOR="$pool_front" CGIBIN="$pool_cgibin" WORKERS="$pool_workers" \
            LAZYSITE_POOLS_DIR="$POOLS_ROOT/$name" LAZYSITE_CHECK_POOLS="$POOLS_ROOT/$name" RELAY_NICE="${LAZYSITE_RELAY_NICE:-}" CPU_QUOTA="${LAZYSITE_CPU_QUOTA:-}" MEMORY_MAX="${LAZYSITE_MEMORY_MAX:-}"
          exec "${SPAWNER[@]}" pool "$name" -- "$PERL" "$ENGINE/tools/lazysite-pool.pl" --instance "$name" --run-dir "$POOL_RUN" ) &
        pool=$!
        [ "$stopping" -eq 0 ] || sigpid TERM "$pool" "$name"
        # Ruling 208 Q-E: `serving` is the truth or it is not written. The
        # site is `starting` until its pool accepts on its socket AND nginx has
        # loaded the block that serves it; a pool that never accepts, or a
        # block nginx never serves, refuses the site with the reason.
        status_set "$name" starting
        site_live "$name" "$pool" "$2"
        case $? in
            0)
                [ "$ON_DEMAND" = 1 ] && touch "$RUN/activity/$name.log"
                status_set "$name" serving
                ;;
            1) ;;    # the pool exited while starting: the crash handling below
            *)
                local why
                why=$(cat "$RUN/live-$name" 2> /dev/null)
                rm -f "$RUN/live-$name"
                status_set "$name" refused "$why - run: lazysite-sites check $name, then lazysite-sites restart $name"
                sigpid TERM "$pool" "$name"
                wait "$pool" 2> /dev/null
                pool=0
                shift
                rm -f "$RUN/guard/$name"
                vhost_refuse "$name" "$@"
                nginx_reload
                break
                ;;
        esac
        wait "$pool"
        rc=$?
        # A signal this process traps ends `wait` with the pool still running.
        while [ "$idling" -eq 0 ] && [ "$stopping" -eq 0 ] && alive "$pool"; do
            wait "$pool"
            rc=$?
        done
        if [ "$idling" -eq 1 ]; then
            reap_pool "$pool" "$name"
            pool=0
            idling=0
            rm -f "$POOL_RUN/$name.sock"
            [ "$stopping" -eq 1 ] && break
            if daemon_wanted "$name"; then
                status_set "$name" idle "its pool is stopped and its runtime keeps running (the daemon extension is on); it starts on the next request"
                signal_supervisor
                resume=0
                while [ "$resume" -eq 0 ] && [ "$stopping" -eq 0 ]; do
                    sleep 1 &
                    wait $!
                done
                [ "$stopping" -eq 1 ] && break
                resume=0
                continue
            fi
            status_set "$name" idle "stopped after being idle; it starts on the next request"
            signal_supervisor
            break
        fi
        pool=0
        [ "$stopping" -eq 1 ] && break
        now=$(date +%s)
        crashes+=("$now")
        local recent=() t
        for t in "${crashes[@]}"; do
            [ $((now - t)) -lt "$CRASH_WINDOW" ] && recent+=("$t")
        done
        crashes=("${recent[@]}")
        if [ "${#crashes[@]}" -ge "$CRASH_LIMIT" ]; then
            # The 503 block is in place and loaded BEFORE the status says crashed: the
            # status is what `lazysite-sites status` and its readers trust, and until the
            # reload the site's block still passes requests to the dead pool.
            local why="its pool exited $rc, ${#crashes[@]} times in ${CRASH_WINDOW}s - run: lazysite-sites check $name, then lazysite-sites restart $name"
            shift
            rm -f "$RUN/guard/$name"
            vhost_refuse "$name" "$@"
            nginx_reload
            status_set "$name" crashed "$why"
            break
        fi
        status_set "$name" restarting "its pool exited $rc; starting it again in ${delay}s"
        sleep "$delay" &
        wait $!
        [ "$stopping" -eq 1 ] && break
        delay=$((delay * 2))
        [ "$delay" -gt 300 ] && delay=300
    done
    kill -TERM "$daemon" 2> /dev/null
    wait "$daemon" 2> /dev/null
}

site_running() {    # NAME
    local pid
    # SM1611: a builtin read, not a `cat` process for every listed site on every reconcile.
    read -r pid 2> /dev/null < "$RUN/sites/$1.pid" || return 1
    alive "$pid"
}

# Is PID a child of this shell that has not exited? A child that has exited but
# is not yet reaped (this shell does not reap while it runs a signal handler) is
# not alive.
is_my_child() {    # PID
    local ppid st
    ppid=$(sed -n 's/^PPid:[[:space:]]*//p' "/proc/$1/status" 2> /dev/null)
    st=$(sed -n 's/^State:[[:space:]]*\(.\).*/\1/p' "/proc/$1/status" 2> /dev/null)
    [ "$ppid" = "$$" ] && [ "$st" != Z ]
}

site_stop() {    # NAME
    local pid
    pid=$(cat "$RUN/sites/$1.pid" 2> /dev/null) || return 0
    log "stopping site $1 (pid $pid) at ${SECONDS}s"
    # Told again each second until it is gone (a signal that arrives while the
    # site is busy with another can be missed), and ended after 30 s. Only a child
    # of this shell is signalled: a pid file can name a pid that has been reused.
    local i
    for ((i = 0; i < 300; i++)); do
        is_my_child "$pid" || break
        if [ $((i % 10)) -eq 0 ]; then kill -TERM "$pid" 2> /dev/null; fi
        sleep 0.1
    done
    if is_my_child "$pid"; then kill -KILL "$pid" 2> /dev/null; fi
    log "stopped site $1 at ${SECONDS}s"
    rm -f "$RUN/sites/$1.pid" "$RUN/runtime/$1"
}

# ---- SM1477: a site starts on its first request ----

WAKER_PID=0

start_waker() {
    "${SPAWNER[@]}" front -- "$PERL" "$WAKER" --run-dir "$RUN" --idle "$IDLE_SECONDS" --budget "$WAKE_BUDGET" \
        --max-pending "$WAKE_PENDING" &
    WAKER_PID=$!
}

# The waker is what holds an idle site's socket: with it gone, every idle site
# would answer 502. It is started again whenever the supervisor next looks.
waker_ensure() {
    [ "$ON_DEMAND" = 1 ] || return 0
    [ "${STOPPING:-0}" -eq 0 ] || return 0
    if [ "$WAKER_PID" -gt 0 ] && alive "$WAKER_PID"; then return 0; fi
    [ "$WAKER_PID" -eq 0 ] || log "the waker exited; starting it again"
    start_waker
}

# The always-on flag (ruling 333): one site name a line in always-on.conf, beside
# sites.conf. It is the operator's file (lazysite-sites always-on): a site's own
# conf cannot set it, so a site's owner cannot pin its own instance.
refresh_pins() {
    local n
    mkdir -p "$RUN/pinned"
    rm -f "$RUN"/pinned/*
    [ -f "$ALWAYS_ON" ] || return 0
    while read -r n _; do
        case "$n" in '' | '#'*) continue ;; esac
        if ! [[ $n =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]]; then
            log "always-on.conf: '$n' is not a site name - left out"
            continue
        fi
        : > "$RUN/pinned/$n"
    done < "$ALWAYS_ON"
}

# The domains of a listed site, or failure when it is not listed.
site_domains() {    # NAME
    local n d
    while read -r n d; do
        if [ "$n" = "$1" ]; then printf '%s' "$d"; return 0; fi
    done < <(read_sites)
    return 1
}

# A listed site that is not running, with sites starting on demand: its server
# block is made, its socket is held for the waker, and it is `idle` - unless it
# must start now (always on, restarted, or never installed).
reconcile_idle() {    # NAME DOMAIN [ALIAS...]
    local name=$1 st line cached=
    # SM1611: builtin reads, not a `cut` process for every listed site on every reconcile.
    IFS=$'\t' read -r st _ 2> /dev/null < "$STATUS/$name" || st=
    case "$st" in refused | crashed) return 0 ;; esac
    # SM1611: a site that is idle, listed as it was when its block was last written, with
    # that block and its guard in place, has nothing to redo: its block would be written
    # again byte for byte, and adding one site made the supervisor rewrite every other
    # idle site's block (a sed, a grep and a mv each). The line is what the block is made
    # from (the template and the settings are fixed for the run); a changed line, a site
    # that is not idle, or a missing file takes the full path below.
    line="$*"
    read -r cached 2> /dev/null < "$RUN/lines/$name" || cached=
    if [ "$st" = idle ] && [ "$cached" = "$line" ] && [ -f "$NGINX_DIR/$name.conf" ] \
        && [ -e "$RUN/guard/$name" ] && [ ! -e "$RUN/pinned/$name" ] && [ ! -e "$RUN/wake/$name" ] \
        && site_installed "$name"; then
        return 0
    fi
    # The cache goes before the block is written and comes back only once the block is in
    # place: an interrupted write never leaves a line that matches a block it does not describe.
    rm -f "$RUN/lines/$name"
    if ! vhost_serve "$@"; then
        vhost_refuse "$@"
        status_set "$name" refused "its server block could not be written - it answers 503 while the others serve"
        return 0
    fi
    printf '%s\n' "$line" > "$RUN/lines/$name"
    : > "$RUN/guard/$name"
    if [ -e "$RUN/pinned/$name" ] || [ -e "$RUN/wake/$name" ] || ! site_installed "$name"; then
        : > "$RUN/wake/$name"
        [ "$st" = starting ] || status_set "$name" starting "waiting for its turn to start"
    elif [ "$st" != idle ]; then
        status_set "$name" idle "starts on its first request"
    fi
}

count_starts() {
    local -a m=("$RUN"/starting/*)
    if [ -e "${m[0]}" ]; then printf '%s' "${#m[@]}"; else printf 0; fi
}

# A site is wanted (the waker wrote wake/NAME). One start at a time per site, and
# at most MAX_STARTS at once: the rest stay in wake/ and are looked at again when
# a start ends (status_set signals).
wake_site() {    # NAME
    local name=$1 st domains
    [ -e "$RUN/starting/$name" ] && return 0
    # A TERM that arrives while scan is running ends here: nothing starts after stop_all.
    [ "$STOPPING" -eq 0 ] || return 0
    st=$(cut -f1 "$STATUS/$name" 2> /dev/null)
    case "$st" in
        refused | crashed | held | restarting)
            rm -f "$RUN/wake/$name"
            return 0
            ;;
        serving)
            # Live: nothing to start. Guarded and serving: its pool is being stopped,
            # and the site signals when it is idle.
            [ -e "$RUN/guard/$name" ] || rm -f "$RUN/wake/$name"
            return 0
            ;;
    esac
    [ "$(count_starts)" -lt "$MAX_STARTS" ] || return 0
    if ! domains=$(site_domains "$name"); then
        rm -f "$RUN/wake/$name"
        return 0
    fi
    : > "$RUN/starting/$name"
    touch "$RUN/activity/$name.log"
    status_set "$name" starting "starting"
    if site_running "$name"; then
        kill -USR2 "$(cat "$RUN/sites/$name.pid")" 2> /dev/null || true
    else
        # shellcheck disable=SC2086  # the domains are words by construction
        site_supervisor "$name" $domains &
        echo $! > "$RUN/sites/$name.pid"
    fi
}

# No request for the idle time: the waker takes the socket back, and then the
# site's pool is stopped.
idle_stop() {    # NAME
    local name=$1 pid i
    [ -e "$RUN/pinned/$name" ] && return 0
    site_running "$name" || return 0
    [ -e "$RUN/starting/$name" ] && return 0
    [ "$(cut -f1 "$STATUS/$name" 2> /dev/null)" = serving ] || return 0
    rm -f "$RUN/guarded/$name"
    : > "$RUN/guard/$name"
    for ((i = 0; i < 100; i++)); do
        [ -e "$RUN/guarded/$name" ] && break
        sleep 0.1
    done
    if [ ! -e "$RUN/guarded/$name" ]; then
        rm -f "$RUN/guard/$name"
        log "site $name: idle, but the waker did not take its socket; left running"
        return 0
    fi
    pid=$(cat "$RUN/sites/$name.pid" 2> /dev/null) || return 0
    log "site $name: no request for ${IDLE_SECONDS}s; stopping its pool"
    kill -USR1 "$pid" 2> /dev/null || true
}

# Is there something the waker asked for (a wake or an idle file), or is the waker gone?
scan_wanted() {
    local f
    for f in "$RUN"/wake/* "$RUN"/idle/*; do
        [ -e "$f" ] && return 0
    done
    [ "${WAKER_PID:-0}" -gt 0 ] && ! alive "$WAKER_PID" && return 0
    return 1
}

# What the waker and the sites asked for by file: stops, then starts.
scan() {
    [ "$ON_DEMAND" = 1 ] || return 0
    [ "$STOPPING" -eq 0 ] || return 0
    waker_ensure
    local f name
    for f in "$RUN"/idle/*; do
        [ -f "$f" ] || continue
        name=${f##*/}
        rm -f "$f"
        idle_stop "$name"
    done
    while read -r name; do
        [ -n "$name" ] && wake_site "$name"
    done < <(ls -tr "$RUN/wake" 2> /dev/null)
    return 0
}

# Bring the running set to what sites.conf lists. A site held for a restore
# (lazysite-sites restore) is left stopped until the hold is lifted.
reconcile() {
    mkdir -p "$RUN/sites" "$RUN/hold" "$RUN/lines" "$STATUS" "$NGINX_DIR"
    : > "$RUN/reconciled"
    local name domains listed=" " f
    if [ "$ON_DEMAND" = 1 ]; then
        waker_ensure
        refresh_pins
    fi
    while read -r name domains; do
        [ -n "$name" ] || continue
        listed+="$name "
        # shellcheck disable=SC2086  # the domains are words by construction (read_sites)
        if [ -e "$RUN/hold/$name" ]; then
            site_stop "$name"
            rm -f "$RUN/installed/$name" "$RUN/guard/$name" "$RUN/wake/$name" "$RUN/starting/$name"
            status_set "$name" held "held for a restore"
            vhost_refuse "$name" $domains
            continue
        fi
        site_running "$name" && continue
        [ "$STOPPING" -eq 0 ] || continue    # told to stop meanwhile: nothing more starts
        if [ "$ON_DEMAND" = 1 ]; then
            # shellcheck disable=SC2086
            reconcile_idle "$name" $domains
            continue
        fi
        # shellcheck disable=SC2086
        if install_site "$name" "${domains%% *}" && vhost_serve "$name" $domains; then
            site_supervisor "$name" $domains &
            echo $! > "$RUN/sites/$name.pid"
        else
            vhost_refuse "$name" $domains
            # SM1623: a refusal is named in the log; install_site names its own.
            [ "$(cut -f1 "$STATUS/$name" 2> /dev/null)" = refused ] \
                || status_set "$name" refused "its server block could not be written - it answers 503 while the others serve"
        fi
    done < <(read_sites)
    for f in "$RUN"/sites/*.pid; do
        [ -f "$f" ] || continue
        name=${f##*/}
        name=${name%.pid}
        case "$listed" in *" $name "*) continue ;; esac
        site_stop "$name"
        rm -f "$NGINX_DIR/$name.conf" "$STATUS/$name" "$RUN/lines/$name"
        pool_conf_drop "$name"
        log "site $name: removed (its folder is left in $SITES)"
    done
    vhost_redirects
    for f in "$STATUS"/*; do
        [ -f "$f" ] || continue
        name=${f##*/}
        case "$listed" in *" $name "*) continue ;; esac
        rm -f "$f" "$NGINX_DIR/$name.conf" "$RUN/lines/$name"
        pool_conf_drop "$name"
        rm -f "$RUN/guard/$name" "$RUN/wake/$name" "$RUN/idle/$name" "$RUN/installed/$name" \
            "$RUN/starting/$name" "$RUN/activity/$name.log"
    done
    # SM1623: the generation nginx will report once it has loaded every block written above.
    READY_GEN=$((READY_GEN + 1))
    vhost_default
    nginx_reload
    [ "$READY_WANT" -gt 0 ] || READY_WANT=$READY_GEN
    [ "$ON_DEMAND" = 1 ] && scan
    return 0
}

# SM1623: ready once nginx itself reports (in the header of its health answer) a generation at
# least that of the first reconcile: every listed site's block was written before that
# generation, and nginx loads a configuration whole. Not blocking: the main loop asks again
# each pass until it is. A site that failed to reconcile has its refusal block and is named in
# the log, so it does not hold this back; a configuration nginx refuses is never reported, so
# the container stays not ready (its log says why) until a reload is accepted.
ready_check() {
    [ "$READY" -eq 0 ] && [ "$READY_WANT" -gt 0 ] || return 0
    local hdr gen
    hdr=$("$CURL" -s -m 1 -o /dev/null -D - "$(probe_url)lazysite-health" 2> /dev/null) || return 0
    gen=$(printf '%s\n' "$hdr" | tr -d '\r' | sed -n 's/^[Xx]-[Ll]azysite-[Gg]eneration: *//p' | head -n 1)
    case "$gen" in '' | *[!0-9]*) return 0 ;; esac
    [ "$gen" -ge "$READY_WANT" ] || return 0
    : > "$RUN/ready"
    READY=1
    log "ready: every listed site's server block is written and loaded by nginx (generation $gen)"
}

STOPPING=0
NGINX_PID=0
EV_RECONCILE=0
EV_SCAN=0

stop_all() {
    STOPPING=1
    # Nothing starts while everything stops.
    trap '' HUP USR1
    local f
    log "stopping every site"
    for f in "$RUN"/sites/*.pid; do
        [ -f "$f" ] && site_stop "$(basename "$f" .pid)"
    done
    [ "$WAKER_PID" -gt 0 ] && sigpid TERM "$WAKER_PID" front
    [ "$NGINX_PID" -gt 0 ] && sigpid TERM "$NGINX_PID" front
    # A site supervisor whose pid file was not written yet (a TERM between its `&` and the
    # `echo $! >`) is in no list above: every job still running is told, from the job table.
    job_signal TERM
}

# SM1629: the pools directory is in the volume (not the /run tmpfs), so the remedy is the volume's.
refuse_pools() {    # PATH
    log "not starting: cannot create or write $1 as uid $(id -u), gid $(id -g)"
    log "  the pool confs the container lays are in the volume ($SITES, mounted at /srv/sites), which"
    log "  must be writable by this user: check the volume's mount and its owner"
}

refuse_start() {    # PATH
    log "not starting: cannot create or write $1 as uid $(id -u), gid $(id -g)"
    log "  the run directory must be writable by this user and by the web server's group (the"
    log "  waker and nginx write in it). In compose.yaml mount it so:"
    log "    tmpfs:"
    log "      - /run/lazysite:uid=$(id -u),gid=$(id -g),mode=2770"
    log "      - /tmp:mode=1777"
    log "  or with docker run: --tmpfs /run/lazysite:uid=$(id -u),gid=$(id -g),mode=2770 --tmpfs /tmp:mode=1777"
}

# Ruling 206 / 220: the supervisor's own run state must be writable before
# anything is served. Without it there is no supervisor (no pid, no status, no
# hold), yet nginx would answer its health location - a container reported
# healthy with nothing behind it. So it refuses, naming the path and the remedy,
# before nginx starts.
prepare_run() {
    local d
    for d in "$RUN" "$RUN/sites" "$STATUS" "$RUN/hold" "$RUN/runtime" "$NGINX_DIR" "$LOG_DIR"; do
        if ! mkdir -p "$d" 2> /dev/null || [ ! -w "$d" ]; then
            refuse_start "$d"
            return 1
        fi
    done
    # SM1623: a ready marker left by an earlier run says nothing about this one.
    rm -f "$RUN"/sites/*.pid "$STATUS"/* "$RUN"/runtime/* "$RUN/nginx-config" "$RUN/ready"
    # SM1629: the pools directory is the container's own and fixed: made, mode 0711 (nobody lists
    # the sites), and what the container laid in an earlier run is taken away (a directory of a name
    # that is a site name, with its conf and temp files; the confs are laid again as each site
    # starts). Anything else in it is not the container's and is left.
    if ! mkdir -p "$POOLS_ROOT" 2> /dev/null || ! chmod 0711 "$POOLS_ROOT" 2> /dev/null || [ ! -w "$POOLS_ROOT" ]; then
        refuse_pools "$POOLS_ROOT"
        return 1
    fi
    for d in "$POOLS_ROOT"/*/; do
        d=${d%/}
        [[ ${d##*/} =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || continue
        pool_conf_drop "${d##*/}"
    done
    # The access log: made here as root's and the web server's group's (umask 007, the
    # directory's group), so nginx writes it through the group and nothing else can.
    if ! : > "$ACCESS_LOG" 2> /dev/null; then
        refuse_start "$ACCESS_LOG"
        return 1
    fi
    if [ "$ON_DEMAND" = 1 ]; then
        # The start-on-demand state is this run's: a held socket, a wake or a
        # start in a previous run means nothing now.
        for d in guard guarded wake idle pinned starting activity live installed; do
            if ! mkdir -p "$RUN/$d" 2> /dev/null || [ ! -w "$RUN/$d" ]; then
                refuse_start "$RUN/$d"
                return 1
            fi
            rm -f "$RUN/$d"/*
        done
        rm -f "$RUN"/*.sock "$RUN"/*.sock.arm
    fi
    if ! echo $$ > "$RUN/supervisor.pid" 2> /dev/null; then
        refuse_start "$RUN/supervisor.pid"
        return 1
    fi
    return 0
}

# SM1547 (items 4, 5): the access log reaches the container's stdout through this root process,
# which Docker's root-owned 0600 pipe is open to. It starts before nginx, so nothing written is
# missed, and it is a job of this shell: stopped with the others.
log_forward() {
    "$TAIL" -n +1 -F "$ACCESS_LOG" 2> /dev/null &
}

# A log in memory (/tmp is a tmpfs) is kept small: past LOG_MAX it is emptied. The forwarder
# follows a file that shrinks, and nginx appends, so it carries on from the new start.
log_trim() {
    local size
    size=$(stat -c %s "$ACCESS_LOG" 2> /dev/null) || return 0
    if [ "$size" -gt "$LOG_MAX" ]; then : > "$ACCESS_LOG"; fi
    return 0
}

# What is left (the waker, nginx, a site supervisor) was told to stop: up to 10 s for it
# to go, told again each second, and then ended. Nothing outlives this process.
children_go() {
    local i
    for ((i = 0; i < 100; i++)); do
        [ -n "$(jobs -rp)" ] || break
        if [ $((i % 10)) -eq 9 ]; then job_signal TERM; fi
        sleep 0.1
    done
    [ -z "$(jobs -rp)" ] || job_signal KILL
}

run_all() {
    prepare_run || return 2
    # The volume's own files are root's and its directory is one a site passes through and
    # nobody lists (a volume made by the previous image is www-data's): before any site starts.
    if ! spawn init; then
        log "not starting: the volume $SITES could not be made root's (lazysite-spawn init)"
        return 2
    fi
    vhost_default
    [ -f "$CONF" ] || log "no sites yet: add one with  lazysite-sites add NAME DOMAIN"

    trap stop_all TERM INT
    # The handlers only note that something was asked; the loop below does the work,
    # one thing at a time, and looks again every half second, so a signal that
    # arrives while the work is running is never lost.
    trap 'EV_RECONCILE=1' HUP
    trap 'EV_SCAN=1' USR1

    if [ "$ON_DEMAND" = 1 ]; then
        # One descriptor a held socket: the waker is the one process that needs
        # more than the default.
        ulimit -n "$(ulimit -Hn)" 2> /dev/null || true
    fi
    # Whatever an earlier nginx left is not this one's word that it is ready.
    rm -f "$NGINX_PIDFILE"
    log_forward
    "${SPAWNER[@]}" front -- "$NGINX" -g 'daemon off;' &
    NGINX_PID=$!
    echo "$NGINX_PID" > "$RUN/nginx.pid"
    reconcile

    local rc loops=0
    while :; do
        # Asked for by signal (lazysite-sites sends SIGHUP), and also noticed by the
        # files it changes, so a signal that never arrived costs half a second.
        if [ "$EV_RECONCILE" -eq 0 ]; then
            local f
            for f in "$CONF" "$ALWAYS_ON" "$REDIRECTS" "$RUN/hold"; do
                # Not OLDER than the last reconcile's start: a file's time comes from a clock
                # that ticks no finer than a jiffy (a second on some file systems), so a change
                # in the tick the reconcile began in has the same time as it, and `-nt` (strictly
                # newer) never sees it. One extra reconcile for an equal time is the price; the
                # next one begins in a later tick.
                if [ -e "$f" ] && ! [ "$f" -ot "$RUN/reconciled" ]; then EV_RECONCILE=1; fi
            done
        fi
        if [ "$EV_RECONCILE" -eq 1 ]; then
            EV_RECONCILE=0
            reconcile
        fi
        # SM1547 item 3: the waker is the web server's user and cannot signal this root
        # process (no CAP_KILL), so what it asks for is looked for in its files, every loop.
        if [ "$EV_SCAN" -eq 0 ] && [ "$ON_DEMAND" = 1 ] && scan_wanted; then EV_SCAN=1; fi
        if [ "$EV_SCAN" -eq 1 ]; then
            EV_SCAN=0
            scan
        fi
        loops=$((loops + 1))
        if [ $((loops % 60)) -eq 0 ]; then log_trim; fi
        [ "$STOPPING" -eq 1 ] && break
        nginx_signal
        ready_check
        if ! alive "$NGINX_PID"; then
            wait "$NGINX_PID"
            rc=$?
            [ "$STOPPING" -eq 1 ] && break
            log "nginx exited ($rc); stopping every site"
            stop_all
            children_go
            return 1
        fi
        # A signal ends this early.
        sleep 0.5 &
        wait $!
    done
    children_go
    return 0
}

cmd=${1:-run}
case "$cmd" in
    run)
        run_all
        exit $?
        ;;
    *)
        exec "$@"
        ;;
esac
