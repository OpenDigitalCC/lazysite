#!/usr/bin/perl
# SM1545: THE RELEASE GATE RUNS ON THE BUILD MACHINE, AND LEAVES ITS RECEIPT WHERE BUILD READS IT.
#
# tools/gate-remote.sh bundles the commit, pushes it with dispatcher-push, starts
# `gate-run ARCHIVE SHA VERSION CHANNEL` with dispatcher-run --async, waits with dispatcher-wait,
# fetches the receipt, the suite-pass record and the log, checks the receipt, and writes
# tmp/release-gate/VERSION/receipt (and the rest) in the main checkout, where `release.sh build`
# reads it. A step that fails is named, and nothing is written for build.
#
# Driven in the scratch repository of t/lib/ReleaseRig.pm with the real gate-remote.sh,
# remote-build-lib.sh, failure-digest.pl and release.sh, and stand-ins for the three dispatcher
# commands named through LAZYSITE_DISPATCHER_PUSH / _RUN / _WAIT. THE REAL DISPATCHER IS NEVER
# CALLED, and gate-run (which is installed on the build machine, not in this repository) is a
# stand-in answer.
use strict;
use warnings;
use Test::More;
use Digest::SHA qw(sha256_hex);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd);
use ReleaseRig qw(spit slurp git commit rig_repo rig_release rig_notes);

delete @ENV{ grep { /^LAZYSITE_(?:GATE_REMOTE_|DISPATCHER_)/ } keys %ENV };
my $root = repo_root();

my $ID   = '20261208T000000Z-';
my $SKEY = sha256_hex('the key');

# The scratch repository, the real tools, and the three stand-ins under tmp/stub.
sub rig {
    my $d = rig_repo( tools => [qw(gate-remote.sh remote-build-lib.sh failure-digest.pl)] );
    my $s = "$d/tmp/stub";
    spit( "$s/push", <<'SH' );
#!/bin/sh
echo "push $*" >> "$STUB_DIR/calls"
cp "$3" "$STUB_DIR/pushed.tar.gz"
if [ -n "${STUB_PUSH_FAIL:-}" ]; then echo "Error: the dispatcher is not there"; exit 1; fi
echo "Sent 1 file"
SH
    spit( "$s/run", <<'SH' );
#!/bin/sh
echo "run $*" >> "$STUB_DIR/calls"
if [ "$1" = --async ]; then
  [ "$4" = lazysite-run ] || { echo "Error: machines.conf does not list '$4'"; exit 2; }
  if [ -n "${STUB_NO_REQ:-}" ]; then echo "the dispatcher said nothing useful"; exit 0; fi
  echo "==> aidev-ctr-1  [OK  exit:0  4ms  req:0123456789abcdef]"
  exit 0
fi
# build-log TENANT MACHINE lazysite-run build-log ID FROM N
[ "$3" = lazysite-run ] || { echo "Error: machines.conf does not list '$3'"; exit 2; }
a=$1; m=$2; shift 3; set -- "$a" "$m" "$@"
echo "==> aidev-ctr-1  [OK  exit:0  4ms  req:1111111111111111]"
sed -n "$5,$(( $5 + $6 - 1 ))p" "$STUB_DIR/build-log.txt"
SH
    spit( "$s/wait", <<'SH' );
#!/bin/sh
echo "wait $*" >> "$STUB_DIR/calls"
if [ "$3" = stop ]; then echo "stopped"; exit 0; fi
# As ced wait answers (SM1585): a Request header; exit 2 while pending, 1 when a host's exit is not 0.
if [ -n "${STUB_WAIT_FAULT:-}" ]; then echo "error: lazysite-aidev-ctr-1 does not exist" >&2; exit 1; fi
if [ -n "${STUB_NEVER_DONE:-}" ]; then printf 'Request %s  (script: lazysite-run)  [PENDING]\n==> aidev-ctr-1  [running]\n' "$4"; exit 2; fi
printf 'Request %s  (script: lazysite-run)  [COMPLETE]\n' "$4"
cat "$STUB_DIR/result.txt"
if grep -qE '^==> [^ ]+  \[[A-Za-z]+  exit:[1-9]' "$STUB_DIR/result.txt"; then exit 1; fi
SH
    chmod 0755, "$s/push", "$s/run", "$s/wait";
    # A stand-in for the other gate: it must never be run by gate-remote.sh.
    spit( "$d/tools/gate-main.sh", "#!/bin/sh\necho ran >> \"$s/gate-main-ran\"\n" );
    chmod 0755, "$d/tools/gate-main.sh";
    spit( "$s/build-log.txt", "all stages passed\nFiles=3, Tests=9\nResult: PASS\n" );
    answer($d);
    return $d;
}

