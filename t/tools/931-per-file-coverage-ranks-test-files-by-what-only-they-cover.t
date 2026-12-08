#!/usr/bin/perl
# SM1549: THE PER-FILE COVERAGE SETS RANK THE TEST FILES BY WHAT ONLY EACH ONE COVERS.
#
# tools/coverage-per-file.sh runs each test file alone under Devel::Cover (on the build machine);
# tools/coverage-extract.pl turns one cover DB into a set of covered items (`kind source item`); and
# tools/coverage-unique.pl reads the sets and ranks the files by unique lines, then unique branches.
# "Unique" means no OTHER test file's set holds the item. This test drives the last two on fixtures: the
# ranking and the unique count on hand-made sets, and the extractor on one tiny script run under the real
# Devel::Cover (a second or two). The per-file run itself is not started here (t/tools/934).
#
# Sabotage: count an item as unique when it is held by two files (`== 1` to `<= 2` in coverage-unique.pl) and
# the "unique counted right" subtest fails.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
my $tmp  = tempdir( CLEANUP => 1 );

sub spit {
    my ( $p, $t ) = @_;
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
    return;
}

sub rows {
    my (@items) = @_;
    return join '', map { "$_\n" } @items;
}

sub unique {
    my (@args) = @_;
    my $r = run_child( [ $^X, "$root/tools/coverage-unique.pl", @args ], stderr => 'merge' );
    return ( $r->{status} >> 8, $r->{out} );
}

# Four files. a: lines 1-4 of x.pm and a branch; b: lines 3-6; c (the same directory as a): everything a
# covers and nothing else; d: covers nothing.
my $d = "$tmp/run";
mkdir $d;
mkdir "$d/sets";
spit( "$d/sets/t__unit__a.t.tsv",
    rows( map { "line\tlib/x.pm\t$_" } 1 .. 4 ) . rows( "branch\tlib/x.pm\t3:0", "branch\tlib/x.pm\t3:1" ) );
spit( "$d/sets/t__unit__b.t.tsv", rows( map { "line\tlib/x.pm\t$_" } 3 .. 6 ) . rows("branch\tlib/x.pm\t3:0") );
spit( "$d/sets/t__unit__c.t.tsv",
    rows( map { "line\tlib/x.pm\t$_" } 1 .. 4 ) . rows( "branch\tlib/x.pm\t3:0", "branch\tlib/x.pm\t3:1" ) );
spit( "$d/sets/t__other__d.t.tsv", '' );
spit( "$d/status.tsv", "t/unit/a.t\tpass\t4\nt/unit/b.t\tfail\t9\nt/unit/c.t\tpass\t1\nt/other/d.t\ttimeout\t3600\n" );

subtest 'unique counted right' => sub {
    my ( $rc, $out ) = unique($d);
    is( $rc, 0, 'exit 0' ) or diag($out);
    my %row = map { my @f = split /\t/; ( $f[0] => \@f ) } split /\n/, $out;
    is( scalar keys %row, 4, 'one row per test file' );
    # a and c hold the same items, so neither has anything unique; b alone holds 5 and 6.
    is_deeply( [ @{ $row{'t/unit/a.t'} }[ 1 .. 4 ] ], [ 4, 2, 0, 0 ], 'a: 4 lines, 2 branches, none unique (c holds them too)' );
    is_deeply( [ @{ $row{'t/unit/b.t'} }[ 1 .. 4 ] ], [ 4, 1, 2, 0 ], 'b: lines 5 and 6 are its alone; its branch is held by a and c' );
    is_deeply( [ @{ $row{'t/unit/c.t'} }[ 1 .. 4 ] ], [ 4, 2, 0, 0 ], 'c: as a' );
    is_deeply( [ @{ $row{'t/other/d.t'} }[ 1 .. 4 ] ], [ 0, 0, 0, 0 ], 'd: an empty set covers nothing, uniquely nothing' );
    is_deeply( [ @{ $row{'t/unit/b.t'} }[ 5, 6 ] ],    [ 'fail', 9 ], 'the result and seconds come from status.tsv' );
    is_deeply( [ @{ $row{'t/other/d.t'} }[ 5, 6 ] ],   [ 'timeout', 3600 ], 'a timed-out file is in the ranking too' );
    is( scalar @{ $row{'t/unit/a.t'} }, 7, 'seven columns without --siblings' );
};

subtest 'ranked by unique lines, then unique branches, then name' => sub {
    my ( undef, $out ) = unique($d);
    my @order = map { ( split /\t/ )[0] } split /\n/, $out;
    is_deeply( \@order, [qw(t/other/d.t t/unit/a.t t/unit/c.t t/unit/b.t)], 'fewest unique lines first; ties by name' ) or diag($out);
    my $e = "$tmp/branches";
    mkdir $e;
    mkdir "$e/sets";
    spit( "$e/sets/t__p.t.tsv", rows( "line\tlib/y.pm\t1", "branch\tlib/y.pm\t2:0" ) );
    spit( "$e/sets/t__q.t.tsv", rows("line\tlib/y.pm\t9") );
    spit( "$e/sets/t__r.t.tsv", rows("line\tlib/y.pm\t10") );
    my ( undef, $o2 ) = unique($e);
    @order = map { ( split /\t/ )[0] } split /\n/, $o2;
    is_deeply( \@order, [qw(t/q.t t/r.t t/p.t)], 'equal unique lines: p, with a unique branch and one more line, ranks last' ) or diag($o2);
    my @p = split /\t/, ( grep { /^t\/p\.t/ } split /\n/, $o2 )[0];
    is( "$p[5]/$p[6]", '-/-', 'a file with no row in status.tsv has - for result and seconds' );
};

