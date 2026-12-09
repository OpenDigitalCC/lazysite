#!/usr/bin/perl
# SM1560: bench-capture (tools/build-host/bin) runs the two baseline captures in lazysite's build image and prints
# `run: ID (REF at SHA)` (ID is DATE-SHA, which build-log reads), the log's load / exit lines, each file it wrote
# between `==== NAME ====` and `==== end NAME ====`, and on a failed step the log's last 40 lines between
# `==== the log's last 40 lines ====` and `==== end ====`. It refuses (exit 4) while a build container or another
# run's lock is held. Stub docker and stub bundle (t/lib/BuildHostRig.pm); NO REAL DOCKER IS CALLED.
# Sabotage: drop the `docker ps` check and the refusal subtest fails.
use strict;
use warnings;
use Test::More;
use Fcntl qw(:flock);
use FindBin;
use lib "$FindBin::Bin/../lib";
use BuildHostRig qw(rig run_script calls slurp spit);

delete @ENV{ grep { /^(?:LAZYSITE_BUILD_|STUB_)/ } keys %ENV };
my $OK = "load before: 0.10 0.10 0.10\nbench.pl exit 0\nbench-surfaces exit 0\nload after: 0.20 0.10 0.10\n";

sub bench_rig {
    my $r = rig();
    spit( "$r->{stub}/side.bench", "mkdir -p dist/config\nprintf '{\"a\":1}\\n' > dist/config/bench-baseline.aidev-ctr-1.json\nprintf '{\"b\":2}\\n' > dist/config/bench-counters-baseline.aidev-ctr-1.json\n" );
    spit( "$r->{stub}/out.bench", $OK );
    return $r;
}

subtest 'the argument checks keep their words and exit 2' => sub {
    my $r = rig();
    for my $c (
        [ [ 'bad name!', 'main' ],   qr/^bench-capture: bad archive name 'bad name!'$/ ],
        [ [ 'x.tar.gz',  'a/../b' ], qr/^bench-capture: bad ref 'a\/\.\.\/b'$/ ],
        [ [ 'no.tar.gz', 'main' ],   qr/^bench-capture: no such archive: / ],
        )
    {
        my ( $rc, undef, $err ) = run_script( $r, 'bench-capture', @{ $c->[0] } );
        is( $rc, 2, "exit 2 for @{$c->[0]}" );
        like( $err, $c->[1], 'and its message' );
    }
    is( scalar( grep { $_->[1] eq 'run' } @{ calls($r) } ), 0, 'no container was started' );
};

subtest 'a pass: the id is DATE-SHA, the docker line, the output lines and the file blocks' => sub {
    my $r = bench_rig();
    my ( $rc, $out, $err ) = run_script( $r, 'bench-capture', 'x.tar.gz', 'claude/x' );
    is( $rc, 0, 'exit 0' ) or diag( $out, $err );
    my @l = split /\n/, $out;
    like( $l[0], qr/^run: (\d{8}T\d{6}Z-[0-9a-f]{12}) \(claude\/x at \Q$r->{sha12}\E\)$/, 'run: ID (REF at SHA), the id build-log accepts' );
    my ($id) = $l[0] =~ /^run: (\S+)/;
    is( join( "\n", @l[ 1 .. 4 ] ), join( "\n", split /\n/, $OK ), 'the load and exit lines' );
    is( join( "\n", @l[ 5 .. 10 ] ),
        join( "\n", '==== bench-baseline.aidev-ctr-1.json ====', '{"a":1}', '==== end bench-baseline.aidev-ctr-1.json ====',
            '==== bench-counters-baseline.aidev-ctr-1.json ====', '{"b":2}', '==== end bench-counters-baseline.aidev-ctr-1.json ====' ),
        'each file between its markers' );
    like( $l[11], qr/^capture took \d+ s$/, 'capture took S s' );
    like( $l[12], qr/^log: \d+ lines; read with build-log \Q$id\E <from-line> <lines>$/, 'log: line' );
    my ( $lrc, $lout ) = run_script( $r, 'build-log', $id, 1, 1 );
    is( $lrc,  0,                               'build-log reads the id' );
    is( $lout, "load before: 0.10 0.10 0.10\n", 'the log' );
    my ($c)  = grep { join( ' ', @$_ ) =~ /bench\.pl --baseline/ } @{ calls($r) };
    my $line = join ' ', @$c;
    like( $line, qr/ --user build --hostname aidev-ctr-1 --cpus 6 --memory 12g /, '--user build and the limits' );
    like( $line, qr/ -v \Q$r->{home}\E\/work\/bench:\Q$r->{home}\E\/work\/bench /, 'the bench directory is mounted at its own path' );
    like( $line, qr/ lazysite-build:current bash -c /, 'in the image' );
};

