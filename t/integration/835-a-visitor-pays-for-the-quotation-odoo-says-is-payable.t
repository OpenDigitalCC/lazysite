#!/usr/bin/perl
# SM1158 S5 / T11, T14, T15 as built on Odoo: THE START PAYS FOR THE ORDER ODOO
# SAYS IS PAYABLE, for the amount Odoo gives, on the version Odoo gives.
#
# `POST lazysite-pay.pl?start=1` with a payments_order_binding asks pay.payable (A1)
# through the site's binding - here the stand-in for OOM's operations that answers
# as pay-48 says (t/lib/FakeOomPay.pm) - and the fake Stripe. In-process; no Odoo,
# no network.
#
#   * T11: the amount, the currency and the order the provider is asked to charge are
#     A1's, whatever the request sends; the session's metadata and the attempt carry
#     the order and its version
#   * T14: a wrong token, a missing order, a token of another order: the SAME answer
#     (404 not-found), Stripe never called, no attempt - the token cannot be used to
#     probe which orders exist
#   * an order Odoo says is not payable (cancelled, already paid, expired, nothing to
#     pay, not a quotation): refused 409 not-payable, with the reason; Stripe not called
#   * the version: a request that carries the version it was shown is refused 409
#     `changed` (naming the new one) when Odoo's has moved; an open attempt is reused
#     only for the SAME version - a line changed with the total unchanged ends the old
#     session and makes a new attempt (T15)
#   * SM1158 (on demand): the webhook that records a payment as paid starts that attempt's
#     hand-off at once, in a process of its own; the answer to the provider does not wait
#     for Odoo; a hand-off that fails there is retried by the job, which stays the catch-up
#   * no postings, no handoff binding:
#     refused 503 naming the setting, before Odoo or
#     Stripe is asked; the fixed order and the binding together are a configuration fault
#   * Odoo not answering is a refusal and Stripe is not called; a currency this
#     extension does not convert is refused
#
# Sabotage: take the amount from the request; reuse an open attempt whatever its
# version; answer a wrong token differently from a missing order.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper                 ();
use FakeOomPay                 ();
use PayTest                    qw(pay_site hit visitor start webhook);
use Lazysite::Payments::Record ();

my %CFG = ( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
    payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record',
    payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );

my $oom = FakeOomPay->new;
{
    no warnings 'once';
    $Lazysite::Payments::Oom::CALLER = $oom->caller_sub;
}
sub creates { my ($s) = @_; return scalar grep { $_->{path} eq '/v1/checkout/sessions' } $s->{fake}->requests }
sub expires { my ($s) = @_; return scalar grep { $_->{path} =~ m{/expire\z} } $s->{fake}->requests }
sub attempts { my ($s) = @_; my ($all) = Lazysite::Payments::Record::all_attempts( $s->{lz} ); return sort { $a->{created} <=> $b->{created} || $a->{id} cmp $b->{id} } @$all }
my $N = 0;
sub order { my (%o) = @_; return $oom->add_order( sprintf( 'S%05d', ++$N ), %o ) }

