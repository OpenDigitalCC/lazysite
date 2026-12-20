#!/usr/bin/env perl
# SM1606: a coverage group with no floored file was passed over, so the gate measured nothing of
# the daemon, the warm-fork code, payments or the Odoo extension, and no floor could ever be set
# for them from a gate run. Now the driver measures such a group, the report names it with
# each file's numbers, and it cannot fail the run on a number; only a floored file can.
#
# Part A drives coverage-parts.sh with a stub coverage.sh. Part B drives the REAL coverage.sh with
# stand-in prove and cover, so the group-mode verdict is the shipped one. Nothing is instrumented.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use CoverageGroupsRig qw(rig parts digest spit slurp real_rig real_cov);

subtest 'A: the driver measures and reports a nothing-gated group' => sub {
    my $d = rig();
    spit( "$d/lib/Lazysite/Daemon/Thing.pm", "package Lazysite::Daemon::Thing;\n1;\n" );
    spit( "$d/t/unit/daemon/01-d.t",         "ok 1;\n" );
    spit( "$d/tools/coverage.sh", <<'SH' );
#!/bin/sh
echo "RAN ${LAZYSITE_COVER_GROUP:-whole} unfloored=$(tr '\n' ',' <"${LAZYSITE_COVER_UNFLOORED:-/dev/null}")" >>"$STUB_CALLS"
if [ "${STUB_FAIL:-}" = "$LAZYSITE_COVER_GROUP" ]; then echo "suite did not pass" >&2; exit "${STUB_RC:-1}"; fi
printf '{\n  "inputs_digest": "x",\n  "result": "pass",\n  "unfloored": "lib/Lazysite/Daemon/Thing.pm stmt 12.5%%, bran 0.0%%; ",\n  "captured": "2026-12-20T00:00:00Z"\n}\n' >"$LAZYSITE_COVER_RECORD"
exit 0
SH
    chmod 0755, "$d/tools/coverage.sh";

    my ( $rc, $o ) = parts( $d, '--check' );
    is( $rc, 0, 'the run exits 0' ) or diag($o);
    like( $o, qr/^coverage: group daemon: nothing gated - MEASURING and reporting it, with no floor to fail/m, 'the nothing-gated group is measured, and says so' );
    my $calls = slurp("$d/calls");
    like( $calls, qr/^RAN daemon unfloored=lib\/Lazysite\/Daemon\/Thing\.pm,$/m, 'coverage.sh was given the group\'s code files to report' );
    like( $calls, qr/^RAN processor unfloored=$/m, 'a floored group is given none' );
    like( $o, qr/^coverage: nothing-gated groups measured and reported, no floor \(their numbers are above\): (?:[a-z]+, )*daemon(?:, [a-z]+)*$/m, 'the run names the nothing-gated group it measured' );
    unlike( $o, qr/group data: .*MEASURING/, 'a nothing-gated group with no tests selected is not run' );
    like( $o, qr/^coverage: group data: nothing gated \(.*\); no tests selected for it, so not measured$/m, 'and says that, rather than failing' );
    my $dd = digest( $d, 'daemon' );
    ok( -f "$d/store/daemon/$dd.json", 'its pass is recorded under its digest' );

    ( $rc, $o ) = parts( $d, '--check' );
    is( $rc, 0, 'a second run exits 0' );
    like( $o, qr/^coverage: group daemon: nothing gated, REUSED - digest \Q${\ substr $dd, 0, 12}\E matched a recorded pass; numbers as recorded: lib\/Lazysite\/Daemon\/Thing\.pm stmt 12\.5%, bran 0\.0%; $/m,
        'a recorded pass is reused, with the numbers it recorded' );
    is( scalar( () = slurp("$d/calls") =~ /^RAN daemon /mg ), 1, 'and not measured again' );

    ( $rc, $o ) = parts( $d, '--check', '--all' );
    is( scalar( () = slurp("$d/calls") =~ /^RAN daemon /mg ), 2, '--all measures it again' );

    # A changed file makes the digest stale: the group is measured again, not reused.
    spit( "$d/lib/Lazysite/Daemon/Thing.pm", "package Lazysite::Daemon::Thing;\nsub x {1}\n1;\n" );
    ( $rc, $o ) = parts( $d, '--check' );
    like( $o, qr/^coverage: group daemon: nothing gated - MEASURING/m, 'a stale digest re-measures a nothing-gated group' );
    unlike( $o, qr/group daemon: nothing gated, REUSED/, 'and does not reuse the old pass' );
    is( scalar( () = slurp("$d/calls") =~ /^RAN daemon /mg ), 3, 'coverage.sh ran for it again' );
};

