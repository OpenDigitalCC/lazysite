#!/usr/bin/perl
# n989: THE OVERNIGHT INTEGRATION'S WHOLE SUITE RUNS ON THE BUILD MACHINE, AND NEVER FALLS BACK TO THIS ONE.
#
# Home-tech rules W-2 to W-5 and the owner's ruling of 2026-12-07: heavy work moves to the HPS build machine
# where that adds little complexity. tools/overnight.sh still takes the queue and merges the stacks onto main
# here (light git work), and tools/integration.pl still prechecks, handles conflicts and decides what lands.
# Only the WHOLE-SUITE run of the integrated tip moves: tools/integration-suite-remote.sh (it sources
# tools/remote-build-lib.sh, as nightly-remote.sh and gate-remote.sh do) bundles the tip, pushes it, starts
# `build-run ARCHIVE review/assess/integration 4` with dispatcher-run --async, waits, and reads the machine's
# log back. The failing files of that log are attributed here by single-file re-runs, which are bounded.
# When the machine cannot be reached the night says so and the suite is NOT run here.
#
# Driven in a scratch repository (t/lib/OvernightRig.pm) with the real overnight.sh, integration.pl and
# integration-suite-remote.sh and a fake dispatcher, in the style of t/tools/916 and 925. THE REAL DISPATCHER IS
# NEVER CALLED, AND NO `prove -lr t/` RUNS ON THIS MACHINE IN ANY OF THESE.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd);
use OvernightRig qw(scratch stack overnight queue git spit slurp today);

delete @ENV{ grep { /^(?:LAZYSITE_(?:NIGHTLY_|INTEGRATION_|ATTRIBUTE_|DISPATCHER_)|STUB_)/ } keys %ENV };
my $root = repo_root();

# Calls of the fake dispatcher, as lines of the rig's calls file.
sub dispatch { my ($c) = @_; return grep { /^DISPATCH / } split /\n/, $c }
sub whole_local { my ($c) = @_; return scalar( () = $c =~ /^PROVE -lr\S* .*t\/ in /mg ) }

subtest 'a green night lands the queue on the remote suite result' => sub {
    my $d  = scratch( 't/a.t' => '[ ! -e BROKEN ]', 't/b.t' => 'true' );
    my $w1 = stack( $d, 'g1', 'main', 'one' => "1\n" );
    my $w2 = stack( $d, 'g2', 'main', 'two' => "2\n" );
    queue( $d, "$w1 g1", "$w2 g2" );
    my ( $rc, $out, $res ) = overnight($d);
    is( $rc, 0, 'exit 0' ) or diag($out);
    my $integ = git( $d, 'rev-parse', '--short=12', 'review/assess/integration' );
    my $calls = slurp("$d/calls");

    like( $res, qr/^GREEN: the whole suite passed on review\/assess\/integration \w+$/m, 'GREEN' ) or diag($res);
    like( $res, qr/^LAND IN THIS ORDER:\n  1\. g1 \w+ \(g1\)\n  2\. g2 \w+ \(g2\)$/m, 'the queue lands, in order' );
    like( $res, qr/^READY FOR REVIEW: g1 /m, 'and each stack is READY FOR REVIEW' );
    like( $res, qr/^BUILD RUN: run 20261208T003000Z-\Q$integ\E on aidev-lzs-build-1, whole suite of review\/assess\/integration \w+$/m,
        'the report adds the build machine\'s run id' );

    like( $calls, qr/^DISPATCH push lazysite aidev-lzs-build-1 \Q$d\E\/tmp\/integration-remote\/integration-\Q$integ\E\.tar\.gz \S+\/integration-\Q$integ\E\.tar\.gz 7450 1800$/m,
        'the archive of the integration tip is pushed' );
    like( $calls, qr/^DISPATCH run --async lazysite aidev-lzs-build-1 build-run integration-\Q$integ\E\.tar\.gz review\/assess\/integration 4$/m,
        'build-run starts asynchronously on the integration branch with 4 jobs' );
    like( $calls, qr/^DISPATCH wait lazysite aidev-lzs-build-1 wait 0123456789abcdef /m, 'and the wait is on that request' );
    like( $calls, qr/^DISPATCH run lazysite aidev-lzs-build-1 build-log 20261208T003000Z-\Q$integ\E 1 1000$/m, 'the log is read back, from line 1' );
    like( $calls, qr/^REMOTE-SUITE review\/assess\/integration jobs 4 ran: t\/a\.t t\/b\.t$/m, 'the build machine ran the whole suite of the tip' );
    is( whole_local($calls), 0, 'NO whole suite ran on this machine' );
    unlike( $calls, qr/^PROVE/m, 'and no prove of any kind (nothing failed to attribute)' );
    unlike( $calls, qr/NIGHTLY-REMOTE/, 'the plain nightly did not run as well' );

    my $tmp = tempdir( CLEANUP => 1 );
    run_cmd( 'tar', '-xzf', "$d/stub/pushed.tar.gz", '-C', $tmp );
    my $heads = run_cmd( 'git', 'bundle', 'list-heads', "$tmp/integration.bundle" );
    like( $heads, qr{refs/heads/review/assess/integration$}m, 'the bundle carries the integration branch' );
    like( $heads, qr{refs/heads/main$}m, '...and main' );
    ok( !-e "$d/inbox", 'a green night files nothing in the inbox' );
};

