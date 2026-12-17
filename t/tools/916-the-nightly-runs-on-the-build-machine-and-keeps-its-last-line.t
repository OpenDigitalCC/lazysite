#!/usr/bin/perl
# n982: THE NIGHTLY RUNS ON THE BUILD MACHINE, AND ITS LOG KEEPS ITS LAST LINE.
#
# tools/nightly-remote.sh bundles main with the tags, pushes the archive with
# dispatcher-push, starts `build-run ARCHIVE main 4 soak` with dispatcher-run --async,
# waits for it with dispatcher-wait (bounded), and writes tmp/nightly/DATE.log whose
# LAST LINE is `DATE TIME nightly: prove exit N` - tools/overnight.sh reads it. On a
# failure it reads the build machine's log with build-log and writes the failing
# files and their first failed assertions, as the local nightly did. SM1548: it reads the log after a pass
# too, and records one row per test file in the test history (tmp/test-history/). SM1555:
# build-run's `soak:` line is logged, and a soak FAIL is filed in the inbox while the
# exit stays prove's.
#
# Driven in a scratch repository with the real nightly-remote.sh and failure-digest.pl
# and stand-ins for the three dispatcher commands named through
# LAZYSITE_DISPATCHER_PUSH / _RUN / _WAIT. THE REAL DISPATCHER IS NEVER CALLED.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Copy qw(copy);
use POSIX      qw(strftime);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd run_child);

delete @ENV{ grep { /^LAZYSITE_(?:NIGHTLY_|DISPATCHER_)/ } keys %ENV };
my $root = repo_root();
my $day  = strftime( '%Y-%m-%d', localtime );

sub spit {
    my ( $p, $t ) = @_;
    ( my $d = $p ) =~ s{/[^/]+$}{};
    make_path($d);
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
}
sub slurp { open my $f, '<', $_[0] or return ''; local $/; my $t = <$f>; close $f; $t }

sub git {
    my ( $d, @a ) = @_;
    my $o = run_child( [ 'git', '-C', $d, @a ], stderr => 'inherit' )->{out};
    die "git @a: exit $?" if $?;
    chomp $o;
    return $o;
}

my $RESULT_PASS = <<'EOT';
==> aidev-ctr-1  [OK  exit:0  3ms  req:0123456789abcdef]
run: 20261207T003000Z-0123456789ab (main at 0123456789ab, -j 4)
prove exit 0 after 600 s
Files=2, Tests=5,  0 wallclock secs
Result: PASS
log: 4 lines; read with build-log 20261207T003000Z-0123456789ab <from-line> <lines>
EOT

my $RESULT_FAIL = <<'EOT';
==> aidev-ctr-1  [OK  exit:1  3ms  req:0123456789abcdef]
run: 20261207T003000Z-0123456789ab (main at 0123456789ab, -j 4)
prove exit 1 after 600 s
Files=2, Tests=5,  0 wallclock secs
Result: FAIL
t/unit/x/01-a.t (Wstat: 256 (exited 1) Tests: 3 Failed: 2)
log: 9 lines; read with build-log 20261207T003000Z-0123456789ab <from-line> <lines>
EOT

# What build-run's prove logged for the pass, with --timer.
my $PASS_LOG = <<'EOT';
[00:30:07] t/unit/x/01-a.t .. ok      812 ms
[00:30:08] t/unit/x/02-b.t .. skipped: no nginx
Files=2, Tests=5,  1 wallclock secs
Result: PASS
EOT

my $BUILD_LOG = <<'EOT';
t/unit/x/01-a.t ..
#   Failed test 'the widget renders'
#   at t/unit/x/01-a.t line 12.
#   Failed test 'a later one'
#   at t/unit/x/01-a.t line 40.
Test Summary Report
-------------------
t/unit/x/01-a.t (Wstat: 256 (exited 1) Tests: 3 Failed: 2)
Files=2, Tests=5,  0 wallclock secs
EOT

