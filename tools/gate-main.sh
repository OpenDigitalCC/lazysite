#!/bin/bash
# tools/gate-main.sh - gate main's tip after a landing, so a receipt is
# usually ready when a cut is called (SM950 (2)).
#
#   tools/gate-main.sh [--version X.Y.Z] [--beta|--final|--certified] [--patch]
#                      [--stage-dir DIR] [--ref REF]
#
# The developer agent runs this, in the background, after the release manager
# lands a branch. It resolves REF (default main) to a SHA, decides the version,
# and then:
#
#   - a receipt for that SHA, version and channel already passed: prints it and
#     exits 0 without running anything - the gate is a fact about a commit, and
#     that commit has not changed;
#   - otherwise: `tools/release.sh gate VERSION --commit SHA`, which writes the
#     release material into its stage (tools/release-material.pl) and gates
#     that tree - the receipt `build` needs when the cut is called. Any commit
#     on main can pass; there is no pre-cut pass to wait for (SM971).
#
# THE VERSION is the newest local v*.*.* tag with its patch bumped (SM064),
# which is also what NEXT_VERSION at the gated
# commit says: the release commit rolled the pair when it was tagged. If the two
# disagree - a new minor line, say - nothing is guessed: pass --version, after
# the release manager has said which. A version already tagged is refused.
#
# DETACHED, as release.sh's own steps are: `setsid -w ... </dev/null`, so
# nothing in the gate can reach a terminal or prompt for a password, and this
# script calls no sudo, systemctl or pkexec (t/lint/208). One run at a time: a
# second is refused while the first holds tmp/release-gate/.gate-main.lock. LAZYSITE_GATE_STATE_ROOT=DIR
# (SM1595, tests only: with LAZYSITE_GATE_TEST=1 and DIR under the temp dir, else refused) puts
# tmp/release-gate under DIR in place of the main checkout. LAZYSITE_HEAVY_LOCK is bound the same way.
# The whole gate's output is in tmp/release-gate/VERSION/gate-main.log.
#
# SM1454 (a small patch is cheap to release):
#
#   --patch (stable, --final, or edge - ruling 297) gates a patch on its diff from the line's last
#   release - every lint, bench --check and the tests the precheck selects for the
#   diff - instead of the whole suite, when that release's gate receipt passed and
#   nothing in the diff judges the others (tools/release.sh, --patch). The receipt
#   says `suite=patch (base vX.Y.Z, N files)`, or why the suite ran in full. A
#   patch receipt does not satisfy a gate asked for without --patch: that one runs.
#
#   A tree is never run twice: the suite's pass is kept by the tree id and options
#   (tmp/release-gate/suite-passes/), and a gate of a tree with a record skips the
#   suite and names the record. LAZYSITE_SUITE_FRESH=1 ignores the records.
#
#   LAZYSITE_SUITE_RUNNER=CMD runs the full suite as `CMD STAGE_DIR JOBS OUTFILE`
#   in place of the local prove: STAGE_DIR the staged tree, JOBS the parallelism,
#   OUTFILE where it writes prove's output, ending in the "Files=N, Tests=M" line.
#   Its exit status is the verdict (0 passed). Both are read as the local run's.
#
# Exit: 0 gated (or already gated), 1 the gate failed, 2 refused before
# starting (bad arguments, version undecidable or burned, a run in progress).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
export GIT_TERMINAL_PROMPT=0

REF=main
VERSION=""
CHANNEL=edge
CHANNEL_FLAG=()
STAGE_FLAG=()
PATCH=0
PATCH_FLAG=()

