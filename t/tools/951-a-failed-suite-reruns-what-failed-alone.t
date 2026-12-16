#!/usr/bin/perl
# n1002: A FAILED SUITE RE-RUNS WHAT FAILED, ALONE, BEFORE THE GATE DECIDES.
#
# Six 0.17.14 gates each failed on a timing check or two out of 2,145 files, and each such
# file passed alone on the same machine. tools/release.sh gate now runs the files prove's Test
# Summary Report names again, one at a time (-j1): all pass alone - the gate passes and the
# receipt says which (suite_rerun=); one fails alone too - the gate fails; more than
# LAZYSITE_GATE_RERUN_MAX (default 10; 0: none) or a failure naming no file - the gate fails
# with no re-run.
#
# Driven through the REAL release.sh in the scratch repository of t/lib/ReleaseRig.pm, with a
# `prove` stub on PATH that fails the files STUB_FAIL names in the suite (-lr) and the files
# STUB_FAIL_ALONE names when run alone; no real suite runs.
# Sabotage: replace each suite_rerun_or_abort call in release.sh with abort_build and the
# first subtest fails (the gate fails, no -j1 run).
use strict;
use warnings;
use Test::More;

$ENV{LAZYSITE_HOST_SHARED} = 1;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(run_cmd);
use ReleaseRig qw(spit slurp git rig_repo rig_release);

plan skip_all => 'setsid missing' unless grep { -x "$_/setsid" } split /:/, $ENV{PATH};

delete @ENV{ grep { /^LAZYSITE_(?:SUITE_|GATE_|HEAVY_)/ } keys %ENV };

my $bin   = tempdir( CLEANUP => 1 );
my $calls = "$bin/calls";
spit( "$bin/prove", <<'SH' );
#!/bin/sh
echo "PROVE $*" >> "$STUB_CALLS"
case " $* " in
  *" -lr "*)
    if [ -n "$STUB_NO_SUMMARY" ]; then echo "killed"; exit 1; fi
    if [ -n "$STUB_FAIL" ]; then
      echo "Test Summary Report"
      echo "-------------------"
      for f in $STUB_FAIL; do
        echo "$f      (Wstat: 256 (exited 1) Tests: 3 Failed: 1)"
        echo "  Failed test:  1"
      done
      echo "Files=4, Tests=9,  1 wallclock secs"
      echo "Result: FAIL"
      exit 1
    fi
    echo "Files=4, Tests=9,  1 wallclock secs"
    echo "Result: PASS"
    exit 0 ;;
  *)
    for f in $STUB_FAIL_ALONE; do
      case " $* " in *" $f "*) echo "$f .. not ok"; echo "Result: FAIL"; exit 1 ;; esac
    done
    echo "Files=1, Tests=3,  1 wallclock secs"
    echo "Result: PASS"
    exit 0 ;;
esac
SH
spit( "$bin/taskset", <<'SH' );
#!/bin/sh
shift 2
[ "$1" = true ] && exit 0
exec "$@"
SH
spit( "$bin/timeout", <<'SH' );
#!/bin/sh
shift 2
exec "$@"
SH
chmod 0755, map {"$bin/$_"} qw(prove taskset timeout);

sub gate {
    my ($env) = @_;
    my $d = rig_repo();
    unlink $calls;
    local $ENV{PATH} = "$bin:$ENV{PATH}";
    my %e = ( STUB_CALLS => $calls, %{ $env // {} } );
    my ( $rc, $out ) = rig_release( $d, \%e, 'gate', '0.1.1', '--commit', git( $d, 'rev-parse', 'main' ) );
    return ( $rc, $out, slurp($calls), slurp("$d/tmp/release-gate/0.1.1/receipt") );
}

my $A = 't/unit/a-timing-check.t';
my $B = 't/tools/b-timing-check.t';

subtest 'a file that fails in the suite and passes alone: the gate passes and says so' => sub {
    my ( $rc, $out, $c, $r ) = gate( { STUB_FAIL => $A } );
    is( $rc, 0, 'the gate passes' ) or diag($out);
    like( $c, qr/^PROVE .* -l -j1 \Q$A\E$/m, 'the failed file ran again, alone' );
    like( $out, qr/running them again, alone: \Q$A\E/, 'and the gate said so' );
    like( $r, qr/^suite_rerun=1 failed in the suite and passed alone: \Q$A\E$/m, 'the receipt names it' );
    like( $r, qr/^files=4$/m, 'the counts are the suite\'s' );
    like( $r, qr/^result=pass$/m, 'result=pass' );
};

subtest 'two files fail and pass alone: both are run again in one run, and named' => sub {
    my ( $rc, $out, $c, $r ) = gate( { STUB_FAIL => "$A $B" } );
    is( $rc, 0, 'the gate passes' ) or diag($out);
    is( scalar( () = $c =~ /^PROVE .* -l -j1 /mg ), 1, 'one re-run' );
    like( $c, qr/^PROVE .* -l -j1 .*\Q$A\E/m, 'with the first' );
    like( $c, qr/^PROVE .* -l -j1 .*\Q$B\E/m, 'and the second' );
    like( $r, qr/^suite_rerun=2 failed in the suite and passed alone: /m, 'the receipt says two' );
};

subtest 'a file that fails alone too: the gate fails' => sub {
    my ( $rc, $out, $c, $r ) = gate( { STUB_FAIL => "$A $B", STUB_FAIL_ALONE => $B } );
    isnt( $rc, 0, 'the gate fails' );
    like( $out, qr/test suite failed; not releasing/, 'as a failed suite' );
    like( $out, qr/failed again alone/, 'naming the re-run' );
    is( $r, '', 'no receipt' );
};

subtest 'more failed files than LAZYSITE_GATE_RERUN_MAX: the gate fails with no re-run' => sub {
    my ( $rc, $out, $c, $r ) = gate( { STUB_FAIL => "$A $B", LAZYSITE_GATE_RERUN_MAX => 1 } );
    isnt( $rc, 0, 'the gate fails' );
    like( $out, qr/2 files failed; at most 1 are run again alone \(LAZYSITE_GATE_RERUN_MAX\)/, 'saying why' );
    unlike( $c, qr/ -l -j1 /, 'nothing ran again' );
    is( $r, '', 'no receipt' );
    ( $rc, $out, $c ) = gate( { STUB_FAIL => $A, LAZYSITE_GATE_RERUN_MAX => 0 } );
    isnt( $rc, 0, '0 turns the re-run off' );
    unlike( $c, qr/ -l -j1 /, '...and nothing ran again' );
};

subtest 'a failure that names no file: the gate fails with no re-run' => sub {
    my ( $rc, $out, $c, $r ) = gate( { STUB_NO_SUMMARY => 1 } );
    isnt( $rc, 0, 'the gate fails' );
    like( $out, qr/prove named no failed file to run again/, 'saying why' );
    unlike( $c, qr/ -l -j1 /, 'nothing ran again' );
};

subtest 'a clean suite: no re-run, no suite_rerun' => sub {
    my ( $rc, $out, $c, $r ) = gate( {} );
    is( $rc, 0, 'the gate passes' ) or diag($out);
    unlike( $c, qr/ -l -j1 /, 'nothing ran again' );
    unlike( $r, qr/^suite_rerun=/m, 'and the receipt has no suite_rerun' );
};

done_testing();
