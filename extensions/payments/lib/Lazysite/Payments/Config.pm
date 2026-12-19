package Lazysite::Payments::Config;

# SM1158 S1: THE PAYMENTS EXTENSION'S CONFIGURATION, read once, whole, or refused.
#
# lazysite/payments.conf holds `key: value` lines (the extension's
# `config_file`, written by the Extensions page's save). Only the keys the
# slices S1-S4 read are declared; each later slice adds its own.
#
# A VALUE THE FILE HOLDS THAT IS NOT ONE OF THE KEY'S VALUES IS A FAULT, NOT A
# DEFAULT (ruling 206): load() refuses by naming the key, and the endpoint, the
# actions and `lazysite check` say so. A guess at what the operator meant would
# be a guess about where money goes. The save-time validators (validate_*, named
# by the descriptor's fields) say the same words to the operator on the form.
#
#   payments_provider             the one provider in use                 stripe
#   payments_mode                 test | live                             test
#   payments_return_page          the site page the visitor comes back to /payment
#   payments_signature_tolerance  seconds either way, 60 to 600           300
#   payments_rate_per_visitor_hour  payment starts per visitor per hour   10
#   payments_rate_per_hour        payment starts per site per hour        200
#   payments_keep_days            how long attempt records are kept       400
#   payments_provider_timeout     seconds a call to the provider may take 20
#                                 before it is given up (1 to 60; SM1515 R2)
#
# THE FIXED ORDER (S4, "a fixed order for now"; S5 replaces it with the
# order Odoo answers for): the one thing a start may pay for is configured, and
# a request never names an amount or a currency (T11):
#
#   payments_order_reference      the one reference a start accepts       (none)
#   payments_order_amount         its amount, whole minor units           (none)
#   payments_order_currency       its ISO 4217 code                       (none)
use strict;
use warnings;
use Lazysite::Util qw(cannot_read);

our %DEFAULT = (
    payments_provider              => 'stripe',
    payments_mode                  => 'test',
    payments_return_page           => '/payment',
    payments_signature_tolerance   => 300,
    payments_rate_per_visitor_hour => 10,
    payments_rate_per_hour         => 200,
    payments_keep_days             => 400,
    payments_provider_timeout      => 20,
);

# SM1158 S5-S7 (OOM pay-48, 2026-11-30): THE ODOO SIDE. Three bindings (handlers
# of type odoo) name the operations, and three numbers name what the books post
# to. NONE HAS A DEFAULT: a site that has not chosen its postings starts no
# payment (the start names the missing key), because a guess at a journal is a
# guess at where money goes (ruling 328).
#
#   payments_order_binding    the binding that runs pay.payable (A1)     (none)
#   payments_handoff_binding  the binding that runs pay.settle (A2)      (none)
#   payments_choices_binding  the binding that runs pay.choices          (none)
#   payments_provider_id      the Odoo payment.provider id               (none)
#   payments_journal_id       the account.journal id the payment posts to (none)
#   payments_payment_method_line_id  the account.payment.method.line id  (none)
#   payments_confirm_binding  the binding that runs shop.confirm_paid, or shop.confirm on boom 0.62 (SM1480, ruling 372)  (none)
#   payments_oversold_assign_to  the Odoo login an oversold order's activity is assigned to       (blank: Odoo's own)
#   payments_confirm_notify   send Odoo's order confirmation mail at paid: on or off            (off)
#   payments_link_binding     the binding that runs pay.link, for staff to make a pay link (SM1480)  (none)
#   payments_pay_page         the site's pay page path the link opens                            /pay
#
# The order binding and the fixed order are two ways to say what a start pays
# for, and a site has one: both set is a fault.
our @ODOO_KEYS = qw(payments_order_binding payments_handoff_binding payments_choices_binding
    payments_provider_id payments_journal_id payments_payment_method_line_id
    payments_confirm_binding payments_oversold_assign_to payments_confirm_notify
    payments_link_binding payments_pay_page);
our @POSTING_KEYS = qw(payments_provider_id payments_journal_id payments_payment_method_line_id);

sub posting_keys { return @POSTING_KEYS }

