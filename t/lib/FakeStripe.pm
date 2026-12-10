package FakeStripe;

# SM1158 S2: THE FAKE STRIPE of the test plan. A transport injected into
# Lazysite::Payments::Stripe ($TRANSPORT): it answers create, expire and
# retrieve from fixtures built from the request, records every request it was
# sent (method, path, query, form fields, headers), and can be told to fail,
# time out, redirect, answer an error, or answer a body missing a field. No
# test reaches a network.
#
# It also builds what Stripe would send to the webhook: an event body, and the
# Stripe-Signature header for it, signed in the test with Digest::SHA.
use strict;
use warnings;
use JSON::PP    ();
use Digest::SHA qw(hmac_sha256_hex);
use Exporter 'import';
our @EXPORT_OK = qw(signed_header event_json);

sub new {
    my ( $class, %o ) = @_;
    return bless { requests => [], n => 0, tweak => undef, fail => undef, %o }, $class;
}

# The code ref to put in $Lazysite::Payments::Stripe::TRANSPORT.
sub transport {
    my ($self) = @_;
    return sub { return $self->handle( $_[0] ) };
}

sub requests     { return @{ $_[0]{requests} } }
sub last_request { return $_[0]{requests}[-1] }

# $fake->tweak( sub { my ( $kind, $answer, $request ) = @_; ...; return $answer } )
# changes the fixture answer (a hash, as JSON will carry it) before it is sent;
# return undef for no answer. (A raw response, a redirect or an error status, is ->fail.)
sub tweak { $_[0]{tweak} = $_[1]; return $_[0] }

# $fake->session( 'cs_x', status => 'complete', payment_status => 'paid', payment_intent => 'pi_x', ... )
# says what the provider answers when that session is read (the default is an open, unpaid one).
sub session { my ( $self, $id, %f ) = @_; $self->{sessions}{$id} = {%f}; return $self }

# $fake->delay(30): the provider takes that many SECONDS to answer. Nothing sleeps: a call whose
# `timeout` (the site's setting, sent with the request) is below it gets what a timed-out agent gets.
sub delay { $_[0]{delay} = $_[1]; return $_[0] }

# Fail the next calls: 'timeout' (no answer), or { status => 302, ... } as is.
sub fail { $_[0]{fail} = $_[1]; return $_[0] }

sub _form {
    my ($s) = @_;
    my %f;
    for my $pair ( split /&/, $s // '' ) {
        my ( $k, $v ) = split /=/, $pair, 2;
        s/%([0-9A-F]{2})/chr hex $1/ge for $k, $v;
        $f{$k} = $v;
    }
    return \%f;
}

sub handle {
    my ( $self, $req ) = @_;
    my ( $path, $query ) = $req->{url} =~ m{\Ahttps://api\.stripe\.com(/[^?]*)(?:\?(.*))?\z} or die "FakeStripe: a request to a host that is not the provider's: $req->{url}\n";
    my %rec = ( method => $req->{method}, path => $path, query => _form($query), form => _form( $req->{body} ),
        headers => { %{ $req->{headers} } }, url => $req->{url}, timeout => $req->{timeout} );
    push @{ $self->{requests} }, \%rec;
    return $self->{fail} if ref $self->{fail} eq 'HASH';
    return { error => 'timeout' } if ( $self->{fail} // '' ) eq 'timeout';
    return { error => 'timeout' } if defined $self->{delay} && defined $req->{timeout} && $self->{delay} > $req->{timeout};
    my ( $kind, $answer );
    my $n = ++$self->{n};
    if ( $req->{method} eq 'POST' && $path eq '/v1/checkout/sessions' ) {
        my $f = $rec{form};
        $kind   = 'create';
        $answer = {
            id             => "cs_test_fake$n", object => 'checkout.session',
            url            => "https://checkout.stripe.com/c/pay/cs_test_fake$n",
            amount_total   => $f->{'line_items[0][price_data][unit_amount]'} + 0,
            currency       => $f->{'line_items[0][price_data][currency]'},
            payment_status => 'unpaid', status => 'open', mode => 'payment',
            client_reference_id => $f->{client_reference_id}, metadata => { lazysite_payment => $f->{'metadata[lazysite_payment]'} },
        };
    }
    elsif ( $req->{method} eq 'POST' && $path =~ m{\A/v1/checkout/sessions/(cs_[A-Za-z0-9_]+)/expire\z} ) {
        $kind   = 'expire';
        $answer = { id => $1, object => 'checkout.session', status => 'expired' };
    }
    elsif ( $req->{method} eq 'GET' && $path =~ m{\A/v1/checkout/sessions/(cs_[A-Za-z0-9_]+)\z} ) {
        $kind = 'session';
        $answer = { id => $1, object => 'checkout.session', status => 'open', payment_status => 'unpaid', amount_total => 1999, currency => 'eur',
            livemode => JSON::PP::false(), payment_intent => undef, %{ $self->{sessions}{$1} || {} } };
    }
    elsif ( $req->{method} eq 'GET' && $path =~ m{\A/v1/payment_intents/(pi_[A-Za-z0-9_]+)\z} ) {
        $kind   = 'retrieve';
        $answer = {
            id => $1, object => 'payment_intent', amount => 1999, currency => 'eur', status => 'succeeded', livemode => JSON::PP::false(),
            latest_charge => { id => "ch_fake$n", created => 1_700_000_000,
                balance_transaction => { id => "txn_fake$n", fee => 88, currency => 'eur', net => 1911 } },
        };
    }
    else { return { status => 404, body => JSON::PP::encode_json( { error => { type => 'invalid_request_error', code => 'resource_missing' } } ) } }
    if ( $self->{tweak} ) {
        my $r = $self->{tweak}->( $kind, $answer, \%rec );
        return undef unless defined $r;
        $answer = $r;
    }
    return { status => 200, headers => {}, body => JSON::PP->new->canonical->encode($answer) };
}

# An event body as Stripe would send it, for the webhook.
sub event_json {
    my (%o)  = @_;
    my $type = $o{type} // 'checkout.session.completed';
    my $obj = { id => $o{session} // 'cs_test_fake1', object => 'checkout.session', amount_total => $o{amount} // 1999, currency => $o{currency} // 'eur',
        payment_status => $o{payment_status} // 'paid', payment_intent => $o{payment} // 'pi_fake1',
        client_reference_id => $o{attempt} // ( '0' x 32 ), metadata => { lazysite_payment => $o{attempt} // ( '0' x 32 ) } };
    delete @$obj{qw(client_reference_id metadata)} if $o{no_attempt};
    if ( $type eq 'charge.refunded' ) {
        $obj = { id => $o{charge} // 'ch_fake1', object => 'charge', amount => $o{amount} // 1999, amount_refunded => $o{refunded} // ( $o{amount} // 1999 ),
            currency => $o{currency} // 'eur', payment_intent => $o{payment} // 'pi_fake1', refunded => JSON::PP::true() };
    }
    my $ev = { id => $o{id} // 'evt_fake1', object => 'event', api_version => '2025-01-01', created => $o{created} // 1_700_000_000,
        livemode => ( $o{livemode} ? JSON::PP::true() : JSON::PP::false() ), type => $type, data => { object => $obj } };
    return JSON::PP->new->canonical->encode($ev);
}

# The Stripe-Signature header for $body at time $t, under $secret. More than one
# secret signs it as Stripe does while a secret is being rolled.
sub signed_header {
    my ( $body, $t, @secrets ) = @_;
    return "t=$t," . join ',', map { 'v1=' . hmac_sha256_hex( "$t.$body", $_ ) } @secrets;
}

1;
