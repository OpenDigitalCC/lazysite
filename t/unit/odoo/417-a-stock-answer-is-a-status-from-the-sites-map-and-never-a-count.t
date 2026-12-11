#!/usr/bin/perl
# SM1513 (ruling 327, ruling 373 item 6; plan sections 4.5 and 7, cases R20 to R23 and the managed stock map): A STOCK
# ANSWER IS A STATUS WORKED OUT FROM THE SITE'S OWN MAP, AND THE COUNT IS NEVER STORED OR RETURNED.
#
#   * R20 no count (free_qty, low_level, good_level, levels) and no band in a stored entry or a returned report, on a hit
#         and a miss, in shop.catalogue, shop.product and shop.availability
#   * R21 the status table: each free quantity and each reason gives the status of the map; `discontinued` comes only
#         from Odoo's own orderable 0 with the reason no-longer-available (or a variant it does not know)
#   * R22 a hit and a miss of the same read return the same shape
#   * R23 a binding of a stock model or sale.order cannot carry product, price or stock
#   * the map: the default only; a category rule; a product rule over a category rule and a variant rule over a product
#     rule; a map change moves the `stock` generation, so no status worked out under the old map is served; a save of a map
#     that is not well formed is refused and changes nothing
#   * shop.catalogue carries no free_qty today: a row not orderable for stock is not-available and every other row is
#     available; the day it carries a free_qty the row is mapped like any other, with no change
#   * a classed answer that does not name stock is stripped of the band and the counts and given no status; a binding that
#     names stock is projected even with the cache off
#
# Sabotage: leave free_qty in the stored answer (R20 goes red); leave the generation alone on a map change (the generation
# subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                       qw(site_tempdir);
use FakeReadSource                   ();
use Lazysite::Odoo::Binding          ();
use Lazysite::Odoo::ReadCache        ();
use Lazysite::Odoo::ReadCache::Class ();
use Lazysite::Odoo::ReadCache::Map   ();
use Lazysite::Odoo::ReadCache::Store ();

my $RC  = 'Lazysite::Odoo::ReadCache';
my $M   = 'Lazysite::Odoo::ReadCache::Map';
my $S   = 'Lazysite::Odoo::ReadCache::Store';
my $NOW = 1_800_000_000;
my $d   = site_tempdir();
my $lz  = "$d/lazysite";
mkdir $lz;
my %CONN = ( url => 'https://odoo.example', db => 'shop', login => 'site' );

my $fake = FakeReadSource->new;
$fake->add_product( 5, name => 'Rice', price => '3.20', categories => [10], variants => { 51 => 40, 52 => 0 } );
$fake->add_product( 6, name => 'Beans', price => '1.10', categories => [11], variants => { 61 => 3 } );
$fake->add_product( 7, name => 'Cake', price => '2.00', categories => [ 12, 10 ], variants => { 71 => 0 } );
$fake->install;

sub binding {
    my (%o) = @_;
    return { id => 'stock', operation => 'shop.catalogue', params => { page => 'page' }, fixed => {}, cache => [qw(price stock)], %o };
}

