#!/usr/bin/perl
# SM1480 decision 8, ruling 372 (item 3, plan steps B2 to B5): THE HAND-OFF CHECKS STOCK AGAIN AT PAID.
#
# Straight after pay.settle answers `recorded`, and while Odoo's post-processing cron has not yet confirmed the
# order, the hand-off runs shop.confirm with `paid` through the binding payments_confirm_binding, as the visitor
# login with the order's own id and token (the guest-only interim of ruling 372 item 3: a customer's basket and an
# order the cron already confirmed wait for boom). An order Odoo cannot fill is confirmed and FLAGGED, never
# cancelled and never refunded.
#
#   * enough stock: `confirmed`, `confirm: done`, the engine gives order (the integer id), access_token and paid,
#     and no assign_to or notify unless the settings are set; nothing at WARN
#   * short of stock: `oversold`, the order is not cancelled, the attempt keeps the shortage, a WARN names the
#     order and the attempt, and the only calls are pay.settle and shop.confirm (no refund, no void)
#   * assign_to is sent only when set; an assign_to Odoo refuses is a `config` flag naming the setting and is not
#     retried at the five-minute schedule; notify is sent only when on
#   * the cron first: `not-a-basket` is recorded `not-draft` and WARNed; the hand-off is still done and nothing is retried
#   * `no-person` is a `config` flag naming payments_confirm_binding, once per attempt
#   * a lost answer is retried and pay.settle is not called a second time
#   * a flag Odoo refused (`flagged` 0) shows on the Payments page with Odoo's words, the order stays confirmed and
#     the attempt is not failed
#   * no binding set, no order id, or a signed-in customer's basket: no call, and the reason is recorded
#   * the token is in no log line, call record or Payments page row
#
# Sabotage: leave `paid` out of the engine's parameters (the stock-short subtest goes red: Odoo cancels the order).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeStripe qw(event_json);
use FakeOomPay ();
use PayTest    qw(pay_site);
use Lazysite::Payments::Actions  ();
use Lazysite::Payments::Handoff  ();
use Lazysite::Payments::Oom      ();
use Lazysite::Payments::Record   ();
use Lazysite::Payments::Provider ();

my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my %CFG = ( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
    payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record', payments_choices_binding => 'shop-choices',
    payments_confirm_binding => 'shop-confirm',
    payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );

my $T0 = 1_700_000_000;
my $N  = 0;
my $oom;

sub fresh { $oom = FakeOomPay->new(@_); no warnings 'once'; $Lazysite::Payments::Oom::CALLER = $oom->caller_sub; return $oom }

