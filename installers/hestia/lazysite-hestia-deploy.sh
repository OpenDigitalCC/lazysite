#!/bin/bash
# lazysite-hestia-deploy USER DOMAIN [STAGE_DIR] [--sysop NAME] [--channel C] [--pool on|off]
#
# One-command lazysite install/upgrade for a HestiaCP domain. RUN AS ROOT.
# It folds the whole INSTALL-RUNBOOK into a single invocation:
#   1. on FIRST-TIME setup only, apply the lazysite-app web template (its
#      rebuild hook, as root, creates the extensions/ and tools/ children of the
#      0551-locked domain root and sets the base www-data docroot perms). An
#      upgrade leaves the Hestia web template untouched - it only refreshes
#      code/content/perms - so a deliberately-changed template is preserved.
#      Force a re-apply with LAZYSITE_APPLY_TEMPLATE=1.
#   2. run install.pl as the domain user to deploy/upgrade the code;
#   3. set the directory layout + permissions a www-data CGI needs (the
#      reason a plain `install.pl` as the domain user can't do it alone -
#      it can't write the locked domain root or chgrp to www-data);
#   4. drop the Hestia placeholder index.html so index.md renders.
#
# A FIRST-TIME deploy also finishes a working site (n807, SM1427), so a new site is
# this one command and nothing chained after it:
#   - the lazysite-proxy nginx template is applied with lazysite-app, when Hestia
#     has it (when it does not, the script says so and names the command that
#     copies it);
#   - site_url is set to https://DOMAIN when lazysite.conf holds no absolute one
#     (through install.pl --site-url), so a claim link made on the command line
#     is a full URL;
#   - /etc/lazysite/sites.d/DOMAIN is written (docroot, cgibin, owner, channel,
#     policy=manual - the format `lazysite provision` writes) unless one exists;
#   - --channel C is the site's update channel (default edge in the registry; the
#     conf is set only when it is given, as `lazysite provision` does);
#   - --sysop NAME, once the health check passes, runs setup-sysop for NAME as the
#     site user and prints the claim link as a full https://DOMAIN/claim?... URL.
#     Without it the script says how to add one. A rerun on a site that already has
#     accounts does what setup-sysop does there, and says so.
# It ends with one summary: the URLs, the claim link, the registry entry, the probe.
#
# THE FastCGI POOL (n881, ruling 292) is ON BY DEFAULT for a site on the lazysite-app
# template, on every deploy and upgrade, with no option: the root-owned launcher and
# the lazysite@.service unit are installed from the release, the pool conf is written,
# the lazysite-fcgi Hestia template is installed or refreshed, the pool is started, and
# only once it ANSWERS on its socket is the site moved to lazysite-fcgi. Before the pool
# is started the site's own processor is compiled as the site user, and a module it lacks
# is named with its Debian package. A pool that does not start leaves the site on
# lazysite-app (it keeps serving) and prints one FAIL line saying why - the cause, with
# the unit's last journal lines when it did not answer - and the deploy ends with exit 6
# (SM1540, ruling 356). A site on any other template is left alone. `--pool off` is the per-site opt-out:
# it puts lazysite-app back, stops and disables the pool, removes its conf, and
# records pool=off in the registry entry so every later upgrade keeps it; `--pool on`
# clears the opt-out. The registry key is pool=on (switched on here) or pool=off.
#
# Exit status (read by lazysite-hestia-update-all.sh; Q16f):
#   0  installed, and the site passed the health check after the repair
#   1  the install or its verification failed (or install.pl's own non-zero)
#   2  a mistake in the invocation, or no install.pl in STAGE_DIR
#   4  SKIPPED by the site's update channel (stable site, edge build) - nothing
#      touched
#   5  installed, and the site is NOT serviceable: the health check still names
#      a failure after the permission pass and the repair - a human is needed
#   6  installed, and serving on lazysite-app (plain CGI), but the FastCGI pool did
#      not start (SM1540, ruling 356): the summary says FAIL and why, and a human
#      fixes the cause and runs the deploy again
#
# LAZYSITE_FORCE_SECURITY=1 (SM1307, set by lazysite-hestia-update-all.sh
# --force-security) passes --force-security to install.pl, for the channel
# check and the upgrade: a site whose update_channel refuses the build takes it
# anyway, and only when the release's manifest declares security_critical -
# install.pl refuses the flag for any other payload, and so does this script.
#
# STAGE_DIR is the unpacked release (defaults to this script's dir, so it
# works straight from inside an extracted tarball: installers/hestia/..).
set -e

# SM850: where a site's engine tree is - <docroot>-lazysite once it has been
# moved out of the document root (SM293), <docroot>/lazysite before. The rule
# Lazysite::Paths::lazysite_dir states; t/lint/37 runs this copy against it.
# Built by hand, this script took a migrated site for a FIRST-TIME install on
# every upgrade (re-applying the Hestia web template and rebuilding the vhost),
# re-ran the manager's first-run setup, and swept and locked the permissions of
# an engine tree that was no longer there - leaving the real one's secrets as
# the install wrote them.
lazysite_dir() {
    local d="$1"
    while [ "${d%/}" != "$d" ]; do d="${d%/}"; done
    if [ -d "$d-lazysite" ]; then printf '%s\n' "$d-lazysite"; else printf '%s\n' "$d/lazysite"; fi
}

USAGE="usage: $0 USER DOMAIN [STAGE_DIR] [--sysop NAME] [--channel edge|beta|stable|certified] [--pool on|off]"
SYSOP=""; CHANNEL=""; POOL_REQ=""; POS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --sysop)      [ $# -ge 2 ] || { echo "$0: --sysop needs a name" >&2; echo "$USAGE" >&2; exit 2; }
                  SYSOP="$2"; shift 2 ;;
    --sysop=*)    SYSOP="${1#--sysop=}"; shift ;;
    --channel)    [ $# -ge 2 ] || { echo "$0: --channel needs a value" >&2; echo "$USAGE" >&2; exit 2; }
                  CHANNEL="$2"; shift 2 ;;
    --channel=*)  CHANNEL="${1#--channel=}"; shift ;;
    --pool)       [ $# -ge 2 ] || { echo "$0: --pool needs on or off" >&2; echo "$USAGE" >&2; exit 2; }
                  POOL_REQ="$2"; shift 2 ;;
    --pool=*)     POOL_REQ="${1#--pool=}"; shift ;;
    -*)           echo "$0: unknown option '$1'" >&2; echo "$USAGE" >&2; exit 2 ;;
    *)            POS+=("$1"); shift ;;
  esac
done
U="${POS[0]:-}"; DOMAIN="${POS[1]:-}"; STAGE_ARG="${POS[2]:-}"
STAGE="${STAGE_ARG:-$(cd "$(dirname "$0")/../.." && pwd)}"
[ -n "$U" ] && [ -n "$DOMAIN" ] && [ "${#POS[@]}" -le 3 ] || { echo "$USAGE" >&2; exit 2; }
# Refused before anything is touched: a name or channel the tools would refuse after
# the install has run.
case "$CHANNEL" in ""|edge|beta|stable|certified) ;;
  *) echo "$0: --channel must be edge, beta, stable or certified (got '$CHANNEL')" >&2; exit 2 ;; esac
case "$POOL_REQ" in ""|on|off) ;;
  *) echo "$0: --pool must be on or off (got '$POOL_REQ')" >&2; exit 2 ;; esac
if [ -n "$SYSOP" ] && ! printf '%s' "$SYSOP" | grep -Eq '^[A-Za-z0-9_.-]+$'; then
  echo "$0: --sysop NAME may hold letters, digits, '.', '_' and '-' only (got '$SYSOP')" >&2; exit 2
fi
# n808: USER and DOMAIN become path parts (/home/USER/web/DOMAIN) and the registry file's
# name, so they are refused unless plain, before anything is touched: a host name of
# letters, digits, dots and hyphens with no leading dot or hyphen (no slash, no space), and
# a user name of letters, digits, '.', '_' and '-' with no leading dot or hyphen. That USER
# is a Hestia user is asked of Hestia itself (check_hestia_user).
if ! printf '%s' "$DOMAIN" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9.-]*$'; then
  echo "$0: DOMAIN must be a plain host name: letters, digits, dots and hyphens, no slash or space, no leading dot or hyphen (got '$DOMAIN')" >&2; exit 2
fi
if ! printf '%s' "$U" | grep -Eq '^[A-Za-z0-9_][A-Za-z0-9_.-]*$'; then
  echo "$0: USER must be a Hestia user name: letters, digits, '.', '_' and '-', no slash or space, no leading dot or hyphen (got '$U')" >&2; exit 2
fi
# n958: LAZYSITE_DEPLOY_FUNCTIONS_ONLY=1 is for the parity tests that source this file for
# its functions (see "functions end" below); a real run never sets it.
[ -n "${LAZYSITE_DEPLOY_FUNCTIONS_ONLY:-}" ] || [ "$(id -u)" = 0 ] || { echo "$0: must run as root (it sets ownership/perms)" >&2; exit 1; }
# SM892 D4: install.sh is now a signpost that refuses everything, so this
# script drives install.pl - the implementation - directly, with an explicit
# --mode. Going through the wrapper would hit the refusal; going through it
# *without* a mode is what the ruling forbids.
[ -f "$STAGE/install.pl" ] || { echo "$0: no install.pl under STAGE '$STAGE'" >&2; exit 2; }

# SM1236: the CLI as this host runs it, for the hints below. The batch updater
# passes its spelling in LAZYSITE_CLI; the tarball puts no `lazysite` on PATH.
if [ -n "${LAZYSITE_CLI:-}" ]; then
  LZS_CLI="$LAZYSITE_CLI"
elif command -v lazysite >/dev/null 2>&1; then
  LZS_CLI=lazysite
else
  LZS_CLI="perl $STAGE/tools/lazysite-cli.pl"
fi

HESTIA=/usr/local/hestia
DOM="/home/$U/web/$DOMAIN"
DOC="$DOM/public_html"
CGI="$DOM/cgi-bin"

# n807: functions begin (t/tools/624 sources this block with stubs)
# Each reads the script's variables (U DOMAIN DOM DOC CGI LZ STAGE HESTIA CHANNEL
# SYSOP LZS_CLI) and prints what it did.

# n808: USER is asked of Hestia, so a name Hestia does not hold is refused (exit 2) before
# the template, the install or the registry is touched.
check_hestia_user() {
  "$HESTIA/bin/v-list-user" "$U" >/dev/null 2>&1 \
    || { echo "$0: '$U' is not a Hestia user ($HESTIA/bin/v-list-user refused it)" >&2; exit 2; }
}

