#!/usr/bin/perl
# SM1513 (ruling 327, ruling 373; plan sections 4.2, 4.4, 4.6 and 7, cases R1 to R7): THE SHOP READ CACHE'S
# CLASSES, THEIR TIMES, THE SWITCH, AND WHICH BINDING MAY NAME A CLASS.
#
#   * R1  the three classes carry ruling 327's defaults: 3600, 600, 300
#   * R2  a class time of 0 turns that class off, and readcache = 0 turns all off
#   * R3  a bad value is a `lazysite check` FAIL naming the key and its line, and the default is used
#   * R4  an unset setting uses the ruling's default, and a set one wins
#   * R5  a binding that writes cannot name a class
#   * R6  a binding with a visitor_param, secrets, an address_param, a session credential, an engine parameter or a
#         never-cached model cannot name a class
#   * R7  an unknown class name is refused at save; a binding with no `cache` is live (carries none)
#   * and the provisional entry cap and the 200 MB byte cap are named here, so the guide's figures are held
#
# Sabotage: change a default in Lazysite::Odoo::ReadCache::Class (R1 goes red); let a write binding keep its
# `cache` (R5 goes red).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                       qw(site_tempdir);
use OdooTest                         qw(oom_or_skip shop_ready write_conf bind);
use Lazysite::Odoo::ReadCache::Class ();
use Lazysite::Odoo::Binding          ();
use Lazysite::Odoo::Hooks            ();
use Lazysite::Odoo::Check            ();

BEGIN { oom_or_skip() }

my $C = 'Lazysite::Odoo::ReadCache::Class';

subtest 'R1 the three classes carry the ruling\'s defaults' => sub {
    my $s = $C->can('settings')->( {} );
    is_deeply( $s->{ttl}, { product => 3600, price => 600, stock => 300 }, '60 minutes, 10 minutes, 5 minutes' );
    is( $s->{on},          1,    'on, and inert until a binding names a class' );
    is( $s->{max_mb},      200,  'the byte cap is 200 MB' );
    is( $s->{max_entries}, 5000, 'the entry cap is the provisional 5000' );
    is_deeply( [@Lazysite::Odoo::ReadCache::Class::CLASSES], [qw(product price stock)], 'three classes' );
};

subtest 'R2 a class time of 0 turns the class off, and readcache = 0 turns all off' => sub {
    my $s = $C->can('settings')->( { readcache_ttl_price => '0' } );
    is( $C->can('lifetime')->( $s, ['price'] ), 0, 'price is off' );
    is( $C->can('lifetime')->( $s, [qw(price stock)] ), 0, 'a binding that names it is live, whatever else it names' );
    is( $C->can('lifetime')->( $s, ['stock'] ), 300, 'stock is still on' );
    my $off = $C->can('settings')->( { readcache => '0' } );
    is( $C->can('lifetime')->( $off, ['stock'] ), 0, 'readcache 0: nothing is served' );
    is( $C->can('lifetime')->( $C->can('settings')->( {} ), [qw(price stock)] ), 300, 'a mixed answer lives as long as its shortest class' );
    is( $C->can('lifetime')->( $C->can('settings')->( {} ), [] ), 0, 'no class: no lifetime' );
};

subtest 'R3 a bad value is a check FAIL naming the key and its line' => sub {
    my $d = site_tempdir();
    write_conf( $d, odoo_url => 'https://odoo.example', readcache => 'yes', readcache_ttl_stock => '-5', readcache_ttl_price => '600', readcache_max_mb => '0' );
    my $found = Lazysite::Odoo::Check::run( $d, "$d/lazysite" );
    my @fail  = grep { $_->{level} eq 'FAIL' && $_->{text} =~ /\Areadcache/ } @$found;
    is( scalar @fail, 3, 'three refused values' ) or diag explain $found;
    like( ( grep { $_->{text} =~ /\Areadcache is refused/ } @fail )[0]{text}, qr/'yes' is not 0 or 1.*line 2 of lazysite\/odoo\.conf/, 'the key, why, and its line' );
    like( ( grep { $_->{text} =~ /readcache_ttl_stock/ } @fail )[0]{text}, qr/'-5'/, 'the value is named' );
    my $s = $C->can('settings')->( { readcache => 'yes', readcache_ttl_stock => '-5' } );
    is( $s->{ttl}{stock},           300, 'the default is used' );
    is( $s->{on},                   1,   'the switch stays on' );
    is( scalar @{ $s->{problems} }, 2,   'both problems are reported' );
};

