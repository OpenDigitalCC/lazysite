package Lazysite::Odoo::Basket;

# SM1480 decision 4, ruling 371 (plan sections 4, 5 and 11): THE BASKET'S SIDE OF THE
# OOM WIRE. Everything the basket asks of Odoo goes through `send_op` below, which runs
# a binding the site names (a handler of type odoo, by the `basket_binding_*` settings)
# through Lazysite::Odoo::call - the one function that sends - so the gate, the caps,
# the call record and the connection are the Odoo extension's, not copied here. It is
# the shape of Lazysite::Payments::Oom::_send, and its test seam is the same.
#
# THE ROLES, each an OOM shop or pay operation (boom shop 1.9.0, pay 1.2.0):
#
#   create         shop.guest_basket  lines, name, email, street, street2, city, zip, country,
#                                     phone; answers `order`, `name`, `access_token` once
#   member_create  shop.basket_from   the signed-in person's lines; rows it held are named
#   set            shop.line          a guest's line (order + access_token are the engine's)
#   member_set     shop.line          a signed-in person's line
#   read           shop.basket        a guest's basket (order + access_token the engine's)
#   member_read    shop.basket        a signed-in person's basket
#   price          shop.product       a template's price at a quantity (pre-contact lines)
#   bands          shop.availability  name, band, orderable, reason for up to 200 variants
#   payable        pay.payable        the version (the payments setting names its binding)
#
# THE SECRET THIS WIRE CARRIES is a guest's `access_token`: it goes to Odoo as the
# engine's parameter (Lazysite::Odoo::Binding::ENGINE_PARAMS, ENGINE_SECRET) and comes
# back once, in the answer to shop.guest_basket. It is held in the store's record and
# nowhere else; no function here logs, returns to a page, or records it.
#
# FOR TESTS ONLY: $CALLER is a code ref standing in for Lazysite::Odoo::call, called as
# ( $role, \%input, \%engine_params, \%ctx ) and answering what Lazysite::Odoo::call
# answers (t/lib/FakeOomShop.pm). Nothing in production sets it.
use strict;
use warnings;
use Lazysite::Timing ();

our $CALLER;

# send_op( $docroot, $binding, $role, \%input, \%engine, %ctx ) -> what Lazysite::Odoo::call answers
sub send_op {
    my ( $docroot, $binding, $role, $input, $engine, %ctx ) = @_;

    # the phase says where the time went: `call` is Odoo's and the engine's, never ours
    Lazysite::Timing::to('call');
    my $r = _send( $docroot, $binding, $role, $input, $engine, %ctx );
    Lazysite::Timing::to('render');
    return $r;
}

sub _send {
    my ( $docroot, $binding, $role, $input, $engine, %ctx ) = @_;
    return $CALLER->( $role, $input, $engine, \%ctx ) if $CALLER;
    return { ok => 0, kind => 'no-binding', error => "no Odoo binding is set for the basket's $role" } unless defined $binding && length $binding;
    require Lazysite::Odoo;
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $docroot;
    my ( $b, $why ) = Lazysite::Odoo::find_binding($binding);
    return { ok => 0, kind => 'no-binding', error => $why } unless $b;

# a signed-in person's calls run as that person, as the endpoint runs a session binding: the
# member_* roles, and pay.payable when it has no order of its own to find
    my $acts = $role =~ /\Amember_/ || ( $role eq 'payable' && !( $engine && defined $engine->{order} ) );
    if ( $acts && length( $ctx{odoo_session} // '' ) ) { %ctx = ( %ctx, mode => 'authenticated', csrf_visitor_key => $ctx{visitor_key} ) }
# SM1513 (plan 4.8): a basket role is never kept by the read cache, whatever its binding names: a quotation is read live
    return Lazysite::Odoo::call( $b, $input, %ctx, no_readcache => 1, ( $engine && %$engine ? ( engine_params => $engine ) : () ) );
}

# What a write answered in its change's `returned` (the first that is a hash): the
# order's name and, for a guest, its access token. {} when there is none.
sub returned {
    my ($r) = @_;
    return {} unless ref $r eq 'HASH' && ref $r->{result} eq 'HASH' && ref $r->{result}{changes} eq 'ARRAY';
    for my $c ( @{ $r->{result}{changes} } ) {
        return $c->{returned} if ref $c eq 'HASH' && ref $c->{returned} eq 'HASH';
    }
    return {};
}

# The refusal codes of the shop pack that mean "a line cannot be had": they become the
# route's `stock` kind and the basket's own notice, never Odoo's words.
our %STOCK_CODE = (
    'no-longer-available' => 1,
    'out-of-stock'        => 1,
    'insufficient-stock'  => 1,
);

# The refusal codes that say the quotation is not this visitor's basket any more.
our %GONE_CODE = (
    'not-yours'       => 1,
    'not-a-basket'    => 1,
    'no-basket'       => 1,
    'not-found'       => 1,
    'cancelled'       => 1,
    'expired'         => 1,
    'not-a-quotation' => 1,
);

# failure( $answer ) -> { kind, code } : what a failed call means to the basket.
#   stock       a line cannot be had (code names which)
#   quantity    the quantity is not a multiple of the unit's rounding
#   not-found   the quotation is no longer this visitor's basket
#   invalid     OOM refused the parameters (`usage`)
#   unavailable anything else: Odoo or OOM cannot be reached, or refused for a reason of its own
sub failure {
    my ($r) = @_;
    return { kind => 'unavailable' } unless ref $r eq 'HASH';
    my $code = defined $r->{code} && !ref $r->{code} && $r->{code} =~ /\A[a-z][a-z0-9_-]{0,40}\z/ ? $r->{code} : '';
    return { kind => 'stock',       code => $code } if $STOCK_CODE{$code};
    return { kind => 'quantity',    code => $code } if $code eq 'quantity';
    return { kind => 'not-found',   code => $code } if $GONE_CODE{$code};
    return { kind => 'invalid',     code => $code } if $code eq 'usage';
    return { kind => 'unavailable', ( length $code ? ( code => $code ) : () ) };
}

1;
