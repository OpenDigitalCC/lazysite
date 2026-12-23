#!/usr/bin/perl
# SM1643: the measurement run, for the lab VM (never for ai-dev: it writes a log
# of 455 MB and reads it). It makes no network access.
#
#   bench.pl --out DIR --src SRCDIR --label NAME [--site DIR] [--days 20] [--lines 100000]
#            [--tokens 20000] [--accounts 0] [--stats-conf 'k: v|k: v'] [--max-rounds 400]
#            [--mode report|nobudget] [--keep]
#
# 1. writes the log (genlog.pl, beside this file) under SITE/lazysite/logs;
# 2. makes a timed copy of SRCDIR/extensions/stats.pl (probe.pl) beside it;
# 3. mode report (the page's way): `--scan` over and over until the answer is not
#    partial, one line per round in DIR/rounds.tsv (seconds, lines read, bytes left,
#    cache bytes), each round's phases in DIR/probe.jsonl; mode nobudget: one
#    `--export --no-budget` read;
# 4. then the requests the page sends once the log is read (the scan, the index, the
#    30-day window with by_account) and the other selectors, each timed in
#    DIR/requests.tsv, each answer in DIR/answers/NAME.json with the clock and the
#    work counters taken out, so two runs can be compared with cmp;
# 5. removes the site (and its log) unless --keep.
use strict;
use warnings;
use FindBin;
use Time::HiRes qw(time sleep);
use JSON::PP ();
use File::Path qw(make_path remove_tree);

my %o = ( days => 20, lines => 100_000, tokens => 20_000, accounts => 0, 'max-rounds' => 400,
    mode => 'report', 'stats-conf' => '', probe => 1 );
while (@ARGV) {
    my $k = shift @ARGV;
    if ( $k eq '--keep' ) { $o{keep} = 1; next }
    $k =~ s/\A--// or die "bad argument $k\n";
    $o{$k} = shift @ARGV;
}
for (qw(out src label)) { defined $o{$_} or die "bench: --$_ is required\n" }
my $out  = $o{out};
my $site = $o{site} // "/var/tmp/sm1643-$o{label}-$$";
make_path( "$out/answers", "$site/lazysite/logs", "$site/lazysite/cache" );

my $src = $o{src};
my $stats;
if ( $o{probe} ) {
    $stats = "$src/extensions/stats-probe.pl";
    system( $^X, "$FindBin::Bin/probe.pl", "$src/extensions/stats.pl", $stats ) == 0 or die "probe copy failed\n";
}
else { $stats = "$src/extensions/stats.pl" }

open my $cf, '>', "$site/lazysite/lazysite.conf" or die $!;
print {$cf} "site_url: https://demo.example.io\nfirst_party: true\n";
close $cf;
if ( length $o{'stats-conf'} ) {
    open my $sf, '>', "$site/lazysite/stats.conf" or die $!;
    print {$sf} join( "\n", split /\|/, $o{'stats-conf'} ), "\n";
    close $sf;
}

my $t0 = time;
system( $^X, "$FindBin::Bin/genlog.pl", '--dir', "$site/lazysite/logs", '--days', $o{days},
    '--lines', $o{lines}, '--tokens', $o{tokens}, '--accounts', $o{accounts} ) == 0
    or die "genlog failed\n";
printf "log written in %.1fs\n", time - $t0;

my $json = JSON::PP->new->canonical;
$ENV{SM_PROBE_OUT} = "$out/probe.jsonl";

sub call {
    my ( $name, @a ) = @_;
    local $ENV{SM_PROBE_LABEL} = $name;
    my $cmd = join ' ', map { quotemeta } $^X, $stats, @a, '--docroot', $site;
    my $s   = time;
    my $txt = `$cmd 2>/dev/null`;
    my $w   = time - $s;
    my $d   = eval { JSON::PP::decode_json($txt) };
    return ( $w, $d, length $txt );
}

sub cache_bytes {
    my $n = 0;
    for my $f ( glob("$site/lazysite/cache/stats-export*"), glob("$site/lazysite/cache/stats-export*/*") ) {
        $n += -s $f if -f $f;
    }
    return $n;
}

sub strip {
    my ($v) = @_;
    if ( ref $v eq 'HASH' ) {
        delete @{$v}{qw(generated work partial ingest)};
        strip($_) for values %$v;
    }
    elsif ( ref $v eq 'ARRAY' ) { strip($_) for @$v }
    return $v;
}

