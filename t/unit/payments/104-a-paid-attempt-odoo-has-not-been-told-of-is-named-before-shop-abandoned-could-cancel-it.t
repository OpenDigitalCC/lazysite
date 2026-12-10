#!/usr/bin/perl
# SM1480 decision 7, ruling 372 (item 1, plan step A4): THE GUARD BEFORE shop.abandoned.
#
# Odoo's shop.abandoned cancels a quotation untouched for 30 days that carries no payment. A paid attempt that
# is still `flagged` (or failed, or pending) has no payment in Odoo, because pay.settle never made it. Such an
# order would be cancelled with money taken. Five days before that (25 days after the payment), the hand-off
# job's log names the attempts it could happen to, by attempt and never by the token. Nothing is stopped.
#
#   * a flagged paid attempt older than 25 days is counted, and one younger is not
#   * a paid attempt whose hand-off is done is not counted, however old
#   * the WARN is logged by the job's run, names the attempts, and holds no access token
#
# Sabotage: count a done attempt too (the second subtest goes red).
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

my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my %CFG = ( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
    payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record', payments_choices_binding => 'shop-choices',
    payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );

my $T0 = 1_700_000_000;
my $DAY = 86400;
my $N   = 0;
my $oom = FakeOomPay->new;
{ no warnings 'once'; $Lazysite::Payments::Oom::CALLER = $oom->caller_sub }

sub paid {
    my ($s) = @_;
    my $n   = ++$N;
    my $ord = sprintf 'S8%04d', $n;
    my $order = $oom->add_order($ord);
    my ($rec) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => $ord, amount => 1999,
        currency => 'EUR', actor => 'visitor:0123456789abcdef', now => $T0, version => $oom->version_of($order), access_token => $order->{token} );
    Lazysite::Payments::Record::opened( $s->{lz}, $rec->{id}, session => "cs_test_g$n", url => 'https://checkout.stripe.com/c/pay/h', now => $T0 );
    my ( $e, $w ) = $P->parse_event( event_json( attempt => $rec->{id}, id => "evt_g$n", session => "cs_test_g$n", payment => "pi_g$n" ) );
    die $w unless $e;
    Lazysite::Payments::Record::apply_event( $s->{lz}, provider => 'stripe', mode => 'test', ev => $e, now => $T0 );
    return ( $rec->{id}, $order->{token} );
}
sub get { my ( $s, $id ) = @_; my ($r) = Lazysite::Payments::Record::get( $s->{lz}, $id ); return $r }
sub run {
    my ( $s, $now ) = @_;
    my $log = '';
    open my $fh, '>', \$log or die;
    my $r;
    {
        local *STDERR = $fh;
        local $ENV{LAZYSITE_LOG_LEVEL} = 'WARN';
        $r = Lazysite::Payments::Handoff::run( docroot => $s->{d}, now => $now );
    }
    return ( $r, $log );
}
sub all { my ($s) = @_; my ($a) = Lazysite::Payments::Record::all_attempts( $s->{lz} ); return $a }

subtest 'a flagged paid attempt over 25 days old is counted, a younger one and a done one are not' => sub {
    my $s = pay_site(%CFG);
    my ( $flag, $tok ) = paid($s);
    $oom->fail( { ok => 0, kind => 'refused', code => 'changed', error => 'the order changed' } );
    run( $s, $T0 + 10 );
    $oom->fail(undef);
    is( get( $s, $flag )->{handoff}{state}, 'flagged', 'a person-flagged hand-off' );
    my ($ok) = paid($s);
    run( $s, $T0 + 20 );
    is( get( $s, $ok )->{handoff}{state}, 'done', 'and another done' );
    is_deeply( [ map { $_->{id} } Lazysite::Payments::Handoff::abandon_risk( all($s), $T0 + 24 * $DAY ) ], [], 'at 24 days: none' );
    is_deeply( [ map { $_->{id} } Lazysite::Payments::Handoff::abandon_risk( all($s), $T0 + 26 * $DAY ) ], [$flag], 'at 26 days: the flagged one, and not the done one' );
};

subtest 'the job\'s run logs the WARN by attempt, with no token' => sub {
    my $s = pay_site(%CFG);
    my ( $flag, $tok ) = paid($s);
    $oom->fail( { ok => 0, kind => 'refused', code => 'changed', error => 'the order changed' } );
    my ( undef, $log0 ) = run( $s, $T0 + 10 );
    $oom->fail(undef);
    unlike( $log0, qr/shop\.abandoned may cancel/, 'a young attempt: no such line' );
    my ( $r, $log ) = run( $s, $T0 + 26 * $DAY );
    ok( $r->{ok}, 'the job ran' );
    like( $log, qr/shop\.abandoned may cancel its order within five days.*count=1/, 'the WARN, with the count' ) or diag $log;
    like( $log, qr/\Q$flag\E/, 'naming the attempt' );
    unlike( $log, qr/\Q$tok\E/, 'and never the token' );
};

done_testing();
