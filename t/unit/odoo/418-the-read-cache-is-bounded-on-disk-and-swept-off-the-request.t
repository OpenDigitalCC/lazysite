#!/usr/bin/perl
# SM1513 (ruling 373 item 9; plan sections 4.9 and 7, cases R24 to R28): THE READ CACHE IS BOUNDED ON DISK AND SWEPT OFF THE
# REQUEST.
#
#   * R24 an entry over odoo_max_kb is not stored (and the answer is still served)
#   * R25 over the byte cap, the sweep removes the oldest first, down to the cap
#   * R26 over the entry cap likewise; a fill over the cap with the sweep not run is `skip`, not stored
#   * R27 the sweep: the stamp rule, the non-blocking flock, the batch bound, a corrupt file left alone and counted,
#         .tmp files older than an hour removed, an expired or purged entry removed, a lock file nobody holds removed
#   * R28 varying a bounded parameter far past the cap never leaves more than the cap on disk
#   * the endpoint's housekeeping claims the sweep only when an entry was stored, and runs it detached
#
# Sabotage: drop the entry-cap check in ReadCache::_store (R26 and R28 go red); remove oldest-first ordering in Sweep (R25 goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP ();
use Fcntl    qw(:flock);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                       qw(site_tempdir repo_root);
use FakeReadSource                   ();
use Lazysite::Odoo::ReadCache        ();
use Lazysite::Odoo::ReadCache::Class ();
use Lazysite::Odoo::ReadCache::Store ();
use Lazysite::Odoo::ReadCache::Sweep ();

my $RC   = 'Lazysite::Odoo::ReadCache';
my $S    = 'Lazysite::Odoo::ReadCache::Store';
my $W    = 'Lazysite::Odoo::ReadCache::Sweep';
my $NOW  = 1_800_000_000;
my %CONN = ( url => 'https://odoo.example', db => 'shop', login => 'site' );

my $fake = FakeReadSource->new;
$fake->add_product( 5, name => 'Rice', price => '3.20', categories => [10], variants => { 51 => 40 } );
$fake->install;

# a fresh site for each subtest, so counts are exact
sub site {
    my $d = site_tempdir();
    mkdir "$d/lazysite";
    return "$d/lazysite";
}

sub binding {
    my (%o) = @_;
    return { id => 'list', operation => 'shop.catalogue', params => { page => 'page' }, fixed => {}, cache => [qw(price stock)], %o };
}

