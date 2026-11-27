#!/usr/bin/perl
# SM1496 (ruling 290 row 1): THE PERFORMANCE GATE HOLDS COUNTERS, NOT WALL TIME.
#
# tools/bench-surfaces.sh --counters --check compares what each surface starts and loads (processes
# started, failed stats, modules loaded, CPU) with dist/config/bench-counters-baseline.json and fails
# when a counter is above it. The measurement is t/tools/778; this drives the VERDICT with counters
# a test chooses (BENCH_COUNTERS_STUB), so every branch of it is held without timing anything:
#
#   - process, failed-stat and module counts are exact: one more fails, and the failure names the
#     surface and the counter and says how to re-baseline;
#   - CPU has a percentage margin (40 per cent and 5 ms), inside it passes and outside it fails;
#   - a counter that was SKIPPED (no strace) is named and is never a pass, and CPU is still checked;
#   - a surface with no baseline, and a baseline surface not measured, are named as NOT CHECKED;
#   - a lower counter is reported (the change that lowered it re-baselines in its commit);
#   - a baseline is not written over a rise without --accept-regression, nor where a counter is skipped.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP   qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
my $sh   = "$root/tools/bench-surfaces.sh";

plan skip_all => 'taskset is not installed on this host' unless grep { -x "$_/taskset" } split /:/, $ENV{PATH};

my $d    = tempdir( CLEANUP => 1 );
my $base = "$d/baseline.json";

sub put_json {
    my ( $file, $data ) = @_;
    open my $fh, '>', $file or die "$file: $!";
    print {$fh} encode_json($data);
    close $fh;
}

sub counters {    # one surface's four counters
    my (%c) = @_;
    return { execs => 1, failed_stats => 700, modules => 80, cpu_ms => 100, %c };
}

# Run the wrapper with the stub's counters. Returns ( exit, output ).
sub run {
    my ( $got, $skip, @args ) = @_;
    put_json( "$d/stub.json", { got => $got, skip => $skip || {} } );
    local $ENV{BENCH_COUNTERS_STUB} = "$d/stub.json";
    delete $ENV{BENCH_SURFACES_CONSTRAINED};
    my $r = run_child( [ '/bin/bash', $sh, '--counters', '--counters-file', $base, @args ], stderr => 'merge' );
    return ( $? >> 8, $r->{out} );
}

my %row = ( 'page/cgi' => counters(), 'page/pool' => counters( execs => 0, failed_stats => 27, modules => 0, cpu_ms => 10 ) );

# --- the baseline is written, and read back
my ( $rc, $out ) = run( \%row, {}, '--baseline' );
is( $rc, 0, 'a baseline is written from a run' ) or diag($out);
ok( -f $base, '...to the file named' );
my $b = decode_json( do { open my $fh, '<', $base or die; local $/; <$fh> } );
is( $b->{surfaces}{'page/cgi'}{execs}, 1, 'it records the counters per surface' );
is( $b->{surfaces}{'page/pool'}{modules}, 0, '...a pool\'s zero as a zero' );
is( $b->{margins}{cpu_pct}, 40, 'and the margin the gate applies' );
ok( $b->{host} && $b->{perl} && $b->{captured_at}, 'and where, with what, and when it was taken' );

# --- at the baseline it passes
( $rc, $out ) = run( \%row, {}, '--check' );
is( $rc, 0, 'a run equal to the baseline passes' ) or diag($out);
like( $out, qr/8 counter\(s\) checked on 2 surface\(s\), none above the baseline/, '...and says what it checked' );

# --- a count above it fails, naming the surface and the counter
for my $c ( [ execs => 2 ], [ failed_stats => 701 ], [ modules => 81 ] ) {
    my ( $counter, $v ) = @$c;
    my %up = ( %row, 'page/cgi' => counters( $counter => $v ) );
    ( $rc, $out ) = run( \%up, {}, '--check' );
    is( $rc, 1, "one more $counter fails the gate" );
    like( $out, qr/page\/cgi $counter: $v, baseline @{[ $counter eq 'execs' ? 1 : $counter eq 'modules' ? 80 : 700 ]} \(exact\)/,
        '...naming the surface, the counter, both figures and that it is exact' ) or diag($out);
    like( $out, qr/--counters --baseline --accept-regression/, '...and how to re-baseline' );
}
{
    my %up = ( %row, 'page/pool' => counters( execs => 1, failed_stats => 27, modules => 0, cpu_ms => 10 ) );
    ( $rc, $out ) = run( \%up, {}, '--check' );
    is( $rc, 1, 'a process started by a pooled request (baseline 0) fails' );
    like( $out, qr/page\/pool execs: 1, baseline 0/, '...naming the pooled surface' );
}

