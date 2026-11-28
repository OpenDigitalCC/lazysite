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
use TestHelper qw(repo_root run_child);

my $root = repo_root();
my $sh   = "$root/tools/bench-surfaces.sh";
my $d    = tempdir( CLEANUP => 1 );

sub on_path { my $n = shift; return scalar grep { -x "$_/$n" } split /:/, $ENV{PATH} }

plan skip_all => 'git is not installed on this host'      unless on_path('git');
plan skip_all => 'this tree is not a git checkout'        unless -e "$root/.git";
plan skip_all => 'taskset is not installed on this host'  unless on_path('taskset');

sub run {
    my ( $base_dir, @args ) = @_;
    local $ENV{BENCH_COUNTERS_CLONE_DIR} = $base_dir;
    delete $ENV{BENCH_SURFACES_CONSTRAINED};
    delete $ENV{BENCH_COUNTERS_STUB};
    delete $ENV{BENCH_COUNTERS_CLONE_OF};
    my $r = run_child( [ '/bin/bash', $sh, '--counters', '--n', 2, '--surface', 'page', @args ], stderr => 'merge', timeout => 600 );
    return ( $? >> 8, $r->{out} );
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
    like( $out, qr/BENCH_COUNTERS_CLONE_DIR/,                  '...and the setting that moves the clone' );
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
    skip 'strace is not installed on this host', 7 unless on_path('strace');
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

    # a place with no lib above it is the gate's: the baseline and a check of the same tree agree
    my ( $rc2, $out2 ) = run( $base, '--check', '--counters-file', $file );
    is( $rc2, 0, 'a check against that baseline passes, whichever directory the tree sits in' ) or diag($out2);

    # the same count from another depth of the clean place
    my $deep = "$d/a/b/c/clean";
    make_path($deep);
    my $file2 = "$d/baseline2.json";
    my ( $rc3, $out3 ) = run( $deep, '--baseline', '--counters-file', $file2 );
    is( $rc3, 0, 'a baseline taken from a deeper clean place' ) or diag($out3);
    my $one = -f $file  ? json_file($file)  : {};
    my $two = -f $file2 ? json_file($file2) : {};
    is( $two->{surfaces}{'page/cgi'}{failed_stats}, $one->{surfaces}{'page/cgi'}{failed_stats}, '...counts the same failed stats' );
}

# --- R3: the processor's lookup stops at the first candidate that has the module
SKIP: {
    skip 'strace cannot trace here', 2 unless on_path('strace') && system( 'strace', '-qq', '-o', "$d/probe", '-e', 'trace=execve', $^X, '-e', '1' ) == 0 && -s "$d/probe";
    my $out = "$d/trace";
    # The BEGIN block runs first; there is no request, so the script ends later. Only its lookup is read.
    local $ENV{DOCUMENT_ROOT} = $d;
    run_child( [ 'strace', '-f', '-qq', '-o', $out, '-e', 'trace=file', $^X, "$root/lazysite-processor.pl" ], stderr => 'merge', timeout => 60 );
    open my $fh, '<', $out or die "$out: $!";
    my @probes = grep { m{Lazysite/Timing\.pm"} && m{(?:stat|access)\w*\(} } <$fh>;
    close $fh;
    my @failed = grep { /= -1 ENOENT/ } @probes;
    cmp_ok( scalar @probes, '>=', 1, 'the processor looks for Lazysite/Timing.pm' );
    is( scalar @failed, 0, 'a tree with its own lib stats no other candidate for it' ) or diag(@failed);
}

done_testing;
