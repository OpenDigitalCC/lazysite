#!/usr/bin/perl
# SM1643: the Phase A table from one bench run's directory (rounds.tsv and probe.jsonl).
#
#   phase-table.pl RUNDIR [LINES ...]    (default checkpoints: 200000 1000000 2000000)
#
# For each checkpoint, the round that first reaches that many lines read in total, with the
# seconds of each phase of THAT round. `read` is the read-and-parse loop (the ingest less its
# tally), `tally` the batch's counting (sessions inside it), the others as their sub names.
# "outside read" is the round's whole time less `read`: what does not grow with what the call
# was allowed to read, and should not grow with what was read before.
use strict;
use warnings;
use JSON::PP ();

my ( $dir, @cp ) = @ARGV;
defined $dir or die "usage: phase-table.pl RUNDIR [LINES ...]\n";
@cp = ( 200_000, 1_000_000, 2_000_000 ) unless @cp;

my @rounds;
open my $rf, '<', "$dir/rounds.tsv" or die "$dir/rounds.tsv: $!\n";
<$rf>;
while (<$rf>) {
    chomp;
    my ( $n, $sec, $lines, $cum, $rem, $part, $cache ) = split /\t/;
    push @rounds, { n => $n, sec => $sec, lines => $lines, cum => $cum, cache => $cache };
}
close $rf;

my %probe;
open my $pf, '<', "$dir/probe.jsonl" or die "$dir/probe.jsonl: $!\n";
while (<$pf>) {
    my $o = eval { JSON::PP::decode_json($_) } or next;
    $probe{ $o->{label} } = $o;
}
close $pf;

sub ph { my ( $o, $k ) = @_; return $o->{phases}{$k} ? $o->{phases}{$k}{s} : 0 }

my @cols = (
    [ 'load the cache',          sub { ph( $_[0], '_load_export_cache' ) } ],
    [ 'read and parse',          sub { ph( $_[0], '_export_ingest_first_party' ) - ph( $_[0], '_tally_batch' ) } ],
    [ 'tally (counting)',        sub { ph( $_[0], '_tally_batch' ) } ],
    [ 'form events',             sub { ph( $_[0], '_ingest_form_events' ) } ],
    [ 'persist durable',         sub { ph( $_[0], '_persist_durable' ) } ],
    [ 'trails flush',            sub { ph( $_[0], '_trails_flush' ) } ],
    [ 'save the cache',          sub { ph( $_[0], '_save_export_cache' ) } ],
    [ 'window view / assemble',  sub { ph( $_[0], '_page_view_from_buckets' ) + ph( $_[0], '_export_assemble' ) } ],
    [ 'by_account / by_host',    sub { ph( $_[0], '_by_account_summary' ) + ph( $_[0], '_by_host_summary' ) } ],
);

printf "%-26s", 'phase (seconds)';
printf "%14s", "at $_ lines" for @cp;
print "\n";
my @pick;
for my $c (@cp) {
    my ($r) = grep { $_->{cum} >= $c } @rounds;
    $r //= $rounds[-1];
    push @pick, $r;
}
printf "%-26s", 'round, lines read so far';
printf "%14s", "$_->{n}, $_->{cum}" for @pick;
print "\n";
for my $col (@cols) {
    printf "%-26s", $col->[0];
    for my $r (@pick) {
        my $o = $probe{"scan-$r->{n}"};
        printf "%14.2f", $o ? $col->[1]->($o) : -1;
    }
    print "\n";
}
printf "%-26s", 'whole call (wall)';
printf "%14.2f", $_->{sec} for @pick;
print "\n";
printf "%-26s", 'outside read';
for my $r (@pick) {
    my $o = $probe{"scan-$r->{n}"};
    printf "%14.2f", $o ? $r->{sec} - $cols[1][1]->($o) : -1;
}
print "\n";
printf "%-26s", 'cache bytes on disk';
printf "%14d", $_->{cache} for @pick;
print "\n";
printf "%-26s", 'lines read in the call';
printf "%14d", $_->{lines} for @pick;
print "\n";