# lazysite-proxy is the nginx template that hands a protected section's static files
# back to Apache. Hestia has it only once the template is copied in.
apply_proxy_template() {
  if [ -f "$HESTIA/data/templates/web/nginx/lazysite-proxy.tpl" ]; then
    echo "==> applying lazysite-proxy nginx template (first-time setup)"
    "$HESTIA/bin/v-change-web-domain-proxy-tpl" "$U" "$DOMAIN" lazysite-proxy \
      || echo "  (could not apply lazysite-proxy - run: $HESTIA/bin/v-change-web-domain-proxy-tpl $U $DOMAIN lazysite-proxy)"
  else
    echo "==> lazysite-proxy is not installed in Hestia, so the nginx front end keeps its stock proxy"
    echo "    (static files in a protected section are then served before lazysite sees the request)."
    echo "    Copy it in, then apply it:"
    echo "      cp $STAGE/installers/hestia/lazysite-proxy.tpl $STAGE/installers/hestia/lazysite-proxy.stpl $HESTIA/data/templates/web/nginx/"
    echo "      $HESTIA/bin/v-change-web-domain-proxy-tpl $U $DOMAIN lazysite-proxy"
  fi
}

# site_url: an absolute address, set through install.pl when the conf has none.
# `${REQUEST_SCHEME}://${SERVER_NAME}` (the seeded template) is not one: only a web
# request can expand it, so a claim link made here had no host.
set_site_url() {
  local conf="$LZ/lazysite.conf" cur
  [ -f "$conf" ] || return 0
  cur="$(sed -n 's/^site_url:[[:space:]]*//p' "$conf" | head -1)"
  case "$cur" in
    *'$'*) ;;
    http://*|https://*) echo "==> site_url is already $cur - left as it is"; return 0 ;;
  esac
  echo "==> setting site_url to https://$DOMAIN"
  sudo -u "$U" perl "$STAGE/install.pl" --site-url "https://$DOMAIN" --docroot "$DOC" \
    || echo "  (could not set site_url - run: sudo -u $U perl $STAGE/install.pl --site-url https://$DOMAIN --docroot $DOC)"
}

# --channel C is the site's update channel; `lazysite provision` sets the conf key
# only when it is given, and so does this.
set_site_channel() {
  [ -n "$CHANNEL" ] || return 0
  echo "==> update channel: $CHANNEL"
  sudo -u "$U" perl "$STAGE/install.pl" --channel "$CHANNEL" --docroot "$DOC" \
    || echo "  (could not set the channel - run: sudo -u $U perl $STAGE/install.pl --channel $CHANNEL --docroot $DOC)"
}

# n970: the Hestia web template and nginx proxy template the domain had BEFORE the first deploy
# put it on lazysite's, kept in the registry entry as prior_template= and prior_proxy= so that
# `lazysite-hestia-domain remove` can put them back. PRIOR_TPL and PRIOR_PROXY hold what is to be
# (or already is) in the entry. The keys are read from Hestia's own record (USER's web.conf,
# TPL='...' and PROXY='...'; PROXY_TPL is read too, as the lister does); a proxy value of yes or
# no is a switch, not a template name. A value already in the entry is never replaced, and a
# domain already on a lazysite template has nothing to put back.
# (The Perl twin is note_prior_templates in tools/lazysite-hestia-domain.pl.)
note_prior_templates() {
  local dir="${LAZYSITE_REGISTRY_DIR:-/etc/lazysite/sites.d}" reg wc l line web proxy tmp new=""
  reg="$dir/$DOMAIN"
  wc="$HESTIA/data/users/$U/web.conf"
  PRIOR_TPL=""; PRIOR_PROXY=""
  if [ -f "$reg" ]; then
    PRIOR_TPL="$(sed -n 's/^[[:space:]]*prior_template[[:space:]]*=[[:space:]]*//p' "$reg" | head -n 1)"
    PRIOR_PROXY="$(sed -n 's/^[[:space:]]*prior_proxy[[:space:]]*=[[:space:]]*//p' "$reg" | head -n 1)"
  fi
  line=""
  if [ -f "$wc" ]; then
    while IFS= read -r l || [ -n "$l" ]; do
      case "$l" in "DOMAIN='$DOMAIN' "*) line="$l"; break ;; esac
    done < "$wc"
  fi
  web="$(printf ' %s\n' "$line" | sed -n "s/^.* TPL='\([^']*\)'.*/\1/p" | head -n 1)"
  proxy="$(printf ' %s\n' "$line" | sed -n "s/^.* PROXY='\([^']*\)'.*/\1/p" | head -n 1)"
  case "$proxy" in ''|yes|no)
    proxy="$(printf ' %s\n' "$line" | sed -n "s/^.* PROXY_TPL='\([^']*\)'.*/\1/p" | head -n 1)" ;; esac
  case "$proxy" in yes|no) proxy="" ;; esac
  if [ -z "$PRIOR_TPL" ] && [ -n "$web" ]; then
    case "$web" in
      lazysite|lazysite-app|lazysite-cgi|lazysite-fcgi) ;;
      *) PRIOR_TPL="$web"; new="$new prior_template=$web" ;;
    esac
  fi
  if [ -z "$PRIOR_PROXY" ] && [ -n "$proxy" ] && [ "$proxy" != lazysite-proxy ]; then
    PRIOR_PROXY="$proxy"; new="$new prior_proxy=$proxy"
  fi
  [ -n "$new" ] || return 0
  echo "==> recorded the templates the domain had, for remove to put back:$new"
  [ -e "$reg" ] || return 0   # write_registry makes the entry and carries them
  tmp="$reg.tmp.$$"
  {
    cat "$reg"
    [ -z "$(tail -c1 "$reg")" ] || echo
    case "$new" in *prior_template=*) echo "prior_template=$web" ;; esac
    case "$new" in *prior_proxy=*) echo "prior_proxy=$proxy" ;; esac
  } > "$tmp" && chmod 0644 "$tmp" && mv -f "$tmp" "$reg" || rm -f "$tmp"
  return 0
}

# The registry entry `lazysite provision` writes (registry_record in
# tools/lazysite-cli.pl: docroot, cgibin, owner, channel, policy, in that order).
# That verb refuses root and this script is root, so the five lines are written here;
# t/tools/624 holds the order to the CLI's. An existing entry is never overwritten.
write_registry() {
  local dir="${LAZYSITE_REGISTRY_DIR:-/etc/lazysite/sites.d}" tmp
  REGISTRY_PATH="$dir/$DOMAIN"
  if [ -e "$REGISTRY_PATH" ]; then
    REGISTRY_NOTE="already present, left unchanged"
    return 0
  fi
  mkdir -p "$dir"
  tmp="$REGISTRY_PATH.tmp.$$"
  {
    echo "docroot=$DOC"
    echo "cgibin=$CGI"
    echo "owner=$U"
    echo "channel=${CHANNEL:-edge}"
    echo "policy=manual"
    if [ -n "${PRIOR_TPL:-}" ]; then echo "prior_template=$PRIOR_TPL"; fi
    if [ -n "${PRIOR_PROXY:-}" ]; then echo "prior_proxy=$PRIOR_PROXY"; fi
  } > "$tmp"
  chmod 0644 "$tmp"
  mv -n "$tmp" "$REGISTRY_PATH"
  rm -f "$tmp"
  REGISTRY_NOTE="written"
}

# setup-sysop NAME as the site user, after the health check passed. Sets CLAIM_URL to
# the full https://DOMAIN/claim?... link. On a site that already has accounts it
# does what setup-sysop does there and says so.
run_setup_sysop() {
  local out rc path
  CLAIM_URL=""
  if [ -s "$LZ/auth/users" ]; then
    echo "==> this site already has accounts. setup-sysop makes '$SYSOP' an operator here too"
    echo "    and issues a new single-use link; if '$SYSOP' already exists, their password is"
    echo "    cleared until they follow it."
  else
    echo "==> setup-sysop for '$SYSOP' (as $U)"
  fi
  set +e
  out="$(sudo -u "$U" perl "$DOM/tools/lazysite-users.pl" --docroot "$DOC" setup-sysop --user "$SYSOP" 2>&1)"
  rc=$?
  set -e
  printf '%s\n' "$out"
  if [ "$rc" != 0 ]; then
    echo "ERROR: setup-sysop for '$SYSOP' failed (exit $rc). The site is deployed; run it by hand:" >&2
    echo "  sudo -u $U perl $DOM/tools/lazysite-users.pl --docroot $DOC setup-sysop --user $SYSOP" >&2
    return 1
  fi
  path="$(printf '%s\n' "$out" | grep -o '/claim?[^[:space:]]*' | head -1 || true)"
  [ -n "$path" ] && CLAIM_URL="https://$DOMAIN$path"
  return 0
}

# One summary at the end: where the site is, how to get in, what was registered, and
# how to probe the front end.
print_summary() {
  local reg
  echo
  echo "==> $DOMAIN is deployed"
  echo "    site:      https://$DOMAIN/"
  echo "    manager:   https://$DOMAIN/manager/"
  if [ "$POOL_FAILED" = 1 ]; then
    echo "    pool:      FAIL - ${POOL_WHY:-the pool could not be started}; the site is serving on lazysite-app (plain CGI)"
  fi
  if [ -n "$SYSOP" ] && [ -n "${CLAIM_URL:-}" ]; then
    echo "    claim:     $CLAIM_URL"
    echo "               (single-use link for '$SYSOP' to set their own password)"
    echo "               it is a credential for 24 hours: do not paste it into a ticket or a log"
  elif [ -n "$SYSOP" ]; then
    echo "    claim:     none - setup-sysop for '$SYSOP' did not finish (see above)"
  else
    echo "    claim:     none - no sysop yet; rerun with:  $0 $U $DOMAIN${STAGE_ARG:+ $STAGE_ARG} --sysop NAME"
  fi
  reg="${LAZYSITE_REGISTRY_DIR:-/etc/lazysite/sites.d}/$DOMAIN"
  if [ -n "${REGISTRY_NOTE:-}" ]; then
    echo "    registry:  $reg ($REGISTRY_NOTE)"
  elif [ -e "$reg" ]; then
    echo "    registry:  $reg (present, unchanged: only a first-time deploy writes it)"
  else
    echo "    registry:  none for this site (only a first-time deploy writes one)"
  fi
  echo "    probe:     curl -sI https://$DOMAIN/ | grep -i x-lazysite-front        # X-Lazysite-Front: hestia-proxy/acl"
  echo "               grep -n X-Forwarded-For $HESTIA/data/templates/web/nginx/lazysite-proxy.*tpl   # trusted_proxies: the front end must overwrite it"
}

