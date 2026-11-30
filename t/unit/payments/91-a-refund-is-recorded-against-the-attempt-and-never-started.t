#!/usr/bin/perl
# SM1158 ruling 332 (item 2) / T8 as changed: THE PROVIDER'S REFUND EVENT IS
# RECORDED AGAINST THE ATTEMPT THAT HOLDS THE PAYMENT.
#
# A refund is started in Odoo; the provider says it happened, and the site shows
# the refund's state. The event names the payment, not the attempt, so the record
# finds the attempt by the payment's id.
#
#   * parsed: outcome `refunded`, the payment, the TOTAL refunded so far, and
#     `full` or `partial`; a missing field is named; it names no attempt itself
#   * applied to a paid attempt: `refund` { state, amount, event }, the state of
#     the attempt untouched (nothing leaves paid), one audit line, a final marker
#   * a later, larger total replaces it; an older (smaller) one that arrives late
#     is listed and changes nothing; the same event again is a duplicate
#   * an attempt that is not paid: out-of-order, nothing recorded
#   * a payment no attempt holds: unknown-attempt; in the other mode: mode-mismatch
#   * a failed change leaves the resend to be applied (SM1531's marker rules)
#   * a different currency is flagged `refund-mismatch`, still recorded
#   * NEVER starts a refund: no call to the provider is made
#
# Sabotage: answer `ignored` for charge.refunded in the parser (the parse and
# apply subtests go red); look the attempt up by the event's attempt field only
# (the apply subtest finds no attempt); let a smaller total replace a larger one
# (the order subtest).
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP   qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeStripe qw(event_json);
use Lazysite::Payments::Provider ();
use Lazysite::Payments::Record   ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my $lz = tempdir( CLEANUP => 1 ) . '/lazysite';
mkdir $lz;
my %NEW = ( provider => 'stripe', mode => 'test', amount => 1999, currency => 'eur', actor => 'visitor:0123456789abcdef' );

