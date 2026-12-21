#!/bin/bash
# tools/release.sh - gate, build and publish a lazysite release.
#
#   land -> (auto) gate -> "cut X" -> build -> publish
#
#   The release manager lands branches; tools/gate-main.sh gates main's tip after
#   each landing, unattended. When the release manager says "cut X", Claude runs
#   `build`. The release manager then runs `publish`, which pushes main and the
#   tag together. Nobody waits for a test: the gate has run before the call.
#
# Usage:
#   tools/release.sh gate    VERSION [--commit SHA] [--beta|--final|--certified] [--patch]
#   tools/release.sh build   VERSION --notes FILE   [--beta|--final|--certified]
#                            [--security-critical] [--ref BRANCH]
#   tools/release.sh publish VERSION
#   tools/release.sh confirm-register SMNNNN --ruling N [--date YYYY-MM-DD]
#
#   GATE (Claude, detached, usually via tools/gate-main.sh): clones the commit
#   into a stage, writes the release material into it with
#   tools/release-material.pl - the CHANGELOG section with every PENDING ref
#   stamped, the FEATURES entry, VERSION/NEXT_VERSION, the practice briefing,
#   the doc index, the archive at a new minor - with a placeholder subtitle, and
#   runs the record checks first (the compliance check and the release-material
#   lints, seconds - a fault in a record fails the gate before the suite starts),
#   then the full suite, the bench, coverage, the manifest, SBOM and man-page
#   checks on that tree. A pass writes a receipt for the commit under
#   tmp/release-gate/VERSION/, with every log beside it. So the gate tests what
#   will ship, and main can pass a gate at any moment.
#
#   BUILD (Claude, minutes): needs a passing receipt for main's tip. It writes
#   the release material into a worktree of main with the notes' subtitle and
#   FEATURES text, adds the GATE-LOG row and the gate's coverage record, and
#   makes ONE release commit on top of main. It refuses unless that commit
#   touches only the release-material paths (release-material.pl --paths) and
#   the lints that read them pass on it. It then packages from the commit -
#   tarball, the four .debs, the claude.ai skill - tags it LOCALLY, and moves
#   local main to it. A stable cut adds a second commit replacing download/.
#   Any failure leaves main and the tags exactly as they were.
#
#   BUILD --ref BRANCH (SM1475; a STABLE PATCH only): main carries the next release's
#   unreleased work, so a patch is built on its own branch, the one its gate ran on
#   (tools/gate-main.sh --ref BRANCH --final --patch; --ref is that tool's name for it).
#   Refused off --final, for main, and unless the gate receipt for VERSION is a --patch
#   receipt for BRANCH's current tip, BRANCH descends from the patch base (the newest
#   release of the line below VERSION) and its download/ holds that base's stable set.
#   Everything else is the build above, with BRANCH where it says main: the release
#   material tool and checks are the branch tip's own, the release commit and the
#   download/ commit go on its tip, the tag on the release commit, and the BRANCH ref
#   moves to the download/ commit. LOCAL MAIN IS NOT MOVED: the build ends by printing
#   the merge that brings the release commit to main (a branch from main that merges
#   BRANCH's new tip, landed by fast-forward), with the real branch and SHAs.
#
#   PUBLISH (the release manager - the one step that is theirs, and the only one
#   that touches the network): pushes main and the tag together, atomically.
#   Refused when origin's main is not an ancestor of local main (no force) or
#   the tag is already on origin (a burned version is never reused, SM064), or the
#   tag's commit is not reachable from local main - a patch tag built with --ref is
#   not until its merge has landed, so a stable tag never sits on origin ahead of main.
#   It pushes main and the tag only; the patch branch is not pushed.
#
#   NOTES FILE (build): a header block ended by a blank line, then the tag
#   annotation. Subtitle and Features are required; Assisted-by (required) and
#   Claude-Session become the release commit's trailers:
#
#     Subtitle: an install says whether the site works
#     Features: Provision ends by running the health check (SM933) ...
#       continuation lines indented
#     Assisted-by: Claude:claude-opus-5-5[1m]
#     Claude-Session: https://claude.ai/code/session_...
#
#     lazysite 0.15.3 (edge)
#     ...the annotation...
#
#   NO STEP CAN PROMPT FOR A PASSWORD. Gate and build steps run under
#   `setsid -w` with stdin from /dev/null, so there is no controlling terminal:
#   anything that reaches for sudo or polkit fails, visibly, in the log, instead
#   of stopping the release on a prompt (2026-10-04). This script never calls
#   sudo, systemctl or pkexec - t/lint/208 pins that.
#
#   Channels: edge (default) < --beta < --final (alias --stable) < --certified
#   (ADR 0010: the signed declaration, restore rehearsal and pentest posture
#   block a certified cut). LAZYSITE_SKIP_DEB=1 cuts a tarball-only release and
#   says so. --stage-dir DIR (or LAZYSITE_STAGE_DIR) says where the stage goes;
#   --keep-stage keeps a successful one. A failed stage is always kept, and the
#   next run removes it.
#
#   --security-critical (SM1305) marks the release in its manifest
#   ("security_critical": true, build-manifest.pl --security-critical), which
#   is what lets `lazysite upgrade --all --force-security` push it past every
#   site's channel and policy. A release without it does not carry the key.
#   It needs --final (or --certified): a security release is cut on stable so
#   the standard deploy reaches every site (SM1314, ruling 45).
#
#   A TREE IS NEVER RUN TWICE (SM1454 R2). The gate's suite stage records a pass,
#   keyed by the TREE id of the gated commit (not the commit: the release manager
#   lands by rebase) with the version, channel and suite mode, under
#   tmp/release-gate/suite-passes/ - one JSON file a key, as coverage-passes is. A
#   gate whose key has a record says so in one line, skips the suite and names the
#   record in the receipt (suite_from=). Only a PASS writes one (a temp file, then
#   a rename); a failed, stopped or timed-out suite writes nothing. A record that
#   cannot be read or does not agree with its key refuses the gate, naming the file:
#   it is never taken as a pass (ruling 206). LAZYSITE_SUITE_FRESH=1 ignores the
#   records, runs the suite and replaces the record.
#
#   --patch (SM1454 R1; gate, stable or edge - ruling 297) gates a patch on its diff. It takes the
#   newest release tag of the version's line below VERSION (v0.17.0 for 0.17.1),
#   needs that release's gate receipt to say pass, and runs every lint (t/lint/),
#   bench --check and the precheck's selection of tests for the diff from that tag
#   (tools/patch-plan.pl) - not the whole suite. It runs the whole suite instead, and
#   says why in one line, when the plan says so: a change to the test harness, a
#   lint's library, the release tools, the build's control files, or a file the
#   precheck's area map does not cover. The receipt says `suite=patch (base vX.Y.Z,
#   N files)` or why it is full; build takes a patch receipt only for a stable or
#   edge cut whose base tag, today, is the receipt's.
#
#   THE GATE'S SUITE IS LIMITED (n983, home-tech W-2 to W-5): two jobs (LAZYSITE_SUITE_JOBS raises it),
#   nice 19, taskset -c 0,1 (LAZYSITE_SUITE_CPUS; empty: no pin) and a 6 h timeout (LAZYSITE_GATE_LIMIT),
#   through tools/heavy-lock.sh's heavy_jobs / heavy_limits; on the shared dev VM leave them alone.
#
#   LAZYSITE_SUITE_RUNNER (SM1454, the lab runner): when set, the gate runs the
#   FULL suite by `$LAZYSITE_SUITE_RUNNER STAGE_DIR JOBS OUTFILE` in place of its
#   own prove. STAGE_DIR is the staged tree (release material in it), JOBS the
#   parallelism the local run would use, OUTFILE a path the runner writes prove's
#   output to, ending in prove's "Files=N, Tests=M" summary line. The runner's exit
#   status is the verdict: 0 passed, anything else failed. The gate reads OUTFILE
#   and the status exactly as it reads its own run, and the same record rule
#   applies. A patch gate's small selection always runs locally.
#
#   confirm-register (SM1454 R4, R6 d; the developer agent, on the release manager's
#   ruling): marks a patch's drafted register entry confirmed on a NEW BRANCH of
#   main, claude/confirm-SMNNNN, held for vcs-review - the agent cannot commit on
#   main. It prints the branch to land. See tools/confirm-register.pl.
set -e

# The repository this script belongs to - the one it gates, builds and tags.
ORIGIN=$(cd "$(dirname "$0")/.." && pwd)

# SM1595: receipts are plain text; a state root moved by the environment would let a hand-written
# one through build. release.sh never reads LAZYSITE_GATE_STATE_ROOT: it refuses a run that has it.
if [ -n "${LAZYSITE_GATE_STATE_ROOT:-}" ]; then
    echo "release: LAZYSITE_GATE_STATE_ROOT is set; release.sh reads its state from the repository only. Unset it." >&2
    exit 2
fi

# SM328: where the gate runs, taken from the environment rather than hard-coded.
#
# This was /tmp/lazysite-release-$$. On a host whose /tmp is a tmpfs the gate
# EXHAUSTS ITS INODES - not its bytes. Devel::Cover writes one runs/<id>/
# directory per instrumented PROCESS at ~6 files each, and this suite drives real
# CGI subprocesses rather than mocking them, so a full gate produces hundreds of
# thousands of them. Measured at the failure: 4.8G tmpfs, 139M used (3%), and
# 1048576/1048576 inodes (100%).
#
# Bytes were never the constraint, which is why "14G free on /" was such a
# misleading reading, and why a size-only pre-flight check would have passed
# cheerfully. A larger tmpfs would not have helped either - only more inodes, or
# a filesystem that does not cap them.
#
# tools/lazysite-cli.pl already honours $TMPDIR for its own scratch; this is that
# convention, applied to the tool that needs it most.
STAGE_BASE="${LAZYSITE_STAGE_DIR:-${TMPDIR:-/tmp}}"
KEEP_STAGE=0

# --- arg parse ---

VERSION=""
NOTES_FILE=""
COMMIT_REF=""
CHANNEL="edge"          # ladder: edge (default) < beta < stable < certified
SECURITY_CRITICAL=()    # SM1305: (--security-critical) for build-manifest.pl, or empty
PATCH=0                 # SM1454: --patch, a gate on the diff from the line's last release
REF_BRANCH=""           # SM1475: build --ref BRANCH, a stable patch built on its own branch

# SM303: THREE JOBS THAT SHARE ONLY A VERSION NUMBER.
#
#   gate     the tree, the toolchain, CPU - the hour of tests. No remote.
#   build    the release commit, the packages and the LOCAL tag. No remote.
#   publish  remote credentials, and the judgement that this release should
#            exist upstream. Needs nothing else.
#
# Conflating build and publish cost two flags and two failures pointing
# opposite ways: a fetch under `set -e` aborted a build host that had no
# credentials before a single gate step ran, and the repair then died at the
# LAST step on `git push`, leaving a gated, built and tagged release reporting
# exit 128. Naming the job removes the flag that had to remember which host it
# was on.
MODE=""
case "${1:-}" in
    build|publish|gate|confirm-register) MODE=$1; shift ;;
    -h|--help)     ;;
    *)
        # Not a silent fallback to either. The old form's failure modes are the
        # reason this split exists, so guessing which half was meant would
        # preserve them.
        if [ $# -gt 0 ]; then
            echo "release.sh: say which job. Building needs no remote access;" >&2
            echo "release.sh: publishing needs nothing else." >&2
            echo "release.sh:" >&2
            echo "release.sh:   tools/release.sh build   VERSION --notes FILE" >&2
            echo "release.sh:   tools/release.sh publish VERSION" >&2
            echo "release.sh:" >&2
            echo "release.sh: The single-command form did both and could fail at" >&2
            echo "release.sh: either end for reasons belonging to the other (SM303)." >&2
            exit 2
        fi
        ;;
esac

# SM1454 R4: the register confirmation is one tool's job; its options are its own.
if [ "$MODE" = confirm-register ]; then
    exec perl "$ORIGIN/tools/confirm-register.pl" --repo "$ORIGIN" "$@"
fi

while [ $# -gt 0 ]; do
    case "$1" in
        --notes)
            NOTES_FILE="$2"
            shift 2
            ;;
        --ref)
            REF_BRANCH="$2"
            shift 2
            ;;
        --commit)
            COMMIT_REF="$2"
            shift 2
            ;;
        --final|--stable)
            CHANNEL="stable"
            shift
            ;;
        --beta)
            CHANNEL="beta"
            shift
            ;;
        --certified)
            CHANNEL="certified"
            shift
            ;;
        --stage-dir)
            STAGE_BASE="$2"
            shift 2
            ;;
        --keep-stage)
            KEEP_STAGE=1
            shift
            ;;
        --security-critical)
            SECURITY_CRITICAL=(--security-critical)
            shift
            ;;
        --patch)
            PATCH=1
            shift
            ;;
        -h|--help)
            sed -n '2,/^set -e/{/^set -e/!p;}' "$0" | sed 's/^# \?//'
            exit 0
            ;;
        -*)
            echo "release.sh: unknown flag '$1'" >&2
            echo "release.sh: run with --help for usage." >&2
            exit 2
            ;;
        *)
            if [ -z "$VERSION" ]; then
                VERSION="$1"
            else
                echo "release.sh: extra argument '$1'" >&2
                exit 2
            fi
            shift
            ;;
    esac
done

