#!/usr/bin/perl
# tools/bench/phase0/p0-calib.pl - calibration: why this host's figures differ from the plan's
# reference (performance.md:326-328: plain CGI cache hit 62.2 ms, FastCGI 0.4 ms, mean of 50, from
# SM142; assessment 03:115). It splits the difference into the host, the extensions and the method
# by running the repo's own benchmarks, UNCHANGED, and the same method on the scratch site, with no
# extensions enabled (ext0) and with today's (ext20).
#
#   p0-calib.pl --env DIR/env.json --out RESULTS_DIR [--n 20] [--self-test]
#
# Rows (item names; each note carries the command line):
#   calib.bench.<op>.ext0                  tools/bench.pl, as it is: its own fixture site (no extensions, a
#                                          100-line-a-day access log, no hook index), 2 warm-up and 20 timed CGI
#                                          runs of the processor on a cached page, wall ms per run. It has no
#                                          option to point at another site, so it has no ext20 run.
#   calib.bench-method.render_cache_hit.<ext0|ext20>
#                                          bench.pl's method on the scratch site: the same environment
#                                          (DOCUMENT_ROOT, GET, REDIRECT_URL=/index), the same 2 + 20 runs.
#   calib.bench-surfaces.page.<cgi|pool>.<ext0|ext20>
#                                          tools/bench-surfaces.sh --docroot SCRATCH --socket POOL --n 20
#                                          --surface page, unchanged, against the scratch site (median of the
#                                          tool's total, p90 in the p95 column).
#   surface.page.cgi*.ext0, cache_hit.pool*.ext0
#                                          p0-surfaces.pl's own rows with no extensions enabled.
# The scratch site's extensions are restored to the full set when this ends.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use File::Basename ();
use File::Path     qw(make_path);
use Getopt::Long   ();
use IPC::Open3     ();
use JSON::PP       qw(decode_json);
use Symbol         ();
use P0             qw(now stats row status_row);
use P0Site         qw(set_extensions);

my %opt = ( env => '', out => '', n => 20, self_test => 0 );
Getopt::Long::GetOptions( 'env=s' => \$opt{env}, 'out=s' => \$opt{out}, 'n=i' => \$opt{n}, 'self-test' => \$opt{self_test} )
    or die "usage: p0-calib.pl --env FILE --out DIR [--n N] [--self-test]\n";
P0::init( out => $opt{out}, self_test => $opt{self_test} );

if ( $opt{self_test} ) {
    my $root = "$FindBin::Bin/../../..";
    for my $f (qw(tools/bench.pl tools/bench-surfaces.sh tools/bench-surfaces.pl tools/lib/InstallRig.pm lazysite-processor.pl)) {
        die "self-test: $root/$f is missing\n" unless -f "$root/$f";
    }
    print "self-test ok: p0-calib.pl finds the repo's benchmarks\n";
    exit 0;
}
die "p0-calib: --env and --out are required\n" unless length $opt{env} && length $opt{out};
my $E = decode_json( do { open my $f, '<', $opt{env} or die "$opt{env}: $!\n"; local $/; <$f> } );
my $ROOT = $E->{root};
unshift @INC, "$ROOT/tools/lib";
require InstallRig;
my $tmp = File::Basename::dirname( $E->{site} ) . '/calib-tmp';
make_path($tmp);
my @ALL = @{ $E->{extensions} };

sub run_capture {
    my (@cmd) = @_;
    my $err   = Symbol::gensym();
    my $pid   = IPC::Open3::open3( my $in, my $out, $err, @cmd );
    close $in;
    my $o = do { local $/; <$out> } // '';
    my $e = do { local $/; <$err> } // '';
    waitpid $pid, 0;
    return ( $? >> 8, $o, $e );
}

# 1. tools/bench.pl, unchanged.
sub step_bench {
    my $cmd = "perl $ROOT/tools/bench.pl";
    my ( $rc, $o, $e ) = run_capture( $^X, "$ROOT/tools/bench.pl" );
    die "tools/bench.pl exited $rc: $e\n" if $rc != 0;
    my $got = 0;
    for my $l ( split /\n/, $o ) {
        next unless $l =~ /^(render_cache_hit|render_miss|verify_token|verify_password|stats_export)_ms\s+([\d.]+) ms/;
        my ( $op, $v ) = ( $1, $2 + 0 );
        next unless $op =~ /^render_/;
        $got++;
        row( item => "calib.bench.$op.ext0", n => 20, mean => $v, p50 => $v, unit => 'ms', warmup => 2, reps => 20,
            note => "command: $cmd (unchanged). Its own fixture site: no extensions, no hook index, conf of two keys; 2 warm-up and 20 timed runs of `perl lazysite-processor.pl` with DOCUMENT_ROOT and REDIRECT_URL=/index, wall ms per run including process start; the tool prints one mean (in the mean column). The SM142 reference (62.2 ms CGI hit) is this method on the reference host." );
    }
    die "tools/bench.pl printed no render_ line:\n$o\n" unless $got;
    return;
}

