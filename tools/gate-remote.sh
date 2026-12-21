#!/bin/bash
# tools/gate-remote.sh - the release gate, run on the build machine (SM1545).
#
#   tools/gate-remote.sh VERSION [--commit REF] [--beta|--final|--certified]
#
# The same version, commit and channel arguments `tools/release.sh gate` takes (--commit defaults
# to main). The gate itself - the suite, the bench, and for a certified cut the coverage, with no
# ai-dev limit - runs on aidev-ctr-1; this script, on ai-dev, does only light work:
#
#   1 resolve  the commit, and refuse a version already tagged
#   2 bundle   `git bundle` of the commit's branch, main and the tags, and `tar` (nice 19, CPUs 0,1)
#   3 push     dispatcher-push of the archive to the build machine
#   4 start    `gate-run ARCHIVE SHA VERSION CHANNEL` (the full SHA; CHANNEL edge|beta|stable|certified) with dispatcher-run --async
#   5 wait     dispatcher-wait, in waits of 300 s, 8 hours at most (then the run is stopped)
#   6 result   the answer of gate-run: its exit, the receipt, the suite-pass record, coverage-last.json
#   7 log      the gate's log, read back with build-log
#   8 check    the receipt is for the commit, tree, version and channel asked for, and says pass
#   9 write    the receipt, the suite-pass record and the log go where `release.sh build` reads them:
#              tmp/release-gate/VERSION/ of the main checkout (receipt, coverage-last.json,
#              gate-remote.log, gate-remote-run.log) and tmp/release-gate/suite-passes/
#
# The build checks the receipt again: it does not trust this script. On a failure the last line
# says which step failed. THIS SCRIPT NEVER RUNS tools/gate-main.sh, and gate-main.sh never runs
# this one: when the build machine is down, the release manager chooses gate-main.sh.
# Not offered: --patch (it needs the base release's receipt, which is here: gate-main.sh --patch).
#
# Exit: 0 gated and written, 1 the gate or a step failed, 2 refused before starting.
# Overridable: LAZYSITE_DISPATCHER_DIR, or LAZYSITE_DISPATCHER_PUSH / _RUN / _WAIT (the three
# commands), LAZYSITE_GATE_REMOTE_TENANT, _MACHINE, _WAIT_SECS (default 300), _MAX_WAITS (96),
# _PAUSE (seconds between waits, 5).
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export GIT_TERMINAL_PROMPT=0

refuse() {
  local line
  for line in "$@"; do echo "gate-remote: $line" >&2; done
  exit 2
}

