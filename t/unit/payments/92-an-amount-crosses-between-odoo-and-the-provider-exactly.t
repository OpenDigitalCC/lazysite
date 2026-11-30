#!/usr/bin/perl
# SM1158 S5/S6: AN AMOUNT CROSSES BETWEEN ODOO AND THE PROVIDER EXACTLY, and the
# provider module's additions answer in the seam's words.
#
#   * Money: Odoo's decimal string <-> whole minor units, in strings and integers
#     only. EUR has two decimals, JPY none; a three-decimal currency is refused;
#     more decimals than the currency has is refused unless they are zeros; zero,
#     negative, a float form, an exponent and a blank are refused
#   * retrieve_session: paid / processing / expired / open from the provider's own
#     answer; a missing field and an unknown status are named refusals
#   * create_session carries the order and its version in the session's metadata
#   * handoff_fields: the fields of OOM's pay.record, in its words, from the seam's
#
# Sabotage: compute the minor units with a float (19.99 * 100 is 1998.9999999999998
# in a float, so the first subtest goes red); drop the metadata lines.
use strict;
use warnings;
use Test::More;
use JSON::PP ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeStripe ();
use Lazysite::Payments::Money    ();
use Lazysite::Payments::Provider ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
my ($P) = Lazysite::Payments::Provider::class_for('stripe');

subtest 'to_minor: exact, in strings' => sub {
    my %ok = ( '19.99' => [ 1999, 'EUR' ], '0.01' => [ 1, 'eur' ], '1000000.00' => [ 100000000, 'GBP' ], '19.9' => [ 1990, 'EUR' ], '19' => [ 1900, 'EUR' ],
        '19.990' => [ 1999, 'EUR' ], '500' => [ 500, 'JPY' ], '500.0' => [ 500, 'JPY' ], '0.29' => [ 29, 'EUR' ], '1.15' => [ 115, 'EUR' ] );
    for my $d ( sort keys %ok ) {
        my ( $m, $why ) = Lazysite::Payments::Money::to_minor( $d, $ok{$d}[1] );
        is( $m, $ok{$d}[0], "$d $ok{$d}[1] is $ok{$d}[0]" ) or diag $why;
    }
    for my $bad ( [ '19.999', 'EUR' ], [ '0', 'EUR' ], [ '0.00', 'EUR' ], [ '-5.00', 'EUR' ], [ '1e3', 'EUR' ], [ '', 'EUR' ], [ ' 5.00', 'EUR' ], [ '5,00', 'EUR' ],
        [ '5.5', 'JPY' ], [ '5.00', 'KWD' ], [ '5.00', 'EURO' ], [ '5.00', undef ], [ undef, 'EUR' ], [ '1' x 13, 'EUR' ] )
    {
        my ( $m, $why ) = Lazysite::Payments::Money::to_minor(@$bad);
        ok( !defined $m && length $why, 'refused: ' . join( ' ', map { defined $_ ? "'$_'" : 'undef' } @$bad ) );
    }
};

subtest 'to_decimal: the way back' => sub {
    is( Lazysite::Payments::Money::to_decimal( 1999, 'EUR' ), '19.99', '1999 EUR' );
    is( Lazysite::Payments::Money::to_decimal( 5,    'EUR' ), '0.05',  '5 EUR is 0.05' );
    is( Lazysite::Payments::Money::to_decimal( 100,  'EUR' ), '1.00',  '100 EUR is 1.00' );
    is( Lazysite::Payments::Money::to_decimal( 500,  'JPY' ), '500',   '500 JPY' );
    is( Lazysite::Payments::Money::to_decimal( 88,   'SEK' ), '0.88',  'a fee' );
    ok( !defined Lazysite::Payments::Money::to_decimal( 1, 'KWD' ), 'a three-decimal currency is not converted' );
    ok( !defined Lazysite::Payments::Money::to_decimal( 'x', 'EUR' ), 'not whole minor units' );
    for my $m ( 1, 9, 10, 99, 100, 1999, 100000001 ) {
        my $d = Lazysite::Payments::Money::to_decimal( $m, 'EUR' );
        is( ( Lazysite::Payments::Money::to_minor( $d, 'EUR' ) )[0], $m, "$m -> $d -> $m" );
    }
};

my $fake = FakeStripe->new;
{
    no warnings 'once';
    $Lazysite::Payments::Stripe::TRANSPORT = $fake->transport;
}
my %CALL = ( invoke_mode => 'scheduled', mode => 'test', secret => 'sk_test_x1' );