# --- publish: the push, and the only network this script touches -------------
#
# SM303. Everything below is gate or build and none of it runs here. Publish
# needs the tag to exist locally (so it cannot invent one) and to be on local
# main (build put it there), needs the remote (so it fails honestly on a host
# without credentials rather than half way through), and does nothing else.
#
# MAIN AND THE TAG GO TOGETHER (SM971): the tag names the release commit, which
# is on local main and nowhere else. `--atomic` pushes both or neither, and
# nothing is forced: origin's main must already be an ancestor of local main.
if [ "$MODE" = publish ]; then
    if [ -z "$VERSION" ]; then
        echo "release.sh: publish needs a version, e.g. release.sh publish 0.10.14" >&2
        exit 2
    fi
    TAG="v$VERSION"

    if ! git -C "$ORIGIN" rev-parse --verify --quiet "refs/tags/$TAG" >/dev/null; then
        echo "release.sh: $TAG not found locally. Build it first:" >&2
        echo "release.sh:   tools/release.sh build $VERSION --notes FILE" >&2
        exit 1
    fi
    TAG_SHA=$(git -C "$ORIGIN" rev-parse "$TAG^{commit}")
    LOCAL_MAIN=$(git -C "$ORIGIN" rev-parse --verify --quiet refs/heads/main || true)
    if [ -z "$LOCAL_MAIN" ] || ! git -C "$ORIGIN" merge-base --is-ancestor "$TAG_SHA" "$LOCAL_MAIN"; then
        echo "release.sh: $TAG ($TAG_SHA) is not on local main. build puts the release" >&2
        echo "release.sh: commit on main; a tag anywhere else is a release no branch traces." >&2
        echo "release.sh: A stable patch built with --ref is on its branch until the merge" >&2
        echo "release.sh: build printed has landed on main (SM1475); publish after that." >&2
        exit 1
    fi

    echo "==> Asking origin for main and $TAG"
    if ! REMOTE_REFS=$(git -C "$ORIGIN" ls-remote origin refs/heads/main "refs/tags/$TAG"); then
        echo "release.sh: cannot reach origin. Publishing is the half that" >&2
        echo "release.sh: needs credentials - run it where they are." >&2
        exit 1
    fi
    if printf '%s\n' "$REMOTE_REFS" | grep -q "refs/tags/$TAG\$"; then
        echo "release.sh: $TAG is ALREADY on origin. A burned version is never" >&2
        echo "release.sh: reused (SM064) - cut a new one." >&2
        exit 1
    fi
    REMOTE_MAIN=$(printf '%s\n' "$REMOTE_REFS" | awk '$2 == "refs/heads/main" { print $1 }')
    if [ -n "$REMOTE_MAIN" ]; then
        if ! git -C "$ORIGIN" cat-file -e "$REMOTE_MAIN^{commit}" 2>/dev/null; then
            git -C "$ORIGIN" fetch --quiet origin main || true
        fi
        if ! git -C "$ORIGIN" merge-base --is-ancestor "$REMOTE_MAIN" "$LOCAL_MAIN" 2>/dev/null; then
            echo "release.sh: origin's main ($REMOTE_MAIN) is not an ancestor of local main" >&2
            echo "release.sh: ($LOCAL_MAIN). Pushing would discard commits on origin, and" >&2
            echo "release.sh: publish never forces. Reconcile main first, then publish." >&2
            exit 1
        fi
    fi

    echo "==> Pushing main ($LOCAL_MAIN) and $TAG ($TAG_SHA) together"
    git -C "$ORIGIN" push --atomic origin "$LOCAL_MAIN:refs/heads/main" "refs/tags/$TAG:refs/tags/$TAG"
    echo ""
    echo "==> Published $TAG"
    exit 0
fi

if [ -z "$MODE" ]; then
    sed -n '2,/^set -e/{/^set -e/!p;}' "$0" | sed 's/^# \?//'
    exit 0
fi

# SM1314 (ruling 45): A SECURITY RELEASE IS CUT ON STABLE. 0.16.2 was cut
# security-critical on edge, so the standard deploy reached only the edge sites
# and the rest were pushed by hand with --force-security. A stable build is one
# every site below certified accepts, and the deploy hook adds --force-security
# for the rest (SM1315). Refused before anything is read or staged.
if [ "${#SECURITY_CRITICAL[@]}" -gt 0 ]; then
    case "$CHANNEL" in
        stable | certified) ;;
        *)
            echo "release.sh: --security-critical needs --final: a security release is cut on" >&2
            echo "release.sh: stable, so the standard deploy reaches every site (ruling 45)." >&2
            echo "release.sh: This $CHANNEL cut would reach only the sites that take $CHANNEL builds." >&2
            exit 2
            ;;
    esac
fi

# A version is always given: gate-main.sh decides it for a gate, and the
# release manager's "cut X" names it for a build. Nothing here prompts.
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "release.sh: '$VERSION' is not a valid semver (X.Y.Z); $MODE needs VERSION" >&2
    exit 2
fi

TAG="v$VERSION"

# Q14b: asked of git, not of a `.git` DIRECTORY - in a worktree it is a file.
if ! git -C "$ORIGIN" rev-parse --git-dir >/dev/null 2>&1; then
    echo "release.sh: no git repo at $ORIGIN" >&2
    exit 1
fi
# Q14b: THE STATE LIVES IN THE MAIN CHECKOUT, wherever the code runs from.
# Receipts, the coverage store and the lock go under the repository's main
# working tree (the parent of git's common dir), so a gate run from a
# `git worktree` - which keeps the tree it reads stable while development
# switches branches in the main checkout - leaves its receipt where build looks.
STATE_ROOT=$(git -C "$ORIGIN" rev-parse --path-format=absolute --git-common-dir)
STATE_ROOT=$(dirname "$STATE_ROOT")

# SM303: GATE AND BUILD NEVER TOUCH THE REMOTE. The origin check belongs to
# publish, where the credentials and the judgement are.
echo "==> Working locally; origin is not consulted (publish does that)"

# The LOCAL check - the one this host can answer.
if git -C "$ORIGIN" rev-parse --verify --quiet "refs/tags/$TAG" >/dev/null; then
    echo "release.sh: tag $TAG already exists locally" >&2
    exit 1
fi

RECEIPT_DIR="$STATE_ROOT/tmp/release-gate/$VERSION"
RECEIPT="$RECEIPT_DIR/receipt"
receipt_field() { sed -n "s/^$1=//p" "$RECEIPT" 2>/dev/null | head -1; }

# SM1454: the newest release tag of VERSION's line (X.Y) below VERSION - v0.17.0
# for 0.17.1 - or nothing. The tag a patch is gated against, and the one a build
# of a patch receipt checks is still the newest.
patch_base_tag() {
    { git -C "$ORIGIN" tag -l "v${1%.*}.*"; echo "v$1"; } \
        | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -Vu \
        | awk -v t="v$1" '$0 == t { print prev; exit } { prev = $0 }'
}

# The release date, written into the CHANGELOG heading and the FEATURES entry.
REL_DATE=$(date +%Y-%m-%d)

if [ "$PATCH" = 1 ] && [ "$MODE" != gate ]; then
    echo "release.sh: --patch is a gate option; build reads the receipt it leaves" >&2
    exit 2
fi

if [ -n "$REF_BRANCH" ] && [ "$MODE" != build ]; then
    echo "release.sh: --ref is a build option (the gate takes --commit)" >&2
    exit 2
fi

PATCH_BASE=""
PATCH_BASE_SHA=""
if [ "$MODE" = gate ] && [ "$PATCH" = 1 ]; then
    # SM1454 R1: a patch is gated on its diff from the line's last release - a stable
    # patch, and since ruling 297 an edge one. Beta runs the whole suite, and a
    # certified cut keeps the suite and coverage (SM1454).
    if [ "$CHANNEL" != stable ] && [ "$CHANNEL" != edge ]; then
        echo "release.sh: --patch is for a stable (--final) or an edge gate; the $CHANNEL channel runs the whole suite." >&2
        exit 2
    fi
    PATCH_BASE=$(patch_base_tag "$VERSION")
    if [ -z "$PATCH_BASE" ]; then
        echo "release.sh: --patch needs an earlier release of the ${VERSION%.*} line to gate against; there is none below v$VERSION." >&2
        exit 2
    fi
    BASE_RECEIPT="$STATE_ROOT/tmp/release-gate/${PATCH_BASE#v}/receipt"
    if [ ! -f "$BASE_RECEIPT" ]; then
        echo "release.sh: --patch gates the diff from $PATCH_BASE, whose gate receipt is missing:" >&2
        echo "release.sh:   $BASE_RECEIPT" >&2
        echo "release.sh: without it nothing says the base passed; gate this release in full (no --patch)." >&2
        exit 2
    fi
    BASE_RESULT=$(sed -n 's/^result=//p' "$BASE_RECEIPT" | head -1)
    if [ "$BASE_RESULT" != pass ]; then
        echo "release.sh: --patch gates the diff from $PATCH_BASE, whose gate receipt does not say pass" >&2
        echo "release.sh:   ($BASE_RECEIPT: result=${BASE_RESULT:-none}); gate this release in full (no --patch)." >&2
        exit 2
    fi
    PATCH_BASE_SHA=$(git -C "$ORIGIN" rev-parse --verify --quiet "$PATCH_BASE^{commit}") || {
        echo "release.sh: $PATCH_BASE does not name a commit in $ORIGIN" >&2
        exit 2
    }
fi

if [ "$MODE" = gate ]; then
    # The gate has no notes - its subtitle and FEATURES prose are placeholders -
    # and it gates one commit, main's tip unless told otherwise. The ref is
    # resolved HERE, in the repository, not inside the stage clone: a clone
    # carries only the launching worktree's branch, and `--commit main` from a
    # worktree on a feature branch was once "unknown revision" (0.14.3).
    if [ -n "$NOTES_FILE" ]; then
        echo "release.sh: the gate takes no notes - build writes them into the release commit" >&2
        exit 2
    fi
    TARGET_SHA=$(git -C "$ORIGIN" rev-parse --verify --quiet "${COMMIT_REF:-main}^{commit}") || {
        echo "release.sh: '${COMMIT_REF:-main}' does not name a commit in $ORIGIN" >&2
        exit 1
    }
fi