subtest 'T11: what is charged is A1\'s, whatever the request sends' => sub {
    my $s = pay_site(%CFG);
    my $o = order( amount => '42.50', currency => 'EUR' );
    my ( $c, $t ) = visitor($s);
    my ( $st, $r ) = start( $s, $c, $t, body => { order => $o->{name}, access_token => $o->{token}, amount => 1, currency => 'USD', version => undef } );
    is( $st, 200, 'started' ) or diag explain $r;
    like( $r->{url}, qr{\Ahttps://checkout\.stripe\.com/}, 'the hosted page' );
    my $q = $s->{fake}->last_request;
    is( $q->{form}{'line_items[0][price_data][unit_amount]'}, 4250, 'the amount asked of the provider is Odoo\'s, in minor units' );
    is( $q->{form}{'line_items[0][price_data][currency]'}, 'eur', 'and its currency' );
    is( $q->{form}{'metadata[lazysite_order]'}, $o->{name}, 'the session\'s metadata names the order' );
    is( $q->{form}{'metadata[lazysite_version]'}, $oom->version_of($o), 'and its version' );
    my ($a) = attempts($s);
    is_deeply( [ @$a{qw(order_ref amount currency order_version state)} ], [ $o->{name}, 4250, 'EUR', $oom->version_of($o), 'open' ], 'the attempt carries the order and its version' );
    my ($call) = $oom->calls_of('payable');
    is_deeply( $call->{input}, { order => $o->{name}, access_token => $o->{token} }, 'A1 was given the order and the token, and nothing else of the request' );
    is( $call->{ctx}{mode}, 'public', 'as a public call' );
    my $j = order( amount => '500', currency => 'JPY' );
    my ( $c2, $t2 ) = visitor($s);
    start( $s, $c2, $t2, body => { order => $j->{name}, access_token => $j->{token} } );
    is( $s->{fake}->last_request->{form}{'line_items[0][price_data][unit_amount]'}, 500, 'a currency with no decimals: 500 is 500' );
};

subtest 'T14: a wrong token, a missing order, another order\'s token: one answer' => sub {
    my $s = pay_site(%CFG);
    my $o = order();
    my $p = order();
    my ( $c, $t ) = visitor($s);
    my @answers;
    for my $case ( [ 'a wrong token', { order => $o->{name}, access_token => 'nope' } ], [ 'no token', { order => $o->{name} } ],
        [ 'no such order', { order => 'S99999', access_token => $o->{token} } ], [ 'another order\'s token', { order => $o->{name}, access_token => $p->{token} } ],
        [ 'nothing named', {} ], [ 'an order that is not text', { order => [ $o->{name} ] } ] )
    {
        my ( $st, $r ) = start( $s, $c, $t, body => $case->[1] );
        push @answers, [ $st, $r->{kind}, $r->{error} ];
        is( $st, 404, "$case->[0]: 404" );
    }
    is( scalar( () = grep { $_->[2] ne $answers[0][2] } @answers ), 0, 'every refusal says the same words' );
    is( creates($s),                 0, 'Stripe was never called' );
    is( scalar( () = attempts($s) ), 0, 'and no attempt was made' );
};

subtest 'an order Odoo says is not payable is refused with the reason' => sub {
    my $s = pay_site(%CFG);
    my ( $c, $t ) = visitor($s);
    for my $case (
        [ cancelled => { state => 'cancel' } ], [ 'already-paid' => { paid => 1 } ], [ expired => { validity => 'expired' } ],
        [ 'nothing-to-pay' => { amount => '0.00' } ], [ 'not-a-quotation' => { state => 'sale' } ] )
    {
        my $o = order( %{ $case->[1] } );
        my ( $st, $r ) = start( $s, $c, $t, body => { order => $o->{name}, access_token => $o->{token} } );
        is_deeply( [ $st, $r->{kind}, $r->{reason} ], [ 409, 'not-payable', $case->[0] ], "$case->[0]: 409, named" );
    }
    is( creates($s), 0, 'Stripe was never called' );
};

subtest 'the version: a stale one is refused, and an open attempt is reused only for the same one' => sub {
    my $s = pay_site(%CFG);
    my $o = order();
    my ( $c, $t ) = visitor($s);
    my %who = ( order => $o->{name}, access_token => $o->{token} );
    my $v1  = $oom->version_of($o);
    my ( $st, $r1 ) = start( $s, $c, $t, body => { %who, version => $v1 } );
    is( $st, 200, 'a request that carries the version it was shown: started' );
    my ( undef, $r2 ) = start( $s, $c, $t, body => {%who} );
    is( $r2->{url}, $r1->{url}, 'the same version, the same amount: the same hosted page' );
    is( creates($s), 1,         'one session' );
    # a line changes; the total does not
    $o->{lines}[0]{qty}   = 2;
    $o->{lines}[0]{price} = '9.995';
    my $v2 = $oom->version_of($o);
    isnt( $v2, $v1, 'the version moved though the total did not' );
    my $q;
    ( $st, $q ) = start( $s, $c, $t, body => { %who, version => $v1 } );
    is_deeply( [ $st, $q->{kind}, $q->{version} ], [ 409, 'changed', $v2 ], 'the stale version is refused, naming the new one' );
    is( creates($s), 1, 'and nothing was created' );
    my ( undef, $r3 ) = start( $s, $c, $t, body => { %who, version => $v2 } );
    ok( $r3->{ok}, 'the version it is now: started' ) or diag explain $r3;
    isnt( $r3->{url}, $r1->{url}, 'a new hosted page: the open attempt was not reused for another version' );
    is( expires($s), 1, 'the old session was ended at the provider' );
    is( creates($s), 2, 'a second session' );
    my %by = map { $_->{order_version} => $_->{state} } attempts($s); # (made in one second: found by version, not by order)
    is_deeply( [ sort keys %by ], [ sort $v1, $v2 ], 'the attempts carry the version each was started on' );
    is_deeply( [ @by{ $v1, $v2 } ], [ 'expired', 'open' ], 'the old one is expired, the new one open' );
};

# SM1158: the hand-off on demand. The webhook's answer is sent while the hand-off is still waiting on Odoo
# (the stand-in holds the call until the test lets it go), then the attempt is `done` without any job run.
sub paid_attempt {
    my ( $s, $c, $t, %o ) = @_;
    my $ord = order();
    my ( $st, $r ) = start( $s, $c, $t, body => { order => $ord->{name}, access_token => $ord->{token} } );
    die "start: " . explain($r) unless $st == 200;
    my ($a) = grep { $_->{order_ref} eq $ord->{name} } attempts($s);
    return ( $a, $ord );
}
sub await {
    my ( $s, $id, $want ) = @_;
    my $rec;
    for ( 1 .. 200 ) {
        ($rec) = Lazysite::Payments::Record::get( $s->{lz}, $id );
        last if $rec && ( $rec->{handoff}{state} // '' ) eq $want;
        select( undef, undef, undef, 0.05 );
    }
    return $rec;
}

subtest 'SM1158: a paid webhook starts the hand-off at once; the answer does not wait; the job retries a failure' => sub {
    my $s = pay_site(%CFG);
    my ( $c, $t ) = visitor($s);
    require Lazysite::Payments::Handoff;

    # held on Odoo: the answer comes first
    my ( $a, $o ) = paid_attempt( $s, $c, $t );
    my $gate = "$s->{d}/hold-gate";
    $oom->hold_until($gate);
    my ( $st, $r ) = webhook( $s, event => { id => 'evt_od1', attempt => $a->{id}, session => $a->{session_id}, payment => 'pi_od1' } );
    is_deeply( [ $st, $r->{outcome} ], [ 200, 'applied' ], 'the signed paid delivery is answered 200' ) or diag explain $r;
    my ($mid) = Lazysite::Payments::Record::get( $s->{lz}, $a->{id} );
    is_deeply( [ @{ $mid->{handoff} }{qw(state attempts)} ], [ 'pending', 0 ], 'the answer was sent while Odoo had not yet been told: it did not wait' );
    open my $g, '>', $gate or die $!;
    close $g;
    my $done = await( $s, $a->{id}, 'done' );
    is( $done->{handoff}{state}, 'done', 'and the hand-off ran on its own, with no job run' ) or diag explain $done->{handoff};
    is( $done->{handoff}{attempts}, 1, 'in one try' );
    $oom->hold_until(undef);

    # Odoo refusing: the on-demand try fails, and the job's next turn is the retry
    my ( $b, $ob ) = paid_attempt( $s, $c, $t );
    $oom->fail( { ok => 0, kind => 'transport-failure' } );
    ( $st, $r ) = webhook( $s, event => { id => 'evt_od2', attempt => $b->{id}, session => $b->{session_id}, payment => 'pi_od2' } );
    is( $st, 200, 'Odoo failing does not change the answer to the provider' );
    my $failed = await( $s, $b->{id}, 'failed' );
    is( $failed->{handoff}{state}, 'failed', 'the on-demand hand-off failed' ) or diag explain $failed->{handoff};
    ok( $failed->{handoff}{next} > time, 'with a time for the retry' );
    my $early = Lazysite::Payments::Handoff::run( docroot => $s->{d}, now => time );
    is( $early->{detail}{due}, 0, 'the job does not take it before that time' );
    $oom->fail(undef);
    my $job = Lazysite::Payments::Handoff::run( docroot => $s->{d}, now => time + 400 );
    is( $job->{detail}{done}, 1, 'the job retries it when it is due' ) or diag explain $job;
    my ($after) = Lazysite::Payments::Record::get( $s->{lz}, $b->{id} );
    is( $after->{handoff}{state}, 'done', 'and it is done' );

   # one run at a time per attempt: the job and the webhook's process cannot both ask Odoo
    my ( $d, $od ) = paid_attempt( $s, $c, $t );
    my ($ev) = $s->{class}->parse_event( FakeStripe::event_json( attempt => $d->{id}, id => 'evt_od3', session => $d->{session_id}, payment => 'pi_od3' ) );
    Lazysite::Payments::Record::apply_event( $s->{lz}, provider => 'stripe', mode => 'test', ev => $ev ); # paid, no webhook: nothing started it
    my $lock = Lazysite::Payments::Record::handoff_lock( $s->{lz}, $d->{id} );
    ok( $lock, 'one run takes the attempt\'s hand-off lock' );
    is( Lazysite::Payments::Handoff::run_attempt( docroot => $s->{d}, attempt => $d->{id} )->{result}, 'busy', 'a second leaves the attempt to it' );
    is( Lazysite::Payments::Handoff::run( docroot => $s->{d} )->{detail}{done}, 0, 'and the job does too' );
    close $lock;
    is( Lazysite::Payments::Handoff::run_attempt( docroot => $s->{d}, attempt => $d->{id} )->{result}, 'done', 'with the lock free it runs' );
    is( Lazysite::Payments::Handoff::run_attempt( docroot => $s->{d}, attempt => $d->{id} )->{result}, 'skipped', 'and a done attempt is not run again' );
};

subtest 'no postings: refused naming the setting, before Odoo or Stripe is asked' => sub {
    for my $miss (qw(payments_provider_id payments_journal_id payments_payment_method_line_id payments_handoff_binding)) {
        my $s = pay_site( %CFG, $miss => undef );
        my $o = order();
        my ( $c, $t ) = visitor($s);
        my $n = () = $oom->calls_of('payable');
        my ( $st, $r ) = start( $s, $c, $t, body => { order => $o->{name}, access_token => $o->{token} } );
        is_deeply( [ $st, $r->{kind}, $r->{setting} ], [ 503, 'payments-config', $miss ], "$miss missing: 503, named" );
        like( $r->{error}, qr/\Q$miss\E/, '... in the sentence' );
        is( scalar( () = $oom->calls_of('payable') ), $n, '... Odoo was not asked' );
        is( creates($s), 0, '... and Stripe was not called' );
    }
    my $both = pay_site( %CFG, payments_order_reference => 'SO0042', payments_order_amount => 1999, payments_order_currency => 'EUR' );
    my ( $c,  $t ) = visitor($both);
    my ( $st, $r ) = start( $both, $c, $t );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'payments-config' ], 'a fixed order and an order binding together: a configuration fault' );
    like( $r->{error}, qr/set one/, '... saying so' );
};

subtest 'Odoo not answering, or an amount that cannot be paid, is refused and Stripe is not called' => sub {
    my $s = pay_site(%CFG);
    my $o = order();
    my ( $c, $t ) = visitor($s);
    $oom->fail( { ok => 0, kind => 'transport-failure', error => 'down' } );
    my ( $st, $r ) = start( $s, $c, $t, body => { order => $o->{name}, access_token => $o->{token} } );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'unavailable' ], 'Odoo down: 503 unavailable' );
    unlike( $r->{error}, qr/down|transport/, 'and what Odoo said is not repeated' );
    $oom->fail(undef);
    my $k = order( amount => '5.000', currency => 'KWD' );
    ( $st, $r ) = start( $s, $c, $t, body => { order => $k->{name}, access_token => $k->{token} } );
    is_deeply( [ $st, $r->{kind}, $r->{reason} ], [ 503, 'unavailable', 'amount' ], 'a currency that is not converted: refused' );
    local $Lazysite::Payments::Oom::CALLER = sub { return { ok => 1, report => { payable => JSON::PP::true(), amount => '1.00', currency => 'EUR' } } };
    ( $st, $r ) = start( $s, $c, $t, body => { order => $o->{name}, access_token => $o->{token} } );
    is_deeply( [ $st, $r->{kind}, $r->{reason} ], [ 503, 'unavailable', 'bad-answer' ], 'an answer without a version is refused by name' );
    is( creates($s), 0, 'Stripe was never called' );
};