our @KEYS = ( sort( keys %DEFAULT ), qw(payments_order_reference payments_order_amount payments_order_currency), @ODOO_KEYS );

sub conf_file { my ($lz) = @_; return "$lz/payments.conf" }

# ( $hashref, '' ) or ( undef, why ). The hashref holds every key, defaults
# applied, the order keys undef when not set.
sub load {
    my ($lz) = @_;
    my $path = conf_file($lz);
    my %kv;
    if ( open my $fh, '<:utf8', $path ) {
        while ( my $l = <$fh> ) {
            chomp $l;
            $l =~ s/^\s+|\s+$//g;
            next if $l =~ /^#/ || !length $l;
            my ( $k, $v ) = split /\s*:\s*/, $l, 2;
            $kv{$k} = $v // '' if defined $k && length $k;
        }
        close $fh;
    }
    elsif ( !$!{ENOENT} ) {
        cannot_read( 'the payments extension config', $path );
        return ( undef, 'the payments config exists and cannot be read by this process; see the event log' );
    }
    my %c;
    for my $k (@KEYS) {
        my $v = $kv{$k};
        if ( !defined $v || !length $v ) {
            $c{$k} = $DEFAULT{$k};
            next;
        }
        my $why = _check( $k, $v );
        return ( undef, "$k: $why" ) if length $why;
        $c{$k} = $v;
    }
    # the three order keys stand or fall together
    my $set = grep { defined $c{$_} } qw(payments_order_reference payments_order_amount payments_order_currency);
    return ( undef, 'payments_order_reference, payments_order_amount and payments_order_currency are set together or not at all' )
        if $set && $set != 3;
    return ( undef, 'payments_order_binding and the fixed order (payments_order_reference) are two ways to say what a start pays for; set one' )
        if $set && defined $c{payments_order_binding};
    return ( \%c, '' );
}

# The postings a hand-off and a start need, each a whole number: the names of the
# keys not set, in order. A start names the first; the hand-off is flagged when
# any is missing. [] when all three are set.
sub missing_postings {
    my ($cfg) = @_;
    return [ grep { !defined $cfg->{$_} || !length $cfg->{$_} } @POSTING_KEYS ];
}

# '' when the value is one the key may hold, else the sentence saying why not.
sub _check {
    my ( $k, $v ) = @_;
    return _in( $v, qw(test live) ) if $k eq 'payments_mode';
    return _provider($v)            if $k eq 'payments_provider';
    return _return_page($v)         if $k eq 'payments_return_page';
    return _int( $v, 60, 600 )      if $k eq 'payments_signature_tolerance';
    return _int( $v, 1, 100000 )    if $k =~ /\Apayments_rate_per_(?:visitor_)?hour\z/;
    return _int( $v, 7, 3650 )      if $k eq 'payments_keep_days';
    return _int( $v, 1, 60 )        if $k eq 'payments_provider_timeout';
    return _reference($v)           if $k eq 'payments_order_reference';
    return _int( $v, 1, 99999999 )  if $k eq 'payments_order_amount';
    return _currency($v)            if $k eq 'payments_order_currency';
    return _binding($v) if $k =~ /\Apayments_(?:order|handoff|choices|confirm|link)_binding\z/;
    return _pay_page($v) if $k eq 'payments_pay_page';
    return _login($v)    if $k eq 'payments_oversold_assign_to';
    return _onoff($v)    if $k eq 'payments_confirm_notify';
    return _int( $v, 1, 99999999 ) if $k =~ /\Apayments_(?:provider|journal|payment_method_line)_id\z/;
    return "is not a key of this extension";
}

sub _in {
    my ( $v, @ok ) = @_;
    return ( grep { $_ eq $v } @ok ) ? '' : 'must be one of ' . join( ', ', @ok );
}

sub _int {
    my ( $v, $lo, $hi ) = @_;
    return "must be a whole number from $lo to $hi" unless $v =~ /\A[0-9]{1,9}\z/ && $v >= $lo && $v <= $hi;
    return '';
}

sub _provider {
    my ($v) = @_;
    require Lazysite::Payments::Provider;
    my ( $class, $why ) = Lazysite::Payments::Provider::class_for($v);
    return defined $class ? '' : $why;
}