# A paid attempt for a new order, as the webhook leaves it. %o: order_id => 0 leaves the id out; actor.
sub paid {
    my ( $s, %o ) = @_;
    my $n   = ++$N;
    my $ord = sprintf 'S7%04d', $n;
    my $order = $oom->add_order($ord);
    my ($rec) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => $ord, amount => 1999,
        currency => 'EUR', actor => $o{actor} // 'visitor:0123456789abcdef', now => $T0, version => $oom->version_of($order), access_token => $order->{token},
        ( ( $o{order_id} // 1 ) ? ( order_id => $order->{id} ) : () ) );
    Lazysite::Payments::Record::opened( $s->{lz}, $rec->{id}, session => "cs_test_c$n", url => 'https://checkout.stripe.com/c/pay/h', now => $T0 );
    my ( $e, $w ) = $P->parse_event( event_json( attempt => $rec->{id}, id => "evt_c$n", session => "cs_test_c$n", payment => "pi_c$n" ) );
    die $w unless $e;
    Lazysite::Payments::Record::apply_event( $s->{lz}, provider => 'stripe', mode => 'test', ev => $e, now => $T0 );
    return ( $rec->{id}, $order );
}
sub get { my ( $s, $id ) = @_; my ($r) = Lazysite::Payments::Record::get( $s->{lz}, $id ); return $r }
sub run {
    my ( $s, $now ) = @_;
    my $log = '';
    open my $fh, '>', \$log or die;
    my $r;
    {
        local *STDERR = $fh;
        local $ENV{LAZYSITE_LOG_LEVEL} = 'DEBUG';
        $r = Lazysite::Payments::Handoff::run( docroot => $s->{d}, now => $now );
    }
    return ( $r, $log );
}
sub roles { return join ',', map { $_->{role} } $oom->calls }

subtest 'enough stock: confirmed, done, and the engine gives the order\'s id, the token and paid' => sub {
    fresh();
    my $s = pay_site(%CFG);
    my ( $id, $order ) = paid($s);
    my ( undef, $log ) = run( $s, $T0 + 10 );
    my $h = get( $s, $id )->{handoff};
    is( $h->{state}, 'done', 'the hand-off is done' );
    is( $h->{confirm}{state}, 'done', 'and the confirm step is done' ) or diag explain $h;
    is( $h->{confirm}{flagged}, 0, 'with nothing flagged' );
    is( roles(), 'record,confirm', 'pay.settle, then shop.confirm' );
    my ($c) = $oom->calls_of('confirm');
    is( $c->{engine}{order}, $order->{id}, 'the order is the integer id, not the name' );
    is( $c->{engine}{access_token}, $order->{token}, 'the order\'s token' );
    ok( $c->{engine}{paid}, 'with paid' );
    ok( !exists $c->{engine}{assign_to} && !exists $c->{engine}{notify}, 'and no assign_to or notify, which no setting asked for' );
    is( $c->{ctx}{mode}, 'scheduled', 'run as the scheduled binding' );
    is( $oom->order( $order->{name} )->{state}, 'sale', 'the order is confirmed' );
    unlike( $log, qr/oversold|flagged|WARN/, 'nothing at WARN' );
    run( $s, $T0 + 7200 );
    is( scalar( () = $oom->calls_of('confirm') ), 1, 'and it is asked once' );
};

subtest 'short of stock: oversold, confirmed and flagged, never cancelled or refunded' => sub {
    fresh();
    my $s = pay_site(%CFG);
    my ( $id, $order ) = paid($s);
    $oom->short( $order->{name}, 7 => '2' );
    my ( undef, $log ) = run( $s, $T0 + 10 );
    my $a = get( $s, $id );
    is( $a->{handoff}{state}, 'done', 'the hand-off is done' );
    my $c = $a->{handoff}{confirm};
    is( $c->{state}, 'oversold', 'the step says oversold' );
    is( $c->{flagged}, 1, 'staff have an activity' );
    is_deeply( $c->{short}, [ { variant => 7, short => '2' } ], 'the attempt keeps the shortage' );
    is( $oom->order( $order->{name} )->{state}, 'sale', 'the order stays confirmed: it was not cancelled' );
    is( roles(), 'record,confirm', 'and the only calls are pay.settle and shop.confirm: no refund, no void' );
    like( $log, qr/\[WARN\].*oversold/, 'a WARN says oversold' );
    like( $log, qr/oversold.*order=\Q$order->{name}\E/, 'naming the order' );
    like( $log, qr/oversold.*attempt=\Q$id\E/, 'and the attempt' );
    unlike( $log, qr/\Q$order->{token}\E/, 'and not the token' );
};

subtest 'assign_to and notify are sent only when set; an assign_to Odoo refuses is a config flag and is not retried' => sub {
    fresh();
    my $s = pay_site( %CFG, payments_oversold_assign_to => 'stock.clerk', payments_confirm_notify => 'on' );
    my ( $id, $order ) = paid($s);
    run( $s, $T0 + 10 );
    my ($c) = $oom->calls_of('confirm');
    is( $c->{engine}{assign_to}, 'stock.clerk', 'assign_to is the setting' );
    ok( $c->{engine}{notify}, 'and notify is on' );
    is( get( $s, $id )->{handoff}{confirm}{notified}, 1, 'Odoo\'s mail is recorded as sent' );

    fresh();
    $s = pay_site( %CFG, payments_oversold_assign_to => 'nobody.here' );
    ( $id, $order ) = paid($s);
    $oom->assign_to_unknown(1);
    my ( undef, $log ) = run( $s, $T0 + 10 );
    my $h = get( $s, $id )->{handoff};
    is( $h->{state}, 'done', 'the payment is still done' );
    is( $h->{confirm}{state}, 'flagged', 'the confirm step is flagged' );
    is( $h->{confirm}{kind}, 'config', 'as a setting' );
    is( $h->{confirm}{setting}, 'payments_oversold_assign_to', 'naming it' );
    like( $log, qr/\[ERROR\].*payments_oversold_assign_to/, 'at ERROR' ) or diag $log;
    run( $s, $T0 + 3600 );
    run( $s, $T0 + 86400 );
    is( scalar( () = $oom->calls_of('confirm') ), 1, 'and it is not tried again at the schedule' );
    ok( !$oom->order( $order->{name} )->{confirms}, 'the order is still a draft: nothing was done' );
};

subtest 'the cron first: not-draft is recorded and WARNed, the hand-off is done and nothing is retried' => sub {
    fresh();
    $oom->cron_first(1);
    my $s = pay_site(%CFG);
    my ( $id, $order ) = paid($s);
    my ( undef, $log ) = run( $s, $T0 + 10 );
    my $h = get( $s, $id )->{handoff};
    is( $h->{state}, 'done', 'the hand-off is done' );
    is( $h->{confirm}{state}, 'not-draft', 'the step is not-draft' );
    like( $log, qr/\[WARN\].*Odoo's cron confirmed the order before.*attempt=\Q$id\E/, 'a WARN says the stock was not re-checked' ) or diag $log;
    run( $s, $T0 + 7200 );
    is( scalar( () = $oom->calls_of('confirm') ), 1, 'shop.confirm is asked once' );
};

subtest 'no-person is a config flag naming the binding, once per attempt' => sub {
    fresh();
    $oom->confirm_needs_person(1);
    my $s = pay_site(%CFG);
    my ( $id, $order ) = paid($s);
    my ( undef, $log ) = run( $s, $T0 + 10 );
    my $c = get( $s, $id )->{handoff}{confirm};
    is_deeply( [ @$c{qw(state kind setting)} ], [ 'flagged', 'config', 'payments_confirm_binding' ], 'flagged, config, naming the binding' ) or diag explain $c;
    run( $s, $T0 + 86400 );
    is( scalar( () = $oom->calls_of('confirm') ), 1, 'asked once' );
};

subtest 'a lost answer is retried, and pay.settle is not called a second time' => sub {
    fresh();
    $oom->lose_confirm(1);
    my $s = pay_site(%CFG);
    my ( $id, $order ) = paid($s);
    run( $s, $T0 + 10 );
    my $h = get( $s, $id )->{handoff};
    is( $h->{state}, 'done', 'done: Odoo has the payment' );
    is( $h->{confirm}{state}, 'retry', 'the confirm step waits to be tried again' );
    is( $h->{confirm}{next}, $T0 + 10 + 300, 'in five minutes' );
    run( $s, $T0 + 100 );
    is( scalar( () = $oom->calls_of('confirm') ), 1, 'not before its time' );
    run( $s, $T0 + 10 + 300 );
    $h = get( $s, $id )->{handoff};
    is( $h->{confirm}{state}, 'done', 'then it is done' ) or diag explain $h;
    is( scalar( () = $oom->calls_of('record') ), 1, 'pay.settle was called once' );
    is( scalar( () = $oom->calls_of('confirm') ), 2, 'and shop.confirm twice' );
};

subtest 'a flag Odoo refused shows with its words, and the order and the attempt stand' => sub {
    fresh();
    $oom->confirm_flag_refused(1);
    my $s = pay_site(%CFG);
    my ( $id, $order ) = paid($s);
    $oom->short( $order->{name}, 7 => '1' );
    run( $s, $T0 + 10 );
    my $a = get( $s, $id );
    is( $a->{handoff}{state}, 'done', 'the attempt is not failed' );
    is( $a->{handoff}{confirm}{flagged}, 0, 'flagged 0' );
    like( $a->{handoff}{confirm}{flag_note}, qr/To Do activity could not be made/, 'with Odoo\'s words' );
    is( $oom->order( $order->{name} )->{state}, 'sale', 'the order stays confirmed' );
    my $v = Lazysite::Payments::Actions::_view( $a, $T0 + 20 );
    is( $v->{confirm}{state}, 'oversold', 'the Payments page row says oversold' );
    is( $v->{confirm}{flagged}, 0, 'and that no activity was made' );
    like( $v->{confirm}{flag_note}, qr/could not be made/, 'with the words' );
};

subtest 'nothing to call: no binding, no order id, a signed-in customer' => sub {
    fresh();
    my $s = pay_site( %CFG, payments_confirm_binding => undef );
    my ($id) = paid($s);
    run( $s, $T0 + 10 );
    is( roles(), 'record', 'no binding: pay.settle only' );
    ok( !defined get( $s, $id )->{handoff}{confirm}, 'and no confirm is recorded' );

    fresh();
    $s = pay_site(%CFG);
    ($id) = paid( $s, order_id => 0 );
    my ( undef, $log ) = run( $s, $T0 + 10 );
    is( roles(), 'record', 'no order id: pay.settle only' );
    is_deeply( [ @{ get( $s, $id )->{handoff}{confirm} }{qw(state reason)} ], [ 'skipped', 'no-order-id' ], 'and the case is recorded' );
    like( $log, qr/no-order-id/, 'and named in the log' );

    fresh();
    $s = pay_site(%CFG);
    ($id) = paid( $s, actor => 'account:jo' );
    run( $s, $T0 + 10 );
    is( roles(), 'record', 'a signed-in customer: pay.settle only' );
    is_deeply( [ @{ get( $s, $id )->{handoff}{confirm} }{qw(state reason)} ], [ 'skipped', 'signed-in' ], 'and the case is recorded' );
};

subtest 'the token is in no log line, call record or Payments page row' => sub {
    fresh();
    my $s = pay_site(%CFG);
    my ( $id, $order ) = paid($s);
    $oom->short( $order->{name}, 7 => '2' );
    my ( undef, $log ) = run( $s, $T0 + 10 );
    my $tok = $order->{token};
    unlike( $log, qr/\Q$tok\E/, 'not in the log' );
    my ( $rows, undef ) = Lazysite::Payments::Record::read_calls( $s->{lz} );
    unlike( encode_json( $rows // [] ), qr/\Q$tok\E/, 'not in the call record' );
    unlike( encode_json( Lazysite::Payments::Actions::_view( get( $s, $id ), $T0 + 20 ) ), qr/\Q$tok\E/, 'not in the Payments page row' );
    unlike( encode_json( get( $s, $id )->{handoff} ), qr/\Q$tok\E/, 'nor in the hand-off record' );
};

done_testing();
