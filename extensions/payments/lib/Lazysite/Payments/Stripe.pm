package Lazysite::Payments::Stripe;

# SM1158 R1 / S1 / S2: THE STRIPE PROVIDER, the first and only module behind
# the provider seam (Lazysite::Payments::Provider).
#
# EVERYTHING THE EXTENSION KNOWS ABOUT STRIPE IS IN THIS FILE (T23, t/lint/670):
# the key prefixes, the endpoints, the field and event names, the signature
# header. The rest of the extension speaks the seam's words - a mode (test|live),
# a kind (secret|webhook), a normalised event - and names no provider.
#
# THE STRIPE PARTICULARS HERE ARE FROM THE API'S PUBLISHED SHAPE AND WERE NOT
# RE-CHECKED AGAINST THE LIVE DOCUMENTATION (this host has no network, and no
# test is allowed one). They are proved by the edge test with Stripe's own test
# keys, after S6 (SM1158, Test plan): the endpoint paths, the form field names,
# the event types, the `v1` signature scheme and its 300-second tolerance, the
# key prefixes, and the fields read from each answer.
#
# R4: A SMALL DIRECT CLIENT over core modules - no CPAN Stripe client. Three parts:
#
#   THE GATE. A call out asks Lazysite::Egress::may_invoke with the mode the
#   caller IS (`public`: a visitor starting a payment; `scheduled`: the
#   hand-off job) before anything is sent. The caps (how often) are counted by
#   the caller from its own record and asked of Egress::within_caps there.
#
#   THE TRANSPORT. One destination, declared here and never configurable from a
#   page or a request. An LWP::UserAgent built as the connector's is: no
#   redirect followed (a 3xx is a refusal, never a hop - the credential would go
#   with it), the answer capped, a timeout. A test injects $TRANSPORT instead.
#
#   THE SIGNATURE CHECK, which needs no network (verify_webhook).
#
# NO API VERSION IS PINNED (design choice): each answer is read for the fields
# needed and refused by name when one is missing, so a change to the account's
# default version shows as a named refusal and never as a wrong amount.
#
# NO SECRET IS EVER IN AN ANSWER, A LOG LINE OR AN ERROR: the provider's own
# error text is not repeated (it can quote a fragment of the key); only its
# error type and code, which are fixed words.
use strict;
use warnings;
use JSON::PP         ();
use Digest::SHA      qw(hmac_sha256_hex);
use Lazysite::Egress ();
use Lazysite::Util   qw(const_eq);

sub id { return 'stripe' }

my $API        = 'https://api.stripe.com';
my $HOST_PAGE  = 'checkout.stripe.com';      # the only host a visitor is sent to
my $SIG_HEADER = 'Stripe-Signature';
my $ANSWER_CAP = 1024 * 1024;
my $TIMEOUT = 20; # the default, seconds; a site's payments_provider_timeout is passed to each call as `timeout`

# The name of the request variable the webhook's signature header arrives in
# (a CGI makes a header an HTTP_ variable), for the endpoint to read without
# knowing the header's name.
sub signature_env { ( my $e = uc $SIG_HEADER ) =~ tr/-/_/; return "HTTP_$e" }

# THE TRANSPORT, FOR TESTS ONLY (as Lazysite::Odoo::$TRANSPORT): a code ref
# called with { method, url, headers => {..}, body } that answers
# { status, headers => {..}, body } or { error => 'timeout' }. Nothing in
# production sets it.
our $TRANSPORT;

# ---- S1: which secret belongs in which slot ----------------------------------

# The four secrets, each its own file under lazysite/payments/keys/ (R2).
sub secret_name {
    my ( $class, $mode, $kind ) = @_;
    return undef unless defined $mode && $mode =~ /\A(?:test|live)\z/ && defined $kind && $kind =~ /\A(?:secret|webhook)\z/;
    return "stripe-$mode-$kind";
}