if [ "$MODE" = build ]; then
    # BUILD BUILDS MAIN'S TIP. The commit it makes goes on main, so there is no
    # other commit it could sensibly build from.
    if [ -n "$COMMIT_REF" ]; then
        echo "release.sh: build takes no --commit - it builds main's tip, whose gate receipt it needs" >&2
        exit 2
    fi
    if [ -z "$NOTES_FILE" ] || [ ! -f "$NOTES_FILE" ]; then
        echo "release.sh: build needs --notes FILE (the subtitle, the FEATURES text, the" >&2
        echo "release.sh: trailers and the tag annotation; see --help). Got: '${NOTES_FILE:-none}'" >&2
        exit 2
    fi
    NOTES_FILE=$(cd "$(dirname "$NOTES_FILE")" && pwd)/$(basename "$NOTES_FILE")

    # SM1475: A STABLE PATCH IS BUILT FROM ITS BRANCH. With --ref the release goes on
    # the branch's tip - the commit its gate receipt names - and the tool, the checks,
    # the stage and the landing below are that branch's, as they are main's otherwise.
    # Local main is not moved: the release commit reaches it by the merge the end of
    # the build prints.
    BASE_NAME=main
    if [ -n "$REF_BRANCH" ]; then
        BASE_NAME=${REF_BRANCH#refs/heads/}
        if [ "$CHANNEL" != stable ]; then
            echo "release.sh: --ref is for a stable patch (--final); the $CHANNEL channel is built from main's tip." >&2
            exit 2
        fi
        if [ "$BASE_NAME" = main ]; then
            echo "release.sh: --ref names the patch branch; main is built without --ref." >&2
            exit 2
        fi
    fi
    BASE_SHA=$(git -C "$ORIGIN" rev-parse --verify --quiet "refs/heads/$BASE_NAME") || {
        echo "release.sh: no local $BASE_NAME in $ORIGIN" >&2
        exit 1
    }
    if ! git -C "$ORIGIN" cat-file -e "$BASE_SHA:tools/release-material.pl" 2>/dev/null; then
        echo "release.sh: $BASE_NAME ($BASE_SHA) has no tools/release-material.pl to build with" >&2
        exit 1
    fi
    material_at_base() { git -C "$ORIGIN" show "$BASE_SHA:tools/release-material.pl" | perl - "$@"; }

    # The notes are read before anything else, so a missing header is a
    # second's refusal rather than a stage's.
    if ! TRAILERS=$(material_at_base --notes "$NOTES_FILE" --print trailers) \
        || ! SUBTITLE=$(material_at_base --notes "$NOTES_FILE" --print subtitle); then
        echo "release.sh: the notes file is not usable (above)" >&2
        exit 2
    fi
    if ! printf '%s\n' "$TRAILERS" | grep -q '^Assisted-by: '; then
        echo "release.sh: the notes file has no 'Assisted-by:' header - the release commit" >&2
        echo "release.sh: carries the same trailers as every other commit Claude makes." >&2
        exit 2
    fi
    if ! material_at_base --notes "$NOTES_FILE" --print annotation | grep -q '[^[:space:]]'; then
        echo "release.sh: the notes file has nothing after its header - that is the tag annotation" >&2
        exit 2
    fi

    # A RECEIPT COUNTS ONLY FOR THE COMMIT, VERSION AND CHANNEL IT NAMES, and
    # only from a gate that wrote the release material into what it tested.
    if [ ! -f "$RECEIPT" ]; then
        echo "release.sh: no gate receipt for $VERSION at $RECEIPT." >&2
        echo "release.sh: gate main's tip first: tools/gate-main.sh --version $VERSION" >&2
        exit 1
    fi
    TARGET_SHA=$(receipt_field sha)
    # SM1545: A RECEIPT IS CHECKED, NOT TRUSTED - whichever host gated it (this one, or the
    # build machine through tools/gate-remote.sh). It must name the commit, the tree, the
    # version, the channel and the host; the refusal names the field that differs.
    receipt_refuse() {
        echo "release.sh: the gate receipt does not match this build: its $1 differs." >&2
        echo "release.sh:   receipt $1: ${2:-none}" >&2
        echo "release.sh:   build   $1: $3" >&2
        echo "release.sh: Gate main's tip again: tools/gate-main.sh --version $VERSION, or tools/gate-remote.sh --version $VERSION" >&2
        exit 1
    }
    [ "$(receipt_field version)" = "$VERSION" ] || receipt_refuse version "$(receipt_field version)" "$VERSION"
    [ "$(receipt_field channel)" = "$CHANNEL" ] || receipt_refuse channel "$(receipt_field channel)" "$CHANNEL"
    if [ "$(receipt_field result)" != pass ]; then receipt_refuse result "$(receipt_field result)" "pass"; fi
    [ -n "$(receipt_field material_tool)" ] \
        || receipt_refuse material_tool "" "a receipt from a gate that tested the release material"
    if [ -z "$TARGET_SHA" ] || ! git -C "$ORIGIN" cat-file -e "$TARGET_SHA^{commit}" 2>/dev/null; then
        receipt_refuse sha "$TARGET_SHA" "a commit in $ORIGIN"
    fi
    TARGET_TREE=$(git -C "$ORIGIN" rev-parse "$TARGET_SHA^{tree}")
    [ "$(receipt_field tree)" = "$TARGET_TREE" ] || receipt_refuse tree "$(receipt_field tree)" "$TARGET_TREE (the tree of ${TARGET_SHA:0:12})"
    [ -n "$(receipt_field host)" ] || receipt_refuse host "" "the name of the host that gated"
    # SM1083 ruling 2026-10-16: an edge or beta receipt may say "coverage=not
    # run"; a stable or certified one may not.
    case "$CHANNEL" in
        certified)
            case "$(receipt_field coverage)" in
                "not run"*)
                    echo "release.sh: the gate receipt for $VERSION ran no coverage ($(receipt_field coverage));" >&2
                    echo "release.sh: a $CHANNEL release needs the coverage stage. Gate again: tools/gate-main.sh --version $VERSION --certified" >&2
                    exit 1
                    ;;
            esac
            ;;
    esac
    # SM1454: a patch receipt says which release it was gated against. It counts for
    # a stable or edge cut whose base is that release still - a newer one on the line
    # means the diff the gate read is not the one this cut makes.
    if [ -n "$(receipt_field suite_base)" ]; then
        NOW_BASE=$(patch_base_tag "$VERSION")
        if { [ "$CHANNEL" != stable ] && [ "$CHANNEL" != edge ]; } || [ "$NOW_BASE" != "$(receipt_field suite_base)" ]; then
            echo "release.sh: the gate receipt is a patch gate against $(receipt_field suite_base) (channel $(receipt_field channel));" >&2
            echo "release.sh: this build's base is ${NOW_BASE:-none} on channel $CHANNEL. Gate again: tools/gate-main.sh --version $VERSION --final [--patch]" >&2
            exit 1
        fi
    fi
    # SM1475: a branch is built only from the --patch receipt of its own tip, on the
    # newest stable release, and only when it grew from that release. Checked after
    # the receipt above (its suite_base is the line's newest tag, or it was refused).
    if [ -n "$REF_BRANCH" ]; then
        PATCH_BASE=$(patch_base_tag "$VERSION")
        if [ -z "$(receipt_field suite_base)" ]; then
            echo "release.sh: --ref builds a stable patch, and the gate receipt for $VERSION is not a --patch receipt." >&2
            echo "release.sh: Gate the branch: tools/gate-main.sh --ref $BASE_NAME --version $VERSION --final --patch" >&2
            exit 1
        fi
        if [ "$TARGET_SHA" != "$BASE_SHA" ]; then
            echo "release.sh: the gate receipt is for ${TARGET_SHA:0:12}, and $BASE_NAME is at $BASE_SHA." >&2
            echo "release.sh: Gate the branch's tip: tools/gate-main.sh --ref $BASE_NAME --version $VERSION --final --patch" >&2
            exit 1
        fi
        PATCH_BASE_SHA=$(git -C "$ORIGIN" rev-parse --verify --quiet "$PATCH_BASE^{commit}") || {
            echo "release.sh: $PATCH_BASE does not name a commit in $ORIGIN" >&2
            exit 1
        }
        if ! git -C "$ORIGIN" merge-base --is-ancestor "$PATCH_BASE_SHA" "$BASE_SHA"; then
            echo "release.sh: $BASE_NAME ($BASE_SHA) does not descend from the patch base $PATCH_BASE;" >&2
            echo "release.sh: a stable patch is the base release plus its fixes." >&2
            exit 1
        fi
        # The newest stable is the set the branch's download/ holds (lint 113 keeps it).
        DL_NOW=$(git -C "$ORIGIN" ls-tree --name-only "$BASE_SHA" download/ \
            | sed -n 's|^download/lazysite-\([0-9][0-9.]*[0-9]\)\.tar\.gz$|\1|p' | head -1)
        if [ "$DL_NOW" != "${PATCH_BASE#v}" ]; then
            echo "release.sh: $PATCH_BASE is not the newest stable release on $BASE_NAME: its download/ holds ${DL_NOW:-no set}." >&2
            exit 1
        fi
    fi
    echo "==> Gate passed for ${TARGET_SHA:0:12} ($(receipt_field finished)): $(receipt_field files) files, $(receipt_field tests) tests"
    [ -z "$(receipt_field suite)" ] || echo "==>   suite: $(receipt_field suite) ($(receipt_field suite_from))"
    [ -z "$(receipt_field suite_rerun)" ] || echo "==>   re-run: $(receipt_field suite_rerun) - name these in the release notes"
    echo "==>   coverage: $(receipt_field coverage) $(receipt_field coverage_from)"
    echo "==>   receipt and logs: $RECEIPT_DIR"

    # MAIN MAY HAVE MOVED PAST THE GATE ONLY THROUGH RELEASE MATERIAL. Those
    # paths are exactly what this build rewrites and then re-checks with the
    # lints that read them, so a landing that only touched them - a PENDING ref
    # stamped by hand after the generator refused it, a FEATURES wording fix -
    # changes nothing the hour-long gate measured. Anything else needs a gate.
    if [ "$TARGET_SHA" != "$BASE_SHA" ]; then
        if ! git -C "$ORIGIN" merge-base --is-ancestor "$TARGET_SHA" "$BASE_SHA" 2>/dev/null; then
            echo "release.sh: the gate receipt's sha differs: main ($BASE_SHA) does not descend from the gated commit" >&2
            echo "release.sh: ($TARGET_SHA). Gate main's tip: tools/gate-main.sh --version $VERSION (or tools/gate-remote.sh)" >&2
            exit 1
        fi
        MOVED=$(git -C "$ORIGIN" log --format= --name-only "$TARGET_SHA..$BASE_SHA" | sort -u | grep . || true)
        OUTSIDE=$(printf '%s\n' "$MOVED" | grep -vxF -f <(material_at_base --paths) || true)
        if [ -n "$OUTSIDE" ]; then
            echo "release.sh: the gate receipt's sha differs: main has moved past the gated commit ${TARGET_SHA:0:12} and changed" >&2
            echo "release.sh: more than release material - a new gate is needed:" >&2
            printf '%s\n' "$OUTSIDE" | sed 's/^/release.sh:   /' >&2
            echo "release.sh: tools/gate-main.sh --version $VERSION" >&2
            exit 1
        fi
        echo "==> main moved past the gated commit ${TARGET_SHA:0:12} only in release material:"
        printf '%s\n' "$MOVED" | sed 's/^/      /'
    fi

    # n1005: A STABLE CUT TAKES THE NIGHTLY'S TIER PASSES (owner, 16 December 2026). The gate above left
    # the soak and packaging tiers (t/tiers/) to the nightly, so a stable build asks the test history
    # whether the nightly has passed every file of both lists on a commit between the previous stable
    # release and the gated one (tools/test-history.pl tier-evidence). There is no bypass. A tree with no
    # lists is an old tree and is not asked. The history is the main checkout's tmp/test-history
    # (LAZYSITE_TEST_HISTORY names another).
    case "$CHANNEL" in
        stable | certified)
            TIER_LISTS=""
            for _t in soak packaging; do
                if git -C "$ORIGIN" cat-file -e "$TARGET_SHA:t/tiers/$_t.list" 2>/dev/null; then
                    git -C "$ORIGIN" show "$TARGET_SHA:t/tiers/$_t.list" > "$STAGE_BASE/lazysite-tiers-$$-$_t.list"
                    TIER_LISTS="$TIER_LISTS $STAGE_BASE/lazysite-tiers-$$-$_t.list"
                fi
            done
            if [ -n "$TIER_LISTS" ]; then
                # The previous stable release: the newest stable row of the GATE-LOG at the gated commit,
                # by its tag when it has one, else by the commit the row names; none, the root commit.
                TIER_SINCE=""
                PREV_STABLE=$(git -C "$ORIGIN" show "$TARGET_SHA:docs/releases/GATE-LOG.md" 2>/dev/null \
                    | awk -F'|' '{ v = $2; c = $3; gsub(/ /, "", v); gsub(/ /, "", c) } c == "stable" { last = v } END { print last }') || true
                if [ -n "$PREV_STABLE" ] && git -C "$ORIGIN" rev-parse --verify --quiet "v$PREV_STABLE^{commit}" >/dev/null; then
                    TIER_SINCE="v$PREV_STABLE"
                fi
                if [ -z "$TIER_SINCE" ]; then
                    TIER_SINCE=$(git -C "$ORIGIN" rev-list --max-parents=0 "$TARGET_SHA" | head -1)
                fi
                echo "==> tier evidence: the nightly's passes of the soak and packaging files since $TIER_SINCE"
                TIER_OUT=""
                TIER_RC=0
                TIER_STORE=${LAZYSITE_TEST_HISTORY:-}
                case "$TIER_STORE" in
                    '' | off) TIER_STORE=$(git -C "$ORIGIN" rev-parse --path-format=absolute --git-common-dir)
                              TIER_STORE="${TIER_STORE%/*}/tmp/test-history" ;;
                esac
                # shellcheck disable=SC2086  # TIER_LISTS is a list of paths
                TIER_OUT=$(perl "$ORIGIN/tools/test-history.pl" --store "$TIER_STORE" tier-evidence --repo "$ORIGIN" --target "$TARGET_SHA" \
                    --since "$TIER_SINCE" $TIER_LISTS 2>&1) || TIER_RC=$?
                rm -f $TIER_LISTS
                if [ "$TIER_RC" -ne 0 ]; then
                    echo "release.sh: a $CHANNEL cut needs the soak and packaging tests to have passed on this line, and" >&2
                    echo "release.sh: the nightly has not yet passed them since $TIER_SINCE:" >&2
                    printf '%s\n' "$TIER_OUT" | sed 's/^/release.sh:   /' >&2
                    echo "release.sh: wait for a nightly that passes them (tools/test-history.pl file PATH shows a file's runs)." >&2
                    echo "release.sh: An edge or beta build does not need this." >&2
                    exit 1
                fi
                printf '%s\n' "$TIER_OUT" | sed 's/^/==>   /'
            fi
            ;;
    esac

    # Where the base (main, or the --ref branch) is checked out, if anywhere: the
    # build moves it, and a worktree on it moves with it - which needs that
    # worktree clean. Asked now, not after the packages are built.
    BASE_WT=$(git -C "$ORIGIN" worktree list --porcelain \
        | awk -v b="branch refs/heads/$BASE_NAME" '/^worktree /{ wt = substr($0, 10) } $0 == b { print wt }')
    if [ -n "$BASE_WT" ] && [ -n "$(git -C "$BASE_WT" status --porcelain --untracked-files=no)" ]; then
        echo "release.sh: $BASE_NAME is checked out at $BASE_WT with uncommitted changes, and" >&2
        echo "release.sh: build moves $BASE_NAME. Commit or move them first:" >&2
        git -C "$BASE_WT" status --short --untracked-files=no >&2
        exit 1
    fi
fi

# --- the stage: a clone (gate) or a worktree of main (build) ---

# SM328: the staging path, and a trap that removes it however this run ends.
#
# Cleanup used to be `rm -rf "$STAGE"` as the last line of the happy path, so any
# failure - a failing test, a refused gate, an interrupt, a power cut, the disk
# filling - left the whole clone behind. Four cuts in a day was enough to exhaust
# a tmpfs, and nothing reclaimed them.
#
# SM895 G3: A FAILED RUN KEEPS ITS STAGE. The first 0.14.3 cut ran the
# instrumented suite for two hours, the report step printed nothing, and the
# trap removed the database it had failed to report on - so the second attempt
# was launched blind and failed the same way. A gate failure is exactly when
# somebody wants to look inside, and "re-run with --keep-stage" is advice for a
# run that has already thrown the evidence away.
#
# The reconciliation with SM328 is prune_dead_stages, below: a run tidies its
# predecessors at START, when it can tell which of them are dead, so at most
# one failed stage sits on the filesystem at a time and a live run is never
# touched. Success still removes (--keep-stage keeps even then).
#
# SM971: a build stage is a WORKTREE of this repository, so the release commit it
# makes is already here when main is moved to it. A removed worktree leaves an
# entry that `git worktree prune` clears, and both removals below prune.
STAGE="$STAGE_BASE/lazysite-release-$$"
cleanup_stage() {
    local rc="${1:-0}"
    [ "$KEEP_STAGE" = 1 ] && return 0
    [ "$rc" -ne 0 ] && return 0
    rm -rf "$STAGE"
    git -C "$ORIGIN" worktree prune 2>/dev/null || true
}
trap 'cleanup_stage $?' EXIT

# SM560: every abort names what became of the stage - and it must be TRUE.
# Eleven abort paths printed "staging dir retained" while the trap above
# removed it, so the first diagnostic step after any gate failure was a dead
# end. Since SM895 G3 an abort keeps the stage, so the sentence is one sentence
# - and it says when the directory goes, because the answer used to be "now".
stage_disposition() {
    echo "release.sh: staging dir retained: $STAGE" >&2
    echo "release.sh:   (a failed stage is kept for inspection and removed at the start" >&2
    echo "release.sh:   of the next run; --keep-stage keeps a successful one too)" >&2
    # SM1187: the stage is the running user's, mode 0664/0775, and is not made
    # wider; so only that user (or root) can remove it, and the 0.15.10 cut found
    # out the hard way. Say so, with the command, where the stage is named.
    echo "release.sh:   only $(id -un) (or root) can remove it: rm -rf $STAGE" >&2
}

# SM895 G3: the other half of keeping a failed stage - the next run removes it.
#
# Every lazysite-release-PID directory under STAGE_BASE whose PID is not alive
# is a previous run's leftover: a failure kept for inspection (the point of
# keeping it was to read it before the next cut, not to collect it), or a run
# that died without reaching its trap. A directory whose PID is alive is a
# concurrent cut and is left alone. One named by this run's own PID is a
# leftover too, because this run has not made its stage yet (n994). The logs a run keeps
# BESIDE its stage (PID-coverage-*.txt) are files, not directories, and stay:
# they are the evidence that outlives the clone by design (SM736b, SM895 G1).
prune_dead_stages() {
    local d pid owner age
    for d in "$STAGE_BASE"/lazysite-release-*; do
        [ -d "$d" ] || continue
        pid="${d##*-}"
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        # n994: this run's own PID is NOT a reason to skip. The sweep runs before
        # this run makes its stage, so a directory already named by $$ is an
        # earlier run's leftover under a reused PID - which is routine in a
        # container, where every gate starts a new PID namespace. The 0.17.14
        # gate on aidev-ctr-1 got PID 8, as the failed gate before it had; the
        # sweep skipped lazysite-release-8 as "its own" and the clone into it
        # died with exit 128.
        if [ "$pid" != "$$" ] && kill -0 "$pid" 2>/dev/null; then
            echo "release.sh: stage $d belongs to a live process ($pid); left alone." >&2
            continue
        fi
        # SM1187: a leftover another user kept (0664/0775, their own) cannot be
        # removed by this one, and `rm -rf` failing here stopped the whole run
        # under `set -e` - the 0.15.10 release manager's gate died in 0 s on the
        # developer agent's kept stage. A run clears what it can, and a stage it
        # cannot is NAMED (owner, age, the command) and left whole: it is another
        # user's evidence, so it is not half-removed, and not this run's problem.
        # Clearable = write+search on the base and on every directory in the tree
        # (unlinking needs the directory's mode, not the file's), asked first so
        # a stage goes whole or not at all.
        if [ -w "$STAGE_BASE" ] \
            && [ -z "$(find "$d" -type d \( ! -readable -o ! -writable -o ! -executable \) -print -quit 2>&1)" ] \
            && rm -rf "$d" 2>/dev/null; then
            echo "release.sh: removing the stage a previous run left behind: $d" >&2
        else
            owner=$(stat -c %U "$d" 2>/dev/null || echo unknown)
            age=$(( ( $(date +%s) - $(stat -c %Y "$d" 2>/dev/null || date +%s) ) / 86400 ))
            echo "release.sh: WARNING: could not remove the stage $d" >&2
            echo "release.sh:   owned by $owner, $age days old; this run ($(id -un)) cannot clear it." >&2
            echo "release.sh:   Left in place; $owner (or root) removes it with: rm -rf $d" >&2
        fi
    done
    git -C "$ORIGIN" worktree prune 2>/dev/null || true
}

