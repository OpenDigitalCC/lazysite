#!/usr/bin/perl
# SM1158 S6 / T22 as extended by SM1531: THE SWEEP OF ATTEMPTS LEFT OPEN ASKS THE
# PROVIDER, now that its session can be read.
#
# An attempt `open` past the time an event is expected is read from the provider
# by the hand-off job. What the provider says goes through the SAME apply the
# webhook uses (an event of its own, read_<attempt>_<state>), so the state table, the
# flags, the marker rules and the hand-off are the webhook's:
#
#   * paid at the provider: the attempt is `paid`, its hand-off pending, and the same
#     run hands it to Odoo - a paid event that was lost altogether is found
#   * expired / complete and unpaid: `expired` / `processing`
#   * still open at the provider, an answer that is not usable, the provider not
#     answering, a session in the other mode: left open and NAMED, as before
#   * a webhook arriving later for the same payment changes nothing and applies once
#   * the request path (the daily prune) never asks the provider
#   * an attempt younger than the wait is not asked about
#
# Sabotage: apply the read without the apply (state set directly: the later webhook
# subtest goes red on the audit count); ask for attempts of any age (the young
# subtest).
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
use Lazysite::Payments::Record   ();
use Lazysite::Payments::Provider ();

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';
my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my %CFG = ( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
    payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record',
    payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );
my $oom = FakeOomPay->new;
{
    no warnings 'once';
    $Lazysite::Payments::Oom::CALLER = $oom->caller_sub;
}
my $T0 = 1_700_000_000;
my $N  = 0;

sub open_attempt {
    my ($s) = @_;
    my $n   = ++$N;
    my $ord = sprintf 'S%05d', $n;
    my $o   = $oom->add_order($ord);
    my ($rec) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => $ord, amount => 1999, currency => 'EUR',
        actor => 'visitor:0123456789abcdef', now => $T0, version => $oom->version_of($o), access_token => $o->{token} );
    Lazysite::Payments::Record::opened( $s->{lz}, $rec->{id}, session => "cs_test_w$n", url => 'https://checkout.stripe.com/c/pay/w', now => $T0 );
    return ( $rec->{id}, "cs_test_w$n", $n );
}
sub get { my ( $s, $id ) = @_; my ($r) = Lazysite::Payments::Record::get( $s->{lz}, $id ); return $r }
sub run { my ( $s, $now ) = @_; return Lazysite::Payments::Handoff::run( docroot => $s->{d}, now => $now // $T0 + 7200 ) }
sub audit_lines { my ($s) = @_; open my $fh, '<', "$s->{lz}/logs/audit.log" or return (); return grep { / \| payment \| / } <$fh> }
sub sessions_read { my ($s) = @_; return scalar grep { $_->{path} =~ m{\A/v1/checkout/sessions/cs_} && $_->{method} eq 'GET' } $s->{fake}->requests }

subtest 'T22: paid at the provider, the notice lost: found, applied and handed on in one run' => sub {
    my $s = pay_site(%CFG);
    my ( $id, $cs, $n ) = open_attempt($s);
    $s->{fake}->session( $cs, status => 'complete', payment_status => 'paid', payment_intent => "pi_w$n", metadata => { lazysite_payment => $id } );
    my $r = run($s);
    ok( $r->{ok}, 'ok' ) or diag explain $r;
    my $a = get( $s, $id );
    is( $a->{state}, 'paid', 'the attempt is paid' );
    is( $a->{payment_id}, "pi_w$n", 'with the provider\'s payment id' );
    is( $r->{detail}{swept}, 1, 'one settled by the sweep' );
    is( $a->{handoff}{state}, 'done', 'and handed to Odoo in the same run' );
    is( scalar( () = $oom->tx ), 1, 'one transaction' );
    ok( ( grep { $_->{id} eq "read_${id}_paid" } @{ $a->{events} } ), 'the read is listed as an event of its own' );
    my $audits = () = audit_lines($s);
    # the webhook for the same payment arrives afterwards
    my ( $e ) = $P->parse_event( event_json( attempt => $id, id => 'evt_late', session => $cs, payment => "pi_w$n" ) );
    my $w = Lazysite::Payments::Record::apply_event( $s->{lz}, provider => 'stripe', mode => 'test', ev => $e );
    is( $w->{outcome}, 'no-change', 'the late webhook changes nothing' );
    is( scalar( () = audit_lines($s) ), $audits, 'and adds no state change to the trail' );
    run( $s, $T0 + 9000 );
    is( scalar( () = $oom->tx ), 1, 'nor is Odoo told twice' );
};

subtest 'expired, unpaid and still open' => sub {
    my $s = pay_site(%CFG);
    my ( $e1, $c1 ) = open_attempt($s);
    my ( $e2, $c2, $n2 ) = open_attempt($s);
    my ( $e3 ) = open_attempt($s);
    $s->{fake}->session( $c1, status => 'expired' );
    $s->{fake}->session( $c2, status => 'complete', payment_status => 'unpaid', payment_intent => "pi_w$n2" );
    my $r = run($s);
    is( get( $s, $e1 )->{state}, 'expired', 'expired at the provider: expired' );
    is( get( $s, $e2 )->{state}, 'processing', 'complete and unpaid: processing' );
    is( get( $s, $e3 )->{state}, 'open', 'still open at the provider: left open' );
    is( $r->{detail}{swept}, 2, 'two settled' );
};

subtest 'an answer that is not usable, no answer, the other mode: left open' => sub {
    my $s = pay_site(%CFG);
    my ( $i1, $c1 ) = open_attempt($s);
    $s->{fake}->session( $c1, status => 'weird' );
    run($s);
    is( get( $s, $i1 )->{state}, 'open', 'an unknown status: left open' );
    my ( $i2, $c2, $n2 ) = open_attempt($s);
    $s->{fake}->session( $c1, status => 'open' );
    $s->{fake}->session( $c2, status => 'complete', payment_status => 'paid', payment_intent => "pi_w$n2", livemode => JSON::PP::true() );
    run($s);
    is( get( $s, $i2 )->{state}, 'open', 'a live session for a test attempt is not applied' );
    $s->{fake}->fail('timeout');
    run($s);
    is( get( $s, $i2 )->{state}, 'open', 'the provider not answering: left open' );
    $s->{fake}->fail(undef);
    $s->{fake}->session( $c2, status => 'complete', payment_status => 'paid', payment_intent => "pi_w$n2" );
    run($s);
    is( get( $s, $i2 )->{state}, 'paid', 'and settled when it does' );
};

subtest 'only an attempt past the wait is asked about, and only the job asks' => sub {
    my $s = pay_site(%CFG);
    my ( $id, $cs ) = open_attempt($s);
    $s->{fake}->session( $cs, status => 'expired' );
    run( $s, $T0 + 600 );
    is( sessions_read($s), 0, 'an attempt ten minutes old is not read' );
    is( get( $s, $id )->{state}, 'open', 'and stays open' );
    my $named = Lazysite::Payments::Record::reconcile_open( $s->{lz}, now => $T0 + 7200 );
    is( $named, 1, 'the request path (no way to ask) names it' );
    is( sessions_read($s), 0, 'and does not call the provider' );
    run( $s, $T0 + 7200 );
    is( sessions_read($s), 1, 'the job asks, once' );
    is( get( $s, $id )->{state}, 'expired', 'and settles it' );
};

done_testing();
