#!/usr/bin/perl
# SM1158 S2 / T8, T9 (the mapping): THE DELIVERY, NORMALISED. The provider module
# turns the event body into what the rest of the extension reads - { id,
# livemode, created, outcome, kind, attempt, session, payment, amount, currency }
# with no provider name in it - or refuses by name a body that lacks a field.
#
#   paid completed                          -> paid
#   completed, unpaid (a delayed method)    -> processing
#   async_payment_succeeded                 -> paid
#   async_payment_failed                    -> failed
#   expired                                 -> expired
#   any other type (a refund, a dispute)    -> ignored, with its own name as `kind`
#
# The attempt is the one this site made: named by the metadata and the
# client reference, which agree; one alone is enough; two that disagree, or one
# that is not an attempt id, name nothing (the endpoint records unknown-attempt).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeStripe qw(event_json);
use Lazysite::Payments::Provider ();

my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my $ATT = '0123456789abcdef' x 2;
sub ev { my ( $raw, $why ) = $P->parse_event( ref $_[0] ? encode_json( $_[0] ) : $_[0] ); return wantarray ? ( $raw, $why ) : $raw }

my $e = ev( event_json( attempt => $ATT, id => 'evt_paid1', created => 1_700_000_123 ) );
is_deeply( $e, { id => 'evt_paid1', livemode => 0, created => 1_700_000_123, outcome => 'paid', kind => 'checkout.session.completed',
        attempt => $ATT, session => 'cs_test_fake1', payment => 'pi_fake1', amount => 1999, currency => 'EUR' }, 'a paid completion, normalised' );

my %OUT = (
    'completed paid'   => [ { type => 'checkout.session.completed', payment_status => 'paid' }, 'paid' ],
    'completed unpaid' => [ { type => 'checkout.session.completed', payment_status => 'unpaid' }, 'processing' ],
    'completed none'   => [ { type => 'checkout.session.completed', payment_status => 'no_payment_required' }, 'ignored' ],
    'async succeeded'  => [ { type => 'checkout.session.async_payment_succeeded' }, 'paid' ],
    'async failed'     => [ { type => 'checkout.session.async_payment_failed' }, 'failed' ],
    'expired'          => [ { type => 'checkout.session.expired' }, 'expired' ],
);
for my $n ( sort keys %OUT ) {
    my ( $o, $want ) = @{ $OUT{$n} };
    my $got = ev( event_json( attempt => $ATT, %$o ) );
    is( $got->{outcome}, $want, "T9: $n -> $want" );
    is( $got->{attempt}, $ATT, '... for the attempt' );
}

# T8: any other type is ignored, carrying its own name; no attempt is read from it
# (ruling 332, 2026-11-30: charge.refunded is no longer here - it is recorded against
# the attempt, and t/unit/payments/91 holds it; a dispute is the unhandled refund-like type.)
for my $type (qw(charge.dispute.created payment_intent.succeeded customer.created checkout.session.something_new)) {
    my $got = ev( event_json( type => $type, attempt => $ATT ) );
    is( $got->{outcome}, 'ignored', "T8: $type is ignored" );
    is( $got->{kind}, $type, '... carrying its own name' );
    is( $got->{id}, 'evt_fake1', '... and its id, for the marker' );
    ok( !defined $got->{attempt}, '... and it names no attempt' );
}
is( ev( event_json( type => 'charge.dispute.created', livemode => 1 ) )->{livemode}, 1, 'livemode is carried on an ignored event' );
is( ev( event_json( livemode => 1, attempt => $ATT ) )->{livemode}, 1, 'livemode true is 1' );
is( ev( event_json( livemode => 0, attempt => $ATT ) )->{livemode}, 0, 'livemode false is 0' );

# the attempt: who names it
is( ev( event_json( no_attempt => 1 ) )->{attempt}, undef, 'T8: a session this site did not make names no attempt' );
{
    my $j = decode_json( event_json( attempt => $ATT ) );
    $j->{data}{object}{metadata}{lazysite_payment} = 'f' x 32;
    is( ev($j)->{attempt}, undef, 'the metadata and the reference disagree: none' );
    $j = decode_json( event_json( attempt => $ATT ) );
    delete $j->{data}{object}{metadata};
    is( ev($j)->{attempt}, $ATT, 'the reference alone names it' );
    $j = decode_json( event_json( attempt => $ATT ) );
    delete $j->{data}{object}{client_reference_id};
    is( ev($j)->{attempt}, $ATT, 'the metadata alone names it' );
    $j = decode_json( event_json( attempt => $ATT ) );
    @{ $j->{data}{object} }{qw(client_reference_id)} = ('../../etc/passwd');
    $j->{data}{object}{metadata}{lazysite_payment} = '../../etc/passwd';
    is( ev($j)->{attempt}, undef, 'a value that is not an attempt id names none (it can never steer a path)' );
}

# a field the extension needs and the body lacks is named
for my $f (qw(id type created livemode)) {
    my $j = decode_json( event_json( attempt => $ATT ) );
    delete $j->{$f};
    my ( $r, $why ) = ev($j);
    ok( !$r, "no $f: refused" );
    like( $why, qr/lacks '\Q$f\E'/, '... naming it' );
}
for my $f (qw(data payment_status)) {
    my $j = decode_json( event_json( attempt => $ATT ) );
    if ( $f eq 'data' ) { delete $j->{data} } else { delete $j->{data}{object}{payment_status} }
    my ( $r, $why ) = ev($j);
    ok( !$r, "no $f on a completion: refused" );
    like( $why, qr/lacks '(?:data\.object|payment_status)'/, '... naming it' );
}
{
    my $j = decode_json( event_json( type => 'checkout.session.expired', attempt => $ATT ) );
    delete $j->{data}{object}{id};
    my ( $r, $why ) = ev($j);
    ok( !$r, 'no session id: refused' );
    like( $why, qr/lacks the session's id/, '... naming it' );
}
for my $bad ( '', 'not json', '[]', '"x"', 'null', '{"id":"evt_1"}' ) {
    my ( $r, $why ) = ev($bad);
    ok( !$r, 'refused: ' . ( length $bad ? $bad : 'empty' ) );
    like( $why, qr/delivery/, '... saying so' );
}
{
    my $j = decode_json( event_json( attempt => $ATT ) );
    $j->{id} = '../evt';
    ok( !( ev($j) )[0], 'an event id that is not a plain id is refused (it names a marker file)' );
    $j->{id} = 'evt_x' . ( 'a' x 300 );
    ok( !( ev($j) )[0], 'and so is an overlong one' );
    $j = decode_json( event_json( attempt => $ATT ) );
    $j->{created} = 'yesterday';
    ok( !( ev($j) )[0], 'a created that is not a time' );
}
{
    my $j = decode_json( event_json( attempt => $ATT ) );
    $j->{data}{object}{amount_total} = 'lots';
    $j->{data}{object}{currency} = 'euro';
    my $r = ev($j);
    ok( !defined $r->{amount} && !defined $r->{currency}, 'an amount or currency that is not one is carried as none, never guessed' );
}

done_testing();
