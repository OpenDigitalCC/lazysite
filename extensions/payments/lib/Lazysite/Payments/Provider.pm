package Lazysite::Payments::Provider;

# SM1158 S2 (R1): THE PROVIDER SEAM. One module per provider, behind one
# interface; Stripe is the first and the only one. Everything the extension
# knows about a provider's wire - its endpoints, its field and event names, its
# key prefixes, its signature header - is in that provider's module and nowhere
# else (t/lint/670), so a second provider is a second module and no other file
# changes.
#
# A provider module is Lazysite::Payments::<Id> (Id: the provider's id,
# upper-cased first letter), and answers these class methods:
#
#   id                                 the provider's id ('stripe')
#   secret_name( $mode, $kind )        the name of the secret held for a mode
#                                      (test|live) and kind (secret|webhook)
#   key_ok( $mode, $kind, $value )     ( 1, '' ) or ( 0, why ): the value belongs
#                                      in that slot (a live key never runs in
#                                      test mode, nor the reverse)
#   create_session( %a )               start a hosted payment for an order
#                                      -> { ok, session, url, amount, currency }
#   expire_session( %a )               end an open one -> { ok, session }
#   retrieve_payment( %a )             the facts of a payment, with its fees
#                                      -> { ok, payment, amount, currency, fee, ... }
#                                      (each call answers { ok => 0, kind, error } on a refusal)
#   retrieve_session( %a )             what became of a hosted payment, asked of the provider
#                                      -> { ok, session, state (paid|processing|expired|open),
#                                         payment, amount, currency, livemode, attempt }
#                                      (the sweep of attempts left open; SM1158 S6)
#   handoff_fields( %a )               the fields of the Odoo operation that records a payment,
#                                      in that operation's words, from the seam's (S6)
#   (these two are asked with ->can: a provider without them has no sweep and no hand-off)
#   signature_env                      the name of the request variable the signature
#                                      header arrives in (a CGI: HTTP_<NAME>)
#   verify_webhook( %a )               ( 1, '', $mode ) or ( 0, reason ): the signature,
#                                      and the mode whose secret verified it
#   parse_event( $raw )                the delivery, normalised (below), or ( undef, why )
#   redirect_ok( $url )                1 when the URL is on a host the provider
#                                      declares for the visitor's hosted page
#
# A NORMALISED EVENT is what the rest of the extension reads, with no provider
# name in it: { id, livemode (0|1), created (epoch), outcome, kind, attempt,
# session (the provider's id for the hosted payment), payment, amount, currency },
# where `outcome` is one of paid,
# processing, failed, expired (the attempt's states it moves) or ignored (any
# other event, `kind` carrying the provider's own name for it, for the record).
use strict;
use warnings;

my $ID = qr/\A[a-z][a-z0-9]{0,15}\z/;

my @REQUIRED = qw(id secret_name key_ok create_session expire_session retrieve_payment
    verify_webhook parse_event redirect_ok signature_env);

# ( $class, '' ) or ( undef, why ). The class is loaded and checked against the
# interface; an id that is not a lower-case word, or names no module, is refused.
sub class_for {
    my ($id) = @_;
    return ( undef, 'must name a provider: a lower-case word' ) unless defined $id && !ref $id && $id =~ $ID;
    my $class = 'Lazysite::Payments::' . ucfirst $id;
    ( my $file = "$class.pm" ) =~ s{::}{/}g;
    my $loaded = eval { require $file; 1 };
    return ( undef, "'$id' is not a provider this extension has" ) unless $loaded && $class->can('id');
    my @missing = grep { !$class->can($_) } @REQUIRED;
    return ( undef, "the '$id' provider does not answer " . join( ', ', @missing ) ) if @missing;
    return ( $class, '' );
}

1;