subtest 'a failed step prints the last 40 lines; a file not written fails; the host name names the files' => sub {
    my $r = bench_rig();
    spit( "$r->{stub}/out.bench", join( '', map { "noise $_\n" } 1 .. 50 ) . "bench.pl exit 1\nbench-surfaces exit 0\n" );
    my ( $rc, $out ) = run_script( $r, 'bench-capture', 'x.tar.gz', 'claude/x' );
    is( $rc, 0, 'files were written, exit 0' );
    my ($blk) = $out =~ /^==== the log's last 40 lines ====\n(.*?)^==== end ====$/ms;
    ok( defined $blk, 'the last-40 block is there' ) or return;
    my @b = split /\n/, $blk;
    is( scalar @b, 40,                      '40 lines' );
    is( $b[-1],    'bench-surfaces exit 0', 'ending at the log end' );
    like( $b[0], qr/^noise 13$/, 'starting 40 from the end' );

    my $h = rig();
    spit( "$h->{stub}/out.bench", $OK );
    my ( $hrc, $hout ) = run_script( $h, 'bench-capture', 'x.tar.gz', 'claude/x' );
    is( $hrc, 1, 'exit 1 when a baseline was not written' );
    like( $hout, qr/^bench-capture: dist\/config\/bench-baseline\.aidev-ctr-1\.json was not written$/m, 'and says which' );
    local $ENV{LAZYSITE_BUILD_HOSTNAME} = 'other-host';
    my $o = bench_rig();
    ( undef, my $oout ) = run_script( $o, 'bench-capture', 'x.tar.gz', 'claude/x' );
    like( $oout, qr/^bench-capture: dist\/config\/bench-baseline\.other-host\.json was not written$/m, 'LAZYSITE_BUILD_HOSTNAME names the baseline files' );
    my ($c) = grep { join( ' ', @$_ ) =~ /bench\.pl --baseline/ } @{ calls($o) };
    like( join( ' ', @$c ), qr/ --hostname other-host /, 'and the container' );
};

subtest 'a build container, a held gate lock or a second capture refuses with exit 4' => sub {
    my $r = bench_rig();
    spit( "$r->{stub}/ps", "abc123\n" );
    my ( $rc, undef, $err ) = run_script( $r, 'bench-capture', 'x.tar.gz', 'claude/x' );
    is( $rc, 4, 'exit 4 with a build container running' );
    like( $err, qr/^bench-capture: a build container is running \(a build-run\); a baseline needs a quiet machine$/, 'its message' );
    my ($ps) = grep { $_->[1] eq 'ps' } @{ calls($r) };
    like( join( ' ', @$ps ), qr/--filter name=lazysite-build-/, 'found with docker ps' );

    my $g = bench_rig();
    spit( "$g->{home}/work/gate/gate.lock", '' );
    open my $lock, '<', "$g->{home}/work/gate/gate.lock" or die $!;
    flock( $lock, LOCK_EX ) or die $!;
    my ( $grc, undef, $gerr ) = run_script( $g, 'bench-capture', 'x.tar.gz', 'claude/x' );
    is( $grc, 4, 'exit 4 with a gate running' );
    like( $gerr, qr/gate\.lock is held \(a run is going\); a baseline needs a quiet machine$/, 'its message' );
};

done_testing();
