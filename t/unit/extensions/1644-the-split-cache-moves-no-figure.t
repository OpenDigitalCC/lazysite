#!/usr/bin/perl
# SM1643: THE CACHE IS SPLIT AND THE FIGURES DO NOT MOVE.
#
# The export cache kept every day's visitor sets in its one JSON file, so each call decoded and
# encoded the whole history. The sets now live in a file per day beside a small core file (see
# _load_export_cache's comment in extensions/stats.pl). That is a change of how the answer is
# held, never of what it says, and this test is the proof: the extension as it was before
# (t/unit/extensions/1643-reference/stats-1d513962e.txt, the file of the commit before this
# change, byte for byte) and the extension as it is now run side by side over the same log,
# and every answer must be the same, request by request:
#
#   * the log is read in steps (a line budget), and each step's partial answer is compared
#   * once whole: the scan, the index, the 30-day window with by_account and with by_host,
#     a 7-day window, a day, a month, the trails (selector and action), a window for one
#     domain, each twice
#   * more lines are appended, read in steps, and everything is asked again
#   * the repair (--recount, then --apply) and the window again
#   * the durable files (day, month, index, trails) are compared too
#
# What is allowed to differ is named: the clock (`generated`), the work counters (`work`),
# and the size of the log a partial answer reports (`ingest.total_bytes`, new). Nothing else.
#
# The log has what the counting code looks at: assets, 404s, a signature probe, a sweep, a
# paced run, a declared agent, empty user agents, AI user agents, registry and app channels,
# a refusal, accounts, two domains, internal and external referrers, a search term repeated
# past the floor, and form outcomes.
#
# MIGRATION: a cache the OLD code wrote (sets inline) is carried on by the new code, and the
# answers still equal the old code's own. A cache whose set file has gone is discarded and
# rebuilt, and the answers are still the same.
use strict;
use warnings;
use Test::More;
use JSON::PP   ();
use File::Copy ();
use File::Path qw(make_path);
use POSIX      qw(strftime);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $root = repo_root();
my $new  = "$root/extensions/stats.pl";
my $refs = "$FindBin::Bin/1643-reference/stats-1d513962e.txt";
ok( -f $new && -f $refs, 'the extension and the reference copy of its previous text are present' )
    or TestHelper::cannot_run('a file the test needs is missing');

# The reference runs from a tree of its own, beside the same lib/.
my $ref = do {
    my $t = File::Temp::tempdir( CLEANUP => 1 );
    make_path("$t/extensions");
    File::Copy::copy( $refs, "$t/extensions/stats.pl" ) or die "copy: $!";
    symlink "$root/lib", "$t/lib" or die "symlink: $!";
    "$t/extensions/stats.pl";
};

my $json = JSON::PP->new->canonical->allow_nonref->utf8;
my $BASE = time() - 600;    # one instant for every fixture
my $LINE_BUDGET = 137;      # lines a step may take: no day boundary falls on a step

# ---- the fixture ------------------------------------------------------------------------
my @UA = (
    'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/131.0 Safari/537.36',
    'Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Safari/604.1',
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 Firefox/133.0',
    '',
    'Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; GPTBot/1.2; +https://openai.com/gptbot)',
    'lazysite-agent/partner-7',
    'python-requests/2.31',
);

