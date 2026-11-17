#!/usr/bin/perl
# SM1158 S2 / T11, T16, T20: THE CLIENT, against the fake Stripe (no network).
# Create a hosted payment, end one, retrieve a payment with its fees. What is
# sent: the amount and currency the CALLER gave (never anything else), the
# attempt id as the provider's reference and the call's idempotency key, the key
# as a bearer. What comes back is read for the fields needed and refused by name
# when one is missing or disagrees; a redirect is never followed; a timeout, an
# error and an oversized answer are each refused and named; the hosted page's
# host is the one the module declares; the gate (Lazysite::Egress) asks who the
# caller IS; and no answer or error carries the key or the provider's own text.
#
# Sabotage: drop the Idempotency-Key; accept any host in redirect_ok; follow
# nothing -> take out the redirect refusal; drop the amount cross-check; take the
# Egress gate out of _call; repeat the provider's error message.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeStripe;
use Lazysite::Payments::Provider ();

my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my $KEY = 'sk_test_ClientKeyMaterial7';
my $ATT = 'ab' x 16;
my $fake = FakeStripe->new;
no warnings "once";
local $Lazysite::Payments::Stripe::TRANSPORT = $fake->transport;

my %GOOD = ( invoke_mode => 'public', mode => 'test', secret => $KEY, attempt => $ATT, order_ref => 'ORDER-7', amount => 1999, currency => 'EUR',
    success_url => 'https://shop.example/payment?payment=' . $ATT, cancel_url => 'https://shop.example/payment?payment=' . $ATT . '&cancelled=1' );

