#!/usr/bin/env bash
# tools/coverage-parts.sh - coverage in parts (SM1083): the driver tools/coverage.sh
# hands over to when the tree has a group map.
#
#   tools/coverage.sh --check            # what the gate runs: every group matched or measured
#   tools/coverage.sh --check --all      # measure every group, matched or not
#   tools/coverage.sh --groups           # list the groups and their state, run nothing
#   tools/coverage.sh --group G --check  # one group, as the driver would run it
#
# Each group (tools/coverage-groups.pl --list) has its own inputs digest, its
# own cover DB (cover_db-GROUP), its own floor lines and its own recorded pass:
# $STORE/GROUP/DIGEST.json, STORE being tmp/release-gate/coverage-passes under
# the main checkout ($LAZYSITE_COVER_STORE or --store DIR overrides). A group
# whose digest matches a recorded pass is REUSED and not run; the others are
# measured, each by tools/coverage.sh in group mode (LAZYSITE_COVER_GROUP),
# which knows which tests to run, which files to floor-check and what to record.
# A group with no floor-checked file has nothing to measure and is so marked.
#
# SM1230 FITS AROUND THE NIGHT. Run alone (not inside the gate) the whole run
# re-executes itself under `nice -n 19 ionice -c3` with LAZYSITE_COVER_JOBS
# defaulting to 2 (set it to override): longer, gentler, other agents' work
# first. There is no time limit: a run still going when the next one starts or
# the morning's work begins carries on. Each group's pass is recorded the moment
# it ends, so a later run reuses the finished groups and measures only the rest.
# ONE RUN AT A TIME: a second start while one runs exits 2 at once (it does not
# queue) naming the holder; the lock is $STORE/.run.lock. Swap in use does not
# refuse the run (tools/preflight.sh); too little MemAvailable still does.
#
# One guard and one lock for the whole run (tools/preflight.sh HEAVY, the heavy
# lock), taken here unless the gate already holds them (LAZYSITE_HEAVY_HELD=1).
# Exit 3 from the guard is "not now" - a skip, not a failure.
#
# SM1449 R3: CHEAPEST FIRST. A measured group's wall time is stamped into its pass
# record ("seconds"); the groups run in the order of the last recorded time of each,
# shortest first, and a group never timed runs after the timed ones, in map order
# (tools/coverage-groups.pl --state gives the order). A stopped run has then
# recorded the cheap groups before it reached the long one.
#
# Markers release.sh reads, as coverage.sh printed them for the whole suite:
#   "coverage: SKIPPED - every group matched a recorded pass"   -> reused
#   "COVERAGE BELOW FLOOR" / "coverage: KILLED (memory/signal)" -> as before
# A combined record (digest of every group's digest) goes to
# $LAZYSITE_COVER_RECORD or dist/config/coverage-last.json, so a receipt still
# carries one record and build still commits it.
# EXIT CODES (also tools/coverage.sh --help and docs/development.md):
#   0 every group matched or measured, no floored file below its floor
#   1 a floored file is below its floor ("COVERAGE BELOW FLOOR")
#   2 a bad argument
#   3 "not now" (the host guard, a skip), or a group's suite did not pass under instrumentation
#   4 no groups, no record left, or the report step failed
#   5 REFUSED: another driver run holds the run lock, or coverage.sh finds its coverage lock held or cover_db
#     still being written, or the heavy-lock file cannot be opened (a held heavy lock is waited for, not refused)
#   6 killed (memory/signal)
# A group with no floored file (SM1606) is measured and reported, and never fails on its number. If its
# instrumented suite does not finish it is reported "NOT MEASURED" with no numbers recorded, the run goes on,
# and the exit reflects the floored groups and refusals (5) and kills (6) only.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
. "$ROOT/tools/heavy-lock.sh"

