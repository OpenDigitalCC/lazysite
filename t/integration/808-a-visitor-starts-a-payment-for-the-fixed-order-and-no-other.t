#!/usr/bin/perl
# SM1158 S4 / T11, T12, T13, T14, T15, T16, T21: THE START ROUTE AND THE RETURN
# PAGE'S STATUS ROUTE.
#
# `POST lazysite-pay.pl?start=1` starts a payment for THE FIXED ORDER: the one
# reference, amount and currency set in payments.conf (S5 replaces it with the
# order Odoo answers for). Run in-process, the provider the fake Stripe.
#
#   T11  a request that sends an amount and a currency: ignored; what the fake
#        Stripe was asked for is the configured order's
#   T12  no token, a stale token, another visitor's token, no cookie: 403 csrf,
#        and Stripe never called, no attempt made
#   T13  over each cap (per visitor, per site): 429; a cap record that cannot be
#        read: refused
#   T14  an order the fixed order does not name: 404 not-found, Stripe never
#        called; no order at all means the fixed one; none configured: 503
#   T15  twice for one order and payer, same amount: one session, reused; a
#        changed amount: the old session expired at the provider, a new one made
#   T16  the provider answering a hosted page on another host: refused, no
#        redirect, the attempt `refused`
#   T21  the status route: an unknown id and a crafted outcome are `unknown` and
#        no text of the request is printed; each state's code; the cancel flag
#   and: a form post is answered 303; the success and cancel URLs are the return
#   page with the attempt id; live over http is refused; a missing key, a key in
#   the wrong slot and an unset site_url are configuration faults; the provider
#   failing leaves a `refused` attempt and a retry makes a new one; a signed-in
#   account starts under its session token; the extension off answers nothing
#
# Sabotage: read the amount from the request (T11); drop the token check (T12);
# count a start after the order check instead of before (T14's cap); trust the
# URL the provider returns without redirect_ok (T16); reuse an open attempt
# whatever its amount (T15).
use strict;
use warnings;
use Test::More;
use JSON::PP    qw(decode_json encode_json);
use Digest::SHA ();
use File::Path  qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper                 ();
use FakeStripe                 qw(event_json);
use PayTest                    qw(pay_site hit visitor start webhook);
use Lazysite::Payments::Record ();

sub creates { my ($s) = @_; return scalar grep { $_->{path} eq '/v1/checkout/sessions' } $s->{fake}->requests }
sub expires { my ($s) = @_; return scalar grep { $_->{path} =~ m{/expire\z} } $s->{fake}->requests }
sub attempts { my ($s) = @_; my ($all) = Lazysite::Payments::Record::all_attempts( $s->{lz} ); return @$all }
sub conf { my ( $s, %c ) = @_; open my $fh, '>', "$s->{lz}/payments.conf" or die $!; print {$fh} join( '', map { "$_: $c{$_}\n" } sort keys %c ); close $fh }
my %BASE = ( payments_mode => 'test', payments_return_page => '/payment', payments_order_reference => 'SO0042', payments_order_amount => 1999, payments_order_currency => 'EUR' );

subtest 'a visitor gets a cookie a page cannot read, and a token bound to it' => sub {
    my $s = pay_site();
    my ( $cookie, $token, $head ) = visitor($s);
    ok( $cookie, 'a visitor cookie was set' );
    like( $head, qr/HttpOnly/,                'HttpOnly' );
    like( $head, qr/SameSite=Strict/,         'SameSite=Strict' );
    like( $head, qr/Cache-Control: no-store/, 'nothing caches the answer' );
    unlike( $head, qr/; Secure/, 'not Secure over plain http' );
    like( $token, qr/\A[0-9a-f]{64}\z/, 'and a token' );
    my ( undef, undef, $h2 ) = visitor( $s, https => 1 );
    like( $h2, qr/; Secure/, 'Secure over https' );
    my ( $st, $r, $h3 ) = hit( $s, qs => 'csrf=1', cookie => $cookie );
    unlike( $h3, qr/Set-Cookie/, 'a visitor that has one is not given another' );
    is( $r->{visitor_token}, $token, 'and gets the same token' );
};