# n881: THE FastCGI POOL (ruling 292: on by default for a lazysite-app site).
# These read the script's variables (U DOMAIN DOC CGI LZ STAGE HESTIA POOL_REQ) and
# the knobs the tests move: LAZYSITE_REGISTRY_DIR, LAZYSITE_POOLS_DIR,
# LAZYSITE_HESTIA_USERS, LAZYSITE_UNIT_DIR, LAZYSITE_POOL_LAUNCHER_DIR,
# LAZYSITE_RUN_DIR, LAZYSITE_APACHE_DIR, LAZYSITE_POOL_WAIT, LAZYSITE_FINDINGS_FILE.
POOL_WHY=""
POOL_HANDLED=0
POOL_FAILED=0
POOL_JOURNAL=""

pool_registry() { printf '%s\n' "${LAZYSITE_REGISTRY_DIR:-/etc/lazysite/sites.d}/$DOMAIN"; }
pool_conf()     { printf '%s\n' "${LAZYSITE_POOLS_DIR:-/etc/lazysite/pools}/$DOMAIN.conf"; }
pool_sock()     { printf '%s\n' "${LAZYSITE_RUN_DIR:-/run/lazysite}/$DOMAIN.sock"; }

# The site's web template as Hestia records it (web.conf, TPL=), or empty.
domain_web_tpl() {
  local wc="${LAZYSITE_HESTIA_USERS:-$HESTIA/data/users}/$U/web.conf" line v
  [ -f "$wc" ] || return 0
  while IFS= read -r line; do
    case "$line" in "DOMAIN='$DOMAIN' "*) ;; *) continue ;; esac
    case " $line" in *" TPL='"*) ;; *) return 0 ;; esac
    v=" $line"; v="${v#*" TPL='"}"
    printf '%s\n' "${v%%\'*}"
    return 0
  done < "$wc"
  return 0
}

# pool= in the site's registry entry: on (the deploy switched it on), off (the
# operator's opt-out), or empty.
registry_pool_get() {
  local f; f="$(pool_registry)"
  [ -f "$f" ] || return 0
  sed -n 's/^pool=//p' "$f" | tail -1
}

# registry_pool_set VALUE - set the key; an empty VALUE removes it. A site with no
# entry gets one first (the same five lines a first deploy writes, channel from the
# site's own conf), because the key has to live somewhere every upgrade reads.
registry_pool_set() {
  local val="$1" f tmp ch
  f="$(pool_registry)"
  if [ ! -f "$f" ]; then
    [ -n "$val" ] || return 0
    ch="$(sed -n 's/^update_channel:[[:space:]]*//p' "$LZ/lazysite.conf" 2>/dev/null | head -1)"
    case "$ch" in edge|beta|stable|certified) ;; *) ch="" ;; esac
    ( CHANNEL="${CHANNEL:-$ch}"; write_registry >/dev/null )
  fi
  tmp="$f.tmp.$$"
  { grep -v '^pool=' "$f" || true; } > "$tmp"
  [ -z "$val" ] || echo "pool=$val" >> "$tmp"
  chmod 0644 "$tmp"
  mv -f "$tmp" "$f"
}

# One line for the console and, when the updater gave a findings file, one NOTE for
# its quiet report.
pool_note() {
  echo "    pool: $1"
  [ -z "${LAZYSITE_FINDINGS_FILE:-}" ] || printf '%s\t%s\n' "$DOMAIN" "NOTE: pool $1" >> "$LAZYSITE_FINDINGS_FILE"
  return 0
}

# Does the socket serve? A real request, as a front end sends one: HEAD / with the
# params Apache's mod_proxy_fcgi passes, and the house agent User-Agent so the
# engine's own visitor log records it as bot traffic, not a visit. It passes on an
# answer that starts with a Status: or Content-type: header, is not a 5xx, and ends
# in END_REQUEST. A management record is not a test: the launcher's FCGI workers never
# answer GET_VALUES (found on the first real host), and a socket file alone proves
# nothing (the launcher binds it before it execs the worker and leaves it behind).
# On failure PROBE_WHY says what came back (a Status line, or the first bytes).
PROBE_WHY=""
pool_answers() {
  PROBE_WHY="$(perl -MSocket -e '
    my ($sock, $doc, $dom) = @ARGV;
    sub why { my $m = shift; $m =~ s/[^\x20-\x7e]/?/g; print substr($m, 0, 80); exit 1 }
    sub rec { my ($t, $c) = @_; pack("CCnnCC", 1, $t, 1, length $c, 0, 0) . $c }
    sub nv  { my ($n, $v) = @_; my $l = sub { length($_[0]) < 128 ? chr(length $_[0]) : pack("N", length($_[0]) | 0x80000000) };
              $l->($n) . $l->($v) . $n . $v }
    my %p = (REQUEST_METHOD => "HEAD", REQUEST_URI => "/", SCRIPT_NAME => "/lazysite-pool",
      SCRIPT_FILENAME => "$doc/lazysite-pool", DOCUMENT_ROOT => $doc, SERVER_NAME => $dom,
      HTTP_HOST => $dom, SERVER_PORT => 80, SERVER_PROTOCOL => "HTTP/1.1", REMOTE_ADDR => "127.0.0.1",
      GATEWAY_INTERFACE => "CGI/1.1", HTTP_USER_AGENT => "lazysite-agent/deploy-probe");
    socket(S, AF_UNIX, SOCK_STREAM, 0) or why("no socket: $!");
    connect(S, sockaddr_un($sock)) or why("cannot connect: $!");
    $SIG{ALRM} = sub { why("no answer within 3 seconds") };
    alarm 3;
    my $req = rec(1, pack("nCx5", 1, 0)) . rec(4, join "", map { nv($_, $p{$_}) } sort keys %p) . rec(4, "") . rec(5, "");
    syswrite(S, $req) or why("cannot write: $!");
    my ($buf, $out, $end) = ("", "", 0);
    while (!$end) {
      my $n = sysread(S, $buf, 65536, length $buf);
      defined $n && $n > 0 or last;
      while (length $buf >= 8) {
        my (undef, $t, undef, $len, $pad) = unpack("CCnnC", $buf);
        last if length $buf < 8 + $len + $pad;
        my $c = substr($buf, 8, $len);
        $buf = substr($buf, 8 + $len + $pad);
        $out .= $c if $t == 6;
        if ($t == 3) { $end = 1; last }
      }
    }
    $out =~ /\A(?:Status:\s*(\d+)[^\r\n]*|Content-type:)/i or why("answered " . (length $out ? $out : length $buf ? $buf : "nothing"));
    my $st = $1;
    why("answered " . ($out =~ /\A([^\r\n]*)/)[0]) if defined $st && $st >= 500;
    $end or why("no END_REQUEST");
    exit 0;
  ' "$1" "$DOC" "$DOMAIN" 2>/dev/null)"
}

pool_wait_serving() {
  local sock="$1" max="${LAZYSITE_POOL_WAIT:-15}" deadline
  deadline=$(( SECONDS + max ))
  while :; do
    if systemctl is-active --quiet "lazysite@$DOMAIN.service" && pool_answers "$sock"; then return 0; fi
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 1
  done
}

# The template revision a file carries (`# lazysite-template-rev: X`), or empty.
pool_tpl_rev() {
  [ -f "$1" ] || return 0
  sed -n 's/^[[:space:]]*#[[:space:]]*lazysite-template-rev:[[:space:]]*\([^[:space:]]*\).*/\1/p' "$1" | head -1
}

# lazysite-fcgi.tpl/.stpl and its rebuild hook into Hestia's apache2/php-fpm
# templates: missing, or older than the release's (no revision counts as older). The
# old copy is kept as NAME.EXT.bak-STAMP, as the updater keeps it (SM1196).
pool_install_templates() {
  local dir="$HESTIA/data/templates/web/apache2/php-fpm" ext s t sr tr mode stamp
  stamp="$(date +%Y%m%d%H%M%S)"
  [ -d "$dir" ] || { POOL_WHY="Hestia has no $dir to put the lazysite-fcgi template in"; return 1; }
  for ext in tpl stpl sh; do
    s="$STAGE/installers/hestia/lazysite-fcgi.$ext"; t="$dir/lazysite-fcgi.$ext"
    [ -f "$s" ] || { POOL_WHY="the release has no $s"; return 1; }
    if [ -f "$t" ]; then
      cmp -s "$s" "$t" && continue
      sr="$(pool_tpl_rev "$s")"; tr="$(pool_tpl_rev "$t")"
      if [ -n "$tr" ] && [ -n "$sr" ] && ! [[ "$tr" < "$sr" ]]; then continue; fi
      cp -p "$t" "$t.bak-$stamp" || { POOL_WHY="could not back up $t"; return 1; }
    fi
    mode=644; [ "$ext" = sh ] && mode=755
    install -m "$mode" "$s" "$t" || { POOL_WHY="could not write $t"; return 1; }
    echo "    installed: $t"
  done
  return 0
}

# Apache must have mod_proxy and mod_proxy_fcgi BEFORE the template is applied: a
# vhost that names proxy:unix: on an Apache without them fails its configuration
# test and the whole host's Apache stays down.
pool_apache_ready() {
  local dir="${LAZYSITE_APACHE_DIR:-/etc/apache2}" m
  for m in proxy proxy_fcgi; do
    [ -e "$dir/mods-enabled/$m.load" ] && continue
    a2enmod -q "$m" >/dev/null 2>&1 \
      || { POOL_WHY="Apache module $m is not enabled and a2enmod could not enable it (run: a2enmod proxy proxy_fcgi)"; return 1; }
  done
  return 0
}

# SM1499 (follow-up 2): WHERE HESTIA KEEPS THE VHOSTS IT RENDERED FOR THIS DOMAIN
# (apache2.conf and apache2.ssl.conf, the same files the updater's VHOST column reads).
pool_vhost_dir() { printf '%s\n' "${LAZYSITE_VHOST_DIR:-/home/$U/conf/web/$DOMAIN}"; }