ALL=0
LIST=0
ONE=""
STORE="${LAZYSITE_COVER_STORE:-}"
CHECK=0
# SM1605: the arguments as given, kept before the loop shifts them off, so the re-run
# under nice below receives them.
ORIG_ARGS=("$@")
while [ $# -gt 0 ]; do
    case "$1" in
        --all) ALL=1 ;;
        --groups) LIST=1 ;;
        --check) CHECK=1 ;;
        --group)
            [ $# -ge 2 ] || { echo "coverage-parts: --group needs a group name (see tools/coverage.sh --help)" >&2; exit 2; }
            ONE="$2"
            shift
            ;;
        --store)
            [ $# -ge 2 ] || { echo "coverage-parts: --store needs a directory (see tools/coverage.sh --help)" >&2; exit 2; }
            STORE="$2"
            shift
            ;;
        *)
            echo "coverage-parts: unknown argument '$1' (see tools/coverage.sh --help)" >&2
            exit 2
            ;;
    esac
    shift
done
if [ -z "$STORE" ]; then
    COMMON=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || COMMON="$ROOT/.git"
    STORE="$(dirname "$COMMON")/tmp/release-gate/coverage-passes"
fi
mkdir -p "$STORE"
GROUPS_PL="$ROOT/tools/coverage-groups.pl"

if [ "$LIST" = 1 ]; then
    echo "coverage groups (store $STORE):"
    perl "$GROUPS_PL" --state "$STORE" | awk -F'\t' '{ printf "  %-10s %-14s %s  %s\n", $1, $3, substr($2,1,12), $4 }'
    exit 0
fi

if [ "${LAZYSITE_HEAVY_HELD:-}" != 1 ]; then
    if [ "${LAZYSITE_COVER_NICED:-}" != 1 ]; then
        export LAZYSITE_COVER_NICED=1
        export LAZYSITE_COVER_JOBS="${LAZYSITE_COVER_JOBS:-2}"
        _gentle=""
        command -v nice >/dev/null 2>&1 && _gentle="nice -n 19"
        command -v ionice >/dev/null 2>&1 && _gentle="$_gentle ionice -c3"
        # shellcheck disable=SC2086
        [ -n "$_gentle" ] && exec $_gentle bash "$0" ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"}
    fi
    exec 8>>"$STORE/.run.lock"
    if ! flock -n 8; then
        echo "coverage: another coverage run is in progress ($STORE/.run.lock: $(cat "$STORE/.run.lock.holder" 2>/dev/null || echo unknown)); refusing a second run." >&2
        exit 5
    fi
    printf 'pid %s, since %s\n' "$$" "$(date '+%F %T')" >"$STORE/.run.lock.holder"
    heavy_lock "$ROOT" "coverage.sh" wait || exit 5
    PF_RC=0
    PF_MSG=$(bash "$ROOT/tools/preflight.sh" HEAVY) || PF_RC=$?
    if [ "$PF_RC" -eq 3 ]; then
        echo "coverage: SKIPPED (not now) - $PF_MSG" >&2
        exit 3
    fi
fi

MEASURED=0
TIMES=""
REUSED=0
NOTHING=0
NOTHING_MEASURED=""
NOTHING_UNMEASURED=""
FAIL=""
RC=0
SCRATCH="${TMPDIR:-/tmp}/coverage-parts-$$"
mkdir -p "$SCRATCH"
trap 'rm -rf "$SCRATCH"' EXIT

