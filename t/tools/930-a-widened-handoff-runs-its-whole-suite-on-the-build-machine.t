#!/usr/bin/perl
# SM1550: A HANDOFF WHOSE SELECTION WIDENS RUNS ITS WHOLE SUITE ON THE BUILD MACHINE, NEVER HERE.
#
# Owner's ruling of 7 December 2026 (and n989, SM1545): heavy work moves to the build machine. When the
# precheck's selection widens to the whole suite (and with --full), tools/handoff.sh keeps t/lint/ local and
# sends the suite through tools/integration-suite-remote.sh (the shared tools/remote-build-lib.sh): bundle,
# push, `build-run ... BRANCH 6` with --async, wait, the `prove exit` line, the log. Its answer decides
# READY; the run id is printed and kept in the selection file as `remote-run: ID`. No fallback: a machine
# that cannot be reached, or answers no prove line, fails the handoff and nothing runs here. A selection that
# does not widen makes no remote call.
#
# Driven in the n989 scratch rig (t/lib/OvernightRig.pm: the fake dispatcher of t/tools/927) with the real
# handoff.sh and integration-suite-remote.sh, and a stand-in precheck that writes a selection file, widened
# when the tree holds a file WIDEN. THE REAL DISPATCHER IS NEVER CALLED; NO REAL SUITE RUNS.
#
# Sabotage: make handoff.sh run tools/suite.sh when the selection widens and the "one remote run, no local
# prove" subtest fails.
use strict;
use warnings;
use Test::More;
use File::Copy qw(copy);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd);
use RecorderCopy qw(copy_recorder);
use OvernightRig qw(scratch git spit slurp);

delete @ENV{ grep { /^(?:LAZYSITE_(?:NIGHTLY_|INTEGRATION_|ATTRIBUTE_|DISPATCHER_|TEST_|PRECHECK_)|STUB_)/ } keys %ENV };
my $root = repo_root();

# A scratch repository with the real handoff and a branch `feature` holding FILES, checked out.
sub repo {
    my (%files) = @_;
    my $d = scratch( 't/a.t' => 'true' );
    copy( "$root/tools/$_", "$d/tools/$_" ) or die "$_: $!" for qw(handoff.sh test-history.pl);
    spit( "$d/tools/regen-generated.sh",    "exit 0\n" );
    spit( "$d/tools/tracked-tree-check.pl", "exit 0;\n" );
    spit( "$d/tools/precheck.sh", <<'SH' );
cd "$(dirname "$0")/.." || exit 2
mkdir -p tmp
echo "PRECHECK" >> "$STUB_CALLS"
{
  echo "branch: $(git branch --show-current)"
  echo "commit: $(git rev-parse --short=12 HEAD)"
  [ -e WIDEN ] && echo "# widened to the whole suite: WIDEN is a path the area map does not know"
  printf 't/lint/01.t\ta lint: all of t/lint/ always runs\n'
} > tmp/handoff-selection.txt
echo "Files=1, Tests=1"
SH
    git( $d, 'add',      '-A' );
    git( $d, 'commit',   '-q', '-m', 'handoff tools' );
    git( $d, 'checkout', '-q', '-b', 'feature' );
    spit( "$d/$_", $files{$_} ) for keys %files;
    git( $d, 'add',    '-A' );
    git( $d, 'commit', '-q', '-m', 'feature' );
    return $d;
}

sub handoff {
    my ( $d, @args ) = @_;
    local $ENV{PATH}                           = "$d/bin:$ENV{PATH}";
    local $ENV{STUB_CALLS}                     = "$d/calls";
    local $ENV{STUB_DIR}                       = "$d/stub";
    local $ENV{LAZYSITE_DISPATCHER_PUSH}       = "$d/stub/push";
    local $ENV{LAZYSITE_DISPATCHER_RUN}        = "$d/stub/run";
    local $ENV{LAZYSITE_DISPATCHER_WAIT}       = "$d/stub/wait";
    local $ENV{LAZYSITE_INTEGRATION_PAUSE}     = 0;
    local $ENV{LAZYSITE_INTEGRATION_WAIT_SECS} = 5;
    local $ENV{LAZYSITE_TEST_HISTORY}          = "$d/store";
    my $out = run_cmd( 'bash', "$d/tools/handoff.sh", @args );
    return ( $? >> 8, $out, slurp("$d/calls") );
}

sub local_prove { my ($c) = @_; return scalar( () = $c =~ /^PROVE /mg ) }

