#!/usr/bin/perl
# SM1643: WHAT A CALL DOES OUTSIDE ITS READ IS BOUNDED BY WHAT THE CALL READ.
#
# Measured on a 2,000,000-line log (the filing's Phase A): every call decoded the whole export
# cache at the start and encoded it again at the end, so a call that read ten seconds of log
# spent up to 33 more seconds on what earlier calls had read; and a by_account request decoded
# every line of the window to look for the few that name an account.
#
# This test pins the SHAPE of that, with counts and never with time (so it holds on any host).
# The extension counts the work it does in `work` (SM342): set_files_read, set_files_written,
# cache_saves, summary_lines_decoded. On a log of 14 days read one day per call:
#
#   * a call writes the visitor-set file of the day it read, one file, however many days the
#     cache already holds (the old code rewrote every day, inside one file)
#   * a call whose window is two days reads at most two set files, however long the history
#   * a call that has nothing to read and nothing to close writes nothing: no core, no set file
#   * a call that read five lines of today writes today's set file and the core, and no other day
#   * a by_account request decodes the lines that carry an account, not every line of the window
#
# No assertion here depends on the clock.
use strict;
use warnings;
use Test::More;
use JSON::PP    ();
use Digest::MD5 ();
use File::Path  qw(make_path);
use POSIX       qw(strftime);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $ext = repo_root() . '/extensions/stats.pl';
ok( -f $ext, 'the extension is present' ) or TestHelper::cannot_run("missing $ext");

my $DAYS  = 14;
my $LINES = 40;
my $NOW   = time();
my $json  = JSON::PP->new->canonical;

my $d = site_tempdir();
make_path("$d/lazysite/cache");
make_path("$d/lazysite/logs");
{
    open my $cf, '>', "$d/lazysite/lazysite.conf" or die $!;
    print {$cf} "site_url: https://demo.example.io\nfirst_party: true\n";
    close $cf;
    open my $sf, '>', "$d/lazysite/stats.conf" or die $!;
    print {$sf} "ingest_seconds: 0\ningest_max_lines: $LINES\n";
    close $sf;
}

sub log_day {
    my ( $k, $n, $first ) = @_;    # k days ago; n lines numbered from $first
    my $start = int( ( $NOW - $k * 86400 ) / 86400 ) * 86400 + 3600;
    my $f     = "$d/lazysite/logs/access-" . strftime( '%Y%m%d', gmtime $start ) . '.jsonl';
    open my $fh, '>>', $f or die "$f: $!";
    for my $i ( $first .. $first + $n - 1 ) {
        my %r = ( t => $start + $i * 11, p => '/page-' . ( $i % 9 ), s => 200, ch => 'page', h => 'demo.example.io',
            ua => 'Mozilla/5.0 Chrome/131.0', v => "k$k-v" . ( $i % 13 ), b => 500 + $i );
        $r{u} = 'acct-' . ( $i % 3 ) if $i % 8 == 2;
        print {$fh} $json->encode( \%r ), "\n";
    }
    close $fh;
    return;
}
log_day( $_, $LINES, 0 ) for reverse 2 .. $DAYS + 1;    # 14 days, ending two days ago