# Is the vhost Hestia rendered for this site made from older templates than the release's?
# Hestia keeps a rendered vhost until a rebuild, so a template installed over the old one
# reaches no site by itself (and edge's was patched by hand). The definition of "older"
# is the updater's VHOST column's (lzs_vhost_verdict, SM1510): the Apache files are read
# against lazysite-fcgi's revision, the nginx files against lazysite-proxy's. A site with
# no rendered file to read is not judged stale here; the routing check below is what tells.
pool_vhost_stale() {
  local web proxy
  # The definition lives in one file the updater sources too; read when it is needed, so
  # the release that is being deployed is the one asked.
  . "$STAGE/installers/hestia/lazysite-hestia-vhost.sh"
  web="$(pool_tpl_rev "$STAGE/installers/hestia/lazysite-fcgi.stpl")"
  proxy="$(pool_tpl_rev "$STAGE/installers/hestia/lazysite-proxy.stpl")"
  [ "$(lzs_vhost_verdict "$(pool_vhost_dir)" "$web" "$proxy")" = rebuild ]
}

# SM1510: bring every file the updater checks onto the release's templates. Hestia's
# v-change-web-domain-tpl renders the Apache files only, so a site already on the pool
# kept its nginx files (lazysite-proxy) and the rollout still said "rebuild" for it;
# v-rebuild-web-domain renders the Apache and the nginx files from the templates Hestia
# holds, on the template the domain already has.
pool_rebuild_vhost() {
  "$HESTIA/bin/v-rebuild-web-domain" "$U" "$DOMAIN" yes \
    || { POOL_WHY="Hestia refused to rebuild the vhost from the release's templates"; return 1; }
  pool_note "vhost rebuilt from the release's templates"
}

# Does Apache, asked for / the way nginx asks it, send the page to the pool? The pool
# answering on its socket (pool_answers) proves nothing about the vhost: on the first
# real host every page got Apache's stock 403 or 404 while the pool answered 200 over
# its socket. So the request is made of Apache itself, at the address and port its
# rendered vhost listens on (the <VirtualHost IP:PORT> line, SSL first), with the house
# probe User-Agent and a short timeout. It passes on a 2xx or 3xx whose body is not an
# error page (a <title> that is a status or an 's and Hestia's stock
# pages). Anything else - 403, 404, a 5xx, no answer, no vhost to read - fails, and
# ROUTE_WHY says which. A probe that could not run is not a pass.
ROUTE_WHY=""
pool_routes() {
  local dir file scheme ip port out code body rc=0 tried=0
  dir="$(pool_vhost_dir)"
  ROUTE_WHY=""
  for file in "$dir/apache2.ssl.conf" "$dir/apache2.conf"; do
    [ -f "$file" ] || continue
    case "$file" in *.ssl.conf) scheme=https ;; *) scheme=http ;; esac
    ip="$(sed -n 's/^[[:space:]]*<VirtualHost[[:space:]]\{1,\}\(.*\):\([0-9]\{1,\}\)>.*/\1/p' "$file" | head -1)"
    port="$(sed -n 's/^[[:space:]]*<VirtualHost[[:space:]]\{1,\}\(.*\):\([0-9]\{1,\}\)>.*/\2/p' "$file" | head -1)"
    [ -n "$ip" ] && [ -n "$port" ] || continue
    [ "$ip" != '*' ] || ip=127.0.0.1
    tried=1
    rc=0
    out="$(curl -sk --max-time 10 -A 'lazysite-agent/deploy-probe' --resolve "$DOMAIN:$port:$ip" \
      -w '\n%{http_code}' "$scheme://$DOMAIN:$port/" 2>/dev/null)" || rc=$?
    code="${out##*$'\n'}"
    body="${out%$'\n'*}"
    if [ "$rc" != 0 ] || ! [[ "$code" =~ ^[0-9]{3}$ ]] || [ "$code" = 000 ]; then
      ROUTE_WHY="Apache did not answer at $scheme://$DOMAIN:$port/ (address $ip, curl exit $rc)"
      return 1
    fi
    case "$code" in
      2??|3??) ;;
      *) ROUTE_WHY="Apache answered $code for $scheme://$DOMAIN:$port/, so its vhost does not send pages to the pool"
         return 1 ;;
    esac
    if printf '%s' "$body" | grep -Eiq '<title>[[:space:]]*([45][0-9]{2}\b|forbidden|not found|index of)'; then
      ROUTE_WHY="Apache answered $code for $scheme://$DOMAIN:$port/ with an error page, so its vhost does not send pages to the pool"
      return 1
    fi
    break    # the SSL vhost when there is one, else the plain one: one question
  done
  [ "$tried" = 1 ] || { ROUTE_WHY="no rendered Apache vhost with a <VirtualHost IP:PORT> line under $dir to ask"; return 1; }
  return 0
}

# Ruling 310: THE POOL RUNS AS THE SITE'S OWN USER, as lazysite-hestia-domain.pl --fcgi
# writes it. Until 0.17.8 this script wrote USER=www-data, so a conf already on the host
# says www-data: that exact value is the old default and moves to the site user (the
# stores are chowned to the site user by the permission pass of every deploy, and the
# running pool is restarted by pool_on). Any other USER= is an operator's choice and is
# never touched. A second run finds the site user there and changes nothing.
pool_conf_migrate_user() {
  local conf="$1" cur
  cur="$(sed -n 's/^USER=//p' "$conf" | head -1)"
  [ "$cur" = www-data ] || return 0
  [ "$U" != www-data ] || return 0
  sed "s/^USER=www-data\$/USER=$U/" "$conf" > "$conf.tmp.$$"
  chmod --reference="$conf" "$conf.tmp.$$" 2>/dev/null || chmod 0644 "$conf.tmp.$$"
  mv -f "$conf.tmp.$$" "$conf"
  pool_note "now runs as $U, the site's own user (was www-data; ruling 310)"
  return 0
}

# SM1534 (ruling 341): THE POOL ROUTES EVERY REQUEST. The lazysite-fcgi template sends the
# pool every dynamic request, the form handler, the manager API, MCP and DAV among them, and
# it is the pool's front door (FRONT_DOOR=1) that tells them apart. A conf written by an older
# deploy has no FRONT_DOOR= line (the pool then renders pages and nothing else), so it gets
# one; a line that says no is changed too, since the template cannot work with it and the
# site would answer every form post with a page-not-found. Done before the pool is restarted,
# and so before the vhost is rebuilt: a front door answers pages exactly as the old pool
# did, so a vhost still on the old template is served meanwhile. A second run finds
# FRONT_DOOR=1 there and changes nothing.
pool_conf_front_door() {
  local conf="$1" cur
  cur="$(sed -n 's/^FRONT_DOOR=//p' "$conf" | tail -1 | tr 'A-Z' 'a-z')"
  case "$cur" in 1|true|yes|on) return 0 ;; esac
  if grep -q '^FRONT_DOOR=' "$conf"; then
    sed "s/^FRONT_DOOR=.*\$/FRONT_DOOR=1/" "$conf" > "$conf.tmp.$$"
    chmod --reference="$conf" "$conf.tmp.$$" 2>/dev/null || chmod 0644 "$conf.tmp.$$"
    mv -f "$conf.tmp.$$" "$conf"
  else
    printf 'FRONT_DOOR=1\n' >> "$conf"
  fi
  pool_note "now routes every request itself (FRONT_DOOR=1; ruling 341)"
  return 0
}

# SM1512 R2 (n969): THE POOL'S CPU AND MEMORY LIMITS. CPU_QUOTA= (a percentage such as 150%)
# and MEMORY_MAX= (a size such as 768M) in the site's pool conf become CPUQuota= and MemoryMax= in
# a drop-in for THAT INSTANCE ONLY, $LAZYSITE_DROPIN_DIR (default /etc/systemd/system)
# /lazysite@DOMAIN.service.d/50-limits.conf, and daemon-reload follows (POOL_UNIT_CHANGED). With
# MemoryMax= the drop-in also carries MemorySwapMax=0 and MemoryHigh= (MEMORY_HIGH_PERCENT of it).
# RULING 365: a key the conf leaves unset takes the default from tools/pool-limits.defaults
# (pool_default), and the deploy says so in one line; the value `off` is no limit. With both
# limits off the file is removed, and the directory when it is then empty; another drop-in an
# operator keeps there is never touched. A value that
# is not a percentage or a size is refused by name (POOL_WHY, so pool_fail says it), before
# anything is written. RELAY_NICE= is the launcher's, not the unit's, and is only checked here.
# The limit applies when the pool next starts: pool_on restarts it right after.
# lazysite-hestia-domain.pl pool_limits is the deb's twin; t/tools/894 holds the two to each other.
pool_dropin_dir()  { printf '%s\n' "${LAZYSITE_DROPIN_DIR:-/etc/systemd/system}/lazysite@$DOMAIN.service.d"; }
pool_dropin_file() { printf '%s\n' "$(pool_dropin_dir)/50-limits.conf"; }

