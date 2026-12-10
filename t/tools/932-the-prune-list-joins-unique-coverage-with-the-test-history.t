#!/usr/bin/perl
# SM1549: THE RELEASE MANAGER'S PRUNE LIST JOINS UNIQUE COVERAGE WITH THE TEST HISTORY.
#
# tools/suite-prune.pl reads the newest unique-coverage TSV (tools/coverage-unique.pl's rows) and the test
# history (SM1548) and prints four sections: candidates (no unique coverage, no failure in 60 days, not a
# risk file; each with merge, monthly or delete and why), kept on risk (the same zero unique coverage, but a
# timing, load, concurrency or integration file: never proposed for deletion), lints (every t/lint/ file,
# with its seconds and last failure), and no history. It removes nothing and exits 0; 2 for a usage error
# or no unique-coverage file.
#
# Driven on a fixture unique TSV and a fixture history store; the clock is LAZYSITE_TEST_HISTORY_NOW.
#
# Sabotage: drop the `$f =~ RISK` branch in suite-prune.pl, so a risk file falls through to the candidates,
# and the "a risk file is never a candidate" subtest fails.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

delete @ENV{qw(LAZYSITE_TEST_HISTORY LAZYSITE_COVERAGE_UNIQUE LAZYSITE_TEST_HISTORY_DAYS)};
my $root = repo_root();
my $tmp  = tempdir( CLEANUP => 1 );
$ENV{LAZYSITE_TEST_HISTORY_NOW} = '2026-12-08T12:00:00Z';

sub spit {
    my ( $p, $t ) = @_;
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
    return;
}

# file lines branches unique_lines unique_branches result secs [covered_by]
my @unique = (
    [ 't/unit/a/01-dup.t',                      40, 6, 0, 0, 'pass', 3 ],
    [ 't/unit/a/02-slow.t',                     40, 6, 0, 0, 'pass', 90 ],
    [ 't/unit/b/01-sub.t',                      10, 2, 0, 0, 'pass', 2, 't/unit/b/02-big.t' ],
    [ 't/unit/b/02-big.t',                      80, 9, 5, 1, 'pass', 8 ],
    [ 't/unit/c/01-failed-lately.t',            12, 1, 0, 0, 'pass', 2 ],
    [ 't/unit/c/02-failed-long-ago.t',          12, 1, 0, 0, 'pass', 2 ],
    [ 't/unit/c/03-branch-only.t',              12, 1, 0, 1, 'pass', 2 ],
    [ 't/integration/01-journey.t',             30, 3, 0, 0, 'pass', 20 ],
    [ 't/unit/d/03-lock-contention.t',          14, 2, 0, 0, 'pass', 2 ],
    [ 't/unit/d/04-bench-render.t',             14, 2, 0, 0, 'pass', 2 ],
    [ 't/lint/01-a-fact.t',                     0,  0, 0, 0, 'pass', 1 ],
    [ 't/lint/02-another-fact.t',               0,  0, 0, 0, 'pass', 1 ],
    [ 't/unit/e/01-never-recorded.t',           5,  0, 0, 0, 'pass', 1 ],
    [ 't/unit/f/01-superset-elsewhere.t',       6,  0, 0, 0, 'pass', 1, 't/unit/g/09-wide.t' ],
    [ 't/unit/h/01-covers-nothing.t',           0,  0, 0, 0, 'pass', 1 ],
    [ 't/unit/i/01-coverage-run-failed.t',      3,  0, 0, 0, 'fail', 4 ],
    [ 't/unit/j/01-no-time.t',                  7,  1, 0, 0, 'pass', 1 ],
);
mkdir "$tmp/cu";
my $tsv = "$tmp/cu/aaaaaaaaaaaa.tsv";
spit( $tsv, "# coverage store: the header line SM1558 adds, which the reader skips\n" . join( '', map { join( "\t", @{$_} ) . "\n" } @unique ) );

