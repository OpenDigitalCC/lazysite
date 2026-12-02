#!/usr/bin/perl
# n944 (OOM 0.48, the pay pack as released): THE EXTENSION MEETS pay.record AS OOM'S README SAYS IT ANSWERS.
#
#   * every refusal code the README lists (packs/pay/README.md, "Refusals") is MAPPED: a person's,
#     a configuration fault's, or not pay.record's. The table below is that README's list; a code
#     added there and not mapped here is a retry for ever, and this test fails on it
#   * a CONFIGURATION refusal (not-permitted, no-provider, provider-disabled, no-payment-method,
#     postings-mismatch ...) is flagged `config` on the first try, names the setting to fix, and is not
#     put on the retry schedule: it is tried again hourly, ONE call a try, for seven days. The operator
#     fixes the setting between tries and the next try records the payment and clears the flag; unfixed
#     it is given up after seven days (`config_gave_up`). postings-mismatch gives both values OOM gave
#   * pay.choices is read as the README shapes it, providers null with a reason included
#
# Sabotage: take `not-permitted` out of the table (the mapping subtest and its flagged one go red); make
# a config refusal answer `retry` (the one-call-an-hour subtest goes red); never clear the flag on a
# success (the fixed-setting subtest goes red).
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

subtest 'every code the README lists is mapped, and to what it is' => sub {
    for my $code ( sort keys %README ) {
        my $c = Lazysite::Payments::Oom::classify($code);
        is( $c->{kind}, $README{$code}, "$code is $README{$code}" );
        if ( $c->{kind} eq 'config' ) {
            ok( length( $c->{setting} // '' ) && length( $c->{fix} // '' ), "$code names its setting and what to change" );
        }
    }
    is( Lazysite::Payments::Oom::classify('a-code-from-the-future')->{kind}, 'retry', 'a code nobody has mapped is a retry' );
    for my $code ( sort keys %README ) {    # and through record(): a person's and a config's end at once, nothing else is retried
        local $Lazysite::Payments::Oom::CALLER = sub { return { ok => 0, kind => 'refused', code => $code } };
        my $r = Lazysite::Payments::Oom::record( '/x', 'b', {} );
        is( $r->{kind}, $README{$code} eq 'unavailable' ? 'retry' : $README{$code}, "record answers $code as its kind" );
    }
};

my %CONFIG = (
    'not-permitted'     => { set => sub { $_[0]->provider( readable => 0 ) },        setting => qr/payment\.provider/, fix => qr/read-only access to payment\.provider/ },
    'no-provider'       => { set => sub { $_[0]->provider( stripe => 0 ) },          setting => qr/\Apayments_provider_id\z/, fix => qr/not a Stripe payment provider/ },
    'provider-disabled' => { set => sub { $_[0]->provider( state => 'disabled' ) },  setting => qr/\Apayments_provider_id\z/, fix => qr/is disabled: enable it in Odoo/ },
    'no-payment-method' => { set => sub { $_[0]->provider( card => 0 ) },            setting => qr/\Apayments_provider_id\z/, fix => qr/no card payment method/ },
    'postings-mismatch' => { set => sub { $_[0]->provider( journal => 7 ) },         setting => qr/payments_journal_id and payments_payment_method_line_id/,
        fix => qr/journal_id: given 6, the provider's journal is 7/ },
);

subtest 'a configuration refusal is flagged at once, names its setting, and is never retried' => sub {
    for my $code ( sort keys %CONFIG ) {
        my $o = fresh();
        $CONFIG{$code}{set}->($o);
        my $s = pay_site(%CFG);
        my ($id) = paid($s);
        my $r = run( $s, $T0 + 10 );
        my $h = get( $s, $id )->{handoff};
        is_deeply( [ @$h{qw(state kind reason)} ], [ 'flagged', 'config', $code ], "$code: flagged as a configuration fault" );
        like( $h->{setting}, $CONFIG{$code}{setting}, "$code: the setting to fix is named" );
        like( $h->{message}, $CONFIG{$code}{fix}, "$code: the message says what to change" );
        is( records(), 1, "$code: sent once" );
        is( $h->{config_next}, $T0 + 10 + 3600, "$code: the next try is in an hour" );
        run( $s, $T0 + 10 + 3000 );
        run( $s, $T0 + 10 + 3599 );
        is( records(), 1, "$code: not tried before its time (no run of three calls)" );
        run( $s, $T0 + 10 + 3600 );
        is( records(), 2, "$code: one call at the hour" );
        $h = get( $s, $id )->{handoff};
        is_deeply( [ @$h{qw(state kind config_next)} ], [ 'flagged', 'config', $T0 + 10 + 7200 ], "$code: still flagged, the next in another hour" );
        ok( $h->{state} ne 'failed' && ( $h->{reason} // '' ) ne 'retries-exhausted', "$code: not on the retry schedule" );
    }
};

subtest 'the operator fixes the setting between tries and the next try records the payment' => sub {
    my %FIX = ( 'not-permitted' => [ readable => 1 ], 'no-provider' => [ stripe => 1 ], 'provider-disabled' => [ state => 'test' ],
        'no-payment-method' => [ card => 1 ], 'postings-mismatch' => [ journal => 6 ] );
    for my $code ( sort keys %CONFIG ) {
        my $o = fresh();
        $CONFIG{$code}{set}->($o);
        my $s = pay_site(%CFG);
        my ( $id, $pi ) = paid($s);
        run( $s, $T0 + 10 );
        is( get( $s, $id )->{handoff}{kind}, 'config', "$code: flagged" );
        run( $s, $T0 + 10 + 3600 );
        is( get( $s, $id )->{handoff}{kind}, 'config', "$code: the second try meets it again" );
        $o->provider( @{ $FIX{$code} } );    # the operator's fix, in Odoo
        run( $s, $T0 + 10 + 3600 + 100 );
        is( records(), 2, "$code: not before its hour" );
        run( $s, $T0 + 10 + 7200 );
        my $h = get( $s, $id )->{handoff};
        is( records(), 3, "$code: one call, which records" );
        is( $h->{state}, 'done', "$code: done" );
        ok( !grep( { exists $h->{$_} } qw(kind setting message config_next config_since reason) ), "$code: the flag is cleared" );
        is( scalar( () = $o->tx ), 1, "$code: one transaction in Odoo" );
        $o->post_process($pi);    # Odoo's cron
        run( $s, $T0 + 10 + 7200 + 900 );
        is( get( $s, $id )->{handoff}{posted}, 1, "$code: the posting is then read as any recorded payment's" );
        run( $s, $T0 + 30 * 86400 );
        is( records(), 4, "$code: and nothing more" );
    }
};

subtest 'a config refusal that is never fixed is given up after seven days, with a WARN' => sub {
    my $o = fresh();
    $o->provider( state => 'disabled' );
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    my $t = $T0 + 10;
    run( $s, $t );
    my $guard = 0;
    while ( defined( my $next = get( $s, $id )->{handoff}{config_next} ) ) {
        last if ++$guard > 400;
        run( $s, $next );
    }
    my $h = get( $s, $id )->{handoff};
    ok( $guard < 400, 'the trying ends' );
    is_deeply( [ @$h{qw(state kind config_gave_up)} ], [ 'flagged', 'config', 1 ], 'flagged, config, given up' );
    cmp_ok( records(), '>=', 168, 'hourly for the seven days (' . records() . ' calls)' );
    cmp_ok( records(), '<=', 170, '... and no more' );
    my $n = records();
    run( $s, $t + 30 * 86400 );
    is( records(), $n, 'and none after' );
};

subtest 'postings-mismatch names both values, the site\'s and the provider\'s' => sub {
    my $o = fresh();
    $o->provider( journal => 7, line => 12 );
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    run( $s, $T0 + 10 );
    my $m = get( $s, $id )->{handoff}{message};
    like( $m, qr/journal_id: given 6, the provider's journal is 7/, 'the journal: both numbers' );
    like( $m, qr/payment_method_line_id: given 11, the provider's method line is 12/, 'the method line: both numbers' );
};

subtest 'a person\'s refusal is still a person\'s, and not a configuration fault' => sub {
    my $o = fresh();
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    push @{ $o->order( 'S9' . sprintf( '%04d', $N ) )->{lines} }, { id => 2, product => 8, qty => 1, price => '5.00', tax => [1] };
    run( $s, $T0 + 10 );
    my $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state reason)} ], [ 'flagged', 'changed' ], 'changed: flagged for a person' );
    ok( !defined $h->{kind}, '... with no configuration kind' );
};

subtest 'pay.choices is read as the README shapes it' => sub {
    local $Lazysite::Payments::Oom::CALLER = sub {
        return { ok => 1, report => {
            journals => [ { id => 6, name => 'Stripe', type => 'bank' } ],
            method_lines => [ { id => 11, name => 'Stripe', journal_id => 6, payment_provider_id => 3 },
                { id => 12, name => 'Manual', journal_id => 7, payment_provider_id => JSON::PP::false() } ],
            providers => undef, providers_reason => "You are not allowed to access 'Payment Provider' (payment.provider) records." } };
    };
    my $r = Lazysite::Payments::Oom::choices( '/x', 'b' );
    ok( $r->{ok}, 'answered' );
    is_deeply( $r->{journals}, [ { id => 6, name => 'Stripe', type => 'bank' } ], 'journals { id, name, type }' );
    is_deeply( $r->{method_lines}, [ { id => 11, name => 'Stripe', journal_id => 6, payment_provider_id => 3 },
            { id => 12, name => 'Manual', journal_id => 7, payment_provider_id => undef } ], 'method_lines { id, name, journal_id, payment_provider_id }, a false provider is none' );
    ok( !defined $r->{providers}, 'providers is null when the login cannot read them' );
    like( $r->{providers_reason}, qr/payment\.provider/, '... and Odoo\'s refusal is given as providers_reason' );
    local $Lazysite::Payments::Oom::CALLER = sub {
        return { ok => 1, report => { journals => [], method_lines => [],
            providers => [ { id => 3, name => 'Stripe', code => 'stripe', state => 'test', journal_id => 6 } ] } };
    };
    $r = Lazysite::Payments::Oom::choices( '/x', 'b' );
    is_deeply( $r->{providers}, [ { id => 3, name => 'Stripe', code => 'stripe', state => 'test', journal_id => 6 } ], 'providers { id, name, code, state, journal_id }' );
    ok( !exists $r->{providers_reason}, 'no reason when they are read' );
};

done_testing();