# The last KEY= line's value in a pool conf (systemd's EnvironmentFile: the last wins), with the
# whitespace round it and one pair of quotes taken off.
pool_conf_value() {
  local v
  v="$(sed -n "s/^$2=//p" "$1" | tail -1)"
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  case "$v" in
    \"*\") v="${v#\"}"; v="${v%\"}" ;;
    \'*\') v="${v#\'}"; v="${v%\'}" ;;
  esac
  printf '%s\n' "$v"
}

# A default from the release's tools/pool-limits.defaults (the one place the launcher, both
# deploys and `lazysite check` read them from; ruling 365). Empty when the file or the key is absent.
pool_default() {
  sed -n "s/^$1=//p" "$STAGE/tools/pool-limits.defaults" 2>/dev/null | head -1
}

# MemoryHigh= for a MemoryMax= of MEM (a whole number and K, M, G or T) at PCT percent of it, in
# bytes, rounded down. Done in perl with the same sums as the deb's pool_mem_high, so the two write
# the same number.
pool_mem_high() {
  perl -MMath::BigInt -e 'my ($m, $p) = @ARGV; $m =~ /\A([0-9]+)([KMGT]?)\z/ or exit 1; my %x = ("" => 1, K => 1024, M => 1024**2, G => 1024**3, T => 1024**4); my $b = Math::BigInt->new($1)->bmul($x{$2}); my $q = $b->bmul($p)->bdiv(100); print "$q\n"' "$1" "$2"
}

# pool_limits CONF - validate the three keys and bring the drop-in to the conf. Sets POOL_WHY and
# returns 1 on a bad value; sets POOL_UNIT_CHANGED=1 when the drop-in was written or removed.
pool_limits() {
  local conf="$1" cpu mem nice dir file body="" old="" what="" dcpu dmem dnice dpct high defaulted=0 shown
  dcpu="$(pool_default CPU_QUOTA)"; dmem="$(pool_default MEMORY_MAX)"
  dnice="$(pool_default RELAY_NICE)"; dpct="$(pool_default MEMORY_HIGH_PERCENT)"
  if [ -z "$dcpu" ] || [ -z "$dmem" ] || [ -z "$dnice" ] || [ -z "$dpct" ]; then
    POOL_WHY="the release's tools/pool-limits.defaults is missing or lacks CPU_QUOTA, MEMORY_MAX, RELAY_NICE or MEMORY_HIGH_PERCENT"; return 1
  fi
  cpu="$(pool_conf_value "$conf" CPU_QUOTA)"
  mem="$(pool_conf_value "$conf" MEMORY_MAX)"
  nice="$(pool_conf_value "$conf" RELAY_NICE)"
  if [ -n "$cpu" ] && [ "$cpu" != off ] && ! [[ "$cpu" =~ ^[1-9][0-9]{0,4}%$ ]]; then
    POOL_WHY="CPU_QUOTA=$cpu in $conf is not a percentage such as 150% (or off; unset = the default $dcpu)"; return 1
  fi
  if [ -n "$mem" ] && [ "$mem" != off ] && ! [[ "$mem" =~ ^[1-9][0-9]{0,14}[KMGT]?$ ]]; then
    POOL_WHY="MEMORY_MAX=$mem in $conf is not a size such as 768M (a whole number, then K, M, G or T; or off; unset = the default $dmem)"; return 1
  fi
  if [ -n "$nice" ] && [ "$nice" != off ] && ! [[ "$nice" =~ ^([0-9]|1[0-9])$ ]]; then
    POOL_WHY="RELAY_NICE=$nice in $conf is not a whole number from 0 to 19 (or off; unset = the default $dnice)"; return 1
  fi
  # Ruling 365: an unset key is the default, `off` is no limit. Say which are the defaults.
  if [ -z "$cpu" ];  then cpu="$dcpu";   defaulted=1; shown="CPU_QUOTA=$cpu (default)"; else shown="CPU_QUOTA=$cpu"; fi
  if [ -z "$mem" ];  then mem="$dmem";   defaulted=1; shown="$shown, MEMORY_MAX=$mem (default)"; else shown="$shown, MEMORY_MAX=$mem"; fi
  if [ -z "$nice" ]; then nice="$dnice"; defaulted=1; shown="$shown, RELAY_NICE=$nice (default)"; else shown="$shown, RELAY_NICE=$nice"; fi
  if [ "$defaulted" = 1 ]; then
    pool_note "limits not set in $conf take the defaults: $shown; set a value there to change one, or off to turn it off"
  fi
  [ "$cpu" != off ] || cpu=""
  [ "$mem" != off ] || mem=""
  dir="$(pool_dropin_dir)"; file="$(pool_dropin_file)"
  if [ -z "$cpu" ] && [ -z "$mem" ]; then
    [ -f "$file" ] || return 0
    rm -f "$file" || { POOL_WHY="could not remove $file"; return 1; }
    rmdir "$dir" 2>/dev/null || true
    POOL_UNIT_CHANGED=1
    pool_note "limits removed ($file); the pool runs without them from its next restart"
    return 0
  fi
  body="# lazysite pool limits for $DOMAIN: written by the Hestia deploy from CPU_QUOTA= and MEMORY_MAX= in $conf."$'\n'
  body+="# Change them there and deploy again; this file is rewritten."$'\n'
  body+="[Service]"$'\n'
  [ -z "$cpu" ] || { body+="CPUQuota=$cpu"$'\n'; what="CPUQuota=$cpu"; }
  if [ -n "$mem" ]; then
    # No swap (ruling 365): a pool over its limit is killed and restarted, never thrashed. MemoryHigh=
    # sits a little below MemoryMax= so the kernel reclaims the pool's cache before the hard limit.
    body+="MemoryMax=$mem"$'\n'
    what="${what:+$what, }MemoryMax=$mem"
    high="$(pool_mem_high "$mem" "$dpct")"
    [ -z "$high" ] || [ "$high" = 0 ] || { body+="MemoryHigh=$high"$'\n'; what="$what, MemoryHigh=$high"; }
    body+="MemorySwapMax=0"$'\n'
    what="$what, MemorySwapMax=0"
  fi
  [ ! -f "$file" ] || old="$(cat "$file"; printf x)"
  [ "$old" != "$body"x ] || return 0
  mkdir -p "$dir" || { POOL_WHY="could not create $dir"; return 1; }
  printf '%s' "$body" > "$file.tmp.$$" || { POOL_WHY="could not write $file"; return 1; }
  chmod 0644 "$file.tmp.$$"
  mv -f "$file.tmp.$$" "$file" || { POOL_WHY="could not write $file"; return 1; }
  POOL_UNIT_CHANGED=1
  pool_note "limits set ($what) in $file; they take effect at the pool's next restart"
  return 0
}

# --pool off, and a site taken off the pool: the instance's drop-in goes with its conf.
pool_limits_off() {
  local file dir
  file="$(pool_dropin_file)"; dir="$(pool_dropin_dir)"
  [ -f "$file" ] || return 0
  rm -f "$file"
  rmdir "$dir" 2>/dev/null || true
  systemctl daemon-reload >/dev/null 2>&1 || true
  return 0
}

# SM1540 (ruling 356): THE DEBIAN PACKAGE OF A PERL MODULE, by the Debian convention
# (Foo::Bar is libfoo-bar-perl), with the few names that do not follow it. A name apt does not
# know is for the operator to look up (apt-file search Foo/Bar.pm).
perl_module_package() {
  local m="$1"
  case "$m" in
    LWP|LWP::*)    echo libwww-perl ;;
    DBD::SQLite)   echo libdbd-sqlite3-perl ;;
    *)             m="${m//::/-}"; printf 'lib%s-perl\n' "$(printf '%s' "$m" | tr 'A-Z' 'a-z')" ;;
  esac
}

# SM1540 (ruling 356): THE SITE'S OWN PROCESSOR MUST COMPILE, AS THE SITE USER, BEFORE A POOL IS
# STARTED. A pool whose workers crash-loop on a module the host lacks (n945: the check named one
# module, FCGI, and the site went on CGI with one WARN and a deploy that "succeeded") is found
# here, by compiling the processor the pool will run - perl -c loads every module it needs -
# and naming the first one that is missing, with its package. Any other compile error is quoted.
# Sets POOL_WHY.
pool_processor_compiles() {
  local proc="$CGI/lazysite-processor.pl" out rc=0 mod
  out="$(sudo -u "$U" perl -c "$proc" 2>&1)" || rc=$?
  [ "$rc" != 0 ] || return 0
  mod="$(printf '%s\n' "$out" | sed -n "s/^Can't locate \([^ ]*\)\.pm in @INC.*/\1/p" | head -1)"
  if [ -n "$mod" ]; then
    mod="${mod//\//::}"
    POOL_WHY="the site's own processor does not compile as $U: the perl module $mod is missing (apt install $(perl_module_package "$mod"))"
  else
    POOL_WHY="the site's own processor does not compile as $U ($(printf '%s\n' "$out" | head -1))"
  fi
  return 1
}

# SM1540 (ruling 356): THE POOL'S UNIT SAYS WHY IT DID NOT ANSWER. Its last ten journal lines go
# into POOL_JOURNAL, for pool_fail to quote.
pool_journal() {
  POOL_JOURNAL=""
  if command -v journalctl >/dev/null 2>&1; then
    POOL_JOURNAL="$(journalctl -u "lazysite@$DOMAIN.service" -n 10 --no-pager -o cat 2>&1 | tail -n 10)" || true
  else
    POOL_JOURNAL="(journalctl is not on this host)"
  fi
}

# Everything the pool needs on the host, from the release: the launcher (root-owned,
# outside any site's tree - it runs as root until the socket is bound), the unit,
# the pool conf (written once; a conf already there keeps what an operator tuned),
# the Hestia template. Sets POOL_UNIT_CHANGED.
pool_prepare() {
  local ldir="${LAZYSITE_POOL_LAUNCHER_DIR:-/usr/local/lib/lazysite/tools}"
  local udir="${LAZYSITE_UNIT_DIR:-/etc/systemd/system}" conf
  POOL_UNIT_CHANGED=0
  perl -MFCGI -e1 2>/dev/null \
    || { POOL_WHY="the perl FCGI module is not installed (apt install libfcgi-perl libfcgi-procmanager-perl)"; return 1; }
  pool_apache_ready || return 1
  pool_processor_compiles || return 1
  [ -f "$STAGE/tools/lazysite-pool.pl" ] || { POOL_WHY="the release has no tools/lazysite-pool.pl"; return 1; }
  [ -f "$STAGE/installers/systemd/lazysite@.service" ] || { POOL_WHY="the release has no installers/systemd/lazysite@.service"; return 1; }
  install -d -m 0755 "$ldir" || { POOL_WHY="could not create $ldir"; return 1; }
  if ! cmp -s "$STAGE/tools/lazysite-pool.pl" "$ldir/lazysite-pool.pl"; then
    install -m 0755 "$STAGE/tools/lazysite-pool.pl" "$ldir/lazysite-pool.pl" \
      || { POOL_WHY="could not install the launcher at $ldir"; return 1; }
  fi
  # The launcher reads its default limits from the file beside it (ruling 365).
  [ -f "$STAGE/tools/pool-limits.defaults" ] || { POOL_WHY="the release has no tools/pool-limits.defaults"; return 1; }
  if ! cmp -s "$STAGE/tools/pool-limits.defaults" "$ldir/pool-limits.defaults"; then
    install -m 0644 "$STAGE/tools/pool-limits.defaults" "$ldir/pool-limits.defaults" \
      || { POOL_WHY="could not install the launcher's defaults at $ldir"; return 1; }
  fi
  if ! cmp -s "$STAGE/installers/systemd/lazysite@.service" "$udir/lazysite@.service"; then
    install -m 0644 "$STAGE/installers/systemd/lazysite@.service" "$udir/lazysite@.service" \
      || { POOL_WHY="could not install the unit at $udir"; return 1; }
    POOL_UNIT_CHANGED=1
  fi
  conf="$(pool_conf)"
  if [ ! -f "$conf" ]; then
    mkdir -p "$(dirname "$conf")"
    {
      echo "# lazysite FastCGI pool for $DOMAIN - written by lazysite-hestia-deploy.sh"
      echo "# (tarball flow); consumed by lazysite@.service. WORKERS=3 (ruling 345): the relay cap is two, one worker stays for pages."
      echo "DOCROOT=$DOC"
      echo "USER=$U"
      echo "GROUP=www-data"
      echo "CGIBIN=$CGI"
      echo "FRONT_DOOR=1"
      echo "WORKERS=3"
    } > "$conf.tmp.$$"
    mv -f "$conf.tmp.$$" "$conf"
  else
    pool_conf_migrate_user "$conf"
    pool_conf_front_door "$conf"
  fi
  pool_limits "$conf" || return 1
  pool_install_templates || return 1
  return 0
}