subtest 'A2: a nothing-gated group whose suite does not finish does not stop the run' => sub {
    my $d = rig();
    spit( "$d/lib/Lazysite/Daemon/Thing.pm", "package Lazysite::Daemon::Thing;\n1;\n" );
    spit( "$d/t/unit/daemon/01-d.t",         "ok 1;\n" );
    spit( "$d/tools/coverage.sh", <<'SH' );
#!/bin/sh
echo "RAN ${LAZYSITE_COVER_GROUP:-whole}" >>"$STUB_CALLS"
if [ "${STUB_FAIL:-}" = "$LAZYSITE_COVER_GROUP" ]; then echo "suite did not pass" >&2; exit "${STUB_RC:-1}"; fi
printf '{ "inputs_digest": "x", "result": "pass", "captured": "2026-12-20T00:00:00Z" }\n' >"$LAZYSITE_COVER_RECORD"
exit 0
SH
    chmod 0755, "$d/tools/coverage.sh";
    my $dd = digest( $d, 'daemon' );
    {
        local $ENV{STUB_FAIL} = 'daemon';
        my ( $rc, $o ) = parts( $d, '--check' );
        is( $rc, 0, 'the driver exits 0' ) or diag($o);
        like( $o, qr/^coverage: group daemon: NOT MEASURED \(suite did not finish, exit 1\)/m, 'the group is reported NOT MEASURED, loudly' );
        like( $o, qr/^coverage: nothing-gated groups NOT MEASURED \(their suite did not finish; no numbers, no floor to fail\): daemon \(exit 1\)$/m, 'the summary names it' );
        unlike( $o, qr/STOPPED at/, 'and the run was not stopped' );
        like( $o, qr/^coverage: group auth: PASSED/m, 'the floored groups were measured' );
        like( $o, qr/^coverage: all measured production CGIs/m, 'and the run ends with the pass line' );
        ok( !-e "$d/store/daemon/$dd.json", 'no record is kept for it' );
        unlike( $o, qr/SKIPPED/, 'it is not read as a reuse' );
    }
    {
        local $ENV{STUB_FAIL} = 'auth';
        local $ENV{STUB_RC}   = 3;
        my ( $rc, $o ) = parts( $d, '--check', '--all' );
        is( $rc, 3, 'a floored group whose suite does not finish still stops the run, with 3' ) or diag($o);
        like( $o, qr/STOPPED at auth/m, 'and says where' );
    }
    {
        local $ENV{STUB_FAIL} = 'daemon';
        local $ENV{STUB_RC}   = 5;
        my ( $rc, $o ) = parts( $d, '--check', '--all' );
        is( $rc, 5, 'a refusal from the nothing-gated group still stops the driver' ) or diag($o);
    }
};

