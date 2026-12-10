#!/usr/bin/perl
# SM1558: THE COVERAGE STORE KEEPS EACH TEST FILE'S SET WITH A KEY, AND A FILE IS CURRENT ONLY WHILE THE KEY MATCHES.
#
# tools/lib/CoverStore.pm (and its command line, tools/coverage-store.pl) keeps, beside each test file's set of
# covered items, a stamp: the sha256 of the test file, of every source file the set touches, the criteria, the
# result and the seconds. A file is current when all of them still match the tree. A set with no whole stamp is
# never read. The store is written atomically. A plan measures never-measured files first, then changed ones,
# cheapest known first, and skips the current ones. Driven on hand-made fixtures: no Devel::Cover runs here.
#
# Sabotage: make file_state in CoverStore.pm compare only the test file's hash (delete the loop over the
# sources) and the "a changed source makes the file stale" subtest fails.
use strict;
use warnings;
use Test::More;
use Digest::SHA qw(sha256_hex);
use File::Temp  qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../tools/lib";
use TestHelper qw(repo_root run_child);
use CoverStore qw(sha256_file id_of read_stamp file_state plan save test_files);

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

# A tree of two sources and test files, and an empty store. Each call is its own tree.
my $n = 0;

sub fixture {
    my $d = "$tmp/f" . $n++;
    spit( "$d/lib/X.pm",             "package X;\n1;\n" );
    spit( "$d/lib/Y.pm",             "package Y;\n1;\n" );
    spit( "$d/t/unit/a.t",           "print qq{ok\\n};\n" );
    spit( "$d/t/unit/b.t",           "print qq{ok b\\n};\n" );
    spit( "$d/t/tools/c.t",          "print qq{ok c\\n};\n" );
    spit( "$d/t/lint/z.t",           "print qq{lint\\n};\n" );
    spit( "$d/t/tiers/monthly.list", "# the monthly tier\nt/tools/m.t   # slow\n" );
    spit( "$d/t/tools/m.t",          "print qq{monthly\\n};\n" );
    system( 'mkdir', '-p', "$d/store/sets" );
    return ( $d, "$d/store" );
}

# Measure FILE as the run would: the extractor's set, then the store's save.
sub measure {
    my ( $d, $store, $file, $result, $secs, @rows ) = @_;
    my $part = "$store/sets/." . id_of($file) . '.tsv.part';
    spit( $part, join '', map { "$_\n" } @rows );
    save( $store, $d, $file, $part, $result, $secs );
    return;
}

sub state_of {
    my ( $d, $store, $file ) = @_;
    my ($s) = file_state( $store, $d, $file );
    return $s;
}