# A pool that cannot serve: the site is put (back) on lazysite-app, the pool stopped
# so it does not restart-loop, and ONE line says why (SM1540, ruling 356: a FAIL, with the
# unit's journal under it when there is one, and the deploy ends non-zero). Never a switch
# to a pool that is not serving. The site keeps serving on lazysite-app.
pool_fail() {
  local tpl
  tpl="$(domain_web_tpl)"
  if [ "$tpl" = lazysite-fcgi ]; then
    "$HESTIA/bin/v-change-web-domain-tpl" "$U" "$DOMAIN" lazysite-app yes \
      || echo "  (could not put lazysite-app back - run: $HESTIA/bin/v-change-web-domain-tpl $U $DOMAIN lazysite-app yes)"
  fi
  registry_pool_set ''
  systemctl disable --now "lazysite@$DOMAIN.service" >/dev/null 2>&1 || true
  POOL_FAILED=1
  echo "FAIL: pool: $DOMAIN: ${POOL_WHY:-the pool could not be started}; the site stays on lazysite-app (plain CGI). Fix that and run this deploy again."
  if [ -n "$POOL_JOURNAL" ]; then
    echo "    the unit's last journal lines (journalctl -u lazysite@$DOMAIN):"
    printf '%s\n' "$POOL_JOURNAL" | sed 's/^/      /'
  fi
  return 1
}

pool_on() {
  local tpl sock
  tpl="$(domain_web_tpl)"
  sock="$(pool_sock)"
  pool_prepare || { pool_fail; return 1; }
  if [ "$POOL_UNIT_CHANGED" = 1 ]; then systemctl daemon-reload; fi
  # An upgrade replaces files under a worker that holds the engine it started with
  # (N141-05): a running pool is restarted, a stopped one is started.
  if systemctl is-active --quiet "lazysite@$DOMAIN.service"; then
    systemctl enable "lazysite@$DOMAIN.service" >/dev/null 2>&1 || true
    systemctl restart "lazysite@$DOMAIN.service" \
      || { POOL_WHY="could not restart lazysite@$DOMAIN"; pool_fail; return 1; }
  else
    systemctl enable --now "lazysite@$DOMAIN.service" >/dev/null 2>&1 \
      || { POOL_WHY="could not start lazysite@$DOMAIN"; pool_fail; return 1; }
  fi
  pool_wait_serving "$sock" \
    || { POOL_WHY="the pool did not answer on $sock${PROBE_WHY:+ ($PROBE_WHY)}"; pool_journal; pool_fail; return 1; }
  if [ "$tpl" = lazysite-fcgi ]; then
    # SM1499 (follow-up 2): a site already on the pool keeps the vhost Hestia rendered
    # until it is rebuilt, so a newer lazysite-fcgi template (installed by the step above
    # or by the updater before this ran) reaches it only if the deploy asks.
    if pool_vhost_stale; then
      pool_rebuild_vhost || { pool_fail; return 1; }
    fi
    pool_routes || { POOL_WHY="$ROUTE_WHY"; pool_fail; return 1; }
    registry_pool_set on
    echo "    FastCGI pool restarted on the new release"
    return 0
  fi
  "$HESTIA/bin/v-change-web-domain-tpl" "$U" "$DOMAIN" lazysite-fcgi yes \
    || { POOL_WHY="Hestia refused the change to lazysite-fcgi"; pool_fail; return 1; }
  # SM1510: the change rendered the Apache files; the nginx files are the ones it leaves.
  if pool_vhost_stale; then
    pool_rebuild_vhost || { pool_fail; return 1; }
  fi
  # SM1499 (follow-up 2): and only now is the site said to be on the pool: Apache is
  # asked for / and must send it there.
  pool_routes || { POOL_WHY="$ROUTE_WHY"; pool_fail; return 1; }
  registry_pool_set on
  pool_note "switched on: lazysite-fcgi, socket $sock"
  return 0
}

pool_off() {
  local tpl was=0
  tpl="$(domain_web_tpl)"
  registry_pool_set off
  if [ "$tpl" = lazysite-fcgi ]; then
    "$HESTIA/bin/v-change-web-domain-tpl" "$U" "$DOMAIN" lazysite-app yes \
      || { echo "WARN: pool: $DOMAIN: could not put lazysite-app back; the pool is left running (run: $HESTIA/bin/v-change-web-domain-tpl $U $DOMAIN lazysite-app yes)"; return 1; }
    was=1
  fi
  if systemctl is-active --quiet "lazysite@$DOMAIN.service" || systemctl is-enabled --quiet "lazysite@$DOMAIN.service" 2>/dev/null; then
    systemctl disable --now "lazysite@$DOMAIN.service" >/dev/null 2>&1 || true
    was=1
  fi
  rm -f "$(pool_conf)" "$(pool_sock)"
  pool_limits_off
  if [ "$was" = 1 ]; then pool_note "switched off: lazysite-app restored (opt-out kept in the registry; --pool on clears it)"; fi
  return 0
}

# What a deploy does about the pool. In scope: a site on lazysite-app, or on
# lazysite-fcgi with pool= in its registry entry (the deploy put it there). Any
# other template is not this deploy's to change.
pool_sync() {
  local tpl reg want
  POOL_HANDLED=0
  tpl="$(domain_web_tpl)"; reg="$(registry_pool_get)"
  case "$tpl" in
    lazysite-app) ;;
    lazysite-fcgi) [ -n "$reg" ] || tpl=other ;;
    *) tpl=other ;;
  esac
  if [ "$tpl" = other ]; then
    [ -z "$POOL_REQ" ] || echo "==> --pool $POOL_REQ ignored: $DOMAIN is not on the lazysite-app template, and the pool is only managed there"
    return 0
  fi
  want=on
  [ "$reg" = off ] && want=off
  [ -z "$POOL_REQ" ] || want="$POOL_REQ"
  POOL_HANDLED=1
  echo "==> FastCGI pool ($want)"
  if [ "$want" = on ]; then pool_on; else pool_off; fi
}
# n957 (SM1540 step 1): the install-origin marker. A small key=value file recording
# which flow installed the host, so a later deb sees a tarball host directly. Written
# only when absent - an existing marker, from either flow, is never overwritten. The
# path is LAZYSITE_INSTALL_ORIGIN for the tests. A failure to write it never fails a deploy.
write_install_origin() {
  local f="${LAZYSITE_INSTALL_ORIGIN:-/var/lib/lazysite/install-origin}" ver tmp
  [ ! -e "$f" ] || return 0
  ver="$(head -1 "$STAGE/VERSION" 2>/dev/null || true)"
  mkdir -p "$(dirname "$f")" 2>/dev/null || return 0
  tmp="$f.tmp.$$"
  {
    echo "origin=tarball"
    [ -z "$ver" ] || echo "version=$ver"
  } > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 0; }
  chmod 0644 "$tmp"
  mv -n "$tmp" "$f" 2>/dev/null || true
  rm -f "$tmp"
  return 0
}

# n807: functions end

# n958: sourced for the functions only (the parity tests): stop before anything runs.
[ -z "${LAZYSITE_DEPLOY_FUNCTIONS_ONLY:-}" ] || return 0

# n808: the user is Hestia's, asked before the docroot is looked for or anything is touched.
check_hestia_user
[ -d "$DOC" ] || { echo "$0: no docroot at $DOC" >&2; exit 1; }
LZ="$(lazysite_dir "$DOC")"

# Update-channel pre-check, BEFORE we touch anything. If this site is on the
# 'stable' channel and the build is 'edge', the upgrade will be skipped - so bail
# now, before applying the template or normalising ownership. A skip MUST be a true
# no-op: doing the pre-install chown but then exiting on the skip (before the
# corrective permission pass) left skipped sites half-configured and 500ing.
# Read-only (lazysite.conf + manifest); run as root so it can always read them.
FORCE_ARGS=()
[ "${LAZYSITE_FORCE_SECURITY:-}" = 1 ] && FORCE_ARGS=(--force-security)
set +e
perl "$STAGE/install.pl" --channel-check --docroot "$DOC" "${FORCE_ARGS[@]}"
CC=$?
set -e
# SM1307: install.pl refuses --force-security (exit 2) for a payload that does
# not declare security_critical. Nothing has been touched; stop here.
if [ "${#FORCE_ARGS[@]}" -gt 0 ] && [ "$CC" != 0 ] && [ "$CC" != 3 ]; then
  echo "==> --force-security refused by install.pl (exit $CC). Nothing touched." >&2
  exit 2
fi
if [ "$CC" = 3 ]; then
  echo "==> upgrade SKIPPED: stable channel, edge build. Nothing touched."
  exit 4
fi

# Apply the web template on FIRST-TIME setup only. An upgrade (the site already
# has a lazysite install marker) must NOT touch the Hestia web template - that
# would change Hestia state, force a vhost rebuild, and re-assert lazysite-app on
# a domain whose template was deliberately changed (e.g. reverted to keep an
# original static/SSI/PHP site working). Set LAZYSITE_APPLY_TEMPLATE=1 to force.
STATE_FILE="$LZ/.install-state.json"
# n975: A DOMAIN `remove` TOOK LAZYSITE OFF IS PUT BACK ON. `remove` leaves the engine in the
# docroot and a record in /var/lib/lazysite/removed; a deploy that finds an install marker, no
# registry entry and that record does what a first deploy does: it notes the templates, writes
# the entry, switches the templates, and the pool follows. The docroot's content and engine are
# kept (MODE stays upgrade). No entry and no record is a site deployed before the registry
# existed: it is deployed as it always was, with no template switch and no entry.
REMOVED_RECORD="${LAZYSITE_REMOVED_DIR:-/var/lib/lazysite/removed}/$DOMAIN"
NOT_ON=0
if [ -f "$STATE_FILE" ] && [ ! -e "${LAZYSITE_REGISTRY_DIR:-/etc/lazysite/sites.d}/$DOMAIN" ] && [ -e "$REMOVED_RECORD" ]; then
  NOT_ON=1
  echo "==> $DOMAIN: lazysite was removed from it (the engine is in the docroot, no registry entry), so it is put back on"