subtest 'a widened handoff makes one remote run and no local whole-suite run' => sub {
    my $d = repo( 'WIDEN' => "w\n" );
    my ( $rc, $out, $calls ) = handoff($d);
    is( $rc, 0, 'READY' ) or diag($out);
    my $sha = git( $d, 'rev-parse', '--short=12', 'feature' );
    like( $out, qr/^==> widened to the whole suite: WIDEN is a path the area map does not know$/m, 'it says why the selection widened' );
    is( scalar( () = $calls =~ /^DISPATCH run --async /mg ), 1, 'the build machine was asked for ONE run' );
    like( $calls, qr/^DISPATCH run --async lazysite aidev-ctr-1 lazysite-run build-run integration-\Q$sha\E\.tar\.gz feature 6$/m,
        'build-run on the branch with 6 jobs' );
    is( scalar( () = $calls =~ /^REMOTE-SUITE feature jobs 6 ran: t\/a\.t$/mg ), 1, 'which ran the whole suite once' );
    is( local_prove($calls), 0, 'no prove, so no whole suite, on this machine' );
    unlike( $calls, qr/suite\.sh/, 'and suite.sh was not run' );
    like( $out, qr/^    build machine run id: 20261208T003000Z-\Q$sha\E$/m, 'the build machine\'s run id is printed' );
    like( $out, qr/^READY FOR REVIEW: feature \w+ \(precheck passed; suite passed\)$/m, 'READY says the suite passed' );
    my $own = slurp("$d/tmp/handoff-selection.txt");
    like( $own, qr/^remote-run: 20261208T003000Z-\Q$sha\E$/m, 'the selection file records the run id' );
    is( slurp("$d/store/selections/$sha.txt"), $own, 'and so does the copy in the test history' );
};

subtest 'a red remote run fails the handoff' => sub {
    my $d = repo( 'WIDEN' => "w\n", 't/b.t' => 'false' );
    my ( $rc, $out, $calls ) = handoff($d);
    is( $rc, 1, 'not ready' );
    like( $out, qr/the whole suite did not pass on the build machine: the whole suite failed on aidev-ctr-1 \(prove exit 1/, 'it names the build machine\'s verdict' ) or diag($out);
    like( $out, qr/^NOT READY: feature /m, 'NOT READY' );
    unlike( $out, qr/READY FOR REVIEW/, 'nothing is called ready' );
    is( local_prove($calls), 0, 'and nothing was run here' );
};

subtest 'an unreachable build machine fails the handoff and runs nothing here' => sub {
    my $d = repo( 'WIDEN' => "w\n" );
    local $ENV{STUB_UNREACHABLE} = 1;
    my ( $rc, $out, $calls ) = handoff($d);
    is( $rc, 1, 'not ready' );
    like( $out, qr/could not be reached.*the suite did NOT run, here or there/, 'it says so plainly' ) or diag($out);
    like( $out, qr/It was NOT run on this machine \(no fallback\)/, 'and that nothing ran here' );
    is( local_prove($calls), 0, 'no prove on this machine' );
    unlike( $calls, qr/^DISPATCH run /m, 'build-run was never started' );
    unlike( $out, qr/READY FOR REVIEW/, 'nothing is called ready' );
};

subtest 'an answer with no prove line is no verdict, and nothing runs here' => sub {
    my $d = repo( 'WIDEN' => "w\n" );
    local $ENV{STUB_NO_ANSWER} = 1;
    my ( $rc, $out, $calls ) = handoff($d);
    is( $rc, 1, 'not ready' );
    like( $out, qr/no 'prove exit' line came back/, 'it says no line came back' ) or diag($out);
    is( local_prove($calls), 0, 'no prove on this machine' );
};

subtest 'a narrow selection makes no remote call' => sub {
    my $d = repo( 'f' => "f\n" );
    my ( $rc, $out, $calls ) = handoff($d);
    is( $rc, 0, 'READY' ) or diag($out);
    unlike( $calls, qr/DISPATCH|REMOTE-SUITE/, 'the dispatcher was not called' );
    is( local_prove($calls), 0, 'and no local suite ran' );
    like( $out, qr/^READY FOR REVIEW: feature \w+ \(precheck passed\)$/m, 'READY as before' );
    unlike( slurp("$d/tmp/handoff-selection.txt"), qr/remote-run/, 'the selection names no remote run' );
};

subtest '--full goes the same way: remote, no fallback' => sub {
    my $d = repo( 'f' => "f\n" );
    my ( $rc, $out, $calls ) = handoff( $d, '--full' );
    is( $rc, 0, 'READY' ) or diag($out);
    is( scalar( () = $calls =~ /^REMOTE-SUITE /mg ), 1, 'one remote run' );
    is( local_prove($calls), 0, 'no local prove' );
    my $u = repo( 'f' => "f\n" );
    local $ENV{STUB_UNREACHABLE} = 1;
    ( $rc, $out, $calls ) = handoff( $u, '--full' );
    is( $rc, 1, 'an unreachable machine fails --full' );
    is( local_prove($calls), 0, 'and runs nothing here' );
};

done_testing();
