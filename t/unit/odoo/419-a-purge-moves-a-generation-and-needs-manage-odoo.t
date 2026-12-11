#!/usr/bin/perl
# SM1513 (ruling 373 items 6 and 8; plan sections 4.8, 4.9 and 7, cases R29 to R33): THE PURGE MOVES A GENERATION, AND NEEDS manage_odoo.
#
#   * R29 a purge of `price` makes every entry that names price a miss and leaves a product-only entry a hit
#   * R30 a purge of `stock` reaches a mixed entry
#   * R31 `all` reaches all three classes and the basket's copy
#   * R32 `orders` drops a basket copy made before it and leaves one made after
#   * R33 editing a binding makes its entries misses; the purge, and reading and saving the stock map, need manage_odoo
#   * the extension's own page and the three control API rows (with their MCP twins) are declared, gated manage_odoo
#   * a saved map is read back; a map that is not well formed is refused through the action as through the module
#
# Sabotage: make the purge move nothing (R29 to R31 go red); take the capability check out of Admin::_gate (the gate subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use lib "$FindBin::Bin/../../../extensions/payments/lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper                       qw(site_tempdir repo_root);
use FakeReadSource                   ();
use FakeOomShop                      ();
use Lazysite::Odoo                   ();
use Lazysite::Odoo::ReadCache        ();
use Lazysite::Odoo::ReadCache::Admin ();
use Lazysite::Odoo::ReadCache::Store ();
use Lazysite::Odoo::Basket::Store    ();
use Lazysite::Odoo::Basket::Lines    ();
use Lazysite::Odoo::Basket::Move     ();
use Lazysite::Odoo::Basket::Copy     ();

my $RC   = 'Lazysite::Odoo::ReadCache';
my $A    = 'Lazysite::Odoo::ReadCache::Admin';
my $S    = 'Lazysite::Odoo::ReadCache::Store';
my $C    = 'Lazysite::Odoo::Basket::Copy';
my $NOW  = 1_800_000_000;
my %CONN = ( url  => 'https://odoo.example', db => 'shop', login => 'site' );
my %OPS  = ( user => 'ops', caps => { manage_odoo => 1 }, ip => '192.0.2.1' );

my $docroot = site_tempdir();
my $lz      = "$docroot/lazysite";
mkdir $lz;
$Lazysite::Odoo::DOCROOT = $docroot;

my $fake = FakeReadSource->new;
$fake->add_product( 5, name => 'Rice', price => '3.20', categories => [10], variants => { 51 => 40 } );
$fake->install;

sub binding {
    my (%o) = @_;
    return { id => 'list', operation => 'shop.catalogue', params => { page => 'page' }, fixed => {}, cache => [qw(price stock)], %o };
}