# A scratch repository on main with the real script, and the three stand-ins.
sub rig {
    my $d = tempdir( CLEANUP => 1 );
    git( $d, 'init',   '-q',         '-b', 'main' );
    git( $d, 'config', 'user.email', 't@example.invalid' );
    git( $d, 'config', 'user.name',  't' );
    make_path("$d/tools");
    copy( "$root/tools/$_", "$d/tools/$_" ) or die "$_: $!" for qw(nightly-remote.sh remote-build-lib.sh failure-digest.pl test-history.pl);
    make_path("$d/tools/lib/TestHistory");
    copy( "$root/tools/lib/$_", "$d/tools/lib/$_" ) or die "$_: $!" for qw(TestHistory/Store.pm TestHistory/Log.pm);
    spit( "$d/.gitignore", "tmp/\nstub/\ninbox/\n" );
    make_path("$d/stub");
    spit( "$d/stub/push", <<'SH' );
#!/bin/sh
echo "push $*" >> "$STUB_DIR/calls"
cp "$3" "$STUB_DIR/pushed.tar.gz"
if [ -n "${STUB_PUSH_FAIL:-}" ]; then echo "Error: the dispatcher is not there"; exit 1; fi
echo "Sent 1 file"
echo "SHA-256 0000"
SH
    spit( "$d/stub/run", <<'SH' );
#!/bin/sh
echo "run $*" >> "$STUB_DIR/calls"
if [ "$1" = --async ]; then
  [ "$4" = lazysite-run ] || { echo "Error: machines.conf does not list '$4'"; exit 2; }
  echo "==> aidev-ctr-1  [OK  exit:0  4ms  req:0123456789abcdef]"
  exit 0
fi
# build-log TENANT MACHINE lazysite-run build-log ID FROM N
[ "$3" = lazysite-run ] || { echo "Error: machines.conf does not list '$3'"; exit 2; }
a=$1; m=$2; shift 3; set -- "$a" "$m" "$@"
echo "==> aidev-ctr-1  [OK  exit:0  4ms  req:1111111111111111]"
sed -n "$5,$(( $5 + $6 - 1 ))p" "$STUB_DIR/build-log.txt"
SH
    spit( "$d/stub/wait", <<'SH' );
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
    chmod 0755, "$d/stub/push", "$d/stub/run", "$d/stub/wait";
    spit( "$d/stub/result.txt",    $RESULT_PASS );
    spit( "$d/stub/build-log.txt", $PASS_LOG );
    git( $d, 'add',    '-A' );
    git( $d, 'commit', '-q', '-m', 'base' );
    git( $d, 'tag',    'v0.0.1' );
    return $d;
}

sub nightly {
    my ( $d, %env ) = @_;
    local $ENV{STUB_DIR}                   = "$d/stub";
    local $ENV{LAZYSITE_DISPATCHER_PUSH}   = "$d/stub/push";
    local $ENV{LAZYSITE_DISPATCHER_RUN}    = "$d/stub/run";
    local $ENV{LAZYSITE_DISPATCHER_WAIT}   = "$d/stub/wait";
    local $ENV{LAZYSITE_NIGHTLY_INBOX}     = "$d/inbox";
    local $ENV{LAZYSITE_TEST_HISTORY}      = "$d/tmp/test-history";
    local $ENV{LAZYSITE_NIGHTLY_PAUSE}     = 0;
    local $ENV{LAZYSITE_NIGHTLY_WAIT_SECS} = 7;
    local $ENV{LAZYSITE_NIGHTLY_MAX_WAITS} = 3;
    local @ENV{ keys %env }                = values %env;
    unlink "$d/stub/calls";
    my $out = run_cmd( 'bash', "$d/tools/nightly-remote.sh" );
    return ( $? >> 8, $out, slurp("$d/stub/calls"), slurp("$d/tmp/nightly/$day.log") );
}