# What gate-run prints for a pass of main's tip, unless told otherwise; %o overrides receipt fields
# (receipt => {...}), the exit (exit), and what is left out (no => [receipt|log|pass]).
sub answer {
    my ( $d, %o ) = @_;
    my $sha  = git( $d, 'rev-parse', 'main' );
    my $tree = git( $d, 'rev-parse', 'main^{tree}' );
    my %r    = (
        sha => $sha, tree => $tree, version => '0.1.1', channel => 'edge', files => 3, tests => 9, result => 'pass',
        suite => 'full', suite_from => 'this gate', coverage => 'not run (channel edge; certified only, ruling 256)',
        coverage_from => 'none', material_tool => sha256_hex( slurp("$d/tools/release-material.pl") ),
        material_commit => 'abc', material_date => '2026-12-08', finished => '2026-12-08T00:00:00Z',
        host            => 'aidev-ctr-1', %{ $o{receipt} // {} },
    );
    delete $r{$_} for grep { !defined $r{$_} } keys %r;
    my %no   = map { ( $_ => 1 ) } @{ $o{no} // [] };
    my $rc   = $o{exit} // 0;
    my $text = "==> aidev-ctr-1  [OK  exit:$rc  3ms  req:0123456789abcdef]\n";
    $text .= "run: $ID" . substr( $sha, 0, 12 ) . " ($sha, 0.1.1, edge)\nheavy: shared=no jobs=6 cpus=6\n";
    $text .= "gate exit $rc after 4500 s\n" unless $no{exit};
    $text .= "log: 3 lines; read with build-log $ID" . substr( $sha, 0, 12 ) . " <from-line> <lines>\n";
    $text .= "==== receipt ====\n" . join( '', map { "$_=$r{$_}\n" } sort keys %r ) . "==== end receipt ====\n" unless $no{receipt};
    $text .= "==== suite-pass $SKEY.json ====\n"
        . qq({"key":"$SKEY","tree":"$r{tree}","result":"pass","version":"0.1.1","channel":"$r{channel}","files":3,"tests":9})
        . "\n==== end suite-pass $SKEY.json ====\n" unless $no{pass};
    spit( "$d/tmp/stub/result.txt",    $text );
    spit( "$d/tmp/stub/build-log.txt", '' ) if $no{log};
    return $sha;
}

# Run gate-remote.sh 0.1.1 in $d; the exit, the output, the dispatcher calls.
sub gate {
    my ( $d, $env, @args ) = @_;
    local $ENV{STUB_DIR}                       = "$d/tmp/stub";
    local $ENV{LAZYSITE_DISPATCHER_PUSH}       = "$d/tmp/stub/push";
    local $ENV{LAZYSITE_DISPATCHER_RUN}        = "$d/tmp/stub/run";
    local $ENV{LAZYSITE_DISPATCHER_WAIT}       = "$d/tmp/stub/wait";
    local $ENV{LAZYSITE_GATE_REMOTE_PAUSE}     = 0;
    local $ENV{LAZYSITE_GATE_REMOTE_WAIT_SECS} = 7;
    local $ENV{LAZYSITE_GATE_REMOTE_MAX_WAITS} = 3;
    local @ENV{ keys %{ $env // {} } }         = values %{ $env // {} };
    unlink "$d/tmp/stub/calls";
    my $out = run_cmd( 'bash', "$d/tools/gate-remote.sh", @args );
    return ( $? >> 8, $out, slurp("$d/tmp/stub/calls") );
}

sub no_receipt { my ($d) = @_; ok( !-e "$d/tmp/release-gate/0.1.1/receipt", 'no receipt was written for build' ) }

subtest 'a pass: bundled, pushed, gated on the build machine, and the receipt is where build reads it' => sub {
    my $d    = rig();
    my $main = git( $d, 'rev-parse', 'main' );
    my ( $rc, $out, $calls ) = gate( $d, {}, '0.1.1' );
    is( $rc, 0, 'exit 0' ) or diag($out);
    my $s12 = substr( $main, 0, 12 );
    like( $calls, qr/^push lazysite aidev-ctr-1 \S+\/tmp\/gate-remote\/gate-$s12\.tar\.gz \S+\/gate-$s12\.tar\.gz 7450 1800$/m, 'the archive is pushed' );
    like( $calls, qr/^run --async lazysite aidev-ctr-1 lazysite-run gate-run gate-$s12\.tar\.gz $main 0\.1\.1 edge$/m, 'gate-run is started asynchronously through lazysite-run, with the full sha, the version and the channel' );
    like( $calls, qr/^wait lazysite aidev-ctr-1 wait 0123456789abcdef 7$/m, 'and waited for' );
    like( $calls, qr/^run lazysite aidev-ctr-1 lazysite-run build-log \Q$ID$s12\E 1 1000$/m, 'the log is read back with lazysite-run build-log' );
    my $tar = run_cmd( 'tar', '-tzf', "$d/tmp/stub/pushed.tar.gz" );
    like( $tar, qr/gate\.bundle/, 'the archive holds the bundle' );
    my $heads = run_cmd( 'git', 'bundle', 'list-heads', "$d/tmp/gate-remote/bundle/gate.bundle" );
    like( $heads, qr{refs/heads/main},    'the bundle carries main' );
    like( $heads, qr{refs/tags/v0\.1\.0}, '...and the tags' );
    my $dir = "$d/tmp/release-gate/0.1.1";
    like( slurp("$dir/receipt"), qr/^sha=\Q$main\E$/m, 'the receipt is in tmp/release-gate/VERSION/' );
    like( slurp("$dir/receipt"), qr/^host=aidev-ctr-1$/m, '...naming the build machine as the host' );
    ok( -f "$d/tmp/release-gate/suite-passes/$SKEY.json", 'the suite-pass record is kept where a gate looks for it' );
    like( slurp("$dir/gate-remote-run.log"), qr/Result: PASS/, 'the gate log is kept beside the receipt' );
    ok( !-e "$d/tmp/stub/gate-main-ran", 'gate-main.sh was not run' );
    # Build reads that receipt, and takes it.
    ( $rc, $out ) = rig_release( $d, {}, 'build', '0.1.1', '--notes', rig_notes() );
    is( $rc, 0, 'release.sh build takes the receipt gate-remote wrote' ) or diag($out);
    is( git( $d, 'tag', '-l', 'v0.1.1' ), 'v0.1.1', 'and tags the release' );
};

subtest 'the channel is passed on: certified' => sub {
    my $d = rig();
    answer( $d, receipt => { channel => 'certified' } );
    my ( $rc, $out, $calls ) = gate( $d, {}, '0.1.1', '--certified' );
    like( $calls, qr/ gate-run \S+ [0-9a-f]{40} 0\.1\.1 certified$/m, 'gate-run is told certified' );
    is( $rc, 0, 'a certified receipt is taken' ) or diag($out);
    like( slurp("$d/tmp/release-gate/0.1.1/receipt"), qr/^channel=certified$/m, 'and written' );
};

subtest 'step 1: a commit that does not exist, a version already tagged' => sub {
    my $d = rig();
    my ( $rc, $out, $calls ) = gate( $d, {}, '0.1.1', '--commit', 'nosuchref' );
    is( $rc, 1, 'exit 1' );
    like( $out, qr/FAILED at step 1 resolve: 'nosuchref' does not name a commit/, 'step 1 is named' );
    is( $calls, '', 'nothing was sent' );
    ( $rc, $out ) = gate( $d, {}, '0.1.0' );
    like( $out, qr/FAILED at step 1 resolve: v0\.1\.0 is already tagged/, 'a burned version, step 1' );
};

subtest 'step 2: a commit on no branch cannot be bundled' => sub {
    my $d    = rig();
    my $orph = git( $d, 'commit-tree', 'main^{tree}', '-p', 'main', '-m', 'on no branch' );
    my ( $rc, $out, $calls ) = gate( $d, {}, '0.1.1', '--commit', $orph );
    is( $rc, 1, 'exit 1' );
    like( $out, qr/FAILED at step 2 bundle: \w+ is on no branch/, 'step 2 is named' );
    is( $calls, '', 'nothing was sent' );
};

subtest 'step 3: a push that fails stops the gate: no gate-run' => sub {
    my $d = rig();
    my ( $rc, $out, $calls ) = gate( $d, { STUB_PUSH_FAIL => 1 }, '0.1.1' );
    is( $rc, 1, 'exit 1' );
    like( $out, qr/FAILED at step 3 push: dispatcher-push of gate-\w+\.tar\.gz to aidev-ctr-1 failed/, 'step 3 is named' );
    unlike( $calls, qr/^run /m, 'gate-run was not started' );
    like( $out, qr/gate-main\.sh is the local gate; this script does not run it/, 'and it says it does not fall back' );
    ok( !-e "$d/tmp/stub/gate-main-ran", 'gate-main.sh was not run' );
    no_receipt($d);
};

subtest 'step 4: no request id from the start' => sub {
    my $d = rig();
    my ( $rc, $out, $calls ) = gate( $d, { STUB_NO_REQ => 1 }, '0.1.1' );
    is( $rc, 1, 'exit 1' );
    like( $out, qr/FAILED at step 4 start: gate-run did not name a request id/, 'step 4 is named' );
    no_receipt($d);
};

subtest 'step 5: a run that never ends is stopped at the bound' => sub {
    my $d = rig();
    my ( $rc, $out, $calls ) = gate( $d, { STUB_NEVER_DONE => 1, LAZYSITE_GATE_REMOTE_MAX_WAITS => 2 }, '0.1.1' );
    is( $rc, 1, 'exit 1' );
    like( $out, qr/FAILED at step 5 wait: still running after 14 s; asked aidev-ctr-1 to stop request 0123456789abcdef/, 'step 5 is named' );
    my @w = $calls =~ /^wait lazysite aidev-ctr-1 wait /mg;
    is( scalar @w, 2, 'exactly the allowed number of waits' );
    like( $calls, qr/^wait lazysite aidev-ctr-1 stop 0123456789abcdef$/m, 'then the run is asked to stop' );
    no_receipt($d);
};

subtest 'step 5: a waiter that fails is named as such, and the run is not stopped (SM1585)' => sub {
    my $d = rig();
    my ( $rc, $out, $calls ) = gate( $d, { STUB_WAIT_FAULT => 1 }, '0.1.1' );
    is( $rc, 1, 'exit 1' );
    like( $out, qr/FAILED at step 5 wait: the waiter failed \(dispatcher-wait exit 1, no request header\): error: lazysite-aidev-ctr-1 does not exist; the state of request 0123456789abcdef on aidev-ctr-1 is not known/, 'step 5 names the waiter' );
    my @w = $calls =~ /^wait lazysite aidev-ctr-1 wait /mg;
    is( scalar @w, 1, 'one wait' );
    unlike( $calls, qr/^wait lazysite aidev-ctr-1 stop /m, 'and no stop' );
    no_receipt($d);
};

subtest 'a failed gate (exit 1 from the waiter) is a finished run, read as before (SM1585)' => sub {
    my $d = rig();
    answer( $d, exit => 1 );
    my ( $rc, $out, $calls ) = gate( $d, {}, '0.1.1' );
    isnt( $rc, 0, 'the gate fails' );
    unlike( $out, qr/step 5 wait/, 'not at the wait' );
    my @w = $calls =~ /^wait lazysite aidev-ctr-1 wait /mg;
    is( scalar @w, 1, 'one wait' );
    unlike( $calls, qr/^wait lazysite aidev-ctr-1 stop /m, 'and no stop' );
    no_receipt($d);
};

subtest 'step 6: an answer with no exit line, no receipt, and a gate that failed' => sub {
    my $d = rig();
    answer( $d, no => ['exit'] );
    my ( $rc, $out ) = gate( $d, {}, '0.1.1' );
    is( $rc, 1, 'exit 1' );
    like( $out, qr/FAILED at step 6 result: no 'gate exit' line came back/, 'no exit line: step 6' );
    answer( $d, no => ['receipt'] );
    ( $rc, $out ) = gate( $d, {}, '0.1.1' );
    like( $out, qr/FAILED at step 6 result: the gate passed but no receipt came back/, 'no receipt: step 6' );
    answer( $d, exit => 1 );
    spit( "$d/tmp/stub/build-log.txt", "t/unit/x/01-a.t ..\n#   Failed test 'the widget renders'\n#   at t/unit/x/01-a.t line 12.\n"
            . "Test Summary Report\n-------------------\nt/unit/x/01-a.t (Wstat: 256 (exited 1) Tests: 3 Failed: 2)\nFiles=1, Tests=3\n" );
    ( $rc, $out ) = gate( $d, {}, '0.1.1' );
    like( $out, qr/FAILED at step 6 gate: the gate ran on aidev-ctr-1 and failed \(exit 1\)/, 'a failed gate: step 6, its exit' );
    like( $out, qr/^t\/unit\/x\/01-a\.t \| the widget renders \|/m, 'with the failing file and its first failed assertion' );
    no_receipt($d);
};

subtest 'step 7: a pass whose log did not come back' => sub {
    my $d = rig();
    answer( $d, no => ['log'] );
    my ( $rc, $out ) = gate( $d, {}, '0.1.1' );
    is( $rc, 1, 'exit 1' );
    like( $out, qr/FAILED at step 7 log: the gate passed but its log did not come back/, 'step 7 is named' );
    no_receipt($d);
};

subtest 'step 8: a receipt for another commit, tree, version or channel is not written' => sub {
    for my $f ( [ sha => 'a' x 40 ], [ tree => 'b' x 40 ], [ version => '0.1.2' ], [ channel => 'beta' ], [ result => 'fail' ], [ host => undef ] ) {
        my ( $field, $val ) = @$f;
        my $d = rig();
        answer( $d, receipt => { $field => $val } );
        my ( $rc, $out ) = gate( $d, {}, '0.1.1' );
        is( $rc, 1, "$field: exit 1" );
        like( $out, qr/FAILED at step 8 check: the receipt(?:'s $field is| names no $field)/, "$field: step 8 names the field" ) or diag($out);
        no_receipt($d);
    }
};

subtest 'step 9: a place that cannot be written' => sub {
    my $d = rig();
    spit( "$d/tmp/release-gate/suite-passes", "a file where a directory goes\n" );
    my ( $rc, $out ) = gate( $d, {}, '0.1.1' );
    is( $rc, 1, 'exit 1' );
    like( $out, qr/FAILED at step 9 write: cannot write .*suite-passes/, 'step 9 is named' ) or diag($out);
    no_receipt($d);
};

subtest 'the two gates never fall back to each other' => sub {
    my $remote = slurp("$root/tools/gate-remote.sh");
    my $main   = slurp("$root/tools/gate-main.sh");
    my @execs = grep { !/^\s*#/ && !/\b(?:say|fail|refuse|echo)\b|\.gate-main\.lock/ && /gate-main/ && /\b(?:bash|sh|exec|source)\b|\$ROOT\/tools\/gate-main|\.\/\S*gate-main/ } split /\n/, $remote;
    is_deeply( \@execs, [], 'gate-remote.sh never runs gate-main.sh' ) or diag( join "\n", @execs );
    unlike( $main, qr/gate-remote|dispatcher|remote-build-lib/, 'and gate-main.sh names neither gate-remote.sh nor a dispatcher' );
    my $d = rig();
    my ( $rc, $out ) = gate( $d, {}, '0.1.1', '--patch' );
    is( $rc, 2, '--patch is refused, not run the other way' );
    like( $out, qr/Use tools\/gate-main\.sh --patch/, 'saying where it is offered' );
    ok( !-e "$d/tmp/stub/gate-main-ran", 'gate-main.sh was not run' );
};

done_testing();