refuse() {
    local line
    for line in "$@"; do echo "gate-main: $line" >&2; done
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

need_value() { [ $# -ge 2 ] || refuse "$1 needs a value"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --version)
            need_value "$@"
            VERSION=$2
            shift 2
            ;;
        --ref)
            need_value "$@"
            REF=$2
            shift 2
            ;;
        --beta)
            CHANNEL=beta
            CHANNEL_FLAG=(--beta)
            shift
            ;;
        --final | --stable)
            CHANNEL=stable
            CHANNEL_FLAG=(--final)
            shift
            ;;
        --certified)
            CHANNEL=certified
            CHANNEL_FLAG=(--certified)
            shift
            ;;
        --stage-dir)
            need_value "$@"
            STAGE_FLAG=(--stage-dir "$2")
            shift 2
            ;;
        --patch)
            PATCH=1
            PATCH_FLAG=(--patch)
            shift
            ;;
        -h | --help)
            sed -n '2,/^set -euo/{/^set -euo/!p;}' "$0" | sed 's/^# \?//'
            exit 0
            ;;
        *) refuse "unknown argument '$1' (see --help)" ;;
    esac
done

[ "$PATCH" = 0 ] || [ "$CHANNEL" = stable ] || [ "$CHANNEL" = edge ] \
    || refuse "--patch is for a stable (--final) or an edge gate; the $CHANNEL channel runs the whole suite."

SHA=$(git -C "$ROOT" rev-parse --verify --quiet "$REF^{commit}") \
    || refuse "'$REF' does not name a commit in $ROOT"

# --- the version -------------------------------------------------------------
LAST_TAG=$(git -C "$ROOT" tag -l 'v*.*.*' | sort -V | tail -1)
PROPOSED=""
if [ -n "$LAST_TAG" ]; then
    PROPOSED=$(printf '%s\n' "${LAST_TAG#v}" | awk -F. '{ printf "%d.%d.%d", $1, $2, $3 + 1 }')
fi
NEXT=$(git -C "$ROOT" show "$SHA:NEXT_VERSION" 2>/dev/null | tr -d '[:space:]' || true)
burned() {
    if git -C "$ROOT" rev-parse --verify --quiet "refs/tags/v$1" >/dev/null; then
        refuse "v$1 is already tagged - a burned version is never gated again (SM064)." \
            "The release commit rolls NEXT_VERSION; pass --version if this one is meant."
    fi
}
if [ -z "$VERSION" ]; then
    # Burned first: a NEXT_VERSION already tagged is what to say, before any
    # disagreement with the tag-derived proposal.
    [ -z "$NEXT" ] || burned "$NEXT"
    if [ -n "$PROPOSED" ] && [ -n "$NEXT" ] && [ "$PROPOSED" != "$NEXT" ]; then
        refuse "NEXT_VERSION at ${SHA:0:12} says $NEXT; the patch after $LAST_TAG is $PROPOSED." \
            "Not guessing which is meant: pass --version once the release manager has said."
    fi
    VERSION=${NEXT:-$PROPOSED}
fi
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse "no usable version ('$VERSION'); pass --version X.Y.Z"
burned "$VERSION"

# --- already gated? ----------------------------------------------------------
# Q14b: THE STATE LIVES IN THE MAIN CHECKOUT, wherever the code runs from.
# Receipts, the coverage store and the lock go under the repository's main
# working tree (the parent of git's common dir), so a gate run from a
# `git worktree` - which keeps the tree it reads stable while development
# switches branches in the main checkout - leaves its receipt where build looks.
STATE_ROOT=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || STATE_ROOT="$ROOT/.git"
STATE_ROOT=$(dirname "$STATE_ROOT")
# SM1595: a TEST may point the gate at a state root of its own (see the top of this file). A real gate
# never honours it: both variables need LAZYSITE_GATE_TEST=1 and a path under the system temp dir.
gate_test_path LAZYSITE_GATE_STATE_ROOT
gate_test_path LAZYSITE_HEAVY_LOCK
STATE_ROOT=${LAZYSITE_GATE_STATE_ROOT:-$STATE_ROOT}
GATE_DIR="$STATE_ROOT/tmp/release-gate"
RECEIPT_DIR="$GATE_DIR/$VERSION"
RECEIPT="$RECEIPT_DIR/receipt"
field() { sed -n "s/^$1=//p" "$RECEIPT" 2>/dev/null | head -1; }
# A patch receipt is a weaker fact than a full one: it answers a --patch gate, not a full one.
receipt_serves() { [ "$PATCH" = 1 ] || case "$(field suite)" in patch*) return 1 ;; esac; }

