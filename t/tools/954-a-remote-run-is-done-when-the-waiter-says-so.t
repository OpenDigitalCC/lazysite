#!/usr/bin/perl
# t/tools/954 - a remote run is done when the waiter says so, never when its output lacks a word (SM1585).
#
# tools/remote-build-lib.sh's remote_wait decided that a run had ended when the waiter's output
# held none of `running`, `timed out` and `still`; a finished run whose own output held one was
# waited on to the limit and then sent `stop`. It now reads the waiter's answer: dispatcher-wait
# hands on ctrl-exec's `ced wait`, which prints `Request REQ  (script: S)  [COMPLETE|PENDING]`
# and exits 0 (ended, every host passed), 1 (ended, a host failed) or 2 (still pending); anything
# else is the waiter failing.
#
# remote_wait is called directly, from a bash driver that sources the real library, with a
# stand-in dispatcher-wait named through LAZYSITE_DISPATCHER_WAIT that gives the answers listed
# for it in turn. THE REAL DISPATCHER IS NEVER CALLED.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;

my $ROOT = "$FindBin::Bin/../..";
my $LIB  = "$ROOT/tools/remote-build-lib.sh";
my $REQ  = '0123456789abcdef';

sub spit {
    my ( $p, $s ) = @_;
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $s;
    close $fh or die "$p: $!";
    return;
}

sub slurp {
    my ($p) = @_;
    return '' unless -e $p;
    open my $fh, '<', $p or die "$p: $!";
    local $/;
    return scalar <$fh>;
}

# wait_with(answers => [ [ exit, text ], ... ], max => N): runs remote_wait REQ 7 N 0 with a waiter
# that gives the answers in turn (the last again once they run out). Returns
# { rc, result, fault, calls, log }.
sub wait_with {
    my (%o) = @_;
    my $d = tempdir( CLEANUP => 1 );
    my @a = @{ $o{answers} };
    for my $i ( 0 .. $#a ) {
        spit( "$d/answer.$i", $a[$i][1] );
        spit( "$d/exit.$i",   "$a[$i][0]\n" );
    }
    spit( "$d/wait", <<'SH' );
#!/bin/bash
echo "wait $*" >> "$STUB_DIR/calls"
if [ "$3" = stop ]; then echo "stopped"; exit 0; fi
n=$(cat "$STUB_DIR/n" 2>/dev/null || echo 0)
[ -e "$STUB_DIR/answer.$n" ] || n=$((n - 1))
echo $((n + 1)) > "$STUB_DIR/n"
cat "$STUB_DIR/answer.$n"
exit "$(cat "$STUB_DIR/exit.$n")"
SH
    chmod 0755, "$d/wait";
    spit( "$d/driver.sh", <<'SH' );
#!/bin/bash
set -u
LOG=$STUB_DIR/log
say() { echo "$*" >> "$LOG"; }
# shellcheck source=/dev/null
source "$LIB"
remote_init lazysite aidev-ctr-1
rc=0
remote_wait "$REQ" 7 "$MAX" 0 || rc=$?
printf '%s\n' "$rc" > "$STUB_DIR/rc"
printf '%s' "$RESULT" > "$STUB_DIR/result"
printf '%s' "${WAIT_FAULT:-}" > "$STUB_DIR/fault"
SH
    local $ENV{STUB_DIR}                 = $d;
    local $ENV{LIB}                      = $LIB;
    local $ENV{REQ}                      = $REQ;
    local $ENV{MAX}                      = $o{max} // 3;
    local $ENV{LAZYSITE_DISPATCHER_WAIT} = "$d/wait";
    local $ENV{LAZYSITE_DISPATCHER_DIR}  = "$d/no-dispatcher-here";
    system( 'bash', "$d/driver.sh" ) == 0 or die "driver failed: $?";
    my %r = map { ( $_ => slurp("$d/$_") ) } qw(rc result fault calls log);
    chomp $r{rc};
    return \%r;
}

sub done_text {
    my ( $exit, $body ) = @_;
    return "Request $REQ  (script: lazysite-run)  [COMPLETE]\n==> aidev-ctr-1  [done  exit:$exit]\n$body";
}
my $PENDING = "Request $REQ  (script: lazysite-run)  [PENDING]\n==> aidev-ctr-1  [running]\n";
my $WORDS   = "ok 3 - the pool is still running after a reload\nok 4 - a slow call timed out and was retried\nResult: PASS\n";

sub waits { my ($c) = @_; my @w = $c =~ /^wait lazysite aidev-ctr-1 wait \Q$REQ\E 7$/mg; return scalar @w }
sub stops { my ($c) = @_; my @s = $c =~ /^wait lazysite aidev-ctr-1 stop \Q$REQ\E$/mg; return scalar @s }