# Every gate failure said the same three things in the same order: what failed,
# what became of the staging directory, and that the build is over. One sentence
# per argument, all with the release.sh prefix.
abort_build() {
    local _line
    for _line in "$@"; do
        echo "release.sh: $_line" >&2
    done
    stage_disposition
    exit 1
}

# N141-02: THE STAGE PATH IS MADE ABSOLUTE BEFORE ANYTHING USES IT.
#
# A RELATIVE --stage-dir DID NOT FAIL - IT PRODUCED A WRONG VERDICT. The gate
# runs as
#
#     GATE_OUT="$STAGE/.gate-output.txt"
#     ( cd "$STAGE" && set -o pipefail && prove -lr t/ 2>&1 | tee "$GATE_OUT" )
#
# and the `cd` is load-bearing (see its own note below). With a relative $STAGE
# the path in $GATE_OUT no longer resolves once we are inside it, so `tee` dies
# with "No such file or directory", pipefail propagates, and the run is reported
# as `test suite failed; not releasing.`
#
# Observed on the 0.13.16 cut: the suite printed "All tests successful. Result:
# PASS" and the script refused the release on the next line. A wrong path
# inverted the RESULT rather than raising an error, which is the worst available
# behaviour - a green suite read as red, and (had the polarity gone the other
# way) a red one could read as green.
#
# Resolved rather than refused, because a relative path is a reasonable thing to
# type and there is nothing wrong with it until the cd. `mkdir -p` first so the
# path exists to be resolved; `cd -P ... && pwd` rather than realpath, which is
# not everywhere.
# SM1187: a stage dir this user cannot write is named, with the way out, rather
# than left to a bare mkdir/clone error (tools/stage-default.sh already chooses a
# per-user root for the default; this is for an explicit --stage-dir).
if ! mkdir -p "$STAGE_BASE" 2>/dev/null || [ ! -w "$STAGE_BASE" ]; then
    echo "release.sh: the stage dir $STAGE_BASE is not writable by $(id -un); not releasing." >&2
    echo "release.sh:   Use --stage-dir DIR (or LAZYSITE_STAGE_DIR) for a directory you own," >&2
    echo "release.sh:   e.g. $STAGE_BASE-$(id -un)." >&2
    exit 1
fi
case "$STAGE_BASE" in
    /*) ;;
    *)
        STAGE_BASE=$( cd -P "$STAGE_BASE" && pwd ) || {
            echo "release.sh: --stage-dir '$STAGE_BASE' cannot be resolved; not releasing." >&2
            exit 1
        }
        echo "==> stage dir resolved to $STAGE_BASE (it was relative; the gate cd's into it)"
        ;;
esac

# SM895 G3: before measuring the room, make it - the previous run's kept
# stage is the largest thing that could be sitting there.
prune_dead_stages

# `df -i --output=...` is REFUSED by coreutils - the options are mutually
# exclusive - and the first version of this check used it, so the variable was
# empty and the check silently did nothing. A guard that skips when it cannot
# read its input is the defect this whole file is about, so an unreadable
# reading is now reported rather than passed over.
_free_inodes=$(df --output=iavail "$STAGE_BASE" 2>/dev/null | tail -1 | tr -d ' ')
_free_kb=$(df --output=avail "$STAGE_BASE" 2>/dev/null | tail -1 | tr -d ' ')

case "${_free_inodes:-}" in
    ''|*[!0-9]*)
        echo "release.sh: could not read free inodes for $STAGE_BASE - not checking." >&2
        _free_inodes=""
        ;;
esac

# SM896: THE NUMBER IS MEASURED, NOT REMEMBERED. This said "roughly 1.1M" and
# refused below 1.2M. The 0.14.3 cut needed 4.15M - Devel::Cover leaks one
# lock file per structure file per process, 4,131,376 of them - on a
# filesystem with 4.75M in total; it passed this check twice and wedged the
# host twice. coverage.sh now reaps those locks as it runs and prints the DB's
# real footprint ("coverage: DB footprint N inode(s)").
#
# MEASURED ON THE FIRST CUT THROUGH THE FIXED GATE (0.14.4): the footprint
# AFTER the final clean was 15,671 inodes for 7,309 runs - but the PEAK during
# the run is what the filesystem has to hold, and mid-run there were 133,149
# live locks: the population younger than the reaper's one-minute threshold,
# ~100 processes a minute x ~574 files each. With the clone (~11k) the peak is
# ~170k. The first version of this floor said 200k against an estimate of
# "a few thousand live locks" - inside the truth, but by a margin that would
# not survive a slower host. 500k is the peak with room. Before trusting this
# number again, read the footprint line from the last gate's coverage log,
# and remember it is the post-clean figure, not the peak.
if [ -n "$_free_inodes" ] && [ "$_free_inodes" -gt 0 ] \
   && [ "$_free_inodes" -lt 500000 ]; then
    echo "release.sh: $STAGE_BASE has only $_free_inodes free inodes." >&2
    echo "  A gate run PEAKS at ~170k as measured (0.14.4: ~133k live locks" >&2
    echo "  under the reaper's threshold, plus the clone); 500k is that with" >&2
    echo "  room. Point somewhere with more: --stage-dir DIR, or LAZYSITE_STAGE_DIR." >&2
    exit 5
fi
case "${_free_kb:-}" in ''|*[!0-9]*) _free_kb="" ;; esac
if [ -n "$_free_kb" ] && [ "$_free_kb" -lt 2000000 ]; then
    echo "release.sh: $STAGE_BASE has only $((_free_kb/1024))MB free; ~2GB wanted." >&2
    echo "  Point somewhere larger: --stage-dir /srv/tmp, or LAZYSITE_STAGE_DIR." >&2
    exit 5
fi


# NO TERMINAL REACHES A GATE OR BUILD STEP. `setsid -w` starts each one in a new
# session with no controlling terminal and stdin from /dev/null, so sudo cannot
# ask for a password and polkit has no agent to ask with: a test that reaches
# for either FAILS, in the log, rather than stopping a release on a prompt. The
# exit status is passed through (-w), so the verdict is unchanged.
detached() { setsid -w "$@" </dev/null; }

if [ "$MODE" = gate ]; then
    echo "==> Staging clone at $STAGE"
    git clone --quiet "$ORIGIN" "$STAGE"
    git -C "$STAGE" checkout --quiet --detach "$TARGET_SHA"
    # The clone names this repository's main origin/main, and has a local main
    # only when the launching worktree was on it. Lint 53 asks whether every
    # stamped ref is on main, so the stage has the same main this repository has.
    if MAIN_NOW=$(git -C "$ORIGIN" rev-parse --verify --quiet refs/heads/main); then
        git -C "$STAGE" branch --quiet -f main "$MAIN_NOW"
    fi
    echo "==> Target commit: $TARGET_SHA"
else
    echo "==> Staging a worktree of $BASE_NAME ($BASE_SHA) at $STAGE"
    git -C "$ORIGIN" worktree add --quiet --detach "$STAGE" "$BASE_SHA"
fi

# --- the release material (SM971) ---------------------------------------------
#
# ONE GENERATOR, IN BOTH JOBS. tools/release-material.pl writes the CHANGELOG
# section (every PENDING ref stamped with its landed SHA, or a refusal naming
# the entry), the FEATURES entry, VERSION/NEXT_VERSION, the practice briefing,
# the doc index and, at a new minor, the archive move. The gate runs it with no
# notes - a placeholder subtitle and FEATURES text - so what it tests differs
# from what ships only in that prose; the build runs it with the notes.
#
# This replaces the pre-cut pass, a landing that had to happen before main could
# pass a gate at all (the practice briefing's version stamp, lint 89), and the
# VERSION stamp this script used to write into the stage (SM375, SM383): the
# generator sets the pair through tools/bump-version.pl, BEFORE the compliance
# gate, the manifest, the SBOM check and the tarball read it.
MATERIAL_TOOL=$(sha256sum "$STAGE/tools/release-material.pl" 2>/dev/null | awk '{print $1}')
if [ -z "$MATERIAL_TOOL" ]; then
    abort_build "the commit has no tools/release-material.pl; not releasing."
fi
if [ "$MODE" = build ] && [ "$MATERIAL_TOOL" != "$(receipt_field material_tool)" ]; then
    abort_build "tools/release-material.pl differs from the one the gate ran" \
        "(gate $(receipt_field material_tool), build $MATERIAL_TOOL); gate ${BASE_NAME}'s tip again."
fi
MATERIAL_ARGS=("$VERSION" --dir "$STAGE" --channel "$CHANNEL" --date "$REL_DATE")
if [ "$MODE" = build ]; then
    MATERIAL_ARGS+=(--notes "$NOTES_FILE")
fi
echo "==> release-material.pl ${MATERIAL_ARGS[*]}"
if ! perl "$STAGE/tools/release-material.pl" "${MATERIAL_ARGS[@]}"; then
    abort_build "the release material could not be written (above); not releasing."
fi

# The release-material allowlist, from the generator that owns it.
material_paths() { perl "$STAGE/tools/release-material.pl" --paths; }

# Paths a commit range touched outside a list of allowed paths (or prefixes,
# when the list entry ends in /), one per line; nothing when it stayed inside.
outside_of() {
    local from=$1 to=$2 allowed=$3 p a ok
    git -C "$STAGE" diff --name-only "$from" "$to" | while IFS= read -r p; do
        ok=0
        while IFS= read -r a; do
            case "$a" in
                */) case "$p" in "$a"*) ok=1 ;; esac ;;
                *) [ "$p" = "$a" ] && ok=1 ;;
            esac
        done <<< "$allowed"
        [ "$ok" = 1 ] || printf '%s\n' "$p"
    done
}

if [ "$MODE" = gate ]; then
    # Committed IN THE STAGE ONLY, so the suite runs on a clean tree exactly as
    # the release commit will be. The clone is thrown away; nothing leaves it.
    git -C "$STAGE" add -A
    git -C "$STAGE" -c user.name="lazysite gate" -c user.email="gate@lazysite.invalid" \
        commit --quiet -m "Release material for $VERSION (gate stage only)"
    MATERIAL_SHA=$(git -C "$STAGE" rev-parse HEAD)
fi

if [ "$MODE" = build ]; then
    # --- the GATE-LOG row and the coverage record, INTO the release commit -----
    #
    # SM400: the manifest inside the artefact attests the gate; GATE-LOG is the
    # copy that answers the same question WITHOUT the artefact, because the
    # question is always asked later, by someone who has the repo. Its Commit
    # column is the GATED commit: the release commit cannot name itself, and it
    # differs from the gated one only by the release material.
    #
    # Both used to be appended to the working tree UNCOMMITTED and landed by a
    # post-release record branch. They are part of the release commit now, so
    # there is no second landing and no record to remember.
    GATE_FILES=$(receipt_field files)
    GATE_TESTS=$(receipt_field tests)
    GATE_LOG="$STAGE/docs/releases/GATE-LOG.md"
    mkdir -p "$STAGE/docs/releases"
    if [ ! -f "$GATE_LOG" ]; then
        {
            printf -- '---\n'
            printf 'title: "lazysite - release gate record"\n'
            printf 'subtitle: "Which commit each release was validated at, newest last. Appended by tools/release.sh."\n'
            printf 'brand: plain\n'
            printf 'standard-margins: true\n'
            printf -- '---\n\n'
            printf '| Version | Channel | Commit | Files | Tests | Gated (UTC) |\n'
            printf '|---|---|---|---|---|---|\n'
        } > "$GATE_LOG"
    fi
    printf '| %s | %s | `%s` | %s | %s | %s |\n' \
        "$VERSION" "$CHANNEL" "$TARGET_SHA" "$GATE_FILES" "$GATE_TESTS" \
        "$(date -u '+%Y-%m-%d %H:%M')" >> "$GATE_LOG"
    if [ -f "$RECEIPT_DIR/coverage-last.json" ]; then
        mkdir -p "$STAGE/dist/config"
        cp "$RECEIPT_DIR/coverage-last.json" "$STAGE/dist/config/coverage-last.json"
    fi

    # --- ONE release commit, on top of main ------------------------------------
    COMMIT_MSG="${STAGE}-release-commit.txt"
    {
        printf 'lazysite %s (%s): %s\n\n' "$VERSION" "$CHANNEL" "$SUBTITLE"
        printf 'The release material for %s, written by tools/release-material.pl on\n' "$VERSION"
        printf '%s at %s. Gated at %s: %s files, %s tests,\n' "$BASE_NAME" "${BASE_SHA:0:12}" "${TARGET_SHA:0:12}" "$GATE_FILES" "$GATE_TESTS"
        printf 'coverage %s. The GATE-LOG row and the coverage record are the gate'"'"'s.\n\n' "$(receipt_field coverage)"
        git -C "$STAGE" status --porcelain | awk '{ print "  " $2 }'
        printf '\n%s\n' "$TRAILERS"
    } > "$COMMIT_MSG"
    git -C "$STAGE" add -A
    git -C "$STAGE" commit --quiet -F "$COMMIT_MSG"
    RELEASE_SHA=$(git -C "$STAGE" rev-parse HEAD)
    echo "==> Release commit $RELEASE_SHA on $BASE_NAME $BASE_SHA (not yet on $BASE_NAME)"

    # NOTHING BUT RELEASE MATERIAL. A release commit is reviewed by nobody - the
    # release manager decided the cut, not its diff - so what it may touch is a
    # fixed list, checked rather than trusted.
    OUTSIDE=$(outside_of "$BASE_SHA" "$RELEASE_SHA" "$(material_paths)")
    if [ -n "$OUTSIDE" ]; then
        abort_build "the release commit touches paths outside the release-material allowlist:" \
            "$(printf '%s ' $OUTSIDE)" "$BASE_NAME is unchanged; nothing was tagged."
    fi
    echo "==> The release commit touches only release material"