# ( 1, '' ) or ( 0, why ): the value belongs in that slot. A secret key starts
# sk_<mode>_ or, for a restricted key (recommended), rk_<mode>_; a webhook's
# signing secret starts whsec_ in either mode. The refusal names the slot and
# what it takes, and never repeats the value.
sub key_ok {
    my ( $class, $mode, $kind, $value ) = @_;
    return ( 0, 'the mode must be test or live' ) unless defined $mode && $mode =~ /\A(?:test|live)\z/;
    return ( 0, 'the kind must be secret or webhook' ) unless defined $kind && $kind =~ /\A(?:secret|webhook)\z/;
    return ( 0, 'a key is required' ) unless defined $value && !ref $value && length $value;
    return ( 0, 'a key is longer than 512 characters' ) if length $value > 512;
    return ( 0, 'a key is printable characters with no spaces' ) unless $value =~ /\A[\x21-\x7e]+\z/;
    if ( $kind eq 'webhook' ) {
        return ( 0, "the $mode webhook signing secret must start whsec_" ) unless $value =~ /\Awhsec_./;
        return ( 1, '' );
    }
    my $other = $mode eq 'test' ? 'live' : 'test';
    return ( 0, "this is a $other key: the $mode secret key must start sk_${mode}_ or rk_${mode}_" )
        if $value =~ /\A[sr]k_\Q$other\E_/;
    return ( 0, "the $mode secret key must start sk_${mode}_ or rk_${mode}_" )
        unless $value =~ /\A[sr]k_\Q$mode\E_./;
    return ( 1, '' );
}

# ---- S2: the hosted page the visitor is sent to -------------------------------

