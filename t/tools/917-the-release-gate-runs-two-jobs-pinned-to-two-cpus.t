#!/usr/bin/perl
# n983: THE RELEASE GATE'S SUITE RUNS TWO JOBS, PINNED TO CPUS 0,1, AT NICE 19, UNDER A TIMEOUT.
#
# Home-tech rules W-2 to W-5 (the shared 8-vCPU dev VM wedged on 2026-12-07): any heavy run
# is at most two jobs, under `nice -n 19 taskset -c 0,1` and a `timeout`. tools/release.sh
# gate ran `prove -lr -j4 t/` unpinned and passed 4 to LAZYSITE_SUITE_RUNNER. Now it takes the
# limits from tools/heavy-lock.sh (heavy_jobs, heavy_limits): -j2, `taskset -c 0,1`, nice 19,
# `timeout` 6h (LAZYSITE_GATE_LIMIT); LAZYSITE_SUITE_JOBS / LAZYSITE_SUITE_CPUS change the
# first two (empty CPUS: no pin).
#
# Driven through the REAL release.sh in the scratch repository of t/lib/ReleaseRig.pm, with a
# `prove`, a `taskset` and a `timeout` on PATH that record their arguments (the stubs run what
# they are given); no real suite runs.
use strict;
use warnings;
use Test::More;

# The two-core defaults are a shared host's (tools/heavy-lock.sh heavy_shared); say this is one,
# so the test holds on a build machine too.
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
echo "Files=2, Tests=5,  0 wallclock secs"
SH
spit( "$bin/taskset", <<'SH' );
#!/bin/sh
# taskset -c LIST CMD...: the probe (`... true`) is not recorded.
list=$2
shift 2
[ "$1" = true ] && exit 0
echo "TASKSET -c $list $1" >> "$STUB_CALLS"
exec "$@"
SH
spit( "$bin/timeout", <<'SH' );
#!/bin/sh
# timeout --kill-after=N LIMIT CMD...
echo "TIMEOUT $1 $2" >> "$STUB_CALLS"
shift 2
exec "$@"
SH
spit( "$bin/runner", <<'SH' );
#!/bin/sh
echo "RUNNER jobs=$2" >> "$STUB_CALLS"
echo "Files=3, Tests=7, 1 wallclock secs" > "$3"
SH
chmod 0755, map {"$bin/$_"} qw(prove taskset timeout runner);

sub gate {
    my ( $env, @extra ) = @_;
    my $d = rig_repo();
    unlink $calls;
    local $ENV{PATH} = "$bin:$ENV{PATH}";
    my %e = ( STUB_CALLS => $calls, %{ $env // {} } );
    my ( $rc, $out ) = rig_release( $d, \%e, 'gate', '0.1.1', '--commit', git( $d, 'rev-parse', 'main' ), @extra );
    return ( $rc, $out, slurp($calls) );
}

subtest 'the default is two jobs, pinned to CPUS 0,1, at nice 19, under a 6 h timeout' => sub {
    my ( $rc, $out, $c ) = gate( {} );
    is( $rc, 0, 'the gate passes' ) or diag($out);
    like( $c, qr/^PROVE --exec \S+\/test-file-limit\.sh --formatter TestHistory -lr -j2 t\/$/m,       'prove -lr -j2 t/' );
    like( $c, qr/^TASKSET -c 0,1 prove$/m,    'under taskset -c 0,1' );
    like( $c, qr/^TIMEOUT --kill-after=60 6h$/m, 'under a 6 h timeout' );
    unlike( $c, qr/-j(?:[3-9]|\d\d)/, 'never above two jobs' );
};

subtest 'LAZYSITE_SUITE_JOBS, LAZYSITE_SUITE_CPUS and LAZYSITE_GATE_LIMIT change it' => sub {
    my ( $rc, $out, $c ) = gate( { LAZYSITE_SUITE_JOBS => 4, LAZYSITE_GATE_JOBS_MAX => 4, LAZYSITE_SUITE_CPUS => '2,3', LAZYSITE_GATE_LIMIT => '2h' } );
    is( $rc, 0, 'the gate passes' ) or diag($out);
    like( $c, qr/^PROVE --exec \S+ --formatter TestHistory -lr -j4 t\/$/m,       'four jobs when asked (and allowed)' );
    like( $c, qr/^TASKSET -c 2,3 prove$/m,    'the given CPU list' );
    like( $c, qr/^TIMEOUT --kill-after=60 2h$/m, 'the given limit' );
    ( $rc, $out, $c ) = gate( { LAZYSITE_SUITE_CPUS => '' } );
    is( $rc, 0, 'an empty CPU list: the gate passes' ) or diag($out);
    like( $c, qr/^PROVE --exec \S+\/test-file-limit\.sh --formatter TestHistory -lr -j2 t\/$/m, 'prove still ran' );
    unlike( $c, qr/TASKSET/, '...without taskset' );
};

# n1000: the build machine offers six (LAZYSITE_SUITE_JOBS=6); the gate runs three, and says so.
# Sabotage: drop the cap in release.sh and -j6 reaches prove.
subtest 'the gate runs at most three files at once unless LAZYSITE_GATE_JOBS_MAX says otherwise' => sub {
    my ( $rc, $out, $c ) = gate( { LAZYSITE_SUITE_JOBS => 6 } );
    is( $rc, 0, 'the gate passes' ) or diag($out);
    like( $c, qr/^PROVE --exec \S+ --formatter TestHistory -lr -j3 t\/$/m, 'six offered, three run' );
    like( $out, qr/6 jobs offered; the gate runs 3 \(LAZYSITE_GATE_JOBS_MAX\)/, '...and it says so' );
    ( $rc, $out, $c ) = gate( { LAZYSITE_SUITE_JOBS => 6, LAZYSITE_SUITE_RUNNER => "$bin/runner" } );
    is( $rc, 0, 'through the suite runner: the gate passes' ) or diag($out);
    like( $c, qr/^RUNNER jobs=3$/m, '...and the runner is given three' );
    ( $rc, $out, $c ) = gate( { LAZYSITE_SUITE_JOBS => 6, LAZYSITE_GATE_JOBS_MAX => 'many' } );
    isnt( $rc, 0, 'a cap that is not a number refuses the gate' );
    like( $out, qr/LAZYSITE_GATE_JOBS_MAX must be a positive number/, '...naming it' );
    unlike( $c // '', qr/^PROVE (?:--exec \S+ )?.*-lr/m, '...before the suite runs' );
};

subtest 'a job count that is not a number refuses the gate before the suite runs' => sub {
    my ( $rc, $out, $c ) = gate( { LAZYSITE_SUITE_JOBS => 'x' } );
    isnt( $rc, 0, 'the gate fails' );
    like( $out, qr/LAZYSITE_SUITE_JOBS/, 'naming the variable' );
    unlike( $c, qr/^PROVE (?:--exec \S+ )?-lr/m, 'and no suite ran' );
};

subtest 'the suite runner is given two jobs, pinned, under the timeout' => sub {
    my ( $rc, $out, $c ) = gate( { LAZYSITE_SUITE_RUNNER => "$bin/runner" } );
    is( $rc, 0, 'the gate passes' ) or diag($out);
    like( $c, qr/^RUNNER jobs=2$/m, 'the runner got 2 jobs' );
    like( $c, qr/^TASKSET -c 0,1 \S*runner$/m, 'pinned to CPUs 0,1' );
    unlike( $c, qr/^PROVE (?:--exec \S+ )?-lr -j\d+ t\/$/m, 'and the local suite did not run' );
};

done_testing();
