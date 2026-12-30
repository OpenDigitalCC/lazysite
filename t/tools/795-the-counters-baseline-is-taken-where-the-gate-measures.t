#!/usr/bin/perl
# SM1508: THE COUNTERS BASELINE IS TAKEN WHERE THE GATE MEASURES.
#
# The processor stats every candidate lib for Lazysite/Timing.pm, so the failed stats of a request
# depend on whether a lib sits one or two levels above the tree. A baseline taken in a worktree nested
# in another checkout counted one failed stat fewer than the gate does in its stage, and the first
# 0.17.4 gate failed on it. Held here:
#
#   R1  --counters --baseline measures a CLONE of the tree's commit in a fresh directory, which is
#       removed afterwards, and writes the baseline where it was asked to;
#   R2  a place that would count differently (a lib two levels up, or another git work tree around it)
#       is refused, naming the path and the setting to change, and nothing is written;
#   R3  the processor's Timing lookup stops at the first candidate that has the module: a tree with its
#       own lib stats no other candidate.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON::PP   qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use IO::Select;
use POSIX      qw(WNOHANG _exit);
use Time::HiRes qw(time);
use TestHelper qw(repo_root);

my $root = repo_root();
my $sh   = "$root/tools/bench-surfaces.sh";
my $d    = tempdir( CLEANUP => 1 );

sub on_path { my $n = shift; return scalar grep { -x "$_/$n" } split /:/, $ENV{PATH} }

plan skip_all => 'git is not installed on this host'     unless on_path('git');
plan skip_all => 'this tree is not a git checkout'       unless -e "$root/.git";
plan skip_all => 'taskset is not installed on this host' unless on_path('taskset');

# A baseline is a clone of the tree's commit, so the tree must be a work tree git will read (a .git that is no
# repository, or one git refuses as owned by another user, cannot be cloned). The tool says so at once; here the
# file says so and ends, rather than start runs that cannot be taken.
plan skip_all => "$root has a .git that git does not read as a work tree (git rev-parse --is-inside-work-tree fails there), so no clone of it can be taken"
    unless system("git -C '$root' rev-parse --is-inside-work-tree >/dev/null 2>&1") == 0;

# The processes under $pid (its children, theirs, and anything left in its process group), one `ps` line each
# with the state, the nice value, the CPU it last ran on and what it waits in the kernel on. A process that ended
# between the list and the kill is not an error. This test drives the child itself (run_bounded below): it signals
# it and reads it while it runs, which run_child cannot do, so its `ps` is read here, a one-shot list.
sub process_tree {
    my ($pid) = @_;
    my $fmt = 'pid=,ppid=,pgid=,ni=,psr=,stat=,wchan:20=,etime=,time=,args=';
    open my $ps, '-|', 'ps', '-eo', $fmt or return ( ["ps cannot be run here: $!"], [] );
    my ( @rows, %kid );
    while ( my $l = <$ps> ) {
        $l =~ s/^\s+//;
        chomp $l;
        my ( $p, $pp, $pg ) = split ' ', $l, 4;
        next unless defined $pg;
        push @rows, [ $p, $pp, $pg, $l ];
    }
    close $ps;
    my %in = ( $pid => 1 );
    my $grew = 1;
    while ($grew) {
        $grew = 0;
        for my $r (@rows) {
            next if $in{ $r->[0] };
            next unless $in{ $r->[1] } || $r->[2] == $pid;
            $in{ $r->[0] } = 1;
            $grew = 1;
        }
    }
    my @lines = map { $_->[3] } grep { $in{ $_->[0] } } @rows;
    return ( [ 'pid ppid pgid ni psr stat wchan etime time args', @lines ], [ grep { $_ != $pid } keys %in ] );
}

