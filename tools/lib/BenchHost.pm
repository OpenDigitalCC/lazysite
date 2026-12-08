package BenchHost;

# SM1545: A BENCH FIGURE IS COMPARED ONLY WITH A BASELINE CAPTURED ON THE SAME HOST.
#
# The two baselines (dist/config/bench-baseline.json, read by tools/bench.pl, and
# dist/config/bench-counters-baseline.json, read by tools/bench-surfaces.pl --counters) each
# name the host that captured them (`host`, Sys::Hostname). A host's own baseline is the shipped
# file when that file names the host, else the file beside it with the host in its name:
#
#   dist/config/bench-baseline.json                     host ai-dev (the shipped one)
#   dist/config/bench-baseline.aidev-lzs-build-1.json   host aidev-lzs-build-1
#
# A check reads the baseline that names this host. When there is none it REFUSES, naming the
# baselines it found, the host each names and the command that captures one here; it never
# compares across hosts and never passes silently. A capture writes the file for this host.
use strict;
use warnings;
use JSON::PP      ();
use Sys::Hostname ();
use Exporter 'import';

our @EXPORT_OK = qw(this_host host_file named_host baseline_for_check baseline_for_capture);

sub this_host { return Sys::Hostname::hostname() }

# The file beside $default that is HOST's: bench-baseline.json -> bench-baseline.HOST.json.
sub host_file {
    my ( $default, $host ) = @_;
    ( my $safe = $host )    =~ s/[^A-Za-z0-9._-]/_/g;
    ( my $f    = $default ) =~ s/\.json\z/.$safe.json/;
    return $f;
}

# The host a baseline file names, or undef (no file, not JSON, or no host in it).
sub named_host {
    my ($file) = @_;
    return undef unless -f $file;
    my $j = eval { open my $h, '<:raw', $file or die; local $/; JSON::PP->new->decode(<$h>) };
    return ref $j eq 'HASH' && defined $j->{host} && length $j->{host} ? $j->{host} : undef;
}

# The baseline a CHECK reads: ( FILE, undef ) when a candidate names this host; ( undef, MESSAGE )
# when none does. Candidates: $explicit alone when one is given, else $default and this host's file.
# $command is the capture command for this baseline, said in the refusal.
sub baseline_for_check {
    my ( $default, $explicit, $command ) = @_;
    my $host = this_host();
    my @cand = length( $explicit // '' ) ? ($explicit) : ( $default, host_file( $default, $host ) );
    my @seen;
    for my $f (@cand) {
        next unless -f $f;
        my $h = named_host($f);
        return ( $f, undef ) if defined $h && $h eq $host;
        push @seen, sprintf( '%s names %s', $f, defined $h ? "host $h" : 'no host' );
    }
    return ( undef, "bench: no baseline for host $host (looked for: @cand); take one with: $command\n" )
        unless @seen;
    my $msg =
        "bench: this host is $host and it has no baseline of its own; a figure is compared only with a baseline captured on the same host.\n"
        . join( '', map { "bench:   $_\n" } @seen )
        . "bench: Capture one HERE, on a quiet machine, from a commit whose figures are right:\n"
        . "bench:   $command\n"
        . "bench: and commit the file it writes. Nothing was compared.\n";
    return ( undef, $msg );
}

# The file a CAPTURE writes for this host: $explicit when given; else $default when it is absent or
# names this host, else this host's file.
sub baseline_for_capture {
    my ( $default, $explicit ) = @_;
    return $explicit if length( $explicit // '' );
    return $default  if !-f $default;
    my $h = named_host($default);
    return $default if defined $h && $h eq this_host();
    return host_file( $default, this_host() );
}

1;