subtest 'n962: the order\'s access token goes into the attempt, and into nothing a visitor or a record reads' => sub {
    my $s = pay_site(%CFG);
    my $o = order();
    my ( $c, $t ) = visitor($s);
    my ( $st, $r ) = start( $s, $c, $t, body => { order => $o->{name}, access_token => $o->{token} } );
    is( $st, 200, 'started' );
    my ($a) = attempts($s);
    is( $a->{access_token}, $o->{token}, 'the attempt holds the token Odoo accepted' );
    unlike( JSON::PP->new->canonical->encode($r), qr/\Q$o->{token}\E/, 'it is not in the answer to the visitor' );
    my ( $sst, $sr ) = hit( $s, qs => "status=$a->{id}" );
    unlike( JSON::PP->new->canonical->encode($sr), qr/\Q$o->{token}\E/, 'nor in the status route' );
    my ( $rows, $why ) = Lazysite::Payments::Record::read_calls( $s->{lz} );
    unlike( JSON::PP->new->canonical->encode($rows), qr/\Q$o->{token}\E/, 'nor in the call record' );
    ok( !grep( { index( JSON::PP->new->canonical->encode($_), $o->{token} ) >= 0 } $s->{fake}->requests ), 'nor was it sent to the provider' );

    # a second start reuses the open attempt, and it keeps its token
    start( $s, $c, $t, body => { order => $o->{name}, access_token => $o->{token} } );
    is( scalar( () = attempts($s) ), 1, 'reused' );

    # an attempt made before the token was kept is given it by the start that reuses it
    Lazysite::Payments::Record::update( $s->{lz}, $a->{id}, sub { delete $_[0]{access_token}; 1 } );
    start( $s, $c, $t, body => { order => $o->{name}, access_token => $o->{token} } );
    ($a) = attempts($s);
    is( $a->{access_token}, $o->{token}, 'the reusing start gives it the token Odoo has just accepted' );

    # a wrong token never reaches an attempt
    my $p = order();
    ( $st, $r ) = start( $s, $c, $t, body => { order => $p->{name}, access_token => 'tok-wrong' } );
    is( $st, 404, 'refused' );
    is( scalar( grep { ( $_->{order_ref} // '' ) eq $p->{name} } attempts($s) ), 0, 'and no attempt was made' );
};

subtest 'the status route shows a refund as what the provider said, never as a state' => sub {
    my $s = pay_site(%CFG);
    my $o = order();
    my ( $c, $t ) = visitor($s);
    start( $s, $c, $t, body => { order => $o->{name}, access_token => $o->{token} } );
    my ($a) = attempts($s);
    my ( $st, $r ) = hit( $s, qs => "status=$a->{id}" );
    is_deeply( [ @$r{qw(code refund)} ], [ 'processing', 'none' ], 'no refund' );
    Lazysite::Payments::Record::update( $s->{lz}, $a->{id}, sub { $_[0]{state} = 'paid'; $_[0]{refund} = { state => 'partial', amount => 500 }; 1 } );
    ( $st, $r ) = hit( $s, qs => "status=$a->{id}" );
    is_deeply( [ @$r{qw(code refund)} ], [ 'paid', 'partial' ], 'paid, partly refunded' );
    ( $st, $r ) = hit( $s, qs => 'status=' . ( 'f' x 32 ) );
    is_deeply( [ @$r{qw(code refund)} ], [ 'unknown', 'none' ], 'an unknown attempt: unknown, none' );
};

done_testing();
