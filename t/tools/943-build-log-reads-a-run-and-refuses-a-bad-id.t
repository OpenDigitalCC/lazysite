#!/usr/bin/perl
# SM1560: build-log (tools/build-host/bin) prints part of ~/work/runs/ID/suite.log and keeps its checks:
# the id is DATE-SHA (`^[0-9]{8}T[0-9]{6}Z-[0-9a-f]{7,12}$`, the shape build-run, cover-run, gate-run and
# bench-capture all give), from-line and lines are numbers, lines 1 to 2000. No docker is involved.
# Sabotage: widen the sha part of the id rule to {7,9} and the 12-digit id subtest fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use BuildHostRig qw(rig run_script spit);

my $r  = rig();
my $id = '20261209T010203Z-0123456789ab';
spit( "$r->{home}/work/runs/$id/suite.log", join( '', map { "line $_\n" } 1 .. 10 ) );

my ( $rc, $out ) = run_script( $r, 'build-log', $id, 3, 2 );
is( $rc,  0,                  'exit 0' );
is( $out, "line 3\nline 4\n", 'two lines from line 3' );
( $rc, $out ) = run_script( $r, 'build-log', $id, 0, 1 );
is( $out, "line 1\n", 'from 0 starts at line 1' );
( $rc, $out ) = run_script( $r, 'build-log', 'list', 0, 0 );
is( $out, "$id\n", 'list names the runs kept' );

spit( "$r->{home}/work/runs/20261209T010203Z-fedcba9/deb-smoke.log", "smoke 1\nsmoke 2\n" );
( $rc, $out ) = run_script( $r, "build-log", "20261209T010203Z-fedcba9", 2, 1 );
is( $out, "smoke 2\n", "a deb-smoke run (SM1556) is read from its deb-smoke.log" );

for my $c (
    [ [ 'abc',                            1, 1 ], qr/^build-log: bad run id 'abc'$/ ],
    [ [ '20261209T010203Z-0123456789abc', 1, 1 ], qr/^build-log: bad run id / ],
    [ [ $id, 'x', 1 ],    qr/^build-log: from-line and lines must be numbers$/ ],
    [ [ $id, 1,   2001 ], qr/^build-log: lines must be 1 to 2000$/ ],
    [ [ '20261209T010203Z-aaaaaaa', 1, 1 ], qr/^build-log: no such run: 20261209T010203Z-aaaaaaa$/ ],
    )
{
    my ( $crc, undef, $err ) = run_script( $r, 'build-log', @{ $c->[0] } );
    is( $crc, 2, "exit 2 for @{$c->[0]}" );
    like( $err, $c->[1], 'and its message' );
}
done_testing();