# SM1595: LAZYSITE_GATE_STATE_ROOT and LAZYSITE_HEAVY_LOCK move the gate's lock, receipts and heavy
# lock, so two real gates could lock different files. They are honoured for a TEST only: it says so
# (LAZYSITE_GATE_TEST=1) and the path is under the system temp dir, resolved, with no `..`.
# Anything else is refused, exit 2.
gate_test_path() {
  local name=$1 val=${!1:-} base p
  [ -n "$val" ] || return 0
  case "$val" in *..*) refuse "$name=$val has a '..'; a test's path is plain." ;; esac
  [ "${LAZYSITE_GATE_TEST:-}" = 1 ] || refuse "$name is set and LAZYSITE_GATE_TEST is not 1: only a test may move the gate's lock; unset $name."
  base=$(realpath -m "${TMPDIR:-/tmp}") || refuse "cannot resolve the temp dir."
  p=$(realpath -m "$val") || refuse "cannot resolve $name."
  case "$p" in
    "$base"/*) ;;
    *) refuse "$name=$val is not under $base; a test's lock lives under the temp dir." ;;
  esac
}

VERSION=""
COMMIT_REF=main
CHANNEL=edge
while [ $# -gt 0 ]; do
  case "$1" in
    --commit | --ref)
      [ $# -ge 2 ] || refuse "$1 needs a value"
      COMMIT_REF=$2
      shift 2
      ;;
    --version)
      [ $# -ge 2 ] || refuse "$1 needs a value"
      VERSION=$2
      shift 2
      ;;
    --beta)
      CHANNEL=beta
      shift
      ;;
    --final | --stable)
      CHANNEL=stable
      shift
      ;;
    --certified)
      CHANNEL=certified
      shift
      ;;
    --patch)
      refuse "--patch is not offered here: a patch gate needs the base release's receipt, which is on this host." "Use tools/gate-main.sh --patch, or gate in full: tools/gate-remote.sh VERSION."
      ;;
    -h | --help)
      sed -n '2,/^set -uo/{/^set -uo/!p;}' "$0" | sed 's/^# \?//'
      exit 0
      ;;
    -*) refuse "unknown flag '$1' (see --help)" ;;
    *)
      [ -z "$VERSION" ] || refuse "extra argument '$1'"
      VERSION=$1
      shift
      ;;
  esac
done
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse "'$VERSION' is not a version X.Y.Z; give the version to gate."

# The state is in the main checkout, wherever the code runs from (Q14b), as release.sh has it.
COMMON=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || refuse "$ROOT is not in a git repository"
STATE=$(dirname "$COMMON")
# SM1595: a test may move the gate's state (see gate_test_path); a real gate never honours it.
gate_test_path LAZYSITE_GATE_STATE_ROOT
STATE=${LAZYSITE_GATE_STATE_ROOT:-$STATE}
GATE_DIR="$STATE/tmp/release-gate"
RECEIPT_DIR="$GATE_DIR/$VERSION"
STAGE="$STATE/tmp/gate-remote"
WAIT_SECS=${LAZYSITE_GATE_REMOTE_WAIT_SECS:-300}
MAX_WAITS=${LAZYSITE_GATE_REMOTE_MAX_WAITS:-96}
PAUSE=${LAZYSITE_GATE_REMOTE_PAUSE:-5}

mkdir -p "$RECEIPT_DIR" "$STAGE" || refuse "cannot make $RECEIPT_DIR"
# One gate at a time per checkout, the lock gate-main.sh takes: the two write the same receipt.
exec 9>"$GATE_DIR/.gate-main.lock"
flock -n 9 || refuse "another gate (gate-main.sh or gate-remote.sh) holds $GATE_DIR/.gate-main.lock; wait for it."

LOG="$RECEIPT_DIR/gate-remote.log"
: >"$LOG"
say() { echo "$(date '+%F %T') gate-remote: $*" | tee -a "$LOG"; }
# fail STEP WHY: the step that failed, said plainly, and the exit.
fail() {
  say "FAILED at step $1: $2"
  say "Nothing was written for build to read. tools/gate-main.sh is the local gate; this script does not run it."
  exit 1
}

# shellcheck source=tools/remote-build-lib.sh
. "$ROOT/tools/remote-build-lib.sh"
remote_init "${LAZYSITE_GATE_REMOTE_TENANT:-lazysite}" "${LAZYSITE_GATE_REMOTE_MACHINE:-aidev-ctr-1}"
remote_heavy

# 1. resolve
SHA=$(git -C "$STATE" rev-parse --verify --quiet "$COMMIT_REF^{commit}") || fail "1 resolve" "'$COMMIT_REF' does not name a commit in $STATE"
TREE=$(git -C "$STATE" rev-parse "$SHA^{tree}")
if git -C "$STATE" rev-parse --verify --quiet "refs/tags/v$VERSION" >/dev/null; then
  fail "1 resolve" "v$VERSION is already tagged - a burned version is never gated again (SM064)"
fi
SHA12=${SHA:0:12}
ARCHIVE="gate-$SHA12.tar.gz"
say "gating $SHA12 as $VERSION, $CHANNEL, on $MACHINE (gate-run $ARCHIVE $SHA $VERSION $CHANNEL; wait at most $((WAIT_SECS * MAX_WAITS)) s)"

# 2. bundle and tar: main and the tags, and the commit's own branch when main does not hold it.
REFS=()
if git -C "$STATE" rev-parse --verify --quiet refs/heads/main >/dev/null; then REFS+=(refs/heads/main); fi
if [ "${#REFS[@]}" -eq 0 ] || ! git -C "$STATE" merge-base --is-ancestor "$SHA" refs/heads/main 2>/dev/null; then
  BR=$(git -C "$STATE" for-each-ref --contains "$SHA" --format='%(refname)' refs/heads | head -n 1)
  [ -n "$BR" ] || fail "2 bundle" "$SHA12 is on no branch, so a bundle cannot carry it; put it on a branch first"
  REFS+=("$BR")
fi
rm -rf "$STAGE/bundle"
mkdir -p "$STAGE/bundle"
rm -f "$STAGE"/gate-*.tar.gz
"${HEAVY[@]}" git -C "$STATE" bundle create -q "$STAGE/bundle/gate.bundle" "${REFS[@]}" --tags >>"$LOG" 2>&1 \
  || fail "2 bundle" "git bundle failed (see $LOG)"
"${HEAVY[@]}" tar -C "$STAGE/bundle" -czf "$STAGE/$ARCHIVE" gate.bundle || fail "2 bundle" "tar failed"

# 3. push
remote_push "$STAGE/$ARCHIVE" "$ARCHIVE" || fail "3 push" "dispatcher-push of $ARCHIVE to $MACHINE failed (exit $PRC; see $LOG)"

# 4. start gate-run asynchronously
remote_start gate-run "$ARCHIVE" "$SHA" "$VERSION" "$CHANNEL" || fail "4 start" "gate-run did not name a request id (see $LOG)"
say "gate-run started, request $REQ"

# 5. wait
WRC=0
remote_wait "$REQ" "$WAIT_SECS" "$MAX_WAITS" "$PAUSE" || WRC=$?
[ "$WRC" != 2 ] || fail "5 wait" "$WAIT_FAULT; the state of request $REQ on $MACHINE is not known"
[ "$WRC" = 0 ] || fail "5 wait" "still running after $((WAIT_SECS * MAX_WAITS)) s; asked $MACHINE to stop request $REQ"
printf '%s\n' "$RESULT" >"$STAGE/result.txt"

# section NAME: the lines between `==== NAME ====` and `==== end NAME ====` of the answer.
section() { awk -v s="==== $1 ====" -v e="==== end $1 ====" '$0 == e { on = 0 } on { print } $0 == s { on = 1 }' "$STAGE/result.txt"; }

# 6. the answer
RC=$(sed -n 's/^gate exit \([0-9][0-9]*\).*/\1/p' "$STAGE/result.txt" | head -n 1)
ID=$(sed -n 's/^run: \([0-9]\{8\}T[0-9]\{6\}Z-[0-9a-f]*\).*/\1/p' "$STAGE/result.txt" | head -n 1)
TOTAL=$(sed -n 's/^log: \([0-9][0-9]*\) lines.*/\1/p' "$STAGE/result.txt" | head -n 1)
grep -E '^(run|heavy|gate exit):? ' "$STAGE/result.txt" | sed 's/^/gate-run: /' >>"$LOG"