# A receipt with no material_tool is from a gate that did not write the release
# material into what it tested (before SM971); build refuses it, so it is not
# "already gated".
if [ -f "$RECEIPT" ] && [ "$(field sha)" = "$SHA" ] && [ "$(field version)" = "$VERSION" ] \
    && [ "$(field channel)" = "$CHANNEL" ] && [ "$(field result)" = pass ] \
    && [ -n "$(field material_tool)" ] && [ -n "$(field tree)" ] && [ -n "$(field host)" ] && receipt_serves; then
    echo "gate-main: ${SHA:0:12} ($VERSION, $CHANNEL) is already gated - not running it again:"
    sed 's/^/    /' "$RECEIPT"
    exit 0
fi

# --- one at a time ------------------------------------------------------------
mkdir -p "$RECEIPT_DIR"
exec 9>"$GATE_DIR/.gate-main.lock"
if ! flock -n 9; then
    refuse "another gate-main run holds $GATE_DIR/.gate-main.lock; wait for it."
fi

# SM1083: ONE heavy lock, a guard before the stage, and a disk stage by default.
. "$ROOT/tools/heavy-lock.sh"
heavy_lock "$ROOT" "release gate" wait || refuse "cannot take the heavy lock."
if [ "${#STAGE_FLAG[@]}" -eq 0 ]; then
    STAGE_DEFAULT=$(bash "$ROOT/tools/stage-default.sh") || refuse "cannot make the default stage dir."
    STAGE_FLAG=(--stage-dir "$STAGE_DEFAULT")
    export LAZYSITE_STAGE_DIR="$STAGE_DEFAULT"
fi
PF_BASE="${STAGE_FLAG[1]}"
PF_RC=0
# SM1088: the swap rule guards the coverage stage, which runs for certified
# (ruling 256) or when LAZYSITE_COVER_FORCE=1 asks (release.sh's own rule).
PF_MODE=SUITE
case "$CHANNEL" in certified) PF_MODE=HEAVY ;; esac
[ "${LAZYSITE_COVER_FORCE:-}" = 1 ] && PF_MODE=HEAVY
PF_MSG=$(bash "$ROOT/tools/preflight.sh" "$PF_MODE" "$PF_BASE") || PF_RC=$?
if [ "$PF_RC" -eq 3 ]; then
    echo "gate-main: SKIPPED - $PF_MSG" >&2
    exit 3
fi

if [ -f "$RECEIPT" ]; then
    echo "gate-main: superseding the receipt for $(field sha) ($(field result), $(field finished))"
fi

LOG="$RECEIPT_DIR/gate-main.log"
echo "gate-main: gating ${SHA:0:12} ($REF) as $VERSION, $CHANNEL; output in $LOG"
START=$(date +%s)
RC=0
# SM1595: a test-state gate never runs release.sh, which would write the real receipts.
[ -z "${LAZYSITE_GATE_STATE_ROOT:-}" ] || refuse "LAZYSITE_GATE_STATE_ROOT is set: a test gate stops before release.sh."
# 9>&- : the lock is this script's, not the gate's - a process the gate leaves
# behind must not hold it for ever.
setsid -w bash "$ROOT/tools/release.sh" gate "$VERSION" --commit "$SHA" \
    "${CHANNEL_FLAG[@]}" "${STAGE_FLAG[@]}" "${PATCH_FLAG[@]}" </dev/null >"$LOG" 2>&1 9>&- 7>&- || RC=$?
SECS=$(($(date +%s) - START))

if [ "$RC" -ne 0 ] || [ "$(field sha)" != "$SHA" ] || [ "$(field result)" != pass ]; then
    echo "gate-main: the gate FAILED for ${SHA:0:12} (exit $RC, ${SECS}s). Digest (class ENV = host, TEST = code) of $LOG:" >&2
    perl "$ROOT/tools/failure-digest.pl" "$LOG" >&2
    exit 1
fi
echo "gate-main: $(field result) for ${SHA:0:12} ($VERSION, $CHANNEL) in ${SECS}s;" \
    "coverage $(field coverage) ($(field coverage_from))"
echo "gate-main: receipt $RECEIPT"
