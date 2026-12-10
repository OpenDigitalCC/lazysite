#!/usr/bin/perl
# SM1560: cover-run (tools/build-host/bin) runs tools/coverage-per-file.sh in lazysite's build image and prints
# what tools/coverage-remote.sh parses: `run: ID (REF at SHA, -j N)`, `cover exit N after S s`, the log line and
# the ranking between `==== unique-coverage ====` and `==== end unique-coverage ====`.
# Stub docker and stub bundle (t/lib/BuildHostRig.pm); NO REAL DOCKER IS CALLED.
# SM1558: it takes the tier and a budget in seconds, runs in a store (~/work/cover/store) that stays between runs, and
# refuses lint.
# Sabotage: print the block without its `==== end unique-coverage ====` line and the output subtest fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use BuildHostRig qw(rig run_script calls slurp spit);

delete @ENV{ grep { /^(?:LAZYSITE_BUILD_|STUB_)/ } keys %ENV };

subtest 'the argument checks keep their words and exit 2' => sub {
    my $r = rig();
    for my $c (
        [ [ q{bad name!}, q{claude/x}, 2, q{unit}, 60 ], qr/^cover-run: bad archive name 'bad name!'$/ ],
        [ [ q{x.tar.gz}, q{../x}, 2, q{unit}, 60 ], qr/^cover-run: bad ref '\.\.\/x'$/ ],
        [ [ q{x.tar.gz}, q{claude/x}, 0, q{unit}, 60 ], qr/^cover-run: jobs must be 1 to 8$/ ],
        [ [ q{x.tar.gz}, q{claude/x}, 2, q{lint}, 60 ], qr/^cover-run: lint is not measured: t\/lint covers no product code, so there is nothing for the ranking to read$/ ],
        [ [ q{x.tar.gz}, q{claude/x}, 2, q{}, 60 ], qr/^cover-run: tier must be unit, tools, integration, journey, smoke or all$/ ],
        [ [ q{x.tar.gz}, q{claude/x}, 2, q{bogus}, 60 ], qr/^cover-run: tier must be / ],
        [ [ q{x.tar.gz}, q{claude/x}, 2, q{unit}, 0 ], qr/^cover-run: budget must be a whole number of seconds, 1 to 999999$/ ],
        [ [ q{x.tar.gz}, q{claude/x}, 2, q{unit} ], qr/^cover-run: budget must be / ],
        [ [ q{no.tar.gz}, q{claude/x}, 2, q{unit}, 60 ], qr/^cover-run: no such archive: / ],
        )
    {
        my ( $rc, undef, $err ) = run_script( $r, 'cover-run', @{ $c->[0] } );
        is( $rc, 2, "exit 2 for @{$c->[0]}" );
        like( $err, $c->[1], 'and its message' );
    }
    is( scalar @{ calls($r) }, 0, 'docker was not called' );
};

subtest 'the docker lines and the output lines' => sub {
    my $r = rig();
    spit( "$r->{stub}/side.cover", "mkdir -p ../../../store/sets\n" );
    spit( "$r->{stub}/out.unique", "t/a.t\t10\t2\n" );
    my ( $rc, $out, $err ) = run_script( $r, q{cover-run}, q{x.tar.gz}, q{claude/x}, 3, q{unit}, 600 );
    is( $rc, 0, 'exit 0' ) or diag( $out, $err );
    my @l = split /\n/, $out;
    like( $l[0], qr/^run: (\d{8}T\d{6}Z-\Q$r->{sha12}\E) \(claude\/x at \Q$r->{sha12}\E, -j 3\)$/, 'run: ID (REF at SHA, -j N)' );
    my ($id) = $l[0] =~ /^run: (\S+)/;
    like( $l[1], qr/^cover exit 0 after \d+ s$/, 'cover exit N after S s' );
    like( $l[2], qr/^log: \d+ lines; read with build-log \Q$id\E <from-line> <lines>$/, 'log: line' );
    is( join( "\n", @l[ 3 .. $#l ] ), "==== unique-coverage ====\nt/a.t\t10\t2\n==== end unique-coverage ====", 'the ranking block' );
    like( slurp("$r->{home}/work/runs/$id/suite.log"), qr/^==== unique-coverage ====$/m, 'the log holds the block too' );
    my ($c)  = grep { join( ' ', @$_ ) =~ /coverage-per-file/ } @{ calls($r) };
    my $line = join ' ', @$c;
    like( $line, qr/ --user build --hostname aidev-ctr-1 --cpus 6 --memory 12g /, '--user build and the limits' );
    like( $line, qr/ -v \Q$r->{work}\E\/cover:\Q$r->{work}\E\/cover /, 'the cover directory is mounted at its own path' );
    like( $line, qr/ lazysite-build:current timeout --kill-after=60 4600 bash tools\/coverage-per-file\.sh --jobs 3 --tier unit --budget 600 --out \Q$r->{work}\E\/cover\/store$/, q{the image, the tier, the budget (and one file's limit more for the run), and the store kept beside the runs} );
    my ($u) = grep { join( ' ', @$_ ) =~ /coverage-unique/ } @{ calls($r) };
    like( join( ' ', @$u ), qr/ lazysite-build:current perl tools\/coverage-unique\.pl --siblings \Q$r->{work}\E\/cover\/store$/, 'the ranking is made in the image too' );
};

subtest 'no sets, no block; the exit code is the run exit; a second run is refused' => sub {
    my $r = rig();
    spit( "$r->{stub}/rc.cover", "7\n" );
    my ( $rc, $out ) = run_script( $r, q{cover-run}, q{x.tar.gz}, q{claude/x}, 1, q{tools}, 90 );
    is( $rc, 7, 'exit 7' );
    like( $out, qr/^cover exit 7 after \d+ s$/m, 'cover exit 7' );
    unlike( $out, qr/====/, 'no block' );
    my $h = rig();
    spit( "$h->{home}/work/cover/cover.lock", '' );
    open my $lock, '<', "$h->{home}/work/cover/cover.lock" or die $!;
    require Fcntl;
    flock( $lock, Fcntl::LOCK_EX() ) or die $!;
    my ( $lrc, undef, $lerr ) = run_script( $h, q{cover-run}, q{x.tar.gz}, q{claude/x}, 1, q{unit}, 90 );
    is( $lrc, 4, 'exit 4' );
    like( $lerr, qr/^cover-run: another coverage run is going here; wait for it$/, 'its message' );
};

subtest q{the store stays between runs, and all is every tier} => sub {
    my $r = rig();
    spit( "$r->{work}/cover/store/sets/t__unit__a.t.stamp", "kept\n" );
    spit( "$r->{stub}/side.cover", "mkdir -p ../../../store/sets\n" );
    my ( $rc, $out, $err ) = run_script( $r, q{cover-run}, q{x.tar.gz}, q{claude/x}, 2, q{all}, 7200 );
    is( $rc, 0, q{exit 0} ) or diag( $out, $err );
    is( slurp("$r->{work}/cover/store/sets/t__unit__a.t.stamp"), "kept\n", q{what an earlier run stored is still there} );
    my ($c) = grep { join( q{ }, @$_ ) =~ /coverage-per-file/ } @{ calls($r) };
    like( join( q{ }, @$c ), qr/ timeout --kill-after=60 11200 bash tools\/coverage-per-file\.sh --jobs 2 --all --budget 7200 --out /, q{all names --all, and the budget sets the bound} );
    unlike( join( q{ }, @$c ), qr/--tier/, q{...and no tier} );
};

done_testing();
