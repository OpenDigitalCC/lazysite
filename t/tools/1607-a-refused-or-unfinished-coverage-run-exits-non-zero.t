#!/usr/bin/env perl
# SM1607: tools/coverage.sh exited 0 when it refused to run (another run held its lock) and when
# the instrumented suite did not finish, so a caller (a script, an agent, the nightly) read 0 as
# "measured" and kept numbers that described nothing. A refusal is now exit 5, an unfinished suite
# exit 3 with or without --check, and the codes are in the usage text and docs/development.md.
#
# The REAL coverage.sh and coverage-parts.sh run in a rig with stand-in prove and cover (nothing
# is instrumented); a lock is held here with flock(2) the way a second run would meet it.
use strict;
use warnings;
use Test::More;
use Fcntl qw(:flock);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use CoverageGroupsRig qw(real_rig real_cov rig spit slurp);
use TestHelper qw(run_cmd repo_root);

my $root = repo_root();

subtest 'a refusal exits 5, not 0, with and without --check' => sub {
    my $d = real_rig();
    open my $lk, '>', "$d/.coverage.lock" or die $!;
    flock( $lk, LOCK_EX | LOCK_NB ) or die "rig could not take its own lock: $!";
    for my $args ( [], ['--check'] ) {
        my ( $rc, $o ) = real_cov( $d, { LAZYSITE_COVER_WHOLE => 1 }, @$args );
        is( $rc, 5, 'coverage.sh ' . ( join ' ', @$args ) . ' with the lock held exits 5' ) or diag($o);
        like( $o, qr/refusing to share cover_db/, 'naming the refusal' );
    }
    close $lk;
    $d = real_rig();    # fresh: a finished run's reaper `sleep` can hold the lock up to 30 s
    my ( $rc, $o ) = real_cov( $d, { LAZYSITE_COVER_WHOLE => 1 } );
    is( $rc, 0, 'with the lock free the same run exits 0' ) or diag($o);
};

subtest 'the driver refuses a second run with 5' => sub {
    my $d = rig();
    spit( "$d/tools/preflight.sh", "#!/bin/sh\necho ok\nexit 0\n" );
    make_path("$d/store");
    open my $lk, '>>', "$d/store/.run.lock" or die $!;
    flock( $lk, LOCK_EX | LOCK_NB ) or die "rig could not take its own lock: $!";
    delete local @ENV{ grep { /^LAZYSITE_(?:COVER|HEAVY)_/ } keys %ENV };
    local $ENV{PERL5OPT}            = '';
    local $ENV{LAZYSITE_COVER_NICED} = 1;
    local $ENV{LAZYSITE_HEAVY_LOCK} = "$d/heavy.lock";
    my $o  = run_cmd( 'bash', "$d/tools/coverage-parts.sh", '--store', "$d/store", '--check' );
    my $rc = $? >> 8;
    is( $rc, 5, 'a second run exits 5' ) or diag($o);
    like( $o, qr/another coverage run is in progress.*refusing a second run/, 'saying why' );
    close $lk;
};

subtest 'an unfinished suite exits 3 with or without --check' => sub {
    for my $args ( [], ['--check'] ) {
        my $d = real_rig();
        my ( $rc, $o ) = real_cov( $d, { LAZYSITE_COVER_WHOLE => 1, FAKE_PROVE_RC => 1 }, @$args );
        is( $rc, 3, 'a failing suite under coverage.sh ' . ( join ' ', @$args ) . ' exits 3' ) or diag($o);
        like( $o, qr/THE SUITE DID NOT PASS/, 'and says so' );
    }
    my $d = real_rig();
    my ( $rc, $o ) = real_cov( $d, { LAZYSITE_COVER_WHOLE => 1 } );
    is( $rc, 0, 'a suite that finished exits 0 without --check' ) or diag($o);
};

subtest 'a cover_db still being written is refused with 5' => sub {
    my $d = real_rig();
    make_path("$d/cover_db/structure");
    spit( "$d/cover_db/structure/x", "x\n" );
    chmod 0555, "$d/cover_db";    # rm -rf cannot empty it: what a live writer's leftovers look like
    my ( $rc, $o ) = real_cov( $d, { LAZYSITE_COVER_WHOLE => 1 }, '--check' );
    chmod 0755, "$d/cover_db";
    is( $rc, 5, 'a cover_db that survives its removal exits 5' ) or diag($o);
    like( $o, qr/survived removal - something is still writing to it/, 'saying why' );
};

subtest 'a group with no floor, run directly, still exits 3 when its suite did not finish' => sub {
    my $d = real_rig();
    spit( "$d/files.txt", "" );
    spit( "$d/tests.txt", "t/unit/daemon/01-d.t\n" );
    spit( "$d/code.txt",  "lib/Lazysite/Daemon/Thing.pm\n" );
    spit( "$d/floor.txt", "floor=75\n" );
    my ( $rc, $o ) = real_cov( $d, { LAZYSITE_COVER_GROUP => 'daemon', LAZYSITE_COVER_DB => "$d/cover_db-daemon", LAZYSITE_COVER_RECORD => "$d/rec.json",
        LAZYSITE_COVER_TESTS => "$d/tests.txt", LAZYSITE_COVER_FILES => "$d/files.txt", LAZYSITE_COVER_FLOOR_FILE => "$d/floor.txt",
        LAZYSITE_COVER_UNFLOORED => "$d/code.txt", LAZYSITE_COVER_FORCE => 1, FAKE_PROVE_RC => 1 }, '--check' );
    is( $rc, 3, 'exit 3' ) or diag($o);
    ok( !-e "$d/rec.json", 'and no record' );
};

subtest 'the exit codes are written down' => sub {
    my $o = run_cmd( 'sh', "$root/tools/coverage.sh", '--help' );
    is( $? >> 8, 0, '--help exits 0' );
    like( $o, qr/^exit codes:$/m, 'the usage text has the exit codes' );
    like( $o, qr/^  $_  /m, "the usage text names code $_" ) for 0 .. 6;
    my $doc = slurp("$root/docs/development.md");
    like( $doc, qr/^### Coverage exit codes$/m, 'docs/development.md has the section' );
    like( $doc, qr/^\| $_ \| /m, "docs/development.md names code $_" ) for 0 .. 6;
    unlike( $o . $doc, qr/another coverage run or the heavy lock is held/, 'neither says a held heavy lock is refused (it is waited for)' );
};

done_testing;
