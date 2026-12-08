#!/usr/bin/perl
# SM1550: `tools/test-history.pl map-faults` checks the handoff's map against the full runs. A file that
# failed in a recorded run on a commit whose handoff selection (selections/COMMIT.txt, kept by
# tools/precheck.sh) did not include it is a map fault:
#
#   map fault: FILE failed on SHA (BRANCH); the selection reached N files and not this one
#
# It is quiet when the selection had the file, when no selection was recorded for the commit, and when
# the failure is older than the days asked. It reads and changes nothing. The history needs no new field
# to join the two: the selection file carries the commit and the branch.
#
# Sabotage: drop the `files` check in map_faults (report every failure on a recorded commit) and the
# quiet cases fail; join on nothing and the missed file is not named.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
my $tool = "$root/tools/test-history.pl";
my $d    = tempdir( CLEANUP => 1 );

delete @ENV{ grep { /^LAZYSITE_TEST_/ } keys %ENV };
$ENV{LAZYSITE_TEST_HISTORY_NOW} = '2026-12-07T12:00:00Z';

sub spit {
    my ( $p, $t ) = @_;
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
}
sub th {
    my ( $store, @a ) = @_;
    my $r = run_child( [ $^X, $tool, '--store', $store, @a ], stderr => 'merge' );
    return ( $r->{status} >> 8, $r->{out} );
}
sub row { return join( "\t", @_ ) . "\n" }

my $store = "$d/store";
make_path("$store/selections");

# ts kind host commit file result tests secs
spit( "$store/2026-12.tsv",
      row( '2026-12-06T01:00:00Z', 'branch', 'build', 'aaaaaaaaaaaa', 't/unit/odoo/01-a.t',     'fail', 3,   1.0 )
    . row( '2026-12-06T01:00:01Z', 'branch', 'build', 'aaaaaaaaaaaa', 't/unit/payments/01-b.t', 'fail', 3,   1.0 )
    . row( '2026-12-06T01:00:02Z', 'branch', 'build', 'aaaaaaaaaaaa', 't/unit/tools/01-c.t',    'pass', 3,   1.0 )
    . row( '2026-12-06T02:00:00Z', 'gate',   'build', 'bbbbbbbbbbbb', 't/unit/tools/01-c.t',    'fail', 3,   1.0 )
    . row( '2026-12-06T03:00:00Z', 'nightly', 'build', 'cccccccccccc', 't/unit/tools/01-c.t',   'timeout', '-', '-' ) );
spit( "$store/selections/aaaaaaaaaaaa.txt",
    "# handoff selection\nbranch: claude/one\ncommit: aaaaaaaaaaaa\nbase: main\nmerge-base: 0\nchanged: 1\n"
        . "t/lint/01-a.t\ta lint: all of t/lint/ always runs\nt/unit/odoo/01-a.t\tcovers x (area row y)\n" );
spit( "$store/selections/dddddddddddd.txt", "branch: claude/two\ncommit: dddddddddddd\nt/unit/tools/01-c.t\tnames x\n" );

my ( $rc, $out ) = th( $store, 'map-faults' );
is( $rc, 0, 'map-faults exits 0' );
like( $out, qr{^map fault: t/unit/payments/01-b\.t failed on aaaaaaaaaaaa \(claude/one\); the selection reached 2 files and not this one$}m,
    'a file the selection missed is a map fault, with the branch and the count' );
unlike( $out, qr{map fault: t/unit/odoo/01-a\.t}, 'a file the selection had is not' );
unlike( $out, qr{map fault: [^\n]*(?:bbbbbbbbbbbb|cccccccccccc)}, 'a failure on a commit with no recorded selection is not' );
is( scalar( () = $out =~ /^map fault: /mg ), 1, 'exactly one fault' );

# Quiet when the selection had the file.
make_path( my $q = "$d/quiet/selections" );
spit( "$d/quiet/2026-12.tsv", row( '2026-12-06T01:00:00Z', 'branch', 'build', 'aaaaaaaaaaaa', 't/unit/odoo/01-a.t', 'fail', 3, 1.0 ) );
spit( "$q/aaaaaaaaaaaa.txt", "branch: claude/one\ncommit: aaaaaaaaaaaa\nt/unit/odoo/01-a.t\tcovers x\n" );
( $rc, $out ) = th( "$d/quiet", 'map-faults' );
is( $rc, 0, 'quiet store: exit 0' );
unlike( $out, qr/map fault: /, 'and says no fault' );

# A short form of the commit still joins (the build machine's log carries what it was given).
spit( "$d/quiet/2026-12.tsv", row( '2026-12-06T01:00:00Z', 'branch', 'build', 'aaaaaaa', 't/unit/odoo/99-z.t', 'fail', 3, 1.0 ) );
( $rc, $out ) = th( "$d/quiet", 'map-faults' );
like( $out, qr{^map fault: t/unit/odoo/99-z\.t failed on aaaaaaa \(claude/one\)}m, 'a short commit joins to the selection' );

# The days bound the rows read.
( $rc, $out ) = th( $store, 'map-faults', 1 );
unlike( $out, qr/map fault: /, 'a failure older than the days asked is not reported' );

# Reading only.
my $before = join ',', map { -s $_ } glob("$store/*.tsv"), glob("$store/selections/*");
th( $store, 'map-faults' );
is( join( ',', map { -s $_ } glob("$store/*.tsv"), glob("$store/selections/*") ), $before, 'the store is unchanged' );

done_testing();
