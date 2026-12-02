#!/usr/bin/perl
# SM1158 S6 / T19, T20, T10: THE HAND-OFF TO ODOO, against a stand-in for OOM's
# pay.* operations that answers as pay-48 says (t/lib/FakeOomPay.pm) and the fake
# Stripe. Nothing reaches an Odoo or a network.
#
#   * a paid attempt is recorded: pay.record is called with EVERY field the spec
#     lists - the provider, the provider id and the postings from the site's
#     config, the order and its version, the amount as a decimal string, the
#     PaymentIntent as `payment_intent`, the charge, session, balance transaction,
#     fee, fee currency (as the provider gave it), net, paid_at, livemode
#   * idempotent: answered again after a lost answer, one transaction in Odoo
#   * a refusal of the transport or an unknown one is RETRIED, at 5 minutes, 15
#     minutes, an hour, then hourly, and is not tried before its time; after THREE
#     DAYS it is flagged `retries-exhausted`
#   * `changed` (a line changed after the payment), `conflict` and `amount-mismatch`
#     are FLAGGED FOR A PERSON with the reason and NEVER retried; so is an order
#     Odoo no longer takes (cancelled)
#   * no postings set: nothing is sent, the payment waits (and OOM itself refuses a
#     call with none as `usage`: there is no default)
#   * a fixed-order attempt (no Odoo order) is left alone
#
# Sabotage: retry a `changed` (the never-retried subtest goes red); send the amount
# from the attempt and not from the provider's read; default the postings in the
# extension (the no-postings subtest sends one).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeStripe qw(event_json);
use FakeOomPay ();
use PayTest    qw(pay_site);
use Lazysite::Payments::Handoff  ();
use Lazysite::Payments::Oom      ();
use Lazysite::Payments::Record   ();
use Lazysite::Payments::Provider ();

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';
my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my %CFG = ( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
    payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record', payments_choices_binding => 'shop-choices',
    payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );

my $oom = FakeOomPay->new;
{
    no warnings 'once';
    $Lazysite::Payments::Oom::CALLER = $oom->caller_sub;
}

my $N = 0;
my $T0 = 1_700_000_000;

