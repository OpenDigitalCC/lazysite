#!/usr/bin/perl
# nightly (tools/build-host/bin): hps-tenant's timer starts it once a day on aidev-ctr-1. It runs
# `build-run main.tar.gz main 4 soak`, then `cover-run main.tar.gz main 4 all 10800`, and writes one line per job
# to ~/work/nightly.log, which `build-log nightly <from> <lines>` reads. A night when a lazysite run is already
# going is skipped, logged, and exits 0. build-run and cover-run are stand-ins here (LAZYSITE_BUILD_BIN) that
# record their arguments; no docker is involved beyond the rig's stub.
# A night is also skipped when main.tar.gz is over 26 hours old or inside ~/work/quiet-hours, and a failed job leaves no
# container (build-clean, the real one, runs against the stub docker).
# Sabotage: drop cover.lock from nightly's list of other runs' locks and the busy-cover subtest fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use BuildHostRig qw(rig run_script calls slurp spit);
use Fcntl qw(:flock);

delete @ENV{ grep { /^(?:LAZYSITE_BUILD_|STUB_)/ } keys %ENV };

my $ID = '20261211T003000Z-0123456789ab';

# A rig with stand-in build-run and cover-run that append their arguments to <stub>/jobs.
my %cname = ( 'build-run' => 'lazysite-build-run', 'cover-run' => 'lazysite-build-cover' );
# the lock file each job leaves behind (the real scripts create it before anything else, and never delete it after a kill)
my %lockf = ( 'build-run' => "build-run/$ID.lock", 'cover-run' => 'cover/cover.lock' );