subtest 'a start: what is asked of the provider, and what the visitor is told' => sub {
    my $s = pay_site();
    my ( $cookie, $token ) = visitor($s);
    # T11: the request sends an amount and a currency
    my ( $st, $r, $head ) = start( $s, $cookie, $token, body => { order => 'SO0042', amount => 1, currency => 'USD', price => 1, line_items => [] } );
    is( $st, 200, 'answered 200' ) or diag explain $r;
    ok( $r->{ok}, 'ok' );
    like( $r->{url}, qr{\Ahttps://checkout\.stripe\.com/}, 'the url is the provider\'s hosted page' );
    unlike( $head, qr/^Location:/mi, 'a script is answered with the url, not a redirect' );
    my $q = $s->{fake}->last_request;
    is( $q->{form}{'line_items[0][price_data][unit_amount]'}, 1999, 'T11: the amount asked for is the configured one' );
    is( $q->{form}{'line_items[0][price_data][currency]'}, 'eur', 'T11: and the configured currency' );
    ok( !( grep { /\Aamount\z|\Aprice\z/ } keys %{ $q->{form} } ), 'T11: nothing of the request is passed on' );
    is( $q->{headers}{Authorization}, "Bearer $PayTest::TEST_KEY", 'the test key was used (the mode is test)' );
    my ($a) = attempts($s);
    is( $a->{state}, 'open', 'the attempt is open' );
    is_deeply( [ @$a{qw(amount currency order_ref mode provider)} ], [ 1999, 'EUR', 'SO0042', 'test', 'stripe' ], 'with the order\'s own values' );
    like( $a->{actor}, qr/\Avisitor:[0-9a-f]{16}\z/, 'made by a visitor, named by a hash' );
    unlike( $a->{actor}, qr/\Q$cookie\E/, 'never by the key' );
    is( $a->{session_id},                 'cs_test_fake1', 'with the session id' );
    is( $q->{form}{client_reference_id},  $a->{id}, 'the attempt id is the reference' );
    is( $q->{headers}{'Idempotency-Key'}, $a->{id}, 'and the idempotency key' );
    is( $q->{form}{success_url}, "https://shop.example.test/payment?payment=$a->{id}", 'the success url is the return page and the attempt id' );
    is( $q->{form}{cancel_url}, "https://shop.example.test/payment?payment=$a->{id}&cancelled=1", 'and the cancel url carries the cancel flag' );
    # no order named: the fixed one
    my ( $c2, $t2 ) = visitor($s);
    ( $st, $r ) = start( $s, $c2, $t2 );
    is( $st, 200, 'no order named: the fixed order' );
    # a form post: 303
    my ( $c3, $t3 ) = visitor($s);
    ( $st, $r, $head ) = hit( $s, method => 'POST', qs => 'start=1', cookie => $c3, type => 'application/x-www-form-urlencoded', body => "order=SO0042&visitor_token=$t3" );
    is( $st, 303, 'a form post is answered 303' );
    like( $head, qr{^Location: https://checkout\.stripe\.com/}m, 'to the hosted page' );
    is( scalar( () = attempts($s) ), 3, 'three visitors, three attempts' );
};

subtest 'T12: no token, a stale token, another visitor\'s: 403 and the provider is never called' => sub {
    my $s = pay_site();
    my ( $alice, $at ) = visitor($s);
    my ( $bob, $bt )   = visitor($s);
    my $n = creates($s);
    for my $case (
        [ 'no token at all',            $alice, undef ],
        [ 'a stale token',              $alice, 'f' x 64 ],
        [ 'a token that is not a hash', $alice, 'not-a-token' ],
        [ 'another visitor\'s token',   $alice, $bt ],
        [ 'a token and no cookie',      undef,  $at ],
        )
    {
        my ( $st, $r ) = start( $s, $case->[1], $case->[2] );
        is( $st,        403,    "$case->[0]: 403" );
        is( $r->{kind}, 'csrf', "$case->[0]: csrf" );
    }
    my ( $st, $r ) = start( $s, undef, undef );
    like( $r->{error}, qr/visitor key/, 'with no key at all, it says to fetch tokens first' );
    is( creates($s),                 $n, 'the provider was never called' );
    is( scalar( () = attempts($s) ), 0,  'no attempt was made' );
    ok( !-e "$s->{lz}/payments/calls.jsonl", 'and nothing was recorded for a refused token' );
    my ( $s2, $r2 ) = hit( $s, method => 'POST', qs => 'start=1', cookie => $alice, body => 'not json {', type => 'application/json' );
    is( $s2, 400, 'a body that is not JSON: 400' );
    ( $s2, $r2 ) = hit( $s, method => 'POST', qs => 'start=1', cookie => $alice, body => 'x', length => 17 * 1024 );
    is( $s2, 413, 'a body over 16 KB: 413, unread' );
    ( $s2, $r2 ) = hit( $s, method => 'GET', qs => 'start=1' );
    is( $s2, 400, 'a start sent as a GET is not a start' );
};

subtest 'T13: the caps' => sub {
    my $s = pay_site( %BASE, payments_rate_per_visitor_hour => 2, payments_rate_per_hour => 100 );
    my ( $c, $t ) = visitor($s);
    is( ( start( $s, $c, $t ) )[0], 200, 'first start' );
    is( ( start( $s, $c, $t ) )[0], 200, 'second start' );
    my ( $st, $r ) = start( $s, $c, $t );
    is( $st,        429,    'a third in the hour: 429' );
    is( $r->{kind}, 'rate', 'rate' );
    is( creates($s), 1, 'the provider was asked once (the second start reused the first)' );
    my ( $c2, $t2 ) = visitor($s);
    is( ( start( $s, $c2, $t2 ) )[0], 200, 'another visitor is not held by the first one\'s cap' );
    my $site = pay_site( %BASE, payments_rate_per_visitor_hour => 100, payments_rate_per_hour => 2 );
    my @v = map { [ visitor($site) ] } 1 .. 3;
    is( ( start( $site, @{ $v[0] }[ 0, 1 ] ) )[0], 200, 'the site cap: first' );
    is( ( start( $site, @{ $v[1] }[ 0, 1 ] ) )[0], 200, 'second' );
    ( $st, $r ) = start( $site, @{ $v[2] }[ 0, 1 ] );
    is( $st,            429, 'a third visitor, over the site\'s cap: 429' );
    is( creates($site), 2,   'the provider was not asked a third time' );
    my $broken = pay_site(%BASE);
    my ( $bc, $bt ) = visitor($broken);
    make_path("$broken->{lz}/payments");
    open my $fh, '>', "$broken->{lz}/payments/calls.jsonl" or die $!;
    print {$fh} "not a record\n";
    close $fh;
    ( $st, $r ) = start( $broken, $bc, $bt );
    is( $st, 429, 'a cap record that cannot be read: refused (an uncountable cap is not a cap not reached)' );
    is( creates($broken), 0, 'and the provider was not called' );
    # a cap-refused start is not counted against the cap that refused it
    my ($again) = grep { ( $_->{outcome} // '' ) eq 'rate' } do { open my $in, '<', "$s->{lz}/payments/calls.jsonl" or die; map { decode_json($_) } <$in> };
    ok( $again, 'the refusal is in the call record' );
};

subtest 'T14: an order the fixed order does not name' => sub {
    my $s = pay_site();
    my ( $c, $t ) = visitor($s);
    for my $bad ( 'SO9999', 'so0042', 'SO0042 ', 'SO0042/../x', ['SO0042'], { order => 'SO0042' } ) {
        my ( $st, $r ) = start( $s, $c, $t, body => { order => $bad } );
        is_deeply( [ $st, $r->{kind} ], [ 404, 'not-found' ], 'order ' . ( ref $bad ? 'a ' . ref $bad : "'$bad'" ) . ': 404 not-found' );
    }
    is( creates($s),                 0, 'the provider was never called' );
    is( scalar( () = attempts($s) ), 0, 'and no attempt was made' );
    my $none = pay_site( payments_mode => 'test', payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef );
    my ( $c2, $t2 ) = visitor($none);
    my ( $st, $r )  = start( $none, $c2, $t2 );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'payments-config' ], 'no fixed order configured: a configuration fault, nothing to pay for' );
};

subtest 'T15: one open attempt per order and payer' => sub {
    my $s = pay_site(%BASE);
    my ( $c, $t )     = visitor($s);
    my ( $st, $r1 )   = start( $s, $c, $t );
    my ( undef, $r2 ) = start( $s, $c, $t );
    is( $r2->{url},  $r1->{url},        'twice, the same amount: the same hosted page' );
    is( creates($s), 1,                 'one session created' );
    is( scalar( () = attempts($s) ), 1, 'one attempt' );
    # another payer has their own
    my ( $c2,   $t2 ) = visitor($s);
    my ( undef, $r3 ) = start( $s, $c2, $t2 );
    isnt( $r3->{url}, $r1->{url}, 'another payer is not sent to this one\'s page' );
    is( creates($s), 2, 'a second session' );
    # the amount changes
    conf( $s, %BASE, payments_order_amount => 2999 );
    my ( undef, $r4 ) = start( $s, $c, $t );
    ok( $r4->{ok}, 'a changed amount: started' ) or diag explain $r4;
    isnt( $r4->{url}, $r1->{url}, 'a new hosted page' );
    is( expires($s), 1, 'the old session was expired at the provider first' );
    my @req = $s->{fake}->requests;
    my @order = map { $_->{path} =~ m{/expire\z} ? 'expire' : 'create' } grep { $_->{path} =~ m{\A/v1/checkout/sessions} } @req;
    is_deeply( \@order, [qw(create create expire create)], 'in that order' );
    like( $req[-2]{path}, qr{/v1/checkout/sessions/cs_test_fake1/expire\z}, 'the first session was the one expired' );
    is( $req[-1]{form}{'line_items[0][price_data][unit_amount]'}, 2999, 'and the new session is for the new amount' );
    my %by = map { ( $_->{session_id} => $_->{state} ) } attempts($s);
    is( $by{cs_test_fake1}, 'expired', 'the old attempt is expired' );
    my @open = grep { $_->{state} eq 'open' && $_->{actor} eq ( grep { $_->{session_id} eq 'cs_test_fake1' } attempts($s) )[0]{actor} } attempts($s);
    is( scalar @open, 1, 'and the payer has one open attempt' );
    # the expiry refused by the provider leaves the old one alone
    $s->{fake}->fail('timeout');
    conf( $s, %BASE, payments_order_amount => 3999 );
    my ( $st5, $r5 ) = start( $s, $c, $t );
    is_deeply( [ $st5, $r5->{kind} ], [ 503, 'unavailable' ], 'the old session cannot be ended: refused, so two are never open for one payer' );
    $s->{fake}->fail(undef);
    is( scalar( grep { $_->{state} eq 'open' } attempts($s) ), 2, 'both payers still have their one open attempt' );
};

subtest 'T16: a hosted page on another host is refused, and no redirect is made' => sub {
    my $s = pay_site();
    $s->{fake}->tweak( sub { my ( $kind, $ans ) = @_; $ans->{url} = 'https://checkout.stripe.com.evil.example/c/pay/x' if $kind eq 'create'; return $ans } );
    my ( $c, $t ) = visitor($s);
    my ( $st, $r, $head ) = start( $s, $c, $t );
    is( $st, 503, 'refused' );
    ok( !$r->{url}, 'no url in the answer' );
    unlike( $head, qr/^Location:/mi, 'no redirect' );
    is( $r->{reason}, 'provider-answer', 'named' );
    my ($a) = attempts($s);
    is( $a->{state},   'refused',         'the attempt is refused' );
    is( $a->{refusal}, 'provider-answer', 'with the kind' );
    ( $st, $r, $head ) = hit( $s, method => 'POST', qs => 'start=1', cookie => $c, type => 'application/x-www-form-urlencoded', body => "visitor_token=$t" );
    is( $st, 503, 'a form post too' );
    unlike( $head, qr/^Location:/mi, 'no 303' );
    $s->{fake}->tweak( sub { my ( $kind, $ans ) = @_; $ans->{url} = 'http://checkout.stripe.com/c/pay/x' if $kind eq 'create'; return $ans } );
    ( $st, $r ) = start( $s, $c, $t );
    is( $st, 503, 'a plain http hosted page: refused' );
# an attempt kept for reuse is held to the same rule: its address is checked again before the visitor is sent to it
    my $s3 = pay_site();
    my ( $c3, $t3 ) = visitor($s3);
    start( $s3, $c3, $t3 );
    my ($kept) = attempts($s3);
    Lazysite::Payments::Record::update( $s3->{lz}, $kept->{id}, sub { $_[0]{url} = 'https://evil.example/pay'; 1 } );
    my ( $st3, $r3 ) = start( $s3, $c3, $t3 );
    like( $r3->{url} // '', qr{\Ahttps://checkout\.stripe\.com/}, 'a kept address on another host is never reused: the visitor goes to the declared host' );
    is( creates($s3), 2, 'a new session was made instead' );
};

subtest 'the provider failing leaves a refused attempt, and a retry makes a new one' => sub {
    my $s = pay_site();
    my ( $c, $t ) = visitor($s);
    $s->{fake}->fail('timeout');
    my ( $st, $r ) = start( $s, $c, $t );
    is_deeply( [ $st, $r->{kind}, $r->{reason} ], [ 503, 'unavailable', 'transport-failure' ], 'a timeout: 503, named' );
    unlike( encode_json($r), qr/sk_test|cs_test/, 'the answer carries neither the key nor a session' );
    $s->{fake}->fail(undef);
    ( $st, $r ) = start( $s, $c, $t );
    is( $st, 200, 'the retry starts' );
    is_deeply( [ sort map { $_->{state} } attempts($s) ], [qw(open refused)], 'one refused attempt, one open' );
    my @c = do { open my $in, '<', "$s->{lz}/payments/calls.jsonl" or die; map { decode_json($_) } <$in> };
    ok( ( grep { $_->{kind} eq 'create' && $_->{outcome} eq 'transport-failure' } @c ), 'the failed call is in the call record' );
    ok( ( grep { $_->{kind} eq 'create' && $_->{outcome} eq 'ok' } @c ), 'and the good one' );
    ok( !( grep { defined $_->{secret} || defined $_->{signature} } @c ), 'no secret field in any line' );
};

subtest 'configuration faults are refusals, never guesses' => sub {
    my $live = pay_site( %BASE, payments_mode => 'live' );
    my ( $c,  $t ) = visitor($live);
    my ( $st, $r ) = start( $live, $c, $t );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'payments-config' ], 'live over plain http: refused' );
    like( $r->{error}, qr/https/, 'saying so' );
    is( creates($live), 0, 'nothing was sent' );
    ( $st, $r ) = start( $live, $c, $t, hit => { https => 1 } );
    is( $st, 200, 'live over https: started' );
    is( $live->{fake}->last_request->{headers}{Authorization}, "Bearer $PayTest::LIVE_KEY", 'with the live key' );
    my $nokey = pay_site();
    unlink "$nokey->{lz}/payments/keys/stripe-test-secret.key";
    my ( $c2, $t2 ) = visitor($nokey);
    ( $st, $r ) = start( $nokey, $c2, $t2 );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'payments-config' ], 'no secret key set: a fault' );
    like( $r->{error}, qr/not set/, 'saying which' );
    my $wrong = pay_site();
    open my $kf, '>', "$wrong->{lz}/payments/keys/stripe-test-secret.key" or die $!;
    print {$kf} $PayTest::LIVE_KEY;
    close $kf;
    chmod 0600, "$wrong->{lz}/payments/keys/stripe-test-secret.key";
    my ( $c3, $t3 ) = visitor($wrong);
    ( $st, $r ) = start( $wrong, $c3, $t3 );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'payments-config' ], 'a live key in the test slot: refused at use' );
    is( creates($wrong), 0, 'and never sent' );
    unlike( encode_json($r), qr/sk_live/, 'and never shown' );
    my $nourl = pay_site();
    open my $cf, '>', "$nourl->{lz}/lazysite.conf" or die $!;
    print {$cf} "site_name: Shop\nextensions:\n  - extensions/payments.pl\n";
    close $cf;
    my ( $c4, $t4 ) = visitor($nourl);
    ( $st, $r ) = start( $nourl, $c4, $t4 );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'payments-config' ], 'no site_url: the visitor cannot be sent back, so nothing is started' );
    my $faulty = pay_site( %BASE, payments_order_amount => '19.99' );
    my ( $c5, $t5 ) = visitor($faulty);
    ( $st, $r ) = start( $faulty, $c5, $t5 );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'payments-config' ], 'a config value that is not one: a fault, never defaulted' );
};