while IFS="$(printf '\t')" read -r name digest state note; do
    [ -n "$ONE" ] && [ "$name" != "$ONE" ] && continue
    UNFILE=""
    case "$state" in
        nothing-gated)
            # SM1606: no floored file, so nothing can fail - but the group is still measured and its
            # numbers reported, so a floor can be set from a gate run. A recorded pass is reused.
            NOTHING=$((NOTHING + 1))
            perl "$GROUPS_PL" --tests "$name" >"$SCRATCH/$name.tests"
            if [ ! -s "$SCRATCH/$name.tests" ]; then
                echo "coverage: group $name: nothing gated ($note); no tests selected for it, so not measured"
                continue
            fi
            if [ "$ALL" != 1 ] && grep -q '"result"[[:space:]]*:[[:space:]]*"pass"' "$STORE/$name/$digest.json" 2>/dev/null; then
                NUMS=$(perl -MJSON::PP -e 'local $/; open my $f, "<", $ARGV[0] or exit; my $j = eval { JSON::PP->new->decode(<$f>) } or exit; print $j->{unfloored} // ""' "$STORE/$name/$digest.json" 2>/dev/null)
                echo "coverage: group $name: nothing gated, REUSED - digest ${digest:0:12} matched a recorded pass; numbers as recorded: $NUMS"
                REUSED=$((REUSED + 1))
                continue
            fi
            echo "coverage: group $name: nothing gated - MEASURING and reporting it, with no floor to fail ($note)"
            perl "$GROUPS_PL" --code "$name" >"$SCRATCH/$name.code"
            UNFILE="$SCRATCH/$name.code"
            ;;
        pass)
            if [ "$ALL" != 1 ]; then
                echo "coverage: group $name: REUSED - digest ${digest:0:12} matched a recorded pass ($note)"
                REUSED=$((REUSED + 1))
                continue
            fi
            ;;
    esac
    [ -z "$UNFILE" ] && echo "coverage: group $name: MEASURING - digest ${digest:0:12} ($note)"
    G0=$(date +%s)
    G0=$(date +%s)
    perl "$GROUPS_PL" --tests "$name" >"$SCRATCH/$name.tests"
    perl "$GROUPS_PL" --files "$name" >"$SCRATCH/$name.files"
    perl "$GROUPS_PL" --floor "$name" >"$SCRATCH/$name.floor"
    if [ ! -s "$SCRATCH/$name.tests" ]; then
        echo "coverage: group $name: NO TESTS SELECTED for its files - the area map names none; gate failure." >&2
        FAIL="$name"
        RC=1
        break
    fi
    mkdir -p "$STORE/$name"
    GRC=0
    LAZYSITE_COVER_GROUP="$name" \
        LAZYSITE_COVER_DB="$ROOT/cover_db-$name" \
        LAZYSITE_COVER_RECORD="$STORE/$name/$digest.json" \
        LAZYSITE_COVER_TESTS="$SCRATCH/$name.tests" \
        LAZYSITE_COVER_FILES="$SCRATCH/$name.files" \
        LAZYSITE_COVER_FLOOR_FILE="$SCRATCH/$name.floor" \
        LAZYSITE_COVER_UNFLOORED="$UNFILE" \
        LAZYSITE_COVER_SUITE_LOG="${LAZYSITE_COVER_SUITE_LOG:-$ROOT/cover_db}-$name-suite.log" \
        LAZYSITE_COVER_FORCE=1 LAZYSITE_HEAVY_HELD=1 \
        bash "${LAZYSITE_COVER_RUNNER:-$ROOT/tools/coverage.sh}" --check 8>&- || GRC=$?
    # SM1606: a group with no floor cannot stop the run or fail it on a suite that did not finish: it is
    # reported NOT MEASURED, no numbers are recorded, and the run goes on. A refusal (5) or a kill (6) is the
    # host's and still stops it.
    if [ "$GRC" -ne 0 ] && [ -n "$UNFILE" ] && [ "$GRC" -ne 5 ] && [ "$GRC" -ne 6 ]; then
        echo "coverage: group $name: NOT MEASURED (suite did not finish, exit $GRC); nothing gated, so the run goes on and no numbers are recorded" >&2
        rm -f "$STORE/$name/$digest.json"
        NOTHING_UNMEASURED="${NOTHING_UNMEASURED:+$NOTHING_UNMEASURED, }$name (exit $GRC)"
        continue
    fi
    if [ "$GRC" -ne 0 ]; then
        echo "coverage: group $name: FAILED (coverage.sh exit $GRC); no pass recorded for ${digest:0:12}" >&2
        FAIL="$name"
        RC=$GRC
        break
    fi
    if [ ! -f "$STORE/$name/$digest.json" ] && [ -n "$UNFILE" ]; then
        echo "coverage: group $name: NOT MEASURED (left no record); nothing gated, so the run goes on" >&2
        NOTHING_UNMEASURED="${NOTHING_UNMEASURED:+$NOTHING_UNMEASURED, }$name (no record)"
        continue
    fi
    if [ ! -f "$STORE/$name/$digest.json" ]; then
        echo "coverage: group $name: passed but left no record at $STORE/$name/$digest.json" >&2
        FAIL="$name"
        RC=4
        break
    fi
    GSECS=$(( $(date +%s) - G0 ))
    # SM1449 R3: the time is kept in the record; the next run starts the cheapest group first.
    perl "$GROUPS_PL" --stamp "$STORE/$name/$digest.json" "$GSECS" \
        || echo "coverage: group $name: WARNING - its time was not recorded; it runs in map order next time" >&2
    echo "coverage: group $name: PASSED and recorded (${GSECS}s)"
    # SM1449 R2: a group that takes over an hour is split. Say so; the split is one number
    # in %SPLIT of tools/coverage-groups.pl (more parts for a group already split).
    if [ "$GSECS" -gt "${LAZYSITE_COVER_LONG:-3600}" ]; then
        echo "coverage: group $name: took ${GSECS}s, over an hour - split it (or give it more parts) in %SPLIT of tools/coverage-groups.pl (SM1449 R2)" >&2
    fi
    MEASURED=$((MEASURED + 1))
    [ -n "$UNFILE" ] && NOTHING_MEASURED="${NOTHING_MEASURED:+$NOTHING_MEASURED, }$name"
    TIMES="${TIMES:+$TIMES, }$name ${GSECS}s"
