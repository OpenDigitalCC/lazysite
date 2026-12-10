#!/bin/bash
# tools/deb-smoke-inside.sh (SM1556): the half of the deb smoke that runs INSIDE a fresh debian:13
# container, as root. tools/build-host/bin/deb-smoke builds the packages, starts the container and runs this.
# Never run it on a working machine: it installs packages, makes a user and starts nginx. It refuses
# unless DEB_SMOKE_CONTAINER=1: deb-smoke sets it for the container, and a test sets it with stub commands.
#
# Six steps, in order; each prints `step NAME: ok` or `step NAME: FAIL REASON` and the first failure ends the run:
#   apt     apt-get update; install lazysite-common and lazysite-nginx from the mounted debs, Recommends on, so
#           apt pulls what the packages declare (no Perl module is installed by hand: that is what is being
#           tested); then curl alone, the smoke's own tool, which debian:13 does not have
#   site    the install guide's nginx path, steps 1 to 4 (starter/lazysite/templates/docs/install.md, "Apache or
#           nginx without HestiaCP"), in its order: the site user and its directory; `lazysite provision` as that
#           user (exit 0, or 4 with its health report: the web server's user is not yet in the site's group);
#           as root `usermod -aG siteuser www-data` and `lazysite check --docroot D --fix`, which must end with
#           no failure; the registry entry provision prints. A change to the guide's sequence changes this step
#   vhost   the guide's step 5: `lazysite-nginx-vhost add`, then the enable step the command prints (link into
#           sites-enabled, `nginx -t`); the reload is the serve step's start, there being no systemd here
#   serve   fcgiwrap and nginx started directly (no systemd here), waited for within a bound
#   fetch   through nginx on 127.0.0.1 with Host: smoke.test: the home page (200, HTML), a static file the
#           install placed under the docroot (200) and /search-index (200, application/json, a body that parses)
#   remove  apt-get remove of both packages; the site's files are all still there
# What it cannot test: systemd units (the pool service). That is the VM's work, later.
#
# Settings (a test points these at a scratch tree; the defaults are the real places):
#   DEB_SMOKE_DEBS (/debs)  DEB_SMOKE_WWW (/var/www)  DEB_SMOKE_NGINX (/etc/nginx)
#   DEB_SMOKE_SOCKET (/run/fcgiwrap.socket: the path the shipped vhost names, made a link to the socket)
#   DEB_SMOKE_SOCKDIR (/run/fcgiwrap: www-data's own directory, where fcgiwrap makes the socket)
#   DEB_SMOKE_REGISTRY (/etc/lazysite/sites.d: the site registry the deb ships, where the guide's step 4 writes)
#   DEB_SMOKE_TRIES, DEB_SMOKE_POLL: how long the daemons are waited for (30 tries, 1 s)
set -u
DEBS=${DEB_SMOKE_DEBS:-/debs}
WWW=${DEB_SMOKE_WWW:-/var/www}
NGX=${DEB_SMOKE_NGINX:-/etc/nginx}
SOCKET=${DEB_SMOKE_SOCKET:-/run/fcgiwrap.socket}
SOCKDIR=${DEB_SMOKE_SOCKDIR:-/run/fcgiwrap}
REGISTRY=${DEB_SMOKE_REGISTRY:-/etc/lazysite/sites.d}
TRIES=${DEB_SMOKE_TRIES:-30}
POLL=${DEB_SMOKE_POLL:-1}
DOMAIN=smoke.test
SITEUSER=siteuser
DOCROOT=$WWW/$DOMAIN/public_html
CGIBIN=$WWW/$DOMAIN/cgi-bin
if [[ "${DEB_SMOKE_CONTAINER:-}" != 1 ]]; then
  echo "deb-smoke-inside: refusing to run outside a container" >&2
  exit 2