# --- CPU has a margin
{
    my %in = ( %row, 'page/cgi' => counters( cpu_ms => 145 ) );    # 100 * 1.4 + 5 = 145
    ( $rc, $out ) = run( \%in, {}, '--check' );
    is( $rc, 0, 'CPU at the margin (40 per cent and 5 ms over) passes' ) or diag($out);
    my %over = ( %row, 'page/cgi' => counters( cpu_ms => 150 ) );
    ( $rc, $out ) = run( \%over, {}, '--check' );
    is( $rc, 1, 'CPU beyond it fails' );
    like( $out, qr/page\/cgi cpu_ms: 150\.0, baseline 100\.0, allowed 145\.0 \(\+40% and 5 ms\)/, '...naming the surface, the figures and the margin' ) or diag($out);
    my %tiny = ( %row, 'page/pool' => counters( execs => 0, failed_stats => 27, modules => 0, cpu_ms => 18 ) );    # 10 * 1.4 + 5 = 19
    ( $rc, $out ) = run( \%tiny, {}, '--check' );
    is( $rc, 0, 'a small pooled CPU is given the 5 ms floor, so a tick of noise is not a failure' ) or diag($out);
}

# --- lower is reported, and passes
{
    my %low = ( %row, 'page/cgi' => counters( execs => 1, modules => 70 ) );
    ( $rc, $out ) = run( \%low, {}, '--check' );
    is( $rc, 0, 'a counter below the baseline passes' );
    like( $out, qr/LOWER than baseline.*\n\s+page\/cgi modules: 70, baseline 80/, '...and is reported, so the change re-baselines' ) or diag($out);
}

# --- a skipped counter is named and never a pass
{
    my %got  = ( 'page/cgi' => { cpu_ms => 100 }, 'page/pool' => { cpu_ms => 10 } );
    my %skip = map { ( $_ => 'strace is not installed on this host' ) } qw(execs failed_stats modules);
    ( $rc, $out ) = run( \%got, \%skip, '--check' );
    is( $rc, 0, 'a run without strace still checks CPU' ) or diag($out);
    for my $c (qw(execs failed_stats modules)) {
        like( $out, qr/SKIPPED $c \(every surface\): strace is not installed on this host/, "$c is SKIPPED by name, with the reason" );
    }
    like( $out, qr/2 counter\(s\) checked.*execs, failed_stats, modules SKIPPED/, '...and the verdict line says so' );
    my %slow = ( 'page/cgi' => { cpu_ms => 400 }, 'page/pool' => { cpu_ms => 10 } );
    ( $rc, $out ) = run( \%slow, \%skip, '--check' );
    is( $rc, 1, 'and CPU can still fail it' );
    ( $rc, $out ) = run( \%got, \%skip, '--baseline' );
    isnt( $rc, 0, 'a baseline is not written where a counter was skipped' );
    like( $out, qr/lacks execs, failed_stats, modules \(strace is not installed/, '...and says which and why' ) or diag($out);
}

# --- coverage in name only is named
{
    my %got = ( 'page/cgi' => counters(), 'manager/cgi' => counters() );
    ( $rc, $out ) = run( \%got, {}, '--check' );
    is( $rc, 0, 'a surface with no baseline does not fail' );
    like( $out, qr/NOT CHECKED, no baseline for: manager\/cgi/, '...it is named as not checked' ) or diag($out);
    like( $out, qr/NOT CHECKED, not measured this run: page\/pool/, 'a baseline surface that was not measured is named' ) or diag($out);
}

# --- a baseline does not move up by itself
{
    my %up = ( %row, 'page/cgi' => counters( execs => 3 ) );
    my $before = do { open my $fh, '<', $base or die; local $/; <$fh> };
    ( $rc, $out ) = run( \%up, {}, '--baseline' );
    is( $rc, 1, 'a re-baseline over a rise is refused' );
    like( $out, qr/REFUSING to re-baseline over a rise.*page\/cgi execs: 3, baseline 1/s, '...naming the counter' ) or diag($out);
    my $after = do { open my $fh, '<', $base or die; local $/; <$fh> };
    is( $after, $before, '...and the baseline file is untouched' );
    ( $rc, $out ) = run( \%up, {}, '--baseline', '--accept-regression' );
    is( $rc, 0, '--accept-regression says the rise is meant, and writes it' );
    my $now = decode_json( do { open my $fh, '<', $base or die; local $/; <$fh> } );
    is( $now->{surfaces}{'page/cgi'}{execs}, 3, '...the new figure' );
}

# --- no baseline is an error, not a pass
{
    unlink $base;
    ( $rc, $out ) = run( \%row, {}, '--check' );
    isnt( $rc, 0, 'with no baseline file the check fails' );
    like( $out, qr/no baseline .*--counters --baseline/, '...and says how to take one' );
}

# --- it is wired in
{
    my $bench = do { open my $fh, '<', "$root/tools/bench.pl" or die; local $/; <$fh> };
    like( $bench, qr/bench-surfaces\.sh.*--counters.*--check/s, 'tools/bench.pl --check runs the counters gate' );
    like( $bench, qr/perf counters: SKIPPED/, '...and says SKIPPED, by name, on a host that cannot run it' );
    ok( -f "$root/dist/config/bench-counters-baseline.json", 'the baseline is committed' );
}

done_testing();