sub rd {
    my ( $b, $params, %o ) = @_;
    return $RC->can('through')->( $b, $params // {}, lz => $lz, conn => \%CONN, mode => 'public', now => $NOW, %o );
}

sub rows { my ($a) = @_; return { map { $_->{template} => $_ } @{ $a->{report}{rows} } } }

# every key anywhere in a structure
sub all_keys {
    my ( $n, $out ) = @_;
    $out ||= {};
    if ( ref $n eq 'HASH' ) { $out->{$_} = 1 for keys %$n; all_keys( $n->{$_}, $out ) for keys %$n }
    elsif ( ref $n eq 'ARRAY' ) { all_keys( $_, $out ) for @$n }
    return $out;
}

sub entry_text {
    my ($key) = @_;
    my ($f)   = glob("$lz/odoo/readcache/*/$key.json");
    open my $fh, '<', $f or die "no entry $key: $!";
    return do { local $/; <$fh> };
}

subtest 'R20 no count and no band in what is stored or returned, on a miss and a hit' => sub {
    my @reads = ( [ 'shop.catalogue', {}, {} ], [ 'shop.product', { template => 5 }, {} ], [ 'shop.availability', { variants => '51,52,61,999' }, { fixed => { variants => '51,52,61,999' } } ] );
    $fake->catalogue_free_qty(1);
    for my $r (@reads) {
        my ( $op, $p, $extra ) = @$r;
        my $b = binding( id => "r20$op", operation => $op, params => { template => 'template' }, %$extra );
        $fake->reset_calls;
        my ( $miss, $s1 ) = rd( $b, $p );
        my ( $hit, $s2 ) = rd( $b, $p, now => $NOW + 5 );
        is( $s1->{state}, 'miss', "$op: first is a miss" );
        is( $s2->{state}, 'hit',  "$op: second is a hit" );
        for my $which ( [ miss => $miss ], [ hit => $hit ], [ stored => JSON::PP::decode_json( entry_text( $s1->{key} ) ) ] ) {
            my ( $name, $a ) = @$which;
            my $keys = all_keys($a);
            ok( !( grep { $keys->{$_} } qw(free_qty low_level good_level levels band) ), "$op, $name: no count and no band" )
                or diag join ',', sort keys %$keys;
            ok( $keys->{status}, "$op, $name: a status instead" );
        }
        unlike( entry_text( $s1->{key} ), qr/free_qty|low_level|good_level|"band"/, "$op: the file holds none of them as text" );
    }
    $fake->catalogue_free_qty(0);
};

subtest 'R21 the status table, from the default map' => sub {
    my $map = $M->can('builtin')->();
    is_deeply( $map->{default}, { not_available_max => 0, low_max => 5 }, 'the unconfigured default: 0 and 5' );
    my %want = ( '-3' => 'not-available', 0 => 'not-available', '0.5' => 'low', 1 => 'low', 5 => 'low', '5.001' => 'available', 40 => 'available' );
    for my $q ( sort { $a <=> $b } keys %want ) {
        is( $M->can('status')->( $map, { variant => 9, free_qty => $q, orderable => 1, reason => '' } ), $want{$q}, "free quantity $q is $want{$q}" );
    }
    is( $M->can('status')->( $map, { free_qty => '100.000', orderable => 0, reason => 'no-longer-available' } ), 'discontinued', 'discontinued is Odoo\'s own word, whatever the count' );
    is( $M->can('status')->( $map, { found => 0, orderable => 0, reason => 'no-longer-available' } ), 'discontinued', 'a variant Odoo does not know' );
    is( $M->can('status')->( $map, { orderable => 0, reason => 'out-of-stock' } ), 'not-available', 'no count and not orderable for stock: not-available' );
    is( $M->can('status')->( $map, { orderable => 1, reason => '' } ), 'available', 'no count and orderable: available' );
    is( $M->can('status')->( $map, { band => 'none', orderable => 1 } ), 'available', 'the band is not read' );
    is( $M->can('status')->( $map, { free_qty => undef, orderable => 1 } ), 'available', 'a null count (a product that shows no availability): available' );
};

subtest 'a catalogue row with no free_qty: not orderable for stock is not-available, every other row available' => sub {
    $fake->set_free_qty( 51, 40 );
    my ($a) = rd( binding( id => 'cat1' ), {} );
    my $r = rows($a);
    is( $r->{5}{status}, 'available', 'rice, in stock' );
    is( $r->{6}{status}, 'available', 'beans, 3 left: a catalogue row has no number to read' );
    is( $r->{7}{status}, 'not-available', 'cake, not orderable for stock' );
    ok( !exists $r->{5}{free_qty}, 'and no count' );
    $fake->set_orderable( 71, 0, 'no-longer-available' );
    ($a) = rd( binding( id => 'cat1' ), {}, now => $NOW + 301 );
    is( rows($a)->{7}{status}, 'discontinued', 'Odoo\'s no-longer-available is discontinued' );
    $fake->set_orderable( 71, 0, 'out-of-stock' );
    $fake->catalogue_free_qty(1);
    ($a) = rd( binding( id => 'cat2' ), {} );
    is( rows($a)->{6}{status}, 'low', 'the day a catalogue row carries free_qty it is mapped like any other (3 is low)' );
    is( rows($a)->{5}{status}, 'available', 'and 40 is available' );
    $fake->catalogue_free_qty(0);
};

subtest 'the map: a category rule, a product rule over it, a variant rule over that' => sub {
    $fake->catalogue_free_qty(1);
    my $rule = sub { my ( $na, $low ) = @_; return { not_available_max => $na, low_max => $low } };
    my ( $ok, $why, $m ) = $M->can('save')->( $lz, { categories => { 10 => $rule->( 0, 50 ) } } );
    ok( $ok, 'a category rule is saved' ) or diag $why;
    my $status = sub { my ( $id, %o ) = @_; my ($a) = rd( binding( id => "map$id" ), {}, now => $NOW + ( $o{at} // 0 ) ); return rows($a) };
    my $r = $status->(1);
    is( $r->{5}{status}, 'low', 'rice is in category 10: 40 is low under 50' );
    is( $r->{6}{status}, 'low', 'beans are in category 11, which has no rule: the default; 3 is low' );
    is( $r->{7}{status}, 'not-available', 'cake (categories 12 and 10): 0 is not-available' );

    ( $ok, $why ) = $M->can('save')->( $lz, { categories => { 10 => $rule->( 0, 50 ) }, templates => { 5 => $rule->( 0, 10 ) } } );
    ok( $ok, 'a product rule is saved' ) or diag $why;
    $r = $status->( 2, at => 1000 );
    is( $r->{5}{status}, 'available', 'the product rule wins over the category rule: 40 is above 10' );
    is( $r->{7}{status}, 'not-available', 'cake still reads its category' );

    ( $ok, $why ) = $M->can('save')->( $lz, { categories => { 10 => $rule->( 0, 50 ) }, templates => { 5 => $rule->( 0, 10 ) }, variants => { 51 => $rule->( 0, 100 ) } } );
    ok( $ok, 'a variant rule is saved' ) or diag $why;
    $r = $status->( 3, at => 2000 );
    is( $r->{5}{status}, 'low', 'the variant rule wins over the product rule: 40 is low under 100' );
    my ($map) = $M->can('load')->($lz);
    is( ( $M->can('rule_for')->( $map, { variant => 51, template => 5 } ) )[1], 'variant', 'where the rule came from: variant' );
    is( ( $M->can('rule_for')->( $map, { template => 5 } ) )[1], 'template', 'template' );
    is( ( $M->can('rule_for')->( $map, { categories => [ { id => 10 } ] } ) )[1], 'category', 'category' );
    is( ( $M->can('rule_for')->( $map, { template => 99 } ) )[1], 'default', 'default' );

# a shop.product variant is under its template: the template's rule applies to its variants
    ($ok) = $M->can('save')->( $lz, { templates => { 5 => $rule->( 0, 100 ) } } );
    my ($p) = rd( binding( id => 'prod', operation => 'shop.product', params => { template => 'template' } ), { template => 5 }, now => $NOW + 3000 );
    my %v = map { $_->{variant} => $_->{status} } @{ $p->{report}{rows}[0]{variants} };
    is_deeply( \%v, { 51 => 'low', 52 => 'not-available' }, 'a variant under a template takes the template\'s rule (40 is low under 100)' );
    $M->can('save')->( $lz, {} );
    $fake->catalogue_free_qty(0);
};

subtest 'a map change moves the stock generation, so no status of the old map is served' => sub {
    my $b = binding( id => 'gen' );
    my ( undef, $s1 ) = rd( $b, {}, now => $NOW + 5000 );
    my ( undef, $s2 ) = rd( $b, {}, now => $NOW + 5001 );
    is( $s2->{state}, 'hit', 'a hit before the change' );
    my $g0 = $S->can('gen')->( $lz, 'stock' );
    my ( $ok, $why, undef, $g1 ) = $M->can('save')->( $lz, { default => { not_available_max => 2, low_max => 9 } } );
    ok( $ok, 'the map is saved' ) or diag $why;
    is( $S->can('gen')->( $lz, 'stock' ), $g0 + 1, 'the stock generation moved by one' );
    is( $g1,                              $g0 + 1, 'and save says which' );
    my ( undef, $s3 ) = rd( $b, {}, now => $NOW + 5002 );
    is( $s3->{state}, 'miss', 'the entry made under the old map is a miss' );
    my ( undef, $s4 ) = rd( $b, {}, now => $NOW + 5003 );
    is( $s4->{state}, 'hit', 'and is made again under the new one' );
    my $price_only = binding( id => 'genp', cache => ['price'] );
    rd( $price_only, {}, now => $NOW + 5004 );
    $M->can('save')->( $lz, {} );
    my ( undef, $s5 ) = rd( $price_only, {}, now => $NOW + 5005 );
    is( $s5->{state}, 'hit', 'a price-only entry does not follow the stock map' );
};

subtest 'a map that is not well formed is refused and changes nothing' => sub {
    $M->can('save')->( $lz, { default => { not_available_max => 1, low_max => 4 } } );
    my $g = $S->can('gen')->( $lz, 'stock' );
    my ($before) = $M->can('load')->($lz);
    for my $bad (
        [ 'not an object',        '[1,2]' ],
        [ 'not JSON',             '{oops' ],
        [ 'an unknown part',      { rules   => {} } ],
        [ 'an unknown threshold', { default => { available_min     =>  3 } } ],
        [ 'a negative threshold', { default => { not_available_max => -1 } } ],
        [ 'text for a threshold', { default => { low_max           => 'many' } } ],
        [ 'a low cut-off below the not-available one', { default => { not_available_max => 9, low_max => 2 } } ],
        [ 'a category that is not an id', { categories => { rice => { low_max => 4 } } } ],
        [ 'a zero id',                    { templates  => { 0 => { low_max => 4 } } } ],
        [ 'a rule that is not an object', { variants => { 5 => 12 } } ],
        [ 'too many rules', { variants => { map { ( $_ => { low_max => 4 } ) } 1 .. 1001 } } ],
        [ 'a wrong version', { v => 2 } ],
        )
    {
        my ( $name, $raw ) = @$bad;
        my ( $ok,   $why ) = $M->can('save')->( $lz, $raw );
        ok( !$ok, "$name: refused" );
        like( $why, qr/\S/, "$name: and says why" );
    }
    is( $S->can('gen')->( $lz, 'stock' ), $g, 'the generation did not move' );
    my ($after) = $M->can('load')->($lz);
    is_deeply( $after, $before, 'and the saved map is what it was' );
    my ( $ok, undef, $m ) = $M->can('save')->( $lz, '{"default":{"low_max":"7.5"},"categories":{"3":{"not_available_max":1,"low_max":2}}}' );
    ok( $ok, 'a JSON text is accepted' );
    is( $m->{default}{low_max},           7.5, 'a threshold may be a decimal' );
    is( $m->{default}{not_available_max}, 0, 'a threshold left out takes the built-in one' );
    my $f = $M->can('file')->($lz);
    is( ( stat $f )[2] & 07777, 0600, 'the map file is 0600' );
    $M->can('save')->( $lz, {} );
    open my $fh, '>', $f or die $!;
    print {$fh} '{"default":{"low_max":"x"}}';
    close $fh;
    my ( $m2, $st ) = $M->can('load')->($lz);
    ok( !$m2, 'a saved map that has been damaged is not silently the default' );
    is( $st, 'shape', 'it says so' );
    unlink $f;
    ( $m2, $st ) = $M->can('load')->($lz);
    is( $st, 'default', 'no file is the built-in default' );
};

subtest 'a damaged map reads live and stores nothing' => sub {
    my $f = $M->can('file')->($lz);
    open my $fh, '>', $f or die $!;
    print {$fh} 'not json';
    close $fh;
    my $before = () = glob("$lz/odoo/readcache/*/*.json");
    my ( $a, $st ) = rd( binding( id => 'dmg' ), {}, now => $NOW + 9000 );
    ok( $a->{ok},                         'the read is answered' );
    ok( !exists all_keys($a)->{free_qty}, 'with no count' );
    is( ( () = glob("$lz/odoo/readcache/*/*.json") ), $before, 'and no entry made under a map that cannot be read' );
    unlink $f;
};

subtest 'a classed binding that does not name stock is stripped; one that does is projected with the cache off' => sub {
    $fake->catalogue_free_qty(1);
    my ($a) = rd( binding( id => 'noStock', cache => ['price'] ), {} );
    my $k = all_keys($a);
    ok( !( grep { $k->{$_} } qw(free_qty band status low_level) ), 'no availability of any kind: it was not marked as holding stock' );
    ok( $k->{price},                                               'the price is there' );
    my $off = Lazysite::Odoo::ReadCache::Class::settings( { readcache => '0' } );
    my ( $b, $st ) = rd( binding( id => 'off' ), {}, settings => $off );
    is( $st->{state}, 'off', 'the cache is off' );
    $k = all_keys($b);
    ok( $k->{status} && !$k->{free_qty} && !$k->{band}, 'and the answer still carries a status and no count' );
    is( $b->{report}{cached}, 0, 'live' );
    $fake->catalogue_free_qty(0);
};

subtest 'R22 a hit and a miss return the same shape' => sub {
    my $b = binding( id => 'r22', operation => 'shop.product', params => { template => 'template' } );
    my ($miss) = rd( $b, { template => 5 }, now => $NOW + 20000 );
    my ($hit)  = rd( $b, { template => 5 }, now => $NOW + 20001 );
    my $strip = sub { my ($a) = @_; my %r = %{ $a->{report} }; delete @r{qw(cached cached_at age stale)}; return { %$a, report => \%r } };
    is_deeply( $strip->($hit), $strip->($miss), 'the same answer but for how it was served' );
    is_deeply( [ sort keys %{ $hit->{report} } ], [ sort ( keys %{ $miss->{report} }, qw(cached_at age) ) ], 'the hit adds only cached_at and age' );
};

subtest 'R23 a binding of a stock model or sale.order cannot carry a class' => sub {
    for my $model (qw(stock.quant stock.move stock.picking sale.order sale.order.line)) {
        for my $cls (qw(product price stock)) {
            my ( $b, $why ) = Lazysite::Odoo::Binding::parse( { id => 'x', operation => 'core.read', fixed => "model=$model", modes => 'public', cache => $cls } );
            ok( !$b, "$model with $cls: refused" );
        }
    }
    my ($ok) = Lazysite::Odoo::Binding::parse( { id => 'x', operation => 'core.read', fixed => 'model=product.template', modes => 'public', cache => 'product' } );
    ok( $ok, 'a model that is not on the list may' );
    my ( $b, $why ) = Lazysite::Odoo::Binding::parse( { id => 'x', operation => 'core.read', params => 'm=model', modes => 'public', cache => 'product' } );
    ok( !$b, 'a core read whose model a request chooses is refused' );
    like( $why, qr/fixed/, 'saying the model is named in fixed' );
};

done_testing;