subtest 'a red night attributes the failure to the right stack, with one remote call' => sub {
    my $d = scratch( 't/one.t' => '[ ! -e ONE ]', 't/ok.t' => 'true' );
    my %wt;
    $wt{x1} = stack( $d, 'x1', 'main', 'ONE' => "1\n" );
    $wt{y1} = stack( $d, 'y1', 'main', 'Y'   => "y\n" );
    queue( $d, map { "$wt{$_} $_" } qw(x1 y1) );
    my ( $rc, $out, $res ) = overnight($d);
    my %sha   = map { $_ => git( $d, 'rev-parse', '--short', $_ ) } qw(x1 y1);
    my $integ = git( $d, 'rev-parse', '--short', 'review/assess/integration' );
    my $calls = slurp("$d/calls");

    like( $res, qr/^RED: the whole suite failed on review\/assess\/integration \Q$integ\E - 1 file\(s\)$/m, 'RED, the file named from the build machine\'s log' )
        or diag( $res, $out );
    like( $res, qr/^FAIL t\/one\.t: stack x1$/m, 'put down to the stack whose file breaks it' );
    like( $res, qr/^NOT READY: x1 \Q$sha{x1}\E - t\/one\.t fails \(stack x1\)$/m, 'x1 is NOT READY' );
    like( $res, qr/^READY FOR REVIEW: y1 \Q$sha{y1}\E \(precheck passed; not implicated in the red integration run\)$/m, 'y1 is not' );
    like( $res, qr/^BUILD RUN: run 20261208T003000Z-\w+ on aidev-lzs-build-1,/m, 'a red night carries the run id too' );
    ok( -f "$d/inbox/" . today() . '-overnight-integration-red.md', 'and files its report' );

    is( scalar( () = $calls =~ /^DISPATCH run --async /mg ), 1, 'the build machine was asked for ONE run' );
    is( scalar( () = $calls =~ /^REMOTE-SUITE /mg ),         1, 'which ran the whole suite once' );
    is( whole_local($calls), 0, 'no whole suite on this machine' );
    my @reruns = $calls =~ /^PROVE (-l \S+) in (\S+)$/mg;
    # the tip, main, then EACH stack alone (N = 2): 2 + N re-runs, no pairs once a stack is found.
    is( scalar( @reruns / 2 ), 4, 'the attribution is 4 single-file re-runs here: the tip, main, x1 alone, y1 alone' );
    is_deeply( [ grep { $_ ne '-l t/one.t' && $_ ne "$d/tmp/wt-integration" } @reruns ], [], 'each is a single file, in the integration worktree' );
};