# A site, and a paid attempt on an Odoo order, as the start and the webhook leave one.
sub paid {
    my ( $s, %o ) = @_;
    my $n   = ++$N;
    my $ord = $o{order} // sprintf 'S%05d', $n;
    my $order = $oom->add_order( $ord, %{ $o{odoo} || {} } );
    my ($rec) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => $ord, amount => 1999,
        currency => 'EUR', actor => 'visitor:0123456789abcdef', now => $T0, ( exists $o{version} ? ( $o{version} ? ( version => $o{version} ) : () ) : ( version => $oom->version_of($order) ) ),
        ( $o{no_token} ? () : ( access_token => $order->{token} ) ) );
    Lazysite::Payments::Record::opened( $s->{lz}, $rec->{id}, session => "cs_test_h$n", url => 'https://checkout.stripe.com/c/pay/h', now => $T0 );
    my $pi = "pi_h$n";
    my ( $e, $w ) = $P->parse_event( event_json( attempt => $rec->{id}, id => "evt_h$n", session => "cs_test_h$n", payment => $pi ) );
    die $w unless $e;
    Lazysite::Payments::Record::apply_event( $s->{lz}, provider => 'stripe', mode => 'test', ev => $e, now => $T0 );
    return ( $rec->{id}, $ord, $pi );
}
sub get { my ( $s, $id ) = @_; my ($r) = Lazysite::Payments::Record::get( $s->{lz}, $id ); return $r }
sub run { my ( $s, $now ) = @_; return Lazysite::Payments::Handoff::run( docroot => $s->{d}, now => $now // $T0 + 10 ) }
sub records { return scalar $oom->calls_of('record') }

subtest 'T19: a paid attempt is recorded with every field the spec lists' => sub {
    my $s = pay_site(%CFG);
    $s->{fake}->tweak( sub { my ( $k, $a ) = @_; return $a } );
    my ( $id, $ord, $pi ) = paid($s);
    my $r = run($s);
    ok( $r->{ok}, 'the run is ok' ) or diag explain $r;
    is( $r->{detail}{done}, 1, 'one handed over' );
    is( records(), 1, 'pay.record was called once' );
    my $e = ( $oom->calls_of('record') )[0]{engine};
    is_deeply( $e->{postings}, { journal_id => 6, payment_method_line_id => 11 }, 'the postings are the site\'s config' );
    is( $e->{provider_id}, 3, 'the provider id is the site\'s config' );
    is( $e->{provider}, 'stripe', 'provider' );
    is( $e->{order}, $ord, 'the order' );
    is( $e->{version}, $oom->version_of( $oom->order($ord) ), 'the version the attempt was started on' );
    is( $e->{amount}, '19.99', 'the amount, a decimal string' );
    is( $e->{currency}, 'EUR', 'the currency' );
    is( $e->{payment_intent}, $pi, 'the PaymentIntent id is payment_intent' );
    like( $e->{charge}, qr/\Ach_fake/, 'the charge' );
    like( $e->{checkout_session}, qr/\Acs_test_h/, 'the session' );
    like( $e->{balance_transaction}, qr/\Atxn_fake/, 'the balance transaction' );
    is_deeply( [ @$e{qw(fee fee_currency net)} ], [ '0.88', 'EUR', '19.11' ], 'fee, its currency and net, as decimals' );
    is( $e->{paid_at}, '2023-11-14T22:13:20Z', 'when the charge succeeded, ISO 8601 UTC' );
    ok( JSON::PP::is_bool( $e->{livemode} ) && !$e->{livemode}, 'livemode, a JSON boolean' );
    my $wire = JSON::PP->new->canonical->encode($e);
    like( $wire, qr/"amount":"19\.99"/, 'on the wire the amount is a string' );
    like( $wire, qr/"fee":"0\.88".*"livemode":false.*"net":"19\.11"/s, 'the fee and net are strings, livemode false' );
    is( ( grep { $_->{path} =~ m{/payment_intents/} } $s->{fake}->requests ) ? 1 : 0, 1, 'the facts were read from the provider, not the webhook body' );
    is( get( $s, $id )->{handoff}{state}, 'done', 'the hand-off is done' );
    is( scalar( () = $oom->tx ), 1, 'one transaction in Odoo' );
    run($s);
    is( records(), 1, 'a done hand-off is not sent again' );
};

subtest 'idempotent: a lost answer is asked again and Odoo holds one transaction' => sub {
    my $s = pay_site(%CFG);
    my ( $id ) = paid($s);
    my $before = () = $oom->tx;
    run($s);
    Lazysite::Payments::Record::handoff_update( $s->{lz}, $id, sub { { state => 'pending', attempts => 0 } } );
    my $r = run($s);
    is( $r->{detail}{done}, 1, 'recorded again' );
    is( scalar( () = $oom->tx ), $before + 1, 'still one transaction for it' );
    is( get( $s, $id )->{handoff}{repeat}, 1, 'the answer says it already had it' );
};

subtest 'a failure is retried at 5 minutes, 15 minutes, an hour, then hourly' => sub {
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    $oom->fail( { ok => 0, kind => 'transport-failure', error => 'down' } );
    my $n = records();
    my $t = $T0 + 10;
    run( $s, $t );
    my $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state attempts last next)} ], [ 'failed', 1, 'transport-failure', $t + 300 ], 'failed, tried once, the next try in 5 minutes' );
    run( $s, $t + 100 );
    is( records(), $n + 1, 'not tried before its time' );
    run( $s, $t + 300 );
    is( get( $s, $id )->{handoff}{next}, $t + 300 + 900, 'then 15 minutes' );
    run( $s, $t + 300 + 900 );
    is( get( $s, $id )->{handoff}{next}, $t + 300 + 900 + 3600, 'then an hour' );
    run( $s, $t + 300 + 900 + 3600 );
    is( get( $s, $id )->{handoff}{next}, $t + 300 + 900 + 3600 + 3600, 'then hourly' );
    $oom->fail(undef);
    run( $s, $t + 300 + 900 + 7200 );
    is( get( $s, $id )->{handoff}{state}, 'done', 'and done when Odoo answers' );
};

