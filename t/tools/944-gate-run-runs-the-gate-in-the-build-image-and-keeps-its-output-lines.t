#!/usr/bin/perl
# SM1560: gate-run (tools/build-host/bin) runs `tools/release.sh gate` in lazysite's build image and prints
# what tools/gate-remote.sh parses: `run: ID (SHA, VERSION, CHANNEL)`, `heavy: shared=no jobs=N cpus=N`,
# `gate exit N after S s`, the log line, and for a pass the receipt, the suite-pass records and
# coverage-last between `==== NAME ====` and `==== end NAME ====`.
# Stub docker and stub bundle (t/lib/BuildHostRig.pm); NO REAL DOCKER IS CALLED.
# Sabotage: pass the channel flag wrongly (--beta for stable) and the stable subtest fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use BuildHostRig qw(rig run_script calls slurp spit);

delete @ENV{ grep { /^(?:LAZYSITE_BUILD_|STUB_)/ } keys %ENV };
my $HEAVY = "heavy_shared() { return 1; }\nheavy_jobs() { echo \"\${LAZYSITE_SUITE_JOBS:-2}\"; }\n";

sub gate_rig {
    my $r = rig( 'tools/heavy-lock.sh' => $HEAVY );
    my $g = "$r->{home}/work/gate/repo/tmp/release-gate";
    spit( "$r->{stub}/side.gate", <<"SH" );
mkdir -p "$g/1.2.3/" "$g/suite-passes"
printf 'sha=$r->{sha}\\ntree=TREE1\\n' > "$g/1.2.3/receipt"
printf '{"tree":"TREE1","version":"1.2.3","channel":"stable"}\n' > "$g/suite-passes/p1.json"
printf '{"cov":1}\n' > "$g/1.2.3/coverage-last.json"
SH
    spit( "$r->{stub}/out.gate",   "gate says hello\n" );
    spit( "$r->{stub}/out.passes", "$g/suite-passes/p1.json\n" );
    return $r;
}

subtest 'the argument checks keep their words and exit 2' => sub {
    my $r  = rig();
    my $sh = $r->{sha};
    for my $c (
        [ [ 'x.tar.gz', 'abc', '1.2.3', 'edge' ], qr/^gate-run: sha must be the full 40 hex digits, not 'abc'$/ ],
        [ [ 'x.tar.gz', $sh, '1.2', 'edge' ], qr/^gate-run: version must be X\.Y\.Z, not '1\.2'$/ ],
        [ [ 'x.tar.gz', $sh, '1.2.3', 'nightly' ], qr/^gate-run: channel must be edge, beta, stable or certified, not 'nightly'$/ ],
        [ [ 'no.tar.gz', $sh, '1.2.3', 'edge' ], qr/^gate-run: no such archive: / ],
        )
    {
        my ( $rc, undef, $err ) = run_script( $r, 'gate-run', @{ $c->[0] } );
        is( $rc, 2, "exit 2 for $c->[0][1] $c->[0][2] $c->[0][3]" );
        like( $err, $c->[1], 'and its message' );
    }
    is( scalar @{ calls($r) }, 0, 'docker was not called' );
};

subtest 'a stable pass: the docker line, the output lines and the blocks' => sub {
    my $r = gate_rig();
    my ( $rc, $out, $err ) = run_script( $r, 'gate-run', 'x.tar.gz', $r->{sha}, '1.2.3', 'stable' );
    is( $rc, 0, 'exit 0' ) or diag( $out, $err );
    my $id12 = substr( $r->{sha}, 0, 12 );
    my @l    = split /\n/, $out;
    like( $l[0], qr/^run: \d{8}T\d{6}Z-\Q$id12\E \(\Q$r->{sha}\E, 1\.2\.3, stable\)$/, 'run: ID (SHA, VERSION, CHANNEL)' );
    is( $l[1], 'heavy: shared=no jobs=6 cpus=6', 'heavy: line' );
    like( $l[2], qr/^gate exit 0 after \d+ s$/, 'gate exit N after S s' );
    my ($id) = $l[0] =~ /^run: (\S+)/;
    like( $l[3], qr/^log: 1 lines; read with build-log \Q$id\E <from-line> <lines>$/, 'log: line' );
    is( join( "\n", @l[ 4 .. $#l ] ),
        join( "\n",
            '==== receipt ====', "sha=$r->{sha}", 'tree=TREE1', '==== end receipt ====',
            '==== suite-pass p1.json ====', '{"tree":"TREE1","version":"1.2.3","channel":"stable"}', '==== end suite-pass p1.json ====',
            '==== coverage-last ====', '{"cov":1}', '==== end coverage-last ====' ),
        'the receipt, the suite-pass and coverage-last blocks' );
    my ($c)  = grep { join( ' ', @$_ ) =~ /tools\/release\.sh gate/ } @{ calls($r) };
    my $line = join ' ', @$c;
    like( $line, qr/ --user build --hostname aidev-ctr-1 --cpus 6 --memory 12g /, '--user build and the limits' );
    like( $line, qr/ -v \Q$r->{home}\E\/work\/gate:\Q$r->{home}\E\/work\/gate /, 'the gate directory is mounted at its own path' );
    like( $line, qr/ lazysite-build:current env LAZYSITE_SUITE_JOBS=6 timeout --kill-after=60 25200 bash tools\/release\.sh gate 1\.2\.3 --commit \Q$r->{sha}\E --final --stage-dir \Q$r->{home}\E\/work\/gate\/stage$/,
        'the image and the gate line, --final for stable' );
};

subtest 'edge has no flag, beta and certified their own; a failed gate prints no blocks; a second gate is refused' => sub {
    my %flag = ( edge => '', beta => ' --beta', certified => ' --certified' );
    for my $ch ( sort keys %flag ) {
        my $r = gate_rig();
        run_script( $r, 'gate-run', 'x.tar.gz', $r->{sha}, '1.2.3', $ch );
        my ($c) = grep { join( ' ', @$_ ) =~ /tools\/release\.sh gate/ } @{ calls($r) };
        like( join( ' ', @$c ), qr/--commit \Q$r->{sha}\E\Q$flag{$ch}\E --stage-dir /, "$ch: '$flag{$ch}'" );
    }
    my $r = gate_rig();
    spit( "$r->{stub}/rc.gate", "1\n" );
    my ( $rc, $out ) = run_script( $r, 'gate-run', 'x.tar.gz', $r->{sha}, '1.2.3', 'stable' );
    is( $rc, 1, 'the exit code is the gate exit' );
    like( $out, qr/^gate exit 1 after \d+ s$/m, 'gate exit 1' );
    unlike( $out, qr/====/, 'and no blocks' );

    my $h = gate_rig();
    spit( "$h->{home}/work/gate/gate.lock", '' );
    open my $lock, '<', "$h->{home}/work/gate/gate.lock" or die $!;
    require Fcntl;
    flock( $lock, Fcntl::LOCK_EX() ) or die $!;
    my ( $lrc, undef, $lerr ) = run_script( $h, 'gate-run', 'x.tar.gz', $h->{sha}, '1.2.3', 'edge' );
    is( $lrc, 4, 'exit 4 while another gate holds the lock' );
    like( $lerr, qr/^gate-run: another gate is running here; wait for it$/, 'its message' );
};

done_testing();