# 1 when the URL is https on exactly the host this provider declares for the
# visitor's hosted page: no other scheme, no userinfo, no port, no lookalike
# (checkout.stripe.com.evil.example, evil.example#@checkout.stripe.com).
sub redirect_ok {
    my ( $class, $url ) = @_;
    return 0 unless defined $url && !ref $url && length $url < 2048 && $url =~ /\A[\x21-\x7e]+\z/;
    my ($auth) = $url =~ m{\Ahttps://([^/?#]*)(?:[/?#]|\z)} or return 0;
    return lc $auth eq $HOST_PAGE ? 1 : 0;
}

# ---- S2: the calls out ----------------------------------------------------------
#
# Each takes named arguments and answers a hash: { ok => 1, ... } or
# { ok => 0, kind, error }. The kinds: `egress` (the gate refused),
# `no-transport`, `transport-failure` (no answer, a timeout, a redirect, an
# answer too large), `provider-refused` (the provider answered with an error;
# its type and code are named), `provider-answer` (it answered 2xx and the
# answer lacks a field, or disagrees with what was asked).
#
#   invoke_mode   what the caller IS: public or scheduled
#   secret        the API key for this mode (from Lazysite::Payments::Keys::get)
#   mode          test | live: the key must be this mode's, checked again here
my %PERMITS = ( public => 1, scheduled => 1 );

# Create a hosted payment for one order.
#   attempt       the attempt id: the provider's reference to it, and the call's idempotency key
#   order_ref     the order's reference, shown on the provider's page
#   amount        whole minor units;  currency  ISO 4217
#   success_url, cancel_url   the site's own return page
# Answers { ok, session, url, amount, currency }.
sub create_session {
    my ( $class, %a )   = @_;
    my ( $key,   $bad ) = _key( $class, \%a );
    return $bad if $bad;
    for my $f (qw(attempt order_ref success_url cancel_url)) {
        return _refuse( 'provider-answer', "no $f was given to create a payment with" ) unless defined $a{$f} && length $a{$f};
    }
    return _refuse( 'provider-answer', 'the amount must be a whole number above zero' )
        unless defined $a{amount} && $a{amount} =~ /\A[1-9][0-9]{0,8}\z/;
    return _refuse( 'provider-answer', 'the currency must be a three-letter code' )
        unless defined $a{currency} && $a{currency} =~ /\A[A-Za-z]{3}\z/;
    my $cur = lc $a{currency};
    my $r   = _call(
        \%a, $key, 'POST', '/v1/checkout/sessions',
        { 'Idempotency-Key' => $a{attempt} },
        [ mode => 'payment',
            'line_items[0][quantity]'                       => 1,
            'line_items[0][price_data][currency]'           => $cur,
            'line_items[0][price_data][unit_amount]'        => $a{amount},
            'line_items[0][price_data][product_data][name]' => "Order $a{order_ref}",
            client_reference_id                             => $a{attempt},
            'metadata[lazysite_payment]'                    => $a{attempt},
            # SM1158 S5: the order and the version of its quotation this session
            # was made for, so the provider's own record says what it was for.
            ( defined $a{version} && length $a{version} ? ( 'metadata[lazysite_order]' => $a{order_ref}, 'metadata[lazysite_version]' => $a{version} ) : () ),
            success_url => $a{success_url},
            cancel_url  => $a{cancel_url},
        ],
    );
    return $r unless $r->{ok};
    my $j = $r->{json};
    my @missing = grep { !defined $j->{$_} || ref $j->{$_} || !length $j->{$_} } qw(id url amount_total currency);
    return _refuse( 'provider-answer', "the provider's answer lacks '$missing[0]'" ) if @missing;
    return _refuse( 'provider-answer', 'the provider answered for another amount or currency than was asked' )
        unless $j->{amount_total} == $a{amount} && lc $j->{currency} eq $cur;
    return _refuse( 'provider-answer', 'the provider answered a hosted page on a host this extension does not send a visitor to' )
        unless $class->redirect_ok( $j->{url} );
    return { ok => 1, session => $j->{id}, url => $j->{url}, amount => $j->{amount_total} + 0, currency => uc $j->{currency} };
}

# End an open hosted payment. Answers { ok, session }; an already-ended one is
# the provider's own refusal, passed on named.
sub expire_session {
    my ( $class, %a )   = @_;
    my ( $key,   $bad ) = _key( $class, \%a );
    return $bad if $bad;
    return _refuse( 'provider-answer', 'a session id is required' ) unless defined $a{session} && $a{session} =~ /\Acs_[A-Za-z0-9_]{1,200}\z/;
    my $r = _call( \%a, $key, 'POST', "/v1/checkout/sessions/$a{session}/expire", {}, [] );
    return $r unless $r->{ok};
    return _refuse( 'provider-answer', "the provider's answer lacks 'id'" ) unless defined $r->{json}{id};
    return { ok => 1, session => $r->{json}{id} };
}

# SM1158 S5/S6: WHAT BECAME OF A HOSTED PAYMENT, asked of the provider (the read
# the sweep of attempts left open needs: money taken and an event lost are not
# both silent).
#   session       the hosted payment's id
# Answers { ok, session, state, payment, amount, currency, livemode, attempt }:
# `state` is paid | processing | expired | open (the seam's words, as an event's
# outcome); `payment` is the provider's id for the payment, when there is one.
sub retrieve_session {
    my ( $class, %a )   = @_;
    my ( $key,   $bad ) = _key( $class, \%a );
    return $bad if $bad;
    return _refuse( 'provider-answer', 'a session id is required' ) unless defined $a{session} && $a{session} =~ /\Acs_[A-Za-z0-9_]{1,200}\z/;
    my $r = _call( \%a, $key, 'GET', "/v1/checkout/sessions/$a{session}", {}, [] );
    return $r unless $r->{ok};
    my $j = $r->{json};
    my @missing = grep { !defined $j->{$_} || ref $j->{$_} } qw(id status payment_status amount_total currency);
    return _refuse( 'provider-answer', "the provider's answer lacks '$missing[0]'" ) if @missing;
    my $state =
        $j->{status} eq 'expired'                                        ? 'expired'
        : $j->{status} eq 'complete' && $j->{payment_status} eq 'paid'   ? 'paid'
        : $j->{status} eq 'complete' && $j->{payment_status} eq 'unpaid' ? 'processing'
        : $j->{status} eq 'open'                                         ? 'open'
        :                                                                  undef;
    return _refuse( 'provider-answer', "the provider's answer says a status this extension does not know" ) unless defined $state;
    my $meta = ref $j->{metadata} eq 'HASH' ? $j->{metadata}{lazysite_payment} : undef;
    return { ok => 1, session => $j->{id}, state => $state,
        payment => ( defined $j->{payment_intent} && !ref $j->{payment_intent} ? $j->{payment_intent} : undef ),
        amount => $j->{amount_total} + 0, currency => uc $j->{currency}, livemode => ( $j->{livemode} ? 1 : 0 ),
        attempt => ( defined $meta && !ref $meta && $meta =~ /\A[0-9a-f]{32}\z/ ? $meta : undef ) };
}

# SM1158 S6: THE PARAMETERS OF THE HAND-OFF, in the words the Odoo operation
# (OOM pay-48 `pay.record`) takes. They name this provider's own ids, so the
# mapping from the seam's words is here and nowhere else.
#   provider_id, postings      the site's configuration, passed as it is
#   order, version, amount, currency   what the attempt was started on; amount a decimal string
#   session, fee, fee_currency, net, paid_at   the session's id; the fee and net as decimal strings in
#                                      the fee's currency; the time the charge succeeded (ISO 8601, UTC)
#   facts                              what retrieve_payment answered: the payment, charge, balance
#                                      transaction and livemode are read from it
# A field the provider did not give is left out.
sub handoff_fields {
    my ( $class, %a ) = @_;
    my %o = ( provider => $class->id );
    $o{$_} = $a{$_} for grep { defined $a{$_} } qw(provider_id postings order version currency fee_currency paid_at);
# Decimal STRINGS on the wire (pay-48): quoted, so a number the caller computed with is never sent as one.
    $o{$_} = "$a{$_}" for grep { defined $a{$_} } qw(amount fee net);
    my $f = ref $a{facts} eq 'HASH' ? $a{facts} : {};
    $o{payment_intent}      = $f->{payment}             if defined $f->{payment};
    $o{charge}              = $f->{charge}              if defined $f->{charge};
    $o{balance_transaction} = $f->{balance_transaction} if defined $f->{balance_transaction};
    $o{livemode} = $f->{livemode} ? JSON::PP::true() : JSON::PP::false() if defined $f->{livemode}; # a JSON boolean (pay-48)
    $o{checkout_session} = $a{session} if defined $a{session};
    return \%o;
}

# The facts of a payment, with its fees, from the provider and not from a
# webhook body (a webhook is a trigger, never the evidence).
#   payment       the payment's id
# Answers { ok, payment, amount, currency, status, charge, paid_at, livemode,
#           balance_transaction, fee, fee_currency, net }.
# The fee and net are in the account's settlement currency, which can differ
# from the charge's: fee_currency is passed as the provider gave it.
sub retrieve_payment {
    my ( $class, %a )   = @_;
    my ( $key,   $bad ) = _key( $class, \%a );
    return $bad if $bad;
    return _refuse( 'provider-answer', 'a payment id is required' ) unless defined $a{payment} && $a{payment} =~ /\Api_[A-Za-z0-9_]{1,200}\z/;
    my $r = _call( \%a, $key, 'GET', "/v1/payment_intents/$a{payment}", {}, [ 'expand[]' => 'latest_charge.balance_transaction' ] );
    return $r unless $r->{ok};
    my $j       = $r->{json};
    my @missing = grep { !defined $j->{$_} || ref $j->{$_} } qw(id amount currency status);
    return _refuse( 'provider-answer', "the provider's answer lacks '$missing[0]'" ) if @missing;
    my %out = ( ok => 1, payment => $j->{id}, amount => $j->{amount} + 0, currency => uc $j->{currency}, status => $j->{status},
        livemode => ( $j->{livemode} ? 1 : 0 ) );
    my $ch = $j->{latest_charge};
    if ( ref $ch eq 'HASH' ) {
        $out{charge}  = $ch->{id};
        $out{paid_at} = $ch->{created};
        my $bt = $ch->{balance_transaction};
        if ( ref $bt eq 'HASH' ) {
            my @m = grep { !defined $bt->{$_} || ref $bt->{$_} } qw(id fee currency net);
            return _refuse( 'provider-answer', "the provider's balance transaction lacks '$m[0]'" ) if @m;
            @out{qw(balance_transaction fee fee_currency net)} = ( $bt->{id}, $bt->{fee} + 0, uc $bt->{currency}, $bt->{net} + 0 );
        }
    }
    return \%out;
}

sub _refuse { my ( $kind, $error ) = @_; return { ok => 0, kind => $kind, error => $error } }

# The key for a call, checked against its mode AGAIN: a live key never runs in test mode.
sub _key {
    my ( $class, $a ) = @_;
    my $mode = $a->{mode} // '';
    my ($ok) = $class->key_ok( $mode, 'secret', $a->{secret} );
    return ( undef, _refuse( 'provider-answer', "no $mode secret key of this provider's kind was given" ) ) unless $ok;
    return ( $a->{secret}, undef );
}

# One call: the gate, the request, the answer, refused by name. $form is a flat
# list of name => value pairs: sent as the body on a POST, as the query on a GET.
sub _call {
    my ( $a, $key, $method, $path, $extra, $form ) = @_;
    my ( $ok, $why ) = Lazysite::Egress::may_invoke(
        mode => $a->{invoke_mode} // '', permits => \%PERMITS, what => 'payments provider' );
    return _refuse( 'egress', $why ) unless $ok;
    my $enc = join '&', map { _enc( $form->[ 2 * $_ ] ) . '=' . _enc( $form->[ 2 * $_ + 1 ] ) } 0 .. $#$form / 2;
    my $url = $API . $path . ( $method eq 'GET' && length $enc ? "?$enc" : '' );
    my %req = (
        method => $method,
        url    => $url,
        headers => { Authorization => "Bearer $key", 'Content-Type' => 'application/x-www-form-urlencoded', %$extra },
        body => $method eq 'POST' ? $enc : '',
    );
 # SM1515 R2: the site's own timeout, whole seconds 1 to 60; anything else is the default.
    $req{timeout} = defined $a->{timeout} && !ref $a->{timeout} && $a->{timeout} =~ /\A[0-9]{1,2}\z/ && $a->{timeout} >= 1 && $a->{timeout} <= 60 ? $a->{timeout} + 0 : $TIMEOUT;
    my $res = $TRANSPORT ? eval { $TRANSPORT->( \%req ) } : _lwp( \%req );
    return _refuse( 'no-transport', 'no way to reach the provider is installed (libwww-perl with https)' )
        if ref $res eq 'HASH' && ( $res->{error} // '' ) eq 'no-transport';
    return _refuse( 'transport-failure', 'no answer from the provider' . ( ref $res eq 'HASH' && $res->{error} ? " ($res->{error})" : '' ) )
        unless ref $res eq 'HASH' && defined $res->{status} && $res->{status} > 0;
    return _refuse( 'transport-failure', 'the provider answered a redirect, which is never followed' )
        if $res->{status} >= 300 && $res->{status} < 400;
    my $body = $res->{body} // '';
    return _refuse( 'transport-failure', 'the provider\'s answer is larger than this extension reads' ) if length $body > $ANSWER_CAP;
    my $j = eval { JSON::PP->new->decode($body) };
    return _refuse( 'provider-answer', "the provider's answer (status $res->{status}) is not JSON" ) unless ref $j eq 'HASH';
    if ( $res->{status} >= 400 || ref $j->{error} eq 'HASH' ) {
        my $e = ref $j->{error} eq 'HASH' ? $j->{error} : {};
        my @w = map { ( defined $e->{$_} && !ref $e->{$_} && $e->{$_} =~ /\A[a-z0-9_]{1,64}\z/ ) ? "$_ $e->{$_}" : () } qw(type code);
        return _refuse( 'provider-refused', "the provider refused (status $res->{status}" . ( @w ? ', ' . join( ', ', @w ) : '' ) . ')' );
    }
    return { ok => 1, status => $res->{status}, json => $j };
}

sub _enc {
    my ($s) = @_;
    $s = '' unless defined $s;
    utf8::encode($s) if utf8::is_utf8($s);
    $s =~ s/([^A-Za-z0-9\-._~])/sprintf '%%%02X', ord $1/ge;
    return $s;
}

# The real transport: the connector's agent shape (Manager::Connectors).
sub _lwp {
    my ($req) = @_;
    my $have = eval { require LWP::UserAgent; require LWP::Protocol::https; require HTTP::Request; 1 };
    return { error => 'no-transport' } unless $have;
    my $ua = LWP::UserAgent->new( timeout => $req->{timeout} // $TIMEOUT, agent => 'lazysite-payments/1', max_redirect => 0, max_size => $ANSWER_CAP );
    my $h = HTTP::Request->new( $req->{method} => $req->{url}, [ %{ $req->{headers} } ], length $req->{body} ? $req->{body} : undef );
    my $r = $ua->request($h);
    return { error => 'connection failure or timeout' } if ( $r->header('Client-Warning') // '' ) eq 'Internal response';
    return { error  => 'answer too large' } if $r->header('Client-Aborted');
    return { status => $r->code, body => $r->decoded_content( charset => 'none' ) };
}

# ---- S2: the signed webhook ------------------------------------------------------

# Verify a delivery's signature header. The header is `t=<epoch>,v1=<hex>[,v1=<hex>...]`:
# each v1 is hex HMAC-SHA256 of "<t>.<raw body>" under the endpoint's signing
# secret, and more than one is present while a secret is being rolled.
#   header      the header's value;  body  the raw bytes, exactly as received
#   secrets     { test => $whsec, live => $whsec } - each mode that has one
#   tolerance   seconds either way;  now  the epoch (a test fixes it)
# Answers ( 1, '', $mode ) - the mode whose secret verified it - or ( 0, $reason )
# with the reason one of: missing-header, malformed-header, outside-tolerance,
# no-secret, bad-signature. Compared in constant time against every v1.
sub verify_webhook {
    my ( $class, %a ) = @_;
    my $h = $a{header};
    return ( 0, 'missing-header' ) unless defined $h && length $h;
    my ( $t, @v1 );
    for my $part ( split /,/, $h ) {
        my ( $k, $v ) = split /=/, $part, 2;
        next unless defined $k && defined $v;
        $k =~ s/\A\s+|\s+\z//g;
        if ( $k eq 't' && $v =~ /\A[0-9]{1,12}\z/ ) { return ( 0, 'malformed-header' ) if defined $t; $t = $v }
        elsif ( $k eq 'v1' && $v =~ /\A[0-9a-f]{64}\z/ ) { push @v1, $v }
        elsif ( $k eq 't' || $k eq 'v1' ) { return ( 0, 'malformed-header' ) }
    }
    return ( 0, 'malformed-header' ) unless defined $t && @v1;
    my $tol = $a{tolerance} // 300;
    my $now = $a{now}       // time;
    return ( 0, 'outside-tolerance' ) if abs( $now - $t ) > $tol;
    my %secrets = ref $a{secrets} eq 'HASH' ? %{ $a{secrets} } : ();
    my @modes   = grep { defined $secrets{$_} && length $secrets{$_} } sort keys %secrets;
    return ( 0, 'no-secret' ) unless @modes;
    my $body = defined $a{body} ? $a{body} : '';
    for my $m (@modes) {
        my $want = hmac_sha256_hex( "$t.$body", $secrets{$m} );
        my $hit  = 0;
        $hit |= const_eq( $want, $_ ) ? 1 : 0 for @v1;    # every v1, never the first only
        return ( 1, '', $m ) if $hit;
    }
    return ( 0, 'bad-signature' );
}

# ---- S2: the delivery, normalised -------------------------------------------------

# The delivery's JSON body as the rest of the extension reads it, or
# ( undef, why ). { id, livemode (0|1), created, outcome, kind, attempt,
# session, payment, amount, currency }: `outcome` paid | processing | failed |
# expired, or ignored for any other event (`kind` then the provider's own name
# for it, for the record). A field the extension needs and the body lacks is
# refused by name.
my %OUTCOME = (
    'checkout.session.async_payment_succeeded' => 'paid',
    'checkout.session.async_payment_failed'    => 'failed',
    'checkout.session.expired'                 => 'expired',
);

sub parse_event {
    my ( $class, $raw ) = @_;
    my $j = eval { JSON::PP->new->decode( defined $raw ? $raw : '' ) };
    return ( undef, 'the delivery is not JSON' ) unless ref $j eq 'HASH';
    for my $f (qw(id type created)) {
        return ( undef, "the delivery lacks '$f'" ) unless defined $j->{$f} && !ref $j->{$f} && length $j->{$f};
    }
    return ( undef, "the delivery lacks 'livemode'" ) unless defined $j->{livemode} && ( !ref $j->{livemode} || JSON::PP::is_bool( $j->{livemode} ) );
    return ( undef, "the delivery's id is not a plain id" ) unless $j->{id} =~ /\A[A-Za-z0-9_]{1,200}\z/;
    return ( undef, "the delivery's created is not a time" ) unless $j->{created} =~ /\A[0-9]{1,12}\z/;
    my %ev = ( id => $j->{id}, livemode => ( $j->{livemode} ? 1 : 0 ), created => $j->{created} + 0, kind => $j->{type} );
    my $type = $j->{type};
    my $o = ref $j->{data} eq 'HASH' && ref $j->{data}{object} eq 'HASH' ? $j->{data}{object} : undef;
    if ( $type eq 'checkout.session.completed' ) {
        return ( undef, "the delivery lacks 'data.object'" ) unless $o;
        my $ps = $o->{payment_status};
        return ( undef, "the delivery lacks 'payment_status'" ) unless defined $ps && !ref $ps;
        $ev{outcome} = $ps eq 'paid' ? 'paid' : $ps eq 'unpaid' ? 'processing' : 'ignored';
    }
    elsif ( $OUTCOME{$type} ) {
        return ( undef, "the delivery lacks 'data.object'" ) unless $o;
        $ev{outcome} = $OUTCOME{$type};
    }
    elsif ( $type eq 'charge.refunded' ) {

        # SM1158 ruling 332 (item 2): a refund is started in Odoo and the provider
        # says it happened. The object is the charge; it names the payment, not the
        # attempt, so the record finds the attempt by the payment's id. `refunded`
        # is the TOTAL refunded so far in minor units, `refund_state` full or partial.
        return ( undef, "the delivery lacks 'data.object'" ) unless $o;
        for my $f (qw(payment_intent amount amount_refunded currency)) {
            return ( undef, "the delivery lacks '$f'" ) unless defined $o->{$f} && !ref $o->{$f} && length $o->{$f};
        }
        return ( undef, "the delivery's amounts are not whole numbers" ) unless $o->{amount} =~ /\A[0-9]{1,12}\z/ && $o->{amount_refunded} =~ /\A[0-9]{1,12}\z/;
        return ( undef, "the delivery's payment is not a plain id" ) unless $o->{payment_intent} =~ /\A[A-Za-z0-9_]{1,200}\z/;
        return ( undef, "the delivery's currency is not a code" ) unless $o->{currency} =~ /\A[A-Za-z]{3}\z/;
        @ev{qw(outcome attempt session payment amount currency)} = ( 'refunded', undef, undef, $o->{payment_intent}, $o->{amount} + 0, uc $o->{currency} );
        $ev{refunded}     = $o->{amount_refunded} + 0;
        $ev{refund_state} = $ev{refunded} >= $ev{amount} ? 'full' : 'partial';
        return \%ev;
    }
    else {
        @ev{qw(outcome attempt session payment amount currency)} = ( 'ignored', undef, undef, undef, undef, undef );
        return \%ev;
    }
    my $meta = ref $o->{metadata} eq 'HASH' ? $o->{metadata}{lazysite_payment} : undef;
    my $ref  = $o->{client_reference_id};
    # The attempt this site made: named by both fields, and they agree; one alone
    # is enough, two that disagree name nothing.
    my @named = grep { defined $_ && !ref $_ && /\A[0-9a-f]{32}\z/ } $meta, $ref;
    my %seen  = map  { $_ => 1 } @named;
    $ev{attempt} = @named && keys %seen == 1 ? $named[0] : undef;
    my @pl = map { defined $o->{$_} && !ref $o->{$_} ? $o->{$_} : undef } qw(id payment_intent amount_total currency);
    $ev{session}  = $pl[0];
    $ev{payment}  = $pl[1];
    $ev{amount}   = defined $pl[2] && $pl[2] =~ /\A[0-9]{1,12}\z/ ? $pl[2] + 0 : undef;
    $ev{currency} = defined $pl[3] && $pl[3] =~ /\A[A-Za-z]{3}\z/ ? uc $pl[3]  : undef;
    return ( undef, "the delivery lacks the session's id" ) unless defined $ev{session};
    return \%ev;
}

1;