# 2. bench.pl's method on the scratch site.
sub step_method {
    my ($mode) = @_;
    my $proc = "$ROOT/lazysite-processor.pl";
    local $ENV{DOCUMENT_ROOT}  = $E->{docroot};
    local $ENV{REQUEST_METHOD} = 'GET';
    local $ENV{QUERY_STRING}   = '';
    local $ENV{REDIRECT_URL}   = '/index';
    my $one = sub {
        my $t0  = now();
        my $out = qx($^X \Q$proc\E 2>/dev/null);
        return ( ( now() - $t0 ) * 1000, $out );
    };
    my ( undef, $first ) = $one->();
    $one->();
    my @t  = map { ( $one->() )[0] } 1 .. $opt{n};
    my $st = stats(@t);
    row( item => "calib.bench-method.render_cache_hit.$mode", stats => $st, unit => 'ms', warmup => 2, reps => scalar @t,
        note => "bench.pl's method on the scratch site with $mode: DOCUMENT_ROOT=$E->{docroot} REQUEST_METHOD=GET REDIRECT_URL=/index, `$^X $proc`, 2 warm-up, $opt{n} timed, wall ms per run; first-run output " . ( length $first ? 'non-empty' : 'EMPTY' ) );
    return;
}

# 3. tools/bench-surfaces.sh, unchanged, on the scratch site and a pool of its own.
sub step_surfaces {
    my ($mode) = @_;
    my $sock = "$tmp/calib.sock";
    unlink $sock;
    my $pool = InstallRig::start_pool(
        root => $ROOT, tmp => $tmp, docroot => $E->{docroot}, cgibin => $E->{cgibin}, sock => $sock,
        engine => "$tmp/engine", workers => 1, max_requests => 1_000_000, errlog => "$tmp/calib-pool.err",
    );
    my @cmd = ( "$ROOT/tools/bench-surfaces.sh", '--docroot', $E->{docroot} );
    push @cmd, '--socket', $sock if $pool;
    push @cmd, '--n', $opt{n}, '--surface', 'page', '--json';
    my ( $rc, $o, $e ) = eval { run_capture(@cmd) };
    my $err = $@;
    InstallRig::stop_pool($pool) if $pool;
    unlink $sock;
    die $err                                 if $err;
    die "bench-surfaces.sh exited $rc: $e\n" if $rc != 0;
    my $j = eval { decode_json($o) } or die "bench-surfaces.sh printed no JSON: $o $e\n";
    my $cmdline = join ' ', "tools/bench-surfaces.sh", '--docroot', $E->{docroot}, '--socket', $sock, '--n', $opt{n}, '--surface', 'page', '--json';
    for my $r ( @{ $j->{surfaces} // [] } ) {
        next unless $r->{surface} eq 'page' && ref $r->{phases}{total};
        my $t = $r->{phases}{total};
        my $ph = join ', ', map { sprintf '%s %.1f', $_, $r->{phases}{$_}{median} } grep { $_ ne 'total' } sort keys %{ $r->{phases} };
        row( item => "calib.bench-surfaces.page.$r->{path}.$mode", n => $r->{n}, mean => $t->{median}, p50 => $t->{median}, p95 => $t->{p90},
            unit => 'ms', warmup => 1, reps => $r->{n},
            note => "command: $cmdline (unchanged; it pins one CPU at nice 19). The tool's median total and p90 (p90 in the p95 column), Server-Timing phases (median ms): $ph; extensions: $mode" );
    }
    $pool or die "the pool did not start, so only the CGI path was run\n";
    return;
}

sub guarded {
    my ( $item, $code ) = @_;
    eval { $code->(); 1 } or status_row( $item, 'failed', "$@" =~ s/\s+\z//r );
    return;
}

my $restored = 0;
END { set_extensions( $E, \@ALL ) if $E && !$restored && @ALL }

guarded( 'calib.bench', \&step_bench );

for my $mode (qw(ext0 ext20)) {
    set_extensions( $E, $mode eq 'ext0' ? [] : \@ALL );
    if ( $mode eq 'ext0' ) {
        guarded(
            'calib.own.ext0',
            sub {
                my $rc = system( $^X, "$FindBin::Bin/p0-surfaces.pl", '--env', $opt{env}, '--out', $opt{out}, '--n', 30, '--surfaces', 'page,page-ref', '--suffix', '.ext0' );
                die "p0-surfaces.pl exited " . ( $rc >> 8 ) . "\n" if $rc != 0;
            }
        );
    }
    guarded( "calib.bench-method.$mode",   sub { step_method($mode) } );
    guarded( "calib.bench-surfaces.$mode", sub { step_surfaces($mode) } );
}
set_extensions( $E, \@ALL );
$restored = 1;
exit 0;