subtest 'retrieve_session says what became of a hosted payment' => sub {
    $fake->session( 'cs_test_a', status => 'complete', payment_status => 'paid', payment_intent => 'pi_a', metadata => { lazysite_payment => 'a' x 32 } );
    my $r = $P->retrieve_session( %CALL, session => 'cs_test_a' );
    is_deeply( [ @$r{qw(ok state payment amount currency livemode attempt)} ], [ 1, 'paid', 'pi_a', 1999, 'EUR', 0, 'a' x 32 ], 'complete and paid' ) or diag explain $r;
    $fake->session( 'cs_test_b', status => 'complete', payment_status => 'unpaid', payment_intent => 'pi_b' );
    is( $P->retrieve_session( %CALL, session => 'cs_test_b' )->{state}, 'processing', 'complete and unpaid is processing' );
    $fake->session( 'cs_test_c', status => 'expired' );
    is( $P->retrieve_session( %CALL, session => 'cs_test_c' )->{state}, 'expired', 'expired' );
    is( $P->retrieve_session( %CALL, session => 'cs_test_d' )->{state}, 'open', 'open' );
    $fake->session( 'cs_test_e', status => 'weird' );
    my $x = $P->retrieve_session( %CALL, session => 'cs_test_e' );
    ok( !$x->{ok} && $x->{kind} eq 'provider-answer', 'an unknown status is refused by name' );
    $fake->tweak( sub { my ( $k, $a ) = @_; delete $a->{amount_total}; return $a } );
    $x = $P->retrieve_session( %CALL, session => 'cs_test_f' );
    ok( !$x->{ok} && $x->{error} =~ /lacks 'amount_total'/, 'a missing field is named' );
    $fake->tweak(undef);
    $x = $P->retrieve_session( %CALL, session => '../x' );
    ok( !$x->{ok}, 'an id that is not a session id is refused' );
    $x = $P->retrieve_session( %CALL, invoke_mode => 'visitor', session => 'cs_test_a' );
    ok( !$x->{ok} && $x->{kind} eq 'egress', 'and the gate is asked' );
};

subtest 'create_session carries the order and its version in the metadata' => sub {
    my $v = 'v1:' . ( 'ab' x 32 );
    my $r = $P->create_session( %CALL, invoke_mode => 'public', attempt => 'c' x 32, order_ref => 'S00042', amount => 1999, currency => 'EUR',
        success_url => 'https://s.example/p', cancel_url => 'https://s.example/p?c=1', version => $v );
    ok( $r->{ok}, 'created' ) or diag explain $r;
    my $q = $fake->last_request;
    is( $q->{form}{'metadata[lazysite_order]'},   'S00042', 'the order' );
    is( $q->{form}{'metadata[lazysite_version]'}, $v,       'and its version' );
    $P->create_session( %CALL, invoke_mode => 'public', attempt => 'd' x 32, order_ref => 'SO1', amount => 100, currency => 'EUR',
        success_url => 'https://s.example/p', cancel_url => 'https://s.example/p?c=1' );
    ok( !exists $fake->last_request->{form}{'metadata[lazysite_version]'}, 'a fixed order has no version to carry' );
};

subtest 'handoff_fields: pay.record\'s words, from the seam\'s' => sub {
    my $f = $P->handoff_fields( order => 'S00042', version => 'v1:' . ( '0' x 64 ), amount => '19.99', currency => 'EUR', session => 'cs_test_a',
        fee => '0.88', fee_currency => 'EUR', net => '19.11', paid_at => '2023-11-14T22:13:20Z', provider_id => 3,
        postings => { journal_id => 6, payment_method_line_id => 11 },
        facts => { payment => 'pi_a', charge => 'ch_a', balance_transaction => 'txn_a', livemode => 0 } );
    is_deeply( $f, { provider => 'stripe', order => 'S00042', version => 'v1:' . ( '0' x 64 ), amount => '19.99', currency => 'EUR',
            provider_id => 3, postings => { journal_id => 6, payment_method_line_id => 11 }, fee => '0.88', fee_currency => 'EUR', net => '19.11',
            paid_at => '2023-11-14T22:13:20Z', payment_intent => 'pi_a', charge => 'ch_a', balance_transaction => 'txn_a', livemode => JSON::PP::false(),
            checkout_session => 'cs_test_a' }, 'every field, named as OOM names it' );
    # On the wire (pay-48, confirmed by OOM): amount, fee and net are decimal STRINGS, paid_at ISO 8601 UTC,
    # livemode a JSON BOOLEAN. Encoded, so a number or a 0 where a boolean belongs is seen.
    my $wire = JSON::PP->new->canonical->encode($f);
    like( $wire, qr/"amount":"19\.99"/, 'amount is a JSON string' );
    like( $wire, qr/"fee":"0\.88"/,     'fee is a JSON string' );
    like( $wire, qr/"net":"19\.11"/,     'net is a JSON string' );
    like( $wire, qr/"paid_at":"2023-11-14T22:13:20Z"/, 'paid_at is ISO 8601 UTC' );
    like( $wire, qr/"livemode":false/,  'livemode is a JSON boolean' );
    my $t = $P->handoff_fields( order => 'S1', amount => 19.99 + 0, facts => { livemode => 1 } );
    like( JSON::PP->new->encode($t), qr/"amount":"19\.99"/, 'an amount that was ever a number is still sent as a string' );
    like( JSON::PP->new->encode($t), qr/"livemode":true/, 'a live charge is true' );
    my $g = $P->handoff_fields( order => 'S1', facts => { payment => 'pi_z' } );
    ok( !exists $g->{charge} && !exists $g->{fee} && !exists $g->{livemode}, 'a fact the provider did not give is left out' );
};

done_testing();
