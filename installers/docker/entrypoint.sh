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
# status` and the log name it. The other sites serve. Every process runs as
# www-data (ruling 210) and the engine runs from the image (install.pl --engine
# shared): nothing of the engine is copied into a site.
#
# A crashed pool is restarted for that site alone, with backoff; five crashes in
# ten minutes leave it `crashed` (503) until `lazysite-sites restart NAME`. The
# container ends only when nginx or this supervisor does (ruling 208).
#
# The paths and binaries are variables only so that the test can run this
# script against stubs; the defaults are the image's.
set -u

ENGINE=${LAZYSITE_ENGINE:-/usr/share/lazysite}
SITES=${LAZYSITE_SITES:-/srv/sites}
CONF=$SITES/sites.conf
REDIRECTS=$SITES/redirects.conf
RUN=${LAZYSITE_RUN_DIR:-/run/lazysite}
STATUS=$RUN/status
NGINX_DIR=${LAZYSITE_NGINX_DIR:-/tmp/nginx/sites}
PERL=${LAZYSITE_PERL:-perl}
NGINX=${LAZYSITE_NGINX:-nginx}
SITE_USER=${LAZYSITE_USER:-www-data}
PORT=${LAZYSITE_PORT_INTERNAL:-8080}
WORKERS=${LAZYSITE_WORKERS:-2}
DAEMON_RETRY=${LAZYSITE_DAEMON_RETRY:-300}
BACKOFF=${LAZYSITE_BACKOFF:-5}
CRASH_LIMIT=${LAZYSITE_CRASH_LIMIT:-5}
CRASH_WINDOW=${LAZYSITE_CRASH_WINDOW:-600}
POOL_WAIT=${LAZYSITE_POOL_WAIT:-60}
CURL=${LAZYSITE_CURL:-curl}
TIMEOUT=${LAZYSITE_TIMEOUT:-timeout}
TEMPLATE=$ENGINE/installers/nginx/vhost-one-rule-pool.conf.example

log() { printf 'lazysite: %s\n' "$*" >&2; }

# The version of a JSON file's top-level "version" key, or nothing.
json_version() {
    "$PERL" -MJSON::PP -e '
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

status_set() {    # NAME STATE [WHY]
    mkdir -p "$STATUS"
    printf '%s\t%s\n' "$2" "${3:-}" > "$STATUS/$1.tmp"
    mv "$STATUS/$1.tmp" "$STATUS/$1"
    log "site $1: $2${3:+ - $3}"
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
backup_version() {    # BACKUP STATE_PATH
    tar --absolute-names -xzOf "$1" "$2" 2> /dev/null | "$PERL" -MJSON::PP -e '
        local $/; my $d = eval { JSON::PP::decode_json(<STDIN>) } or exit 0;
        print $d->{version} // "";'
}

# The restore command for a site refused as newer than this image: each backup
# that holds a version this image can run, the newest last.
restore_hint() {    # NAME STATE_VERSION IMAGE_VERSION
    local b v found=0 state=$SITES/$1/html-lazysite/.install-state.json
    for b in "$SITES/$1/html-lazysite/backups"/lazysite-backup-*.tar.gz; do
        [ -f "$b" ] || continue
        v=$(backup_version "$b" "$state")
        [ -n "$v" ] || continue
        [ "$(vercmp "$v" "$3")" -le 0 ] || continue
        found=1
        log "  restore it with:  lazysite-sites restore $1 $b   (it holds $v)"
    done
    if [ "$found" -eq 0 ]; then
        log "  no backup in $SITES/$1/html-lazysite/backups holds a version this image ($3) can run;"
        log "  run the site on an image at $2 or later"
    fi
}

# Bring one site to this image. 0 = serve it; 1 = refused (the status says why).
install_site() {    # NAME DOMAIN
    local name=$1 domain=$2 dir=$SITES/$1
    local docroot=$dir/html state=$dir/html-lazysite/.install-state.json
    local image installed mode cmp rc
    image=$(image_version)
    if [ -z "$image" ]; then
        status_set "$name" refused "this image's version cannot be read from $ENGINE"
        return 1
    fi
    mkdir -p "$docroot" "$dir/html-lazysite" "$dir/html-lazysite-private"
    chmod 2775 "$docroot" "$dir/html-lazysite" 2> /dev/null
    chmod 2770 "$dir/html-lazysite-private" 2> /dev/null
    if [ ! -f "$state" ]; then
        mode=provision
    else
        installed=$(json_version "$state")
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
    local args=(--docroot "$docroot" --cgibin "$ENGINE" --mode "$mode" --engine shared
        --serving-group "$(id -gn)")
    if [ "$mode" = provision ]; then
        args+=(--domain "$domain")
    fi
    if [ "$mode" = upgrade ]; then
        args+=(--force)
    fi
    log "site $name: $mode"
    "$PERL" "$ENGINE/install.pl" "${args[@]}" >&2
    rc=$?
    case "$rc" in
        0) ;;
        4)
            status_set "$name" refused "installed, and its health check named a failure - run: lazysite-sites check $name"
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
    return 0
}