subtest 'after three days it is flagged for a person' => sub {
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    $oom->fail( { ok => 0, kind => 'transport-failure', error => 'down' } );
    run( $s, $T0 + 10 );
    Lazysite::Payments::Record::handoff_update( $s->{lz}, $id, sub { { %{ $_[0] }, next => 0 } } );
    my $n = records();
    run( $s, $T0 + 3 * 86400 + 60 );
    my $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state reason last)} ], [ 'flagged', 'retries-exhausted', 'transport-failure' ], 'flagged, with the last reason' );
    is( records(), $n + 1, 'that was the last try' );
    run( $s, $T0 + 4 * 86400 );
    is( records(), $n + 1, 'a flagged hand-off is not tried again' );
    $oom->fail(undef);
};

subtest 'changed, conflict, amount-mismatch and a cancelled order: flagged, never retried' => sub {
    my $s = pay_site(%CFG);
    # changed: a line is changed after the payment
    my ( $a1, $o1 ) = paid($s);
    push @{ $oom->order($o1)->{lines} }, { id => 2, product => 8, qty => 1, price => '5.00', tax => [1] };
    my $n = records();
    run($s);
    is( get( $s, $a1 )->{handoff}{state}, 'flagged', 'changed: flagged' );
    is( get( $s, $a1 )->{handoff}{reason}, 'changed', '... with the reason' );
    run( $s, $T0 + 86400 );
    is( records(), $n + 1, '... and never tried again' );
    # amount-mismatch: the provider took another amount than the order's
    my ( $a2 ) = paid($s);
    $s->{fake}->tweak( sub { my ( $k, $a ) = @_; $a->{amount} = 2099 if $k eq 'retrieve'; return $a } );
    run( $s, $T0 + 20 );
    is_deeply( [ @{ get( $s, $a2 )->{handoff} }{qw(state reason)} ], [ 'flagged', 'amount-mismatch' ], 'amount-mismatch: flagged' );
    $s->{fake}->tweak(undef);
    # conflict: Odoo holds that payment for another amount
    my ( $a3, $o3, $pi3 ) = paid($s);
    push @{ $oom->{tx} }, { id => 900, provider => 'stripe', payment_intent => $pi3, order => $o3, amount => '5.00', currency => 'EUR' };
    run( $s, $T0 + 30 );
    is_deeply( [ @{ get( $s, $a3 )->{handoff} }{qw(state reason)} ], [ 'flagged', 'conflict' ], 'conflict: flagged' );
    # cancelled
    my ( $a4, $o4 ) = paid($s);
    $oom->order($o4)->{state} = 'cancel';
    run( $s, $T0 + 40 );
    is_deeply( [ @{ get( $s, $a4 )->{handoff} }{qw(state reason)} ], [ 'flagged', 'cancelled' ], 'an order Odoo no longer takes: flagged with its reason' );
    is( get( $s, $a1 )->{handoff}{attempts}, 1, 'each was sent once' );
};

subtest 'no postings: nothing is sent, and there is no default' => sub {
    my $s = pay_site( %CFG, payments_journal_id => undef );
    my ($id) = paid($s);
    my $n = records();
    run($s);
    is( records(), $n, 'pay.record was not called' );
    is_deeply( [ @{ get( $s, $id )->{handoff} }{qw(state last)} ], [ 'failed', 'no-payments_journal_id' ], 'the payment waits, naming the missing setting' );
    my $none = pay_site( %CFG, payments_handoff_binding => undef );
    my ($id2) = paid($none);
    run($none);
    is( get( $none, $id2 )->{handoff}{last}, 'no-handoff-binding', 'no hand-off binding: it waits' );
    # OOM refuses a call with no postings as usage, and a malformed call is never retried
    my $r = Lazysite::Payments::Oom::record( $s->{d}, 'shop-record', { provider => 'stripe', provider_id => 3, order => 'S1', version => 'v1:' . ( '0' x 64 ),
            amount => '1.00', currency => 'EUR', payment_intent => 'pi_x' }, mode => 'scheduled' );
    is_deeply( [ @$r{qw(ok kind)} ], [ 0, 'person' ], 'the stand-in refuses postings missing as usage, and that is not retried' );
    is( ( $oom->calls_of('record') )[-1]{engine}{postings}, undef, 'the stand-in saw no postings' );
};

