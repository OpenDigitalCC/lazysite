#!/usr/bin/perl
# SM1513 (ruling 327, ruling 373; plan sections 4.3, 4.4 and 4.8, cases R8 to R19): THE LOOKUP - a first read fills, a
# second within the lifetime is served from the file and never reaches the source, and the key, the lifetime, the refill
# lock and the hook in Lazysite::Odoo::call are what the plan says.
#
#   * R8  a first read is a miss that fills; a second within the lifetime is a hit and calls the source once
#   * R9  a read at the lifetime's last second is a hit, one second later is a miss
#   * R10 a mixed price,stock entry lives for the stock lifetime (300), a price-only entry for 600
#   * R11 the key changes with the binding's digest, the quantity, the page and the connection
#   * R12 the key never holds a visitor key, a session id, an address or a header
#   * R13 a parameter outside the bounded shape (free text) reads live and stores nothing, counted `skip`
#   * R14 a failure is never stored; the next read calls the source again
#   * R15 an unknown `v` is a miss, not an error
#   * R16 a file readable by group or other is a miss
#   * R17 a read that finds an expired key whose refill lock is held serves the entry once marked `stale` and does not
#         wait; with no entry it reads live and stores nothing; a held lock is released when its holder dies (R37)
#   * R18 through Lazysite::Odoo::call: a hit is not counted by the binding's cap and a miss is
#   * R19 through Lazysite::Odoo::call: a hit passes the gate - a binding refused for its mode is refused before the
#         cache is asked, whatever the cache holds
#   * and an `authenticated` call reads live and stores nothing; a binding that names no class is not touched
#
# Sabotage: make the lifetime check `<=` (R9 goes red); leave the connection out of the key (R11 goes red); ask the cache
# after _take_cap in Lazysite::Odoo::call (R18 goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP ();
use POSIX    ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                       qw(site_tempdir);
use OdooTest                         qw(oom_or_skip shop_ready bind);
use FakeReadSource                   ();
use Lazysite::Odoo::ReadCache        ();
use Lazysite::Odoo::ReadCache::Class ();
use Lazysite::Odoo::ReadCache::Store ();

BEGIN { oom_or_skip() }
use Lazysite::Odoo ();

my $RC  = 'Lazysite::Odoo::ReadCache';
my $S   = 'Lazysite::Odoo::ReadCache::Store';
my $NOW = 1_800_000_000;
my $d   = site_tempdir();
my $lz  = "$d/lazysite";
mkdir $lz;
my %CONN = ( url => 'https://odoo.example', db => 'shop', login => 'site' );

my $fake = FakeReadSource->new;
$fake->add_product( 5, name => 'Rice', price => '3.20', categories => [10], variants => { 51 => 40, 52 => 0 } );
$fake->add_product( 6, name => 'Beans', price => '1.10', categories => [11], variants => { 61 => 3 } );
$fake->install;

sub binding {
    my (%o) = @_;
    return { id => 'list', operation => 'shop.catalogue', params => { page => 'page', q => 'quantity', s => 'search' }, fixed => {}, cache => [qw(price stock)], %o };
}