sub day_lines {
    my ( $start, $n, $tag, $domain ) = @_;
    my @l;
    for my $i ( 0 .. $n - 1 ) {
        my $t   = $start + $i * 37;
        my $tok = sprintf '%s-v%02d', $tag, $i % 23;
        my %r   = (
            t  => $t,
            p  => '/page-' . ( ( $i * 7 ) % 11 ),
            s  => 200,
            ch => 'page',
            h  => ( $i % 5 == 0 ? $domain : 'demo.example.io' ),
            ua => $UA[ $i % 3 ],
            v  => $tok,
            b  => 1000 + $i,
            r  => ( $i % 4 == 0 ? 'https://demo.example.io/page-1' : $i % 4 == 1 ? 'https://news.example.net/a' : '' ),
        );
        $r{s}  = 404                       if $i % 17 == 5;
        $r{p}  = "/missing-$i"             if $r{s} == 404;
        $r{p}  = '/style.css'              if $i % 13 == 2;
        $r{ua} = $UA[4]                    if $i % 29 == 3;
        $r{ua} = $UA[ 3 + $i % 4 ]         if $i % 31 == 9;
        $r{ar} = 1                         if $i % 41 == 6;
        $r{u}  = 'acct-' . ( $i % 6 )      if $i % 7 == 1;
        # the account lines the by_account reader cannot take by name alone: an escaped
        # quote, a non-ASCII name, a nested member, a number, a member of another type
        $r{u}  = 'acct-"quoted"'           if $i % 11 == 4;
        $r{u}  = "acct-\x{e9}t\x{e9}"      if $i % 13 == 7;
        $r{x}  = { u => 'nested-acct' }, $r{u} = 'acct-nest' if $i % 37 == 9;
        $r{u}  = 12345                     if $i % 43 == 10;
        $r{ua} = undef                     if $i % 47 == 21;
        $r{p}  = '/search?q=alpha'         if $i % 19 == 4;
        $r{ch} = 'registry', $r{p} = '/sitemap.xml' if $i % 47 == 8;
        $r{ch} = 'app'       if $i % 53 == 11;
        push @l, \%r;
    }
    # a sweep: one client, six distinct missing pages inside a minute
    push @l, map { { t => $start + 5000 + $_ * 5, p => "/probe-$_.zzz", s => 404, ch => 'page', h => 'demo.example.io', ua => $UA[0], v => "$tag-sweeper", b => 10 } } 1 .. 6;
    # a signature probe, then a page by the same client
    push @l, { t => $start + 6000, p => '/wp-login.php', s => 404, ch => 'page', h => 'demo.example.io', ua => $UA[1], v => "$tag-prober", b => 10 };
    push @l, { t => $start + 6010, p => '/page-3', s => 200, ch => 'page', h => 'demo.example.io', ua => $UA[1], v => "$tag-prober", b => 10 };
    # a paced run: eight pages a second apart
    push @l, map { { t => $start + 7000 + $_, p => "/page-$_", s => 200, ch => 'page', h => 'demo.example.io', ua => $UA[2], v => "$tag-racer", b => 10 } } 1 .. 8;
    return sort { $a->{t} <=> $b->{t} } @l;
}

sub write_log {
    my ( $site, $day_start, $lines ) = @_;
    my $f = "$site/lazysite/logs/access-" . strftime( '%Y%m%d', gmtime $day_start ) . '.jsonl';
    open my $fh, '>>', $f or die "$f: $!";
    print {$fh} $json->encode($_), "\n" for @$lines;
    close $fh;
    return;
}

sub fixture {
    my $d = site_tempdir();
    make_path("$d/lazysite/cache");
    make_path("$d/lazysite/logs");
    make_path("$d/lazysite/stats/form-events");
    open my $cf, '>', "$d/lazysite/lazysite.conf" or die $!;
    print {$cf} "site_url: https://demo.example.io\nfirst_party: true\nalias_hosts: shop.example.io\n";
    close $cf;
    open my $sf, '>', "$d/lazysite/stats.conf" or die $!;
    print {$sf} "ingest_seconds: 0\ningest_max_lines: $LINE_BUDGET\nsearch_terms: on\n";
    close $sf;
    return $d;
}

# the same log in every fixture: five closed days and today
sub fill {
    my ($d) = @_;
    for my $k ( reverse 1 .. 5 ) {
        my $start = int( ( $BASE - $k * 86400 ) / 86400 ) * 86400 + 3600;
        write_log( $d, $start, [ day_lines( $start, 70 + 3 * $k, "d$k", 'shop.example.io' ) ] );
    }
    my $today = $BASE - 70 * 37;
    write_log( $d, $today, [ day_lines( $today, 60, 'd0', 'shop.example.io' ) ] );
    for my $k ( 1, 3 ) {
        my $day = strftime( '%Y-%m-%d', gmtime( $BASE - $k * 86400 ) );
        open my $fh, '>', "$d/lazysite/stats/form-events/$day.jsonl" or die $!;
        print {$fh} $json->encode( { day => $day, form => 'contact', outcome => $_ } ), "\n" for qw(stored blocked stored quarantined);
        close $fh;
    }
    return;
}

