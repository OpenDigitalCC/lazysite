#!/usr/bin/perl
# SM1480 decision 8, ruling 372 (item 3, plan steps B2 to B5): THE HAND-OFF CHECKS STOCK AGAIN AT PAID.
#
# Straight after pay.settle answers `recorded`, the hand-off runs boom 0.63's shop.confirm_paid through the binding
# payments_confirm_binding, as the service login for no person, with the order's NAME and its own token (no `paid`: the
# operation has none). A guest's basket, a signed-in customer's basket and an order Odoo's post-processing cron
# confirmed first are all checked. An order Odoo cannot fill is confirmed and FLAGGED, never cancelled and never refunded.
#
#   * enough stock: `confirmed`, `confirm: done`, the engine gives order (the NAME) and access_token, and no paid,
#     assign_to or notify unless the settings are set; nothing at WARN
#   * short of stock: `oversold`, the order is not cancelled, the attempt keeps the shortage, a WARN names the
#     order and the attempt, and the only calls are pay.settle and the confirm (no refund, no void)
#   * assign_to is sent only when set; an assign_to Odoo refuses is a `config` flag naming the setting and is not
#     retried at the five-minute schedule; notify is sent only when on
#   * the cron first: the order is `already` confirmed, is NOT confirmed again, is never cancelled, and its stock is
#     read as it stands; the hand-off is done and nothing is retried
#   * a signed-in customer's basket, and an attempt with no integer order id, are confirmed (the interim's skips are gone)
#   * not-permitted (service_only_allow) and no-service-credential are `config` flags naming their setting; not-a-basket
#     and not-yours are `person`; each once per attempt
#   * a lost answer is retried and pay.settle is not called a second time; a flag made before the answer was lost is
#     found again (`already_flagged`), not made twice
#   * a flag Odoo refused (`flagged` 0) shows on the Payments page with Odoo's words, the order stays confirmed and
#     the attempt is not failed
#   * a site on boom 0.62 keeps a shop.confirm binding: the integer id and `paid`, a signed-in customer's basket or no
#     id skipped, `no-person` a config flag, the cron-first order `not-draft`
#   * no binding set: no call, and nothing recorded
#   * a shop.confirm_paid binding a request could reach (public or authenticated mode, order or token mapped) is refused
#     before any call, and `lazysite check` says FAIL for it; with no Odoo service credential it says WARN
#   * a confirm binding the setting names that cannot be loaded (an unsafe one written by hand into the store, or none) is a
#     FAIL finding with the parse's reason
#   * the token is in no log line, call record or Payments page row
#
# Sabotage: make the step cancel or confirm again on `already` (the cron-first and the lost-answer subtests go red);
# drop confirm_paid_problem's guard from Oom::_send (the refusal subtest goes red), or from Check (the FAIL subtest does);
# leave `paid` out of the shop.confirm parameters (the boom 0.62 stock-short subtest goes red: Odoo cancels the order).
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
use OdooTest   qw(oom_or_skip);
use Lazysite::Payments::Actions  ();
use Lazysite::Payments::Check    ();
use Lazysite::Payments::Handoff  ();
use Lazysite::Payments::Oom      ();
use Lazysite::Payments::Record   ();
use Lazysite::Payments::Provider ();

BEGIN { oom_or_skip() }
use File::Path qw(make_path);
use Lazysite::Handlers ();

my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my %CFG = ( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
    payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record', payments_choices_binding => 'shop-choices',
    payments_confirm_binding => 'shop-confirm',
    payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );

my $T0 = 1_700_000_000;
my $N  = 0;
my $oom;

# The stand-in's Odoo and the operation its confirm binding runs: shop.confirm_paid, or confirm_op => 'shop.confirm' (boom 0.62).
sub fresh { $oom = FakeOomPay->new(@_); no warnings 'once'; $Lazysite::Payments::Oom::CALLER = $oom->caller_sub; $Lazysite::Payments::Oom::CONFIRM_OPERATION = $oom->confirm_op; return $oom }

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
sub asked { return scalar( () = $oom->calls_of('confirm') ) }

