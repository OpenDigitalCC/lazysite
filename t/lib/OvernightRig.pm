package OvernightRig;
# SM1062: a scratch repository for driving tools/overnight.sh and
# tools/integration.pl without running a real suite or precheck.
#
# The repository has the real overnight.sh, integration.pl and suite.sh, a
# stand-in tools/nightly-remote.sh and tools/precheck.sh that record where it ran and fails when the tree
# holds PRECHECK-FAILS or OLD-BUG (a fault an older main had and a later one fixed), and a `prove` on PATH that runs each named test file (or
# every t/*.t, for -r t/) as a shell script, records the call, and prints
# prove's Wstat line for a file that exits non-zero. A test file is therefore a
# one-line shell condition on the files a stack adds.
use strict;
use warnings;
use Exporter   qw(import);
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use POSIX      qw(strftime);
use TestHelper qw(repo_root run_cmd run_child);
use RecorderCopy qw(copy_recorder);

our @EXPORT_OK = qw(scratch stack overnight queue git spit slurp today);

my $ROOT = repo_root();

sub today { return strftime( '%Y-%m-%d', localtime ) }

sub spit {
    my ( $p, $t ) = @_;
    ( my $d = $p ) =~ s{/[^/]+$}{};
    make_path($d);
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

sub git {
    my ( $d, @a ) = @_;
    my $o = run_child( [ 'git', '-C', $d, @a ], stderr => 'inherit' )->{out};
    die "git @a: exit $?" if $?;
    chomp $o;
    return $o;
}

# n989: THE FAKE DISPATCHER (the style of t/tools/916 and 925). Three stand-ins for dispatcher-push,
# -run and -wait; the real dispatcher is never called. The "build machine" is a directory of its own
# under stub/: build-run unpacks the pushed bundle, clones the branch it was given, runs every t/*.t
# of that clone as a shell script (a test file is a one-line shell condition on the files a stack
# adds), and answers as build-run does - `prove exit N`, `run: ID`, a log of the failing files. Every
# call is a "DISPATCH" line of $STUB_CALLS, and a suite run is one "REMOTE-SUITE" line, so a test can
# see what was asked of the build machine. STUB_UNREACHABLE makes the push fail; STUB_NEVER_DONE makes
# the wait never end.
sub install_dispatcher {
    my ($d) = @_;
    spit( "$d/stub/push", <<'SH' );
#!/bin/sh
echo "DISPATCH push $*" >> "$STUB_CALLS"
if [ -n "${STUB_UNREACHABLE:-}" ]; then echo "Error: the dispatcher is not there"; exit 1; fi
mkdir -p "$STUB_DIR"
cp "$3" "$STUB_DIR/pushed.tar.gz"
echo "Sent 1 file"
echo "SHA-256 0000"
SH
    spit( "$d/stub/run", <<'SH' );
#!/bin/sh
echo "DISPATCH run $*" >> "$STUB_CALLS"
if [ "$1" = --async ]; then
  # --async TENANT MACHINE lazysite-run build-run ARCHIVE REF JOBS
  # the build machine's dispatcher permits only `lazysite-run SCRIPT ARGS`: a bare script name is refused
  if [ "$4" != lazysite-run ]; then echo "Error: machines.conf does not list '$4'"; exit 2; fi
  a=$1; t=$2; m=$3; shift 4; set -- "$a" "$t" "$m" "$@"
  rm -rf "$STUB_DIR/machine"
  mkdir -p "$STUB_DIR/machine"
  tar -xzf "$STUB_DIR/pushed.tar.gz" -C "$STUB_DIR/machine" || exit 1
  git clone -q --branch "$6" "$STUB_DIR/machine/integration.bundle" "$STUB_DIR/machine/tree" || exit 1
  tree="$STUB_DIR/machine/tree"
  id="20261208T003000Z-$(git -C "$tree" rev-parse --short=12 HEAD)"
  : > "$STUB_DIR/build-log.txt"
  rc=0
  ran=
  for f in $(cd "$tree" && ls t/*.t 2>/dev/null); do
    ran="$ran $f"
    if ! ( cd "$tree" && sh "$f" ) >/dev/null 2>&1; then
      echo "$f (Wstat: 256 (exited 1) Tests: 1 Failed: 1)" >> "$STUB_DIR/build-log.txt"
      rc=1
    fi
  done
  echo "REMOTE-SUITE $6 jobs $7 ran:$ran" >> "$STUB_CALLS"
  [ "$rc" = 0 ] && echo "Result: PASS" >> "$STUB_DIR/build-log.txt"
  {
    echo "==> aidev-ctr-1  [OK  exit:$rc  3ms  req:0123456789abcdef]"
    echo "run: $id ($6 at the tip, -j $7)"
    if [ -n "${STUB_NO_ANSWER:-}" ]; then echo "the build machine answered nothing useful"; else echo "prove exit $rc after 600 s"; fi
    echo "log: $(wc -l < "$STUB_DIR/build-log.txt") lines; read with build-log $id <from-line> <lines>"
  } > "$STUB_DIR/result.txt"
  echo "==> aidev-ctr-1  [OK  exit:0  4ms  req:0123456789abcdef]"
  exit 0
fi
# TENANT MACHINE lazysite-run build-log ID FROM N
if [ "$3" != lazysite-run ]; then echo "Error: machines.conf does not list '$3'"; exit 2; fi
a=$1; m=$2; shift 3; set -- "$a" "$m" "$@"
echo "==> aidev-ctr-1  [OK  exit:0  4ms  req:1111111111111111]"
sed -n "$5,$(( $5 + $6 - 1 ))p" "$STUB_DIR/build-log.txt"
SH
    spit( "$d/stub/wait", <<'SH' );
#!/bin/sh
echo "DISPATCH wait $*" >> "$STUB_CALLS"
if [ "$3" = stop ]; then echo "stopped"; exit 0; fi
# As ced wait answers (SM1585): a Request header; exit 2 while pending, 1 when a host's exit is not 0.
if [ -n "${STUB_WAIT_FAULT:-}" ]; then echo "error: lazysite-aidev-ctr-1 does not exist" >&2; exit 1; fi
if [ -n "${STUB_NEVER_DONE:-}" ]; then printf 'Request %s  (script: lazysite-run)  [PENDING]\n==> aidev-ctr-1  [running]\n' "$4"; exit 2; fi
printf 'Request %s  (script: lazysite-run)  [COMPLETE]\n' "$4"
cat "$STUB_DIR/result.txt"
if grep -qE '^==> [^ ]+  \[[A-Za-z]+  exit:[1-9]' "$STUB_DIR/result.txt"; then exit 1; fi
SH
    chmod 0755, "$d/stub/push", "$d/stub/run", "$d/stub/wait";
    return;
}

# A repository on main with the tools, the stubs and the given test files
# ({ 't/a.t' => 'shell condition' }).
sub scratch {
    my (%tests) = @_;
    my $d = tempdir( CLEANUP => 1 );
    git( $d, 'init',   '-q',         '-b', 'main' );
    git( $d, 'config', 'user.email', 't@example.invalid' );
    git( $d, 'config', 'user.name',  't' );
    make_path("$d/tools");
    # n989: the integration's whole suite goes through tools/integration-suite-remote.sh and the
    # shared tools/remote-build-lib.sh, to the fake dispatcher below. suite.sh is still copied, so
    # that a run which went back to a local suite would run the fake `prove -lr t/` and be caught.
    copy( "$ROOT/tools/$_", "$d/tools/$_" ) or die "$_: $!"
        for qw(overnight.sh integration.pl integration-suite-remote.sh remote-build-lib.sh suite.sh heavy-lock.sh heavy-run.sh);
    copy_recorder( $ROOT, $d );    # SM1548
    install_dispatcher($d);
    # n982: the plain nightly is tools/nightly-remote.sh, which would reach the build
    # machine. The rig's stand-in records its call and writes the log's last line.
    spit( "$d/tools/nightly-remote.sh", <<'SH' );
#!/bin/sh
cd "$(dirname "$0")/.." || exit 2
echo "NIGHTLY-REMOTE in $PWD" >> "$STUB_CALLS"
d=$PWD/tmp/nightly
mkdir -p "$d"
echo "$(date '+%F %T') nightly: prove exit ${STUB_NIGHTLY_RC:-0}" >> "$d/$(date +%F).log"
exit "${STUB_NIGHTLY_RC:-0}"
SH
    chmod 0755, "$d/tools/nightly-remote.sh";
    spit( "$d/tools/precheck.sh", <<'SH' );
cd "$(dirname "$0")/.." || exit 2
echo "PRECHECK $(git log -1 --format=%s) against $(git log -1 --format=%s "$1")" >> "$STUB_CALLS"
[ -e PRECHECK-FAILS ] && { echo "precheck: FAIL"; exit 1; }
[ -e OLD-BUG ] && { echo "precheck: FAIL - OLD-BUG"; exit 1; }
echo "Files=1, Tests=1"
SH
    spit( "$d/bin/prove", <<'SH' );
#!/bin/sh
files=
skip=
kept=
for a in "$@"; do
  # SM1548: --exec and --formatter (and their values) are how the runner runs prove, not what it runs.
  if [ -n "$skip" ]; then skip=; continue; fi
  case "$a" in
    --exec|--formatter) skip=1; continue ;;
  esac
  kept="$kept $a"
  case "$a" in
    -*) ;;
    t/) files="$files $(ls t/*.t 2>/dev/null)" ;;
    *) files="$files $a" ;;
  esac
done
echo "PROVE${kept} in $PWD" >> "$STUB_CALLS"
rc=0
for f in $files; do
  if ! sh "$f"; then
    echo "$f (Wstat: 256 (exited 1) Tests: 1 Failed: 1)"
    rc=1
  fi
done
[ "$rc" = 0 ] && echo "Files=1, Tests=1, Result: PASS"
exit $rc
SH
    chmod 0755, "$d/bin/prove";
    spit( "$d/$_",         "$tests{$_}\n" ) for keys %tests;
    spit( "$d/.gitignore", "tmp/\nbin/\nstub/\ninbox/\ncalls\n" );
    git( $d, 'add', '-A' );
    git( $d, 'commit', '-q', '-m', 'base' );
    return $d;
}

# A branch NAME on FROM with one commit adding FILES ({ path => text }); kept
# checked out in its own worktree, tmp/wt-NAME, as an author would leave it.
# Returns the worktree.
sub stack {
    my ( $d, $name, $from, %files ) = @_;
    my $wt = "$d/tmp/wt-$name";
    git( $d, 'worktree', 'add', '-q', '-b', $name, $wt, $from );
    spit( "$wt/$_", $files{$_} ) for keys %files;
    git( $wt, 'add', '-A' );
    git( $wt, 'commit', '-q', '-m', $name );
    return $wt;
}

sub queue {
    my ( $d, @lines ) = @_;
    make_path("$d/tmp/overnight");
    open my $q, '>>', "$d/tmp/overnight/queue.txt" or die $!;
    print {$q} map { "$_\n" } @lines;
    close $q;
    return;
}

# Run the real overnight.sh in the scratch repository; returns (exit, output,
# results file text).
sub overnight {
    my ( $d, @args ) = @_;
    local $ENV{PATH}                   = "$d/bin:$ENV{PATH}";
    local $ENV{STUB_CALLS}             = "$d/calls";
    local $ENV{LAZYSITE_NIGHTLY_INBOX} = "$d/inbox";
    # n989: the three dispatcher commands are the fake ones; the real dispatcher is never called.
    local $ENV{STUB_DIR}                      = "$d/stub";
    local $ENV{LAZYSITE_DISPATCHER_PUSH}      = "$d/stub/push";
    local $ENV{LAZYSITE_DISPATCHER_RUN}       = "$d/stub/run";
    local $ENV{LAZYSITE_DISPATCHER_WAIT}      = "$d/stub/wait";
    local $ENV{LAZYSITE_INTEGRATION_PAUSE}    = 0;
    local $ENV{LAZYSITE_INTEGRATION_WAIT_SECS} = 5;
    my $out = run_cmd( 'bash', "$d/tools/overnight.sh", @args );
    my $rc  = $? >> 8;
    return ( $rc, $out, slurp( "$d/tmp/overnight/results-" . today() . '.txt' ) );
}

1;