subtest 'a signed-in account starts under its session token' => sub {
    my $s = pay_site();
    make_path("$s->{lz}/auth");
    open my $sf, '>', "$s->{lz}/auth/.secret" or die $!;
    print {$sf} 'a' x 64;
    close $sf;
    chmod 0600, "$s->{lz}/auth/.secret";
    open my $uf, '>', "$s->{lz}/auth/users" or die $!;
    print {$uf} "sam:x\n";
    close $uf;
    my $payload = 'sam:' . time . ':';
    my $session = 'lazysite_auth=' . $payload . ':' . Digest::SHA::hmac_sha256_hex( $payload, 'a' x 64 );
    my ( $st, $r ) = hit( $s, qs => 'csrf=1', cookie => $session );
    ok( $r->{token}, 'an account is given a session token beside the visitor one' ) or diag explain $r;
    my ( $s1, $r1 ) = hit( $s, method => 'POST', qs => 'start=1', cookie => $session, csrf => $r->{token}, json => {} );
    is( $s1, 200, 'the session token starts a payment' ) or diag explain $r1;
    my ($a) = attempts($s);
    is( $a->{actor}, 'account:sam', 'made by the account' );
    my ( $s2, $r2 ) = hit( $s, method => 'POST', qs => 'start=1', cookie => $session, csrf => 'f' x 64, json => {} );
    is_deeply( [ $s2, $r2->{kind} ], [ 403, 'csrf' ], 'a stale session token: refused' );
};