# The history: ts kind host commit file result tests secs
my @h = (
    [ '2026-12-07T01:00:00Z', 't/unit/a/01-dup.t',                'pass', 3 ],
    [ '2026-12-06T01:00:00Z', 't/unit/a/01-dup.t',                'pass', 5 ],
    [ '2026-12-07T01:00:00Z', 't/unit/a/02-slow.t',               'pass', 40 ],
    [ '2026-12-07T01:00:00Z', 't/unit/b/01-sub.t',                'pass', 2 ],
    [ '2026-12-07T01:00:00Z', 't/unit/b/02-big.t',                'pass', 8 ],
    [ '2026-11-28T01:00:00Z', 't/unit/c/01-failed-lately.t',      'fail', 2 ],
    [ '2026-12-07T01:00:00Z', 't/unit/c/01-failed-lately.t',      'pass', 2 ],
    [ '2026-08-30T01:00:00Z', 't/unit/c/02-failed-long-ago.t',    'fail', 2 ],
    [ '2026-12-07T01:00:00Z', 't/unit/c/02-failed-long-ago.t',    'pass', 2 ],
    [ '2026-12-07T01:00:00Z', 't/unit/c/03-branch-only.t',        'pass', 2 ],
    [ '2026-12-07T01:00:00Z', 't/integration/01-journey.t',       'pass', 20 ],
    [ '2026-12-07T01:00:00Z', 't/unit/d/03-lock-contention.t',    'pass', 2 ],
    [ '2026-10-01T01:00:00Z', 't/unit/d/04-bench-render.t',       'timeout', 900 ],
    [ '2026-12-07T01:00:00Z', 't/unit/d/04-bench-render.t',       'pass', 2 ],
    [ '2026-12-07T01:00:00Z', 't/lint/01-a-fact.t',               'pass', 1 ],
    [ '2026-10-20T01:00:00Z', 't/lint/02-another-fact.t',         'fail', 2 ],
    [ '2026-12-07T01:00:00Z', 't/lint/02-another-fact.t',         'pass', 4 ],
    [ '2026-12-07T01:00:00Z', 't/unit/f/01-superset-elsewhere.t', 'pass', 1 ],
    [ '2026-12-07T01:00:00Z', 't/unit/h/01-covers-nothing.t',     'pass', 1 ],
    [ '2026-12-07T01:00:00Z', 't/unit/i/01-coverage-run-failed.t', 'pass', 4 ],
);
mkdir "$tmp/store";
my %month;
for my $r (@h) {
    my $m = substr $r->[0], 0, 7;
    $month{$m} .= join( "\t", $r->[0], 'nightly', 'build', 'abc123def456', $r->[1], $r->[2], 5, $r->[3] ) . "\n";
}
spit( "$tmp/store/$_.tsv", $month{$_} ) for keys %month;

sub prune {
    my (@args) = @_;
    my $r = run_child( [ $^X, "$root/tools/suite-prune.pl", @args ], stderr => 'merge' );
    return ( $r->{status} >> 8, $r->{out} );
}

# The text of one section, by the first words of its heading.
sub section {
    my ( $out, $name ) = @_;
    my ($s) = $out =~ /^== \Q$name\E .*?\n(.*?)(?=^== |\z)/ms;
    return defined $s ? $s : '';
}

my ( $rc, $out ) = prune( '--unique', $tsv, '--store', "$tmp/store" );
is( $rc, 0, 'exit 0' ) or diag($out);
my $cand   = section( $out, 'candidates' );
my $risk   = section( $out, 'kept on risk' );
my $lints  = section( $out, 'lints' );
my $nohist = section( $out, 'no history' );

