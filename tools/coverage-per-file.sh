#!/bin/bash
# tools/coverage-per-file.sh - what each test file covers ALONE (SM1549). For the build machine only.
#
#   bash tools/coverage-per-file.sh [--jobs N] [--out DIR] [FILE...]
#
# Runs each test file (default: every t/**/*.t the suite runs: not t/run-all.t, not the files of
# t/tiers/monthly.list) by itself under Devel::Cover, with the CGI children instrumented the way
# tools/coverage.sh does it (PERL5OPT, so every perl process of the file writes the file's own cover
# DB), N files at a time (default 2). After each file tools/coverage-extract.pl reads that DB and writes
#
#   DIR/sets/<test file, / as __>.tsv       one row per covered item: `kind source item`
#                                           (kind line or branch; source a repository file, not t/;
#                                           item a line number, or `line:direction`)
#
# and the DB is deleted, so the disk stays small. A file that fails or times out still gets its set, and a
# line in DIR/status.tsv: `file result secs` (result pass, fail, timeout or extract-failed). The failing
# files' output is kept in DIR/logs/. Default DIR is tmp/coverage-per-file. tools/coverage-unique.pl DIR
# turns the sets into the ranking.
#
# THIS RUN IS FOR THE BUILD MACHINE. It refuses (exit 2) on a host whose name is in LAZYSITE_SHARED_HOSTS
# (tools/heavy-lock.sh's heavy_shared; ai-dev). tools/coverage-remote.sh sends it there. The only way to
# run it on a shared host is a deliberate LAZYSITE_HOST_SHARED=0, for a one-file proof under the heavy-run
# limits (nice 19, the pin in LAZYSITE_SUITE_CPUS, the caller's lock).
# LAZYSITE_TEST_FILE_LIMIT is the seconds one file may run (default 3600 under Devel::Cover).
# Exit: 0 the run finished (read status.tsv for the files that failed), 2 a refusal or a bad argument.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tools/heavy-lock.sh
. "$ROOT/tools/heavy-lock.sh"

refuse() {
  echo "coverage-per-file: $1" >&2
  exit 2
}

# --- one file (the worker; xargs starts it, N at a time) -------------------------------------------
if [ "${1:-}" = --one ]; then
  file=$2
  id=${file//\//__}
  db="$COVER_OUT/db/$id"
  rm -rf "$db"
  mkdir -p "$COVER_OUT/sets" "$COVER_OUT/logs"
  log="$COVER_OUT/logs/$id.log"
  start=$(date +%s)
  heavy_limits "$((${LAZYSITE_TEST_FILE_LIMIT:-3600} + 300))"
  # shellcheck disable=SC2086  # HEAVY_RUN is a list of words (tools/heavy-lock.sh)
  PERL5OPT="-MDevel::Cover=-db,$db,-silent,1,+ignore,^/usr/,+ignore,^/tmp/,+ignore,/t/,+ignore,Devel" \
    LAZYSITE_TIER=all $HEAVY_RUN prove $HEAVY_PROVE_EXEC -l "$file" >"$log" 2>&1 </dev/null
  rc=$?
  secs=$(($(date +%s) - start))
  result=pass
  if [ "$rc" != 0 ]; then
    result=fail
    if [ "$rc" = 124 ] || [ "$rc" = 137 ] || grep -q 'ran past its' "$log"; then result=timeout; fi
  fi
  find "$db" -name '*.lock' -type f -delete 2>/dev/null
  if ! perl "$ROOT/tools/coverage-extract.pl" "$db" "$COVER_OUT/sets/$id.tsv" "$ROOT" >>"$log" 2>&1; then
    : >"$COVER_OUT/sets/$id.tsv"
    result=extract-failed
  fi
  rm -rf "$db"
  [ "$result" = pass ] && rm -f "$log"
  printf '%s\t%s\t%s\n' "$file" "$result" "$secs" >>"$COVER_OUT/status.tsv"
  exit 0
fi

JOBS=2
OUT=$ROOT/tmp/coverage-per-file
FILES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --jobs | --out)
      [ $# -ge 2 ] || refuse "$1 needs a value"
      if [ "$1" = --jobs ]; then JOBS=$2; else OUT=$2; fi
      shift 2
      ;;
    -h | --help)
      sed -n '2,/^set -uo/{/^set -uo/!p;}' "$0" | sed 's/^# \?//'
      exit 0
      ;;
    -*) refuse "unknown argument '$1' (see --help)" ;;
    *)
      FILES+=("$1")
      shift
      ;;
  esac
done
case "$JOBS" in '' | *[!0-9]* | 0) refuse "--jobs wants a positive whole number, not '$JOBS'" ;; esac

if heavy_shared; then
  refuse "this host ($(hostname -s 2>/dev/null || hostname)) is shared: a per-file coverage run is for the build machine only (tools/coverage-remote.sh sends it there)"
fi
command -v xargs >/dev/null 2>&1 || refuse "xargs is needed"
perl -MDevel::Cover::DB -e 1 2>/dev/null || refuse "Devel::Cover is not installed here"

cd "$ROOT" || exit 2
mkdir -p "$OUT/sets" "$OUT/db" "$OUT/logs" || refuse "cannot make $OUT"
OUT=$(cd "$OUT" && pwd)
: >"$OUT/status.tsv"

if [ ${#FILES[@]} -eq 0 ]; then
  MONTHLY="$ROOT/t/tiers/monthly.list"
  while IFS= read -r f; do
    [ "$f" = t/run-all.t ] && continue
    if [ -f "$MONTHLY" ] && grep -qxF "$f" <(sed -e 's/[[:space:]]*#.*//' -e 's/[[:space:]]*$//' "$MONTHLY"); then continue; fi
    FILES+=("$f")
  done < <(find t -name '*.t' | LC_ALL=C sort)
fi
[ ${#FILES[@]} -gt 0 ] || refuse "no test files"

echo "coverage-per-file: ${#FILES[@]} file(s), $JOBS at a time, into $OUT"
export COVER_OUT=$OUT
printf '%s\n' "${FILES[@]}" | xargs -d '\n' -n 1 -P "$JOBS" bash "$0" --one
rmdir "$OUT/db" 2>/dev/null
echo "coverage-per-file: done; $(wc -l <"$OUT/status.tsv") file(s) in $OUT/status.tsv, $(grep -vc "$(printf '\tpass\t')" "$OUT/status.tsv") not passing"
exit 0