subtest 'enough stock: confirmed, done, and the engine gives the order\'s name and the token, no paid' => sub {
    fresh();
    my $s = pay_site(%CFG);
    my ( $id, $order ) = paid($s);
    my ( undef, $log ) = run( $s, $T0 + 10 );
    my $h = get( $s, $id )->{handoff};
    is( $h->{state}, 'done', 'the hand-off is done' );
    is( $h->{confirm}{state}, 'done', 'and the confirm step is done' ) or diag explain $h;
    is( $h->{confirm}{flagged}, 0, 'with nothing flagged' );
    is( $h->{confirm}{confirmed_now}, 1, 'this call confirmed the order' );
    is( roles(), 'record,confirm', 'pay.settle, then the confirm' );
    my ($c) = $oom->calls_of('confirm');
    is( $c->{engine}{order}, $order->{name}, 'the order is its name, not the integer id' );
    is( $c->{engine}{access_token}, $order->{token}, 'the order\'s token' );
    ok( !exists $c->{engine}{paid}, 'with no paid: the operation has none' );
    ok( !exists $c->{engine}{assign_to} && !exists $c->{engine}{notify}, 'and no assign_to or notify, which no setting asked for' );
    is( $c->{ctx}{mode}, 'scheduled', 'run as the scheduled binding' );
    is( $oom->order( $order->{name} )->{state}, 'sale', 'the order is confirmed' );
    unlike( $log, qr/oversold|flagged|WARN/, 'nothing at WARN' );
    run( $s, $T0 + 7200 );
    is( asked(), 1, 'and it is asked once' );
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
    is( roles(), 'record,confirm', 'and the only calls are pay.settle and the confirm: no refund, no void' );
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
    is( asked(), 1, 'and it is not tried again at the schedule' );
    ok( !$oom->order( $order->{name} )->{confirms}, 'the order is still a draft: nothing was done' );
};

subtest 'the cron first: the order is already confirmed, is not confirmed again or cancelled, and nothing is retried' => sub {
    fresh();
    $oom->cron_first(1);
    my $s = pay_site(%CFG);
    my ( $id, $order ) = paid($s);
    my ( undef, $log ) = run( $s, $T0 + 10 );
    my $h = get( $s, $id )->{handoff};
    is( $h->{state}, 'done', 'the hand-off is done' );
    is( $h->{confirm}{state}, 'already', 'the step is already' ) or diag explain $h;
    is( $h->{confirm}{confirmed_now}, 0, 'this call confirmed nothing' );
    my $o = $oom->order( $order->{name} );
    ok( !$o->{confirms}, 'the order was not confirmed again' );
    is( $o->{state}, 'sale', 'and it is not cancelled' );
    is( $o->{reads}, 1, 'its stock was read as it stands' );
    like( $log, qr/\[INFO\].*cron confirmed the order before.*attempt=\Q$id\E/, 'the log says the cron got there first' ) or diag $log;
    unlike( $log, qr/\[(?:WARN|ERROR)\]/, 'and does not warn: nothing is wrong' );
    run( $s, $T0 + 7200 );
    is( asked(), 1, 'the confirm is asked once' );

    # cron first and short: still flagged, still confirmed
    fresh();
    $oom->cron_first(1);
    $s = pay_site(%CFG);
    ( $id, $order ) = paid($s);
    $oom->short( $order->{name}, 7 => '3' );
    ( undef, $log ) = run( $s, $T0 + 10 );
    my $c = get( $s, $id )->{handoff}{confirm};
    is( $c->{state}, 'oversold', 'an order the cron confirmed that is short is oversold' ) or diag explain $c;
    is_deeply( [ @$c{qw(flagged confirmed_now)} ], [ 1, 0 ], 'flagged for staff, not confirmed by this call' );
    is( $oom->order( $order->{name} )->{state}, 'sale', 'and never cancelled' );
};

