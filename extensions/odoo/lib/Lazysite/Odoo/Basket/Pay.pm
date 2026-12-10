package Lazysite::Odoo::Basket::Pay;

# SM1480 decision 5, SM1513 R3, ruling 371 (plan section 8): WHAT THE PAYMENT START TAKES FROM THE BASKET.
#
# A guest's order and access token are a secret lazysite holds (ruling 332), so the payment start does not
# take them from the browser. For a visitor whose basket is a guest quotation on record, the start asks
# `pay.payable` for the record's order with the record's token, as the engine's own parameters, and
# ignores any `order` and `access_token` the request carries. A signed-in person's basket names no order:
# the session binding finds it, as it always did. A visitor with no quotation record is the pay link's
# (SM1480 decision 5): the request's own order and token, as before.
#
# Before a payment is started the quotation is read LIVE, never from the copy: `shop.basket` says, for
# each line, whether it can be had now (free stock is read for each question and never kept). A line
# that cannot is a `stock` refusal by name, with the lines that fell short, never silently absorbed.
# The version the start read replaces the record's, and the copy with it, so the next view is what the
# payment was asked for.
use strict;
use warnings;
use Lazysite::Odoo::Basket        ();
use Lazysite::Odoo::Basket::Store ();
use Lazysite::Odoo::Basket::Copy  ();
use Lazysite::Odoo::Basket::Route ();

# record( $lz, $visitor_key ) -> the visitor's record when its basket is a quotation, else undef.
sub record {
    my ( $lz, $key ) = @_;
    my $id = Lazysite::Odoo::Basket::Store::id_for($key) // return undef;
    my ($rec) = Lazysite::Odoo::Basket::Store::peek( $lz, $id );
    return ref $rec eq 'HASH' && ( $rec->{state} // '' ) eq 'quotation' ? $rec : undef;
}

# engine( $rec ) -> { order, access_token } for a guest quotation, {} for a person's basket. The order is
# the NAME, which is what pay.payable takes; the shop operations take the id (Store::shop_engine).
sub engine {
    my ($rec) = @_;
    return {} unless ref $rec eq 'HASH' && ( $rec->{as} // '' ) eq 'guest' && defined $rec->{order} && defined $rec->{token};
    return { order => $rec->{order}, access_token => $rec->{token} };
}

# check( $docroot, $rec, ctx => {...} ) -> { ok => 1 } | { ok => 1, skipped => 1 } | { ok => 0, kind => 'stock', lines => [...] }
#   | { ok => 0, kind => 'not-found' } | { ok => 0, kind => 'unavailable' }
# `skipped` is a site that names no basket read binding: it has said nothing of stock to read.
sub check {
    my ( $docroot, $rec, %o ) = @_;
    my $conf = Lazysite::Odoo::Basket::Route::conf($docroot);
    my $s    = Lazysite::Odoo::Basket::Route::settings($conf);
    my $acct = ( $rec->{as} // '' ) eq 'account';
    my $role = $acct ? 'member_read' : 'read';
    return { ok => 1, skipped => 1 } unless defined $s->{bindings}{$role} || $Lazysite::Odoo::Basket::CALLER;
    my $r = Lazysite::Odoo::Basket::send_op( $docroot, $s->{bindings}{$role}, $role, {}, ( $acct ? {} : Lazysite::Odoo::Basket::Store::shop_engine($rec) ), mode => 'public', %{ $o{ctx} || {} } );
    unless ( ref $r eq 'HASH' && $r->{ok} && ref $r->{report} eq 'HASH' ) {
        my $f = Lazysite::Odoo::Basket::failure($r);
        return { ok => 0, kind => $f->{kind} eq 'not-found' ? 'not-found' : 'unavailable' };
    }
    my @short = map { { variant => $_->{variant} + 0, reason => ( length( $_->{reason} // '' ) ? "$_->{reason}" : 'out-of-stock' ) } }
        grep { ref $_ eq 'HASH' && !$_->{orderable} } @{ ref $r->{report}{lines} eq 'ARRAY' ? $r->{report}{lines} : [] };
    return @short ? { ok => 0, kind => 'stock', lines => \@short } : { ok => 1 };
}

# settle( $lz, $key, $version ) - the version the start read is the record's, and the copy is dropped.
sub settle {
    my ( $lz, $key, $version ) = @_;
    return Lazysite::Odoo::Basket::Copy::refresh( $lz, key => $key, version => $version );
}

1;