# nginx: one server block per site, from the one-rule pool template, or a 503
# for a site that is not serving.
vhost_serve() {    # NAME DOMAIN [ALIAS...]
    local name=$1
    shift
    # The template's comments are its documentation, and name the placeholders.
    sed -e '/^[[:space:]]*#/d' \
        -e "s#server_name __DOMAIN__;#server_name $*;#" \
        -e "s#/run/lazysite/__DOMAIN__\.sock#$RUN/$name.sock#" \
        -e "s#/var/log/nginx/__DOMAIN__\.access\.log#/dev/stdout#" \
        -e "s#/var/log/nginx/__DOMAIN__\.error\.log#stderr#" \
        -e "s#__DOCROOT__#$SITES/$name/html#g" \
        -e "s#__PORT__#$PORT#g" \
        "$TEMPLATE" > "$NGINX_DIR/$name.conf.tmp" || return 1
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
    printf 'server {\n    listen %s;\n    server_name %s;\n    default_type text/plain;\n    access_log /dev/stdout;\n    error_log stderr;\n    add_header X-Lazysite-Site-State refused always;\n    return 503 "This site is not serving. Its operator: lazysite-sites status\\n";\n}\n' \
        "$PORT" "$*" > "$NGINX_DIR/$name.conf"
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
        printf 'server {\n    listen %s;\n    server_name %s;\n    access_log /dev/stdout;\n    error_log stderr;\n    return 301 https://%s$request_uri;\n}\n' \
            "$PORT" "$old" "$new" > "$NGINX_DIR/redirect-$old.conf"
    done < "$REDIRECTS"
}

vhost_default() {
    printf 'server {\n    listen %s default_server;\n    server_name _;\n    add_header X-Lazysite-Site-State none always;\n    location = /lazysite-health { return 204; }\n    location / { return 404; }\n    access_log /dev/stdout;\n    error_log stderr;\n}\n' \
        "$PORT" > "$NGINX_DIR/00-default.conf"
}

# Ruling 206: a configuration nginx will not load is a fault, never a silence.
# A HUP alone told nobody when nginx refused the new blocks and served the old
# ones: the sites it had just refused answered as though they were not there.
# So the configuration is tested first; a refusal is logged with nginx's own
# words, kept in run/nginx-config for `lazysite-sites status` to name, and the
# running configuration is left as it was.
nginx_reload() {
    local pid out
    pid=$(cat "$RUN/nginx.pid" 2> /dev/null) || return 0
    if ! out=$("$TIMEOUT" 30 "$NGINX" -t -q 2>&1); then
        out=$(printf '%s' "$out" | tr '\n' ' ')
        printf 'refused\t%s\n' "$out" > "$RUN/nginx-config"
        log "nginx refused the new configuration and still serves the last one it loaded: $out"
        return 1
    fi
    rm -f "$RUN/nginx-config"
    kill -HUP "$pid" 2> /dev/null || true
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
        kill -0 "$pid" 2> /dev/null || return 1
        # Bounded: a pool that listens and never accepts fills its backlog, and
        # a bare connect then waits for ever.
        if "$TIMEOUT" 3 "$PERL" -MIO::Socket::UNIX \
            -e 'exit( IO::Socket::UNIX->new( Peer => $ARGV[0], Timeout => 2 ) ? 0 : 1 )' \
            "$RUN/$name.sock" 2> /dev/null; then
            break
        fi
        sleep 0.1
    done
    if [ "$i" -ge "$limit" ]; then
        printf 'its pool did not accept connections on %s within %ss' "$RUN/$name.sock" "$POOL_WAIT" > "$RUN/live-$name"
        return 2
    fi
    if ! nginx_reload; then
        printf 'nginx refused the configuration that serves it (lazysite-sites status names why)' > "$RUN/live-$name"
        return 3
    fi
    for ((i = 0; i < 300; i++)); do
        kill -0 "$pid" 2> /dev/null || return 1
        hdr=$("$CURL" -s -m 5 -o /dev/null -D - -H "Host: $host" "$(probe_url)" 2> /dev/null)
        if [ -n "$hdr" ] && ! printf '%s\n' "$hdr" | grep -qi '^X-Lazysite-Site-State:'; then
            return 0
        fi
        sleep 0.1
    done
    printf 'nginx did not serve its block for %s within 30s' "$host" > "$RUN/live-$name"
    return 3
}