subtest 'the attribution re-runs on this host have a bound, and a spent budget is not a pass' => sub {
    my $d = scratch( 't/one.t' => '[ ! -e ONE ]' );
    my %wt;
    $wt{x1} = stack( $d, 'x1', 'main', 'ONE' => "1\n" );
    $wt{y1} = stack( $d, 'y1', 'main', 'Y'   => "y\n" );
    $wt{y2} = stack( $d, 'y2', 'main', 'Z'   => "z\n" );
    queue( $d, map { "$wt{$_} $_" } qw(x1 y1 y2) );
    local $ENV{LAZYSITE_ATTRIBUTE_RUNS} = 2;
    my ( $rc, $out, $res ) = overnight($d);
    my $calls = slurp("$d/calls");
    my @reruns = $calls =~ /^PROVE -l /mg;
    is( scalar @reruns, 2, 'only 2 re-runs were made (the tip and main), the night\'s budget' ) or diag($calls);
    like( $res, qr/^FAIL t\/one\.t: not attributed - the re-run budget or the run's 5h limit was reached$/m, 'the file is "not attributed"' ) or diag($res);
    unlike( $res, qr/together \(clash\)/, 'and a spent budget is never read as a clash' );
    like( $res, qr/^NOT READY: x1 .*t\/one\.t fails \(not attributed/m, 'every stack is implicated: it is not guessed' );
    like( $res, qr/^NOT READY: y2 /m, 'including the one that did nothing' );
    is( whole_local($calls), 0, 'no whole suite on this machine' );
};

subtest 'a build machine that cannot be reached fails the night, with a clear line, and no suite runs here' => sub {
    my $d  = scratch( 't/a.t' => 'true' );
    my $s1 = stack( $d, 's1', 'main', 'f' => "f\n" );
    queue( $d, "$s1 s1" );
    local $ENV{STUB_UNREACHABLE} = 1;
    my ( $rc, $out, $res ) = overnight($d);
    my $calls = slurp("$d/calls");
    like( $res, qr/^NO VERDICT: the build machine gave no answer \(unreachable\): the build machine aidev-lzs-build-1 could not be reached: the push of integration-\w+\.tar\.gz failed \(exit 1\); the suite did NOT run, here or there; the suite was NOT run on this machine; s1 went back on the queue/m,
        'the line says the machine was not reached and the suite was not run here' ) or diag( $res, $out );
    like( $res, qr/integration: exit 4 \(/m, 'the integration exits 4 (no verdict)' );
    unlike( $res, qr/^(?:GREEN|RED|LAND IN THIS ORDER|READY FOR REVIEW)/m, 'no verdict is given' );
    unlike( $calls, qr/^PROVE/m, 'NO prove ran on this machine, whole or single' );
    unlike( $calls, qr/^REMOTE-SUITE/m, 'and none ran there' );
    unlike( $calls, qr/^DISPATCH run /m, 'build-run was not started' );
    unlike( $calls, qr/NIGHTLY-REMOTE/, 'the plain nightly (the same machine) was not tried either' );
    is( slurp("$d/tmp/overnight/queue.txt"), "$s1 s1\n", 'the stack is back on the queue' );
    my $note = slurp( "$d/inbox/" . today() . '-overnight-integration-no-verdict.md' );
    like( $note, qr/the suite was NOT run on this machine/, 'and an inbox note says so' );
};

subtest 'an answer with no prove line is no verdict, never a pass' => sub {
    my $d  = scratch( 't/a.t' => 'true' );
    my $s1 = stack( $d, 's1', 'main', 'f' => "f\n" );
    queue( $d, "$s1 s1" );
    local $ENV{STUB_NO_ANSWER} = 1;
    my ( $rc, $out, $res ) = overnight($d);
    like( $res, qr/^NO VERDICT: the build machine gave no answer \(noresult\): .*the suite was NOT run on this machine; s1 went back on the queue/m, 'no verdict' )
        or diag($res);
    unlike( $res, qr/^GREEN/m, 'not green' );
    unlike( slurp("$d/calls"), qr/^PROVE/m, 'and nothing ran here' );
};

subtest 'a run that never ends is stopped at the bound, and the night is red for it' => sub {
    my $d  = scratch( 't/a.t' => 'true' );
    my $s1 = stack( $d, 's1', 'main', 'f' => "f\n" );
    queue( $d, "$s1 s1" );
    local $ENV{STUB_NEVER_DONE}         = 1;
    local $ENV{LAZYSITE_NIGHTLY_LIMIT}  = '30s';
    my ( $rc, $out, $res ) = overnight($d);
    my $calls = slurp("$d/calls");
    cmp_ok( scalar( () = $calls =~ /^DISPATCH wait lazysite aidev-lzs-build-1 wait /mg ), '>=', 1, 'it waited' );
    like( $calls, qr/^DISPATCH wait lazysite aidev-lzs-build-1 stop 0123456789abcdef$/m, 'then asked the build machine to stop the run' );
    like( $res, qr/^RED: the whole suite did not finish on the build machine within its wait/m, 'RED, and why' ) or diag($res);
    like( $res, qr/^NOT READY: s1 /m, 'the stack is NOT READY' );
    is( whole_local($calls), 0, 'and no whole suite ran here' );
};

subtest 'the remote step is the shared helpers, not a second copy' => sub {
    my $sh = slurp("$root/tools/integration-suite-remote.sh");
    like( $sh, qr{^\. "\$ROOT/tools/remote-build-lib\.sh"$}m, 'it sources tools/remote-build-lib.sh' );
    for my $fn (qw(remote_init remote_heavy remote_push remote_start remote_wait remote_fetch_log)) {
        like( $sh, qr/\b\Q$fn\E\b/, "and uses $fn" );
    }
    unlike( $sh, qr/"\$(?:PUSH|RUN|WAIT)"/, 'and calls no dispatcher command itself' );
    my $pl = slurp("$root/tools/integration.pl");
    unlike( $pl, qr/suite\.sh/, 'integration.pl does not start tools/suite.sh' ) or diag('a local suite');
    like( $pl, qr/integration-suite-remote\.sh/, 'it starts the remote step' );
};

done_testing();