sub rd {
    my ( $b, $params, %o ) = @_;
    return $RC->can('through')->( $b, $params // {}, lz => $lz, conn => \%CONN, mode => 'public', now => $NOW, %o );
}

sub state_of { my ( $b, %o ) = @_; my ( undef, $st ) = rd( $b, {}, %o ); return $st->{state} }

sub fill {
    my @b = ( binding( id => 'pr', cache => ['price'] ), binding( id => 'pd', cache => ['product'] ), binding( id => 'mx', cache => [qw(product price stock)] ), binding( id => 'st', cache => ['stock'] ) );
    rd($_) for @b;
    return @b;
}

sub states { my (@b) = @_; return join ' ', map { state_of( $_, now => $NOW + 1 ) } @b }

subtest 'R29 a purge of price reaches what names price and leaves a product-only entry' => sub {
    my @b = fill();
    is( states(@b), 'hit hit hit hit', 'all four are kept' );
    my $r = $A->can('purge')->( $lz, 'price', %OPS );
    ok( $r->{ok}, 'the purge is done' ) or diag explain $r;
    is_deeply( $r->{purged}, ['price'], 'and says what' );
    is( states(@b), 'miss hit miss hit', 'price and the mixed entry are misses; product-only and stock-only are hits' );
    is( states(@b), 'hit hit hit hit', 'and are kept again' );
};

subtest 'R30 a purge of stock reaches a mixed entry' => sub {
    my @b = fill();
    $A->can('purge')->( $lz, 'stock', %OPS );
    is( states(@b), 'hit hit miss miss', 'the mixed and the stock-only entries are misses' );
};

subtest 'R31 all reaches all three classes' => sub {
    my @b = fill();
    my $r = $A->can('purge')->( $lz, 'all', %OPS );
    is_deeply( [ sort @{ $r->{purged} } ], [qw(orders price product stock)], 'every class' );
    is( states(@b), 'miss miss miss miss', 'every entry is a miss' );
};

subtest 'R32 orders drops a basket copy made before it and leaves one made after' => sub {
    my $fakeshop = FakeOomShop->new;
    $fakeshop->add_variant( 12, name => 'Rice', price => '3.20', stock => 10, uom => 'kg' );
    $fakeshop->install;
    my %BIND = ( create => 'b-create', member_create => 'b-mc', member_set => 'b-ms', member_read => 'b-mr', read => 'b-read', set => 'b-set', payable => 'b-pay' );
    my %FORM = ( name => 'A. Customer', email => 'a@example.org', street => '1 High St', city => 'Leeds', zip => 'LS1 1AA', country => 'GB' );
    my $k = 'guest-purge-' . ( 'a' x 28 );
    Lazysite::Odoo::Basket::Lines::change( $lz, key => $k, op => 'add', variant => 12, quantity => '1', now => $NOW );
    my $q = Lazysite::Odoo::Basket::Move::contact( $lz, docroot => $docroot, key => $k, contact => {%FORM}, bindings => \%BIND, now => $NOW );
    ok( $q->{ok}, 'a quotation' ) or diag explain $q;
    my $rd = sub { $C->can('view')->( $lz, docroot => $docroot, key => $k, bindings => \%BIND, now => $NOW, @_ ) };
    ok( !$rd->()->{cached}, 'the first read builds the copy' );
    ok( $rd->()->{cached},  'the second is served from it' );
    my $g0 = $S->can('gen')->( $lz, 'orders' );
    $A->can('purge')->( $lz, 'orders', %OPS );
    is( $S->can('gen')->( $lz, 'orders' ), $g0 + 1, 'the orders generation moved' );
    $fakeshop->reset_calls;
    ok( !$rd->()->{cached}, 'the copy made before the purge is not served' );
    is( scalar $fakeshop->calls, 2, 'the basket was read from Odoo again (the read and the payable)' );
    ok( $rd->()->{cached}, 'the copy made after it is' );
    $A->can('purge')->( $lz, 'all', %OPS );
    ok( !$rd->()->{cached}, 'all reaches the basket\'s copy' );
 # a copy that carries no generation is generation 0: read as it was until the first purge
    my $k2 = 'guest-old-' . ( 'b' x 30 );
    Lazysite::Odoo::Basket::Lines::change( $lz, key => $k2, op => 'add', variant => 12, quantity => '1', now => $NOW );
    Lazysite::Odoo::Basket::Move::contact( $lz, docroot => $docroot, key => $k2, contact => {%FORM}, bindings => \%BIND, now => $NOW );
    $C->can('view')->( $lz, docroot => $docroot, key => $k2, bindings => \%BIND, now => $NOW );
    my $id = Lazysite::Odoo::Basket::Store::id_for($k2);
    Lazysite::Odoo::Basket::Store::update( $lz, $id, sub { my ($x) = @_; $x->{copy}{gen} = 0; return 1 }, keep_rev => 1 );
    my $cur = $S->can('gen')->( $lz, 'orders' );
    ok( $cur > 0, 'orders has been purged before' );
    ok( !$C->can('view')->( $lz, docroot => $docroot, key => $k2, bindings => \%BIND, now => $NOW )->{cached}, 'so a copy of generation 0 is not served now' );
    $fake->install;
};

subtest 'R33 editing the binding makes its entries misses' => sub {
    my $b = binding( id => 'edit' );
    rd($b);
    is( state_of( $b, now => $NOW + 1 ), 'hit', 'kept' );
    my $edited = binding( id => 'edit', fixed => { limit => 5 } );
    is( state_of( $edited, now => $NOW + 2 ), 'miss', 'a binding with another definition has other entries' );
    is( state_of( $b, now => $NOW + 3 ), 'hit', 'and the first still has its own' );
};

subtest 'the purge and the map need manage_odoo, and refuse what they do not know' => sub {
    my $g = $S->can('gen')->( $lz, 'price' );
    for my $who ( {}, { caps => {} }, { caps => { settle_odoo_writes => 1 } }, { caps => 'manage_odoo' } ) {
        my $r = $A->can('purge')->( $lz, 'price', user => 'x', %$who );
        is( $r->{kind}, 'forbidden', 'a purge without the capability is refused' );
        is( $A->can('stock_map')->( $lz, user => 'x', %$who )->{kind}, 'forbidden', 'so is reading the map' );
        is( $A->can('stock_map_set')->( $lz, {}, user => 'x', %$who )->{kind}, 'forbidden', 'so is saving it' );
    }
    is( $S->can('gen')->( $lz, 'price' ), $g, 'and the generation did not move' );
    for my $bad ( undef, '', 'prices', 'all,price', ['price'], '../price' ) {
        my $r = $A->can('purge')->( $lz, $bad, %OPS );
        is( $r->{kind}, 'invalid', 'a purge of ' . ( defined $bad ? ( ref $bad ? 'a list' : "'$bad'" ) : 'nothing' ) . ' is invalid' );
    }
    is( $S->can('gen')->( $lz, 'price' ), $g, 'and moved nothing' );
};

subtest 'the stock map through the actions: read, save, refuse' => sub {
    my $r = $A->can('stock_map')->( $lz, %OPS );
    ok( $r->{ok}, 'read' ) or diag explain $r;
    is( $r->{source}, 'default', 'no map saved: the built-in default' );
    is_deeply( $r->{builtin}, { not_available_max => 0, low_max => 5 }, 'which is 0 and 5' );
    my $g = $r->{generation};
    my $s = $A->can('stock_map_set')->( $lz, { default => { not_available_max => 1, low_max => 8 }, categories => { 10 => { low_max => 20 } } }, %OPS );
    ok( $s->{ok}, 'saved' ) or diag explain $s;
    is( $s->{generation}, $g + 1, 'the stock generation moved' );
    $r = $A->can('stock_map')->( $lz, %OPS );
    is( $r->{source},                       'saved', 'now saved' );
    is( $r->{map}{categories}{10}{low_max}, 20,      'and read back' );
    my $bad = $A->can('stock_map_set')->( $lz, { default => { low_max => -4 } }, %OPS );
    is( $bad->{kind}, 'invalid', 'a map that is not well formed is refused' );
    like( $bad->{error}, qr/low_max/, 'saying which' );
    is( $S->can('gen')->( $lz, 'stock' ), $g + 1, 'and the generation did not move' );
    is( $A->can('stock_map')->( $lz, %OPS )->{map}{categories}{10}{low_max}, 20, 'nor the map' );
    $A->can('stock_map_set')->( $lz, {}, %OPS );
};

subtest 'a purge is recorded as a call, with who, and nothing of any entry' => sub {
    my $f = Lazysite::Odoo::calls_file();
    open my $fh, '<', $f or die "no call record: $!";
    my @lines = grep { /"phase":"readcache"/ } <$fh>;
    close $fh;
    ok( scalar @lines >= 3, 'the purges and the map save are recorded' );
    like( $lines[0], qr/"actor":"ops"/,            'with who' );
    like( $lines[0], qr/"decision":"purge-price"/, 'and what' );
    unlike( join( '', @lines ), qr/free_qty|Rice|[0-9a-f]{64}/, 'and no value or key' );
};

subtest 'declared: the extension\'s page and three actions with MCP twins, each manage_odoo' => sub {
    my $root = repo_root();
    my $desc = decode_json( scalar qx{$^X -I$root/lib $root/extensions/odoo.pl --describe} );
    my %row  = map { $_->{name} => $_ } @{ $desc->{owns}{hooks}{api_actions} || [] };
    my %twin = (
        'odoo-readcache-purge'         => 'odoo_readcache_purge',
        'odoo-readcache-stock-map'     => 'odoo_readcache_stock_map',
        'odoo-readcache-stock-map-set' => 'odoo_readcache_stock_map_set',
    );
    for my $n ( sort keys %twin ) {
        ok( $row{$n}, "$n is declared" ) or next;
        is( $row{$n}{mcp}, $twin{$n}, "$n: its twin" );
        is_deeply( $row{$n}{gate}, ['manage_odoo'], "$n: gated manage_odoo" );
        like( $row{$n}{handler}, qr/\ALazysite::Odoo::Actions::readcache_/, "$n: its handler" );
    }
    ok( $row{'odoo-readcache-purge'}{mutates} && $row{'odoo-readcache-stock-map-set'}{mutates}, 'the two writes are marked as writes' );
    ok( !$row{'odoo-readcache-stock-map'}{mutates}, 'and the read is not' );
    my @panel = grep { $_->{page} eq 'readcache.md' } @{ $desc->{owns}{hooks}{panels} || [] };
    is( scalar @panel,  1,             'the page is declared' );
    is( $panel[0]{cap}, 'manage_odoo', 'under manage_odoo' );
    open my $fh, '<', "$root/extensions/odoo/manager/readcache.md" or die $!;
    my $page = do { local $/; <$fh> };
    close $fh;
    like( $page, qr/^auth: manager$/m,                    'a manager page' );
    like( $page, qr/action=odoo-readcache-purge/,         'with the purge' );
    like( $page, qr/action=odoo-readcache-stock-map-set/, 'and the map\'s save, a POST' );
    ok( index( $page, "action=odoo-readcache-stock-map-set', {\n    method: 'POST'" ) >= 0, 'sent as a POST' );
};

done_testing;