done < <(perl "$GROUPS_PL" --state "$STORE")

# NO GROUPS IS NOT A PASS. A group map that fails to run (a syntax error, a
# missing dependency) read as "every group matched" the first time it was
# tried, in a test. Absence refuses, here as everywhere in this gate.
if [ -z "$FAIL" ] && [ $((MEASURED + REUSED + NOTHING)) -eq 0 ]; then
    echo "coverage: the group map ($GROUPS_PL --state) gave NO GROUPS - not a pass:" >&2
    perl "$GROUPS_PL" --state "$STORE" 2>&1 | head -5 >&2
    exit 4
fi

if [ -n "$FAIL" ]; then
    [ -n "$TIMES" ] && TIMES=" ($TIMES)"
    [ -n "$NOTHING_UNMEASURED" ] && echo "coverage: nothing-gated groups NOT MEASURED (their suite did not finish): $NOTHING_UNMEASURED" >&2
    echo "coverage: GROUPS: $MEASURED measured$TIMES, $REUSED reused, $NOTHING nothing gated; STOPPED at $FAIL after $(( $(date +%s) - ${G0:-$(date +%s)} ))s" >&2
    exit "$RC"
fi
[ -n "$TIMES" ] && TIMES=" ($TIMES)"
echo "coverage: GROUPS: $MEASURED measured$TIMES, $REUSED reused, $NOTHING nothing gated"
[ -n "$NOTHING_MEASURED" ] && echo "coverage: nothing-gated groups measured and reported, no floor (their numbers are above): $NOTHING_MEASURED"
[ -n "$NOTHING_UNMEASURED" ] && echo "coverage: nothing-gated groups NOT MEASURED (their suite did not finish; no numbers, no floor to fail): $NOTHING_UNMEASURED" >&2
[ -n "$ONE" ] && exit 0
if [ "$MEASURED" -eq 0 ] && [ -z "$NOTHING_UNMEASURED" ]; then
    echo "coverage: SKIPPED - every group matched a recorded pass" >&2
fi
echo "coverage: all measured production CGIs and their parts at or above their floors (every group matched or measured)"

# The combined record, for the receipt.
ALLD=$(perl "$GROUPS_PL" --digest all | awk '{print $1}')
RECORD="${LAZYSITE_COVER_RECORD:-$ROOT/dist/config/coverage-last.json}"
mkdir -p "$(dirname "$RECORD")"
{
    printf '{\n  "inputs_digest": "%s",\n  "result": "pass",\n  "groups": {' "$ALLD"
    sep=""
    while IFS="$(printf '\t')" read -r name digest state note; do
        printf '%s\n    "%s": { "digest": "%s", "state": "%s" }' "$sep" "$name" "$digest" "$state"
        sep=","
    done < <(perl "$GROUPS_PL" --state "$STORE")
    printf '\n  },\n  "measured": %s,\n  "reused": %s,\n  "host": "%s",\n  "captured": "%s"\n}\n' \
        "$MEASURED" "$REUSED" "$(hostname)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} >"$RECORD"
exit 0
