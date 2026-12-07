#!/usr/bin/perl
# SM1548: the build machine's runs (the nightly, the branch runs on aidev-lzs-build-1) are made by
# build-run, which lazysite does not own. Its prove log comes back through build-log, and
# `tools/test-history.pl record-log` turns that log into rows on ai-dev: result from each file's
# line, the test count from the Test Summary Report, the seconds only when prove ran with --timer.
# What a plain log cannot say (the tests of a passing file, any seconds) is recorded as "-".
#
# The excerpts are shaped as prove writes them: `t/x.t ....... ok`, with --timer a `[hh:mm:ss]`
# stamp and `ok  1234 ms`, `skipped: why`, a failed file's name and dots with its status on the
# lines after, the Test Summary Report with Wstat lines, and the Files= line.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
use lib "$FindBin::Bin/../../tools/lib";
require TestHistory::Log;

delete @ENV{ grep { /^LAZYSITE_TEST_/ } keys %ENV };

# build-run's log as the nightly saw it: no --timer.
my $PLAIN = <<'EOT';
t/integration/06-deny-consistency.t ......................................................... ok
t/integration/04-search-index.t ............................................................. ok
[2026-12-07 00:30:04] [INFO] [manager-api] [file-upload] file uploaded path=hello.txt user=testmgr size=12
t/integration/05-brief-sidecar.t ............................................................ skipped: no nginx on this host
t/unit/auth/17-an-actor-is-an-account.t ..................................................... 
Dubious, test returned 1 (wstat 256, 0x100)
Failed 2/6 subtests 
t/unit/lib/52-a-hung-one.t .................................................................. 
Dubious, test returned 124 (wstat 31744, 0x7c00)
Failed 1/1 subtests 
t/unit/lib/53-no-plan.t ..................................................................... No subtests run 
t/unit/lib/54-dies-early.t .................................................................. Dubious, test returned 255 (wstat 65280, 0xff00)
Wide character in print at t/lib/TestHelper.pm line 90.
test-file-limit: t/unit/lib/52-a-hung-one.t ran past its 900 s limit and was killed (LAZYSITE_TEST_FILE_LIMIT overrides)

Test Summary Report
-------------------
t/unit/auth/17-an-actor-is-an-account.t                   (Wstat: 256 (exited 1) Tests: 6 Failed: 2)
  Failed tests:  3, 5
  Non-zero exit status: 1
t/unit/lib/52-a-hung-one.t                                (Wstat: 31744 (exited 124) Tests: 9999 Failed: 1)
  Failed test:  9999
  Non-zero exit status: 124
t/unit/lib/54-dies-early.t                                (Wstat: 65280 (exited 255) Tests: 0 Failed: 0)
  Non-zero exit status: 255
  Parse errors: No plan found in TAP output
Files=2053, Tests=35350, 5338 wallclock secs (27.10 usr 12.09 sys + 16002.93 cusr 2549.64 csys = 18591.76 CPU)
Result: FAIL
EOT

# The same, run with prove --timer.
my $TIMED = <<'EOT';
[00:30:03] t/integration/06-deny-consistency.t .. ok     2412 ms ( 0.02 usr  0.00 sys +  0.61 cusr  0.20 csys =  0.83 CPU)
[00:30:04] t/integration/05-brief-sidecar.t .. skipped: no nginx on this host
[00:30:09] t/unit/lib/55-slow.t .. ok   123456 ms ( 0.02 usr  0.00 sys +  1.61 cusr  0.20 csys =  1.83 CPU)
[00:30:10] t/unit/auth/17-an-actor-is-an-account.t .. 
Dubious, test returned 1 (wstat 256, 0x100)
Failed 2/6 subtests 
[00:30:11]

Test Summary Report
-------------------
t/unit/auth/17-an-actor-is-an-account.t (Wstat: 256 (exited 1) Tests: 6 Failed: 2)
Files=4, Tests=9, 11 wallclock secs
EOT

sub rows {
    return { map { $_->{file} => $_ } TestHistory::Log::parse( $_[0] ) };
}

