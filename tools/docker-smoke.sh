#!/usr/bin/env bash
# SM1547: the docker image serves a site as shipped, and this proves it.
#
# Builds the image from this tree, starts it with the SHIPPED compose file (installers/docker/
# compose.yaml: its hardening, read-only root and capabilities, unchanged) and one minimal site,
# fetches a page and a static file through nginx in the container, checks each answers 200 with
# the expected body, then removes the container, its volume and the image it made.
#
#   bash tools/docker-smoke.sh
#
# The last line is `docker smoke: PASS` or `docker smoke: FAIL <why>`; exit 0 or 1.
#
# Where it runs:
#   - $DOCKER_HOST is used as it is, so a rootless Docker (the build machine's) is the one
#     asked. The pages are fetched by curl INSIDE the container, so the Docker host may be
#     remote and no published port is needed on this machine.
#   - It refuses on a shared host (tools/heavy-lock.sh, heavy_shared: the hostname is in
#     LAZYSITE_SHARED_HOSTS, ai-dev by default). A build takes minutes of CPU, and the shared dev
#     VM wedged under less. It runs on the build machine, from build-run.
#   - Docker absent is a FAIL here; build-run does not call it on a machine without Docker.
#
# Knobs (for the test that stands in for docker, and for a slow machine):
#   LAZYSITE_SMOKE_TRIES  fetch attempts a path is given while the site starts (default 60)
#   LAZYSITE_SMOKE_SLEEP  seconds between them (default 2)
set -u

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TREE=$(cd "$HERE/.." && pwd)
# shellcheck source=tools/heavy-lock.sh
. "$HERE/heavy-lock.sh"

TRIES=${LAZYSITE_SMOKE_TRIES:-60}
PAUSE=${LAZYSITE_SMOKE_SLEEP:-2}
SITE=smoke
HOST=smoke.example.test
PAGE_TEXT='smoke page ok'
STATIC_TEXT='smoke static ok'
UNIQ=$$
PROJECT=lzsmoke$UNIQ
IMAGE=lazysite-smoke:$UNIQ
COMPOSE_FILE=$TREE/installers/docker/compose.yaml
BUILT=0
UP=0
WHY=''

verdict() {    # FAIL-REASON or empty
    if [ -z "$1" ]; then
        printf 'docker smoke: PASS\n'
        exit 0
    fi
    printf 'docker smoke: FAIL %s\n' "$1"
    exit 1
}

if heavy_shared; then
    verdict "refused: this is a shared host ($(hostname -s 2> /dev/null || hostname)), and a Docker build never runs here; run it on the build machine"
fi
if ! command -v docker > /dev/null 2>&1; then
    verdict 'docker is not installed on this machine'
fi

compose() {
    LAZYSITE_IMAGE=$IMAGE LAZYSITE_PORT=${LAZYSITE_SMOKE_PORT:-$((30000 + UNIQ % 20000))} \
        docker compose -p "$PROJECT" -f "$COMPOSE_FILE" "$@"
}

# Everything this made is removed, whatever happened: the container, its volume and network,
# and the image. Said on the way, never fatal.
teardown() {
    if [ "$UP" -eq 1 ]; then
        compose down -v --remove-orphans > /dev/null 2>&1 || printf 'docker smoke: the container could not be removed (project %s)\n' "$PROJECT" >&2
        UP=0
    fi
    if [ "$BUILT" -eq 1 ]; then
        docker image rm -f "$IMAGE" > /dev/null 2>&1 || printf 'docker smoke: the image could not be removed (%s)\n' "$IMAGE" >&2
        BUILT=0
    fi
}

# shellcheck disable=SC2317  # run by the trap below
interrupted() {
    teardown
    verdict 'interrupted'
}
trap interrupted INT TERM

# fetch PATH: leaves F_CODE and F_BODY, asking nginx inside the container for the site's host.
fetch() {
    local out
    out=$(compose exec -T lazysite curl -sS -m 30 -w '\n%{http_code}' -H "Host: $HOST" "http://127.0.0.1:8080$1" 2>&1)
    F_CODE=${out##*$'\n'}
    F_BODY=${out%$'\n'*}
    [ "$F_BODY" != "$out" ] || F_BODY=''
    F_BODY=${F_BODY%$'\n'}
}

# expect PATH TEXT MODE: 200 and the body (MODE contains | equals), tried while the site starts.
expect() {
    local path=$1 text=$2 mode=$3 i
    for ((i = 0; i < TRIES; i++)); do
        fetch "$path"
        if [ "$F_CODE" = 200 ]; then
            case "$mode" in
                contains) case "$F_BODY" in *"$text"*) return 0 ;; esac ;;
                equals) [ "$F_BODY" = "$text" ] && return 0 ;;
            esac
        fi
        sleep "$PAUSE"
    done
    WHY="$path answered ${F_CODE:-nothing} after $TRIES tries, not 200 with '$text' (body: $(printf '%s' "$F_BODY" | head -c 200 | tr '\n' ' '))"
    return 1
}

run() {
    local rc
    docker build -f "$TREE/installers/docker/Dockerfile" -t "$IMAGE" "$TREE" > /dev/null 2>&1
    rc=$?
    # A failed build can leave nothing; a half-made image is removed anyway.
    BUILT=1
    if [ "$rc" -ne 0 ]; then
        WHY="the image did not build (docker build exit $rc)"
        return 1
    fi
    UP=1
    if ! compose up -d --no-build > /dev/null 2>&1; then
        WHY='the container did not start (docker compose up)'
        return 1
    fi
    if ! compose exec -T lazysite lazysite-sites add "$SITE" "$HOST" > /dev/null 2>&1; then
        WHY="the site could not be added (lazysite-sites add $SITE $HOST)"
        return 1
    fi
    # The page and the static file, written as the site's own user, which is the only one
    # that can write its folder.
    if ! compose exec -T lazysite perl /usr/share/lazysite/installers/docker/lazysite-spawn run "$SITE" -- sh -c \
        "printf '%s\n' '---' 'title: Smoke' '---' '$PAGE_TEXT' > /srv/sites/$SITE/html/smoke-page.md && printf '%s\n' '$STATIC_TEXT' > /srv/sites/$SITE/html/smoke.txt" > /dev/null 2>&1; then
        WHY='the page and the static file could not be written into the site'
        return 1
    fi
    expect /smoke-page "$PAGE_TEXT" contains || return 1
    expect /smoke.txt "$STATIC_TEXT" equals || return 1
    return 0
}

if run; then
    teardown
    verdict ''
fi
# What the container said, for whoever reads the log; the verdict comes last.
if [ "$UP" -eq 1 ]; then compose logs --tail 40 2>&1 | sed 's/^/docker smoke: container: /' || true; fi
teardown
verdict "$WHY"