# Runs a command with its stdout and stderr together, in its own process group, with no stdin, for at most $limit
# seconds. A command that is still running then is not waited for: what it printed so far and the processes under
# it are written out as diagnostics BEFORE it is killed (the whole group and every process under it), and the
# answer is ( -1, output, 1 ), so that the assertion on its exit status fails by name and the file goes on to its end.
sub run_bounded {
    my ( $limit, @argv ) = @_;
    pipe( my $rd, my $wr ) or die "pipe: $!";
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        close $rd;
        setpgrp( 0, 0 );
        open STDIN,  '<',  '/dev/null' or _exit(127);
        open STDOUT, '>&', $wr         or _exit(127);
        open STDERR, '>&', $wr         or _exit(127);
        { no warnings 'exec'; exec @argv }
        _exit(127);
    }
    close $wr;
    my ( $out, $timed ) = ( '', 0 );
    my $deadline = time() + $limit;
    my $sel      = IO::Select->new($rd);
    while ( $sel->count ) {
        my $left = $deadline - time();
        if ( $left <= 0 ) { $timed = 1; last }
        for my $fh ( $sel->can_read( $left > 1 ? 1 : $left ) ) {
            my $n = sysread $fh, my $chunk, 65536;
            if ( !$n ) { $sel->remove($fh); next }
            $out .= $chunk;
        }
    }
    my $status;
    while ( !$timed ) {
        my $w = waitpid $pid, WNOHANG;
        if ( $w == $pid || $w == -1 ) { $status = $?; last }
        $timed = 1 if time() >= $deadline;
        select undef, undef, undef, 0.05;
    }
    if ($timed) {
        my ( $lines, $kids ) = process_tree($pid);
        diag("$argv[0] (pid $pid) was still running after $limit s; what it printed so far:\n$out");
        diag( "the processes under it, before it is killed:\n" . join( "\n", @$lines ) );
        kill 'KILL', -$pid;
        kill 'KILL', @$kids, $pid;
        waitpid $pid, 0;
        close $rd;
        return ( -1, $out, 1 );
    }
    close $rd;
    return ( $status >> 8, $out, 0 );
}

sub run {
    my ( $base_dir, @args ) = @_;
    local $ENV{BENCH_COUNTERS_CLONE_DIR} = $base_dir;
    local $ENV{GIT_TERMINAL_PROMPT} = 0;
    delete local $ENV{BENCH_COUNTERS_STUB};
    delete local $ENV{BENCH_COUNTERS_CLONE_OF};
# tools/bench-surfaces.sh pins itself to ONE CPU at nice 19 with idle I/O (so that a run on a shared host cannot
# slow it): on a machine whose other jobs fill that CPU and its disk, such a run is given almost nothing, and
# one took 7 s of CPU in 250 s of wall there. This test takes counts, which the pinning does not change, and is
# itself run by the gate's harness within its limits, so it says the run is constrained and the wrapper leaves it be.
    local $ENV{BENCH_SURFACES_CONSTRAINED} = 'the test, which the gate runs within its own limits';
# A counters run is about 20 s of work alone. Its bound keeps the file inside the gate's 900 s: the file starts
# two real runs, so one that waits on something is written out (what it printed, the processes under it) and
# fails by name in 2 x 240 s.
    my ( $rc, $out, $killed ) = run_bounded( 240, '/bin/bash', $sh, '--counters', '--n', 2, '--surface', 'page', @args );

# A run that was killed cannot remove the place it staged its copy in: the test does, and says what it removed,
# so that nothing outlives the file and a later step does not find it.
    if ($killed) {
        my @staged = glob("$base_dir/bench-counters-*");
        diag( 'the killed run left ' . join( ' ', @staged ) . '; removed' ) if @staged;
        File::Path::remove_tree(@staged) if @staged;
    }
    return ( $rc, $out );
}

sub json_file { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; return decode_json(<$fh>) }

# --- R2: a lib two levels above the clone's place
{
    my $base = "$d/foreign";
    make_path("$base/lib/Lazysite");
    open my $t, '>', "$base/lib/Lazysite/Timing.pm" or die $!;
    print {$t} "1;\n";
    close $t;
    my $file = "$d/refused.json";
    my ( $rc, $out ) = run( $base, '--baseline', '--counters-file', $file );
    isnt( $rc, 0, 'a baseline in a place whose lib search would succeed above the tree is refused' );
    like( $out, qr{\Q$base\E/lib/Lazysite/Timing\.pm exists}, '...naming the path that would be found' );
    like( $out, qr/BENCH_COUNTERS_CLONE_DIR/, '...and the setting that moves the clone' );
    ok( !-e $file, '...and no baseline is written' );
}

# --- R2: another git work tree around the place
{
    my $base = "$d/enclosing";
    make_path($base);
    system( 'git', '-C', $base, 'init', '--quiet' ) == 0 or die 'git init';
    my $file = "$d/refused2.json";
    my ( $rc, $out ) = run( $base, '--baseline', '--counters-file', $file );
    isnt( $rc, 0, 'a baseline in a place inside another git work tree is refused' );
    like( $out, qr/inside another git work tree/, '...saying why' );
    ok( !-e $file, '...and no baseline is written' );
}

