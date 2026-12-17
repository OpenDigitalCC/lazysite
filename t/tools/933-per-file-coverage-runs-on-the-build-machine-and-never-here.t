#!/usr/bin/perl
# SM1549: THE PER-FILE COVERAGE RUN IS SENT TO THE BUILD MACHINE, ITS RANKING IS KEPT, AND NOTHING FALLS BACK.
#
# tools/coverage-remote.sh (on ai-dev) bundles a ref, pushes it, starts `cover-run ARCHIVE REF JOBS TIER BUDGET` with
# dispatcher-run --async, waits, and stores the block between `==== unique-coverage ====` and
# `==== end unique-coverage ====` as tmp/coverage-unique/COMMIT12.tsv (LAZYSITE_COVERAGE_UNIQUE names another
# directory). When the machine cannot be reached, or answers nothing, it says so and runs NOTHING here.
#
# Driven in a scratch repository with the real coverage-remote.sh and remote-build-lib.sh and a fake
# dispatcher (the style of t/tools/927 and 930). THE REAL DISPATCHER IS NEVER CALLED. `prove` and `cover` on
# PATH, and tools/coverage-per-file.sh, are stand-ins that record a call; the calls file must hold none.
#
# Sabotage: make coverage-remote.sh run `bash tools/coverage-per-file.sh` when the push fails and the
# "unreachable" subtest fails.
use strict;
use warnings;
use Test::More;
use File::Copy qw(copy);
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child run_cmd);

delete @ENV{ grep { /^(?:LAZYSITE_(?:COVERAGE_|DISPATCHER_)|STUB_)/ } keys %ENV };
my $root = repo_root();

sub spit {
    my ( $p, $t, $mode ) = @_;
    ( my $d = $p ) =~ s{/[^/]+$}{};
    system( 'mkdir', '-p', $d );
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
    chmod $mode, $p if $mode;
    return;
}

sub slurp {
    open my $f, '<', $_[0] or return '';
    local $/;
    my $t = <$f>;
    close $f;
    return $t;
}

sub git { my ( $d, @a ) = @_; my $o = run_cmd( 'git', '-C', $d, @a ); chomp $o; return $o }

my $BLOCK = "# coverage store: 2 of 2 test files measured and current, 0 stale, 0 not yet measured (unit: 2 current, 0 stale, 0 not measured)\nt/unit/a.t\t10\t2\t0\t0\tpass\t3\t-\nt/unit/b.t\t20\t4\t7\t1\tpass\t9\t-\n";

