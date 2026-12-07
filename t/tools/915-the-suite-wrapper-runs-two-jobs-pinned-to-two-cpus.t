#!/usr/bin/perl
# n982: THE SUITE WRAPPER RUNS TWO JOBS, PINNED TO CPUS 0,1, AND NEVER ONE PER CORE.
#
# On 2026-12-07 the shared 8-vCPU dev VM wedged after the nightly ran the whole suite
# on it with `prove -lr -j<nproc>`. Home-tech rules W-2 and W-3: run under nice 19 and
# `taskset -c 0,1` with a timeout, at most two jobs. So tools/suite.sh defaults to
# -j2 whatever nproc says, pins prove with taskset when taskset is there, and lets a
# machine of its own (the build machine) change both through LAZYSITE_SUITE_JOBS and
# LAZYSITE_SUITE_CPUS (a taskset CPU list; set but empty means no pin).
#
# Driven in a scratch repository with the real suite.sh, a `prove` and a `taskset`
# on PATH that record their arguments (the stub taskset runs what it is given
# unpinned). No real suite runs.
use strict;
use warnings;
use Test::More;

# The two-core defaults are a shared host's (tools/heavy-lock.sh heavy_shared); say this is one,
# so the test holds on a build machine too.
$ENV{LAZYSITE_HOST_SHARED} = 1;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Copy qw(copy);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd run_child);
use RecorderCopy qw(copy_recorder);

delete @ENV{ grep { /^LAZYSITE_(?:STAGE_|PF_|HEAVY_|COVER_|NIGHTLY_|SUITE_)/ } keys %ENV };
my $root = repo_root();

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

sub repo {
    my $d = tempdir( CLEANUP => 1 );
    git( $d, 'init',   '-q',         '-b', 'main' );
    git( $d, 'config', 'user.email', 't@example.invalid' );
    git( $d, 'config', 'user.name',  't' );
    make_path("$d/tools");
    copy( "$root/tools/suite.sh", "$d/tools/suite.sh" ) or die $!;
    copy( "$root/tools/$_", "$d/tools/$_" ) or die "$_: $!" for qw(heavy-lock.sh preflight.sh stage-default.sh failure-digest.pl);
copy_recorder( $root, $d );    # SM1548
    spit( "$d/.gitignore", "tmp/\ncalls\nbin/\ninbox/\n" );
    spit( "$d/bin/prove", <<'SH' );
#!/bin/sh
echo "PROVE $*" >> "$STUB_CALLS"
echo "Files=2, Tests=5,  0 wallclock secs"
SH
    spit( "$d/bin/taskset", <<'SH' );
#!/bin/sh
# taskset -c LIST CMD...: the probe (`... true`) is not recorded.
list=$2
shift 2
[ "$1" = true ] && exit 0
echo "TASKSET -c $list $1" >> "$STUB_CALLS"
exec "$@"
SH
    chmod 0755, "$d/bin/prove", "$d/bin/taskset";
    git( $d, 'add', '-A' );
    git( $d, 'commit', '-q', '-m', 'base' );
    return $d;
}

sub suite {
    my ( $d, $args, %env ) = @_;
    local $ENV{PATH}       = "$d/bin:$ENV{PATH}";
    local $ENV{STUB_CALLS} = "$d/calls";
    local $ENV{LAZYSITE_NIGHTLY_INBOX} = "$d/inbox";
    local @ENV{ keys %env } = values %env;
    unlink "$d/calls";
    my $out = run_cmd( 'bash', "$d/tools/suite.sh", @$args );
    return ( $? >> 8, $out, slurp("$d/calls") );
}

subtest 'the default is two jobs, pinned to CPUs 0,1' => sub {
    my $d = repo();
    my ( $rc, $out, $calls ) = suite( $d, [] );
    is( $rc, 0, 'exit 0' ) or diag($out);
    like( $calls, qr/^PROVE --exec \S+\/test-file-limit\.sh --formatter TestHistory -lr -j2 t\/$/m, 'prove -lr -j2 t/, whatever nproc says' );
    like( $calls, qr/^TASKSET -c 0,1 prove$/m, 'run under taskset -c 0,1' );
    like( $out, qr/prove -lr -j2 t\//, 'and the banner says -j2' );
    unlike( $calls, qr/-j(?:[3-9]|\d\d)/, 'never a job per core' );
};

subtest 'the nightly keeps the same limits' => sub {
    my $d = repo();
    my ( $rc, $out, $calls ) = suite( $d, ['--nightly'] );
    is( $rc, 0, 'exit 0' ) or diag($out);
    like( $calls, qr/^PROVE --exec \S+\/test-file-limit\.sh --formatter TestHistory -lr -j2 t\/$/m,    'two jobs' );
    like( $calls, qr/^TASKSET -c 0,1 prove$/m, 'pinned to CPUs 0,1' );
};

subtest 'LAZYSITE_SUITE_JOBS raises the jobs; nonsense is refused' => sub {
    my $d = repo();
    my ( $rc, $out, $calls ) = suite( $d, [], LAZYSITE_SUITE_JOBS => 4 );
    is( $rc, 0, 'exit 0' ) or diag($out);
    like( $calls, qr/^PROVE --exec \S+ --formatter TestHistory -lr -j4 t\/$/m, 'four jobs when asked' );
    for my $bad ( 'x', '0', '2;3' ) {
        ( $rc, $out, $calls ) = suite( $d, [], LAZYSITE_SUITE_JOBS => $bad );
        is( $rc, 2, "'$bad' is refused" );
        is( $calls, '', '...and nothing ran' );
    }
};

subtest 'a host of its own (an HPS machine) runs a job per CPU with no pin' => sub {
    my $d = repo();
    chomp( my $n = `nproc` );
    my ( $rc, $out, $calls ) = suite( $d, [], LAZYSITE_HOST_SHARED => 0 );
    is( $rc, 0, 'exit 0' ) or diag($out);
    like( $calls, qr/^PROVE --exec \S+ --formatter TestHistory -lr -j\Q$n\E t\/$/m, "one job per CPU ($n)" );
    unlike( $calls, qr/^TASKSET/m, 'and no pin' );
};

subtest 'LAZYSITE_SUITE_CPUS changes the pin; empty means none' => sub {
    my $d = repo();
    my ( $rc, $out, $calls ) = suite( $d, [], LAZYSITE_SUITE_CPUS => '2,3' );
    is( $rc, 0, 'exit 0' ) or diag($out);
    like( $calls, qr/^TASKSET -c 2,3 prove$/m, 'the given CPU list' );
    ( $rc, $out, $calls ) = suite( $d, [], LAZYSITE_SUITE_CPUS => '' );
    is( $rc, 0, 'exit 0 with no pin' ) or diag($out);
    like( $calls, qr/^PROVE --exec \S+\/test-file-limit\.sh --formatter TestHistory -lr -j2 t\/$/m, 'prove still ran' );
    unlike( $calls, qr/TASKSET/, 'and without taskset' );
};

done_testing();