subtest 'B: coverage.sh reports a group with no floored file and never fails on its number' => sub {
    my $d = real_rig();
    spit( "$d/files.txt",   "" );
    spit( "$d/tests.txt",   "t/unit/daemon/01-d.t\n" );
    spit( "$d/code.txt",    "lib/Lazysite/Daemon/Thing.pm\nlib/Lazysite/Daemon/Other.pm\n" );
    spit( "$d/floor.txt",   "floor=75\nbranch_floor=62\n" );
    my %env = (
        LAZYSITE_COVER_GROUP      => 'daemon',
        LAZYSITE_COVER_DB         => "$d/cover_db-daemon",
        LAZYSITE_COVER_RECORD     => "$d/rec.json",
        LAZYSITE_COVER_TESTS      => "$d/tests.txt",
        LAZYSITE_COVER_FILES      => "$d/files.txt",
        LAZYSITE_COVER_FLOOR_FILE => "$d/floor.txt",
        LAZYSITE_COVER_UNFLOORED  => "$d/code.txt",
        LAZYSITE_COVER_FORCE      => 1,
    );
    my ( $rc, $o ) = real_cov( $d, \%env, '--check' );
    is( $rc, 0, 'a group of files at 12.5% against a 75% general floor exits 0' ) or diag($o);
    like( $o, qr/^coverage: NOTHING-GATED group daemon: no file is floored/m, 'the report names the nothing-gated group' );
    like( $o, qr/^  lib\/Lazysite\/Daemon\/Thing\.pm\s+stmt\s+12\.5%\s+bran\s+0\.0%\s+\(no floor\)$/m, 'with a file\'s numbers' );
    like( $o, qr/^  lib\/Lazysite\/Daemon\/Other\.pm\s+NOT MEASURED by this group's tests \(no floor\)$/m, 'a file the tests never reached is said, not failed' );
    unlike( $o, qr/COVERAGE BELOW FLOOR/, 'and no floor was breached' );
    like( slurp("$d/rec.json"), qr/"unfloored": "lib\/Lazysite\/Daemon\/Thing\.pm stmt 12\.5%, bran 0\.0%; lib\/Lazysite\/Daemon\/Other\.pm not measured; "/,
        'the numbers are kept in the group\'s pass record' );

    # The control: a FLOORED file below its floor still fails the run. A fresh rig: a finished run's
    # reaper `sleep` can hold the lock of the first one for up to 30 seconds.
    $d = real_rig();
    spit( "$d/files.txt", "lazysite-processor.pl\n" );
    spit( "$d/tests.txt", "t/unit/processor/01-a.t\n" );
    spit( "$d/floor.txt", "floor=75\nbranch_floor=62\n" );
    ( $rc, $o ) = real_cov( $d, { LAZYSITE_COVER_GROUP => 'processor', LAZYSITE_COVER_DB => "$d/cover_db-processor", LAZYSITE_COVER_RECORD => "$d/rec.json", LAZYSITE_COVER_TESTS => "$d/tests.txt", LAZYSITE_COVER_FILES => "$d/files.txt", LAZYSITE_COVER_FLOOR_FILE => "$d/floor.txt", LAZYSITE_COVER_UNFLOORED => '', LAZYSITE_COVER_FORCE => 1 }, '--check' );
    is( $rc, 1, 'a floored file at 10% against 75% exits 1' ) or diag($o);
    like( $o, qr/^COVERAGE BELOW FLOOR$/m, 'saying so' );
    ok( !-e "$d/rec.json", 'and records no pass' );
};

subtest 'C: a measured 0 is a number, not NOT MEASURED' => sub {
    my $d = real_rig();
    spit( "$d/cover-report.txt",
              "File                           stmt   bran   cond    sub    pod   time  total\n"
            . "lib/Lazysite/Daemon/Thing.pm     0.0    0.0    n/a    0.0    n/a  100.0    0.0\n"
            . "lazysite-processor.pl            0.0    0.0    n/a    0.0    n/a  100.0    0.0\n" );
    spit( "$d/files.txt", "" );
    spit( "$d/tests.txt", "t/unit/daemon/01-d.t\n" );
    spit( "$d/code.txt",  "lib/Lazysite/Daemon/Thing.pm\n" );
    spit( "$d/floor.txt", "floor=75\nbranch_floor=62\n" );
    my %env = (
        LAZYSITE_COVER_GROUP => 'daemon', LAZYSITE_COVER_DB => "$d/cover_db-daemon", LAZYSITE_COVER_RECORD => "$d/rec.json",
        LAZYSITE_COVER_TESTS => "$d/tests.txt", LAZYSITE_COVER_FILES => "$d/files.txt", LAZYSITE_COVER_FLOOR_FILE => "$d/floor.txt",
        LAZYSITE_COVER_UNFLOORED => "$d/code.txt", LAZYSITE_COVER_FORCE => 1,
    );
    my ( $rc, $o ) = real_cov( $d, \%env, '--check' );
    is( $rc, 0, 'a file at 0% in a group with no floor exits 0' ) or diag($o);
    like( $o, qr/^  lib\/Lazysite\/Daemon\/Thing\.pm\s+stmt\s+0\.0%\s+bran\s+0\.0%\s+\(no floor\)$/m, 'it prints 0.0, not NOT MEASURED' );
    like( slurp("$d/rec.json"), qr/"unfloored": "lib\/Lazysite\/Daemon\/Thing\.pm stmt 0\.0%, bran 0\.0%; "/, 'and records 0' );

    $d = real_rig();
    spit( "$d/cover-report.txt", "lazysite-processor.pl            0.0    0.0    n/a    0.0    n/a  100.0    0.0\n" );
    spit( "$d/files.txt", "lazysite-processor.pl\n" );
    spit( "$d/tests.txt", "t/unit/processor/01-a.t\n" );
    spit( "$d/floor.txt", "floor=75\nbranch_floor=62\n" );
    ( $rc, $o ) = real_cov( $d, { %env, LAZYSITE_COVER_GROUP => 'processor', LAZYSITE_COVER_DB => "$d/cover_db-processor", LAZYSITE_COVER_RECORD => "$d/rec.json",
        LAZYSITE_COVER_TESTS => "$d/tests.txt", LAZYSITE_COVER_FILES => "$d/files.txt", LAZYSITE_COVER_FLOOR_FILE => "$d/floor.txt", LAZYSITE_COVER_UNFLOORED => '' }, '--check' );
    is( $rc, 1, 'a floored file at 0% fails as BELOW its floor' ) or diag($o);
    like( $o, qr/lazysite-processor\.pl\s+stmt\s+0\.0%.*BELOW/, 'with its 0.0 shown' );
    unlike( $o, qr/NOT MEASURED/, 'and not as unmeasured' );
};

done_testing;