subtest 'T21: the return page shows the record, never the query' => sub {
    my $s = pay_site();
    my ( $c, $t ) = visitor($s);
    start( $s, $c, $t );
    my ($a) = attempts($s);
    my ( $st, $r, undef, $raw ) = hit( $s, qs => "status=$a->{id}" );
    is_deeply( [ $st, $r->{code} ], [ 200, 'processing' ], 'an open attempt before the webhook: processing' );
    ( $st, $r ) = hit( $s, qs => "status=$a->{id}&cancelled=1" );
    is( $r->{code}, 'cancelled', 'with the cancel flag: cancelled' );
    my $crafted = '<script>alert(1)</script>';
    ( $st, $r, undef, $raw ) = hit( $s, qs => 'status=' . ( 'e' x 32 ) . '&outcome=paid&payment=' . $crafted . '&code=' . $crafted );
    is( $r->{code}, 'unknown', 'T21: an unknown attempt with a crafted outcome: unknown' );
    unlike( $raw, qr/script|alert|paid/, 'and no text of the request is printed' );
    ( $st, $r, undef, $raw ) = hit( $s, qs => "status=$crafted" );
    is( $r->{code}, 'unknown', 'a status that is not an id: unknown' );
    unlike( $raw, qr/script|alert/, 'and not echoed' );
    ( $st, $r ) = hit( $s, qs => "status=$a->{id}&outcome=paid" );
    is( $r->{code}, 'processing', 'a crafted outcome does not change the code of a real one' );
    webhook( $s, event => { attempt => $a->{id}, id => 'evt_s1', session => 'cs_test_fake1' } );
    ( $st, $r ) = hit( $s, qs => "status=$a->{id}&cancelled=1" );
    is( $r->{code}, 'paid', 'paid by the webhook: paid, and the cancel flag does not override the record' );
    my %want = ( processing => 'processing', failed => 'failed', expired => 'expired' );
    my %ev = ( failed => 'checkout.session.async_payment_failed', expired => 'checkout.session.expired' );
    for my $code (qw(failed expired)) {
        my $s2 = pay_site();
        my ( $c2, $t2 ) = visitor($s2);
        start( $s2, $c2, $t2 );
        my ($b) = attempts($s2);
        webhook( $s2, event => { attempt => $b->{id}, id => "evt_$code", type => $ev{$code}, session => 'cs_test_fake1' } );
        is( ( hit( $s2, qs => "status=$b->{id}" ) )[1]{code}, $code, "$code attempt: $code" );
    }
    my $sr = pay_site();
    my ( $cr, $tr ) = visitor($sr);
    $sr->{fake}->fail('timeout');
    start( $sr, $cr, $tr );
    my ($ra) = attempts($sr);
    is( ( hit( $sr, qs => "status=$ra->{id}" ) )[1]{code}, 'refused', 'a refused attempt: refused' );
    like( ( hit( $sr, qs => "status=$ra->{id}" ) )[2], qr/Cache-Control: no-store/, 'never cached' );
    my ( $sp, $rp ) = hit( $s, method => 'POST', qs => "status=$a->{id}" );
    is( $sp, 400, 'the status route is a GET' );
};

