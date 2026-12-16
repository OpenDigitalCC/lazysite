#!/bin/bash
# tools/test-file-limit.sh - run ONE test file under a time limit (n984).
#
# This is what every suite runner hands to `prove --exec` (tools/heavy-lock.sh sets
# HEAVY_PROVE_EXEC; tools/heavy-run.sh adds it to a `prove` it is given). prove calls it as
#
#   tools/test-file-limit.sh [-Ilib ...] t/some/file.t
#
# On 18 November 2025 one hung test file cost a whole night, because the only limit was the
# whole run's. Now each file has its own:
#
#   LAZYSITE_TEST_FILE_LIMIT  seconds one file may run. Default 900; 3600 under Devel::Cover,
#                             whose instrumented children run several times slower. A value
#                             that is not a positive whole number is refused (exit 2).
#
# A file that runs past it is killed with every process it started (timeout signals the whole
# group; a child that ignores TERM gets KILL 30 s later) and is reported as a FAILED TEST that
# names the file - a `not ok` line in the TAP stream, and a line on stderr - so prove lists it
# in its summary and goes on with the rest of the run.
set -uo pipefail

LIMIT=${LAZYSITE_TEST_FILE_LIMIT:-}
if [ -z "$LIMIT" ]; then
    LIMIT=900
    case "${PERL5OPT:-} ${HARNESS_PERL_SWITCHES:-}" in
        *Devel::Cover*) LIMIT=3600 ;;
    esac
fi
case "$LIMIT" in
    '' | *[!0-9]* | 0)
        echo "test-file-limit: LAZYSITE_TEST_FILE_LIMIT must be a positive number of seconds, not '$LIMIT'" >&2
        exit 2
        ;;
esac

# prove puts the switches it was given (-I from -l) before the file; the file is the last word.
FILE=${!#}

# SM1549: THE MONTHLY TIER. The files named in t/tiers/monthly.list (LAZYSITE_MONTHLY_LIST names another
# list) are not run by the suite: a file there is reported as skipped (`1..0 # SKIP`, which prove counts as
# a pass and the test history records as skip). LAZYSITE_TIER=monthly turns it round: ONLY those files run
# and every other file is skipped; LAZYSITE_TIER=all runs everything (tools/coverage-per-file.sh does).
# This is the one place the suite's file list is trimmed, because every runner gives prove this wrapper.
TIER=${LAZYSITE_TIER:-}
if [ "$TIER" != all ]; then
    MLIST=${LAZYSITE_MONTHLY_LIST:-$PWD/t/tiers/monthly.list}
    REL=${FILE#"$PWD"/}
    REL=${REL#./}
    IN_LIST=no
    if [ -f "$MLIST" ] && grep -qxF -- "$REL" <(sed -e 's/[[:space:]]*#.*//' -e 's/[[:space:]]*$//' "$MLIST"); then
        IN_LIST=yes
    fi
    if [ "$TIER" = monthly ] && [ "$IN_LIST" = no ]; then
        echo "1..0 # SKIP not in the monthly tier"
        exit 0
    fi
    if [ "$TIER" != monthly ] && [ "$IN_LIST" = yes ]; then
        echo "1..0 # SKIP in the monthly tier (t/tiers/monthly.list)"
        exit 0
    fi
fi

# n1004: TIERS A GATE LEAVES TO THE NIGHTLY. LAZYSITE_SKIP_TIERS names tiers (tools/release.sh gate sets
# "soak packaging" on edge and beta); a file in t/tiers/NAME.list of one of them is reported as skipped.
# A name that is not lower-case letters, or a tier with no list, refuses (exit 2): a skip is never silent.
for _tier in ${LAZYSITE_SKIP_TIERS:-}; do
    case "$_tier" in
        *[!a-z]*)
            echo "test-file-limit: LAZYSITE_SKIP_TIERS names tiers in lower-case letters, not '$_tier'" >&2
            exit 2
            ;;
    esac
    _tl="$PWD/t/tiers/$_tier.list"
    if [ ! -f "$_tl" ]; then
        echo "test-file-limit: LAZYSITE_SKIP_TIERS names '$_tier', and $_tl is missing" >&2
        exit 2
    fi
    _rel=${FILE#"$PWD"/}
    _rel=${_rel#./}
    if grep -qxF -- "$_rel" <(sed -e 's/[[:space:]]*#.*//' -e 's/[[:space:]]*$//' "$_tl"); then
        echo "1..0 # SKIP in the $_tier tier (t/tiers/$_tier.list): the nightly runs it"
        exit 0
    fi
done
# n1006: the skip is for the files this wrapper is handed, never for the runs a test starts itself. A
# test that builds a tree and runs prove in it (919, 935, 165, ...) has no t/tiers there, and its
# inner wrapper would refuse; and a skip in its rig would change what the rig measures.
unset LAZYSITE_SKIP_TIERS

# With `--exec` prove does NOT hand over its own `-l` or `-I DIR` (it runs this program with the
# file name alone), so a test that relies on them for @INC would die with "Can't locate ..."
# (exit 2). Put back what they would have given, as absolute paths (a test may chdir):
#   -l   every runner passes it: lib/ of the directory prove runs in, which is this one.
#   -I   tools/heavy-run.sh turns a prove `-I DIR` into HARNESS_PERL_SWITCHES (absolute); a
#        runner that calls prove itself puts the dir there, as `-I/abs/dir`.
INC=()
if [ -d "$PWD/lib" ]; then
    INC=("-I$PWD/lib")
fi
# n999: AND ON PERL5LIB, as prove itself does. A switch reaches the test's own perl only; the
# programs a test starts (`qx($^X script)`, a CGI child) inherit PERL5LIB and nothing else. Without
# it t/unit/manager/582's on_save hook could not load Lazysite::Ext::OIDC in every 0.17.14 gate,
# while plain `prove -l` passed it on ai-dev.
P5=()
for _sw in ${INC[@]+"${INC[@]}"} ${HARNESS_PERL_SWITCHES:-}; do
    case "$_sw" in -I?*) P5+=("${_sw#-I}") ;; esac
done
if [ "${#P5[@]}" -gt 0 ]; then
    _p5=$(IFS=:; echo "${P5[*]}")
    export PERL5LIB="$_p5${PERL5LIB:+:$PERL5LIB}"
fi

# shellcheck disable=SC2086  # HARNESS_PERL_SWITCHES is a list of switches
timeout --kill-after=30 "$LIMIT" "${LAZYSITE_TEST_PERL:-perl}" ${INC[@]+"${INC[@]}"} ${HARNESS_PERL_SWITCHES:-} "$@"
rc=$?
if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
    printf '\nnot ok 9999 - %s timed out after %s s (LAZYSITE_TEST_FILE_LIMIT) and was killed\n' "$FILE" "$LIMIT"
    echo "test-file-limit: $FILE ran past its ${LIMIT} s limit and was killed (LAZYSITE_TEST_FILE_LIMIT overrides)" >&2
    exit 124
fi
exit "$rc"
