#!/usr/bin/perl
# SM1496 (ruling 290 row 1): THE COUNTERS ARE MEASURED, NOT ASSUMED.
#
# t/tools/777 drives the gate's verdict with counters it chooses. This takes the real ones for the
# anonymous page, through the CGI and through a pool worker (the two surfaces the whole plan hangs
# on), and holds what is true of the engine on any host, however loaded:
#
#   - a CGI page starts exactly one process, makes failed stat calls (the module search) and loads modules;
#   - a pooled page starts none, loads no module after the worker's first request, and costs a small
#     fraction of the CGI's CPU. This is the property the plan exists to extend to the other surfaces;
#   - the run is a baseline of itself: --check against what --baseline just took passes;
#   - against a baseline that says the CGI starts no process the gate fails, naming the surface;
#   - without strace the three counts are SKIPPED BY NAME, not zero, and CPU is still taken.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP   qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
my $sh   = "$root/tools/bench-surfaces.sh";

plan skip_all => 'taskset is not installed on this host' unless grep { -x "$_/taskset" } split /:/, $ENV{PATH};
plan skip_all => 'strace is not installed on this host'  unless grep { -x "$_/strace" } split /:/, $ENV{PATH};
plan skip_all => 'FCGI.pm is not installed, so there is no pool' unless eval { require FCGI; 1 };

my $d    = tempdir( CLEANUP => 1 );
my $base = "$d/baseline.json";

sub run {
    my ( $path, @args ) = @_;
    local $ENV{PATH} = $path // $ENV{PATH};
    delete $ENV{BENCH_SURFACES_CONSTRAINED};
    delete $ENV{BENCH_COUNTERS_STUB};
    my $r = run_child( [ '/bin/bash', $sh, '--counters', '--counters-file', $base, '--n', 2, '--surface', 'page', @args ], stderr => 'merge', timeout => 300 );
    return ( $? >> 8, $r->{out} );
}

sub json_file { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; return decode_json(<$fh>) }

# --- the real counters, as a baseline
my ( $rc, $out ) = run( undef, '--baseline' );
is( $rc, 0, 'the counters run for the anonymous page, CGI and pool' ) or diag($out);
my $b   = -f $base ? json_file($base) : {};
my $cgi = $b->{surfaces}{'page/cgi'}  || {};
my $pol = $b->{surfaces}{'page/pool'} || {};

is( $cgi->{execs}, 1, 'a CGI page starts one process' );
cmp_ok( $cgi->{failed_stats}, '>', 100, '...makes the failed stat calls of the module search' );
cmp_ok( $cgi->{modules},      '>', 20,  '...and loads the engine\'s modules' );
cmp_ok( $cgi->{cpu_ms},       '>', 0,   '...and costs CPU' );

is( $pol->{execs},   0, 'a pooled page starts no process' );
is( $pol->{modules}, 0, '...loads no module after the worker\'s first request' );
cmp_ok( $pol->{failed_stats}, '<', $cgi->{failed_stats} / 5, '...and makes a fraction of the failed stats' );
ok( defined $pol->{cpu_ms} && $pol->{cpu_ms} < $cgi->{cpu_ms}, '...and costs less CPU than the CGI page' ) or diag("$pol->{cpu_ms} vs $cgi->{cpu_ms}");

# --- it is a baseline of itself
( $rc, $out ) = run( undef, '--check' );
is( $rc, 0, 'a run checked against a baseline taken a moment ago passes' ) or diag($out);
like( $out, qr/none above the baseline/, '...and says what it checked' );

# --- and it fails a surface that starts a process the baseline says it does not
{
    $b->{surfaces}{'page/cgi'}{execs} = 0;
    open my $fh, '>', $base or die $!;
    print {$fh} JSON::PP->new->canonical->encode($b);
    close $fh;
    ( $rc, $out ) = run( undef, '--check' );
    is( $rc, 1, 'a surface that starts a process its baseline says it does not fails the gate' );
    like( $out, qr/page\/cgi execs: 1, baseline 0 \(exact\)/, '...naming the surface and the counter' ) or diag($out);
}

# --- a host with no strace is named, and the counts are not zeros
{
    my $bin = "$d/bin";
    mkdir $bin;
    for my $t (qw(taskset nice ionice perl bash sed dirname env git tar)) {
        my ($p) = grep { -x $_ } map { "$_/$t" } split /:/, $ENV{PATH};
        symlink $p, "$bin/$t" if $p;
    }
    ( $rc, $out ) = run( $bin, '--baseline' );
    isnt( $rc, 0, 'a baseline is not taken where a counter cannot be' );
    like( $out, qr/SKIPPED execs: strace is not installed on this host/, '...the skipped counter is named, with the reason' ) or diag($out);
    like( $out, qr/execs skipped/, '...and shown as skipped in the table, not as 0' );
    unlike( $out, qr/execs 0\b/, '...nowhere as a zero' );
}

done_testing();