# SM1515 R2 and R4: the provider call has a site timeout, and its time is reported on its own.
subtest 'a slow provider is given up at the site\'s timeout, and its share is reported apart' => sub {
    # the default is 20 seconds: a provider taking 15 answers, one taking 25 is a timeout
    my $s = pay_site();
    my ( $c, $t ) = visitor($s);
    $s->{fake}->delay(15);
    my ( $st, $r ) = start( $s, $c, $t );
    is( $st, 200, 'SM1515 R2: 15 seconds is within the default 20' ) or diag explain $r;
    my $s2 = pay_site();
    my ( $c2, $t2 ) = visitor($s2);
    $s2->{fake}->delay(25);
    ( $st, $r ) = start( $s2, $c2, $t2 );
    is_deeply( [ $st, $r->{kind}, $r->{reason} ], [ 503, 'unavailable', 'transport-failure' ], 'and 25 is past it: the start\'s own failure answer' );
    is( ( $s2->{fake}->last_request )->{timeout}, 20, 'the timeout the transport was given is the default' );

 # a site's own setting is what the transport is given, and the answer is the same failure
    my $s3 = pay_site( payments_provider_timeout => 5 );
    my ( $c3, $t3 ) = visitor($s3);
    $s3->{fake}->delay(8);
    ( $st, $r ) = start( $s3, $c3, $t3 );
    is_deeply( [ $st, $r->{kind}, $r->{reason} ], [ 503, 'unavailable', 'transport-failure' ], 'a provider slower than the site\'s 5 seconds: the failure answer' );
    is( ( $s3->{fake}->last_request )->{timeout}, 5, 'the transport was given the site\'s timeout' );
    $s3->{fake}->delay(4);
    ( $st, $r ) = start( $s3, $c3, $t3 );
    is( $st, 200, 'and one inside it starts' );

# Server-Timing: shown when the site says server_timing: on; Stripe's call is a phase of its own
    my $s4 = pay_site();
    open my $cf, '>>', "$s4->{lz}/lazysite.conf" or die $!;
    print {$cf} "server_timing: on\n";
    close $cf;
    my ( $c4, $t4 ) = visitor($s4);
    my ( undef, undef, $head ) = start( $s4, $c4, $t4 );
    like( $head, qr/^Server-Timing: .*\bprovider;desc="stripe";dur=\d/m, 'SM1515 R4: Server-Timing names the provider phase, described as stripe' );
    like( $head, qr/^Server-Timing: .*\bconfig;dur=/m, 'beside lazysite\'s own phases' );
    my $s5 = pay_site();
    my ( $c5, $t5 ) = visitor($s5);
    ( undef, undef, $head ) = start( $s5, $c5, $t5 );
    unlike( $head, qr/Server-Timing/, 'an anonymous visitor is shown no timing unless the site says so' );
};

subtest 'the extension off answers nothing' => sub {
    my $s = pay_site();
    open my $cf, '>', "$s->{lz}/lazysite.conf" or die $!;
    print {$cf} "site_name: Shop\n";
    close $cf;
    for my $qs ( 'csrf=1', 'status=' . ( 'a' x 32 ) ) {
        my ( $st, $r, $head ) = hit( $s, qs => $qs );
        is_deeply( [ $st, $r->{kind} ], [ 403, 'disabled' ], "$qs: disabled" );
        unlike( $head, qr/Set-Cookie/, 'no cookie' );
    }
    ok( !-e "$s->{lz}/payments/visitor.secret", 'and nothing was written' );
};

done_testing();