subtest 'R4 an unset setting uses the default and a set one wins' => sub {
    my $s = $C->can('settings')->( { readcache_ttl_product => '7200', readcache_ttl_price => '', readcache_max_entries => '42' } );
    is( $s->{ttl}{product}, 7200, 'a set one wins' );
    is( $s->{ttl}{price},   600,  'a blank one is the default' );
    is( $s->{ttl}{stock},   300,  'an absent one is the default' );
    is( $s->{max_entries},  42,   'the entry cap is a setting' );
    is_deeply( $s->{problems}, [], 'and says nothing wrong' );
    my $d = site_tempdir();
    write_conf( $d, odoo_url => 'https://odoo.example', readcache_ttl_price => '90' );
    is( $C->can('settings_from_file')->("$d/lazysite")->{ttl}{price}, 90, 'read from odoo.conf as the engine reads it' );
    my $found = Lazysite::Odoo::Check::run( $d, "$d/lazysite" );
    ok( ( grep { $_->{level} eq 'OK' && $_->{text} =~ /price \(90 s\)/ } @$found ), 'check says which classes are on' );
    my $quiet = site_tempdir();
    write_conf( $quiet, odoo_url => 'https://odoo.example' );
    ok( !( grep { $_->{text} =~ /read cache/ } @{ Lazysite::Odoo::Check::run( $quiet, "$quiet/lazysite" ) } ), 'a site that uses none hears nothing' );
};

# --- the binding's field (step 2) -------------------------------------------------------------------

sub parsed {
    my (%h) = @_;
    return Lazysite::Odoo::Binding::parse( { id => 'b1', operation => 'shop.catalogue', modes => 'public', %h } );
}

subtest 'R7 an unknown class is refused at save; a binding with no cache carries none' => sub {
    my ( $b, $why, $field ) = parsed( cache => 'price,stock' );
    is_deeply( $b->{cache}, [qw(price stock)], 'the classes, in the engine\'s order' );
    ( $b, $why, $field ) = parsed( cache => 'stock, price' );
    is_deeply( $b->{cache}, [qw(price stock)], 'spaces and order do not matter' );
    ( $b, $why, $field ) = parsed( cache => 'prise' );
    ok( !$b, 'refused' );
    like( $why, qr/'prise' is not a class/, 'by name' );
    is( $field, 'cache', 'on its field' );
    ($b) = parsed();
    is_deeply( $b->{cache}, [], 'no field: live, as every binding is today' );
    ($b) = parsed( cache => '' );
    is_deeply( $b->{cache}, [], 'blank: live' );
};

subtest 'R6 a visitor\'s, a secret\'s, an address\'s, a session\'s and an engine\'s binding cannot name a class' => sub {
    for my $case (
        [ 'a visitor_param', visitor_param => 'basket' ],
        [ 'secrets', operation => 'pay.settle', secrets => 'code', modes => 'authenticated' ],
        [ 'an address_param', address_profile => 'office',  address_param => 'inside' ],
        [ 'a session credential', credential  => 'session', modes => 'authenticated' ],
        [ 'an engine parameter (the basket\'s)', operation => 'shop.basket' ],
        [ 'a never-cached model', operation => 'core.read', fixed => 'model=stock.quant' ],
        )
    {
        my ( $name, @h ) = @$case;
        my ( $b, $why, $field ) = parsed( cache => 'price', @h );
        ok( !$b, "$name: refused" ) or next;
        is( $field, 'cache', "$name: on the cache field" );
        like( $why, qr/\Acache/, "$name: the sentence says what" );
    }
    my ($ok) = parsed( cache => 'price', operation => 'shop.catalogue' );
    ok( $ok, 'a public read with none of those may' );
    my ($m) = parsed( cache => 'stock', operation => 'core.read', fixed => 'model=product.template' );
    ok( $m, 'and a core read of a model that is not on the list' );
};

subtest 'R5 a binding that writes cannot name a class' => sub {
    my ( $d, $fake ) = shop_ready();
    my $r = eval { bind( $d, id => 'reader', operation => 'shop.products', modes => 'public', cache => 'price' ) };
    ok( $r, 'a read names a class' ) or diag $@;
    my $w = eval { bind( $d, id => 'writer', operation => 'shop.add', modes => 'public', apply => 'immediate', params => 'k=basket_key,p=product,q=qty', cache => 'price' ); 1 };
    ok( !$w, 'a write is refused at save' );
    like( $@, qr/cache.*writes|writes.*cache/i, 'saying so' ) or diag $@;
    my $h = Lazysite::Odoo::Hooks::handler_save( { id => 'w2', operation => 'shop.add', cache => 'price', modes => 'public', apply => 'immediate', params => 'k=basket_key,p=product,q=qty' }, { docroot => $d } );
    ok( !$h->{ok}, 'handler_save says no' );
    like( $h->{why}, qr/cache: .*writes/, 'and why' );
};


done_testing;