fi

# --- precondition: sbom-deps.json exists at target ---

if [ ! -f "$STAGE/dist/config/sbom-deps.json" ]; then
    abort_build "dist/config/sbom-deps.json missing at $TARGET_SHA"
fi

# --- gate tooling must EXIST on a release host ---
# The lint gates skip cleanly on a minimal dev host, which is right for
# `prove` in general but wrong for a release: a missing tool would silently
# skip a quality gate (2026-07-10 review, D2). Refuse loudly instead.
for tool in perlcritic perltidy shellcheck; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        abort_build "gate tool '$tool' is not installed on this host; not releasing."
    fi
done

# --- compliance-record currency gate (eight-dimension review 2026-08-14) ---
#
# The review sorted its findings by whether the thing assessed was defended by a
# MECHANISM or maintained by a PERSON, and they separated perfectly: every gate,
# lint and enforced floor passed; every hand-kept compliance record was a
# finding. This gate applies to those records the move this project already made
# four times to hand-maintained lists in its own tests - it replaces a person
# remembering with a build failing.
#
# It runs FIRST because it is instant and it fails on things that take minutes
# to fix, rather than after a 15-minute coverage run. Blocking findings differ by
# channel: a Declaration of Conformity behind the version is advisory below
# certified and blocking on certified (ADR 0010) - the declaration attaches to
# a certified release; stable ships supported software.
echo "==> lazysite-compliance.pl --check (channel: $CHANNEL)"
if ! perl "$STAGE/tools/lazysite-compliance.pl" --check --channel "$CHANNEL"; then
    abort_build "compliance records are not current for this cut; not releasing."
fi

# --- the checks that read the release material, before the suite -----------------
#
# Every lint that names a release-material path, and the briefing's unit test
# (release-material.pl --lints; t/lint/214 keeps the list complete): the ones that
# read the CHANGELOG, the filings (t/lint/09, 26) and the rest of the material.
# Seconds to a minute, against the gate's hour. SM1454 R6 c: they run in the gate
# too, on the stage with the release material in it and BEFORE the suite, so a
# fault in a record - a filing still `candidate` under a stamped bullet, a status-note
# that contradicts its status - fails the gate in seconds, not after 33 minutes of
# tests that would have found it last (0.17.1). In the build they are the check that
# the notes' prose, the GATE-LOG row and the coverage record broke nothing.
#
# Lint 113 waits for a stable cut's download commit: the GATE-LOG row makes the
# new version the newest stable, and download/ is replaced only after the
# packages exist.
MATERIAL_LINTS=$(perl "$STAGE/tools/release-material.pl" --lints --dir "$STAGE") \
    || abort_build "the release-material checks could not be listed (above)."
if [ "$CHANNEL" = stable ]; then
    MATERIAL_LINTS=$(printf '%s\n' "$MATERIAL_LINTS" | grep -v '^t/lint/113-')
fi
LINT_LOG="${STAGE}-material-lints.txt"
echo "==> the release-material checks on ${RELEASE_SHA:-$MATERIAL_SHA} ($(printf '%s\n' "$MATERIAL_LINTS" | wc -l) files)"
# shellcheck disable=SC2086  # one argument per file name
if ! ( cd "$STAGE" && detached prove -l $MATERIAL_LINTS > "$LINT_LOG" 2>&1 ); then
    grep -E '^#   Failed test|\(Wstat|^Failed|not ok' "$LINT_LOG" | head -20 >&2
    abort_build "a check on the release material failed (log: $LINT_LOG)." \
        "$BASE_NAME is unchanged; nothing was tagged."
fi
grep -E '^Files=' "$LINT_LOG"

# --- the gate: the suite, the bench and coverage (gate only) -------------------
if [ "$MODE" = gate ]; then



# SM950 (3): EVERY PASSING COVERAGE RUN IS KEPT, BY ITS INPUTS DIGEST.
#
# coverage.sh already skips when its inputs match a recorded pass (SM736), but
# the only record it read was the one committed in the tree - written at the
# last release and committed with it. So two gates between
# releases both measured, even when nothing coverage reads had changed: 74
# minutes each on 0.15.2. The store is outside any clone (tmp/ in the origin,
# never committed), one file per digest, and a gate OFFERS coverage.sh the
# record for its own digest; coverage.sh still makes the decision (a pass, and
# a digest equal to the one it computes) and still refuses on anything else.
COV_STORE="$STATE_ROOT/tmp/release-gate/coverage-passes"

# The record to offer for a digest, or nothing.
coverage_offer() {
    local store=$1 digest=$2
    [ -n "$digest" ] || return 0
    [ -f "$store/$digest.json" ] || return 0
    printf '%s\n' "$store/$digest.json"
}

# Where a record's pass was measured, in one line, for the output and receipt.
coverage_origin() {
    perl -MJSON::PP -e '
        local $/; open my $f, "<", $ARGV[0] or exit 1;
        my $j = eval { JSON::PP->new->decode(<$f>) } or exit 1;
        printf "sha=%s version=%s captured=%s digest=%s\n",
            $j->{measured_at_sha} // "unknown(committed-record)", $j->{measured_for_version} // "unknown",
            $j->{captured} // "unknown", $j->{inputs_digest} // "none";
    ' "$1" 2>/dev/null || echo "unreadable record $1"
}