# 7. the log, of a failed gate too: it is the evidence
LOGFILE="$RECEIPT_DIR/gate-remote-run.log"
remote_fetch_log "$ID" "${TOTAL:-0}" "$LOGFILE"

if [ -z "$RC" ]; then
  fail "6 result" "no 'gate exit' line came back for request $REQ (see $STAGE/result.txt)"
fi
if [ "$RC" != 0 ]; then
  say "the gate FAILED on $MACHINE (exit $RC). Digest (class ENV = host, TEST = code) of $LOGFILE:"
  perl "$ROOT/tools/failure-digest.pl" "$LOGFILE" 2>&1 | tee -a "$LOG"
  fail "6 gate" "the gate ran on $MACHINE and failed (exit $RC); the log is $LOGFILE"
fi
[ -s "$LOGFILE" ] || fail "7 log" "the gate passed but its log did not come back (build-log $ID)"

# 8. the receipt is checked here too, before it is written; build checks it again.
section receipt >"$STAGE/receipt"
[ -s "$STAGE/receipt" ] || fail "6 result" "the gate passed but no receipt came back"
field() { sed -n "s/^$1=//p" "$STAGE/receipt" | head -1; }
check() { [ "$(field "$1")" = "$2" ] || fail "8 check" "the receipt's $1 is '$(field "$1")'; this run asked for '$2'"; }
check sha "$SHA"
check tree "$TREE"
check version "$VERSION"
check channel "$CHANNEL"
check result pass
[ -n "$(field host)" ] || fail "8 check" "the receipt names no host"
[ -n "$(field material_tool)" ] || fail "8 check" "the receipt names no material_tool"

# The suite-pass record, when the answer carries one: a pass of this tree, version and channel.
PASSES=()
while IFS= read -r name; do
  [[ "$name" =~ ^[0-9a-f]{64}\.json$ ]] || fail "8 check" "the suite-pass record is named '$name', not <key>.json"
  section "suite-pass $name" >"$STAGE/$name"
  perl -MJSON::PP -e '
    my ( $f, $tree, $ver, $ch ) = @ARGV;
    local $/; open my $h, "<", $f or die "$f: $!\n";
    my $j = eval { JSON::PP->new->decode(<$h>) };
    die "not a JSON object\n" unless ref $j eq "HASH";
    die "not a pass\n" unless ( $j->{result} // "" ) eq "pass";
    die "not for this tree, version and channel\n"
        unless ( $j->{tree} // "" ) eq $tree && ( $j->{version} // "" ) eq $ver && ( $j->{channel} // "" ) eq $ch;
    for my $k (qw(files tests)) { die "no $k\n" unless defined $j->{$k} && $j->{$k} =~ /^[0-9]+$/ }
  ' "$STAGE/$name" "$TREE" "$VERSION" "$CHANNEL" 2>>"$LOG" || fail "8 check" "the suite-pass record $name is not a pass of this tree (see $LOG)"
  PASSES+=("$name")
done < <(sed -n 's/^==== suite-pass \(.*\) ====$/\1/p' "$STAGE/result.txt")

# 9. write, the receipt last.
for name in "${PASSES[@]}"; do
  mkdir -p "$GATE_DIR/suite-passes"
  cp "$STAGE/$name" "$GATE_DIR/suite-passes/$name.$$" && mv "$GATE_DIR/suite-passes/$name.$$" "$GATE_DIR/suite-passes/$name" \
    || fail "9 write" "cannot write $GATE_DIR/suite-passes/$name"
done
if grep -q '^==== coverage-last ====$' "$STAGE/result.txt"; then
  section coverage-last >"$RECEIPT_DIR/coverage-last.json" || fail "9 write" "cannot write $RECEIPT_DIR/coverage-last.json"
fi
cp "$STAGE/receipt" "$RECEIPT_DIR/receipt.$$" && mv "$RECEIPT_DIR/receipt.$$" "$RECEIPT_DIR/receipt" \
  || fail "9 write" "cannot write $RECEIPT_DIR/receipt"

say "gated: $(field result) for $SHA12 ($VERSION, $CHANNEL) on $(field host); coverage $(field coverage) ($(field coverage_from))"
say "receipt $RECEIPT_DIR/receipt; log $LOGFILE"
exit 0