# One site's pool and runtime, supervised. Runs in its own background process
# (its pid is $RUN/sites/NAME.pid); TERM stops both.
site_supervisor() {    # NAME DOMAIN [ALIAS...]
    local name=$1
    local docroot=$SITES/$1/html
    local pool=0 daemon=0 stopping=0 rc now
    local -a crashes=()
    rm -f "$RUN/runtime/$name"
    trap 'stopping=1; [ "$pool" -gt 0 ] && kill -TERM "$pool" 2>/dev/null; [ "$daemon" -gt 0 ] && kill -TERM "$daemon" 2>/dev/null' TERM INT

    (
        trap 'kill -TERM "$child" 2>/dev/null; exit 0' TERM INT
        child=0
        while :; do
            "$PERL" "$ENGINE/tools/lazysited.pl" --docroot "$docroot" --user "$SITE_USER" &
            child=$!
            wait "$child"
            rc=$?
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
            if [ "$rc" -eq 0 ]; then sleep "$DAEMON_RETRY" & else sleep 5 & fi
            child=$!
            wait "$child"
        done
    ) &
    daemon=$!

    local delay=$BACKOFF
    while :; do
        ( GROUP=$(id -gn)
          export DOCROOT="$docroot" USER="$SITE_USER" GROUP FRONT_DOOR=1 \
              CGIBIN="$ENGINE" WORKERS="$WORKERS"
          exec "$PERL" "$ENGINE/tools/lazysite-pool.pl" --instance "$name" --run-dir "$RUN" ) &
        pool=$!
        # Ruling 208 Q-E: `serving` is the truth or it is not written. The
        # site is `starting` until its pool accepts on its socket AND nginx has
        # loaded the block that serves it; a pool that never accepts, or a
        # block nginx never serves, refuses the site with the reason.
        status_set "$name" starting
        site_live "$name" "$pool" "$2"
        case $? in
            0) status_set "$name" serving ;;
            1) ;;    # the pool exited while starting: the crash handling below
            *)
                local why
                why=$(cat "$RUN/live-$name" 2> /dev/null)
                rm -f "$RUN/live-$name"
                status_set "$name" refused "$why - run: lazysite-sites check $name, then lazysite-sites restart $name"
                kill -TERM "$pool" 2> /dev/null
                wait "$pool" 2> /dev/null
                pool=0
                shift
                vhost_refuse "$name" "$@"
                nginx_reload
                break
                ;;
        esac
        wait "$pool"
        rc=$?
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
            status_set "$name" crashed "its pool exited $rc, ${#crashes[@]} times in ${CRASH_WINDOW}s - run: lazysite-sites check $name, then lazysite-sites restart $name"
            shift
            vhost_refuse "$name" "$@"
            nginx_reload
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
    pid=$(cat "$RUN/sites/$1.pid" 2> /dev/null) || return 1
    kill -0 "$pid" 2> /dev/null
}

site_stop() {    # NAME
    local pid
    pid=$(cat "$RUN/sites/$1.pid" 2> /dev/null) || return 0
    kill -TERM "$pid" 2> /dev/null
    wait "$pid" 2> /dev/null
    rm -f "$RUN/sites/$1.pid" "$RUN/runtime/$1"
}

