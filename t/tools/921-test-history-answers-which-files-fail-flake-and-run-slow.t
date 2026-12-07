#!/usr/bin/perl
# SM1548: tools/test-history.pl answers, from the store's rows: which files never failed in N days,
# which failed (how often, on which commits), the slowest files, the files that failed and then
# passed on the same commit (flakes), and one file's own record - and the store keeps 180 days.
#
# A small fixture store, with the clock fixed at 2026-12-07 12:00 UTC (LAZYSITE_TEST_HISTORY_NOW).
#
# Sabotage: count only `fail` in `failures` (not `timeout`) and t/hang.t drops out; compare the
# commits of a flake as a whole run rather than a file's own and t/flaky.t's pair is lost.
use strict;
use warnings;
use Test::More;
use File::Temp  qw(tempdir);
use File::Path  qw(make_path);
use File::Copy  qw(copy);
use Digest::MD5 qw(md5_hex);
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
sub slurp { open my $f, '<', $_[0] or return ''; local $/; my $t = <$f>; close $f; $t }
sub th {
    my ( $store, @a ) = @_;
    my $r = run_child( [ $^X, $tool, '--store', $store, @a ], stderr => 'merge' );
    return ( $r->{status} >> 8, $r->{out} );
}
sub row {
    my @f = @_;
    $f[7] = sprintf( "%.3f", $f[7] ) if $f[7] =~ /^[\d.]+$/;
    return join( "\t", @f ) . "\n";
}

# ts kind host commit file result tests secs
my $store = "$d/store";
make_path($store);
spit( "$store/2026-05.tsv", row( '2026-05-20T01:00:00Z', 'nightly', 'b1', 'c0ffee000001', 't/ancient.t', 'fail', 3, 1.5 ) );
spit( "$store/2026-06.tsv",
    row( '2026-06-05T01:00:00Z', 'nightly', 'b1', 'c0ffee000002', 't/old.t', 'fail', 4, 2 )
        . row( '2026-06-15T01:00:00Z', 'nightly', 'b1', 'c0ffee000003', 't/old.t', 'fail', 4, 2 ) );
spit( "$store/2026-11.tsv",
    row( '2026-11-05T01:00:00Z', 'nightly', 'b1', '1111111111aa', 't/stable.t', 'pass', 5, 1 )
        . row( '2026-11-20T01:00:00Z', 'nightly', 'b1', '2222222222bb', 't/stable.t', 'pass', 5, 1 )
        . row( '2026-11-20T01:00:00Z', 'nightly', 'b1', '2222222222bb', 't/broken.t', 'fail', 4, 3 ) );
spit( "$store/2026-12.tsv",
    row( '2026-12-01T01:00:00Z', 'nightly', 'b1', '3333333333cc', 't/stable.t', 'pass', 5, 1 )
        . row( '2026-12-01T01:00:00Z', 'nightly', 'b1', '3333333333cc', 't/broken.t', 'fail', 4, 3 )
        . row( '2026-12-02T09:00:00Z', 'local', 'ai-dev', '3333333333cc', 't/broken.t', 'fail', 4, 4 )
        . row( '2026-12-03T09:00:00Z', 'branch', 'b1', '4444444444dd', 't/broken.t', 'pass', 4, 3 )
        . row( '2026-12-03T10:00:00Z', 'local', 'ai-dev', '5555555555ee', 't/flaky.t', 'fail', 2, 9 )
        . row( '2026-12-03T10:30:00Z', 'branch', 'b1', '5555555555ee', 't/flaky.t', 'pass', 2, 10 )
        . row( '2026-12-04T10:00:00Z', 'branch', 'b1', '6666666666ff', 't/other.t', 'pass', 2, 10 )
        . row( '2026-12-04T10:30:00Z', 'local', 'ai-dev', '6666666666ff', 't/other.t', 'fail', 2, 10 )
        . row( '2026-12-05T10:00:00Z', 'gate', 'ai-dev', '7777777777aa', 't/hang.t', 'timeout', '-', 900 )
        . row( '2026-12-05T10:00:00Z', 'gate', 'ai-dev', '7777777777aa', 't/slow.t', 'pass', 9, 200 )
        . row( '2026-12-06T10:00:00Z', 'nightly', 'b1', '8888888888bb', 't/slow.t', 'pass', 9, 100 )
        . row( '2026-12-06T10:00:00Z', 'nightly', 'b1', '8888888888bb', 't/fast.t', 'pass', 1, 0.01 )
        . row( '2026-12-06T10:00:00Z', 'nightly', 'b1', '8888888888bb', 't/noclock.t', 'pass', '-', '-' )
        . row( '2026-12-06T10:00:00Z', 'nightly', 'b1', '8888888888bb', 't/skipper.t', 'skip', 0, '-' )
        . "this line is not a row\n" );