sub scratch {
    my $d = tempdir( CLEANUP => 1 );
    git( $d, 'init',   '-q',         '-b', 'main' );
    git( $d, 'config', 'user.email', 't@example.invalid' );
    git( $d, 'config', 'user.name',  't' );
    mkdir "$d/tools";
    copy( "$root/tools/$_", "$d/tools/$_" ) or die "$_: $!" for qw(coverage-remote.sh remote-build-lib.sh);
    spit( "$d/tools/coverage-per-file.sh", "#!/bin/sh\necho LOCAL-COVERAGE >> \"\$STUB_CALLS\"\n", 0755 );
    spit( "$d/.gitignore", "tmp/\nbin/\nstub/\ncalls\n" );
    spit( "$d/README",     "x\n" );
    git( $d, 'add',      '-A' );
    git( $d, 'commit',   '-q', '-m', 'base' );
    git( $d, 'checkout', '-q', '-b', 'feature' );
    spit( "$d/F", "f\n" );
    git( $d, 'add', '-A' );
    git( $d, 'commit', '-q', '-m', 'feature' );
    # Local heavy commands that must never run.
    for my $c (qw(prove cover)) {
        spit( "$d/bin/$c", "#!/bin/sh\necho LOCAL-" . uc($c) . " \"\$*\" >> \"\$STUB_CALLS\"\nexit 0\n", 0755 );
    }
    # The fake dispatcher: three stand-ins for dispatcher-push, -run and -wait.
    spit( "$d/stub/push", <<'SH', 0755 );
#!/bin/sh
echo "DISPATCH push $*" >> "$STUB_CALLS"
if [ -n "${STUB_UNREACHABLE:-}" ]; then echo "Error: the dispatcher is not there"; exit 1; fi
cp "$3" "$STUB_DIR/pushed.tar.gz"
echo "Sent 1 file"
echo "SHA-256 0000"
SH
    spit( "$d/stub/run", <<'SH', 0755 );
#!/bin/sh
echo "DISPATCH run $*" >> "$STUB_CALLS"
if [ "$1" = --async ]; then
  [ "$4" = lazysite-run ] || { echo "Error: machines.conf does not list '$4'"; exit 2; }
  echo "==> aidev-ctr-1  [OK  exit:0  4ms  req:0123456789abcdef]"
  exit 0
fi
# TENANT MACHINE lazysite-run build-log ID FROM N
[ "$3" = lazysite-run ] || { echo "Error: machines.conf does not list '$3'"; exit 2; }
a=$1; m=$2; shift 3; set -- "$a" "$m" "$@"
echo "==> aidev-ctr-1  [OK  exit:0  4ms  req:1111111111111111]"
sed -n "$5,$(( $5 + $6 - 1 ))p" "$STUB_DIR/log.txt"
SH
    spit( "$d/stub/wait", <<'SH', 0755 );
#!/bin/sh
echo "DISPATCH wait $*" >> "$STUB_CALLS"
if [ "$3" = stop ]; then echo "stopped"; exit 0; fi
# As ced wait answers (SM1585): a Request header; exit 2 while pending, 1 when a host's exit is not 0.
if [ -n "${STUB_WAIT_FAULT:-}" ]; then echo "error: lazysite-aidev-ctr-1 does not exist" >&2; exit 1; fi
if [ -n "${STUB_NEVER_DONE:-}" ]; then printf 'Request %s  (script: lazysite-run)  [PENDING]\n==> aidev-ctr-1  [running]\n' "$4"; exit 2; fi
printf 'Request %s  (script: lazysite-run)  [COMPLETE]\n' "$4"
cat "$STUB_DIR/answer.txt"
if grep -qE '^==> [^ ]+  \[[A-Za-z]+  exit:[1-9]' "$STUB_DIR/answer.txt"; then exit 1; fi
SH
    return $d;
}

# What the build machine answers: ID, a log, and (unless STUB_LOST) the block in the answer too.
sub machine {
    my ( $d, %o ) = @_;
    my $block = defined $o{block} ? $o{block} : $BLOCK;
    my $b     = "==== unique-coverage ====\n$block==== end unique-coverage ====\n";
    my $log   = "coverage-per-file: 2 file(s)\n" . ( $o{in_log} ? $b : '' );
    spit( "$d/stub/log.txt", $log );
    my $lines = () = $log =~ /\n/g;
    my $ans   = "==> aidev-ctr-1  [OK  exit:0  3ms  req:0123456789abcdef]\n"
        . "run: 20261208T150000Z-abcdef123456 (feature at abcdef123456, -j 4)\n"
        . "cover exit 0 after 7200 s\n"
        . "log: $lines lines; read with build-log 20261208T150000Z-abcdef123456 <from-line> <lines>\n"
        . ( $o{in_answer} ? $b : '' );
    spit( "$d/stub/answer.txt", $ans );
    return;
}

sub remote {
    my ( $d, %o ) = @_;
    local $ENV{PATH}                        = "$d/bin:$ENV{PATH}";
    local $ENV{STUB_CALLS}                  = "$d/calls";
    local $ENV{STUB_DIR}                    = "$d/stub";
    local $ENV{LAZYSITE_DISPATCHER_PUSH}    = "$d/stub/push";
    local $ENV{LAZYSITE_DISPATCHER_RUN}     = "$d/stub/run";
    local $ENV{LAZYSITE_DISPATCHER_WAIT}    = "$d/stub/wait";
    local $ENV{LAZYSITE_COVERAGE_PAUSE}     = 0;
    local $ENV{LAZYSITE_COVERAGE_WAIT_SECS} = 5;
    local $ENV{LAZYSITE_COVERAGE_MAX_SECS}  = 10;
    local $ENV{STUB_UNREACHABLE}            = $o{unreachable} ? 1 : '';
    local $ENV{STUB_NEVER_DONE}             = $o{never_done}  ? 1 : '';
    local $ENV{LAZYSITE_COVERAGE_UNIQUE}    = $o{unique_dir} if $o{unique_dir};
    my $r = run_child( [ 'bash', "$d/tools/coverage-remote.sh", @{ $o{args} || [ q{--ref}, q{feature}, q{--tier}, q{unit} ] } ], stderr => 'merge' );
    return ( $r->{status} >> 8, $r->{out}, slurp("$d/calls") );
}

