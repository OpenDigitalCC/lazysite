#!/bin/bash
# SM1510: THE ONE DEFINITION OF A STALE HESTIA VHOST.
#
# Sourced by lazysite-hestia-deploy.sh (its stale check before a rebuild) and by
# lazysite-hestia-update-all.sh (the VHOST column and the summary line), so the two
# cannot disagree about which files count or which revision each is read against.
# Not run on its own.
#
# Hestia renders a domain's vhost into /home/USER/conf/web/DOMAIN/ and keeps what
# it rendered until a rebuild. Each file carries the revision of the template it was
# rendered from (`# lazysite-template-rev: X`, see t/lint/135):
#
#   apache2.ssl.conf, apache2.conf   the site's web template (lazysite-app, or
#                                    lazysite-fcgi for a pooled site) - always count
#   nginx.ssl.conf, nginx.conf       the lazysite-proxy template - count only when the
#                                    file carries the marker (a stock proxy template
#                                    does not, and the SM283 flag reports that)
#
# A file is stale when its revision is not the one of the template that renders it:
# the web revision for the Apache files, the proxy revision for the nginx files. A
# release that changes one template therefore asks for a rebuild only of what that
# template renders.

# The template revision a file carries, or empty.
lzs_vhost_rev() {
  [ -f "$1" ] || return 0
  sed -n 's/^[[:space:]]*#[[:space:]]*lazysite-template-rev:[[:space:]]*\([^[:space:]]*\).*/\1/p' "$1" | head -1
}

# lzs_vhost_verdict VHOSTDIR WEBREV PROXYREV
#   current  every lazysite-rendered file carries the revision of its template
#   rebuild  one carries another revision, or none (rendered before the marker)
#   -        no rendered vhost found in VHOSTDIR
lzs_vhost_verdict() {
  local dir="$1" web="$2" proxy="$3" f rev want seen=0 stale=0
  for f in "$dir/apache2.ssl.conf" "$dir/apache2.conf" "$dir/nginx.ssl.conf" "$dir/nginx.conf"; do
    [ -f "$f" ] || continue
    rev="$(lzs_vhost_rev "$f")"
    case "$f" in
      */nginx*) [ -n "$rev" ] || continue; want="$proxy" ;;
      *)        want="$web" ;;
    esac
    seen=1
    [ -n "$want" ] && [ "$rev" = "$want" ] || stale=1
  done
  if [ "$seen" = 0 ]; then echo '-'
  elif [ "$stale" = 1 ]; then echo rebuild
  else echo current
  fi
}