subtest 'a signed-in customer\'s basket and an attempt with no integer order id are confirmed' => sub {
    fresh();
    my $s = pay_site(%CFG);
    my ($id, $order) = paid( $s, actor => 'account:jo' );
    run( $s, $T0 + 10 );
    is( roles(), 'record,confirm', 'a signed-in customer: pay.settle and the confirm' );
    is( get( $s, $id )->{handoff}{confirm}{state}, 'done', 'confirmed' );
    is( $oom->order( $order->{name} )->{state}, 'sale', 'the order is confirmed' );

    fresh();
    $s = pay_site(%CFG);
    ( $id, $order ) = paid( $s, order_id => 0 );
    run( $s, $T0 + 10 );
    is( roles(), 'record,confirm', 'no order id: the name is enough' );
    is( get( $s, $id )->{handoff}{confirm}{state}, 'done', 'confirmed' );

    fresh();
    $s = pay_site( %CFG, payments_confirm_binding => undef );
    ($id) = paid($s);
    run( $s, $T0 + 10 );
    is( roles(), 'record', 'no binding: pay.settle only' );
    ok( !defined get( $s, $id )->{handoff}{confirm}, 'and no confirm is recorded' );
};

subtest 'a refusal is a config flag naming its setting, or a person\'s to settle, and is asked once' => sub {
    my %want = (
        'not-permitted'         => [ 'config', qr/service_only_allow/ ],
        'no-service-credential' => [ 'config', qr/odoo_service_login/ ],
        'not-a-basket'          => [ 'person', qr/cancelled or done/ ],
        'not-yours'             => [ 'person', qr/person to settle/ ],
    );
    for my $code ( sort keys %want ) {
        fresh();
        $oom->confirm_refuse($code);
        my $s = pay_site(%CFG);
        my ( $id, $order ) = paid($s);
        my ( undef, $log ) = run( $s, $T0 + 10 );
        my $h = get( $s, $id )->{handoff};
        is( $h->{state}, 'done', "$code: the payment is still done" );
        is_deeply( [ @{ $h->{confirm} }{qw(state kind reason)} ], [ 'flagged', $want{$code}[0], $code ], "$code: flagged as $want{$code}[0]" ) or diag explain $h;
        like( $h->{confirm}{message}, $want{$code}[1], "$code: the words say what to do" );
        run( $s, $T0 + 86400 );
        is( asked(), 1, "$code: asked once" );
        ok( !$oom->order( $order->{name} )->{confirms}, "$code: nothing was confirmed" );
    }
    fresh();
    $oom->confirm_refuse('not-permitted');
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    run( $s, $T0 + 10 );
    is( get( $s, $id )->{handoff}{confirm}{setting}, 'service_only_allow', 'not-permitted names service_only_allow' );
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
    is( asked(), 1, 'not before its time' );
    run( $s, $T0 + 10 + 300 );
    $h = get( $s, $id )->{handoff};
    is( $h->{confirm}{state}, 'done', 'then it is done' ) or diag explain $h;
    is( scalar( () = $oom->calls_of('record') ), 1, 'pay.settle was called once' );
    is( asked(), 2, 'and the confirm twice' );
};