fi
if [ -n "${LAZYSITE_APPLY_TEMPLATE:-}" ] || [ ! -f "$STATE_FILE" ] || [ "$NOT_ON" = 1 ]; then
  echo "==> applying lazysite-app web template (first-time setup)"
  note_prior_templates
  "$HESTIA/bin/v-change-web-domain-tpl" "$U" "$DOMAIN" lazysite-app yes
  apply_proxy_template
else
  echo "==> existing lazysite install - leaving the Hestia web template unchanged"
  echo "    (set LAZYSITE_APPLY_TEMPLATE=1 to re-apply lazysite-app + rebuild the vhost)"
fi

# A previous install.pl run directly as root can leave the install targets owned by
# root, which the user-run install.pl below then cannot overwrite ("Permission
# denied", failed upgrade). This script runs as root, so make the domain user own
# everything install.pl writes BEFORE running it: the docroot, the cgi-bin, and the
# sibling lib/ extensions/ tools/ trees (DOCROOT/../{lib,extensions,tools}).
echo "==> normalising ownership to $U:www-data (so the user-run install can write)"
# SM1142 (R4): extensions/ is made HERE, before the user-run install, on every
# run - an existing site never has the web template re-applied, and the 0551
# domain root stops the site user creating it, so without this the upgrade that
# moves a site to extensions/ could not.
mkdir -p "$DOM/extensions"
# A moved engine tree is written by install.pl too, so it is on the list.
for tgt in "$DOC" "$LZ" "$CGI" "$DOM/lib" "$DOM/extensions" "$DOM/tools"; do
  [ -e "$tgt" ] && chown -R "$U":www-data "$tgt" 2>/dev/null || true
done
# old-name: begin (SM1142, the deploy names the directory the upgrade empties)
# The old directory, which install.pl's extensions-rename moves the files out of:
# the site user must own it to move them, and cannot remove it from the 0551
# domain root afterwards - that is done below, once the install has run.
OLD_EXT="$DOM/plugins"
[ -d "$OLD_EXT" ] && chown -R "$U":www-data "$OLD_EXT" 2>/dev/null || true
# old-name: end

# SM892: DECLARE WHICH OF THE TWO THIS IS. install.pl no longer infers it, and
# this script already knows the answer - the state file it read above is the
# same fact the installer used to read for itself. So the decision is made once,
# here, by the script that has the context, and passed on.
if [ -f "$STATE_FILE" ]; then
  MODE=upgrade
else
  MODE=provision
fi

echo "==> install.pl --mode $MODE (as $U)"
# SM1220 (#356): install.pl's own health check is left out (--health-check-by-caller). As
# $U it cannot read the web server group's private store, so every deploy carried
# four "could not read ... Permission denied" warnings; the final check below runs
# as root, after the permission pass, and is the deploy's one verdict.
set +e
# SM1285 (ruling 33): a new site gets no starter pages unless LAZYSITE_STARTER=1
# asks; install.pl's default, so this only passes the opt-in on.
STARTER_FLAG=
if [ "$MODE" = provision ] && [ "${LAZYSITE_STARTER:-}" = 1 ]; then
  STARTER_FLAG=--starter
fi
sudo -u "$U" perl "$STAGE/install.pl" --mode "$MODE" --docroot "$DOC" --cgibin "$CGI" --health-check-by-caller "${FORCE_ARGS[@]}" $STARTER_FLAG
IRC=$?
set -e
# Exit 3 = the install was skipped by the site's update-channel policy (this site
# is 'stable' and the build is 'edge'). That is a deliberate no-op, not a failure:
# report it and stop here (no files changed, so the verify below would wrongly
# flag a mismatch against the new manifest).
if [ "$IRC" = 3 ]; then
  echo "==> upgrade SKIPPED: this site is on the 'stable' update channel and this"
  echo "    release is an 'edge' build. Nothing changed (logged in the site audit)."
  exit 4          # distinct code so the batch updater can report skips separately
elif [ "$IRC" = 4 ]; then
  # Q16f: install.pl's 4 is "installed, and the site is NOT serviceable" (SM933)
  # - not this script's 4, which is the channel skip. This passed it straight
  # through (`exit "$IRC"` below), so the batch updater read a site that had
  # upgraded and failed its health check as "skipped (channel)": on the 0.15.4
  # edge rollout, 0 failed, and the watcher printed "deployed" with no findings.
  #
  # The files ARE installed, so the rest of this script still runs: the
  # permission pass and the check's --fix below are what make a Hestia site
  # serviceable, and stopping here left it half-configured. The verdict is the
  # final check's, on the tree as it then is: exit 5 if it still fails.
  INSTALL_UNSERVICEABLE=1
  # SM1205: A PROGRESS LINE, NOT A FINDING. install.pl's check ran BEFORE the
  # permission pass and the repair, so its 4 is not this deploy's verdict; the
  # batch updater's findings report keys on lines that begin WARN, and reported
  # this one (cut to its first line) on every site whose final check then passed.
  # One line, no level marker; the final check below says what became of it.
  echo "==> install.pl's own health check named a failure before the permission pass and the repair (exit 4); the final check below decides"
elif [ "$IRC" != 0 ]; then
  echo "ERROR: install failed (exit $IRC)" >&2
  exit "$IRC"
fi

# SM1142: the old directory, emptied by the install's extensions-rename. Only
# when empty: a file left there is one the step could not move, and the
# install's summary named it.
if [ -d "$OLD_EXT" ]; then
  if rmdir "$OLD_EXT" 2>/dev/null; then
    echo "==> removed the emptied $OLD_EXT (SM1142)"
  else
    echo "==> $OLD_EXT is not empty - left in place; nothing reads it (see the install summary above)"
  fi
fi

# Verify the installed code actually matches the release before trusting the
# stamped version: catches a partial/stale deploy (the "version reports X but the
# running code is Y" gap) instead of letting it pass silently.
echo "==> verifying installed code matches the release manifest"
if ! sudo -u "$U" perl "$STAGE/install.pl" --verify --docroot "$DOC" --cgibin "$CGI"; then
  echo "ERROR: post-deploy verification FAILED - installed code does not match the" >&2
  echo "       release, so the reported version would not reflect the running code." >&2
  echo "       Check permissions / a stale cgi-bin copy, then re-run the deploy." >&2
  exit 1
fi

write_install_origin

# n807: a first-time deploy finishes a working site: its address, its channel, its
# registry entry. Before the permission pass, so the pass covers what they wrote.
if [ "$MODE" = provision ]; then
  set_site_url
  set_site_channel
  write_registry
elif [ "$NOT_ON" = 1 ]; then
  # n975: put back on: the entry only (the site's address and channel are in its own conf).
  ch="$(sed -n 's/^update_channel:[[:space:]]*//p' "$LZ/lazysite.conf" 2>/dev/null | head -1)"
  case "$ch" in edge|beta|stable|certified) ;; *) ch="" ;; esac
  CHANNEL="${CHANNEL:-$ch}"
  write_registry
fi
# n975: the entry is written, so the record of the removal has done its work.
if [ "$NOT_ON" = 1 ] && [ -e "${LAZYSITE_REGISTRY_DIR:-/etc/lazysite/sites.d}/$DOMAIN" ]; then
  rm -f "$REMOVED_RECORD"
fi

echo "==> permissions (CGI runs as www-data)"
# The compiled-template cache (lazysite/cache/tt) is regenerated on demand and
# mirrors absolute paths in deeply-nested directories; on a long-running site it
# is by far the slowest part of the sweep below. Drop it first so the permission
# pass stays fast (the next render rebuilds it with the right ownership).
rm -rf "$LZ/cache/tt" 2>/dev/null || true
# -RP: recurse without following symlinks (the cgi-bin links live outside $DOC,
# but be explicit). Batched -exec (chmod once per many paths, not once per file)
# - a per-file sweep over a large docroot takes many minutes and looks like a hang.
chown -RP "$U":www-data "$DOC"
find "$DOC" -type d -exec chmod 2775 {} +
find "$DOC" -type f -exec chmod 664  {} +
# A moved engine tree is not under $DOC, so it gets the same pass on its own:
# the CGI writes it exactly as it wrote the tree inside the docroot.
if [ "$LZ" = "$DOC-lazysite" ]; then
  chown -RP "$U":www-data "$LZ"
  find "$LZ" -type d -exec chmod 2775 {} +
  find "$LZ" -type f -exec chmod 664  {} +
fi
echo "    permissions set"
[ -d "$LZ/auth" ]  && chmod 2770 "$LZ/auth"
[ -d "$LZ/forms" ] && chmod 2770 "$LZ/forms"
# SM1518: the blanket 2775 above reached every directory below the two stores, the form
# submissions directory among them, which then admitted any local user. Below auth/ and forms/
# a directory is the site's and the pool's, and no one else's.
for sd in "$LZ/auth" "$LZ/forms"; do
  if [ -d "$sd" ]; then find "$sd" -type d -exec chmod 2770 {} +; fi
done
# Secrets must not be world-readable (the blanket 664 above would expose them);
# 660 keeps them readable by the www-data group only.
for sec in auth/.secret forms/.secret manager/.csrf-secret \
           auth/oauth.json auth/user-settings.json; do
  [ -f "$LZ/$sec" ] && chmod 660 "$LZ/$sec"
done

# Optional: reload nginx after an upgrade. nginx serves the static manager assets
# (manager.css, cm/*) directly and, IF open_file_cache is enabled, can briefly
# serve a stale size for a just-rewritten file until the cache entry expires
# (open_file_cache_valid, default 60s). open_file_cache is off by default in
# nginx and self-heals when on, so this is opt-in, not the norm - the ?v=<version>
# cache-buster on the asset URLs already handles the browser side. Enable with
# LAZYSITE_RELOAD_NGINX=1 only if your nginx has open_file_cache on and you don't
# want to wait out its validity window.
if [ -n "${LAZYSITE_RELOAD_NGINX:-}" ] && command -v systemctl >/dev/null 2>&1; then
  echo "==> reloading nginx (LAZYSITE_RELOAD_NGINX set)"
  systemctl reload nginx 2>/dev/null \
    || systemctl reload-or-restart nginx 2>/dev/null \
    || echo "  (could not reload nginx automatically - run: systemctl reload nginx)"
fi