sub last_line { my ($t) = @_; my @l = split /\n/, $t; return $l[-1] // '' }

subtest 'a pass: main is bundled, pushed, built with 4 jobs, and the last line says exit 0' => sub {
    my $d = rig();
    my ( $rc, $out, $calls, $log ) = nightly($d);
    is( $rc, 0, 'exit 0' ) or diag( $out, $log );
    my $sha = git( $d, 'rev-parse', '--short=12', 'main' );
    like( $calls, qr/^push lazysite aidev-ctr-1 \Q$d\E\/tmp\/nightly-remote\/nightly-$sha\.tar\.gz \S+\/nightly-$sha\.tar\.gz 7450 1800$/m,
        'the archive of main is pushed' );
    like( $calls, qr/^run --async lazysite aidev-ctr-1 lazysite-run build-run nightly-$sha\.tar\.gz main 4 soak$/m,
        'build-run starts asynchronously on main with 4 jobs and the soak tier' );
    like( $calls, qr/^wait lazysite aidev-ctr-1 wait 0123456789abcdef 7$/m, 'and the wait is on that request' );
    like( $calls, qr/^run lazysite aidev-ctr-1 lazysite-run build-log 20261207T003000Z-0123456789ab 1 1000$/m, 'a pass reads the log too, for the test history' );
    my $sha0 = git( $d, 'rev-parse', '--short=12', 'main' );
    my @rows = grep { length } split /\n/, slurp( glob("$d/tmp/test-history/*.tsv") );
    is( scalar @rows, 2, 'one row per test file in the history' ) or diag( join "\n", @rows );
    like( $rows[0], qr/^\d{4}-\d\d-\d\dT[\d:]+Z\tnightly\taidev-ctr-1\t\Q$sha0\E\tt\/unit\/x\/01-a\.t\tpass\t-\t0\.812$/, 'a pass with the time the log gave, the test count unknown' );
    like( $rows[1], qr/\tnightly\taidev-ctr-1\t\Q$sha0\E\tt\/unit\/x\/02-b\.t\tskip\t-\t-$/, 'a skip, its time unknown' );
    my $tar = run_cmd( 'tar', '-tzf', "$d/stub/pushed.tar.gz" );
    like( $tar, qr/nightly\.bundle/, 'the archive holds the bundle' );
    my $v = run_cmd( 'git', 'bundle', 'list-heads', "$d/tmp/nightly-remote/bundle/nightly.bundle" );
    like( $v, qr{refs/heads/main},    'the bundle carries main' );
    like( $v, qr{refs/tags/v0\.0\.1}, '...and the tags' );
    like( last_line($log), qr/^\Q$day\E \d\d:\d\d:\d\d nightly: prove exit 0$/, 'the last line of tmp/nightly/DATE.log' );
    ok( !-e "$d/inbox", 'and nothing is filed in the inbox' );
};

subtest 'a fail: the last line says exit 1 and the log names the failing file and its first failed assertion' => sub {
    my $d = rig();
    spit( "$d/stub/result.txt",    $RESULT_FAIL );
    spit( "$d/stub/build-log.txt", $BUILD_LOG );
    my ( $rc, $out, $calls, $log ) = nightly($d);
    is( $rc, 1, 'exit 1' ) or diag( $out, $log );
    like( last_line($log), qr/^\Q$day\E \d\d:\d\d:\d\d nightly: prove exit 1$/, 'the last line' );
    like( $calls, qr/^run lazysite aidev-ctr-1 lazysite-run build-log 20261207T003000Z-0123456789ab 1 1000$/m,
        'the build machine log was read, from line 1' );
    like( $log, qr/^t\/unit\/x\/01-a\.t \| the widget renders \|/m, 'the failing file with its first failed assertion' );
    like( slurp( glob("$d/tmp/test-history/*.tsv") ), qr/\tt\/unit\/x\/01-a\.t\tfail\t3\t-\n/, 'and the failure is a row in the history, with its 3 tests' );
    unlike( $log, qr/a later one/, 'and only the first' );
    my $sha = git( $d, 'rev-parse', '--short=12', 'main' );
    my $rep = "$d/inbox/$day-nightly-suite-failed-on-$sha.md";
    ok( -f $rep, 'a report is filed in the inbox, named as the local nightly named it' ) or diag( join ' ', glob("$d/inbox/*") );
    like( slurp($rep), qr/^t\/unit\/x\/01-a\.t \| the widget renders \|/m, 'with the same digest' );
};

subtest 'a soak FAIL beside a suite pass: the soak line is logged, a soak report is filed, the exit stays 0' => sub {
    my $d = rig();
    ( my $r = $RESULT_PASS ) =~ s/^(Files=)/soak: FAIL requests=900 wrong=2 lost=0 leaked=1 5xx_outside=0 seconds=1200\n$1/m;
    spit( "$d/stub/result.txt", $r );
    my ( $rc, $out, $calls, $log ) = nightly($d);
    is( $rc, 0, 'exit 0: the suite passed' ) or diag( $out, $log );
    like( $log, qr/nightly: soak: FAIL requests=900 wrong=2/, 'the soak line is in the log' );
    like( last_line($log), qr/nightly: prove exit 0$/, 'and the last line is still prove\'s' );
    my $sha = git( $d, 'rev-parse', '--short=12', 'main' );
    my $rep = "$d/inbox/$day-nightly-soak-failed-on-$sha.md";
    ok( -f $rep, 'a soak report is filed in the inbox' ) or diag( join ' ', glob("$d/inbox/*") );
    like( slurp($rep), qr/soak: FAIL requests=900 wrong=2 lost=0 leaked=1/, 'naming the soak line' );
    ok( !-e "$d/inbox/$day-nightly-suite-failed-on-$sha.md", 'and no suite report' );
};

subtest 'a soak PASS is logged and files nothing' => sub {
    my $d = rig();
    ( my $r = $RESULT_PASS ) =~ s/^(Files=)/soak: PASS requests=900 wrong=0 lost=0 leaked=0 5xx_outside=0 seconds=1200\n$1/m;
    spit( "$d/stub/result.txt", $r );
    my ( $rc, $out, $calls, $log ) = nightly($d);
    is( $rc, 0, 'exit 0' ) or diag( $out, $log );
    like( $log, qr/nightly: soak: PASS requests=900/, 'the soak line is in the log' );
    ok( !-e "$d/inbox", 'and nothing is filed' );
};

subtest 'a run that never ends is stopped at the bound, and its last line says 124' => sub {
    my $d = rig();
    my ( $rc, $out, $calls, $log ) = nightly( $d, STUB_NEVER_DONE => 1, LAZYSITE_NIGHTLY_MAX_WAITS => 2 );
    is( $rc, 1, 'exit 1' ) or diag( $out, $log );
    my @w = $calls =~ /^wait lazysite aidev-ctr-1 wait /mg;
    is( scalar @w, 2, 'exactly the allowed number of waits' );
    like( $calls, qr/^wait lazysite aidev-ctr-1 stop 0123456789abcdef$/m, 'then the run is asked to stop' );
    like( last_line($log), qr/nightly: prove exit 124$/, 'the last line' );
};

subtest 'a push that fails stops the night: no build-run, last line exit 98' => sub {
    my $d = rig();
    my ( $rc, $out, $calls, $log ) = nightly( $d, STUB_PUSH_FAIL => 1 );
    is( $rc, 1, 'exit 1' ) or diag( $out, $log );
    unlike( $calls, qr/^run /m, 'build-run was not started' );
    like( last_line($log), qr/nightly: prove exit 98$/, 'the last line' );
};

subtest 'an answer with no prove line is a failure, never a pass' => sub {
    my $d = rig();
    spit( "$d/stub/result.txt", "the dispatcher answered nothing useful\n" );
    my ( $rc, $out, $calls, $log ) = nightly($d);
    is( $rc, 1, 'exit 1' ) or diag( $out, $log );
    like( last_line($log), qr/nightly: prove exit 98$/, 'the last line' );
};

done_testing();