{
    my @l = TestHistory::Log::parse($PLAIN);
    is( scalar @l, 7, 'seven files in the plain log, each once, however often it is named' ) or diag( join ' ', map { $_->{file} } @l );
    is( $l[0]{file}, 't/integration/06-deny-consistency.t', 'in the order they finished' );
    my $r = rows($PLAIN);
    is( $r->{'t/integration/06-deny-consistency.t'}{result}, 'pass', 'ok is a pass' );
    is( $r->{'t/integration/06-deny-consistency.t'}{tests}, '-', '...whose test count a plain log does not give' );
    is( $r->{'t/integration/06-deny-consistency.t'}{secs}, '-', '...nor its seconds: recorded as unknown' );
    is( $r->{'t/integration/05-brief-sidecar.t'}{result}, 'skip', 'skipped: is a skip' );
    is( $r->{'t/unit/auth/17-an-actor-is-an-account.t'}{result}, 'fail', 'a name and dots with nothing after is a fail' );
    is( $r->{'t/unit/auth/17-an-actor-is-an-account.t'}{tests}, 6, '...and the Test Summary Report gives its 6 tests' );
    is( $r->{'t/unit/lib/52-a-hung-one.t'}{result}, 'timeout', 'exit 124 in the summary is a timeout' );
    is( $r->{'t/unit/lib/52-a-hung-one.t'}{tests}, '-', '...and the 9999 of its stand-in test is not a count' );
    is( $r->{'t/unit/lib/53-no-plan.t'}{result},    'fail', 'No subtests run is a fail' );
    is( $r->{'t/unit/lib/54-dies-early.t'}{result}, 'fail', 'a Dubious file is a fail' );
    is( $r->{'t/unit/lib/54-dies-early.t'}{tests}, 0, '...with the 0 tests the summary says' );
    ok( !exists $r->{'Files=2053,'}, 'the Files= line is not a file' );
}

{
    my $r = rows($TIMED);
    is( scalar keys %$r, 4, 'four files in the timed log' );
    is( $r->{'t/integration/06-deny-consistency.t'}{secs}, '2.412', 'ms become seconds' );
    is( $r->{'t/integration/06-deny-consistency.t'}{result}, 'pass', '...past the [hh:mm:ss] stamp' );
    is( $r->{'t/unit/lib/55-slow.t'}{secs},             '123.456', 'a long file' );
    is( $r->{'t/integration/05-brief-sidecar.t'}{secs}, '-',       'a skip has no time' );
    is( $r->{'t/unit/auth/17-an-actor-is-an-account.t'}{secs}, '-', 'nor does a failed file: prove prints none' );
}

is( scalar( () = TestHistory::Log::parse('') ), 0, 'an empty log has no files' );
is( scalar( () = TestHistory::Log::parse("Files=0, Tests=0\nResult: NOTESTS\n") ), 0, 'nor a log with only a summary' );

# Through the tool: a log file, and standard input.
{
    my $d     = tempdir( CLEANUP => 1 );
    my $store = "$d/store";
    open my $f, '>', "$d/nightly.log" or die $!;
    print {$f} $PLAIN;
    close $f;
    my @cmd = ( $^X, "$root/tools/test-history.pl", '--store', $store, 'record-log', '--kind', 'nightly', '--host', 'aidev-lzs-build-1', '--commit', 'abc123def456', '--ts', '2026-12-07T00:30:00Z' );
    my $r = run_child( [ @cmd, "$d/nightly.log" ], stderr => 'merge' );
    is( $r->{status}, 0, 'record-log succeeds' ) or diag( $r->{out} );
    like( $r->{out}, qr/recorded 7 files .*2 pass.*3 fail.*1 skip.*1 timeout/s, 'and counts what it recorded' );
    open my $in, '<', "$store/2026-12.tsv" or die "no store file: $!";
    my @rows = <$in>;
    close $in;
    is( scalar @rows, 7, 'seven rows, in the month of the run' );
    is( $rows[0], "2026-12-07T00:30:00Z\tnightly\taidev-lzs-build-1\tabc123def456\tt/integration/06-deny-consistency.t\tpass\t-\t-\n", 'a row, tab-separated, unknowns as -' );

    $r = run_child( [ @cmd, '-' ], stdin => $TIMED, stderr => 'merge' );
    is( $r->{status}, 0, 'standard input works' ) or diag( $r->{out} );
    open $in, '<', "$store/2026-12.tsv" or die;
    @rows = <$in>;
    close $in;
    is( scalar @rows, 11, 'appended, nothing rewritten' );
    like( join( '', @rows ), qr/\tt\/unit\/lib\/55-slow\.t\tpass\t-\t123\.456\n/, 'with the seconds from --timer' );

    $r = run_child( [ $^X, "$root/tools/test-history.pl", '--store', $store, 'record-log', '--kind', 'weekly', "$d/nightly.log" ], stderr => 'merge' );
    is( $r->{status} >> 8, 2, 'a kind that is none of nightly, branch, gate, local is refused' );
    $r = run_child( [ $^X, "$root/tools/test-history.pl", '--store', $store, 'record-log', '--kind', 'branch', "$d/missing.log" ], stderr => 'merge' );
    is( $r->{status} >> 8, 2, 'a log that is not there is refused' );
}

done_testing();
