#!/usr/bin/perl
# SM1643: make a TIMED COPY of extensions/stats.pl, for the lab VM. Nothing in
# the engine changes: the copy is stats.pl plus one block, inserted right after
# the line that sets $DOCROOT (before the dispatch runs), that wraps the named
# subs with Time::HiRes timers and, at exit, appends one JSON line to
# $SM_PROBE_OUT with the wall time of the whole call and each sub's inclusive
# seconds and call count. Subs that the source does not define are skipped, so
# the same probe times main's code and this branch's.
#
#   perl probe.pl SRC/extensions/stats.pl DEST/extensions/stats.pl
#
# DEST must sit beside the same lib/ as SRC (the extension finds ../lib).
use strict;
use warnings;

my ( $src, $dest ) = @ARGV;
defined $dest or die "usage: probe.pl SRC DEST\n";
open my $in, '<', $src or die "$src: $!\n";
my @lines = <$in>;
close $in;

my $block = <<'PROBE';
# ---- SM1643 probe (inserted by tools/spike/sm1643/probe.pl) ----
my %PROBE_T;
my $PROBE_T0 = do { require Time::HiRes; Time::HiRes::time() };
{
    no strict 'refs';
    no warnings 'redefine';
    for my $n (qw(
        _load_export_cache _save_export_cache _export_ingest_first_party _tally_batch
        _sessionise _close_stale_sessions _close_session _persist_durable _day_rollup _month_rollup
        _write_json_atomic _trails_flush _ingest_form_events _export_assemble
        _page_view_from_buckets _by_account_summary _by_host_summary _read_stats_index
        _finish_ingest _error_surface _load_sets _save_sets _ensure_sets _drop_stale_sets
        scan_first_party export_stats
    )) {
        next unless defined &{"main::$n"};
        my $orig = \&{"main::$n"};
        *{"main::$n"} = sub {
            my $t0 = Time::HiRes::time();
            my @r  = wantarray ? $orig->(@_) : scalar $orig->(@_);
            $PROBE_T{$n}{s} += Time::HiRes::time() - $t0;
            $PROBE_T{$n}{n}++;
            return wantarray ? @r : $r[0];
        };
    }
    my $dec = \&JSON::PP::decode_json;
    *{'JSON::PP::decode_json'} = sub {
        my $t0 = Time::HiRes::time();
        my $r  = $dec->(@_);
        $PROBE_T{json_decode}{s} += Time::HiRes::time() - $t0;
        $PROBE_T{json_decode}{n}++;
        return $r;
    };
    my $enc = \&main::encode_json;
    *{'main::encode_json'} = sub {
        my $t0 = Time::HiRes::time();
        my $r  = $enc->(@_);
        $PROBE_T{json_encode}{s} += Time::HiRes::time() - $t0;
        $PROBE_T{json_encode}{n}++;
        return $r;
    };
}
END {
    my $wall = Time::HiRes::time() - $PROBE_T0;
    if ( length( $ENV{SM_PROBE_OUT} // '' ) && open my $o, '>>', $ENV{SM_PROBE_OUT} ) {
        my %ph = map { ( $_ => { s => sprintf( '%.3f', $PROBE_T{$_}{s} ), n => $PROBE_T{$_}{n} } ) } keys %PROBE_T;
        print {$o} JSON::PP->new->canonical->encode( { label => ( $ENV{SM_PROBE_LABEL} // '' ), wall => sprintf( '%.3f', $wall ), phases => \%ph } ), "\n";
        close $o;
    }
}
# ---- end probe ----
PROBE

my $done = 0;
open my $out, '>', $dest or die "$dest: $!\n";
for my $l (@lines) {
    print {$out} $l;
    if ( !$done && $l =~ /^my \$DOCROOT\s*=/ ) { print {$out} $block; $done = 1 }
}
close $out or die "$dest: $!\n";
$done or die "probe: no `my \$DOCROOT =` line in $src\n";
chmod 0755, $dest;
print "probe copy written: $dest\n";