sub no_local {
    my ( $calls, $what ) = @_;
    unlike( $calls, qr/LOCAL-/, "$what: no prove, cover or coverage-per-file.sh ran on this machine" );
    return;
}

subtest 'the block of the answer is stored, and the run goes to the build machine' => sub {
    my $d = scratch();
    machine( $d, in_answer => 1 );
    my ( $rc, $out, $calls ) = remote($d);
    my $sha = git( $d, 'rev-parse', '--short=12', 'feature' );
    is( $rc, 0,                                    'exit 0' ) or diag($out);
    is( $out, "$d/tmp/coverage-unique/$sha.tsv\n", 'it prints where it stored the ranking' );
    is( slurp("$d/tmp/coverage-unique/$sha.tsv"), $BLOCK, 'the stored file is exactly the rows between the markers' );
    like( $calls, qr/^DISPATCH push lazysite aidev-ctr-1 \Q$d\E\/tmp\/coverage-remote\/coverage-\Q$sha\E\.tar\.gz \S+\/coverage-\Q$sha\E\.tar\.gz 7450 1800$/m, 'the archive of the ref is pushed' );
    like( $calls, qr/^DISPATCH run --async lazysite aidev-ctr-1 lazysite-run cover-run coverage-\Q$sha\E\.tar\.gz feature 4 unit 28800$/m, q{cover-run starts asynchronously on the ref, 4 jobs, the tier and the default budget} );
    like( $calls, qr/^DISPATCH wait lazysite aidev-ctr-1 wait 0123456789abcdef /m, 'and the wait is on that request' );
    unlike( $calls, qr/build-log/, 'the log is not read when the answer held the block' );
    no_local( $calls, 'a good run' );
    my $x = tempdir( CLEANUP => 1 );
    run_cmd( 'tar', '-xzf', "$d/stub/pushed.tar.gz", '-C', $x );
    my $heads = run_cmd( 'git', 'bundle', 'list-heads', "$x/coverage.bundle" );
    like( $heads, qr{refs/heads/feature$}m, 'the bundle carries the ref' );
    like( $heads, qr{refs/heads/main$}m,    '...and main' );
};

subtest 'a block the answer lost is read back from the run log' => sub {
    my $d = scratch();
    machine( $d, in_log => 1 );
    my ( $rc, $out, $calls ) = remote($d);
    my $sha = git( $d, 'rev-parse', '--short=12', 'feature' );
    is( $rc,                                      0, 'exit 0' ) or diag($out);
    is( slurp("$d/tmp/coverage-unique/$sha.tsv"), $BLOCK, 'the stored file is the block from the log' );
    like( $calls, qr/^DISPATCH run lazysite aidev-ctr-1 lazysite-run build-log 20261208T150000Z-abcdef123456 1 1000$/m, 'read with build-log from line 1' );
    no_local( $calls, 'a block read from the log' );
};