subtest 'a finished run whose output says running, still and timed out is finished on the first wait' => sub {
    my $r = wait_with( answers => [ [ 0, done_text( 0, $WORDS ) ] ] );
    is( $r->{rc}, 0, 'remote_wait returns 0' );
    is( waits( $r->{calls} ), 1, 'one wait' );
    is( stops( $r->{calls} ), 0, 'and no stop' );
    like( $r->{result}, qr/still running after a reload/, 'RESULT is the run\'s answer' );
    is( $r->{fault}, '', 'no fault' );
};

subtest 'a finished run whose host failed (exit 1, COMPLETE) is finished, never stopped' => sub {
    my $r = wait_with( answers => [ [ 1, done_text( 1, "gate exit 1 after 4500 s\nstill 3 files failed\n" ) ] ] );
    is( $r->{rc}, 0, 'remote_wait returns 0' );
    is( waits( $r->{calls} ), 1, 'one wait' );
    is( stops( $r->{calls} ), 0, 'and no stop' );
    like( $r->{result}, qr/^gate exit 1 /m, 'RESULT carries the run\'s exit for the caller' );
};

subtest 'a pending run is waited on again until it ends' => sub {
    my $r = wait_with( answers => [ [ 2, $PENDING ], [ 2, $PENDING ], [ 0, done_text( 0, "Result: PASS\n" ) ] ], max => 5 );
    is( $r->{rc}, 0, 'remote_wait returns 0' );
    is( waits( $r->{calls} ), 3, 'three waits' );
    is( stops( $r->{calls} ), 0, 'and no stop' );
};

subtest 'an unfinished run is waited on to the limit, then stopped' => sub {
    my $r = wait_with( answers => [ [ 2, $PENDING ] ], max => 3 );
    is( $r->{rc}, 1, 'remote_wait returns 1' );
    is( waits( $r->{calls} ), 3, 'exactly the allowed number of waits' );
    is( stops( $r->{calls} ), 1, 'then one stop' );
    is( $r->{fault}, '', 'no fault' );
};

subtest 'a waiter that fails is reported as such, and nothing is stopped' => sub {
    for my $case (
        [ 'dispatcher-wait refuses (exit 1, no header)',      1,   "error: lazysite-aidev-ctr-1 does not exist\n",          qr/exit 1, no request header\): error: lazysite-aidev-ctr-1 does not exist$/ ],
        [ 'an unknown request (exit 1, no header)',            1,   "No such request: $REQ\n",                               qr/exit 1, no request header\): No such request: \Q$REQ\E$/ ],
        [ 'docker exec fails (exit 126)',                      126, "OCI runtime exec failed\n",                              qr/exit 126, no request header\): OCI runtime exec failed$/ ],
        [ 'a usage refusal (exit 2, no header)',               2,   "dispatcher-wait <project> <machine-name> status <reqid>\n", qr/exit 2, no request header\)/ ],
        [ 'a header for another request',                      0,   "Request fedcba9876543210  (script: lazysite-run)  [COMPLETE]\n", qr/exit 0, no request header\)/ ],
        [ 'exit 0 on a PENDING header',                        0,   $PENDING,                                                 qr/exit 0, PENDING request header\)/ ],
        [ 'exit 2 on a COMPLETE header',                       2,   done_text( 0, "Result: PASS\n" ),                         qr/exit 2, COMPLETE request header\)/ ],
      )
    {
        my ( $what, $exit, $text, $want ) = @$case;
        my $r = wait_with( answers => [ [ $exit, $text ] ], max => 3 );
        is( $r->{rc}, 2, "$what: remote_wait returns 2" );
        is( waits( $r->{calls} ), 1, "$what: one wait" );
        is( stops( $r->{calls} ), 0, "$what: no stop" );
        like( $r->{fault}, qr/^the waiter failed \(dispatcher-wait /, "$what: WAIT_FAULT says the waiter failed" );
        like( $r->{fault}, $want, "$what: with its exit and its last line" );
        is( $r->{result}, '', "$what: no RESULT" );
        like( $r->{log}, qr/\S/, "$what: the waiter's answer is in the log" );
    }
};

subtest 'a waiter fault after pending waits stops the waiting at once' => sub {
    my $r = wait_with( answers => [ [ 2, $PENDING ], [ 1, "error: lost the machine\n" ] ], max => 5 );
    is( $r->{rc}, 2, 'remote_wait returns 2' );
    is( waits( $r->{calls} ), 2, 'two waits' );
    is( stops( $r->{calls} ), 0, 'no stop' );
};

done_testing();