my @before = map { md5_hex( slurp($_) ) } sort glob("$store/*.tsv");

# never-failed DAYS: ran in the window and never failed in it.
{
    my ( $rc, $o ) = th( $store, 'never-failed', 30 );
    is( $rc, 0, 'never-failed runs' ) or diag($o);
    like( $o, qr/^\d+ of \d+ files that ran in the last 30 days never failed/m, 'a heading says how many' );
    like( $o, qr{^t/stable\.t\s+2 runs  last 2026-12-01$}m, 'a file that always passed, with its runs and its last day' );
    like( $o, qr{^t/fast\.t\s}m,    'another' );
    like( $o, qr{^t/skipper\.t\s}m, 'a skip is not a failure' );
    unlike( $o, qr{t/broken\.t}, 'a file that failed in the window is not listed' );
    unlike( $o, qr{t/hang\.t},   'a timeout is a failure' );
    unlike( $o, qr{t/flaky\.t}, 'a file that failed once and passed after is not "never failed"' );
    unlike( $o, qr{t/old\.t}, 'a file that did not run in the window is not listed' );
    my ( undef, $o5 ) = th( $store, 'never-failed', 5 );
    like( $o5, qr{^t/broken\.t\s+1 runs  last 2026-12-03$}m, 'a window of 5 days sees only its own rows: broken.t passed in it' );
    unlike( $o5, qr{t/hang\.t}, 'and still not the file that timed out in it' );
    my ( $rcx, $ox ) = th( $store, 'never-failed' );
    is( $rcx, 2, 'DAYS is required' );
    ( $rcx, $ox ) = th( $store, 'never-failed', 'lots' );
    is( $rcx, 2, 'and must be a number' );
}

# failures [DAYS]
{
    my ( $rc, $o ) = th( $store, 'failures' );
    is( $rc, 0, 'failures runs' ) or diag($o);
    like( $o, qr/^4 files failed in the last 30 days \(of 9 that ran\)$/m, 'the heading: 4 failed of 9 that ran, in 30 days' ) or diag($o);
    my @f = $o =~ m{^(t/\S+)\s+\d+ failures}mg;
    is( $f[0], 't/broken.t', 'the most failures first' );
    like( $o, qr{^t/broken\.t\s+3 failures in 4 runs  last 2026-12-02  commits: 3333333333cc \(2\), 2222222222bb \(1\)$}m,
        'a file: 3 failures in 4 runs, the last day, and each commit with its count' ) or diag($o);
    like( $o, qr{^t/hang\.t\s+1 failures in 1 runs .* commits: 7777777777aa \(1\)$}m, 'a timeout is a failure' );
    unlike( $o, qr{t/old\.t}, 'a failure outside the window is not in it' );
    my ( undef, $all ) = th( $store, 'failures', 200 );
    like( $all, qr{^t/old\.t\s+2 failures in 2 runs}m, 'in a window of 200 days, both June rows appear' );
    unlike( $all, qr{t/ancient\.t}, '...but not what the 180 days dropped (that row was never in the window)' );
}

# slowest [N]
{
    my ( $rc, $o ) = th( $store, 'slowest', 3 );
    is( $rc, 0, 'slowest runs' ) or diag($o);
    my @f = $o =~ m{^(t/\S+)\s+mean}mg;
    is( "@f", 't/hang.t t/slow.t t/other.t', 'the 3 slowest by mean seconds' ) or diag($o);
    like( $o, qr{^t/slow\.t\s+mean\s+150\.00 s  max\s+200\.00 s\s+2 runs$}m, 'with mean, max and runs' ) or diag($o);
    my ( undef, $all ) = th( $store, 'slowest' );
    unlike( $all, qr{t/noclock\.t}, 'a file with no time is not ranked' );
    unlike( $all, qr{t/skipper\.t}, 'nor a skip' );
    like( $all, qr/^the \d+ slowest of 9 files with a time/m, 'the default is 20, of the files that have a time' ) or diag($all);
}

# flaky
{
    my ( $rc, $o ) = th( $store, 'flaky' );
    is( $rc, 0, 'flaky runs' ) or diag($o);
    like( $o, qr{^1 file/commit pairs failed and then passed}m, 'one pair' ) or diag($o);
    like( $o, qr{^t/flaky\.t\s+commit 5555555555ee  fail\@local/ai-dev pass\@branch/b1$}m, 'failed then passed on the same commit, with where each ran' ) or diag($o);
    unlike( $o, qr{t/broken\.t}, 'failed on one commit and passed on the NEXT is a fix, not a flake' );
    unlike( $o, qr{t/other\.t}, 'passed then failed on one commit is not "failed then passed"' );
}