subtest 'the options: --jobs, and another directory for the rankings' => sub {
    my $d = scratch();
    machine( $d, in_answer => 1 );
    my $other = tempdir( CLEANUP => 1 );
    my ( $rc, $out, $calls ) = remote( $d, args => [ q{--ref}, q{feature}, q{--jobs}, q{2}, q{--tier}, q{tools}, q{--budget}, q{900} ], unique_dir => $other );
    my $sha = git( $d, 'rev-parse', '--short=12', 'feature' );
    is( $rc, 0, 'exit 0' ) or diag($out);
    like( $calls, qr/ cover-run coverage-\Q$sha\E\.tar\.gz feature 2 tools 900$/m, q{--jobs 2, the tier and the budget reach cover-run} );
    ok( -s "$other/$sha.tsv", 'LAZYSITE_COVERAGE_UNIQUE names the directory it is stored in' );
    ok( !-e "$d/tmp/coverage-unique", '...and the default one is not made' );
    ( $rc, $out ) = remote( $d, args => [ q{--ref}, q{feature}, q{--tier}, q{unit}, q{--jobs}, q{9} ] );
    is( $rc, 2, '--jobs 9 is refused' );
    ( $rc, $out ) = remote( $d, args => [ q{--ref}, q{nobranch}, q{--tier}, q{unit} ] );
    is( $rc, 2, 'a ref that is not a branch is refused' );
    ( $rc, $out ) = remote( $d, args => ['--bogus'] );
    is( $rc, 2, 'an unknown argument is refused' );
    ( $rc, $out ) = remote( $d, args => [ q{--tier}, q{unit} ] );
    is( $rc, 0, q{with no --ref it runs the branch checked out} ) or diag($out);
    ( $rc, $out, $calls ) = remote( $d, args => [q{--all}] );
    is( $rc, 0, q{--all names every tier} ) or diag($out);
    like( $calls, qr/ cover-run coverage-\Q$sha\E\.tar\.gz feature 4 all 28800$/m, q{...and reaches cover-run as all} );
    ( $rc, $out ) = remote( $d, args => [] );
    is( $rc, 2, q{no tier and no --all: refused} );
    like( $out, qr/name what to measure: --tier unit\|tools\|integration\|journey\|smoke, or --all \(there is no default\)/, q{...saying there is no default} );
    ( $rc, $out ) = remote( $d, args => [ q{--tier}, q{lint} ] );
    is( $rc, 2, q{--tier lint: refused} );
    like( $out, qr/lint is not measured: t\/lint covers no product code/, q{...saying why} );
    ( $rc, $out ) = remote( $d, args => [ q{--tier}, q{unit}, q{--budget}, q{0} ] );
    is( $rc, 2, q{--budget 0: refused} );
};

subtest 'a build machine that cannot be reached: refused, and nothing runs here' => sub {
    my $d = scratch();
    machine( $d, in_answer => 1 );
    my ( $rc, $out, $calls ) = remote( $d, unreachable => 1 );
    is( $rc, 3, 'exit 3' ) or diag($out);
    like( $out, qr/could not be reached.*the coverage run did NOT run, here or there/, 'it says so' );
    ok( !glob("$d/tmp/coverage-unique/*"), 'nothing was stored' );
    unlike( $calls, qr/run --async/, 'no run was started' );
    no_local( $calls, 'an unreachable machine' );
};

subtest 'a run that never ends is stopped, and an answer with no ranking stores nothing' => sub {
    my $d = scratch();
    machine( $d, in_answer => 1 );
    my ( $rc, $out, $calls ) = remote( $d, never_done => 1 );
    is( $rc, 4, 'a wait that ran out: exit 4' ) or diag($out);
    like( $calls, qr/^DISPATCH wait lazysite aidev-ctr-1 stop 0123456789abcdef$/m, 'and the run was asked to stop' );
    ok( !glob("$d/tmp/coverage-unique/*"), 'nothing was stored' );
    no_local( $calls, 'a timeout' );

    machine($d);
    ( $rc, $out, $calls ) = remote($d);
    is( $rc, 3, 'an answer with no block at all: exit 3' ) or diag($out);
    like( $out, qr/no unique-coverage block came back/, '...and says so' );
    ok( !glob("$d/tmp/coverage-unique/*"), 'nothing was stored' );
    no_local( $calls, 'an answer with no block' );

    machine( $d, in_answer => 1, block => '' );
    ( $rc, $out, $calls ) = remote($d);
    is( $rc, 1, 'a block with no rows: exit 1' ) or diag($out);
    ok( !glob("$d/tmp/coverage-unique/*"), 'nothing was stored' );
};

done_testing;