subtest 'create: what is sent' => sub {
    my $r = $P->create_session(%GOOD);
    ok( $r->{ok}, 'created' ) or diag explain $r;
    is( $r->{session}, 'cs_test_fake1', 'the session id' );
    like( $r->{url}, qr{\Ahttps://checkout\.stripe\.com/}, 'the hosted page' );
    is( $r->{amount}, 1999, 'the amount as the provider holds it' );
    is( $r->{currency}, 'EUR', 'the currency' );
    my $q = $fake->last_request;
    is( $q->{method}, 'POST', 'a POST' );
    is( $q->{path}, '/v1/checkout/sessions', 'to the sessions endpoint' );
    like( $q->{url}, qr{\Ahttps://api\.stripe\.com/}, 'on the one declared host' );
    is( $q->{headers}{Authorization}, "Bearer $KEY", 'the key as a bearer' );
    is( $q->{headers}{'Idempotency-Key'}, $ATT, 'the attempt id is the idempotency key' );
    is( $q->{form}{client_reference_id}, $ATT, 'and the reference' );
    is( $q->{form}{'metadata[lazysite_payment]'}, $ATT, 'and the metadata' );
    is( $q->{form}{mode}, 'payment', 'one payment' );
    is( $q->{form}{'line_items[0][price_data][unit_amount]'}, 1999, 'the amount the CALLER gave' );
    is( $q->{form}{'line_items[0][price_data][currency]'}, 'eur', 'lower-case currency' );
    is( $q->{form}{'line_items[0][quantity]'}, 1, 'one line' );
    is( $q->{form}{success_url}, $GOOD{success_url}, 'the return page' );
    is( $q->{form}{cancel_url}, $GOOD{cancel_url}, 'the cancel page' );
    # T11: an `amount` the request carried is not a parameter of this call
    my %extra = ( %GOOD, request_amount => 1, price => 1, amount_total => 1 );
    $P->create_session(%extra);
    is( $fake->last_request->{form}{'line_items[0][price_data][unit_amount]'}, 1999, 'T11: extra arguments are not sent' );
    ok( !exists $fake->last_request->{form}{request_amount} && !exists $fake->last_request->{form}{price}, '... nor named in the form' );
    unlike( join( '', map { encode_json($_->{form}) } $fake->requests ), qr/\Q$KEY\E/, 'the key is in the header only, never in the form' );
};

subtest 'create: bad input is refused before anything is sent' => sub {
    my $n = scalar $fake->requests;
    for my $bad (
        [ amount => 0 ], [ amount => -5 ], [ amount => '19.99' ], [ amount => '' ], [ amount => 'x' ], [ amount => 1_000_000_000_0 ],
        [ currency => 'EURO' ], [ currency => '' ], [ attempt => '' ], [ order_ref => undef ], [ success_url => '' ],
    ) {
        my $r = $P->create_session( %GOOD, @$bad );
        ok( !$r->{ok}, "refused: $bad->[0] = " . ( $bad->[1] // 'undef' ) );
    }
    is( scalar $fake->requests, $n, 'and nothing was sent' );
};

subtest 'the key must be this mode\'s, checked at the call' => sub {
    my $n = scalar $fake->requests;
    for my $bad ( [ mode => 'live' ], [ secret => 'sk_live_wrongMode1', mode => 'test' ], [ secret => 'whsec_notAKey' ], [ secret => undef ], [ mode => 'staging' ] ) {
        my $r = $P->create_session( %GOOD, @$bad );
        ok( !$r->{ok}, 'refused: ' . join( ' ', map { $_ // 'undef' } @$bad ) );
        unlike( $r->{error}, qr/sk_live_wrongMode1|\Q$KEY\E/, '... without repeating a key' );
    }
    is( scalar $fake->requests, $n, 'and nothing was sent' );
    my $live = $P->create_session( %GOOD, mode => 'live', secret => 'rk_live_RestrictedKey1' );
    ok( $live->{ok}, 'a restricted live key runs in live mode' );
};

subtest 'the gate asks who the caller IS' => sub {
    my $n = scalar $fake->requests;
    for my $m ( undef, '', 'authenticated', 'admin' ) {
        my $r = $P->create_session( %GOOD, invoke_mode => $m );
        ok( !$r->{ok}, 'refused for mode ' . ( $m // 'undef' ) );
        is( $r->{kind}, 'egress', '... by the gate' );
    }
    is( scalar $fake->requests, $n, 'nothing was sent' );
    ok( $P->create_session( %GOOD, invoke_mode => 'scheduled' )->{ok}, 'scheduled is a mode the provider permits' );
};

subtest 'create: an answer is refused by name when a field is missing or disagrees' => sub {
    for my $f (qw(id url amount_total currency)) {
        $fake->tweak( sub { my ( $k, $a ) = @_; delete $a->{$f} if $k eq 'create'; $a } );
        my $r = $P->create_session(%GOOD);
        ok( !$r->{ok}, "no $f" );
        is( $r->{kind}, 'provider-answer', '... a provider-answer refusal' );
        like( $r->{error}, qr/lacks '\Q$f\E'/, "... naming $f" );
    }
    $fake->tweak( sub { my ( $k, $a ) = @_; $a->{amount_total} = 1 if $k eq 'create'; $a } );
    like( $P->create_session(%GOOD)->{error}, qr/another amount or currency/, 'a different amount than asked is refused' );
    $fake->tweak( sub { my ( $k, $a ) = @_; $a->{currency} = 'usd' if $k eq 'create'; $a } );
    like( $P->create_session(%GOOD)->{error}, qr/another amount or currency/, 'a different currency too' );
    $fake->tweak(undef);
};

subtest 'T16: a hosted page on another host is refused, and redirect_ok is exact' => sub {
    for my $u (
        'https://evil.example/pay', 'http://checkout.stripe.com/c/pay/x', 'https://checkout.stripe.com.evil.example/x',
        'https://evil.example#@checkout.stripe.com/x', 'https://checkout.stripe.com@evil.example/x', 'https://evil.example/@checkout.stripe.com/',
        'https://checkout.stripe.com:8443/x', '//checkout.stripe.com/x', 'javascript:alert(1)', 'https://api.stripe.com/x',
        "https://checkout.stripe.com/x\r\nSet-Cookie: a=b", 'https://checkout.stripe.com/x y', 'ftp://checkout.stripe.com/', '', undef,
        'https://checkout.stripe.co/x', 'https://xcheckout.stripe.com/x', 'https://checkout.stripe.com\\@evil.example/',
    ) {
        ok( !$P->redirect_ok($u), 'not ok: ' . ( $u // 'undef' ) =~ s/\r\n/\\r\\n/r );
    }
    ok( $P->redirect_ok('https://checkout.stripe.com/c/pay/cs_test_x#frag'), 'the declared host with a path and fragment is ok' );
    ok( $P->redirect_ok('https://CHECKOUT.stripe.com/c/pay/cs_x'), 'host case does not matter' );
    ok( $P->redirect_ok('https://checkout.stripe.com'), 'the bare host' );
    $fake->tweak( sub { my ( $k, $a ) = @_; $a->{url} = 'https://evil.example/pay' if $k eq 'create'; $a } );
    my $r = $P->create_session(%GOOD);
    ok( !$r->{ok}, 'the provider answering another host: refused' );
    like( $r->{error}, qr/host this extension does not send a visitor to/, 'named' );
    ok( !exists $r->{url}, 'and no URL is handed back to redirect to' );
    $fake->tweak(undef);
};

subtest 'expire' => sub {
    my $r = $P->expire_session( invoke_mode => 'public', mode => 'test', secret => $KEY, session => 'cs_test_fake1' );
    ok( $r->{ok}, 'expired' ) or diag explain $r;
    is( $r->{session}, 'cs_test_fake1', 'the session' );
    my $q = $fake->last_request;
    is( "$q->{method} $q->{path}", 'POST /v1/checkout/sessions/cs_test_fake1/expire', 'the expire endpoint' );
    for my $bad ( '', undef, 'pi_x', '../x', 'cs_x/../../v1/charges', "cs_x\n" ) {
        my $n = scalar $fake->requests;
        ok( !$P->expire_session( invoke_mode => 'public', mode => 'test', secret => $KEY, session => $bad )->{ok}, 'refused: ' . ( $bad // 'undef' ) =~ s/\n/\\n/r );
        is( scalar $fake->requests, $n, '... and nothing sent (a session id cannot steer the path)' );
    }
};

subtest 'T20: retrieve a payment with its fees' => sub {
    my $r = $P->retrieve_payment( invoke_mode => 'scheduled', mode => 'test', secret => $KEY, payment => 'pi_fake1' );
    ok( $r->{ok}, 'retrieved' ) or diag explain $r;
    is_deeply( { map { $_ => $r->{$_} } qw(payment amount currency status fee fee_currency net balance_transaction livemode) },
        { payment => 'pi_fake1', amount => 1999, currency => 'EUR', status => 'succeeded', fee => 88, fee_currency => 'EUR', net => 1911,
            balance_transaction => 'txn_fake' . ( $fake->{n} ), livemode => 0 }, 'the facts' );
    is( $r->{paid_at}, 1_700_000_000, 'when it succeeded' );
    my $q = $fake->last_request;
    is( "$q->{method} $q->{path}", 'GET /v1/payment_intents/pi_fake1', 'the payment endpoint' );
    is( $q->{query}{'expand[]'}, 'latest_charge.balance_transaction', 'with its charge and balance transaction expanded' );
    is( $q->{body} // '', '', 'a GET has no body' ) if exists $q->{body};
    # the fee in another currency: passed as the provider gave it
    $fake->tweak( sub { my ( $k, $a ) = @_; if ( $k eq 'retrieve' ) { @{ $a->{latest_charge}{balance_transaction} }{qw(currency fee net)} = ( 'sek', 995, 20005 ) } $a } );
    $r = $P->retrieve_payment( invoke_mode => 'scheduled', mode => 'test', secret => $KEY, payment => 'pi_fake2' );
    is( $r->{fee_currency}, 'SEK', 'T20: the fee currency is the settlement currency, as given' );
    is( $r->{currency}, 'EUR', '... and the charge currency is its own' );
    is_deeply( [ @$r{qw(fee net)} ], [ 995, 20005 ], '... with the fee and net in it' );
    for my $f (qw(id amount currency status)) {
        $fake->tweak( sub { my ( $k, $a ) = @_; delete $a->{$f} if $k eq 'retrieve'; $a } );
        $r = $P->retrieve_payment( invoke_mode => 'scheduled', mode => 'test', secret => $KEY, payment => 'pi_fake3' );
        like( $r->{error}, qr/lacks '\Q$f\E'/, "a missing $f is named" );
    }
    $fake->tweak( sub { my ( $k, $a ) = @_; delete $a->{latest_charge}{balance_transaction}{fee} if $k eq 'retrieve'; $a } );
    like( $P->retrieve_payment( invoke_mode => 'scheduled', mode => 'test', secret => $KEY, payment => 'pi_fake4' )->{error}, qr/balance transaction lacks 'fee'/,
        'a balance transaction missing the fee is named' );
    $fake->tweak(undef);
    ok( !$P->retrieve_payment( invoke_mode => 'scheduled', mode => 'test', secret => $KEY, payment => 'cs_nope' )->{ok}, 'a payment id is a payment id' );
};

subtest 'the provider failing, timing out, redirecting or refusing' => sub {
    $fake->fail('timeout');
    my $r = $P->create_session(%GOOD);
    ok( !$r->{ok}, 'a timeout is refused' );
    is( $r->{kind}, 'transport-failure', '... as a transport failure' );
    $fake->fail(undef);

    for my $code ( 301, 302, 303, 307, 308 ) {
        $fake->fail( { status => $code, headers => { Location => 'https://evil.example/' }, body => '' } );
        $r = $P->create_session(%GOOD);
        ok( !$r->{ok}, "a $code is refused, never followed" );
        like( $r->{error}, qr/redirect, which is never followed/, '... named' );
        is( scalar( grep { $_->{url} =~ /evil/ } $fake->requests ), 0, '... and no request went to the target' );
    }
    $fake->fail( { status => 200, headers => {}, body => 'x' x ( 1024 * 1024 + 1 ) } );
    $r = $P->create_session(%GOOD);
    like( $r->{error}, qr/larger than this extension reads/, 'an oversized answer is refused' );
    $fake->fail( { status => 200, headers => {}, body => '<html>maintenance</html>' } );
    $r = $P->create_session(%GOOD);
    is( $r->{kind}, 'provider-answer', 'a body that is not JSON' );
    like( $r->{error}, qr/not JSON/, '... named' );
    $fake->fail( { status => 200, headers => {}, body => '[1,2]' } );
    like( $P->create_session(%GOOD)->{error}, qr/not JSON/, 'JSON that is not an object' );

    my $says = "Invalid API Key provided: $KEY";
    $fake->fail( { status => 401, headers => {}, body => encode_json( { error => { type => 'invalid_request_error', code => 'api_key_invalid', message => $says } } ) } );
    $r = $P->create_session(%GOOD);
    is( $r->{kind}, 'provider-refused', 'a 401 is the provider refusing' );
    like( $r->{error}, qr/status 401, type invalid_request_error, code api_key_invalid/, '... with its type and code' );
    unlike( $r->{error}, qr/Invalid API Key|\Q$KEY\E/, '... and not its text, which can quote the key' );
    $fake->fail( { status => 200, headers => {}, body => encode_json( { error => { type => 'api_error' } } ) } );
    is( $P->create_session(%GOOD)->{kind}, 'provider-refused', 'an error body on a 200 is a refusal too' );
    $fake->fail( { status => 500, headers => {}, body => encode_json( { error => { type => 'Bad Type!', code => "x\ny" } } ) } );
    like( $P->create_session(%GOOD)->{error}, qr/\Athe provider refused \(status 500\)\z/, 'a type or code that is not plain words is not repeated' );
    $fake->fail( { error => 'no-transport' } );
    is( $P->create_session(%GOOD)->{kind}, 'no-transport', 'no way to reach the provider is named' );
    $fake->fail(undef);
    ok( $P->create_session(%GOOD)->{ok}, 'and the next call is fine' );
};

subtest 'nothing carries the key but the one header' => sub {
    my @all = ( $P->create_session(%GOOD), $P->expire_session( invoke_mode => 'public', mode => 'test', secret => $KEY, session => 'cs_a' ),
        $P->retrieve_payment( invoke_mode => 'public', mode => 'test', secret => $KEY, payment => 'pi_a' ) );
    unlike( encode_json( \@all ), qr/\Q$KEY\E/, 'no answer carries it' );
    my $n = 0;
    for my $q ( $fake->requests ) {
        $n++ if grep { /\Q$KEY\E/ } map { ref $_ ? encode_json($_) : $_ } @$q{qw(path form query url)};
    }
    is( $n, 0, 'and no request carries it in its path, query or body' );
};

done_testing();
