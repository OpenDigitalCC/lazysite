#!/usr/bin/perl
# SM1158 S6: THE ENGINE'S PARAMETERS REACH ODOO THROUGH THE ONE FUNCTION THAT SENDS.
# Lazysite::Odoo::call, given `engine_params` for pay.record (a fixture of its shape,
# LazysiteTest::OdooOps::PayRecord), runs the binding's gate and caps as for any call,
# assembles the parameters - the json `postings` among them, which a request can
# never feed - and the fake Odoo receives what the engine gave. A binding that does
# not list the operation's other parameters is saved and runs; the same parameters
# from a request's input are refused; and an operation that is not listed in
# ENGINE_PARAMS takes none.
#
# Sabotage: drop `engine` from the assemble call in Lazysite::Odoo::call (the first
# subtest is refused for its required parameters).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use OdooTest qw(oom_or_skip shop_ready bind quiet);

BEGIN { oom_or_skip() }
use Lazysite::Odoo ();

my ( $d, $fake ) = shop_ready();
bind( $d, id => 'record', operation => 'pay.record', modes => 'scheduled', apply => 'immediate' );
bind( $d, id => 'add', operation => 'shop.add', modes => 'scheduled', apply => 'immediate', params => 'p=product', fixed => 'basket_key=k' );

my %ENGINE = ( provider => 'stripe', provider_id => 3, order => 'S00042', version => 'v1:' . ( '0' x 64 ), amount => '19.99', currency => 'EUR',
    payment_intent => 'pi_1', postings => { journal_id => 6, payment_method_line_id => 11 }, fee => '0.88', livemode => 0 );

sub call {
    my ( $id, $input, %ctx ) = @_;
    my ( undef, $r ) = quiet( sub {
            my ( $b, $why ) = Lazysite::Odoo::find_binding($id);
            return { ok => 0, kind => 'lookup', error => $why } unless $b;
            return Lazysite::Odoo::call( $b, $input, mode => 'scheduled', ip => '', %ctx );
    } );
    return $r;
}

subtest 'the binding with no parameters of its own is run, and Odoo receives the engine\'s' => sub {
    my $r = call( 'record', {}, engine_params => {%ENGINE} );
    ok( $r->{ok} && $r->{applied}, 'applied' ) or diag explain $r;
    my ($c) = grep { $_->[6] eq 'create' && $_->[5] eq 'x.basket' } @{ $fake->object_calls };
    ok( $c, 'Odoo was sent a create' );
    my $vals = $c ? ( ref $c->[7][0] eq 'ARRAY' ? $c->[7][0][0] : $c->[7][0] ) : {};
    is( $vals->{basket_key}, 'pi_1', 'the payment\'s id' );
    is( $vals->{product_id}, 3, 'the provider id' );
    is( $vals->{qty}, 6, 'and the json postings reached the operation as a structure' );
};

subtest 'the same parameters from a request\'s input never reach it' => sub {
    my $r = call( 'record', { %ENGINE, postings => '{}' }, strict => 1 );
    ok( !$r->{ok}, 'refused' );
    like( $r->{error}, qr/does not take/, 'a request field the binding does not map is refused by name' );
    $r = call('record');
    ok( !$r->{ok} && $r->{kind} eq 'invalid', 'with no engine parameters the operation\'s required ones are missing' );
};

subtest 'the engine gives no other operation anything' => sub {
    my $r = call( 'add', { p => 3 }, engine_params => { filter => '[]' } );
    ok( !$r->{ok}, 'refused' );
    like( $r->{error}, qr/does not give shop\.add a parameter 'filter'/, 'by name' );
};

done_testing();