sub night {
    my (%o) = @_;
    my $r   = rig();
    my $bin = "$r->{dir}/fakebin";
    for my $s (qw(build-run cover-run)) {
        my $rc = $o{fail}{$s} // 0;
        my $leave = $o{leave} ? "mkdir -p \"$r->{work}/\$(dirname $lockf{$s})\"; : > \"$r->{work}/$lockf{$s}\"\nprintf '%s\\t%s\\t%s\\t%s\\n' c$s $cname{$s}-$ID '2026-12-19 00:30:05 +0000 UTC' 'Up 3 hours' >> \"$r->{stub}/containers\"\n" : '';
        spit( "$bin/$s", "#!/bin/bash\necho \"$s \$*\" >> \"$r->{stub}/jobs\"\n${leave}echo \"run: $ID (main at x, -j 4)\"\nexit $rc\n", 0755 );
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

subtest 'a main.tar.gz over 26 hours old means the night is skipped, and says how old' => sub {
    my $r  = night();
    my $a  = "$r->{in}/main.tar.gz";
    spit( $a, 'x' );
    my $t = time - 30 * 3600 - 120;
    utime $t, $t, $a or die "utime: $!";
    my ( $rc, $out ) = nightly($r);
    is( $rc, 0, 'exit 0' );
    ok( !-e "$r->{stub}/jobs", 'nothing was run' );
    like( slurp("$r->{work}/nightly.log"), qr/^\S+ skip archive is 30 h old$/m, 'the log line says how old' );
    like( $out, qr/^nightly: skip archive is 30 h old$/m, 'and so does the output' );
};

subtest 'an archive of 25 hours is run, and a missing one is left to the jobs' => sub {
    my $r = night();
    my $a = "$r->{in}/main.tar.gz";
    spit( $a, 'x' );
    my $t = time - 25 * 3600;
    utime $t, $t, $a or die "utime: $!";
    nightly($r);
    like( slurp("$r->{stub}/jobs"), qr/^build-run /, 'the night ran' );
    my $s = night();
    nightly($s);
    like( slurp("$s->{stub}/jobs"), qr/^build-run /, 'no archive at all: the jobs say so themselves' );
};

# window(): HH:MM-HH:MM in UTC, from now plus the two offsets in minutes
sub window {
    my ( $from, $to ) = @_;
    my @f = map { my @g = gmtime( time + $_ * 60 ); sprintf '%02d:%02d', @g[ 2, 1 ] } ( $from, $to );
    return "$f[0]-$f[1]\n";
}

subtest 'the quiet hours of ~/work/quiet-hours skip the night' => sub {
    my $r = night();
    spit( "$r->{work}/quiet-hours", window( -60, 60 ) );
    my ( $rc, $out ) = nightly($r);
    is( $rc, 0, 'exit 0' );
    ok( !-e "$r->{stub}/jobs", 'nothing was run' );
    like( slurp("$r->{work}/nightly.log"), qr/^\S+ skip quiet hours$/m, 'the log says why' );
    like( $out, qr/^nightly: skip quiet hours$/m, 'and the output' );

    my $o = night();
    spit( "$o->{work}/quiet-hours", window( 120, 180 ) );
    nightly($o);
    like( slurp("$o->{stub}/jobs"), qr/^build-run /, 'a window later today does not' );

    my $w = night();    # a window past midnight that holds now: from an hour ago to 22 hours ahead
    spit( "$w->{work}/quiet-hours", window( -60, 22 * 60 ) );
    nightly($w);
    ok( !-e "$w->{stub}/jobs", 'a window past midnight of 23 hours holds now' );

    my $n = night();    # no file, no window: every other subtest ran so
    ok( !-e "$n->{work}/quiet-hours", 'no file' );
    nightly($n);
    like( slurp("$n->{stub}/jobs"), qr/^build-run /, 'no window: the night ran' );

    my $b = night();
    spit( "$b->{work}/quiet-hours", "late\n" );
    nightly($b);
    like( slurp("$b->{stub}/jobs"), qr/^build-run /, 'a line that is not HH:MM-HH:MM is no window' );
    like( slurp("$b->{work}/nightly.log"), qr/^\S+ quiet-hours was not understood \(late is not HH:MM-HH:MM\), so there is no window$/m,
        'and the log says the file was not understood' );
    unlike( slurp("$n->{work}/nightly.log"), qr/not understood/, 'no file: nothing to say' );
};

subtest 'a failed job leaves no container, and the night says what it removed' => sub {
    my $r = night( fail => { 'build-run' => 1, 'cover-run' => 1 }, leave => 1 );
    my ($rc) = nightly($r);
    is( $rc, 0, 'exit 0: the night ran' );
    like( slurp("$r->{stub}/jobs"), qr/^cover-run /m, 'both jobs ran' );
    is( slurp("$r->{stub}/containers"), '', 'no container is left' );
    is_deeply( [ sort map { $_->[-1] } grep { $_->[1] eq 'rm' } @{ calls($r) } ],
        [ "lazysite-build-cover-$ID", "lazysite-build-run-$ID" ], 'each was removed through docker, by name' );
    my $log = slurp("$r->{work}/nightly.log");
    like( $log, qr/^\S+ cleaned: removed cbuild-run lazysite-build-run-\Q$ID\E \(job build-run\)$/m, 'the log names what was removed' );
    like( $log, qr/ suite exit=1 /, 'the job lines are as before' );
};

subtest 'a container left by an earlier night is removed before this one, so it does not block it' => sub {
    my $r = night();
    spit( "$r->{work}/build-run/20261215T003000Z-aaaaaaaaaaaa.lock", '' );    # its run's lock file, held by no one
    spit( "$r->{stub}/containers", join( "\t", 'z9', 'lazysite-build-run-20261215T003000Z-aaaaaaaaaaaa', '2026-12-15 00:30:05 +0000 UTC', 'Up 4 days' ) . "\n" );
    nightly($r);
    is( slurp("$r->{stub}/containers"), '', 'the leftover is gone' );
    like( slurp("$r->{stub}/jobs"), qr/^build-run /, 'and the night ran' );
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

subtest 'build-log cover:FILE reads what the coverage store kept for a failed file' => sub {
    my $r = night();
    spit( "$r->{work}/cover/store/logs/t__tools__564-x.t.log", "one\nnot ok 1 - two\n" );
    my ( $rc, $out ) = run_script( $r, 'build-log', 'cover:t/tools/564-x.t', 2, 1 );
    is( $rc,  0,                  'exit 0' );
    is( $out, "not ok 1 - two\n", 'line 2 of that file\'s kept output' );
    spit( "$r->{work}/cover/store/logs/t__unit__manager__9-y.t.log", "deep\n" );
    ( $rc, $out ) = run_script( $r, 'build-log', 'cover:t/unit/manager/9-y.t', 1, 1 );
    is( $out, "deep\n", 'a file one directory deeper' );
    ( $rc, undef, my $err ) = run_script( $r, 'build-log', 'cover:t/tools/1-passed.t', 1, 1 );
    is( $rc, 2, 'exit 2 for a file with no kept output' );
    like( $err, qr/kept no output for t\/tools\/1-passed\.t/, 'and says so' );
    for my $bad ( 'cover:../x.t', 'cover:t/tools/../../etc/passwd.t', 'cover:/etc/x.t', 'cover:t/tools/a b.t' ) {
        ( $rc, undef, $err ) = run_script( $r, 'build-log', $bad, 1, 1 );
        is( $rc, 2, "exit 2 for '$bad'" );
        like( $err, qr/^build-log: bad run id /, 'refused by its shape, before any file is looked for' );
    }
};

done_testing();