# What the core holds: bytes per top-level key, and per day-bucket key summed over the days
# (written to shape-<when>.txt; --shape-at N also writes it after round N).
sub shape {
    my ($when) = @_;
    my $core = "$site/lazysite/cache/stats-export.json";
    open my $cfh, '<', $core or die "shape: $core: $!";
    my $c = do { local $/; JSON::PP::decode_json(<$cfh>) };
    close $cfh;
    open my $sh, '>', "$out/shape-$when.txt" or die $!;
    printf {$sh} "core file bytes %d\n", -s $core;
    printf {$sh} "top %-14s %10d\n", $_, length $json->encode( [ $c->{$_} ] ) for sort keys %$c;
    my ( %sum, $n );
    for my $day ( keys %{ $c->{days} } ) {
        $n++;
        $sum{$_} += length $json->encode( [ $c->{days}{$day}{$_} ] ) for keys %{ $c->{days}{$day} };
    }
    printf {$sh} "day %-14s %10d total over %d days\n", $_, $sum{$_}, $n for sort { $sum{$b} <=> $sum{$a} } keys %sum;
    close $sh;
    return;
}

open my $rq, '>', "$out/requests.tsv" or die $!;
select( ( select($rq), $| = 1 )[0] );
print {$rq} "name\tseconds\tbytes_out\tok\n";
sub request {
    my ( $name, @a ) = @_;
    my ( $w, $d, $len ) = call( $name, @a );
    printf {$rq} "%s\t%.2f\t%d\t%s\n", $name, $w, $len, ( ref $d eq 'HASH' && $d->{ok} ? 1 : 0 );
    if ( ref $d ) {
        open my $af, '>', "$out/answers/$name.json" or die $!;
        print {$af} $json->encode( strip($d) );
        close $af;
    }
    printf "%-40s %8.2fs\n", $name, $w;
    return $d;
}

open my $rd, '>', "$out/rounds.tsv" or die $!;
select( ( select($rd), $| = 1 )[0] );
print {$rd} "round\tseconds\tlines_read\tcum_lines\tremaining_bytes\tpartial\tcache_bytes\n";
my $cum = 0;
if ( $o{mode} eq 'nobudget' ) {
    my ( $w, $d ) = call( 'export-nobudget', '--export', '--no-budget', '--window', 30 );
    printf {$rd} "1\t%.2f\t%s\t%s\t0\t0\t%d\n", $w, '', '', cache_bytes();
}
else {
    for my $r ( 1 .. $o{'max-rounds'} ) {
        my ( $w, $d ) = call( "scan-$r", '--scan' );
        my $n    = ref $d eq 'HASH' ? ( $d->{ingest}{lines_read} // 0 ) : 0;
        my $part = ref $d eq 'HASH' && $d->{partial} ? 1 : 0;
        $cum += $n;
        printf {$rd} "%d\t%.2f\t%d\t%d\t%d\t%d\t%d\n", $r, $w, $n, $cum,
            ( ref $d eq 'HASH' ? ( $d->{ingest}{remaining_bytes} // 0 ) : -1 ), $part, cache_bytes();
        printf "round %3d %8.2fs lines %6d cum %8d partial %d\n", $r, $w, $n, $cum, $part;
        shape("round$r") if defined $o{'shape-at'} && $o{'shape-at'} == $r;
        last unless $part;
    }
}

# What the page sends once the log is read, in its order, then the selectors.
my @days = sort map { m{access-(\d{4})(\d{2})(\d{2})} ? "$1-$2-$3" : () } glob("$site/lazysite/logs/access-*.jsonl");
my ( $d1, $dn ) = ( $days[1] // $days[0], $days[-2] // $days[-1] );
( my $mon = $days[0] ) =~ s/-\d\d\z//;
request( 'page-1-scan',    '--scan' );
request( 'page-2-index',   '--export', '--window', 30, '--index' );
request( 'page-3-window-by-account', '--export', '--window', 30, '--by-account' );
request( 'sel-window-7',   '--export', '--window', 7 );
request( 'sel-window-30',  '--export', '--window', 30 );
request( 'sel-by-host',    '--export', '--window', 30, '--by-host' ) unless $o{'skip-by-host'};
request( 'sel-day-1',      '--export', '--window', 30, '--day', $d1 );
request( 'sel-day-n',      '--export', '--window', 30, '--day', $dn );
request( 'sel-month',      '--export', '--window', 30, '--month', $mon );
request( 'sel-trails-1',   '--export', '--window', 30, '--trails', $d1 );
request( 'sel-action-trails', '--action', 'trails', '--choice', $d1 );
request( 'page-4-scan-again', '--scan' );
close $rq;
close $rd;

shape('end') if $o{shape};

printf "cache bytes at the end: %d\n", cache_bytes();
remove_tree($site) unless $o{keep};
unlink $stats if $o{probe};
print "done\n";