subtest 'T20: the fee in another currency is passed as the provider gave it' => sub {
    my $s = pay_site(%CFG);
    $s->{fake}->tweak( sub { my ( $k, $a ) = @_; if ( $k eq 'retrieve' ) { $a->{latest_charge}{balance_transaction}{currency} = 'sek'; $a->{latest_charge}{balance_transaction}{fee} = 950; $a->{latest_charge}{balance_transaction}{net} = 20000 } return $a } );
    my ( $id ) = paid($s);
    run($s);
    my $e = ( $oom->calls_of('record') )[-1]{engine};
    is_deeply( [ @$e{qw(fee fee_currency net currency)} ], [ '9.50', 'SEK', '200.00', 'EUR' ], 'fee_currency SEK, the charge in EUR' );
    is( get( $s, $id )->{handoff}{state}, 'done', 'done' );
};

subtest 'a fixed-order attempt has no Odoo order and is left alone' => sub {
    my $s = pay_site(%CFG);
    my ( $id ) = paid( $s, version => 0 );
    my $n = records();
    run($s);
    is( records(), $n, 'no call' );
    is( get( $s, $id )->{handoff}{state}, 'pending', 'still pending, as before S5' );
};

subtest 'the answers are read by name: a refusal that is not one of the three is a retry' => sub {
    for my $case (
        [ { ok => 0, kind => 'refused', code => 'changed' },         'person', 'changed' ],
        [ { ok => 0, kind => 'refused', code => 'conflict' },        'person', 'conflict' ],
        [ { ok => 0, kind => 'refused', code => 'amount-mismatch' }, 'person', 'amount-mismatch' ],
        [ { ok => 0, kind => 'refused', code => 'usage' },           'person', 'usage' ],
        [ { ok => 0, kind => 'refused', code => 'idem-mismatch' },   'retry',  'idem-mismatch' ],
        [ { ok => 0, kind => 'applied' },                            undef,    undef ],
        [ { ok => 0, kind => 'transport-failure' },                  'retry',  'transport-failure' ],
        [ { ok => 0, kind => 'invalid' },                            'retry',  'invalid' ],
        )
    {
        local $Lazysite::Payments::Oom::CALLER = sub { return $case->[0] };
        my $r = Lazysite::Payments::Oom::record( '/x', 'b', {} );
        if ( defined $case->[1] ) { is_deeply( [ @$r{qw(ok kind reason)} ], [ 0, @$case[ 1, 2 ] ], "$case->[0]{kind} " . ( $case->[0]{code} // '' ) ) }
        else { ok( $r->{ok}, 'an answer that says Odoo has it already is recorded' ) }
    }
};

subtest 'refused/usage is flagged for a person and never retried (pay-48: a retry will not change it)' => sub {
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    $oom->fail( { ok => 0, kind => 'refused', code => 'usage', error => 'amount' } );
    my $n = records();
    run($s);
    is_deeply( [ @{ get( $s, $id )->{handoff} }{qw(state reason)} ], [ 'flagged', 'usage' ], 'flagged, with the reason' );
    run( $s, $T0 + 86400 );
    run( $s, $T0 + 3 * 86400 );
    is( scalar( () = $oom->calls_of('record') ), $n + 1, 'sent once, and not again at any later time' );
    $oom->fail(undef);
};

subtest 'a retry after a success answers recorded, and recorded is done' => sub {
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    $oom->fail( { ok => 1, recorded => { transaction => 5 } } );    # OOM's answer to a call it already holds (no `repeat`, no `applied`)
    my $r = run($s);
    is( $r->{detail}{done}, 1, 'handed over' );
    is_deeply( [ @{ get( $s, $id )->{handoff} }{qw(state answered)} ], [ 'done', 'recorded' ], 'done, and the answer was recorded' );
    $oom->fail(undef);
    my $n = records();
    run( $s, $T0 + 86400 );
    is( records(), $n, 'a done hand-off is not sent again' );
};

done_testing();