my $N = 0;
sub paid_attempt {
    my (%o) = @_;
    my $ord = sprintf 'SO%04d', ++$N;
    my ($rec) = Lazysite::Payments::Record::new_attempt( $lz, %NEW, order_ref => $ord );
    Lazysite::Payments::Record::opened( $lz, $rec->{id}, session => "cs_test_r$N", url => 'https://checkout.stripe.com/c/pay/r' );
    my $pi = $o{payment} // "pi_r$N";
    apply( ev( attempt => $rec->{id}, id => "evt_paid$N", session => "cs_test_r$N", payment => $pi ) ) unless $o{unpaid};
    return ( $rec->{id}, $pi );
}
sub ev    { my ( $e, $w ) = $P->parse_event( event_json(@_) ); die $w unless $e; return $e }
sub apply { return Lazysite::Payments::Record::apply_event( $lz, provider => 'stripe', mode => $_[1] // 'test', ev => $_[0], ip => '198.51.100.7' ) }
sub get   { my ($r) = Lazysite::Payments::Record::get( $lz, $_[0] ); return $r }
sub marker { open my $fh, '<', "$lz/payments/events/stripe/$_[0]" or return undef; local $/; return decode_json(<$fh>) }
sub audit_lines { open my $fh, '<', "$lz/logs/audit.log" or return (); return grep { / \| payment \| / } <$fh> }

subtest 'the delivery is parsed: the payment, the total refunded, full or partial' => sub {
    my $e = ev( type => 'charge.refunded', id => 'evt_p1', payment => 'pi_x1', amount => 1999, refunded => 500 );
    is( $e->{outcome}, 'refunded', 'outcome refunded' );
    is( $e->{payment}, 'pi_x1', 'the payment is named' );
    is( $e->{refunded}, 500, 'the total refunded so far' );
    is( $e->{refund_state}, 'partial', 'partial' );
    ok( !defined $e->{attempt}, 'and it names no attempt: the record finds it by the payment' );
    is( ev( type => 'charge.refunded', amount => 1999, refunded => 1999 )->{refund_state}, 'full', 'all of it is full' );
    my $raw = JSON::PP->new->canonical->decode( event_json( type => 'charge.refunded' ) );
    for my $f (qw(payment_intent amount amount_refunded currency)) {
        my $c = JSON::PP->new->canonical->decode( event_json( type => 'charge.refunded' ) );
        delete $c->{data}{object}{$f};
        my ( $x, $why ) = $P->parse_event( JSON::PP->new->encode($c) );
        ok( !$x && $why =~ /\Q$f\E/, "a delivery without $f is refused, naming it" );
    }
    ok( ref $raw eq 'HASH', 'sanity' );
};

subtest 'applied to the paid attempt that holds the payment' => sub {
    my ( $id, $pi ) = paid_attempt();
    my $n = () = audit_lines();
    my $r = apply( ev( type => 'charge.refunded', id => 'evt_r1', payment => $pi, refunded => 500 ) );
    is_deeply( [ @$r{qw(ok outcome attempt state)} ], [ 1, 'applied', $id, 'paid' ], 'applied, to the attempt, still paid' ) or diag explain $r;
    my $a = get($id);
    is( $a->{state}, 'paid', 'nothing leaves paid' );
    is_deeply( [ @{ $a->{refund} }{qw(state amount event)} ], [ 'partial', 500, 'evt_r1' ], 'the refund: state, amount, event id' );
    is( scalar( () = audit_lines() ), $n + 1, 'one audit line' );
    ok( !marker('evt_r1')->{pending}, 'the marker is final' );
    is( apply( ev( type => 'charge.refunded', id => 'evt_r1', payment => $pi, refunded => 500 ) )->{outcome}, 'duplicate', 'the same event again is a duplicate' );
    is( Lazysite::Payments::Record::page_code( $a, 0 ), 'paid', 'the page still says paid' );
};

subtest 'the total only grows: a larger one replaces, a late smaller one changes nothing' => sub {
    my ( $id, $pi ) = paid_attempt();
    apply( ev( type => 'charge.refunded', id => 'evt_o1', payment => $pi, refunded => 500 ) );
    my $r = apply( ev( type => 'charge.refunded', id => 'evt_o2', payment => $pi, refunded => 1999 ) );
    is( $r->{outcome}, 'applied', 'the whole of it' );
    is_deeply( [ @{ get($id)->{refund} }{qw(state amount event)} ], [ 'full', 1999, 'evt_o2' ], 'is now full' );
    $r = apply( ev( type => 'charge.refunded', id => 'evt_o3', payment => $pi, refunded => 700 ) );
    is( $r->{outcome}, 'no-change', 'an older, smaller total arriving late changes nothing' );
    is_deeply( [ @{ get($id)->{refund} }{qw(state amount event)} ], [ 'full', 1999, 'evt_o2' ], 'the refund stands' );
    is( scalar @{ get($id)->{events} }, 4, 'but the event is listed (paid and the three refunds)' );
};

subtest 'not paid, not ours, the other mode' => sub {
    my ( $id, $pi ) = paid_attempt( unpaid => 1 );
    Lazysite::Payments::Record::update( $lz, $id, sub { $_[0]{payment_id} = $pi; 1 } );
    my $r = apply( ev( type => 'charge.refunded', id => 'evt_n1', payment => $pi ) );
    is( $r->{outcome}, 'out-of-order', 'an attempt that is not paid records no refund' );
    ok( !get($id)->{refund}, 'nothing recorded' );
    is( apply( ev( type => 'charge.refunded', id => 'evt_n2', payment => 'pi_nobody' ) )->{outcome}, 'unknown-attempt', 'a payment no attempt holds' );
    my ( undef, $pi2 ) = paid_attempt();
    $r = apply( ev( type => 'charge.refunded', id => 'evt_n3', payment => $pi2, livemode => 1 ) );
    ok( !$r->{ok} && $r->{reason} eq 'mode-mismatch', 'an event of the other mode is refused' );
};

subtest 'a failed change leaves the resend to be applied' => sub {
    my ( $id, $pi ) = paid_attempt();
    my $e = ev( type => 'charge.refunded', id => 'evt_f1', payment => $pi, refunded => 300 );
    my $r;
    {
        no warnings 'redefine';
        local *Lazysite::Payments::Record::update = sub { return ( undef, 'cannot be written' ) };
        $r = apply($e);
    }
    ok( !$r->{ok} && $r->{reason} eq 'unavailable', 'unavailable, so the provider resends' );
    ok( !get($id)->{refund}, 'nothing recorded' );
    is( apply($e)->{outcome}, 'applied', 'the resend is applied' );
    is( get($id)->{refund}{amount}, 300, 'recorded' );
};

subtest 'a currency that is not the attempt\'s is flagged and still recorded' => sub {
    my ( $id, $pi ) = paid_attempt();
    my $r = apply( ev( type => 'charge.refunded', id => 'evt_c1', payment => $pi, currency => 'usd', refunded => 100 ) );
    is( $r->{outcome}, 'applied', 'recorded' );
    ok( ( grep { $_ eq 'refund-mismatch' } @{ get($id)->{flags} } ), 'flagged refund-mismatch' );
};

subtest 'a refund is never started: the provider is not called' => sub {
    my $called = 0;
    no warnings 'once';
    local $Lazysite::Payments::Stripe::TRANSPORT = sub { $called++; return { error => 'timeout' } };
    my ( undef, $pi ) = paid_attempt();
    apply( ev( type => 'charge.refunded', id => 'evt_s1', payment => $pi ) );
    is( $called, 0, 'no call went to the provider' );
    my $src = do { open my $fh, '<', "$FindBin::Bin/../../../extensions/payments/lib/Lazysite/Payments/Stripe.pm" or die; local $/; <$fh> };
    unlike( $src, qr{/v1/refunds}, 'and the provider module has no refund call' );
};

done_testing();