# more lines for today, appended after the first reads
sub append_today {
    my ($d) = @_;
    my $start = $BASE - 70 * 37 + 60 * 37 + 100;
    write_log( $d, $BASE - 70 * 37, [ day_lines( $start, 25, 'd0b', 'shop.example.io' ) ] );
    return;
}

# ---- asking -------------------------------------------------------------------------
sub ask {
    my ( $script, $site, @args ) = @_;
    my $r = run_child( [ $^X, $script, @args, '--docroot', $site ], stderr => 'discard' );
    my $o = eval { JSON::PP::decode_json( $r->{out} // '' ) };
    return ref $o ? $o : { _unreadable => $r->{out} };
}

# What may differ is taken out: the clock, the work counters, the log size a partial answer
# reports, and the ORDER of the trails within a day. A trail is written when its visit closes, and
# the closing sweep walks a hash (Perl's order, different in every process), so the old code
# does not give the same order twice either; which trails there are, and each trail, is compared.
sub settle {
    my ($v) = @_;
    if ( ref $v eq 'HASH' ) {
        delete @{$v}{qw(generated work)};
        delete $v->{total_bytes} if exists $v->{total_bytes} && exists $v->{lines_read};
        $v->{trails} = [ sort { $json->encode($a) cmp $json->encode($b) } @{ $v->{trails} } ] if ref $v->{trails} eq 'ARRAY';
        settle($_) for values %$v;
    }
    elsif ( ref $v eq 'ARRAY' ) { settle($_) for @$v }
    return $v;
}

sub files_of {
    my ($site) = @_;
    my %f;
    for my $p ( glob("$site/lazysite/stats/daily/*.json"), glob("$site/lazysite/stats/monthly/*.json"),
        glob("$site/lazysite/stats/index.json"), glob("$site/lazysite/stats/trails/*.json") )
    {
        open my $fh, '<', $p or die "$p: $!";
        local $/;
        my $v = settle( JSON::PP::decode_json(<$fh>) );
        close $fh;
        ( my $short = $p ) =~ s{.*/lazysite/}{};
        $f{$short} = $v;
    }
    return \%f;
}

# One request on both, and the answers compared.
my ( $asked, $moved ) = ( 0, 0 );
sub both {
    my ( $label, $a, $b, @args ) = @_;
    my $ra = settle( ask( $ref, $a, @args ) );
    my $rb = settle( ask( $new, $b, @args ) );
    $asked++;
    my $same = $json->encode($ra) eq $json->encode($rb);
    $moved++ unless $same;
    ok( $same, $label ) or diag( 'reference: ' . substr( $json->encode($ra), 0, 600 ) . "\nnew:       " . substr( $json->encode($rb), 0, 600 ) );
    return $rb;
}

# scan until whole, each step compared
sub whole {
    my ( $label, $a, $b ) = @_;
    my $steps = 0;
    for ( 1 .. 80 ) {
        my $o = both( "$label: step " . ++$steps, $a, $b, '--scan' );
        return $steps unless $o->{partial};
    }
    fail("$label: the read never became whole");
    return $steps;
}

sub requests {
    my ( $tag, $a, $b, $d1, $mon ) = @_;
    both( "$tag: the scan",                   $a, $b, '--scan' );
    both( "$tag: the index",                  $a, $b, '--export', '--window', 30, '--index' );
    both( "$tag: the 30-day window",          $a, $b, '--export', '--window', 30 );
    both( "$tag: the window with by_account", $a, $b, '--export', '--window', 30, '--by-account' );
    both( "$tag: the window with by_host",    $a, $b, '--export', '--window', 30, '--by-host' );
    both( "$tag: a 7-day window",             $a, $b, '--export', '--window', 7 );
    both( "$tag: a day",                      $a, $b, '--export', '--window', 30, '--day', $d1 );
    both( "$tag: a month",                    $a, $b, '--export', '--window', 30, '--month', $mon );
    both( "$tag: the trails",                 $a, $b, '--export', '--window', 30, '--trails', $d1 );
    both( "$tag: the trails action",          $a, $b, '--action', 'trails', '--choice', $d1 );
    both( "$tag: one domain",                 $a, $b, '--export', '--window', 30, '--host', 'shop.example.io', '--by-account' );
    both( "$tag: the default domain",         $a, $b, '--export', '--window', 30, '--host', '(default)', '--by-host' );
    both( "$tag: the 30-day window again",    $a, $b, '--export', '--window', 30, '--by-account' );
    return;
}

my $day1 = strftime( '%Y-%m-%d', gmtime( $BASE - 3 * 86400 ) );
my $mon  = substr( $day1, 0, 7 );

subtest 'the whole life of a site: steps, every request, an append, the repair' => sub {
    my ( $a, $b ) = ( fixture(), fixture() );
    fill($_) for $a, $b;
    my $steps = whole( 'first read', $a, $b );
    cmp_ok( $steps, '>=', 4, "the read took several steps ($steps), so the partial answers were compared too" );
    requests( 'whole', $a, $b, $day1, $mon );
    is_deeply( files_of($b), files_of($a), 'the durable day, month, index and trail files are the same' );

    append_today($_) for $a, $b;
    whole( 'after an append', $a, $b );
    requests( 'appended', $a, $b, $day1, $mon );

    both( 'the repair, as a dry run',     $a, $b, '--recount' );
    both( 'the repair, applied',          $a, $b, '--recount', '--apply' );
    whole( 'after the repair', $a, $b );
    requests( 'repaired', $a, $b, $day1, $mon );
    is_deeply( files_of($b), files_of($a), 'and the durable files again' );

    ok( -d "$b/lazysite/cache/stats-export-sets", 'the new code holds the visitor sets in files of their own' );
    open my $fh, '<', "$b/lazysite/cache/stats-export.json" or die $!;
    local $/;
    my $core = JSON::PP::decode_json(<$fh>);
    close $fh;
    ok( !grep( { exists $core->{days}{$_}{ips} || exists $core->{days}{$_}{cls_ips} } keys %{ $core->{days} } ), 'and the core file has none in its buckets' );
    ok( ref $core->{setf} eq 'HASH' && keys %{ $core->{setf} }, 'and names each day\'s file' );
};

subtest 'a cache the old code wrote is carried on by the new code' => sub {
    my ( $a, $b ) = ( fixture(), fixture() );
    fill($_) for $a, $b;
    # three steps by the OLD code on both sites: a cache with the sets inline
    for ( 1 .. 3 ) { ask( $ref, $_, '--scan' ) for $a, $b }
    open my $fh, '<', "$b/lazysite/cache/stats-export.json" or die $!;
    local $/;
    my $old = JSON::PP::decode_json(<$fh>);
    close $fh;
    ok( ( grep { exists $old->{days}{$_}{ips} } keys %{ $old->{days} } ), 'the old cache has the sets inline' );
    ok( !-d "$b/lazysite/cache/stats-export-sets", 'and there is no set file yet' );

    # from here site A goes on with the old code, site B with the new
    whole( 'carried on', $a, $b );
    requests( 'migrated', $a, $b, $day1, $mon );
    is_deeply( files_of($b), files_of($a), 'the durable files are the same' );
    ok( -d "$b/lazysite/cache/stats-export-sets" && glob("$b/lazysite/cache/stats-export-sets/*.set"), 'the sets moved out of the cache file' );
};

subtest 'a cache whose set file has gone is discarded and the answers are still right' => sub {
    my ( $a, $b ) = ( fixture(), fixture() );
    fill($_) for $a, $b;
    for ( 1 .. 3 ) { ask( $ref, $a, '--scan' ); ask( $new, $b, '--scan' ) }
    my @sets = glob("$b/lazysite/cache/stats-export-sets/*.set");
    ok( scalar @sets, 'the new code wrote set files' );
    unlink $sets[0];
    # the old code has no sets to lose; it is asked to start again, as the new code will
    unlink "$a/lazysite/cache/stats-export.json";
    whole( 'after the loss', $a, $b );
    requests( 'rebuilt', $a, $b, $day1, $mon );
};

subtest 'every comparison was made' => sub {
    cmp_ok( $asked, '>', 70, "seventy and more requests were compared ($asked)" );
    is( $moved, 0, 'and not one answer differed' );
};

done_testing();