# file PATH
{
    my ( $rc, $o ) = th( $store, 'file', 't/broken.t' );
    is( $rc, 0, 'file runs' ) or diag($o);
    my @lines = grep { /^2026/ } split /\n/, $o;
    is( scalar @lines, 4, 'its 4 rows, in time order' ) or diag($o);
    like( $lines[0], qr/^2026-11-20T01:00:00Z  nightly\s+b1\s+2222222222bb\s+fail\s+4 tests\s+3\.000 s$/, 'a row: when, kind, host, commit, result, tests, seconds' ) or diag( $lines[0] );
    like( $o, qr{^t/broken\.t: 4 runs \(1 pass, 3 fail\), mean 3\.25 s$}m, 'and a summary line' );
    my ( undef, $o2 ) = th( $store, 'file', './t/broken.t' );
    like( $o2, qr{4 runs}, 'a leading ./ is ignored' );
    my ( undef, $none ) = th( $store, 'file', 't/not-there.t' );
    like( $none, qr{^t/not-there\.t: no rows$}m, 'a file with no rows says so' );
}

# Queries read, they never write.
is_deeply( [ map { md5_hex( slurp($_) ) } sort glob("$store/*.tsv") ], \@before, 'no query changed the store' );

# A store that is not there.
{
    my ( $rc, $o ) = th( "$d/nowhere", 'failures' );
    is( $rc, 0, 'an empty history is not an error' );
    like( $o, qr/^0 files failed/m, 'and says so' );
    ( $rc, $o ) = th( $store, 'frobnicate' );
    is( $rc, 2, 'an unknown question is a usage error' );
    like( $o, qr/usage: test-history\.pl/, 'with the usage' );
}

# 180 days: 2026-12-07 12:00 less 180 days is 2026-06-10 12:00.
{
    my $s2 = "$d/store2";
    make_path($s2);
    copy( $_, "$s2/" ) for glob("$store/*.tsv");
    my ( $rc, $o ) = th( $s2, 'prune' );
    is( $rc, 0, 'prune runs' ) or diag($o);
    like( $o, qr/^pruned 2 rows older than 180 days/, 'it drops the May row and the 5 June row' ) or diag($o);
    ok( !-e "$s2/2026-05.tsv", 'a month wholly older than the cut goes' );
    is( slurp("$s2/2026-06.tsv"), row( '2026-06-15T01:00:00Z', 'nightly', 'b1', 'c0ffee000003', 't/old.t', 'fail', 4, 2 ), 'the month the cut falls in loses only its older rows' );
    is( slurp("$s2/2026-12.tsv"), slurp("$store/2026-12.tsv"), 'a newer month is not touched' );
    ( $rc, $o ) = th( $s2, 'prune' );
    like( $o, qr/^pruned 0 rows/, 'pruning again drops nothing' );

    # A write prunes: record-log on the real clock of the fixture.
    my $s3 = "$d/store3";
    make_path($s3);
    copy( $_, "$s3/" ) for glob("$store/*.tsv");
    spit( "$d/run.log", "t/new.t .. ok\n" );
    ( $rc, $o ) = th( $s3, 'record-log', '--kind', 'local', '--host', 'ai-dev', '--commit', '9999999999ab', "$d/run.log" );
    is( $rc, 0, 'record-log runs' ) or diag($o);
    ok( !-e "$s3/2026-05.tsv", 'a write prunes the month wholly older than 180 days' );
    unlike( slurp("$s3/2026-06.tsv"), qr/2026-06-05/, '...and the older rows of the month the cut falls in' );
    like( slurp("$s3/2026-12.tsv"), qr{^2026-12-07T12:00:00Z\tlocal\tai-dev\t9999999999ab\tt/new\.t\tpass\t-\t-$}m, 'and the new row is there' );

    # The keep is 180 days unless said otherwise.
    my $s4 = "$d/store4";
    make_path($s4);
    copy( $_, "$s4/" ) for glob("$store/*.tsv");
    local $ENV{LAZYSITE_TEST_HISTORY_DAYS} = 30;
    ( $rc, $o ) = th( $s4, 'prune' );
    ok( !-e "$s4/2026-06.tsv", 'LAZYSITE_TEST_HISTORY_DAYS changes the keep (30 days: June goes)' );
    like( slurp("$s4/2026-11.tsv"), qr/2026-11-20/, 'a row 17 days old stays' );
    unlike( slurp("$s4/2026-11.tsv"), qr/2026-11-05/, 'a row 32 days old goes' );
}

done_testing();