sub ask {
    my (@args) = @_;
    my $r = run_child( [ $^X, $ext, @args, '--docroot', $d ], stderr => 'discard' );
    my $o = eval { JSON::PP::decode_json( $r->{out} // '' ) };
    return ref $o ? $o : { _unreadable => $r->{out} };
}

sub digest_of {
    my ($path) = @_;
    open my $fh, '<', $path or return 'absent';
    binmode $fh;
    return Digest::MD5->new->addfile($fh)->hexdigest;
}

sub sets_listing { return join ',', map { ( $_ =~ m{([^/]+)\z} )[0] } sort glob("$d/lazysite/cache/stats-export-sets/*") }

my $core = "$d/lazysite/cache/stats-export.json";

# ---- the read, one day a call ---------------------------------------------------------
my ( @written, @read, @saved, @partial, @trails_in_core );
my ( $trail_files, $trail_files_last ) = ( 0, 0 );
for my $call ( 1 .. $DAYS ) {
    my $o = ask( '--export', '--window', 2 );
    ok( $o->{ok}, "call $call answered" ) or diag( $json->encode($o) );
    push @written, $o->{work}{set_files_written};
    push @read,    $o->{work}{set_files_read};
    push @saved,   $o->{work}{cache_saves};
    push @partial, $o->{partial} ? 1 : 0;
    my $c = eval { JSON::PP::decode_json( do { open my $fh, '<', $core or die $!; local $/; <$fh> } ) } || {};
    push @trails_in_core, exists $c->{trails} ? 1 : 0;
    $trail_files += scalar map { @$_ } values %{ $c->{trailf} || {} };
    $trail_files_last = scalar map { @$_ } values %{ $c->{trailf} || {} };
}
is_deeply( \@trails_in_core, [ (0) x $DAYS ], 'no call left visits waiting for their trail file in the core' );
cmp_ok( $trail_files, '>', 0, 'they waited in trail files the core lists (so the line above is about something)' );
is( $trail_files_last, 0, 'and the call that finished the read wrote them to their day files and listed none' );
is_deeply( [ glob("$d/lazysite/cache/stats-export-sets/trails-*") ], [], 'leaving no trail file behind' );
is_deeply( [ @partial[ 0 .. $DAYS - 2 ] ], [ (1) x ( $DAYS - 1 ) ], 'every call but the last was partial: one day each' );
is_deeply( \@written, [ (1) x $DAYS ], 'each call wrote ONE set file, the day it read, with 1 to 14 days in the cache' );
is_deeply( \@saved,   [ (1) x $DAYS ], 'and the core once' );
cmp_ok( ( sort { $b <=> $a } @read[ 0 .. $DAYS - 2 ] )[0], '<=', 2,
    'and each partial call read at most the two set files its window of two days needs, at any history' );
cmp_ok( $read[-1], '<=', $DAYS, 'the call that finished the read wrote the day and month files once, and read the days they cover' );

# ---- a call with nothing to do ----------------------------------------------------------
my ( $core_before, $sets_before ) = ( digest_of($core), sets_listing() );
my $idle = ask( '--export', '--window', 2 );
ok( $idle->{ok} && !$idle->{partial}, 'a call after the read is whole and not partial' );
is( $idle->{work}{cache_saves},       0, 'it saved no core' );
is( $idle->{work}{set_files_written}, 0, 'it wrote no set file' );
cmp_ok( $idle->{work}{set_files_read}, '<=', 2, 'and read the window\'s two days at most' );
is( digest_of($core), $core_before, 'the core file is the same bytes' );
is( sets_listing(),   $sets_before, 'and no set file came or went' );
my $scan = ask('--scan');
ok( $scan->{ok} && !$scan->{partial}, 'the page\'s scan, whole' );
is( digest_of($core), $core_before, 'changes nothing on disk either' );

# ---- five more lines of one day ----------------------------------------------------------
log_day( 5, 5, $LINES );    # five lines appended to a day already read
my $more = ask( '--export', '--window', 2 );
is( $more->{work}{set_files_written}, 1, 'five new lines of one day write that day\'s set file, and no other' );
is( $more->{work}{cache_saves},       1, 'and the core' );
isnt( digest_of($core), $core_before, 'the core file changed' );
my $after_more = digest_of($core);

# ---- by_account decodes what carries an account -------------------------------------------
my ( $with, $all ) = ( 0, 0 );
for my $f ( glob("$d/lazysite/logs/access-*.jsonl") ) {
    open my $fh, '<', $f or die $!;
    while (<$fh>) { $all++; $with++ if /"u"\s*:/ }
    close $fh;
}
cmp_ok( $with, '>', 0, "the log has lines that carry an account ($with of $all)" );
my $acct = ask( '--export', '--window', 30, '--by-account' );
is( $acct->{work}{summary_lines_decoded}, $with, 'by_account decoded those lines and no other' );
is( scalar @{ $acct->{by_account}{accounts} }, 3, 'and found the three accounts' );
is( digest_of($core), $after_more, 'and the idle call that carried it saved nothing' );

done_testing();