subtest 'an answer lost after the write: the retry finds the order confirmed and the flag made, and makes neither again' => sub {
    fresh();
    $oom->lose_confirm( 1, 1 );
    my $s = pay_site(%CFG);
    my ( $id, $order ) = paid($s);
    $oom->short( $order->{name}, 7 => '2' );
    run( $s, $T0 + 10 );
    is( get( $s, $id )->{handoff}{confirm}{state}, 'retry', 'the answer was lost' );
    is( $oom->order( $order->{name} )->{confirms}, 1, 'though the order was confirmed' );
    run( $s, $T0 + 10 + 300 );
    my $c = get( $s, $id )->{handoff}{confirm};
    is( $c->{state}, 'oversold', 'the retry says oversold' ) or diag explain $c;
    is_deeply( [ @$c{qw(confirmed_now already_flagged flagged)} ], [ 0, 1, 1 ], 'found confirmed already, and the flag found already made' );
    is( $oom->order( $order->{name} )->{confirms}, 1, 'the order was not confirmed a second time' );
    is( $oom->order( $order->{name} )->{state}, 'sale', 'and not cancelled' );
    is( scalar( () = $oom->calls_of('record') ), 1, 'pay.settle was called once' );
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

subtest 'the Payments page row says already, and whether this call confirmed the order' => sub {
    fresh();
    $oom->cron_first(1);
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    run( $s, $T0 + 10 );
    my $v = Lazysite::Payments::Actions::_view( get( $s, $id ), $T0 + 20 );
    is( $v->{confirm}{state}, 'already', 'already' );
    is( $v->{confirm}{confirmed_now}, 0, 'and confirmed_now 0' );
};

# ---- a site on boom 0.62: a shop.confirm binding, the connection login, a guest's basket only -------------------------

subtest 'boom 0.62: shop.confirm gets the integer id and paid, and the guest-only limits hold' => sub {
    fresh( confirm_op => 'shop.confirm' );
    my $s = pay_site(%CFG);
    my ( $id, $order ) = paid($s);
    my ( undef, $log ) = run( $s, $T0 + 10 );
    is( get( $s, $id )->{handoff}{confirm}{state}, 'done', 'the confirm step is done' );
    my ($c) = $oom->calls_of('confirm');
    is( $c->{engine}{order}, $order->{id}, 'the order is the integer id' );
    ok( $c->{engine}{paid}, 'with paid' );
    unlike( $log, qr/WARN/, 'nothing at WARN' );

    fresh( confirm_op => 'shop.confirm' );
    $s = pay_site(%CFG);
    ( $id, $order ) = paid($s);
    $oom->short( $order->{name}, 7 => '2' );
    run( $s, $T0 + 10 );
    is( get( $s, $id )->{handoff}{confirm}{state}, 'oversold', 'short of stock: oversold' );
    is( $oom->order( $order->{name} )->{state}, 'sale', 'and not cancelled, since paid went with it' );

    fresh( confirm_op => 'shop.confirm' );
    $oom->cron_first(1);
    $s = pay_site(%CFG);
    ( $id, $order ) = paid($s);
    ( undef, $log ) = run( $s, $T0 + 10 );
    is( get( $s, $id )->{handoff}{confirm}{state}, 'not-draft', 'the cron first: not-draft' );
    like( $log, qr/\[WARN\].*Odoo's cron confirmed the order before.*attempt=\Q$id\E/, 'and WARNed' ) or diag $log;
    run( $s, $T0 + 7200 );
    is( asked(), 1, 'asked once' );

    fresh( confirm_op => 'shop.confirm' );
    $oom->confirm_needs_person(1);
    $s = pay_site(%CFG);
    ( $id, $order ) = paid($s);
    run( $s, $T0 + 10 );
    my $f = get( $s, $id )->{handoff}{confirm};
    is_deeply( [ @$f{qw(state kind setting)} ], [ 'flagged', 'config', 'payments_confirm_binding' ], 'no-person: flagged, config, naming the binding' ) or diag explain $f;
    run( $s, $T0 + 86400 );
    is( asked(), 1, 'asked once' );

    fresh( confirm_op => 'shop.confirm' );
    $s = pay_site(%CFG);
    ($id) = paid( $s, order_id => 0 );
    ( undef, $log ) = run( $s, $T0 + 10 );
    is( roles(), 'record', 'no order id: pay.settle only' );
    is_deeply( [ @{ get( $s, $id )->{handoff}{confirm} }{qw(state reason)} ], [ 'skipped', 'no-order-id' ], 'and the case is recorded' );
    like( $log, qr/no-order-id/, 'and named in the log' );

    fresh( confirm_op => 'shop.confirm' );
    $s = pay_site(%CFG);
    ($id) = paid( $s, actor => 'account:jo' );
    run( $s, $T0 + 10 );
    is( roles(), 'record', 'a signed-in customer: pay.settle only' );
    is_deeply( [ @{ get( $s, $id )->{handoff}{confirm} }{qw(state reason)} ], [ 'skipped', 'signed-in' ], 'and the case is recorded' );
};

# ---- the binding is the hand-off's alone (review): a request could name the order and its token otherwise ---------------

# A binding as Lazysite::Odoo::find_binding gives it (parsed: modes a hash), and a Lazysite::Odoo::call that records.
sub with_binding {
    my ( $b, $code ) = @_;
    my @sent;
    no warnings 'redefine';
    local $Lazysite::Payments::Oom::CALLER;
    require Lazysite::Odoo;
    local *Lazysite::Odoo::find_binding = sub { return ($b) };
    local *Lazysite::Odoo::call = sub {
        push @sent, [@_];
        return { ok => 1, result => { changes => [ { returned => { outcome => 'confirmed', confirmed_now => 1 } } ] } };
    };
    my $r = $code->();
    return ( $r, \@sent );
}
my %FIT = ( id => 'c', operation => 'shop.confirm_paid', modes => { scheduled => 1, public => 0, authenticated => 0 }, credential => 'connection',
    params => {}, fixed => {}, file_params => {}, visitor_param => '', address_param => '' );
my %SEND = ( order => 'S00042', access_token => 'tok' );

subtest 'Oom::confirm refuses a shop.confirm_paid binding a request could reach, and sends nothing' => sub {
    for my $case (
        [ 'public mode',            { modes  => { public => 1, scheduled => 1 } } ],
        [ 'authenticated mode',     { modes  => { authenticated => 1, scheduled => 1 } } ],
        [ 'a mapped order',         { params => { field => 'order' } } ],
        [ 'a fixed access_token',   { fixed  => { access_token => 'x' } } ],
        [ 'the session credential', { credential => 'session' } ],
        )
    {
        my ( $name, $bad ) = @$case;
        my ( $r, $sent ) = with_binding( { %FIT, %$bad }, sub { Lazysite::Payments::Oom::confirm( '/nowhere', 'c', {%SEND}, mode => 'scheduled' ) } );
        ok( !$r->{ok}, "$name: refused" ) or diag explain $r;
        is( $r->{kind}, 'config', "$name: as the site's set-up" );
        is( $r->{reason}, 'wrong-operation', "$name: wrong-operation, naming payments_confirm_binding" );
        is( scalar @$sent, 0, "$name: nothing was sent to Odoo" );
    }
    my ( $r, $sent ) = with_binding( {%FIT}, sub { Lazysite::Payments::Oom::confirm( '/nowhere', 'c', {%SEND}, mode => 'scheduled' ) } );
    ok( $r->{ok}, 'a fit binding goes through' ) or diag explain $r;
    is( scalar @$sent, 1, 'and is sent once' );
};

subtest 'lazysite check says FAIL for an unusable confirm binding and WARN for a missing service credential' => sub {
    fresh();
    my $s = pay_site( %CFG, payments_confirm_binding => 'c' );
    my $rows;
    {
        no warnings 'redefine';
        require Lazysite::Odoo;
        local *Lazysite::Odoo::find_binding = sub { return ( { %FIT, modes => { public => 1 } } ) };
        $rows = Lazysite::Payments::Check::run( $s->{d}, $s->{lz} );
    }
    my ($f) = grep { $_->{level} eq 'FAIL' && $_->{text} =~ /payments_confirm_binding \(c\) is unusable/ } @$rows;
    ok( $f, 'a binding a request could reach is a FAIL finding' ) or diag explain $rows;
    like( $f->{fix}, qr/scheduled mode only/, 'with the fix' ) if $f;

    {
        no warnings 'redefine';
        local *Lazysite::Odoo::find_binding = sub { return ( {%FIT} ) };
        $rows = Lazysite::Payments::Check::run( $s->{d}, $s->{lz} );
    }
    ok( !( grep { $_->{level} eq 'FAIL' && $_->{text} =~ /unusable/ } @$rows ), 'a fit binding is not' ) or diag explain $rows;
    my ($w) = grep { $_->{level} eq 'WARN' && $_->{text} =~ /payments_confirm_binding is set and the Odoo service credential is not/ } @$rows;
    ok( $w, 'with no Odoo service credential: a WARN' ) or diag explain $rows;
    like( $w->{text}, qr/service_only_allow/, 'naming service_only_allow' ) if $w;

    open my $fh, '>', "$s->{lz}/odoo.conf" or die $!;
    print {$fh} "odoo_service_login: shop-service\nodoo_service_key_file: /nowhere/key\n";
    close $fh;
    {
        no warnings 'redefine';
        local *Lazysite::Odoo::find_binding = sub { return ( {%FIT} ) };
        $rows = Lazysite::Payments::Check::run( $s->{d}, $s->{lz} );
    }
    ok( !( grep { $_->{text} =~ /payments_confirm_binding is set and the Odoo service credential is not/ } @$rows ), 'with the credential set: no WARN' ) or diag explain $rows;

    my $none = pay_site( %CFG, payments_confirm_binding => undef );
    $rows = Lazysite::Payments::Check::run( $none->{d}, $none->{lz} );
    ok( !( grep { $_->{text} =~ /payments_confirm_binding is set and the Odoo service credential is not|unusable/ } @$rows ), 'a site with no confirm binding: neither' ) or diag explain $rows;
};

subtest 'lazysite check says FAIL with its reason for a confirm binding in the store that cannot be loaded' => sub {
    fresh();
    my $s = pay_site( %CFG, payments_confirm_binding => 'c' );
    my $store = sub { my ($d, $modes) = @_; make_path("$d/lazysite/forms"); open my $o, '>', "$d/lazysite/forms/handlers.conf" or die $!; print {$o} "handlers:\n  - id: c\n    type: odoo\n    operation: shop.confirm_paid\n    modes: $modes\n    apply: immediate\n"; close $o };
    $store->( $s->{d}, 'scheduled' );
    my $rows = Lazysite::Payments::Check::run( $s->{d}, $s->{lz} );
    ok( !( grep { $_->{level} eq 'FAIL' && $_->{text} =~ /payments_confirm_binding/ } @$rows ), 'a fit binding in the store: no FAIL' ) or diag explain $rows;

    # a binding written by hand into the store with a mode a request can reach: the parse refuses it, so it cannot be loaded
    $store->( $s->{d}, 'public' );
    $rows = Lazysite::Payments::Check::run( $s->{d}, $s->{lz} );
    my ($f) = grep { $_->{level} eq 'FAIL' && $_->{text} =~ /payments_confirm_binding \(c\) is unusable: it cannot be loaded/ } @$rows;
    ok( $f, 'FAIL, naming the binding' ) or diag explain $rows;
    like( $f->{text}, qr/scheduled mode and no other/, 'and the reason the parse gave' ) if $f;

    # a binding the setting names that is not in the store at all
    my $gone = pay_site( %CFG, payments_confirm_binding => 'nothing-here' );
    $rows = Lazysite::Payments::Check::run( $gone->{d}, $gone->{lz} );
    ($f) = grep { $_->{level} eq 'FAIL' && $_->{text} =~ /payments_confirm_binding \(nothing-here\) is unusable: it cannot be loaded/ } @$rows;
    ok( $f, 'a binding that does not exist is a FAIL too' ) or diag explain $rows;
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