subtest '--siblings names a same-directory file that covers a superset' => sub {
    my ( undef, $out ) = unique( '--siblings', $d );
    my %row = map { my @f = split /\t/; ( $f[0] => \@f ) } split /\n/, $out;
    is( $row{'t/unit/a.t'}[7],   't/unit/c.t', 'a is covered by c' );
    is( $row{'t/unit/c.t'}[7],   't/unit/a.t', 'and c by a' );
    is( $row{'t/unit/b.t'}[7],   '-',          'b has unique lines: no merge suggestion' );
    is( $row{'t/other/d.t'}[7],  '-',          'a file that covered nothing is not "covered by" anything' );
    my $e = "$tmp/dirs";
    mkdir $e;
    mkdir "$e/sets";
    spit( "$e/sets/t__x__a.t.tsv", rows("line\tlib/z.pm\t1") );
    spit( "$e/sets/t__y__b.t.tsv", rows( "line\tlib/z.pm\t1", "line\tlib/z.pm\t2" ) );
    my ( undef, $o2 ) = unique( '--siblings', $e );
    my %r2 = map { my @f = split /\t/; ( $f[0] => \@f ) } split /\n/, $o2;
    is( $r2{'t/x/a.t'}[7], '-', 'a superset in ANOTHER directory is not a merge target' );
};

subtest 'usage' => sub {
    my ( $rc, $out ) = unique();
    is( $rc, 2, 'no DIR: exit 2' );
    like( $out, qr/usage:/, '...with the usage line' );
    ( $rc, $out ) = unique("$tmp/none");
    is( $rc, 2, 'a DIR with no sets: exit 2' );
    like( $out, qr/no sets in/, '...and says so' );
};

subtest 'the extractor writes the covered lines and branches of production code only' => sub {
    my $w = "$tmp/repo";
    mkdir $w;
    mkdir "$w/lib";
    mkdir "$w/t";
    spit( "$w/lib/Fx.pm", "package Fx;\nsub pick {\n    my (\$v) = \@_;\n    if (\$v) { return 'yes' }\n    return 'no';\n}\nsub never { return 'unused' }\n1;\n" );
    spit( "$w/t/run.t", "use lib 'lib';\nuse Fx;\nprint Fx::pick(1), qq{\\n};\n" );
    my $db = "$tmp/cover_db";
    my $r  = run_child(
        [ 'sh', '-c', "cd '$w' && PERL5OPT='-MDevel::Cover=-db,$db,-silent,1,+ignore,^/usr/,+ignore,/t/,+ignore,Devel' $^X t/run.t" ],
        stderr => 'merge'
    );
    is( $r->{status}, 0, 'the fixture ran under Devel::Cover' ) or diag( $r->{out} );
    my $out = "$tmp/set.tsv";
    my $e   = run_child( [ 'sh', '-c', "cd '$w' && $^X '$root/tools/coverage-extract.pl' '$db' '$out' '$w'" ], stderr => 'merge' );
    is( $e->{status}, 0, 'coverage-extract.pl exits 0' ) or diag( $e->{out} );
    open my $f, '<', $out or die "$out: $!";
    my @rows = <$f>;
    close $f;
    chomp @rows;
    my %got = map { $_ => 1 } @rows;
    ok( $got{"line\tlib/Fx.pm\t4"},   'the line that ran is in the set' )       or diag( join "\n", @rows );
    ok( !$got{"line\tlib/Fx.pm\t5"}, 'the line past the early return is not' );
    ok( !$got{"line\tlib/Fx.pm\t7"},  'the sub nobody called is not' );
    ok( $got{"branch\tlib/Fx.pm\t4:0"},     'the branch arm that ran is in the set' );
    ok( !$got{"branch\tlib/Fx.pm\t4:1"},    'the arm that did not run is not' );
    is( scalar( grep { !/^(?:line|branch)\tlib\/Fx\.pm\t\d+(?::\d+)?$/ } @rows ), 0, 'every row is kind, a repository path, an item; no t/ file' );
    my @sorted = sort { ( split /\t/, $a )[0] cmp( split /\t/, $b )[0] } @rows;
    is_deeply( [ map { ( split /\t/ )[0] } @rows ], [ map { ( split /\t/ )[0] } @sorted ], 'rows are grouped by kind' );
    my $bad = run_child( [ $^X, "$root/tools/coverage-extract.pl", "$tmp/nope", "$tmp/x.tsv" ], stderr => 'merge' );
    is( $bad->{status} >> 8, 2, 'a missing database is exit 2' );
};

done_testing;