subtest 'candidates, with an action and the reason' => sub {
    like( $cand, qr{^t/unit/a/01-dup\.t\s+delete\s+cheap}m,          'a cheap file the others cover is a delete' ) or diag($out);
    like( $cand, qr{^t/unit/a/02-slow\.t\s+monthly\s+it costs 40\.0 s}m, 'a slow one is monthly, with its cost' );
    like( $cand, qr{^t/unit/b/01-sub\.t\s+merge\s+t/unit/b/02-big\.t in the same directory}m, 'a sibling that covers a superset: merge, naming it' );
    like( $cand, qr{^t/unit/h/01-covers-nothing\.t\s+delete\s+it covers no production code}m, 'a file that covers no production code is a delete' );
    like( $cand, qr{^t/unit/f/01-superset-elsewhere\.t\s+delete}m, 'a superset in ANOTHER directory is not a merge' );
    unlike( $cand, qr{01-superset-elsewhere\.t\s+merge}, '...so it is never offered as one' );
    like( $cand, qr{^t/unit/c/02-failed-long-ago\.t\s+\w+}m, 'a failure older than 60 days does not stop a candidate' );
    unlike( $cand, qr{01-failed-lately}, 'a failure 10 days ago does: not a candidate' );
    unlike( $cand, qr{^t/unit/b/02-big\.t}m, 'a file with unique lines is not a candidate' );
    unlike( $cand, qr{03-branch-only},   'nor one with a unique branch only' );
    unlike( $cand, qr{01-no-history|never-recorded}, 'nor one with no history' );
    unlike( $cand, qr{coverage-run-failed}, 'nor one whose own coverage run failed' );
    my ($n) = $out =~ /^== candidates \((\d+)\)/m;
    is( $n, scalar( () = $cand =~ /^t\//mg ), 'the heading counts the rows' );
};

subtest 'the 60-day failure rule follows --days' => sub {
    my ( undef, $wide ) = prune( '--days', 200, '--unique', $tsv, '--store', "$tmp/store" );
    unlike( section( $wide, 'candidates' ), qr{02-failed-long-ago}, 'with 200 days the August failure counts' );
    my ( undef, $narrow ) = prune( '--days', 5, '--unique', $tsv, '--store', "$tmp/store" );
    like( section( $narrow, 'candidates' ), qr{01-failed-lately}, 'with 5 days the November failure is old enough' );
    like( $out, qr/not listed: 1 failed in the window, 1 whose own coverage run did not pass/, 'the header counts what was left out' );
    my ( $c, $bad ) = prune( '--days', 'x' );
    is( $c, 2, 'a --days that is not a number is a usage error' );
};

subtest 'a risk file is never a candidate' => sub {
    like( $risk, qr{^t/integration/01-journey\.t\s+kept}m,       'an integration file is kept on risk' ) or diag($out);
    like( $risk, qr{^t/unit/d/03-lock-contention\.t\s+kept\s+matches 'lock'}m, 'a lock file is, and says what matched' );
    like( $risk, qr{^t/unit/d/04-bench-render\.t\s+kept\s+matches 'bench'}m, 'a bench file is' );
    like( $risk, qr{04-bench-render\.t.*no failure in the window}m, 'and says it has not failed in the window (the timeout was in October)' );
    for my $f (qw(01-journey 03-lock-contention 04-bench-render)) {
        unlike( $cand, qr{\Q$f\E}, "$f is not in the candidates" );
        unlike( $out, qr{\Q$f\E[^\n]*\b(?:delete|merge)\b}, "$f is never marked delete or merge" );
    }
    unlike( $risk, qr{\bdelete\b}, 'nothing in the risk section proposes a deletion' );
};

subtest 'lints are listed apart, with seconds and last failure' => sub {
    like( $lints, qr{^t/lint/01-a-fact\.t\s+1\.0 s\s+no failure recorded}m, 'a lint that never failed' ) or diag($out);
    like( $lints, qr{^t/lint/02-another-fact\.t\s+3\.0 s\s+last failure 2026-10-20}m, 'a lint with a failure: mean seconds and the date' );
    unlike( $cand . $risk, qr{t/lint/}, 'no lint is a candidate or kept on risk' );
};

subtest 'no history' => sub {
    like( $nohist, qr{^t/unit/e/01-never-recorded\.t$}m, 'a file with no row in the history is listed' );
    unlike( $nohist, qr{01-dup\.t}, 'a file with rows is not' );
    like( $nohist, qr{^t/unit/j/01-no-time\.t$}m, 'a second one, with no row either' );
};

subtest 'it reads and removes nothing, and finds the newest unique file' => sub {
    my $d = "$tmp/newest";
    mkdir $d;
    spit( "$d/old000000000.tsv", "t/unit/old.t\t1\t0\t0\t0\tpass\t1\n" );
    spit( "$d/new000000000.tsv", "t/unit/new.t\t1\t0\t0\t0\tpass\t1\n" );
    utime( 1_700_000_000, 1_700_000_000, "$d/old000000000.tsv" ) or die;
    utime( 1_800_000_000, 1_800_000_000, "$d/new000000000.tsv" ) or die;
    local $ENV{LAZYSITE_COVERAGE_UNIQUE} = $d;
    my ( $c, $o ) = prune( '--store', "$tmp/store" );
    is( $c, 0, 'exit 0 with no --unique' ) or diag($o);
    like( $o, qr{new000000000\.tsv}, 'it read the newest file' );
    like( $o, qr{t/unit/new\.t}, '...and its rows' );
    unlike( $o, qr{t/unit/old\.t}, 'not the older one' );
    ok( -f $tsv && -f "$tmp/store/2026-12.tsv", 'the inputs are still there' );
    local $ENV{LAZYSITE_COVERAGE_UNIQUE} = "$tmp/empty";
    mkdir "$tmp/empty";
    ( $c, $o ) = prune( '--store', "$tmp/store" );
    is( $c, 2, 'no unique-coverage file: exit 2' );
    like( $o, qr/no unique-coverage file/, '...and says so' );
    ( $c, $o ) = prune('--bogus');
    is( $c, 2, 'an unknown argument: exit 2' );
};

done_testing;
