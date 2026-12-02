#!/usr/bin/perl
# n944 (OOM 0.48, the pay pack as released): pay.record's `post_processed`.
#
#   * recorded and not yet posted is `done` with `posted` 0, and is asked again by calling pay.record
#     with the same PaymentIntent (OOM answers `recorded` with the current value) at 15 minutes, then
#     hourly, until Odoo's cron has posted it (`posted` 1) or a day has gone by (`post_gave_up`)
#   * a poll Odoo does not answer leaves the hand-off done; an answer that says nothing concludes nothing
#
# Sabotage: never write `posted` (the first subtest goes red); never stop asking (the second goes red).
use strict;
use warnings;
use Test::More;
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

my $T0 = 1_700_000_000;
my $N  = 0;
my $oom;

sub fresh { $oom = FakeOomPay->new; no warnings 'once'; $Lazysite::Payments::Oom::CALLER = $oom->caller_sub; return $oom }

sub paid {
    my ($s) = @_;
    my $n   = ++$N;
    my $ord = sprintf 'S9%04d', $n;
    my $order = $oom->add_order($ord);
    my ($rec) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => $ord, amount => 1999,
        currency => 'EUR', actor => 'visitor:0123456789abcdef', now => $T0, version => $oom->version_of($order), access_token => $order->{token} );
    Lazysite::Payments::Record::opened( $s->{lz}, $rec->{id}, session => "cs_test_p$n", url => 'https://checkout.stripe.com/c/pay/h', now => $T0 );
    my ( $e, $w ) = $P->parse_event( event_json( attempt => $rec->{id}, id => "evt_p$n", session => "cs_test_p$n", payment => "pi_p$n" ) );
    die $w unless $e;
    Lazysite::Payments::Record::apply_event( $s->{lz}, provider => 'stripe', mode => 'test', ev => $e, now => $T0 );
    return ( $rec->{id}, "pi_p$n" );
}
sub get { my ( $s, $id ) = @_; my ($r) = Lazysite::Payments::Record::get( $s->{lz}, $id ); return $r }
sub run { my ( $s, $now ) = @_; return Lazysite::Payments::Handoff::run( docroot => $s->{d}, now => $now ) }
sub records { return scalar $oom->calls_of('record') }

# The refusal block of OOM's README (packs/pay/README.md, "Refusals"), every code, and the kind it must be.
my %README = (
    'not-applicable' => 'config', 'no-service-credential' => 'config', 'no-person' => 'config', 'not-found' => 'person',
    'not-permitted' => 'config', 'no-provider' => 'config', 'provider-disabled' => 'config', 'no-payment-method' => 'config',
    'conflict' => 'person', 'changed' => 'person', 'amount-mismatch' => 'person',
    'cancelled' => 'person', 'already-paid' => 'person', 'not-a-quotation' => 'person', 'expired' => 'person', 'nothing-to-pay' => 'person',
    'postings-mismatch' => 'config', 'no-website' => 'unavailable', 'usage' => 'person',
);

subtest 'post_processed: recorded is done at once, and Odoo\'s posting is asked after' => sub {
    my $o = fresh();
    my $s = pay_site(%CFG);
    my ( $id, $pi ) = paid($s);
    my $t = $T0 + 10;
    run( $s, $t );
    my $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state posted post_next)} ], [ 'done', 0, $t + 900 ], 'done, not posted, asked again in 15 minutes' );
    run( $s, $t + 100 );
    is( records(), 1, 'not asked before its time' );
    run( $s, $t + 900 );
    $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state posted post_next)} ], [ 'done', 0, $t + 900 + 3600 ], 'asked: still not posted, next in an hour' );
    is( records(), 2, 'a second call, the same PaymentIntent' );
    is( scalar( () = $o->tx ), 1, 'and one transaction in Odoo' );
    $o->post_process($pi);
    run( $s, $t + 900 + 3600 );
    $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state posted)} ], [ 'done', 1 ], 'Odoo posted it: posted 1' );
    ok( !defined $h->{post_next}, '... and it is not asked again' );
    run( $s, $t + 7 * 86400 );
    is( records(), 3, 'no further call' );
};

subtest 'post_processed: a payment Odoo never posts is asked for a day and then named' => sub {
    my $o = fresh();
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    my $t = $T0 + 10;
    run( $s, $t );
    my $guard = 0;
    while ( defined( my $next = get( $s, $id )->{handoff}{post_next} ) ) {
        last if ++$guard > 40;
        run( $s, $next );
    }
    my $h = get( $s, $id )->{handoff};
    ok( $guard < 40, 'the asking ends' );
    is_deeply( [ @$h{qw(state posted post_gave_up)} ], [ 'done', 0, 1 ], 'done, never posted, given up' );
    ok( records() <= 27, 'a bounded number of calls (' . records() . ')' );
    my $n = records();
    run( $s, $t + 5 * 86400 );
    is( records(), $n, 'and none after' );
};

subtest 'post_processed: Odoo not answering a poll leaves the hand-off done' => sub {
    my $o = fresh();
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    my $t = $T0 + 10;
    run( $s, $t );
    $o->fail( { ok => 0, kind => 'transport-failure', error => 'down' } );
    run( $s, $t + 900 );
    my $h = get( $s, $id )->{handoff};
    is( $h->{state}, 'done', 'still done' );
    is( $h->{post_next}, $t + 900 + 3600, 'asked again later' );
    $o->fail(undef);
};

subtest 'an answer that says nothing of the posting concludes nothing' => sub {
    fresh();
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    $oom->fail( { ok => 1, recorded => { transaction => 5 } } );
    run( $s, $T0 + 10 );
    my $h = get( $s, $id )->{handoff};
    is( $h->{state}, 'done', 'done' );
    ok( !exists $h->{posted} && !exists $h->{post_next}, 'no posted, nothing to ask' );
    $oom->fail(undef);
};

done_testing();