# The page the visitor comes back to: a path on this site, never a URL.
sub _return_page {
    my ($v) = @_;
    return 'must be a path on this site, such as /payment'
        unless $v =~ m{\A/(?:[A-Za-z0-9._~-]+(?:/[A-Za-z0-9._~-]+)*)?\z} && $v !~ m{/\.\.?(?:/|\z)};
    return '';
}

# The pay page path: the shape pay.link requires - starts with /, no query, fragment, space or control character.
sub _pay_page {
    my ($v) = @_;
    return 'must be a path on this site, such as /pay: it starts with / and has no query, fragment, space or control character, and is at most 512 characters'
        if length $v > 512 || $v !~ m{\A/[^?#\s\x00-\x1f\x7f]*\z};
    return '';
}

sub _reference {
    my ($v) = @_;
    return 'must be 1 to 64 letters, digits, - _ . or /' unless $v =~ m{\A[A-Za-z0-9][A-Za-z0-9._/-]{0,63}\z};
    return '';
}

sub _binding {
    my ($v) = @_;
    return 'must be the id of an Odoo binding: letters, digits, - and _' unless $v =~ /\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z/;
    return '';
}

# An Odoo login: one line of at most 128 characters, no control character, no : or , (the service login's rule).
sub _login {
    my ($v) = @_;
    return 'must be an Odoo login: one line of at most 128 characters, with no : or , in it'
        if length $v > 128 || $v =~ /[\x00-\x1f\x7f:,]/ || $v =~ /\A\s|\s\z/;
    return '';
}

sub _onoff {
    my ($v) = @_;
    return 'must be on or off' unless $v =~ /\A(?:on|off|1|0|true|false|yes|no)\z/i;
    return '';
}

# 1 when a payments_confirm_notify value says on.
sub notify_on { my ($v) = @_; return defined $v && $v =~ /\A(?:on|1|true|yes)\z/i ? 1 : 0 }

sub _currency {
    my ($v) = @_;
    return 'must be a three-letter ISO 4217 code, such as EUR' unless $v =~ /\A[A-Za-z]{3}\z/;
    return '';
}

# LIVE OVER PLAIN HTTP IS REFUSED (developer decision, 2026-11-17). The engine has
# no request-scheme helper of its own: every place that must know a request is
# secure (a Secure cookie, the DAV refusal) reads $ENV{HTTPS}, which the web
# server sets for a TLS request and which a TLS-terminating proxy must set for the
# engine to see it. This is that same test, taken as a parameter so a caller and a
# test say which request it is. '' when the mode may run, else the sentence.
sub scheme_refusal {
    my ( $cfg, $https ) = @_;
    return '' unless ref $cfg eq 'HASH' && ( $cfg->{payments_mode} // '' ) eq 'live';
    return '' if $https;
    return 'payments_mode is live and this request is not over https; a TLS front end must set HTTPS for the engine to know it is secured';
}

# The save-time validators the descriptor's fields name (the Extensions page
# calls each as validate_x( $value, $lazysite_dir ) and refuses on a sentence).
sub validate_mode      { return _check( 'payments_mode',                $_[0] ) }
sub validate_provider  { return _check( 'payments_provider',            $_[0] ) }
sub validate_return    { return _check( 'payments_return_page',         $_[0] ) }
sub validate_tolerance { return _check( 'payments_signature_tolerance', $_[0] ) }
sub validate_rate      { return _check( 'payments_rate_per_hour',       $_[0] ) }
sub validate_keep      { return _check( 'payments_keep_days',           $_[0] ) }
sub validate_timeout   { return _check( 'payments_provider_timeout',    $_[0] ) }
sub validate_reference { return _check( 'payments_order_reference',     $_[0] ) }
sub validate_amount    { return _check( 'payments_order_amount',        $_[0] ) }
sub validate_currency  { return _check( 'payments_order_currency',      $_[0] ) }
sub validate_binding   { return _binding( $_[0] ) }
sub validate_odoo_id   { return _int( $_[0], 1, 99999999 ) }
sub validate_login     { return _login( $_[0] ) }
sub validate_onoff     { return _onoff( $_[0] ) }
sub validate_pay_page  { return _pay_page( $_[0] ) }

1;
