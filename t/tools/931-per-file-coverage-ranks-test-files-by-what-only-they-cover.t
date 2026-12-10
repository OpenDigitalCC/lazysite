#!/usr/bin/perl
# SM1549: THE PER-FILE COVERAGE SETS RANK THE TEST FILES BY WHAT ONLY EACH ONE COVERS.
#
# tools/coverage-per-file.sh runs each test file alone under Devel::Cover (on the build machine);
# tools/coverage-extract.pl turns one cover DB into a set of covered items (`kind source item`); and
# tools/coverage-unique.pl reads the store (SM1558: sets with keys, tools/lib/CoverStore.pm) and ranks the
# CURRENT files by unique lines, then unique branches. "Unique" means no OTHER ranked test file's set holds the
# item. A set whose test file or source changed since it was measured is never ranked. This test drives the last
# two on fixtures: the ranking, the unique count and the header on hand-made sets and keys, and the extractor on
# one tiny script run under the real Devel::Cover with the options the run uses (a second or two). The
# per-file run itself is not started here (t/tools/934).
#
# Sabotage: count an item as unique when it is held by two files (`== 1` to `<= 2` in coverage-unique.pl) and
# the "unique counted right" subtest fails.
use strict;
use warnings;
use Test::More;
use Digest::SHA qw(sha256_hex);
use File::Temp  qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../tools/lib";
use TestHelper qw(repo_root run_child);
use CoverStore ();

my $root = repo_root();
my $tmp  = tempdir( CLEANUP => 1 );

sub spit {
    my ( $p, $t ) = @_;
    ( my $d = $p ) =~ s{/[^/]+$}{};
    system( 'mkdir', '-p', $d );
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
    return;
}

sub slurp {
    open my $f, '<', $_[0] or return '';
    local $/;
    my $t = <$f>;
    close $f;
    return $t;
}

sub rows {
    my (@items) = @_;
    return join '', map { "$_\n" } @items;
}

# A tree: the sources the sets name, and the test files. Each is its own root and store.
my $n = 0;

sub tree {
    my (@tests) = @_;
    my $d = "$tmp/t" . $n++;
    spit( "$d/lib/x.pm", "package x;\n1;\n" );
    spit( "$d/lib/y.pm", "package y;\n1;\n" );
    spit( "$d/$_",       "print qq{$_\\n};\n" ) for @tests;
    system( 'mkdir', '-p', "$d/store/sets" );
    return ( $d, "$d/store" );
}

# Store a set as a run would have: the rows, and a stamp that matches the tree as it is now.
sub measured {
    my ( $d, $file, $result, $secs, @items ) = @_;
    ( my $id = $file ) =~ s{/}{__}g;
    spit( "$d/store/sets/$id.tsv", rows(@items) );
    my %src = map { ( split /\t/ )[1] => 1 } @items;
    spit(
        "$d/store/sets/$id.stamp",
        "test\t" . sha256_hex( slurp("$d/$file") ) . "\ncriteria\tstatement,branch,condition\nresult\t$result\nsecs\t$secs\n"
            . join( '', map { "source\t$_\t" . sha256_hex( slurp("$d/$_") ) . "\n" } sort keys %src ) . "end\n"
    );
    return;
}

sub unique {
    my ( $d, @args ) = @_;
    my $r = run_child( [ $^X, "$root/tools/coverage-unique.pl", '--root', $d, @args, "$d/store" ], stderr => 'merge' );
    return ( $r->{status} >> 8, $r->{out} );
}