# index.html is handled by the template hook (install-hestia.sh): it clears only
# an index.html that was rendered from a PRE-EXISTING index.md - never real
# content - so lazysite can overlay an existing static site safely. We do NOT
# delete index.html here.
echo
echo "Deployed lazysite to $DOMAIN."
if [ -f "$DOC/index.html" ] && [ -f "$DOC/index.md" ]; then
  echo "Note: the homepage ('/') must route through the processor so the manager"
  echo "bar shows on it. The current lazysite web template does this (index.html"
  echo "is no longer a DirectoryIndex). If '/' shows no manager bar while other"
  echo "pages do, this vhost is on an OLDER template - re-apply it:"
  echo "    v-rebuild-web-domain $U $DOMAIN"
  # SM1236: a rebuild resets the docroot permissions (SM270); the repair puts them back.
  echo "    $LZS_CLI repair --domain $DOMAIN"
fi
# First-run sentinel: the group-settings store exists once setup-manager has
# run. (The old sentinel grepped the conf for manager_groups:, which SM138
# retired in 0.6.5 - it never matched again, so setup-manager re-ran on every
# deploy; harmless because it self-heals, but wrong.)
if [ ! -f "$LZ/auth/groups-settings.json" ] && [ -z "$SYSOP" ]; then
  # SM864: THIS USED TO RUN `setup-manager`, WHICH SM659 DELETED WITH NO ALIAS.
  #
  # The tool answered "unknown command" and exited 2, correctly - and this script
  # sets no -e and never looked at the status, so a fresh install announced
  # "first-run manager setup", created nothing, and carried on. The sentinel
  # below was never written either, so every later deploy repeated it. SM659
  # updated INSTALL-RUNBOOK.md and missed this file; the runbook being right is
  # what hid it.
  #
  # IT DOES NOT RUN A BOOTSTRAP AT ALL NOW, deliberately. setup-sysop REQUIRES a
  # username, because SM659 established that a default account called `manager`
  # is a shared role login and the audit trail then says `manager` did
  # everything. A deploy cannot know who the first person is, and inventing a
  # name is the thing that was removed. Deployment and first user are separate
  # steps: a site with no accounts is a coherent state, not a half-built one.
  #
  # So this SAYS SO, and prints the command. Naming it here is the whole fix: the
  # previous version's fault was not that it failed, but that it claimed to have
  # done something.
  echo "==> no accounts on this site yet - that is expected on a first deploy"
  echo "    Create the first sysop when the person is ready to collect their link:"
  echo "      sudo -u $U perl $DOM/tools/lazysite-users.pl \\"
  echo "           --docroot $DOC setup-sysop --user <name>"
  echo "    It issues a single-use link for them to set their own password, so no"
  echo "    password is chosen for them or sent to them. There is no default login."
  echo "    Or rerun this deploy with --sysop NAME, which does the same and prints the link:"
  echo "      $0 $U $DOMAIN${STAGE_ARG:+ $STAGE_ARG} --sysop <name>"
fi

# SM757: THE PERSISTENT RUNTIME, PROVISIONED HERE, EVERY TIME. This script is the
# tarball flow's root context - the deb flow has lazysite-hestia-domain --daemon
# for the same job - so the host half of the daemon's two switches is done on
# every deploy and upgrade, automatically, and never by hand:
#   - /etc/lazysite/daemon/<domain>.conf names the docroot, the Hestia user and
#     ENGINE=<domain root>, so the runtime runs the SITE's own tools/ and lib/
#     (a tarball host has no /usr/share/lazysite);
#   - the templated unit and its timer are installed from STAGE into
#     /etc/systemd/system (refreshed when the release changed them);
#   - the TIMER is enabled: it starts the service every five minutes while the
#     service is not running, so a sysop enabling the extension in the manager -
#     which has no root - is picked up within five minutes;
#   - a runtime that is RUNNING is restarted, so an upgrade takes effect the way
#     a pool restart does, without anybody remembering to.
# The extension stays the site's switch: with it disabled the service exits 0 in
# well under a second and the timer tries again in five minutes. Nothing here
# writes into the site tree.
if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
  # n881: THE POOL FIRST, so the runtime conf below reads the pool conf's USER= as it
  # now stands. A pool that cannot serve is a FAIL line and the site stays on
  # lazysite-app, serving; the deploy then ends with exit 6 (SM1540, ruling 356).
  pool_sync || true
  echo "==> persistent runtime (SM757): conf, unit, timer"
  DAEMON_ETC=/etc/lazysite/daemon
  mkdir -p "$DAEMON_ETC"
  DCONF="$DAEMON_ETC/$DOMAIN.conf"
  DTMP="$DCONF.tmp.$$"
  # SM760: THE RUNTIME RUNS AS THE UNIX USER THE REQUEST PATH WRITES AS - the
  # two share one write plane (the CGI writes the auth stores the runtime
  # reads; the runtime writes the pid, state and run records Status reads),
  # and a 0660 file owned by one is closed to the other. On this flow the CGI
  # runs as www-data (see the permissions pass above); a site served by the
  # FastCGI pool runs as the pool's USER= instead. The first version wrote the
  # panel user here, and the runtime's first real run refused every job for a
  # capability its account held: www-data had rewritten groups-settings.json
  # and the panel user could not open it.
  RUNTIME_USER="${LAZYSITE_CGI_USER:-www-data}"
  POOL_CONF="/etc/lazysite/pools/$DOMAIN.conf"
  if [ -f "$POOL_CONF" ]; then
    POOL_USER=$(sed -n 's/^USER=//p' "$POOL_CONF" | head -1)
    [ -n "$POOL_USER" ] && RUNTIME_USER="$POOL_USER"
  fi
  {
    echo "# lazysite persistent runtime for $DOMAIN - written by lazysite-hestia-deploy.sh"
    echo "# (tarball flow) on every deploy; consumed by lazysited@.service."
    echo "DOCROOT=$DOC"
    echo "USER=$RUNTIME_USER"
    echo "ENGINE=$DOM"
  } > "$DTMP"
  mv -f "$DTMP" "$DCONF"
  UNITS_CHANGED=0
  for unit in lazysited@.service lazysited@.timer; do
    src="$STAGE/installers/systemd/$unit"
    dst=/etc/systemd/system/$unit
    if [ -f "$src" ] && ! cmp -s "$src" "$dst"; then
      install -m 0644 "$src" "$dst"
      UNITS_CHANGED=1
    fi
  done
  if [ "$UNITS_CHANGED" = 1 ]; then systemctl daemon-reload; fi
  systemctl enable --now "lazysited@$DOMAIN.timer" >/dev/null 2>&1 \
    || echo "  (could not enable lazysited@$DOMAIN.timer - run: systemctl enable --now lazysited@$DOMAIN.timer)"
  if systemctl is-active --quiet "lazysited@$DOMAIN.service"; then
    systemctl restart "lazysited@$DOMAIN.service" \
      && echo "    runtime restarted on the new release" \
      || echo "  (could not restart lazysited@$DOMAIN - run: systemctl restart lazysited@$DOMAIN)"
  else
    echo "    runtime provisioned; it starts within five minutes of the daemon extension being enabled"
  fi

  # N141-05: AND THE FastCGI POOL, WHICH NOTHING RESTARTED.
  #
  # A pooled worker is a long-lived process holding the engine it loaded at
  # start. An upgrade replaces the files on disk and the worker goes on serving
  # the OLD CODE until somebody restarts it - and until today the only place
  # that restart appeared was INSTALL-RUNBOOK.md:177, as a sentence telling a
  # human to remember. The comment above this block says the runtime is
  # restarted "the way a pool restart does, without anybody remembering to",
  # which reads as an assumption that the pool was already handled. It was not.
  #
  # Found from the outside: xisl.com and dhcf.eu reported `generator lazysite
  # 0.13.13` on a 0.14.0 engine, including on a freshly rendered 404 for a path
  # that had never been requested - which rules out the page cache. The version
  # was not being misreported; it was HONEST. Those pages really were rendered
  # by 0.13.13, because that is the code the worker was still running.
  #
  # Two consequences, and the second is the one that bites later: the site is
  # not running the release the operator was told it is running, and
  # `?v=` on the injected assets is pinned to the old number, so the cache-buster
  # that exists to force a refetch stops moving at exactly the upgrade it is for.
  #
  # Guarded the same way as the runtime above - restarted only if it is actually
  # running, so a site that does not use the pool is untouched and silent.
  # n881: a pool this deploy manages (pool_sync above) was restarted there.
  if [ "$POOL_HANDLED" != 1 ] \
     && systemctl list-unit-files "lazysite@*.service" >/dev/null 2>&1 \
     && systemctl is-active --quiet "lazysite@$DOMAIN.service"; then
    systemctl restart "lazysite@$DOMAIN.service" \
      && echo "    FastCGI pool restarted on the new release" \
      || echo "  (could not restart lazysite@$DOMAIN - run: systemctl restart lazysite@$DOMAIN)"
  fi
else
  echo "==> persistent runtime: no systemd on this host - not provisioned (the daemon extension will report it)"
fi

echo "==> verifying install (permissions + health, auto-repair)"
# Run as root with --fix so it can repair both modes and ownership if anything is
# still off (the user asked: when run as root, the deploy should work the ownership
# out itself).
#
# Q16f: ITS VERDICT IS THIS SCRIPT'S. A failure left after the repair was an
# echo and exit 0, so the batch updater counted the site "updated". The check
# exits non-zero only on a FAIL left in the post-fix tree - SM933's "not
# serviceable" - and that is exit 5 here, distinct from the channel skip (4) and
# a failed install (anything else), so the updater reports it as a site that
# needs a human.
set +e
perl "$DOM/tools/lazysite-check.pl" --docroot "$DOC" --cgibin "$CGI" --fix
CHK=$?
set -e
if [ "$CHK" != 0 ]; then
  echo "NOT SERVICEABLE: $DOMAIN installed, and its health check still names a failure" >&2
  echo "  after the repair (see above). Run: ${LZS_CLI:-lazysite} check --domain $DOMAIN" >&2
  exit 5
fi
if [ "${INSTALL_UNSERVICEABLE:-0}" = 1 ]; then
  echo "==> the install-time health check failure was cleared by the permission pass and the repair; the final check passes"
fi

# n807: the first operator, once the site is known to be serviceable.
SYSOP_RC=0
if [ -n "$SYSOP" ]; then
  run_setup_sysop || SYSOP_RC=1
fi
print_summary
# SM1540 (ruling 356): the site is serviceable, on lazysite-app, but the pool it was meant to be
# on did not start: that is a failed deploy, and says so by its status (the summary says why).
[ "$POOL_FAILED" != 1 ] || exit 6
exit "$SYSOP_RC"