sub rd {
    my ( $lz, $b, $params, %o ) = @_;
    return $RC->can('through')->( $b, $params // {}, lz => $lz, conn => \%CONN, mode => 'public', now => $NOW, %o );
}

sub entries { my ($lz) = @_; my @f = glob("$lz/odoo/readcache/*/*.json"); return scalar @f }

sub set { return Lazysite::Odoo::ReadCache::Class::settings( {@_} ) }

subtest 'R24 an entry over odoo_max_kb is not stored' => sub {
    my $lz = site();
    $fake->pad(5000);
    my ( $a, $st ) = rd( $lz, binding(), {}, max_kb => 2 );
    ok( $a->{ok}, 'the answer is served' );
    is( $st->{state}, 'skip', 'and counted skip' );
    is( entries($lz), 0,      'but nothing is stored' );
    ( $a, $st ) = rd( $lz, binding(), {}, max_kb => 64 );
    is( $st->{state}, 'miss', 'under the limit it is stored' );
    is( entries($lz), 1,      'one entry' );
    $fake->pad(0);
    my ( $n, $bytes ) = $S->can('count')->($lz);
    is( $n, 1, 'the count says one' );
    cmp_ok( $bytes, '>', 5000, 'and its bytes' );
};

subtest 'R26 a fill over the entry cap is not stored, and the sweep makes room' => sub {
    my $lz = site();
    my $s  = set( readcache_max_entries => 3 );
    my @state;
    for my $p ( 1 .. 5 ) {
        my ( undef, $st ) = rd( $lz, binding(), { page => $p }, settings => $s, now => $NOW + $p );
        push @state, $st->{state};
        utime $NOW + $p, $NOW + $p, $S->can('entry_file')->( $lz, $st->{key} ) if $st->{state} eq 'miss';
    }
    is_deeply( \@state, [qw(miss miss miss skip skip)], 'three are kept; the fourth and fifth are read live and not stored' );
    is( entries($lz), 3, 'three on disk' );
    my ( $a, $st ) = rd( $lz, binding(), { page => 4 }, settings => $s, now => $NOW + 6 );
    ok( $a->{ok}, 'a read over the cap is still answered' );
    $s = set( readcache_max_entries => 2 );
    my $n = $W->can('run')->( $lz, undef, now => $NOW + 10, settings => $s );
    is( $n->{oldest}, 1, 'the sweep removed one, the oldest' );
    is( entries($lz), 2, 'two on disk' );
    my ($c) = $S->can('count')->($lz);
    is( $c, 2, 'and the count was set exactly' );
    my @left = map { m{/([0-9a-f]{64})\.json\z} ? $1 : () } glob("$lz/odoo/readcache/*/*.json");
    my @page = map { my ($i) = $RC->can('key_inputs')->( binding(), { page => $_ }, \%CONN, [qw(price stock)] ); $RC->can('key_for')->($i) } 1 .. 3;
    ok( !( grep { $_ eq $page[0] } @left ), 'page 1, the oldest, is the one that went' );
};

subtest 'R25 over the byte cap the sweep removes the oldest first, down to the cap' => sub {
    my $lz = site();
    $fake->pad(300_000);
    my $s = set();
    my @keys;
    for my $p ( 1 .. 5 ) {
        my ( undef, $st ) = rd( $lz, binding(), { page => $p }, settings => $s, max_kb => 1024, now => $NOW + $p );
        push @keys, $st->{key};
        utime $NOW + $p, $NOW + $p, $S->can('entry_file')->( $lz, $st->{key} );
    }
    $fake->pad(0);
    is( entries($lz), 5, 'five entries of about 300 KB' );
    my ( undef, $bytes ) = $S->can('count')->($lz);
    cmp_ok( $bytes, '>', 1_400_000, 'about 1.5 MB held' );
    my $n = $W->can('run')->( $lz, undef, now => $NOW + 20, settings => set( readcache_max_mb => 1 ) );
    ok( $n->{oldest} >= 2, "the sweep removed $n->{oldest} to get under 1 MB" );
    my @left = map { m{/([0-9a-f]{64})\.json\z} ? $1 : () } glob("$lz/odoo/readcache/*/*.json");
    my %left = map { $_ => 1 } @left;
    ok( !$left{ $keys[0] } && !$left{ $keys[1] }, 'the two oldest went' );
    ok( $left{ $keys[4] },                        'the newest stayed' );
    ( undef, $bytes ) = $S->can('count')->($lz);
    cmp_ok( $bytes, '<=', 1_048_576, 'and what is held is within the cap' );
    # and a fill that would pass the byte cap is not stored
    $fake->pad(300_000);
    my $tight = set( readcache_max_mb => 1 );
    my @st = map { ( rd( $lz, binding(), { page => $_ }, settings => $tight, max_kb => 1024, now => $NOW + 100 + $_ ) )[1]{state} } 10 .. 15;
    $fake->pad(0);
    ok( ( grep { $_ eq 'skip' } @st ), 'a fill that would pass the byte cap is read live and not stored' );
    ( undef, $bytes ) = $S->can('count')->($lz);
    cmp_ok( $bytes, '<=', 1_048_576, 'the cap held' );
};

subtest 'R28 a bounded parameter varied far past the cap never leaves more than the cap on disk' => sub {
    my $lz    = site();
    my $s     = set( readcache_max_entries => 5 );
    my $worst = 0;
    for my $p ( 1 .. 40 ) {
        rd( $lz, binding(), { page => $p }, settings => $s, now => $NOW + $p );
        my $n = entries($lz);
        $worst = $n if $n > $worst;
    }
    cmp_ok( $worst, '<=', 5, 'at no step did the entries pass the cap' );
    is( entries($lz), 5, 'and it is full' );
};

subtest 'R27 the sweep: stamp, lock, batch, corrupt files, temps, expired and purged entries' => sub {
    my $lz = site();
    my $s  = set();
    $S->can('ensure')->($lz);
    my @st = map { ( rd( $lz, binding(), { page => $_ }, settings => $s, now => $NOW ) )[1] } 1 .. 6;
    is( entries($lz), 6, 'six entries' );

    # the stamp rule: a stamp newer than an hour means nothing is due
    my $fh = $W->can('claim')->( $lz, now => $NOW + 100 );
    ok( $fh,                                           'the first claim wins the stamp' );
    ok( !$W->can('claim')->( $lz, now => $NOW + 200 ), 'a second, with the lock held, is refused without waiting' );
    close $fh;
    utime $NOW + 100, $NOW + 100, $W->can('stamp')->($lz);
    ok( !$W->can('claim')->( $lz, now => $NOW + 200 ), 'a stamp newer than an hour means nothing is due' );
    my $fh2 = $W->can('claim')->( $lz, now => $NOW + 100 + 3601 );
    ok( $fh2, 'an hour later it is due again' );
    is( ( stat $W->can('stamp')->($lz) )[7] > 0 ? 1 : 0, 1, 'the stamp was written before the pass' );
    close $fh2;

    # expired entries go; fresh ones stay
    my $n = $W->can('run')->( $lz, undef, now => $NOW + 301, settings => $s );
    is( $n->{expired}, 6, 'six entries past the stock lifetime (300) expired' );
    is( entries($lz),  0, 'and went' );

    # purged
    my @fresh = map { ( rd( $lz, binding(), { page => $_ }, settings => $s, now => $NOW ) )[1] } 1 .. 3;
    $S->can('bump')->( $lz, 'price' );
    $n = $W->can('run')->( $lz, undef, now => $NOW + 5, settings => $s );
    is( $n->{purged}, 3, 'entries filled under an old generation are purged' );

    # the batch bound
    {
        no warnings "once";
        $Lazysite::Odoo::ReadCache::Sweep::LOCK_KEEP = 10**9;
    }
    my @batch = map { ( rd( $lz, binding(), { page => $_ }, settings => $s, now => $NOW ) )[1] } 1 .. 6;
    $n = $W->can('run')->( $lz, undef, now => $NOW + 301, settings => $s, max => 4 );
    is( $n->{removed}, 4, 'one pass removes at most the batch' );
    is( entries($lz),  2, 'the rest wait for the next pass' );
    $n = $W->can('run')->( $lz, undef, now => $NOW + 301, settings => $s, max => 4 );
    is( entries($lz), 0, 'which finishes the backlog' );

    $Lazysite::Odoo::ReadCache::Sweep::LOCK_KEEP = 3600;

  # a corrupt file is left alone and counted; an old temp and an old idle lock are removed
    my ( undef, $st ) = rd( $lz, binding(), { page => 9 }, settings => $s, now => $NOW );
    my $f   = $S->can('entry_file')->( $lz, $st->{key} );
    my $dir = $S->can('shard_dir')->( $lz, $st->{key} );
    my $bad = $S->can('shard_dir')->( $lz, 'a' x 64 );
    require File::Path;
    File::Path::make_path( $bad, { mode => 0700 } );
    $bad .= '/' . ( 'a' x 64 ) . '.json';
    open my $o, '>', $bad or die $!;
    print {$o} '{broken';
    close $o;
    chmod 0600, $bad;
    my $tmp = "$dir/" . ( 'b' x 64 ) . '.json.tmp.12345';
    open $o, '>', $tmp or die $!;
    close $o;
    utime $NOW - 7200, $NOW - 7200, $tmp;
    my $lockf = "$dir/" . ( 'c' x 64 ) . '.lock';
    open $o, '>', $lockf or die $!;
    close $o;
    utime $NOW - 7200, $NOW - 7200, $lockf;
    my $fresh_tmp = "$dir/" . ( 'd' x 64 ) . '.json.tmp.999';
    open $o, '>', $fresh_tmp or die $!;
    close $o;
    utime $NOW, $NOW, $fresh_tmp;
    $n = $W->can('run')->( $lz, undef, now => $NOW + 10, settings => $s );
    is( $n->{corrupt}, 1, 'the corrupt entry is counted' );
    ok( -e $bad,       'and left alone' );
    ok( !-e $tmp,      'a temp older than an hour is removed' );
    ok( -e $fresh_tmp, 'a recent temp is not' );
    ok( !-e $lockf,    'an idle lock file is removed' );
    ok( -e $f,         'a good entry stays' );

    # a lock that is held is not removed
    open my $held, '>>', $lockf or die $!;
    flock $held, LOCK_EX | LOCK_NB;
    utime $NOW - 7200, $NOW - 7200, $lockf;
    $W->can('run')->( $lz, undef, now => $NOW + 10, settings => $s );
    ok( -e $lockf, 'a lock somebody holds is kept' );
    close $held;
};

subtest 'the sweep never dies into the caller and the endpoint claims it only after a store' => sub {
    my $lz = site();
    my $n  = $W->can('run')->( "$lz/nowhere", undef, now => $NOW, settings => set() );
    is_deeply( [ map { $n->{$_} } qw(scanned removed) ], [ 0, 0 ], 'a cache that is not there is an empty pass' );
    my $root = repo_root();
    open my $fh, '<', "$root/lazysite-odoo.pl" or die $!;
    my $src = do { local $/; <$fh> };
    close $fh;
    ok( index( $src, "sub _readcache_housekeeping {\n    return unless \$INC{'Lazysite/Odoo/ReadCache/Sweep.pm'};" ) >= 0, 'the endpoint claims the sweep only when the sweep module was loaded by a store' );
    ok( index( $src, "_basket_housekeeping();\n    _readcache_housekeeping();" ) >= 0, 'after the answer, with the other housekeeping' );
    ok( index( $src, 'odoo-readcache-sweep.log' ) >= 0, 'detached, with its own log' );
};

done_testing;