fi
export DEBIAN_FRONTEND=noninteractive
WORK=$(mktemp -d "${TMPDIR:-/tmp}/deb-smoke.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT
OUT=$WORK/out
fail() {
  local reason=${2//$'\n'/ }
  # FAIL_LOG: a daemon's own log, shown when the step fails.
  [[ -n "${FAIL_LOG:-}" && -s "$FAIL_LOG" ]] && sed 's/^/  | /' "$FAIL_LOG"
  echo "step $1: FAIL $reason"
  exit 1
}
ok() { echo "step $1: ok"; }
# try STEP COMMAND...: the command's output is shown; a non-zero exit fails the step with its last line.
try() {
  local step=$1 rc
  shift
  "$@" > "$OUT" 2>&1 < /dev/null
  rc=$?
  cat "$OUT"
  [[ $rc -eq 0 ]] || fail "$step" "$* exited $rc: $(tail -n 1 "$OUT")"
}
# as_user USER COMMAND...: sudo where the image has it, else runuser (util-linux, always here).
as_user() {
  local u=$1
  shift
  if command -v sudo > /dev/null 2>&1; then sudo -u "$u" "$@"; else runuser -u "$u" -- "$@"; fi
}
# wait_for STEP WHAT COMMAND...: the command succeeds within the bound, or the step fails.
wait_for() {
  local step=$1 what=$2 n=0
  shift 2
  until "$@" > /dev/null 2>&1; do
    n=$((n + 1))
    [[ $n -le $TRIES ]] || fail "$step" "$what did not come up within $TRIES tries"
    sleep "$POLL"
  done
}

# ---- apt
try apt apt-get update
mapfile -t common < <(compgen -G "$DEBS/lazysite-common_*.deb")
mapfile -t nginx < <(compgen -G "$DEBS/lazysite-nginx_*.deb")
[[ ${#common[@]} -eq 1 && ${#nginx[@]} -eq 1 ]] || fail apt "want one lazysite-common and one lazysite-nginx deb in $DEBS, found ${#common[@]} and ${#nginx[@]}"
# Recommends on, said rather than left to the image's apt settings: a Debian install takes them, and nginx
# and fcgiwrap come only as lazysite-nginx's Recommends.
try apt apt-get install -y -o APT::Install-Recommends=true "${common[0]}" "${nginx[0]}"
# curl is the smoke's own tool (debian:13 has none), installed after the packages so that what they pull
# is tested alone.
try apt apt-get install -y --no-install-recommends curl
ok apt

# ---- site
# Guide step 1 (the Perl dependencies came with the packages' Recommends): the site user and its directory.
id "$SITEUSER" > /dev/null 2>&1 || try site useradd --create-home --shell /bin/bash "$SITEUSER"
try site mkdir -p "$WWW/$DOMAIN"
try site chown "$SITEUSER:$SITEUSER" "$WWW/$DOMAIN"
# Guide step 2: provision as the site user. Exit 4 is "installed, not serviceable yet": the health report of a
# host where www-data is not in the site's group, which step 3 mends. Any other non-zero exit is a failure.
as_user "$SITEUSER" lazysite provision --docroot "$DOCROOT" --cgibin "$CGIBIN" --domain "$DOMAIN" > "$OUT" 2>&1 < /dev/null
rc=$?
cat "$OUT"
[[ $rc -eq 0 || $rc -eq 4 ]] || fail site "lazysite provision exited $rc: $(tail -n 1 "$OUT")"
[[ -d "$DOCROOT" ]] || fail site "provision left no docroot at $DOCROOT"
# Guide step 3: the web server's user joins the site's group; the check's repair, as root, ends with no failure.
try site usermod -aG "$SITEUSER" www-data
try site lazysite check --docroot "$DOCROOT" --fix
# Guide step 4: the registry entry provision printed (the registry is root's, so provision could not write it).
cat > "$REGISTRY/$DOMAIN" << EOF || fail site "cannot write the registry entry $REGISTRY/$DOMAIN"
docroot=$DOCROOT
cgibin=$CGIBIN
owner=$SITEUSER
channel=edge
policy=manual
EOF
ok site

# ---- vhost
try vhost lazysite-nginx-vhost add "$DOMAIN" --docroot "$DOCROOT"
# The command prints the enable step (link into sites-enabled, nginx -t, reload) and never runs it; here is that
# step, as guide step 5 gives it. nginx -t is the serve step's, and the reload is its start of nginx.
try vhost ln -s "../sites-available/$DOMAIN.conf" "$NGX/sites-enabled/$DOMAIN.conf"
ok vhost

# ---- serve
# fcgiwrap runs as www-data, the identity the guide gives the CGI under nginx. Under systemd the
# package's socket unit makes the socket as root; here www-data makes it, in a directory of its own
# (root's /run refuses it), and the path the vhost names is a link to it.
try serve mkdir -p "$SOCKDIR"
try serve chown www-data:www-data "$SOCKDIR"
as_user www-data fcgiwrap -s "unix:$SOCKDIR/socket" > "$WORK/fcgiwrap.log" 2>&1 < /dev/null &
FAIL_LOG=$WORK/fcgiwrap.log wait_for serve "the fcgiwrap socket $SOCKDIR/socket" test -S "$SOCKDIR/socket" -o -f "$SOCKDIR/socket"
try serve ln -sf "$SOCKDIR/socket" "$SOCKET"
try serve nginx -t
# nginx daemonises itself; the container's own process 1 is not waiting on it.
try serve nginx
wait_for serve "nginx on 127.0.0.1:80" curl -s -o /dev/null http://127.0.0.1/
ok serve

# ---- fetch
# get URLPATH: sets CODE, CTYPE and the body in $WORK/body.
get() {
  local line
  line=$(curl -s -o "$WORK/body" -w '%{http_code} %{content_type}' -H "Host: $DOMAIN" "http://127.0.0.1$1") || fail fetch "$1: curl failed"
  CODE=${line%% *}
  CTYPE=${line#* }
}
get /
[[ "$CODE" == 200 ]] || fail fetch "/ answered $CODE, not 200"
[[ "$CTYPE" == text/html* ]] || fail fetch "/ answered $CTYPE, not HTML"
static=$(find "$DOCROOT/assets" -type f 2> /dev/null | LC_ALL=C sort | head -n 1)
[[ -n "$static" ]] || fail fetch "the install placed no file under $DOCROOT/assets to fetch"
get "/assets/${static#"$DOCROOT"/assets/}"
[[ "$CODE" == 200 ]] || fail fetch "the static file /assets/${static#"$DOCROOT"/assets/} answered $CODE, not 200"
get /search-index
[[ "$CODE" == 200 ]] || fail fetch "/search-index answered $CODE, not 200"
[[ "$CTYPE" == application/json* ]] || fail fetch "/search-index answered $CTYPE, not application/json (SM1562: lazysite-common does not recommend libtemplate-plugin-json-escape-perl, so a clean install answers the raw template)"
perl -MJSON::PP -e 'local $/; my $t = <STDIN>; JSON::PP->new->decode($t); exit 0' < "$WORK/body" 2> /dev/null || fail fetch "/search-index body is not JSON"
ok fetch

# ---- remove
find "$WWW/$DOMAIN" 2> /dev/null | LC_ALL=C sort > "$WORK/before"
[[ -s "$WORK/before" ]] || fail remove "no site files to compare"
try remove apt-get remove -y lazysite-nginx lazysite-common
find "$WWW/$DOMAIN" 2> /dev/null | LC_ALL=C sort > "$WORK/after"
[[ -d "$DOCROOT" ]] || fail remove "apt remove took the docroot $DOCROOT"
cmp -s "$WORK/before" "$WORK/after" || fail remove "apt remove changed the site's files: $(diff "$WORK/before" "$WORK/after" | head -n 1)"
ok remove
echo "deb-smoke-inside: all steps ok"