# Bring the running set to what sites.conf lists. A site held for a restore
# (lazysite-sites restore) is left stopped until the hold is lifted.
reconcile() {
    mkdir -p "$RUN/sites" "$RUN/hold" "$STATUS" "$NGINX_DIR"
    local name domains listed=" " f
    while read -r name domains; do
        [ -n "$name" ] || continue
        listed+="$name "
        # shellcheck disable=SC2086  # the domains are words by construction (read_sites)
        if [ -e "$RUN/hold/$name" ]; then
            site_stop "$name"
            status_set "$name" held "held for a restore"
            vhost_refuse "$name" $domains
            continue
        fi
        site_running "$name" && continue
        # shellcheck disable=SC2086
        if install_site "$name" "${domains%% *}" && vhost_serve "$name" $domains; then
            site_supervisor "$name" $domains &
            echo $! > "$RUN/sites/$name.pid"
        else
            vhost_refuse "$name" $domains
        fi
    done < <(read_sites)
    for f in "$RUN"/sites/*.pid; do
        [ -f "$f" ] || continue
        name=$(basename "$f" .pid)
        case "$listed" in *" $name "*) continue ;; esac
        site_stop "$name"
        rm -f "$NGINX_DIR/$name.conf" "$STATUS/$name"
        log "site $name: removed (its folder is left in $SITES)"
    done
    vhost_redirects
    for f in "$STATUS"/*; do
        [ -f "$f" ] || continue
        name=$(basename "$f")
        case "$listed" in *" $name "*) continue ;; esac
        rm -f "$f" "$NGINX_DIR/$name.conf"
    done
    nginx_reload
}

STOPPING=0
NGINX_PID=0

stop_all() {
    STOPPING=1
    local f
    for f in "$RUN"/sites/*.pid; do
        [ -f "$f" ] && site_stop "$(basename "$f" .pid)"
    done
    [ "$NGINX_PID" -gt 0 ] && kill -TERM "$NGINX_PID" 2> /dev/null
}

refuse_start() {    # PATH
    log "not starting: cannot create or write $1 as $(id -un) (uid $(id -u))"
    log "  the run directory must be writable by this user. In compose.yaml mount it so:"
    log "    tmpfs:"
    log "      - /run/lazysite:uid=$(id -u),gid=$(id -g),mode=0770"
    log "      - /tmp:mode=1777"
    log "  or with docker run: --tmpfs /run/lazysite:uid=$(id -u),gid=$(id -g),mode=0770 --tmpfs /tmp:mode=1777"
}

# Ruling 206 / 220: the supervisor's own run state must be writable before
# anything is served. Without it there is no supervisor (no pid, no status, no
# hold), yet nginx would answer its health location - a container reported
# healthy with nothing behind it. So it refuses, naming the path and the remedy,
# before nginx starts.
prepare_run() {
    local d
    for d in "$RUN" "$RUN/sites" "$STATUS" "$RUN/hold" "$RUN/runtime" "$NGINX_DIR"; do
        if ! mkdir -p "$d" 2> /dev/null || [ ! -w "$d" ]; then
            refuse_start "$d"
            return 1
        fi
    done
    rm -f "$RUN"/sites/*.pid "$STATUS"/* "$RUN"/runtime/* "$RUN/nginx-config"
    if ! echo $$ > "$RUN/supervisor.pid" 2> /dev/null; then
        refuse_start "$RUN/supervisor.pid"
        return 1
    fi
    return 0
}

run_all() {
    prepare_run || return 2
    vhost_default
    [ -f "$CONF" ] || log "no sites yet: add one with  lazysite-sites add NAME DOMAIN"

    trap stop_all TERM INT
    trap 'reconcile' HUP

    "$NGINX" -g 'daemon off;' &
    NGINX_PID=$!
    echo "$NGINX_PID" > "$RUN/nginx.pid"
    reconcile

    local rc
    while :; do
        wait "$NGINX_PID"
        rc=$?
        [ "$STOPPING" -eq 1 ] && break
        # A signal (SIGHUP's reconcile) interrupts the wait; nginx is still up.
        kill -0 "$NGINX_PID" 2> /dev/null && continue
        log "nginx exited ($rc); stopping every site"
        stop_all
        wait
        return 1
    done
    wait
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