subtest 'the key holds the hashes, the criteria, the result and the seconds' => sub {
    my ( $d, $store ) = fixture();
    measure( $d, $store, 't/unit/a.t', 'pass', 12, "line\tlib/X.pm\t2", "line\tlib/X.pm\t1", "branch\tlib/Y.pm\t3:0" );
    my $stamp = slurp("$store/sets/t__unit__a.t.stamp");
    my @l     = split /\n/, $stamp;
    is( $l[0], 'test' . "\t" . sha256_hex( slurp("$d/t/unit/a.t") ), 'the sha256 of the test file' );
    is( $l[1], "criteria\tstatement,branch,condition",               'the criteria' );
    is( $l[2], "result\tpass",                                       'the result' );
    is( $l[3], "secs\t12",                                           'the seconds' );
    is_deeply(
        [ @l[ 4 .. $#l ] ],
        [ "source\tlib/X.pm\t" . sha256_hex( slurp("$d/lib/X.pm") ), "source\tlib/Y.pm\t" . sha256_hex( slurp("$d/lib/Y.pm") ), 'end' ],
        'the sha256 of each source the set touches, once each, and the end line last'
    ) or diag($stamp);
    is( slurp("$store/sets/t__unit__a.t.tsv"), "line\tlib/X.pm\t2\nline\tlib/X.pm\t1\nbranch\tlib/Y.pm\t3:0\n", 'the set is stored as the extractor wrote it' );
    my @dots = glob("$store/sets/.*.part");
    is_deeply( \@dots, [], 'nothing half-written is left beside them' );
    is( state_of( $d, $store, 't/unit/a.t' ), 'current', 'the file is current once saved' );
    is( sha256_file("$d/nope"),               undef,     'no hash for a missing file' );
};

subtest 'a changed test file makes the file stale; so does a changed source' => sub {
    my ( $d, $store ) = fixture();
    measure( $d, $store, 't/unit/a.t', 'pass', 5, "line\tlib/X.pm\t1" );
    is( state_of( $d, $store, 't/unit/a.t' ), 'current', 'current as measured' );
    spit( "$d/lib/Y.pm", "package Y;\nsub more { 1 }\n1;\n" );
    is( state_of( $d, $store, 't/unit/a.t' ), 'current', 'a source the set does not touch changed: still current' );
    spit( "$d/lib/X.pm", "package X;\nsub more { 1 }\n1;\n" );
    is( state_of( $d, $store, 't/unit/a.t' ), 'stale', 'a source the set touches changed: stale' );
    spit( "$d/lib/X.pm", "package X;\n1;\n" );
    is( state_of( $d, $store, 't/unit/a.t' ), 'current', '...and current again when it is as it was' );
    spit( "$d/t/unit/a.t", "print qq{changed\\n};\n" );
    is( state_of( $d, $store, 't/unit/a.t' ), 'stale', 'the test file changed: stale' );
    measure( $d, $store, 't/unit/a.t', 'pass', 6, "line\tlib/X.pm\t1" );
    is( state_of( $d, $store, 't/unit/a.t' ), 'current', 'measured again: current' );
    unlink "$d/lib/X.pm";
    is( state_of( $d, $store, 't/unit/a.t' ), 'stale', 'a source that is gone: stale' );
};

subtest 'a set with no whole key is never current' => sub {
    my ( $d, $store ) = fixture();
    is( state_of( $d, $store, 't/unit/b.t' ), 'new', 'no set: never measured' );
    spit( "$store/sets/t__unit__b.t.tsv", "line\tlib/X.pm\t1\n" );
    is( state_of( $d, $store, 't/unit/b.t' ), 'new', 'a set with no stamp is not read as measured' );
    spit( "$store/sets/t__unit__b.t.stamp", "test\t" . sha256_hex( slurp("$d/t/unit/b.t") ) . "\ncriteria\tstatement,branch,condition\nresult\tpass\nsecs\t3\n" );
    is( state_of( $d, $store, 't/unit/b.t' ), 'new', 'a stamp cut short (no end line) is not whole' );
    spit( "$store/sets/t__unit__b.t.stamp", slurp("$store/sets/t__unit__b.t.stamp") . "end\n" );
    is( state_of( $d, $store, 't/unit/b.t' ), 'current', 'the whole stamp makes it current' );
    spit( "$store/sets/t__unit__b.t.stamp", "test\t" . sha256_hex( slurp("$d/t/unit/b.t") ) . "\ncriteria\tstatement,branch\nresult\tpass\nsecs\t3\nend\n" );
    is( state_of( $d, $store, 't/unit/b.t' ), 'stale', 'a set measured with other criteria is stale' );
    unlink "$store/sets/t__unit__b.t.tsv";
    is( state_of( $d, $store, 't/unit/b.t' ), 'new', 'a stamp whose set is gone is not measured' );
    is( scalar read_stamp( $store, q{t/unit/zzz.t} ), undef, q{no stamp, no hash} );
};

subtest 'a write puts the set and the stamp in place at once, stamp last, and a re-measure replaces both' => sub {
    my ( $d, $store ) = fixture();
    measure( $d, $store, 't/unit/a.t', 'pass', 5, "line\tlib/X.pm\t1" );
    measure( $d, $store, 't/unit/a.t', 'fail', 9, "line\tlib/X.pm\t1", "line\tlib/X.pm\t2" );
    my $cur = read_stamp( $store, q{t/unit/a.t} );
    is( $cur->{result},                        q{fail}, 'the new stamp is the one read' );
    is( slurp("$store/sets/t__unit__a.t.tsv"), "line\tlib/X.pm\t1\nline\tlib/X.pm\t2\n", 'and the new set' );
    my $e = eval { save( $store, $d, 't/unit/nope.t', "$store/sets/.nope.part", 'pass', 1 ); 1 };
    ok( !$e, 'a save with no set to put in place dies' );
    ok( !-e "$store/sets/t__unit__nope.t.stamp", '...and leaves no stamp' );
};

subtest 'the plan: current files are skipped; never measured first, then changed, cheapest known first' => sub {
    my ( $d, $store ) = fixture();
    for my $f (qw(d e f g h)) { spit( "$d/t/unit/$f.t", "print qq{$f\\n};\n" ) }
    my @all = ( test_files($d) );
    is_deeply( [@all], [qw(t/tools/c.t t/unit/a.t t/unit/b.t t/unit/d.t t/unit/e.t t/unit/f.t t/unit/g.t t/unit/h.t)], 'the tiers measured, no lint, no monthly file' );
# a, b, c are measured; then b and c change; h, g are slow changed files with known seconds
    measure( $d, $store, 't/unit/a.t',  'pass',  4,    "line\tlib/X.pm\t1" );
    measure( $d, $store, 't/unit/b.t',  'pass',  50,   "line\tlib/X.pm\t1" );
    measure( $d, $store, 't/tools/c.t', 'pass',  7,    "line\tlib/Y.pm\t1" );
    measure( $d, $store, 't/unit/g.t',  'pass',  9,    "line\tlib/Y.pm\t1" );
    measure( $d, $store, q{t/unit/h.t}, q{pass}, q{-}, "line\tlib/Y.pm\t1" );
    spit( "$d/t/unit/b.t",  "print qq{changed b\\n};\n" );
    spit( "$d/t/tools/c.t", "print qq{changed c\\n};\n" );
    spit( "$d/t/unit/g.t",  "print qq{changed g\\n};\n" );
    spit( "$d/t/unit/h.t",  "print qq{changed h\\n};\n" );
    my $p = plan( $store, $d, @all );
    is_deeply( $p->{current}, ['t/unit/a.t'], 'only a is current' );
    is_deeply(
        $p->{todo},
        [qw(t/unit/d.t t/unit/e.t t/unit/f.t t/tools/c.t t/unit/g.t t/unit/b.t t/unit/h.t)],
        'never measured first (d e f, by name), then changed, cheapest known first (c 7 s, g 9 s, b 50 s), a file with no known seconds (h) last'
    ) or diag( join ' ', @{ $p->{todo} } );
    is( "$p->{new}/$p->{stale}", '3/4', 'three never measured, four changed' );
    my $e = tempdir( DIR => $tmp, CLEANUP => 1 );
    is_deeply( plan( $e, $d, 't/unit/a.t' )->{todo}, ['t/unit/a.t'], 'an empty store: everything is never measured' );
};

subtest 'the command line: list, plan and save' => sub {
    my ( $d, $store ) = fixture();
    my $r = run_child( [ $^X, "$root/tools/coverage-store.pl", 'list', $d, 'unit' ], stderr => 'merge' );
    is( $r->{out}, "t/unit/a.t\nt/unit/b.t\n", 'list: the files of one tier' );
    $r = run_child( [ $^X, "$root/tools/coverage-store.pl", 'list', $d, 'lint' ], stderr => 'merge' );
    is( $r->{status} >> 8, 2, 'list: lint is not a measured tier' );
    like( $r->{out}, qr/'lint' is not a measured tier/, '...and says so' );
    spit( "$store/sets/.t__unit__a.t.tsv.part", "line\tlib/X.pm\t1\n" );
    $r = run_child( [ $^X, "$root/tools/coverage-store.pl", 'save', $store, $d, 't/unit/a.t', "$store/sets/.t__unit__a.t.tsv.part", 'pass', 8 ], stderr => 'merge' );
    is( $r->{status},                         0, 'save: exit 0' ) or diag( $r->{out} );
    is( state_of( $d, $store, 't/unit/a.t' ), 'current', '...and the file is current' );
    $r = run_child( [ $^X, "$root/tools/coverage-store.pl", 'plan', $store, $d, "$d/todo.list" ], stdin => "t/unit/a.t\nt/unit/b.t\nt/tools/c.t\n", stderr => 'merge' );
    is( $r->{out}, "1 2 0\n", 'plan: prints current, never measured and changed' );
    is( slurp("$d/todo.list"), "t/tools/c.t\nt/unit/b.t\n", '...and writes the files to measure, in order' );
    $r = run_child( [ $^X, "$root/tools/coverage-store.pl", 'frob' ], stderr => 'merge' );
    is( $r->{status} >> 8, 2, 'a bad command: exit 2' );
    like( $r->{out}, qr/usage:/, '...with the usage line' );
};

done_testing;