# Keep a passing record, stamped with the gate that measured it - and only one
# whose digest is the one this gate computed, so a stale committed record is
# never kept under this gate's name.
coverage_store() {
    local record=$1 store=$2 sha=$3 version=$4 digest=$5
    mkdir -p "$store"
    perl -MJSON::PP -e '
        my ( $rec, $store, $sha, $ver, $want ) = @ARGV;
        local $/; open my $f, "<", $rec or die "$rec: $!\n";
        my $j = JSON::PP->new->decode(<$f>);
        die "not a pass\n" unless ( $j->{result} // "" ) eq "pass" && $j->{inputs_digest};
        die "record digest $j->{inputs_digest} is not this gate'"'"'s ($want)\n"
            unless $j->{inputs_digest} eq ( $want // "" );
        $j->{measured_at_sha}      = $sha;
        $j->{measured_for_version} = $ver;
        my $out = "$store/$j->{inputs_digest}.json";
        open my $o, ">", "$out.$$" or die "$out: $!\n";
        print {$o} JSON::PP->new->canonical->pretty->encode($j);
        close $o or die "$out: $!\n";
        rename "$out.$$", $out or die "$out: $!\n";
        print "$out\n";
    ' "$record" "$store" "$sha" "$version" "$digest"
}

# SM1454 R2: A TREE IS NEVER RUN TWICE. The suite's pass is kept by the tree id of
# the gated commit, the version, the channel and the suite mode - what the suite
# ran on and over - one JSON file a key, beside coverage-passes. A record is read
# strictly: one that is not JSON, not a pass, or not for its own key is a fault
# the gate refuses on, naming the file (ruling 206); it is never a pass and never
# quietly replaced (LAZYSITE_SUITE_FRESH=1 is the way to replace it).
SUITE_STORE="$STATE_ROOT/tmp/release-gate/suite-passes"

# files and tests of a good record, or the reason it is not one on stderr.
suite_record_read() {
    perl -MJSON::PP -e '
        my ( $file, $key, $tree ) = @ARGV;
        open my $f, "<", $file or die "cannot read it: $!\n";
        local $/; my $text = <$f>;
        my $j = eval { JSON::PP->new->decode( $text // "" ) };
        die "it is not a JSON object\n" unless ref $j eq "HASH";
        die "it does not say result pass\n" unless ( $j->{result} // "" ) eq "pass";
        die "it is for another key\n" unless ( $j->{key} // "" ) eq $key && ( $j->{tree} // "" ) eq $tree;
        for my $k (qw(files tests)) { die "it has no $k\n" unless defined $j->{$k} && $j->{$k} =~ /^[0-9]+$/ }
        print "$j->{files} $j->{tests} ", ( $j->{captured} // "an unrecorded time" ), "\n";
    ' "$@"
}

# Keep a pass: a temp file in the store, then a rename, so a stopped writer leaves
# no half record for the next gate to meet.
suite_record_write() {
    local store=$1
    mkdir -p "$store"
    perl -MJSON::PP -e '
        my ( $store, $key, $tree, $sha, $ver, $ch, $mode, $files, $tests ) = @ARGV;
        my $out = "$store/$key.json";
        open my $o, ">", "$out.$$" or die "$out: $!\n";
        print {$o} JSON::PP->new->canonical->pretty->encode( {
            key => $key, tree => $tree, result => "pass", measured_at_sha => $sha,
            version => $ver, channel => $ch, suite => $mode, files => $files + 0, tests => $tests + 0,
            captured => scalar gmtime() . " UTC" } );
        close $o or die "$out: $!\n";
        rename "$out.$$", $out or die "$out: $!\n";
    ' "$@"
}

mkdir -p "$RECEIPT_DIR"
rm -f "$RECEIPT"

# --- run tests ---

# `cd "$STAGE" && prove -lr t/`, and BOTH halves are load-bearing.
#
# -l is not cosmetic. Without it PERL5LIB is never set, so a test's own
# `use lib "$FindBin::Bin/../lib"` covers the test process and NOT the
# subprocesses it spawns - and several tests drive tools/lazysite-check.pl or a
# dev server as children. Those children searched only the system @INC and died
# on "Can't locate Lazysite/Paths.pm". Five files failed this way, and they
# failed identically at v0.10.8, so the gate has been running the suite in a
# configuration the suite does not support rather than the one every other
# caller uses.
#
# The `cd` is what makes -l safe. -l adds ./lib RELATIVE TO CWD, so running it
# from the invoking directory would put the ORIGIN's lib on @INC while running
# the STAGED tests - a gate quietly testing the developer's working copy
# against the release candidate's tests. That is a worse failure than the one
# being fixed, because it passes.
# SM400: CAPTURE WHAT THE GATE ACTUALLY SAID, not just whether it passed.
#
# The gate's own summary line - files, tests, result - went to the terminal and
# nowhere else, so nothing durable recorded WHICH COMMIT had been validated. A
# promotion review three days later found the only record was tmp/gate-result.txt,
# which is gitignored, and had to reconstruct the answer from commit dates. The
# counts are captured here, carried into the manifest below so the ARTEFACT
# attests its own gate, and appended to a tracked log at the end.
#
# tee, and then PIPESTATUS - `if ! ( ... | tee f )` tests TEE's exit status, and
# tee succeeds whatever prove did. That is the failure mode this whole gate
# exists to prevent, one layer up: a check that reports success without checking.
GATE_OUT="$STAGE/.gate-output.txt"

# SM1454 R1: WHAT THE SUITE STAGE RUNS. The whole suite, or - for a stable patch
# gated with --patch - every lint and the tests the precheck selects for the diff
# from the line's last release (tools/patch-plan.pl, run on the staged tree). A
# plan that says the whole suite is one line here and in the receipt.
SUITE_MODE=full
SUITE_LINE=full
SUITE_BASE_FIELD=""
SUITE_TESTS=()
if [ "$PATCH" = 1 ]; then
    if [ ! -f "$STAGE/tools/patch-plan.pl" ]; then
        abort_build "--patch needs tools/patch-plan.pl, which $TARGET_SHA does not have; gate without --patch."
    fi
    PLAN=$(perl "$STAGE/tools/patch-plan.pl" "$PATCH_BASE_SHA" "$TARGET_SHA") \
        || abort_build "the patch plan could not be made (above); not releasing."
    PLAN_HEAD=$(printf '%s\n' "$PLAN" | head -1)
    PLAN_WORD=${PLAN_HEAD%%$'\t'*}
    PLAN_REST=${PLAN_HEAD#*$'\t'}
    case "$PLAN_WORD" in
        patch)
            SUITE_MODE="patch"
            SUITE_LINE="patch (base $PATCH_BASE, $PLAN_REST)"
            SUITE_BASE_FIELD="$PATCH_BASE"
            mapfile -t SUITE_TESTS < <(printf '%s\n' "$PLAN" | tail -n +2 | grep . || true)
            printf '%s\n' "${SUITE_TESTS[@]}" > "$RECEIPT_DIR/suite-selection.txt"
            echo "==> --patch: every lint and ${#SUITE_TESTS[@]} selected tests ($PLAN_REST since $PATCH_BASE)"
            ;;
        full)
            SUITE_LINE="full (--patch: $PLAN_REST)"
            echo "==> --patch: the full suite - $PLAN_REST"
            ;;
        *) abort_build "the patch plan said '$PLAN_HEAD'; not releasing." ;;
    esac
fi

# SM1454 R2: a recorded pass for this tree, version, channel and mode is not run again.
SUITE_TREE=$(git -C "$STAGE" rev-parse "$TARGET_SHA^{tree}")
# A patch pass names its base: the same tree gated against another release ran other tests.
SUITE_KEY_MODE=$SUITE_MODE
[ "$SUITE_MODE" != patch ] || SUITE_KEY_MODE="patch:$PATCH_BASE_SHA"
SUITE_KEY=$(printf 'tree=%s\nversion=%s\nchannel=%s\nsuite=%s\n' "$SUITE_TREE" "$VERSION" "$CHANNEL" "$SUITE_KEY_MODE" | sha256sum | awk '{print $1}')
SUITE_RECORD="$SUITE_STORE/$SUITE_KEY.json"
SUITE_FROM="this gate"
SUITE_SKIPPED=0
if [ "${LAZYSITE_SUITE_FRESH:-}" != 1 ] && [ -e "$SUITE_RECORD" ]; then
    if ! SUITE_SUMMARY=$(suite_record_read "$SUITE_RECORD" "$SUITE_KEY" "$SUITE_TREE" 2>&1); then
        abort_build "the suite record $SUITE_RECORD is unreadable or malformed: $SUITE_SUMMARY" \
            "It is not taken as a pass. Remove it, or gate again with LAZYSITE_SUITE_FRESH=1 to run the suite and replace it."
    fi
    GATE_FILES=${SUITE_SUMMARY%% *}
    SUITE_REST=${SUITE_SUMMARY#* }
    GATE_TESTS=${SUITE_REST%% *}
    SUITE_WHEN=${SUITE_REST#* }
    SUITE_FROM="recorded pass $SUITE_RECORD"
    SUITE_SKIPPED=1
    echo "==> suite: passed on this tree (${SUITE_TREE:0:12}) at $SUITE_WHEN, reused ($GATE_FILES files, $GATE_TESTS tests) - not run again; record $SUITE_RECORD"
    echo "suite: skipped - $SUITE_FROM" > "$GATE_OUT"
fi

# n1002: A FAILED SUITE RE-RUNS WHAT FAILED, ALONE, BEFORE IT DECIDES.
#
# Six 0.17.14 gates on aidev-ctr-1 (12-15 December 2026) each failed on one to three timing
# checks out of 2,145 files - a pool stop, a CGI's cpu_ms, an endpoint's start-up - and every
# one passed when run alone on the same machine; each fix to one such check cost a whole gate,
# and the next gate failed on another. So the files prove names as failed (its Test Summary
# Report) are run again, one at a time, at once. If every one passes alone the suite passes,
# and the receipt says which (suite_rerun=) - build prints it, so the release notes can carry
# it and the files become follow-up items. A file that fails alone too is a fault: the gate
# fails as before. More than LAZYSITE_GATE_RERUN_MAX failed files (default 10; 0: no re-run),
# or a failure that names no file (a timeout, a killed run), fails the gate unchanged.
SUITE_RERUN=""
suite_rerun_or_abort() {
    local why=$1 max=${LAZYSITE_GATE_RERUN_MAX:-10} rerun_out="$RECEIPT_DIR/suite-rerun.txt"
    local -a failed=()
    case "$max" in
        '' | *[!0-9]*) abort_build "$why" "LAZYSITE_GATE_RERUN_MAX must be a number, not '$max'." ;;
    esac
    [ -f "$GATE_OUT" ] && mapfile -t failed < <(sed -n '/^Test Summary Report/,$ s/^\(t\/[^ ]*\.t\) \{1,\}(.*/\1/p' "$GATE_OUT" | sort -u)
    if [ "${#failed[@]}" -eq 0 ]; then
        abort_build "$why" "prove named no failed file to run again."
    fi
    if [ "${#failed[@]}" -gt "$max" ]; then
        abort_build "$why" "${#failed[@]} files failed; at most $max are run again alone (LAZYSITE_GATE_RERUN_MAX)."
    fi
    echo "==> suite: ${#failed[@]} file(s) failed; running them again, alone: ${failed[*]}"
    # shellcheck disable=SC2086  # HEAVY_RUN is a list of words (tools/heavy-lock.sh)
    if ! ( cd "$STAGE" && set -o pipefail && detached $HEAVY_RUN prove $HEAVY_PROVE_EXEC $HEAVY_PROVE_RECORD -l -j1 "${failed[@]}" 2>&1 | tee "$rerun_out" ); then
        abort_build "$why" "the files that failed failed again alone (above; $rerun_out)."
    fi
    SUITE_RERUN="${#failed[@]} failed in the suite and passed alone: ${failed[*]}"
    echo "==> suite: $SUITE_RERUN"
}

if [ "$SUITE_SKIPPED" = 0 ]; then
    # n983 (home-tech W-2 to W-5): the suite is TWO jobs (LAZYSITE_SUITE_JOBS raises it), at
    # nice 19, pinned to CPUs 0,1 (LAZYSITE_SUITE_CPUS; empty: no pin), under a timeout
    # (LAZYSITE_GATE_LIMIT, default 6h) - the shared dev VM wedged under a gate of -j4 + the
    # suite. The one definition is tools/heavy-lock.sh's.
    # shellcheck source=tools/heavy-lock.sh
    . "$ORIGIN/tools/heavy-lock.sh" || abort_build "cannot read $ORIGIN/tools/heavy-lock.sh (the run limits)."
    SUITE_JOBS=$(heavy_jobs) || abort_build "LAZYSITE_SUITE_JOBS is not a positive number."
    # n1000: AT MOST THREE FILES AT ONCE (LAZYSITE_GATE_JOBS_MAX). On aidev-ctr-1 the gate ran six
    # (LAZYSITE_SUITE_JOBS=6, one per CPU), and many files start servers and pools of their own;
    # three 0.17.14 gates in a row then failed different timing checks (a pool stop of 6 s against
    # 3, a CGI's cpu_ms, a file killed at 900 s), each of which passed alone on the same machine
    # in seconds. A gate is a verdict on the code, so it runs where the timings hold.
    GATE_JOBS_MAX=${LAZYSITE_GATE_JOBS_MAX:-3}
    case "$GATE_JOBS_MAX" in
        '' | *[!0-9]* | 0) abort_build "LAZYSITE_GATE_JOBS_MAX must be a positive number, not '$GATE_JOBS_MAX'." ;;
    esac
    if [ "$SUITE_JOBS" -gt "$GATE_JOBS_MAX" ]; then
        echo "==> suite: $SUITE_JOBS jobs offered; the gate runs $GATE_JOBS_MAX (LAZYSITE_GATE_JOBS_MAX)"
        SUITE_JOBS=$GATE_JOBS_MAX
    fi
    heavy_limits "${LAZYSITE_GATE_LIMIT:-6h}"
    # n1004, n1005: A GATE LEAVES THE SOAK AND PACKAGING TIERS TO THE NIGHTLY (owner, 16 December 2026:
    # "waiting tests are soak, not release"; edge keeps the security tests, as it is deployed live; a stable
    # cut does not wait for them but must know they HAVE passed: the build asks the test history, below).
    # t/tiers/soak.list holds the files that assert a timing, a wait, a performance figure or a quality
    # measure; t/tiers/packaging.list the package, manifest, image and .deb parity files. Each tier whose
    # list the staged tree has is named in LAZYSITE_SKIP_TIERS, which tools/test-file-limit.sh reads; the
    # suite line in the receipt says which. The nightly runs everything.
    SKIP_TIERS=""
    case "$CHANNEL" in
        edge | beta | stable | certified)
            for _t in soak packaging; do
                [ ! -f "$STAGE/t/tiers/$_t.list" ] || SKIP_TIERS="${SKIP_TIERS:+$SKIP_TIERS }$_t"
            done
            ;;
    esac
    if [ -n "$SKIP_TIERS" ]; then
        export LAZYSITE_SKIP_TIERS="$SKIP_TIERS"
        SUITE_LINE="$SUITE_LINE; $CHANNEL: the $SKIP_TIERS tiers are left to the nightly"
        echo "==> suite: $CHANNEL - the $SKIP_TIERS tiers (t/tiers/) are left to the nightly"
    else
        unset LAZYSITE_SKIP_TIERS
    fi
    # SM1548: the gate's files go in the test history (tools/test-history.pl), at the commit it tests.
    export LAZYSITE_TEST_RUN_KIND=gate LAZYSITE_TEST_RUN_COMMIT="$TARGET_SHA"
    # SM1454 (the lab runner): LAZYSITE_SUITE_RUNNER takes the FULL suite - see the
    # header. Its status and OUTFILE are read as the local run's are, below.
    if [ "$SUITE_MODE" = full ] && [ -n "${LAZYSITE_SUITE_RUNNER:-}" ]; then
        echo "==> Running full test suite through $LAZYSITE_SUITE_RUNNER"
        RUNNER_RC=0
        # shellcheck disable=SC2086  # HEAVY_RUN is a list of words (tools/heavy-lock.sh)
        detached $HEAVY_RUN "$LAZYSITE_SUITE_RUNNER" "$STAGE" "$SUITE_JOBS" "$GATE_OUT" || RUNNER_RC=$?
        [ ! -f "$GATE_OUT" ] || cat "$GATE_OUT"
        if [ "$RUNNER_RC" -ne 0 ]; then
            suite_rerun_or_abort "test suite failed (the runner exited $RUNNER_RC); not releasing."
        fi
    elif [ "$SUITE_MODE" = patch ]; then
        echo "==> Running the patch gate's tests: t/lint/ and ${#SUITE_TESTS[@]} selected"
        # shellcheck disable=SC2086  # HEAVY_RUN is a list of words (tools/heavy-lock.sh)
        if ! ( cd "$STAGE" && set -o pipefail && detached $HEAVY_RUN prove $HEAVY_PROVE_EXEC $HEAVY_PROVE_RECORD -lr -j"$SUITE_JOBS" t/lint "${SUITE_TESTS[@]}" 2>&1 | tee "$GATE_OUT" ); then
            suite_rerun_or_abort "test suite failed; not releasing."
        fi
    else
        echo "==> Running full test suite"
        # SM950 (1): the suite is parallel-safe (SM269 phase 1). n983: two jobs, not four, and
        # limited as above. prove's summary line is the same either way.
        # shellcheck disable=SC2086  # HEAVY_RUN is a list of words (tools/heavy-lock.sh)
        if ! ( cd "$STAGE" && set -o pipefail && detached $HEAVY_RUN prove $HEAVY_PROVE_EXEC $HEAVY_PROVE_RECORD -lr -j"$SUITE_JOBS" t/ 2>&1 | tee "$GATE_OUT" ); then
            suite_rerun_or_abort "test suite failed; not releasing."
        fi
    fi

    # "Files=455, Tests=8266, ..." - prove's own summary, read rather than recomputed.
    GATE_FILES=$(sed -n 's/^Files=\([0-9]*\),.*/\1/p' "$GATE_OUT" | tail -1)
    GATE_TESTS=$(sed -n 's/^Files=[0-9]*, Tests=\([0-9]*\),.*/\1/p' "$GATE_OUT" | tail -1)
    if [ -z "$GATE_FILES" ] || [ -z "$GATE_TESTS" ]; then
        abort_build "could not read the gate summary from prove output." \
            "refusing to record a release as validated without it."
    fi

    # SM1454 R2: only a PASS is kept, here, with the summary read - a failed, stopped
    # or timed-out run aborted above and leaves nothing. Not a gate failure if the
    # store cannot be written: the next gate runs the suite again, and says so.
    # n1002: a pass that needed a re-run is not kept - a reused record would not say so.
    if [ -n "$SUITE_RERUN" ]; then
        echo "==> suite: a pass with a re-run is not kept for reuse"
    else
        suite_record_write "$SUITE_STORE" "$SUITE_KEY" "$SUITE_TREE" "$TARGET_SHA" "$VERSION" "$CHANNEL" \
            "$SUITE_KEY_MODE" "$GATE_FILES" "$GATE_TESTS" \
            || echo "release.sh: WARNING - the suite pass was not kept for reuse" >&2
    fi
fi
echo "==> Gate: $GATE_FILES files, $GATE_TESTS tests, at $TARGET_SHA"

# --- performance gate (eight-dimension review D4) ---
# Committed baseline in dist/config/bench-baseline.json; fails on a gross
# regression. Costs ~5 seconds, so it runs before the slow coverage gate.

# n1004: performance is the soak tier's on edge and beta (owner, 16 December 2026); the nightly and a
# stable or certified gate run the bench.
if [ "$CHANNEL" = edge ] || [ "$CHANNEL" = beta ]; then
    echo "==> bench.pl --check: left to the nightly on $CHANNEL (performance is the soak tier's)"
    echo "bench: not run - $CHANNEL leaves performance to the nightly" > "$RECEIPT_DIR/bench.txt"
else
    echo "==> bench.pl --check"
    if ! ( set -o pipefail && detached perl "$STAGE/tools/bench.pl" --check 2>&1 | tee "$RECEIPT_DIR/bench.txt" ); then
        abort_build "benchmark regression; not releasing."
    fi
fi

# --- coverage gate (eight-dimension review D3) ---
# Instrumented re-run of the suite against the declared floors in
# dist/config/coverage-floor. Slow - about an hour on the 0.11.8 suite, not
# the 10-15 minutes this said for years;
# converts the recorded coverage evidence from "stale until someone
# remembers" into a per-release fact.

# SM444: DO NOT NAME A CAUSE THIS GATE HAS NOT MEASURED.
#
# This used to map every non-zero exit from coverage.sh onto one sentence:
# "coverage below the declared floor". The 0.10.20 build failed that way and
# coverage was never the problem - coverage.sh had exited BEFORE reaching the
# floor comparison, so no per-file table and no COVERAGE BELOW FLOOR marker
# were printed, and the message asserted a cause nobody had established. It
# cost a 45-minute instrumented re-run and then a second full build to find
# that all eight files were comfortably above their floors.
#
# coverage.sh already says which case it is: it prints a per-file table before
# it decides, and COVERAGE BELOW FLOOR when a floor is genuinely missed. So
# capture the output, key on the marker, and report the two differently. A
# run that DIED is a different problem with a different fix from a run that
# MEASURED something too low, and telling them apart is the whole of this.
#
# The output is captured to a FILE and echoed, not piped through tee: `if !
# ( ... | tee f )` tests tee's exit status, which succeeds whatever the child
# did. t/tools/34 asserts that trap against a failing stand-in, and this gate
# must not reintroduce it.
# The estimate is MEASURED, and was wrong by roughly 4x until 0.11.8: the
# uninstrumented suite takes ~10 minutes and Devel::Cover multiplies that
# several times over. An estimate that understates by 4x is worse than none -
# during the 0.11.8 cut it led to a healthy run being diagnosed as a hang, and
# the next person to look would have reached for the kill.
# SM1083 RULING (release manager, 2026-10-16): "coverage run for stable only."
# Ten gate attempts on 0.15.5 (2026-10-12 to 16): the suite and the bench
# passed every time; every failure was the coverage stage's - lints, inodes,
# memory kills, a test under instrumentation, a floor the group's own tests
# could not reach - and the floor check has found no engine fault in the
# project's history. So edge and beta gates are suite + bench + the release
# material checks; the coverage stage runs when the channel is stable or
# certified, or when LAZYSITE_COVER_FORCE=1 asks for it on any channel, or on
# demand through tools/coverage.sh. The receipt says which.
COV_RUN=0
# Ruling 256 (release manager, 2026-11-15): coverage for certified only. The 0.17.0
# stable was held three days by the coverage stage: memory kills in the Devel::Cover
# merge, and two tests that raced the clock under instrumentation. In its history the
# stage has found no engine fault; a stable that cannot ship is the larger risk.
case "$CHANNEL" in certified) COV_RUN=1 ;; esac
[ "${LAZYSITE_COVER_FORCE:-}" = 1 ] && COV_RUN=1
COV_NOT_RUN="not run (channel $CHANNEL; certified only, ruling 256)"
if [ "$COV_RUN" = 1 ]; then
    echo "==> coverage.sh --check (instrumented, in groups; a group not matched to a recorded pass is measured - the whole set took 7 hours on 0.15.5)"
else
    echo "==> coverage: $COV_NOT_RUN"
fi
# SM444 follow-up: BESIDE the stage, never inside it.
#
# The first version wrote this to $STAGE/coverage-check.txt and the next step
# refused: build-manifest.pl classifies every file in the staged tree and will
# not ship an unclassified one. So the honest-reporting change broke the build
# it was meant to make diagnosable - caught by the manifest gate, and reported
# by the very message this commit added ("manifest build failed", naming the
# file, rather than a sentence about coverage).
#
# A sibling keeps it findable - beside the stage, which the EXIT trap removes
# on failure unless --keep-stage was given (SM560) - without putting it in
# the payload.
COV_LOG="${STAGE}-coverage-check.txt"

# THE SUITE LOG HAS TO OUTLIVE THE STAGE. coverage.sh writes the instrumented
# suite's own output beside its database, which lives INSIDE the staging clone
# - and the clone is removed when the build ends. So the one file that says why
# a coverage gate refused disappeared at exactly the moment it was needed:
# the run reported "the suite did not pass" and then deleted the evidence.
# Alongside COV_LOG, which is already outside the stage for the same reason.
export LAZYSITE_COVER_SUITE_LOG="${STAGE}-coverage-suite.txt"

# SM950 (3): offer coverage.sh a pass an earlier gate recorded for this exact
# input set. Computed here (the stage is quiet: the suite has finished) and
# again by coverage.sh, which decides; LAZYSITE_COVER_FORCE=1 still measures.
# SM1083 coverage in parts: a tree with the group map is digested as the groups'
# combined digest, and each group's own pass is decided by coverage-parts.sh
# from the same store, group by group. ARGS is unquoted below on purpose.
COV_DIGEST_TOOL=coverage-inputs.pl
COV_DIGEST_ARGS=""
if [ -f "$STAGE/tools/coverage-groups.pl" ]; then
    COV_DIGEST_TOOL=coverage-groups.pl
    COV_DIGEST_ARGS="--digest all"
    export LAZYSITE_COVER_STORE="$COV_STORE"
fi
COV_DIGEST=$(perl "$STAGE/tools/${COV_DIGEST_TOOL:-coverage-inputs.pl}" ${COV_DIGEST_ARGS:-} 2>/dev/null | awk '{print $1}')
COV_OFFER=$(coverage_offer "$COV_STORE" "$COV_DIGEST")
if [ -n "$COV_OFFER" ]; then
    # A COPY, beside the stage: a run that measures after all writes its own
    # record to the path it was given, and the store must keep its file.
    cp "$COV_OFFER" "${STAGE}-coverage-offer.json"
    export LAZYSITE_COVER_RECORD="${STAGE}-coverage-offer.json"
    echo "==> coverage inputs digest $COV_DIGEST matches a recorded pass: $(coverage_origin "$COV_OFFER")"
else
    echo "==> coverage inputs digest ${COV_DIGEST:-(none)}: no recorded pass in $COV_STORE"
fi
# SM552: CAPTURED ON THE SAME LINE. Under `set -e` a bare `cmd` followed by
# `STATUS=$?` never reaches the second statement when cmd fails - the script
# died here and the whole verdict block below was unreachable. Not `if !`
# (58 forbids it: that form asserted a cause nobody had measured).
# ${COV_RUN:-1}: t/tools/102 and 58 drive this block alone, from COV_DIGEST= down.
# SM1083 ruling 2026-10-16: not run for edge and beta - the log says so and the
# verdict below reads it. The run stays on the line after COV_STATUS=0 (58).
[ "${COV_RUN:-1}" = 1 ] || echo "coverage: ${COV_NOT_RUN:-not run}" > "$COV_LOG"
COV_STATUS=0
[ "${COV_RUN:-1}" != 1 ] || detached bash "$STAGE/tools/coverage.sh" --check > "$COV_LOG" 2>&1 || COV_STATUS=$?
cat "$COV_LOG"
if [ "$COV_STATUS" -ne 0 ]; then
    # Q14d: THE MARKERS ARE MATCHED AS coverage.sh PRINTS THEM, whole and
    # anchored. The log also holds cover's source listing, which quotes every
    # measured file - including the tests that name these markers - so a bare
    # substring match called a failed SUITE a floor breach (measured on the
    # 2026-10-08 gate of main: three flaky tool tests, "coverage below the
    # declared floor"). That is the SM444 misdiagnosis this block exists to stop.
    if grep -qx 'COVERAGE BELOW FLOOR' "$COV_LOG"; then
        echo "release.sh: coverage below the declared floor; not releasing." >&2
        grep -E 'BELOW' "$COV_LOG" >&2
    elif grep -q '^coverage: KILLED (memory/signal)' "$COV_LOG"; then
        echo "release.sh: verdict KILLED (memory/signal): the instrumented suite passed and cover was killed." >&2
        echo "release.sh: not a test failure and not a shortfall; re-run when the host has memory." >&2
    elif grep -q '^coverage: THE REPORT STEP FAILED' "$COV_LOG"; then

        # SM895: the suite PASSED and cover(1) could not report on it. Twice
        # on 0.14.3 this was announced as "the instrumented run did not
        # finish", inferred from the absence of a string - and the cause was
        # in the stderr coverage.sh had thrown away. It is kept now, beside
        # the suite log, and the message names the stage that failed.
        echo "release.sh: the instrumented suite PASSED; the coverage REPORT failed." >&2
        echo "release.sh: not a shortfall, not a suite failure - cover's own words:" >&2
        grep -A20 '^coverage: THE REPORT STEP FAILED' "$COV_LOG" >&2
    else
        echo "release.sh: coverage gate FAILED (exit $COV_STATUS) WITHOUT reaching" >&2
        echo "release.sh: the floor comparison - so this is NOT a coverage" >&2
        echo "release.sh: shortfall. The instrumented run did not finish." >&2
        echo "release.sh: last lines of $COV_LOG:" >&2
        tail -15 "$COV_LOG" >&2
    fi
    stage_disposition
    echo "release.sh: coverage output kept at: $COV_LOG" >&2
    exit 1
fi

# SM736b: CARRY THE COVERAGE RECORD BACK, or the feature is inert.
#
# coverage.sh writes dist/config/coverage-last.json relative to ITS OWN root,
# which during a release is the staging clone - and the staging clone is deleted
# when the build finishes. So the record was written into a directory that no
# longer exists, and the skip it exists to license could never fire. Measured
# after the 0.11.12 cut: the file was simply not in the origin repo.
#
# The same shape as the GATE-LOG row, and for the same reason: a fact
# established inside the staging clone is worth nothing unless it is carried
# out of it. It goes to the receipt directory, and build commits it into the
# release commit with the row (SM971).
#
# SM950 (3): which record that is depends on whether coverage was measured.
# Measured: the one coverage.sh just wrote, which also goes into the store for
# the next gate. Reused: the record that licensed the skip - the offered one, or
# the committed one - and the receipt names where its pass came from.
COV_RECORD="$STAGE/dist/config/coverage-last.json"
COV_RECORD="${LAZYSITE_COVER_RECORD:-$COV_RECORD}"
if grep -q '^coverage: not run' "$COV_LOG"; then
    COV_MODE="${COV_NOT_RUN:-not run}"
    COV_FROM="none"
elif grep -q '^coverage: SKIPPED' "$COV_LOG"; then
    COV_MODE=reused
    COV_FROM=$(coverage_origin "$COV_RECORD")
    echo "==> coverage REUSED, not re-measured: the pass at $COV_FROM"
else
    COV_MODE=measured
    COV_FROM="sha=$TARGET_SHA version=$VERSION (this gate)"
    if [ -f "$COV_RECORD" ]; then
        coverage_store "$COV_RECORD" "$COV_STORE" "$TARGET_SHA" "$VERSION" "$COV_DIGEST" \
            || echo "release.sh: WARNING - the coverage pass was not kept for reuse" >&2
    fi
fi
if [ -f "$COV_RECORD" ]; then
    # Beside the receipt, never into a working tree: build commits it into the
    # release commit from here.
    cp "$COV_RECORD" "$RECEIPT_DIR/coverage-last.json"
fi


fi    # gate

# --- build the release manifest ---
# release-manifest.json is generated, not tracked (SM065), so the fresh
# clone has none. Build it from the staged tree before the SBOM gate
# (which reads it) and the tarball (which ships it).

echo "==> build-manifest.pl (channel: $CHANNEL${SECURITY_CRITICAL[0]:+, security-critical})"
if ! perl "$STAGE/tools/build-manifest.pl" \
        --staged  "$STAGE" \
        --out     "$STAGE/release-manifest.json" \
        --version "$VERSION" \
        --channel "$CHANNEL" \
        --commit      "$TARGET_SHA" \
        --gate-files  "$GATE_FILES" \
        --gate-tests  "$GATE_TESTS" \
        "${SECURITY_CRITICAL[@]}" ; then
    abort_build "manifest build failed; not releasing."
fi

# --- SBOM strictness gate ---

echo "==> manifest-to-sbom.pl --strict"
if ! perl "$STAGE/tools/manifest-to-sbom.pl" --strict \
        --manifest "$STAGE/release-manifest.json" \
        --deps     "$STAGE/dist/config/sbom-deps.json" \
        --out      "$STAGE/sbom.json" \
        --version  "$VERSION" \
        --staged   "$STAGE" ; then
    abort_build "SBOM strictness check failed; not releasing."
fi

# --- man pages (generated artefact; the tarball must ship them - review D7) ---

echo "==> Generating man pages"
if ! perl "$STAGE/tools/gen-manpages.pl" "$STAGE/man/man1"; then
    abort_build "man-page generation failed; not releasing."
fi
MAN_ADD=()
for m in "$STAGE"/man/man1/*.1; do
    [ -f "$m" ] || continue
    # --add-file stores only the BASENAME; an interleaved --prefix places
    # each page under man/man1/ (restored to the plain prefix afterwards).
    MAN_ADD+=("--prefix=lazysite-$VERSION/man/man1/" "--add-file=man/man1/$(basename "$m")")
done
# SM561: TEST FIRST, THEN APPEND. The trailing --prefix used to be added
# before this test, so the array was never empty and a generator that
# produced nothing shipped a package with no manual pages.
if [ "${#MAN_ADD[@]}" -eq 0 ]; then
    abort_build "gen-manpages.pl produced no pages; not releasing."
fi
MAN_ADD+=("--prefix=lazysite-$VERSION/")


if [ "$MODE" = gate ]; then
# THE RECEIPT, written last: it exists only when every gate step passed - the
# suite, the bench, the coverage run AND the manifest, SBOM and man-page checks
# above, which are cheap but can still refuse a release. The 0.15.2 build was
# refused by the SBOM check (Net::DNS undeclared) after the gate had passed,
# because those checks ran only in the build: the person running it found out,
# not the agent running the gate. The logs go beside the receipt so a warning
# in any of them can be read after the stage is gone.
#
# SM971: it names the release material the gate tested - the generator's digest
# (build refuses a different one) and the stage commit that held its output.
cp "$GATE_OUT" "$RECEIPT_DIR/suite.txt"
cp "$COV_LOG" "$RECEIPT_DIR/coverage.txt"
[ -f "$LAZYSITE_COVER_SUITE_LOG" ] && cp "$LAZYSITE_COVER_SUITE_LOG" "$RECEIPT_DIR/coverage-suite.txt"
git -C "$STAGE" show --stat --format='%H %s' "$MATERIAL_SHA" > "$RECEIPT_DIR/material.txt"
{
    echo "sha=$TARGET_SHA"
    echo "tree=$SUITE_TREE"
    echo "version=$VERSION"
    echo "channel=$CHANNEL"
    echo "files=$GATE_FILES"
    echo "tests=$GATE_TESTS"
    echo "result=pass"
    echo "suite=$SUITE_LINE"
    echo "suite_from=$SUITE_FROM"
    [ -z "$SUITE_RERUN" ] || echo "suite_rerun=$SUITE_RERUN"
    [ -z "${SUITE_WHEN:-}" ] || echo "suite_passed_at=$SUITE_WHEN"
    [ -z "$SUITE_BASE_FIELD" ] || echo "suite_base=$SUITE_BASE_FIELD"
    echo "coverage=$COV_MODE"
    echo "coverage_from=$COV_FROM"
    echo "material_tool=$MATERIAL_TOOL"
    echo "material_commit=$MATERIAL_SHA"
    echo "material_date=$REL_DATE"
    echo "finished=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "host=$(hostname)"
} > "$RECEIPT"
echo "==> Gate receipt: $RECEIPT"
echo "==> Gate passed for $TARGET_SHA ($VERSION, $CHANNEL); coverage $COV_MODE."
echo "==> When the cut is called: tools/release.sh build $VERSION --notes FILE"
exit 0
fi

# --- build tarball ---

DIST_DIR="$STAGE/dist"
TARBALL="$DIST_DIR/lazysite-$VERSION.tar.gz"

mkdir -p "$DIST_DIR"

# Use git archive against the release commit. This captures the COMMIT
# state exactly - staging dir edits (if any) don't leak in.
echo "==> Building tarball $TARBALL"
# release-manifest.json + sbom.json are generated (untracked, SM065), so
# git archive would omit them; --add-file injects them at the tarball
# root (after --prefix, so they land under lazysite-VERSION/). The
# installer reads release-manifest.json from there.
git -C "$STAGE" archive --format=tar.gz \
    --prefix="lazysite-$VERSION/" \
    --add-file=release-manifest.json \
    --add-file=sbom.json \
    "${MAN_ADD[@]}" \
    -o "$TARBALL" "$RELEASE_SHA"

SHA256=$(sha256sum "$TARBALL" | awk '{print $1}')
printf "%s  lazysite-%s.tar.gz\n" "$SHA256" "$VERSION" > "$TARBALL.sha256"

echo "==> Tarball sha256: $SHA256"

# --- packages -----------------------------------------------------------------
#
# SM372: the .deb set is built HERE, from the same staging clone as the tarball,
# because remembering to build it separately did not work: packages exist for
# every release up to 0.10.8 and then stop. 0.10.9 through 0.10.13 have none,
# and nobody noticed for five releases - which is what a manual step attached to
# a process that already succeeds without it always does.
#
# THE VERSION IS STAMPED, NOT READ. dpkg takes it from debian/changelog, and
# that file sat at 0.10.8-1 while the tree moved on - so building it by hand
# today would have produced a package labelled 0.10.8 from 0.10.13 source. A
# package whose version contradicts its contents is worse than a missing one:
# apt will decline to upgrade to it, and an operator reading `dpkg -l` is told
# something false about what is installed.
#
# So the entry is generated in the STAGE, from $VERSION, and the repo's own
# debian/changelog is left alone. That makes the mislabelling IMPOSSIBLE rather
# than merely detectable, and it means the package version cannot disagree with
# the tag by construction. The existing changelog is kept as the entry's tail,
# so `dpkg -c` still shows the history.
#
# BEFORE THE TAG, deliberately. A failure here aborts a release that has not yet
# burned a version - and burned versions are never reused (SM064).
if [ "${LAZYSITE_SKIP_DEB:-0}" = 1 ]; then
    echo "==> Skipping .deb build (LAZYSITE_SKIP_DEB=1)"
elif ! command -v dpkg-buildpackage >/dev/null; then
    echo "release.sh: dpkg-buildpackage not installed, and the .deb set is part" >&2
    echo "release.sh: of a release. Install dpkg-dev + debhelper, or pass" >&2
    echo "release.sh: LAZYSITE_SKIP_DEB=1 to cut a tarball-only release and say" >&2
    echo "release.sh: so out loud." >&2
    exit 1
else
    echo "==> Stamping debian/changelog at $VERSION-1"
    DEB_ENTRY="$STAGE/.deb-changelog"
    {
        printf 'lazysite (%s-1) unstable; urgency=medium

' "$VERSION"
        printf '  * %s release %s. See CHANGELOG.md in the payload for the
' \
            "$CHANNEL" "$VERSION"
        printf '    full entry; this file is generated at release time so the
'
        printf '    package version cannot disagree with the tag.

'
        printf ' -- lazysite release <releases@lazysite.io>  %s

' \
            "$(date -R)"
        cat "$STAGE/debian/changelog"
    } > "$DEB_ENTRY"
    mv "$DEB_ENTRY" "$STAGE/debian/changelog"

    echo "==> build-deb.sh"
    if ! ( cd "$STAGE" && PACKAGES_DIR="$DIST_DIR" BUILD_AREA="$STAGE_BASE" \
            bash "$STAGE/tools/build-deb.sh" ); then
        echo "release.sh: .deb build FAILED - no tag was created." >&2
        exit 1
    fi

    # POSITIVE CHECK. A build that produced nothing, or produced packages under
    # the old version, must not read as success - which is the failure this
    # whole release line keeps finding. Every package named in debian/control
    # has to be present AT THIS VERSION.
    missing=
    for pkg in $(awk '/^Package:/ {print $2}' "$STAGE/debian/control"); do
        [ -f "$DIST_DIR/${pkg}_${VERSION}-1_all.deb" ] || missing="$missing $pkg"
    done
    if [ -n "$missing" ]; then
        echo "release.sh: the .deb build reported success and did not produce:" >&2
        echo "release.sh:  $missing" >&2
        echo "release.sh: at version $VERSION. No tag was created." >&2
        exit 1
    fi
    echo "==> Packages built at $VERSION-1:"
    for pkg in $(awk '/^Package:/ {print $2}' "$STAGE/debian/control"); do
        printf '    %s_%s-1_all.deb  %s\n' "$pkg" "$VERSION" \
            "$(sha256sum "$DIST_DIR/${pkg}_${VERSION}-1_all.deb" | awk '{print $1}')"
    done

    # --- SM887 D2: the claude.ai skill zip, WITH THE ENGINE INSIDE IT ---------
    #
    # Built here rather than beside the tarball because it needs the .deb that
    # was just produced: the whole design is that the skill CARRIES the engine,
    # so nothing is fetched from a host this project owns. An editor's network
    # allowlist is theirs, not ours, and a skill that reached lazysite.io would
    # work for the person who specified it and fail for everyone else.
    #
    # ONE DEB, NOT TWO. The filing said common + nginx; nginx ships vhost
    # templates and a vhost-writing command, and the container has no web
    # server to wire them into. It would be weight with no use.
    #
    # The version is in the FILENAME rather than only inside, because the one
    # thing an editor has to be able to see is whether the skill they uploaded
    # is older than their site.
    SKILL_SRC="$STAGE/skills/claude-ai/lazysite"
    if [ -d "$SKILL_SRC" ] && command -v zip >/dev/null 2>&1; then
        SKILL_STAGE="$STAGE/.skill-zip/lazysite"
        rm -rf "$STAGE/.skill-zip"
        mkdir -p "$SKILL_STAGE"
        cp -a "$SKILL_SRC"/. "$SKILL_STAGE/"
        cp "$DIST_DIR/lazysite-common_${VERSION}-1_all.deb" "$SKILL_STAGE/"
        ( cd "$STAGE/.skill-zip" && zip -qr "$DIST_DIR/lazysite-skill-$VERSION.zip" lazysite )
        if [ -f "$DIST_DIR/lazysite-skill-$VERSION.zip" ]; then
            printf '    lazysite-skill-%s.zip  %s\n' "$VERSION" \
                "$(sha256sum "$DIST_DIR/lazysite-skill-$VERSION.zip" | awk '{print $1}')"
        else
            echo "release.sh: the skill zip was not produced - the release is" >&2
            echo "release.sh: incomplete for claude.ai editors. No tag created." >&2
            exit 1
        fi
    elif [ -d "$SKILL_SRC" ]; then
        # NAMED, not skipped silently. An editor whose release has no skill zip
        # has no way to tell that from a release that never had one.
        echo "release.sh: zip(1) is not installed, so lazysite-skill-$VERSION.zip" >&2
        echo "release.sh: was NOT built. Install zip and re-cut, or ship without" >&2
        echo "release.sh: the claude.ai skill deliberately." >&2
        exit 1
    fi
fi

# --- a stable cut: download/ holds the new stable set -------------------------
#
# download/ is the current STABLE release, tracked so it can be downloaded
# without a build (lint 113), and export-ignored so no tarball carries it. It can
# only be filled once the packages exist, so it is a second commit on top of the
# release commit, touching download/ and nothing else; the tag stays on the
# release commit. Lint 113, held back from the release commit, runs here.
NEW_TIP="$RELEASE_SHA"
if [ "$CHANNEL" = stable ]; then
    DL="$STAGE/download"
    OLD_DL=$(find "$DL" -maxdepth 1 -name 'lazysite-*.tar.gz' 2>/dev/null \
        | sed -n 's|.*/lazysite-\([0-9][0-9.]*[0-9]\)\.tar\.gz$|\1|p' | head -1)
    mkdir -p "$DL"
    find "$DL" -maxdepth 1 -type f ! -name README.md -delete
    cp "$TARBALL" "$TARBALL.sha256" "$DL/"
    for deb in "$DIST_DIR"/*_"$VERSION"-1_all.deb "$DIST_DIR/lazysite-skill-$VERSION.zip"; do
        [ -f "$deb" ] && cp "$deb" "$DL/"
    done
    if [ -n "$OLD_DL" ] && [ -f "$DL/README.md" ]; then
        sed -i "s/$(printf '%s' "$OLD_DL" | sed 's/\./\\./g')/$VERSION/g" "$DL/README.md"
    fi
    {
        printf 'download/: the %s stable set\n\n' "$VERSION"
        printf 'The tarball, its checksum, the packages and the claude.ai skill built from\n'
        printf 'the %s release commit %s, replacing %s.\n\n' "$VERSION" "${RELEASE_SHA:0:12}" "${OLD_DL:-nothing}"
        printf '%s\n' "$TRAILERS"
    } > "${STAGE}-download-commit.txt"
    git -C "$STAGE" add -A download
    git -C "$STAGE" commit --quiet -F "${STAGE}-download-commit.txt"
    NEW_TIP=$(git -C "$STAGE" rev-parse HEAD)
    OUTSIDE=$(outside_of "$RELEASE_SHA" "$NEW_TIP" "download/")
    if [ -n "$OUTSIDE" ]; then
        abort_build "the download commit touches more than download/: $(printf '%s ' $OUTSIDE)" \
            "$BASE_NAME is unchanged; nothing was tagged."
    fi
    if ! ( cd "$STAGE" && detached prove -l t/lint/113-*.t > "${STAGE}-download-lint.txt" 2>&1 ); then
        cat "${STAGE}-download-lint.txt" >&2
        abort_build "lint 113 refused the download set; $BASE_NAME is unchanged; nothing was tagged."
    fi
    echo "==> download/ commit $NEW_TIP (the $VERSION stable set)"
fi

# --- tag the release commit, then move the base (main, or the --ref branch) to it ------------------------------
#
# The LAST step, after every check and every package: until here the base and the
# tags are exactly as they were, whatever failed. The tag goes first because a
# local tag is free to remove; if the base cannot move, it is removed again.
#
# The base moves by fast-forward only (SM1475: with --ref it is the patch branch,
# and local main is never touched). Where a worktree has it checked out (the
# developer's, after a handoff), that worktree moves with it - it was checked
# clean before anything started; elsewhere the ref moves, and only if it still
# names the commit this build started from.
ANNOT_FILE="${STAGE}-annotation.txt"
perl "$STAGE/tools/release-material.pl" --notes "$NOTES_FILE" --print annotation > "$ANNOT_FILE"

land_base() {
    if [ "$(git -C "$ORIGIN" rev-parse "refs/heads/$BASE_NAME")" != "$BASE_SHA" ]; then
        echo "release.sh: $BASE_NAME moved while this build ran" >&2
        return 1
    fi
    if [ -n "$BASE_WT" ]; then
        git -C "$BASE_WT" merge --ff-only --quiet "$NEW_TIP"
    else
        git -C "$ORIGIN" update-ref "refs/heads/$BASE_NAME" "$NEW_TIP" "$BASE_SHA"
    fi
}

echo "==> Tagging $TAG on the release commit $RELEASE_SHA"
git -C "$ORIGIN" tag -a "$TAG" -F "$ANNOT_FILE" "$RELEASE_SHA"
if ! land_base; then
    git -C "$ORIGIN" tag -d "$TAG" >/dev/null
    abort_build "$BASE_NAME could not be moved to $NEW_TIP; the tag was removed again" \
        "and $BASE_NAME is still $BASE_SHA."
fi
echo "==> $BASE_NAME is now $NEW_TIP (was $BASE_SHA)"

# --- final artefact copy ---

# Copy the tarball + sha out of staging so the operator has it
# locally after the staging dir is cleaned up.
#
# Q16e (ruled 2026-10-11, "queue the dist fix"): INTO THE MAIN CHECKOUT'S dist/,
# wherever this script runs from - STATE_ROOT, where the receipts are (Q14b).
# It was $ORIGIN/dist: a build run from a git worktree left the tarball, debs
# and skill zip in that worktree, the deploy monitor (which watches the main
# checkout's dist/) never saw them, and 0.15.3 and 0.15.4 were copied across by
# hand. t/tools/104.
FINAL_DIST="$STATE_ROOT/dist"
mkdir -p "$FINAL_DIST"
cp "$TARBALL" "$FINAL_DIST/"
cp "$TARBALL.sha256" "$FINAL_DIST/"

# SM372: and the packages, which were built into $DIST_DIR inside the stage and
# would otherwise be deleted with it two lines below.
for deb in "$DIST_DIR"/*_"$VERSION"-1_all.deb; do
    [ -f "$deb" ] && cp "$deb" "$FINAL_DIST/"
done

# SM887 D2: and the claude.ai skill zip, for the same reason - it is built
# inside the stage and would go with it.
[ -f "$DIST_DIR/lazysite-skill-$VERSION.zip" ] \
    && cp "$DIST_DIR/lazysite-skill-$VERSION.zip" "$FINAL_DIST/"

# --- cleanup ---

# SM895 G3: --keep-stage means "even on success"; a failed stage is kept by the
# trap regardless, and the next run removes it (prune_dead_stages).
if [ "$KEEP_STAGE" != 1 ]; then
    git -C "$ORIGIN" worktree remove --force "$STAGE" 2>/dev/null || rm -rf "$STAGE"
    git -C "$ORIGIN" worktree prune 2>/dev/null || true
fi

echo ""
echo "==> Built $TAG"
printf "    release commit: %s (on %s)\n" "$RELEASE_SHA" "$BASE_NAME"
printf "    gated commit:   %s\n" "$TARGET_SHA"
printf "    %-15s %s\n" "$BASE_NAME:" "$NEW_TIP"
printf "    tag:            %s (LOCAL)\n" "$TAG"
printf "    tarball:        %s\n" "$FINAL_DIST/lazysite-$VERSION.tar.gz"
printf "    sha256:         %s\n" "$SHA256"
for deb in "$FINAL_DIST"/*_"$VERSION"-1_all.deb; do
    [ -f "$deb" ] && printf "    package:        %s\n" "$(basename "$deb")"
done
[ -f "$FINAL_DIST/lazysite-skill-$VERSION.zip" ] \
    && printf "    skill:          lazysite-skill-%s.zip (claude.ai, carries the deb)\n" "$VERSION"
printf "    gate:           %s files, %s tests\n" "$GATE_FILES" "$GATE_TESTS"
echo ""
if [ -n "$REF_BRANCH" ]; then
    # SM1475: the release commit is on the patch branch; main does not have it yet.
    # Real branch, path and SHAs, so the line can be run as printed.
    MAIN_NOW=$(git -C "$ORIGIN" rev-parse refs/heads/main)
    LAND_BRANCH="claude/land-$TAG"
    LAND_WT="$STATE_ROOT/tmp/wt-land-$TAG"
    echo "==> $TAG is on $BASE_NAME, not on main (main is still $MAIN_NOW)."
    echo "==> The developer agent makes a branch from main that merges $BASE_NAME's new tip,"
    echo "==> and the release manager lands it on main by fast-forward:"
    echo "    git -C $ORIGIN worktree add -b $LAND_BRANCH $LAND_WT $MAIN_NOW"
    echo "    git -C $LAND_WT merge --no-edit $NEW_TIP"
    echo "==> Then the release manager's step - pushes main and $TAG together"
    echo "==> (publish refuses until $TAG is on main):"
    echo "    tools/release.sh publish $VERSION"
else
    echo "==> The release manager's step - pushes main and $TAG together:"
    echo "    tools/release.sh publish $VERSION"
fi
