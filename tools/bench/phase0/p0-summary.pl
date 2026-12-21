#!/usr/bin/perl
# tools/bench/phase0/p0-summary.pl - reads the results file of a phase-0 run, adds the rows that
# set one measurement against another (the hit-path ceiling of CORE 5.15, the budget classes of
# MODULE-SPEC 6.2) and prints a table. It measures nothing.
#
#   p0-summary.pl --out RESULTS_DIR [--self-test]
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use Getopt::Long ();
use JSON::PP     qw(decode_json);
use P0           qw(row status_row);

my %opt = ( out => '', self_test => 0 );
Getopt::Long::GetOptions( 'out=s' => \$opt{out}, 'self-test' => \$opt{self_test} ) or die "usage: p0-summary.pl --out DIR\n";
if ( $opt{self_test} ) {
    print "self-test ok: p0-summary.pl\n";
    exit 0;
}
die "p0-summary: --out is required\n" unless length $opt{out};
my $file = "$opt{out}/results.jsonl";
open my $fh, '<', $file or die "$file: $!\n";
my %R;
my @all;
while (<$fh>) {
    my $r = eval { decode_json($_) } or next;
    $R{ $r->{item} } = $r;
    push @all, $r;
}
close $fh;
P0::init( out => $opt{out} );

# 1. The hit-path ceiling (CORE 5.15, V3-M10): today's pooled hit plus the added work, against 1.2 times today's.
my ( $hit, $add ) = ( $R{'cache_hit.pool.cpu'}, $R{'hit_addons.total_p95'} );
if ( $hit && defined $hit->{p95} && $add && defined $add->{p95} ) {
    my $ceiling   = 1.2 * $hit->{p95};
    my $projected = $hit->{p95} + $add->{p95};
    row( item => 'ceiling.pooled_hit', status => 'mechanism-only', n => 1, mean => $projected, p50 => $projected, p95 => $projected, unit => 'ms',
        note => sprintf( "today's pooled hit p95 %.3f ms + the mechanisms' added work p95 %.3f ms = %.3f ms against the ceiling 1.2 x %.3f = %.3f ms: %s. A floor: the real decision-file parse, visitor-token page and deny-set 403 path are not in the added work",
            $hit->{p95}, $add->{p95}, $projected, $hit->{p95}, $ceiling, $projected <= $ceiling ? 'within' : 'OVER' ) );
}
else { status_row( 'ceiling.pooled_hit', 'skipped', 'needs cache_hit.pool.cpu and hit_addons.total_p95 in the results' ) }

# 2. The hot class (50 us per call, 100 us aggregate): core's mock dispatch against it.
my ( $disp, $samp ) = ( $R{'dispatch.mock_total'}, $R{'counters.overhead_sampled'} );
if ( $disp && defined $disp->{p95} ) {
    my $v = $disp->{p95} + ( $samp && defined $samp->{p95} ? $samp->{p95} : 0 );
    row( item => 'budget.hot_class_core_share', status => 'mechanism-only', n => 1, mean => $v, p50 => $v, p95 => $v, unit => 'us',
        note => sprintf( 'dispatch.mock_total p95 %.1f us plus the sampled-call counter overhead p95: core\'s floor per hot handler, against the hot ceiling of 50 us per call (MODULE-SPEC 6.2) which is the module\'s CPU, not core\'s (P-13 keeps them apart)', $v ) );
}

# 3. content.changed: the history commit against its 20 ms ceiling (D20).
if ( my $h = $R{'history.commit.wall'} ) {
    if ( defined $h->{p95} ) {
        row( item => 'budget.content_changed_history', status => 'measured', n => $h->{n}, mean => $h->{mean}, p50 => $h->{p50}, p95 => $h->{p95}, unit => 'ms',
            note => sprintf( 'history commit wall p95 %.1f ms against the content.changed ceiling of 20 ms: %s (D20: prefer a job if over)', $h->{p95}, $h->{p95} <= 20 ? 'within' : 'OVER' ) );
    }
}

# 4. JSON at the registry's size.
my ( $xs, $pp ) = ( $R{'json.parse_first.xs'}, $R{'json.parse_first.pp'} );
if ( $pp && defined $pp->{mean} ) {
    if ( $xs && defined $xs->{mean} ) {
        row( item => 'json.pp_over_xs_first_parse', status => 'measured', n => 1, mean => $pp->{mean} / ( $xs->{mean} || 1e-9 ), p50 => $pp->{p50} / ( $xs->{p50} || 1e-9 ), p95 => undef,
            unit => 'ratio', note => 'JSON::PP first-decode time over Cpanel::JSON::XS in a fresh process (SM1552: 65 ms against 0.62 ms)' );
    }
}

# The table.
print "\n", '=' x 100, "\n";
printf "%-42s %-15s %8s %10s %10s %10s %s\n", qw(item status n mean p50 p95 unit);
for my $r (@all) {
    my @v = map { defined $r->{$_} ? sprintf( '%.4g', $r->{$_} ) : '-' } qw(n mean p50 p95);
    printf "%-42s %-15s %8s %10s %10s %10s %s\n", $r->{item}, $r->{status}, @v, $r->{unit} // '';
}
my %count;
$count{ $_->{status} }++ for @all;
print "\nrows by status: ", join( ', ', map { "$_=$count{$_}" } sort keys %count ), "\n";
exit 0;