# The ranked rows (without the header line) as file => [columns].
sub ranked {
    my ($out) = @_;
    return map { my @f = split /\t/; ( $f[0] => \@f ) } grep { !/^#/ } split /\n/, $out;
}

# Four files. a: lines 1-4 of x.pm and a branch; b: lines 3-6; c (the same directory as a): everything a
# covers and nothing else; d (another tier): covers nothing.
my ( $d, $store ) = tree(qw(t/unit/a.t t/unit/b.t t/unit/c.t t/tools/d.t));
measured( $d, 't/unit/a.t', 'pass', 4, ( map { "line\tlib/x.pm\t$_" } 1 .. 4 ), "branch\tlib/x.pm\t3:0", "branch\tlib/x.pm\t3:1" );
measured( $d, 't/unit/b.t', 'fail', 9, ( map { "line\tlib/x.pm\t$_" } 3 .. 6 ), "branch\tlib/x.pm\t3:0" );
measured( $d, 't/unit/c.t', 'pass', 1, ( map { "line\tlib/x.pm\t$_" } 1 .. 4 ), "branch\tlib/x.pm\t3:0", "branch\tlib/x.pm\t3:1" );
measured( $d, 't/tools/d.t', 'timeout', 3600 );

subtest 'unique counted right' => sub {
    my ( $rc, $out ) = unique($d);
    is( $rc, 0, 'exit 0' ) or diag($out);
    my %row = ranked($out);
    is( scalar keys %row, 4, 'one row per test file' );
    # a and c hold the same items, so neither has anything unique; b alone holds 5 and 6.
    is_deeply( [ @{ $row{'t/unit/a.t'} }[ 1 .. 4 ] ], [ 4, 2, 0, 0 ], 'a: 4 lines, 2 branches, none unique (c holds them too)' );
    is_deeply( [ @{ $row{'t/unit/b.t'} }[ 1 .. 4 ] ], [ 4, 1, 2, 0 ], 'b: lines 5 and 6 are its alone; its branch is held by a and c' );
    is_deeply( [ @{ $row{'t/unit/c.t'} }[ 1 .. 4 ] ], [ 4, 2, 0, 0 ], 'c: as a' );
    is_deeply( [ @{ $row{'t/tools/d.t'} }[ 1 .. 4 ] ], [ 0, 0, 0, 0 ], 'd: an empty set covers nothing, uniquely nothing' );
    is_deeply( [ @{ $row{'t/unit/b.t'} }[ 5, 6 ] ], [ 'fail', 9 ], 'the result and seconds come from the stamp' );
    is_deeply( [ @{ $row{'t/tools/d.t'} }[ 5, 6 ] ], [ 'timeout', 3600 ], 'a timed-out file is in the ranking too' );
    is( scalar @{ $row{'t/unit/a.t'} }, 7, 'seven columns without --siblings' );
};

subtest 'ranked by unique lines, then unique branches, then name' => sub {
    my ( undef, $out ) = unique($d);
    my @order = map { ( split /\t/ )[0] } grep { !/^#/ } split /\n/, $out;
    is_deeply( \@order, [qw(t/tools/d.t t/unit/a.t t/unit/c.t t/unit/b.t)], 'fewest unique lines first; ties by name' ) or diag($out);
    my ( $e, $es ) = tree(qw(t/unit/p.t t/unit/q.t t/unit/r.t));
    measured( $e, 't/unit/p.t', 'pass', 1, "line\tlib/y.pm\t1", "branch\tlib/y.pm\t2:0" );
    measured( $e, 't/unit/q.t', 'pass', 2, "line\tlib/y.pm\t9" );
    measured( $e, 't/unit/r.t', 'pass', 3, "line\tlib/y.pm\t10" );
    my ( undef, $o2 ) = unique($e);
    @order = map { ( split /\t/ )[0] } grep { !/^#/ } split /\n/, $o2;
    is_deeply( \@order, [qw(t/unit/q.t t/unit/r.t t/unit/p.t)], 'equal unique lines: p, with a unique branch and one more line, ranks last' ) or diag($o2);
};

subtest '--siblings names a same-directory file that covers a superset' => sub {
    my ( undef, $out ) = unique( $d, '--siblings' );
    my %row = ranked($out);
    is( $row{'t/unit/a.t'}[7], 't/unit/c.t', 'a is covered by c' );
    is( $row{'t/unit/c.t'}[7], 't/unit/a.t', 'and c by a' );
    is( $row{'t/unit/b.t'}[7], '-',          'b has unique lines: no merge suggestion' );
    is( $row{'t/tools/d.t'}[7], '-', 'a file that covered nothing is not "covered by" anything' );
    my ( $e, $es ) = tree(qw(t/unit/x/a.t t/unit/y/b.t));
    measured( $e, 't/unit/x/a.t', 'pass', 1, "line\tlib/x.pm\t1" );
    measured( $e, 't/unit/y/b.t', 'pass', 1, "line\tlib/x.pm\t1", "line\tlib/x.pm\t2" );
    my ( undef, $o2 ) = unique( $e, '--siblings' );
    my %r2 = ranked($o2);
    is( $r2{'t/unit/x/a.t'}[7], '-', 'a superset in ANOTHER directory is not a merge target' );
};

subtest 'the header says how many files are measured and current, stale and not yet measured, in all and per tier' => sub {
    my ( undef, $out ) = unique($d);
    my ($head) = split /\n/, $out;
    is(
        $head,
        '# coverage store: 4 of 4 test files measured and current, 0 stale, 0 not yet measured'
            . ' (unit: 3 current, 0 stale, 0 not measured; tools: 1 current, 0 stale, 0 not measured)',
        'every file is current'
    );
    my ( $e, $es ) = tree(qw(t/unit/a.t t/unit/b.t t/unit/c.t t/tools/d.t t/tools/e.t t/integration/f.t t/lint/g.t));
    measured( $e, 't/unit/a.t',  'pass', 4, "line\tlib/x.pm\t1" );
    measured( $e, 't/unit/b.t',  'pass', 4, "line\tlib/x.pm\t2" );
    measured( $e, 't/tools/d.t', 'pass', 4, "line\tlib/y.pm\t1" );
# a's test file changes (stale); b's source changes (stale); c, e and f were never measured; g is a lint
    spit( "$e/t/unit/a.t", "print qq{changed\\n};\n" );
    spit( "$e/lib/x.pm",   "package x;\nsub more { 1 }\n1;\n" );
    my ( undef, $o ) = unique($e);
    ($head) = split /\n/, $o;
    is(
        $head,
        '# coverage store: 1 of 6 test files measured and current, 2 stale, 3 not yet measured'
            . ' (unit: 0 current, 2 stale, 1 not measured; tools: 1 current, 0 stale, 1 not measured; integration: 0 current, 0 stale, 1 not measured)',
        'a changed test file and a changed source are stale; the unmeasured are counted; lint is not'
    ) or diag($o);
    my %row = ranked($o);
    is_deeply( [ sort keys %row ], ['t/tools/d.t'], 'only the current set is ranked: a stale set is never used' );
};

subtest '--dir ranks one directory and says whether it is complete' => sub {
    my ( $e, $es ) = tree(qw(t/unit/m/p.t t/unit/m/q.t t/unit/n/r.t t/unit/n/s.t t/unit/top.t));
    measured( $e, 't/unit/m/p.t', 'pass', 1, "line\tlib/x.pm\t1", "line\tlib/x.pm\t2" );
    measured( $e, 't/unit/m/q.t', 'pass', 1, "line\tlib/x.pm\t1" );
    measured( $e, 't/unit/n/r.t', 'pass', 1, "line\tlib/x.pm\t1", "line\tlib/x.pm\t9" );
    measured( $e, 't/unit/top.t', 'pass', 1, "line\tlib/x.pm\t1" );
    my ( $rc, $out ) = unique( $e, '--dir', 't/unit/m' );
    is( $rc, 0, 'exit 0' ) or diag($out);
    my ($head) = split /\n/, $out;
    is( $head, '# t/unit/m: 2 current, 0 stale, 0 not measured; complete: yes', 'the directory is complete' );
    my %row = ranked($out);
    is_deeply( [ sort keys %row ], [qw(t/unit/m/p.t t/unit/m/q.t)], 'only its files are ranked' );
    is_deeply( [ @{ $row{'t/unit/m/p.t'} }[ 3, 4 ] ], [ 1, 0 ], 'unique among the files of the directory: line 2 is p\'s alone' );
    is_deeply( [ @{ $row{'t/unit/m/q.t'} }[ 3, 4 ] ], [ 0, 0 ], '...and line 1 is not q\'s alone (p holds it); r and top, elsewhere, do not count' );
    ( $rc, $out ) = unique( $e, '--dir', 't/unit/n/' );
    ($head) = split /\n/, $out;
    is( $head, '# t/unit/n: 1 current, 0 stale, 1 not measured; complete: no', 'a directory with a file not yet measured is not complete (a trailing slash is allowed)' );
    spit( "$e/lib/x.pm", "package x;\nsub more { 1 }\n1;\n" );
    ( undef, $out ) = unique( $e, '--dir', 't/unit/m' );
    ($head) = split /\n/, $out;
    is( $head, '# t/unit/m: 0 current, 2 stale, 0 not measured; complete: no', 'a directory whose sources changed is not complete' );
    is_deeply( [ ranked($out) ], [], '...and ranks nothing' );
    ( $rc, $out ) = unique( $e, '--dir', 't/unit/nothing' );
    is( $rc, 2, 'a directory with no test files: exit 2' );
    like( $out, qr/no test files under t\/unit\/nothing/, '...and says so' );
};

subtest 'usage' => sub {
    my $r = run_child( [ $^X, "$root/tools/coverage-unique.pl" ], stderr => 'merge' );
    is( $r->{status} >> 8, 2, 'no STORE: exit 2' );
    like( $r->{out}, qr/usage:/, '...with the usage line' );
    $r = run_child( [ $^X, "$root/tools/coverage-unique.pl", "$tmp/none" ], stderr => 'merge' );
    is( $r->{status} >> 8, 2, 'a STORE with no sets: exit 2' );
    like( $r->{out}, qr/no sets in/, '...and says so' );
    $r = run_child( [ $^X, "$root/tools/coverage-unique.pl", '--bogus', "$d/store" ], stderr => 'merge' );
    is( $r->{status} >> 8, 2, 'an unknown option: exit 2' );
};

subtest 'the extractor writes the covered lines and branches of production code only, under the options the run uses' => sub {
    # The options are the run's own, read from the script.
    my $script     = slurp("$root/tools/coverage-per-file.sh");
    my ($criteria) = $script =~ /^CRITERIA="([^"]+)"$/m;
    my ($select)   = $script =~ /^SELECT='([^']+)'$/m;
    ok( $criteria && $select, 'the run names its criteria and its selection' ) or return;
    is( $criteria, $CoverStore::CRITERIA, q{the run collects the criteria the store stamps} );
    my $w = "$tmp/repo";
    spit( "$w/lib/Fx.pm", "package Fx;\nsub pick {\n    my (\$v) = \@_;\n    if (\$v) { return 'yes' }\n    return 'no';\n}\nsub never { return 'unused' }\n1;\n" );
    spit( "$w/tools/child.pl", "print qq{child\\n};\nmy \$x = 1;\n" );
    spit( "$w/other/skip.pm",  "package skip;\nsub s { 1 }\n1;\n" );
    spit( "$w/t/lib/Help.pm",  "package Help;\nsub h { 1 }\n1;\n" );
    spit(
        "$w/t/run.t",
        "use lib 'lib'; use lib 't/lib';\nuse Fx; use Help; use lib 'other'; require skip;\nprint Fx::pick(1), qq{\\n};\nHelp::h();\nskip::s();\n"
            . "chdir '/'; system( \$^X, '$w/tools/child.pl' );\n"
    );
    my $db = "$tmp/cover_db";
    my $o  = "-MDevel::Cover=-db,$db,-silent,1,-dir,$w,-coverage,$criteria,$select";
    my $r = run_child( [ 'sh', '-c', "cd '$w' && PERL5OPT='$o' $^X t/run.t" ], stderr => 'merge' );
    is( $r->{status}, 0, 'the fixture ran under Devel::Cover' ) or diag( $r->{out} );
    my $out = "$tmp/set.tsv";
    my $e = run_child( [ 'sh', '-c', "cd '$w' && $^X '$root/tools/coverage-extract.pl' '$db' '$out' '$w'" ], stderr => 'merge' );
    is( $e->{status}, 0, 'coverage-extract.pl exits 0' ) or diag( $e->{out} );
    open my $f, '<', $out or die "$out: $!";
    my @rows = <$f>;
    close $f;
    chomp @rows;
    my %got = map { $_ => 1 } @rows;
    ok( $got{"line\tlib/Fx.pm\t4"}, 'the line that ran is in the set' ) or diag( join "\n", @rows );
    ok( !$got{"line\tlib/Fx.pm\t5"},     'the line past the early return is not' );
    ok( !$got{"line\tlib/Fx.pm\t7"},     'the sub nobody called is not' );
    ok( $got{"branch\tlib/Fx.pm\t4:0"},  'the branch arm that ran is in the set' );
    ok( !$got{"branch\tlib/Fx.pm\t4:1"}, 'the arm that did not run is not' );
    ok( $got{"line\ttools/child.pl\t2"}, 'a child that ran from another directory by its full path is in the set' );
    is( scalar( grep { !/^(?:line|branch)\t(?:lib\/Fx\.pm|tools\/child\.pl)\t\d+(?::\d+)?$/ } @rows ), 0, 'every row is kind, a selected repository path, an item: no t/ file, no other/ file' ) or diag( join "\n", @rows );
    my @sorted = sort { ( split /\t/, $a )[0] cmp( split /\t/, $b )[0] } @rows;
    is_deeply( [ map { ( split /\t/ )[0] } @rows ], [ map { ( split /\t/ )[0] } @sorted ], 'rows are grouped by kind' );
    spit(
        "$tmp/crit.pl",
        "use Devel::Cover::DB;\nmy \$db = Devel::Cover::DB->new( db => \$ARGV[0] )->merge_runs;\nmy \$f = \$db->cover->file('lib/Fx.pm');\n"
            . "print join( ',', grep { \$f->\$_ } qw(statement branch condition subroutine pod) ), qq{\\n};\n"
    );
    my $c = run_child( [ 'sh', '-c', "cd '$w' && $^X '$tmp/crit.pl' '$db'" ], stderr => 'merge' );
    like( $c->{out}, qr/^statement,branch(?:,condition)?\n$/, q{the database holds statement and branch (and condition where the code has one), no subroutine, pod or time} ) or diag( $c->{out} );
    my $bad = run_child( [ $^X, "$root/tools/coverage-extract.pl", "$tmp/nope", "$tmp/x.tsv" ], stderr => 'merge' );
    is( $bad->{status} >> 8, 2, 'a missing database is exit 2' );
};

done_testing;
