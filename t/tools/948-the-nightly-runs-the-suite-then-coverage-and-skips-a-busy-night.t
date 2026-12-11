#!/usr/bin/perl
# nightly (tools/build-host/bin): hps-tenant's timer starts it once a day on aidev-ctr-1. It runs
# `build-run main.tar.gz main 4 soak`, then `cover-run main.tar.gz main 4 all 10800`, and writes one line per job
# to ~/work/nightly.log, which `build-log nightly <from> <lines>` reads. A night when a lazysite run is already
# going is skipped, logged, and exits 0. build-run and cover-run are stand-ins here (LAZYSITE_BUILD_BIN) that
# record their arguments; no docker is involved beyond the rig's stub.
# Sabotage: drop cover.lock from nightly's list of other runs' locks and the busy-cover subtest fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use BuildHostRig qw(rig run_script slurp spit);
use Fcntl qw(:flock);

my $ID = '20261211T003000Z-0123456789ab';

# A rig with stand-in build-run and cover-run that append their arguments to <stub>/jobs.
sub night {
    my (%o) = @_;
    my $r   = rig();
    my $bin = "$r->{dir}/fakebin";
    for my $s (qw(build-run cover-run)) {
        my $rc = $o{fail}{$s} // 0;
        spit( "$bin/$s", "#!/bin/bash\necho \"$s \$*\" >> \"$r->{stub}/jobs\"\necho \"run: $ID (main at x, -j 4)\"\nexit $rc\n", 0755 );
    }
    $r->{fakebin} = $bin;
    return $r;
}

sub nightly {
    my ($r) = @_;
    local $ENV{LAZYSITE_BUILD_BIN} = $r->{fakebin};
    return run_script( $r, 'nightly' );
}

subtest 'a quiet night runs the suite, then coverage, and logs a line per job' => sub {
    my $r = night();
    my ( $rc, $out ) = nightly($r);
    is( $rc, 0, 'exit 0' );
    is( slurp("$r->{stub}/jobs"), "build-run main.tar.gz main 4 soak\ncover-run main.tar.gz main 4 all 10800\n",
        'build-run with the soak, then cover-run over every tier for at most 3 hours' );
    my @l = split /\n/, slurp("$r->{work}/nightly.log");
    is( scalar @l, 2, 'two lines' );
    like( $l[0], qr/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ suite exit=0 secs=\d+ run=\Q$ID\E$/, 'the suite line names its run' );
    like( $l[1], qr/^\S+ cover exit=0 secs=\d+ run=\Q$ID\E$/,                         'the coverage line too' );
    like( $out, qr/^nightly: suite exit=0 run=\Q$ID\E$/m, 'and says so' );
};

subtest 'a failed suite still lets coverage run, and the line keeps the exit' => sub {
    my $r = night( fail => { 'build-run' => 1 } );
    my ($rc) = nightly($r);
    is( $rc, 0, 'exit 0: the night ran' );
    like( slurp("$r->{stub}/jobs"), qr/^cover-run /m, 'coverage ran' );
    like( slurp("$r->{work}/nightly.log"), qr/ suite exit=1 /, 'the suite line says exit=1' );
};

for my $c ( [ 'cover/cover.lock', 'a coverage run' ], [ 'gate/gate.lock', 'a gate' ], [ 'nightly.lock', 'another nightly' ] ) {
    my ( $lock, $what ) = @$c;
    subtest "$what going means the night is skipped" => sub {
        my $r = night();
        spit( "$r->{work}/$lock", '' );
        open my $h, '<', "$r->{work}/$lock" or die $!;
        flock( $h, LOCK_EX | LOCK_NB ) or die "flock: $!";
        my ( $rc, $out ) = nightly($r);
        close $h;
        is( $rc, 0, 'exit 0' );
        ok( !-e "$r->{stub}/jobs", 'nothing was run' );
        like( slurp("$r->{work}/nightly.log"), qr/^\S+ skip .+$/, 'one skip line' );
        like( $out, qr/^nightly: skip /m, 'and says so' );
    };
}

subtest 'a lock file nobody holds does not skip the night' => sub {
    my $r = night();
    spit( "$r->{work}/cover/cover.lock", '' );
    nightly($r);
    like( slurp("$r->{stub}/jobs"), qr/^build-run /, 'the night ran' );
};

subtest 'a build container running means the night is skipped' => sub {
    my $r = night();
    spit( "$r->{stub}/ps", "abc123\n" );
    my ($rc) = nightly($r);
    is( $rc, 0, 'exit 0' );
    ok( !-e "$r->{stub}/jobs", 'nothing was run' );
    like( slurp("$r->{work}/nightly.log"), qr/ skip a build container is running$/, 'the skip says why' );
};

subtest 'build-log nightly reads the log' => sub {
    my $r = night();
    my ( $rc, undef, $err ) = run_script( $r, 'build-log', 'nightly', 1, 5 );
    is( $rc, 2, 'exit 2 before any night' );
    like( $err, qr/^build-log: no nightly has run here yet$/, 'and says so' );
    nightly($r);
    ( $rc, my $out ) = run_script( $r, 'build-log', 'nightly', 2, 1 );
    is( $rc, 0, 'exit 0' );
    like( $out, qr/^\S+ cover exit=0 /, 'line 2 is the coverage line' );
    ( $rc, undef, $err ) = run_script( $r, 'build-log', 'nightly', 'x', 1 );
    is( $rc, 2, 'the line numbers are still checked' );
};

done_testing();