# one read through the cache: ( answer, state )
sub rd {
    my ( $b, $params, %o ) = @_;
    return $RC->can('through')->( $b, $params // {}, lz => $lz, conn => \%CONN, mode => 'public', now => $NOW, %o );
}

sub entries { my @f = glob("$lz/odoo/readcache/*/*.json"); return scalar @f }

subtest 'R8 a first read fills and a second is served from the file' => sub {
    $fake->reset_calls;
    my ( $a, $st ) = rd( binding(), { page => 1 } );
    is( $st->{state}, 'miss', 'the first is a miss' );
    ok( $a->{ok} && @{ $a->{report}{rows} } == 2, 'it answers the report' );
    is( $a->{report}{cached},           0, 'and says it was live' );
    is( $fake->count('shop.catalogue'), 1, 'the source was asked once' );
    is( entries(),                      1, 'one entry is on disk' );
    ( $a, $st ) = rd( binding(), { page => 1 }, now => $NOW + 10 );
    is( $st->{state},                   'hit',  'the second is a hit' );
    is( $fake->count('shop.catalogue'), 1,      'and the source was not asked again' );
    is( $a->{report}{cached},           1,      'it says it was kept' );
    is( $a->{report}{cached_at},        $NOW,   'when it was read' );
    is( $a->{report}{age},              10,     'and how old it is' );
    is( $a->{report}{rows}[0]{name},    'Rice', 'with the rows' );
};

subtest 'R9 the last second of the lifetime is a hit and the next a miss' => sub {
    my $b = binding( id => 'r9' );
    rd( $b, {} );
    my ( undef, $st ) = rd( $b, {}, now => $NOW + 299 );
    is( $st->{state}, 'hit', '299 seconds on: a hit' );
    ( undef, $st ) = rd( $b, {}, now => $NOW + 300 );
    is( $st->{state}, 'miss', '300 seconds on: a miss (the stock lifetime)' );
    ( undef, $st ) = rd( $b, {}, now => $NOW - 5 );
    is( $st->{state}, 'miss', 'an entry from the future is not trusted' );
};

subtest 'R10 a mixed answer lives as long as its shortest class' => sub {
    my $mixed = binding( id => 'r10m', cache => [qw(price stock)] );
    my $price = binding( id => 'r10p', cache => ['price'] );
    my $prod  = binding( id => 'r10d', cache => ['product'] );
    rd($_) for $mixed, $price, $prod;
    my %at = map { $_->{id} => 1 } ( $mixed, $price, $prod );
    my $state = sub { my ( $b, $t ) = @_; ( undef, my $s ) = rd( $b, {}, now => $NOW + $t ); return $s->{state} };
    is( $state->( $mixed, 300 ), 'miss', 'price,stock: gone at 300 (stock), though price allows 600' );
    is( $state->( $price, 599 ),  'hit',  'price alone: still there at 599' );
    is( $state->( $price, 600 ),  'miss', 'and gone at 600' );
    is( $state->( $prod,  3599 ), 'hit',  'product: there at 3599' );
    is( $state->( $prod,  3600 ), 'miss', 'gone at 3600' );
    my $set = Lazysite::Odoo::ReadCache::Class::settings( { readcache_ttl_price => '0' } );
    ( undef, my $s ) = rd( $price, {}, settings => $set );
    is( $s->{state}, 'off', 'a class set to 0 reads live: nothing is looked up' );
    $set = Lazysite::Odoo::ReadCache::Class::settings( { readcache => '0' } );
    ( undef, $s ) = rd( $price, {}, settings => $set );
    is( $s->{state}, 'off', 'readcache 0 reads live' );
};

subtest 'R11 the key changes with the binding, the quantity, the page and the connection' => sub {
    my $b = binding( id => 'r11' );
    my $key = sub { my ( $bb, $p, $c ) = @_; my ($i) = $RC->can('key_inputs')->( $bb, $p, $c // \%CONN, $bb->{cache} ); return $RC->can('key_for')->($i) };
    my $base = $key->( $b, { page => 1, quantity => '1' } );
    is( $key->( $b, { page => 1, quantity => '1' } ), $base, 'the same read is the same key' );
    isnt( $key->( $b, { page => 2, quantity => '1' } ),  $base, 'another page' );
    isnt( $key->( $b, { page => 1, quantity => '12' } ), $base, 'another quantity' );
    isnt( $key->( binding( id => 'r11', fixed => { website => '2' } ), { page => 1, quantity => '1' } ), $base, 'an edited binding' );
    isnt( $key->( binding( id => 'r11', cache => ['price'] ), { page => 1, quantity => '1' } ), $base, 'another class list' );
    isnt( $key->( $b, { page => 1, quantity => '1' }, { %CONN, login => 'someone-else' } ), $base, 'another connection login' );
    isnt( $key->( $b, { page => 1, quantity => '1' }, { %CONN, db => 'other' } ), $base, 'another database' );
    is( length $base, 64, 'a SHA-256' );
};

subtest 'R12 the key and the entry hold nothing of a visitor' => sub {
    my $b = binding( id => 'r12' );
    my %who = ( visitor_key => 'VISITOR-KEY-0001', odoo_session => 'SESSION-ID-0002', ip => '203.0.113.77', cookie => 'COOKIE-0003', header => 'X-HEADER-0004' );
    my ( $a, $st ) = rd( $b, { page => 1 }, %who );
    my ($inputs) = $RC->can('key_inputs')->( $b, { page => 1 }, \%CONN, $b->{cache} );
    my $all      = join "\n", @$inputs;
    unlike( $all, qr/\Q$_\E/, "the key's inputs hold no $_" ) for values %who;
    my ($file) = glob("$lz/odoo/readcache/*/$st->{key}.json");
    ok( $file, 'the entry is on disk' ) or return;
    open my $fh, '<', $file or die $!;
    my $raw = do { local $/; <$fh> };
    close $fh;
    unlike( $raw, qr/\Q$_\E/, "the entry holds no $_" ) for values %who;
    is( ( stat $file )[2] & 07777,                0600, 'the entry is 0600' );
    is( ( stat "$lz/odoo/readcache" )[2] & 07777, 0700, 'in a 0700 directory' );
};

subtest 'R13 a request value that is not bounded reads live and stores nothing' => sub {
    my $b      = binding( id => 'r13' );
    my $before = entries();
    $fake->reset_calls;
    for my $free ( 'rice & beans', 'a' x 40, "tab\there", '../etc', '' ) {
        my ( $a, $st ) = rd( $b, { search => $free } );
        is( $st->{state}, 'skip', "'" . substr( $free, 0, 12 ) . "' is skip" );
        ok( $a->{ok}, 'it is still answered' );
    }
    is( entries(),                      $before, 'nothing was stored' );
    is( $fake->count('shop.catalogue'), 5,       'every one reached the source' );
    my ( undef, $st ) = rd( $b, { search => 'rice-01' } );
    is( $st->{state}, 'miss', 'a bounded word is cached' );
};

subtest 'R14 a failure is never stored' => sub {
    my $b = binding( id => 'r14' );
    $fake->reset_calls;
    my $before = entries();
    $fake->fail_next(1);
    my ( $a, $st ) = rd($b);
    ok( !$a->{ok}, 'the failure is returned' );
    is( entries(), $before, 'and nothing was stored' );
    my ( $b2, $s2 ) = rd($b);
    is( $s2->{state},                   'miss', 'the next read is a miss' );
    is( $fake->count('shop.catalogue'), 2,      'it asked the source again' );
    $fake->reset_calls;
    $fake->die_next(1);
    my $b3 = binding( id => 'r14d' );
    ok( !eval { rd($b3); 1 }, 'a dying source dies through' );
    like( $@, qr/told to die/, 'with its own error' );
    ( undef, my $s3 ) = rd($b3);
    is( $s3->{state}, 'miss', 'and left no lock and no entry behind' );
};

subtest 'R15 and R16 an entry the cache cannot trust is a miss' => sub {
    my $b = binding( id => 'r15' );
    my ( undef, $st ) = rd($b);
    my $f = $S->can('entry_file')->( $lz, $st->{key} );
    open my $in, '<', $f or die $!;
    my $e = JSON::PP::decode_json( do { local $/; <$in> } );
    close $in;
    $e->{v} = 2;
    open my $out, '>', $f or die $!;
    print {$out} JSON::PP::encode_json($e);
    close $out;
    chmod 0600, $f;
    my ( $got, $why ) = $S->can('get')->( $lz, $st->{key} );
    is( $why, 'shape', 'an unknown v is a shape the code does not know' );
    ( undef, my $s2 ) = rd($b);
    is( $s2->{state}, 'miss', 'a miss, not an error' );
    ( undef, my $s3 ) = rd($b);
    is( $s3->{state}, 'hit', 'and it was refilled' );
    chmod 0640, $f;
    ( undef, $why ) = $S->can('get')->( $lz, $st->{key} );
    is( $why, 'foreign', 'a file readable by group is not trusted' );
    ( undef, my $s4 ) = rd($b);
    is( $s4->{state},           'miss', 'a miss' );
    is( ( stat $f )[2] & 07777, 0600,   'and the refill is 0600 again' );
    open $out, '>', $f or die $!;
    print {$out} '{not json';
    close $out;
    chmod 0600, $f;
    ( undef, $why ) = $S->can('get')->( $lz, $st->{key} );
    is( $why, 'shape', 'a corrupt file is a shape too' );
};

# --- the refill lock (R17, R37) ---------------------------------------------------------------------

# A child that takes the key's lock, says so, and holds it until told to go (or killed).
sub holder {
    my ($key) = @_;
    pipe( my $r_ready, my $w_ready ) or die $!;
    pipe( my $r_go,    my $w_go )    or die $!;
    my $pid = fork() // die $!;
    if ( !$pid ) {
        close $r_ready;
        close $w_go;
        my $lock = $S->can('lock_try')->( $lz, $key );
        print {$w_ready} $lock ? "locked\n" : "busy\n";
        close $w_ready;
        my $x = <$r_go>;    # until the parent lets go, or dies
        POSIX::_exit(0);
    }
    close $w_ready;
    close $r_go;
    my $said = <$r_ready>;
    return ( $pid, $w_go, $said );
}

subtest 'R17 the loser of the refill lock serves the expired entry once and does not wait' => sub {
    my $b = binding( id => 'r17' );
    my ( undef, $st ) = rd($b);
    my ( $pid, $go, $said ) = holder( $st->{key} );
    is( $said, "locked\n", 'a child holds the lock' );
    $fake->reset_calls;
    my ( $a, $s2 ) = rd( $b, {}, now => $NOW + 400 );
    is( $s2->{state},                   'stale', 'the loser serves the expired entry' );
    is( $a->{report}{stale},            1,       'marked stale' );
    is( $a->{report}{cached},           1,       'and cached' );
    is( $fake->count('shop.catalogue'), 0,       'without asking the source' );
    ( $a, $s2 ) = rd( $b, {}, now => $NOW + 10 );
    is( $s2->{state}, 'hit', 'a fresh entry is a hit whoever holds the lock' );

    # no entry and the lock taken: live, nothing stored
    my $b2   = binding( id => 'r17b' );
    my ($i2) = $RC->can('key_inputs')->( $b2, {}, \%CONN, $b2->{cache} );
    my $k2   = $RC->can('key_for')->($i2);
    my ( $pid2, $go2, $said2 ) = holder($k2);
    is( $said2, "locked\n", 'a child holds the lock of a key with no entry' );
    my $n = entries();
    ( $a, $s2 ) = rd($b2);
    is( $s2->{state}, 'skip', 'the loser reads live' );
    ok( $a->{ok}, 'and is answered' );
    is( entries(), $n, 'storing nothing' );

    # R37: a killed holder releases the lock
    kill 'KILL', $pid2;
    waitpid $pid2, 0;
    ( $a, $s2 ) = rd($b2);
    is( $s2->{state}, 'miss', 'R37 the dead holder\'s lock is free: the next read takes it and fills' );
    close $go;
    close $go2;
    waitpid $pid, 0;
};

subtest 'a scheduled run stores and is never served; an authenticated run reads live' => sub {
    my $b = binding( id => 'r34' );
    my ( undef, $s1 ) = rd( $b, {}, mode => 'scheduled' );
    is( $s1->{state}, 'miss', 'R34 a scheduled run reads live and stores' );
    $fake->reset_calls;
    my ( undef, $s2 ) = rd( $b, {}, mode => 'public' );
    is( $s2->{state},                   'hit', 'the next page read is a hit' );
    is( $fake->count('shop.catalogue'), 0,     'with no read of the source' );
    ( undef, my $s3 ) = rd( $b, {}, mode => 'scheduled' );
    is( $s3->{state}, 'miss', 'R35 a scheduled run is never served a hit, even with a fresh entry' );
    is( $fake->count('shop.catalogue'), 1, 'it read live' );
    $fake->reset_calls;
    ( undef, my $s4 ) = rd( $b, {}, mode => 'authenticated' );
    is( $s4->{state},                   'off', 'an authenticated run reads live' );
    is( $fake->count('shop.catalogue'), 1,     'and reached the source' );
    my $none = binding( id => 'plain', cache => [] );
    is( $RC->can('begin')->( binding => $none, params => {}, lz => $lz, conn => \%CONN, mode => 'public' ), undef, 'a binding with no class is not touched' );
    for my $bar ( [ writes => 1 ], [ engine => { order => 'S1' } ], [ files => 1 ], [ secrets => { pw => 'x' } ] ) {
        is( $RC->can('begin')->( binding => binding(), params => {}, lz => $lz, conn => \%CONN, mode => 'public', @$bar ), undef, "a call that $bar->[0] is never asked of the cache, whatever its binding names" );
    }
};

# --- through Lazysite::Odoo::call (R18, R19, R42) -----------------------------------------------------

subtest 'R18 and R19 the hook in call: a hit is not counted, and the gate still comes first' => sub {
    $fake->uninstall;
    my ( $site, $oomfake ) = shop_ready();
    my $L = "$site/lazysite";
    bind( $site, id => 'cached', operation => 'shop.products', modes => 'public,scheduled', cache => 'price', params => 'n=limit' );
    bind( $site, id => 'staff', operation => 'shop.products', modes => 'authenticated,scheduled', cache => 'price', params => 'n=limit' );
    bind( $site, id => 'plain', operation => 'shop.products', modes => 'public', params => 'n=limit' );
    local $Lazysite::Odoo::DOCROOT = $site;
    my $cap = sub { my ($id) = @_; open my $fh, '<', Lazysite::Odoo::recent_file() or return 0; my $n = grep { /"binding":"\Q$id\E"/ } <$fh>; return $n };
    my $call = sub { my ( $id, %o ) = @_; my ($b) = Lazysite::Odoo::find_binding($id); Lazysite::Odoo::reset_via(); return Lazysite::Odoo::call( $b, { n => 2 }, ip => '203.0.113.5', %o ) };

    my $m = $call->( 'cached', mode => 'public' );
    ok( $m->{ok}, 'a first read is answered' ) or diag explain $m;
    is( $m->{report}{cached}, 0, 'live' );
    is( $cap->('cached'),     1, 'and counted by the binding\'s cap' );
    ok( defined Lazysite::Odoo::last_via(), 'it reached the engine' );
    my $h = $call->( 'cached', mode => 'public' );
    ok( $h->{ok}, 'a second read is answered' );
    is( $h->{report}{cached}, 1, 'from the cache' );
    is_deeply( $h->{report}{rows}, $m->{report}{rows}, 'with the same rows' );
    is( $cap->('cached'),           1,     'R18 the hit is not counted by the cap' );
    is( Lazysite::Odoo::last_via(), undef, 'and reached no engine' );
    $call->( 'plain', mode => 'public' ) for 1 .. 2;
    is( $cap->('plain'), 2, 'a binding with no class is counted every time, as today' );

   # R19: the entry is there, and the gate still refuses a mode the binding does not allow
    my $s = $call->( 'staff', mode => 'scheduled' );
    ok( $s->{ok}, 'a scheduled run fills the staff binding\'s entry' ) or diag explain $s;
    my $r = $call->( 'staff', mode => 'public' );
    ok( !$r->{ok}, 'R19 a public call of a binding that is not public is refused' );
    is( $r->{kind}, 'mode', 'by its mode' );
    my $r2 = $call->( 'staff', mode => 'authenticated', actor => 'someone', groups => [] );
    ok( !( $r2->{report} && $r2->{report}{cached} ), 'and an authenticated one is not served from the cache' );

    # the call record says which
    my @rec = map { JSON::PP::decode_json($_) } do { open my $fh, '<', Lazysite::Odoo::calls_file() or die $!; <$fh> };
    my @c = grep { $_->{binding} eq 'cached' } @rec;
    is_deeply( [ map { $_->{cache} } @c ], [ 'miss', 'hit' ], 'R42 the call record carries cache: miss, then hit' );
    ok( !( grep { exists $_->{cache} } grep { $_->{binding} eq 'plain' } @rec ), 'and a binding with no class carries none' );
    like( "@{[ map { $_->{outcome} } @c ]}", qr/\Aanswered answered\z/, 'each one record, answered' );
};

done_testing;