# --- R1: a host with no git cannot take a clone, and says so
{
    my $bin = "$d/nogit";
    mkdir $bin;
    for my $t (qw(taskset nice ionice perl bash sed dirname env)) {
        my ($p) = grep { -x $_ } map { "$_/$t" } split /:/, $ENV{PATH};
        symlink $p, "$bin/$t" if $p;
    }
    my $file = "$d/nogit.json";
    local $ENV{PATH} = $bin;
    my ( $rc, $out ) = run( "$d", '--baseline', '--counters-file', $file );
    isnt( $rc, 0, 'a baseline is refused where git is not installed' );
    like( $out, qr/git is not installed on this host/, '...saying so' );
    ok( !-e $file, '...and no baseline is written' );
}

# --- R1: the baseline is a clone's, in a fresh directory that is gone afterwards
SKIP: {
    skip 'strace is not installed on this host', 6 unless on_path('strace');
    my $base = "$d/clean";
    make_path($base);
    my $file = "$d/baseline.json";
    my ( $rc, $out ) = run( $base, '--baseline', '--counters-file', $file );
    is( $rc, 0, 'a baseline in a clean place is taken' ) or diag($out);
    like( $out, qr{measuring a clone of the tree's commit at \Q$base\E/bench-counters-\w+/tree}, '...and says it measured a clone, where' );
    opendir my $dh, $base or die $!;
    my @left = grep { !/^\./ } readdir $dh;
    closedir $dh;
    is( scalar @left, 0, '...and the clone is removed afterwards' ) or diag("@left");
    ok( -f $file, '...and the baseline is written where it was asked to be' );

    if ( !-f $file ) {
        fail('a check against that baseline passes, whichever directory the tree sits in (no baseline was taken to check against)');
        fail('...counting the same failed stats as the baseline (no baseline was taken)');
    }
    else { check_from_deeper_place( $file, "$d/baseline-counts.json" ) }
}

sub check_from_deeper_place {
    my ( $file, $file_counts ) = @_;

# This test's subject is WHERE the baseline is taken, and its counts: processes, failed stats, modules. cpu_ms
# is the host's, not the place's: the same tree measured twice, minutes apart, gave 240 ms and 365 ms on the gate
# machine with six jobs side by side (the clock of a busy host, not the code), so the check here is made against a
# copy of the baseline that holds the counts alone. The real gate keeps its cpu_ms margin (tools/bench-surfaces.pl).
    my $counts = json_file($file);
    delete $_->{cpu_ms} for values %{ $counts->{surfaces} || {} };
    open my $cf, '>', $file_counts or die "$file_counts: $!";
    print {$cf} JSON::PP->new->canonical->encode($counts);
    close $cf;

# one check, from a deeper clean place than the baseline's: the baseline and a check of the same tree agree
# whichever directory the tree sits in (a second baseline there, as this test once took, doubled the runs)
    my $deep = "$d/a/b/c/clean";
    make_path($deep);
    my ( $rc2, $out2 ) = run( $deep, '--check', '--counters-file', $file_counts );
    is( $rc2, 0, 'a check against that baseline passes, whichever directory the tree sits in' ) or diag($out2);
    my ($deep_stats) = $out2 =~ m{^\s*page/cgi\s.*?failed_stats (\d+)}m;
    my $one = json_file($file);
    is( $deep_stats, $one->{surfaces}{'page/cgi'}{failed_stats}, '...counting the same failed stats as the baseline' );
}

# --- R3: the processor's lookup stops at the first candidate that has the module
SKIP: {
    skip 'strace cannot trace here', 3 unless on_path('strace') && system( 'strace', '-qq', '-o', "$d/probe", '-e', 'trace=execve', $^X, '-e', '1' ) == 0 && -s "$d/probe";
    my $out = "$d/trace";
# The BEGIN block runs first; there is no request, so the script ends later. Only its lookup is read.
    my ( undef, undef, $stalled ) = run_bounded( 60, 'strace', '-f', '-qq', '-o', $out, '-e', 'trace=file', $^X, "$root/lazysite-processor.pl" );
    ok( !$stalled, 'the traced processor ends by itself' );
    my @trace;
    if ( open my $fh, '<', $out ) { @trace = <$fh>; close $fh }
    my @probes = grep { m{Lazysite/Timing\.pm"} && m{(?:stat|access)\w*\(} } @trace;
    my @failed = grep { /= -1 ENOENT/ } @probes;
    cmp_ok( scalar @probes, '>=', 1, 'the processor looks for Lazysite/Timing.pm' );
    is( scalar @failed, 0, 'a tree with its own lib stats no other candidate for it' ) or diag(@failed);
}

done_testing;
