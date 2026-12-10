#!/usr/bin/perl

# SM1158 S4: THE PAYMENTS ENDPOINT - a visitor starts a card payment, the
# provider's signed notice says what was paid, and the return page asks what
# became of it.
#
# ITS OWN ENDPOINT, as the Odoo one is, so the webhook's unauthenticated door is
# not a branch of an endpoint with a session-authenticated one.
#
#   GET  ?csrf=1             the visitor token (minting the visitor cookie if there
#                            is none) and, for a signed-in account, the session one
#   POST ?start=1            start a payment. A JSON body {order, visitor_token}
#                            is answered {ok, url}; a form post (order,
#                            visitor_token fields) is answered 303 to the URL.
#                            THE AMOUNT AND THE CURRENCY ARE NEVER IN THE REQUEST.
#                            With payments_order_binding (S5) the order, the amount,
#                            the currency and the quotation's version are what Odoo's
#                            pay.payable answers for the order and token the request
#                            names (a wrong token is `not-found`, as a missing order
#                            is); an order Odoo says cannot be paid is `not-payable`,
#                            a request carrying a stale `version` is `changed`, and a
#                            site with no postings set is refused naming the setting.
#                            Without one there is a FIXED ORDER, the one reference,
#                            amount and currency set in payments.conf
#                            (payments_order_reference / _amount / _currency); a
#                            request may name that reference or none, and any
#                            other is `not-found`. The visitor goes to the URL the
#                            provider returned, and only if it is on the host the
#                            provider module declares.
#   GET  ?status=<attempt>   what became of an attempt, as a CODE for the return
#                            page: paid, processing, cancelled, expired, failed,
#                            refused or unknown. `&cancelled=1` (the cancel link's
#                            flag) chooses `cancelled` over `processing` for an
#                            attempt the provider has not yet reported on, and
#                            never changes the record. The page shows the record,
#                            never the query: nothing of the request is echoed.
#   POST ?webhook=<provider> the provider's signed notice. PUBLIC, NO SESSION, NO
#                            TOKEN: authenticated by its signature alone, read by
#                            the kit's read_signed_body (the provider module
#                            does the check; t/lint/351 lets this route go without
#                            post_guard and nothing else). ADR 0007: a new
#                            unauthenticated door, docs/SECURITY.md.
#
# IT IS OFF UNLESS THE EXTENSION IS ON (contract extension). A configuration the
# engine cannot read whole, a live mode over plain http, and a secret in the wrong
# slot are refusals (payments-config, 503), never a guess.

use strict;
use warnings;
use JSON::PP    ();
use Time::HiRes ();

BEGIN {
    require Cwd;
    require File::Basename;
    # SM1078: then the docroot's ../lib, where install.pl puts it whatever
    # --cgibin was (one rule in every script a cgi-bin runs, t/lint/263).
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    my $doc = $ENV{DOCUMENT_ROOT} || $ENV{REDIRECT_DOCUMENT_ROOT} || '';
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib", ( length $doc ? "$doc/../lib" : () ) ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
# SM1144, SM1515 R4: the stopwatch, after the lib search so its load phase covers what is loaded below.
    require Lazysite::Timing;
    # SM1369 X7: the extension's own modules are in its payload lib, beside the
    # descriptor in the extensions/ next to that lib, on @INC by the X1 rule.
    require Lazysite::Extensions;
    my $root = Lazysite::Extensions::engine_root();
    Lazysite::Extensions::add_payload_lib( Lazysite::Extensions::extensions_dir($root) . '/payments.pl' )
        if defined $root;
}

# File-scope state is set before the line that runs main() (n981, t/lint/675).
our $ID = 'payments';    # the extension's id: its visitor cookie and token are its own
our $WEBHOOK_CAP = 256 * 1024;    # the largest delivery read (413 over it)
our $START_CAP   = 16 * 1024;     # the largest start request read

exit main() if !caller;

# Headers set for this response before the body - the visitor cookie, when one
# is minted. Reset at the top of every request.
our @EXTRA;

sub reply {
    my ( $status, $data ) = @_;
    my $body = JSON::PP->new->utf8->canonical->encode($data);
    binmode STDOUT;
    print "Status: $status\r\n";
    print "Content-Type: application/json; charset=utf-8\r\n";
    # What an answer says depends on who asks and what became of their payment:
    # never cached by anything.
    print "Cache-Control: no-store\r\n";
    my $tm = Lazysite::Timing::header_line(); # SM1515 R4: shown to an operator, or when the site says server_timing: on
    print "$tm\r\n" if length $tm;
    print "$_\r\n" for @EXTRA;
    print 'Content-Length: ' . length($body) . "\r\n\r\n";
    print $body;
    return 0;
}

# 303 to $url, for a form post.
sub see_other {
    my ($url) = @_;
    binmode STDOUT;
    print "Status: 303 See Other\r\n";
    print "Location: $url\r\n";
    print "Cache-Control: no-store\r\n";
    my $tm = Lazysite::Timing::header_line();
    print "$tm\r\n" if length $tm;
    print "$_\r\n" for @EXTRA;
    print "Content-Length: 0\r\n\r\n";
    return 0;
}

# A refusal's status comes from its kind, by the one map every surface uses. This
# extension's own kind (payments-config) is its declaration's, read from the
# site's extension index, so the map is mirrored here before it is asked.
sub refuse {
    my ($r) = @_;
    require Lazysite::Manager::Common;
    require Lazysite::Extensions::Hooks;
    require Lazysite::Paths;
    my $docroot = $ENV{DOCUMENT_ROOT} // '';
    Lazysite::Extensions::Hooks::mirror( Lazysite::Paths::lazysite_dir($docroot), 'light' ) if length $docroot;
    return reply( Lazysite::Manager::Common::refusal_status( $r->{kind} ), $r );
}

sub _query {
    my %q;
    for my $pair ( split /&/, ( $ENV{QUERY_STRING} // '' ) ) {
        my ( $k, $v ) = split /=/, $pair, 2;
        next unless defined $k && length $k;
        for ( $k, $v ) {
            next unless defined;
            tr/+/ /;
            s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
        }
        $q{$k} = $v // '';
    }
    return \%q;
}

sub main {
    local @EXTRA = ();
# SM1515 R4: Stripe's share is its own phase (`provider`, described as the provider's id),
# apart from `call` (Odoo's), so the two budgets are read separately.
    Lazysite::Timing::register_phases('provider');
    Lazysite::Timing::begin();
    my $docroot = $ENV{DOCUMENT_ROOT} // '';
    return reply( '500 Internal Server Error', { ok => 0, kind => 'internal', error => 'no document root' } )
        unless length $docroot && -d $docroot;
    my $method = $ENV{REQUEST_METHOD} // 'GET';
    return reply( '405 Method Not Allowed', { ok => 0, kind => 'invalid', error => 'this endpoint takes GET to read and POST to act' } )
        unless $method eq 'GET' || $method eq 'POST';

    no warnings 'once';
    require Lazysite::Manager::Extensions;
    require Lazysite::Paths;
    local $Lazysite::Manager::Extensions::DOCROOT = $docroot;
    return refuse( { ok => 0, kind => 'disabled', error => 'The payments extension is disabled. A sysop can enable it on the Extensions page.' } )
        unless Lazysite::Manager::Extensions::extension_enabled('extensions/payments.pl');

    require Lazysite::Endpoint;    # the request kit
    my $lz = Lazysite::Paths::lazysite_dir($docroot);
    Lazysite::Timing::configure($lz);
    my $q = _query();

    # The webhook is its own door: no session, no cookie, no token, and nothing of
    # a visitor is read for it.
    if ( defined $q->{webhook} ) {
        return reply( '405 Method Not Allowed', { ok => 0, kind => 'invalid', error => 'a delivery is a POST' } ) unless $method eq 'POST';
        return _webhook( $docroot, $lz, $q->{webhook} );
    }
    return _status( $lz, $q ) if $method eq 'GET' && defined $q->{status};

    # THE IDENTITY, verified here (SM411): the session cookie, else a visitor.
    Lazysite::Timing::to('identity');
    require Lazysite::Auth::Session;
    local $Lazysite::Auth::Session::LAZYSITE_DIR = $lz;
    my ($session) = Lazysite::Auth::Session::verify_session_cookie();
    my $user      = ( ref $session eq 'HASH' ) ? ( $session->{user} // '' ) : '';
    my $visitor = Lazysite::Endpoint::visitor_key( $docroot, $ID, $ENV{HTTP_COOKIE} // '' );
    Lazysite::Timing::to('render');

    return _csrf( $docroot, $user, $visitor ) if $method eq 'GET' && ( $q->{csrf} // '' ) eq '1';
    return _start( $docroot, $lz, $user, $visitor ) if $method eq 'POST' && ( $q->{start} // '' ) eq '1';
    return reply( '400 Bad Request',
        { ok => 0, kind => 'invalid', error => 'name a route: ?csrf=1, ?start=1, ?status=<attempt> or ?webhook=<provider>' } );
}

# ---- ?csrf=1 -----------------------------------------------------------------

sub _csrf {
    my ( $docroot, $user, $visitor ) = @_;
    unless ($visitor) {
        my ( $key, $cookie ) = Lazysite::Endpoint::visitor_mint( $docroot, $ID );
        return refuse( { ok => 0, kind => 'unavailable', error => 'a visitor key cannot be made on this host' } ) unless $key;
        $visitor = $key;
        push @EXTRA, Lazysite::Endpoint::visitor_cookie_header( $ID, $cookie, secure => $ENV{HTTPS} ? 1 : 0 );
    }
    return reply( '200 OK',
        { ok => 1, visitor_token => Lazysite::Endpoint::visitor_token( $docroot, $ID, $visitor ),
            ( length $user ? ( token => Lazysite::Auth::Session::generate_csrf_token($user) ) : () ) } );
}

# ---- ?status=<attempt> -------------------------------------------------------

# The state of one attempt as a code. Nothing of the request is echoed: the id is
# looked up and never printed, and any other parameter is not read.
sub _status {
    my ( $lz, $q ) = @_;
    require Lazysite::Payments::Record;
    my ( $rec, $st ) = Lazysite::Payments::Record::get( $lz, $q->{status} );
    return refuse( { ok => 0, kind => 'unavailable', error => 'the record of this payment cannot be read just now' } )
        if $st eq 'unreadable';
    # `refund` is what the provider said of money returned (the refund is started in
    # Odoo, ruling 332): none, partial or full. A code, as `code` is.
    my $refund = ref $rec eq 'HASH' && ref $rec->{refund} eq 'HASH' && ( $rec->{refund}{state} // '' ) =~ /\A(?:partial|full)\z/ ? $rec->{refund}{state} : 'none';
    return reply( '200 OK', { ok => 1, code => Lazysite::Payments::Record::page_code( $rec, ( $q->{cancelled} // '' ) eq '1' ), refund => $refund } );
}

# ---- POST ?start=1 -----------------------------------------------------------

# A request body: a JSON object, or a form post's fields. undef when it is neither.
sub _request {
    my ($raw) = @_;
    if ( ( $ENV{CONTENT_TYPE} // '' ) =~ m{\Aapplication/x-www-form-urlencoded\b}i ) {
        my %f;
        for my $pair ( split /&/, $raw ) {
            my ( $k, $v ) = split /=/, $pair, 2;
            next unless defined $k && length $k;
            for ( $k, $v ) {
                next unless defined;
                tr/+/ /;
                s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
            }
            $f{$k} = $v // '';
        }
        return \%f;
    }
    my $j = eval { JSON::PP->new->decode($raw) };
    return ref $j eq 'HASH' ? $j : undef;
}

sub _start {
    my ( $docroot, $lz, $user, $visitor ) = @_;
    my $t0 = Time::HiRes::time();
    my ( $raw, $refused ) = Lazysite::Endpoint::read_body( $ENV{CONTENT_LENGTH}, $START_CAP );
    return reply(@$refused) if $refused;
    my $req = _request($raw);
    return refuse( { ok => 0, kind => 'invalid', error => 'the body is not a JSON object or a form' } ) unless $req;
    my $g = Lazysite::Endpoint::post_guard( docroot => $docroot, id => 'payments', req => $req, user => $user, visitor => $visitor );
    return reply(@$g) if $g;

    # Past the token: the extension's own code.
    require Lazysite::Payments::Config;
    require Lazysite::Payments::Record;
    require Lazysite::Payments::Keys;
    my ( $cfg, $why ) = Lazysite::Payments::Config::load($lz);
    return refuse( { ok => 0, kind => 'payments-config', error => "the payments configuration is faulty: $why" } ) unless $cfg;
    my $scheme = Lazysite::Payments::Config::scheme_refusal( $cfg, $ENV{HTTPS} );
    return refuse( { ok => 0, kind => 'payments-config', error => $scheme } ) if length $scheme;
    # S5: WHAT IS PAID FOR is the order Odoo says is payable when the site names a
    # binding for it, else (until a site has one) the fixed order. A site with an
    # order binding and no postings refuses, naming the first one missing: there is
    # no default, because a guess at a journal is a guess at where the money goes.
    my $from_odoo = defined $cfg->{payments_order_binding};
    if ($from_odoo) {
        require Lazysite::Payments::Oom;
        my @missing = ( ( defined $cfg->{payments_handoff_binding} ? () : ('payments_handoff_binding') ), @{ Lazysite::Payments::Config::missing_postings($cfg) } );
        return refuse( { ok => 0, kind => 'payments-config', setting => $missing[0], error => "the payments setting $missing[0] is not set, so no payment can be started" } )
            if @missing;
    }
    my @fixed = map { $cfg->{$_} } qw(payments_order_reference payments_order_amount payments_order_currency);
    return refuse( { ok => 0, kind => 'payments-config', error => 'no order is configured to be paid for' } )
        unless $from_odoo || 3 == grep { defined && length } @fixed;
    my ( $order, $amount, $currency, $version ) = $from_odoo ? () : @fixed;
    require Lazysite::Payments::Provider;
    my ( $class, $pwhy ) = Lazysite::Payments::Provider::class_for( $cfg->{payments_provider} );
    return refuse( { ok => 0, kind => 'payments-config', error => "the payments provider is not usable: $pwhy" } ) unless $class;
    my $mode = $cfg->{payments_mode};
    my $now  = time;
    my $ip   = _ip($docroot);
    my $actor = Lazysite::Endpoint::session_token_ok( $user, $req ) ? "account:$user" : 'visitor:' . Lazysite::Endpoint::visitor_id($visitor);
    my %line = ( actor => $actor, ip => $ip, provider => $class->id, mode => $mode );
    my $note = sub { my ( $kind, %o ) = @_; Lazysite::Payments::Record::record_call( $lz, %line, kind => $kind, ms => int( 1000 * ( Time::HiRes::time() - $t0 ) ), %o ) };

    # The caps: per visitor key (or account) and per site, counted from the
    # record; a record that cannot be counted refuses (T13).
    require Lazysite::Egress;
    my ( $mine,  $all ) = Lazysite::Payments::Record::count_starts( $lz, $actor, $now );
    my ( $capok, $capwhy ) = Lazysite::Egress::within_caps(
        what => 'payments start',
        axes => [
            { name => 'per-visitor', limit => $cfg->{payments_rate_per_visitor_hour}, used => $mine, window => 'hour', setting => 'payments_rate_per_visitor_hour' },
            { name => 'site', limit => $cfg->{payments_rate_per_hour}, used => $all, window => 'hour', setting => 'payments_rate_per_hour' },
        ]
    );
    unless ($capok) {
        require Lazysite::Util;
        Lazysite::Util::log_event( 'WARN', 'payments', 'a payment start was refused by its cap', why => $capwhy );
        $note->( 'start', phase => 'caps', outcome => 'rate' );
        return refuse( { ok => 0, kind => 'rate', error => 'too many payments were started just now; try again later' } );
    }
    $note->( 'start', phase => 'caps', outcome => 'accepted' );

    # The order is the configured one and no other. THE AMOUNT IS NEVER READ FROM
    # THE REQUEST (T11).
    my $named = $req->{order};
    my $token; # ruling 353: the order's access token, kept with the attempt for pay.settle
    my $order_id; # SM1480 ruling 372 A0: Odoo's integer id of the order, when the visitor's record knows it
    if ($from_odoo) {

        # THE ORDER, THE AMOUNT, THE CURRENCY AND THE VERSION come from Odoo's pay.payable
        # and from nowhere else (T11). The request supplies only what the binding maps
        # (the order and its portal token); a visitor with a basket has no order named and
        # the binding's own visitor parameter finds it.
        return refuse( { ok => 0, kind => 'not-found', error => 'there is no such order to pay for' } )
            if defined $named && ( ref $named || $named !~ /\A[\x21-\x7e]{1,128}\z/ );
        my %input;
        for my $f (qw(order access_token)) {
            $input{$f} = $req->{$f} if defined $req->{$f} && !ref $req->{$f} && length $req->{$f};
        }
        $token = $input{access_token}; # it is the one pay.payable has just accepted for this order: a wrong one never reaches the attempt
        require Lazysite::Odoo::Visitor;
        no warnings 'once';
        local $Lazysite::Odoo::Visitor::DOCROOT = $docroot;
        my $okey = Lazysite::Odoo::Visitor::key_from_cookie( $ENV{HTTP_COOKIE} // '' );

# SM1480 (ruling 371, plan section 8): A VISITOR WHOSE BASKET IS A QUOTATION ON RECORD pays for
# that one. A guest's order and token are the record's, given to pay.payable as the engine's own
# parameters; the request's `order` and `access_token` are ignored for such a visitor, so the
# token never needs to pass through the browser. A visitor with no such record is the pay link's
# (the request's own, as before); a signed-in person's basket names none.
        my ( $qrec, %engine );
        if ( defined $okey && eval { require Lazysite::Odoo::Basket::Pay; 1 } ) {
            $qrec = Lazysite::Odoo::Basket::Pay::record( $lz, $okey );
            if ( $qrec && ( $qrec->{as} // '' ) eq 'guest' ) {
                %engine = %{ Lazysite::Odoo::Basket::Pay::engine($qrec) };
                if (%engine) { %input = (); $named = $engine{order}; $token = $engine{access_token} }
            }
        }
        $order_id = $qrec->{order_id} if $qrec && defined $qrec->{order_id} && !ref $qrec->{order_id} && $qrec->{order_id} =~ /\A[1-9][0-9]{0,17}\z/;
        require Lazysite::Util;
        Lazysite::Timing::to('call');    # Odoo's share
        my $pay = Lazysite::Payments::Oom::payable( $docroot, $cfg->{payments_order_binding}, \%input,
            mode => 'public', ip => $ip, host => Lazysite::Util::request_host(), ( $okey ? ( visitor_key => $okey ) : () ), ( %engine ? ( engine => {%engine} ) : () ) );
        Lazysite::Timing::to('render');
        unless ( $pay->{ok} ) {
            $note->( 'start', phase => 'order', outcome => $pay->{kind} );
            return refuse( { ok => 0, kind => 'not-found', error => 'there is no such order to pay for' } ) if $pay->{kind} eq 'not-found';
            return refuse( { ok => 0, kind => 'unavailable', reason => $pay->{reason}, error => 'the order cannot be checked just now; try again later' } );
        }
        unless ( $pay->{payable} ) {
            $note->( 'start', phase => 'order', outcome => $pay->{refusal} );
            return refuse( { ok => 0, kind => 'not-payable', reason => $pay->{refusal}, error => 'this order cannot be paid for' } );
        }
        # A basket names no order, so no token: boom 0.54 and later
        # returns the found order's one. A token the request named wins.
        # It is never noted or logged.
        $token = $pay->{access_token} unless defined $token;
        $order = defined $pay->{order} ? $pay->{order} : $named;
        unless ( defined $order && $order =~ /\A[\x21-\x7e]{1,128}\z/ ) {
            $note->( 'start', phase => 'order', outcome => 'no-order-reference' );
            return refuse( { ok => 0, kind => 'unavailable', reason => 'no-order-reference', error => 'the order cannot be checked just now; try again later' } );
        }
        require Lazysite::Payments::Money;
        my ( $minor, $mwhy ) = Lazysite::Payments::Money::to_minor( $pay->{amount}, $pay->{currency} );
        unless ( defined $minor ) {
            $note->( 'start', phase => 'order', outcome => 'amount' );
            return refuse( { ok => 0, kind => 'unavailable', reason => 'amount', error => 'the order\'s amount cannot be paid by card here' } );
        }
# SM1480 / SM1513 R3: the quotation is read LIVE for what can be had now; a line that cannot is a
# refusal by name with the lines that fell short, never silently absorbed into the payment.
        if ($qrec) {
            require Lazysite::Odoo::Session;
            my $sid = Lazysite::Odoo::Session::sid_from_cookie( $ENV{HTTP_COOKIE} // '' );
            Lazysite::Timing::to('call');
            my $live = Lazysite::Odoo::Basket::Pay::check( $docroot, $qrec, ctx => { visitor_key => $okey, ip => $ip, host => Lazysite::Util::request_host(), ( $sid ? ( odoo_session => $sid ) : () ) } );
            Lazysite::Timing::to('render');
            if ( !$live->{ok} ) {
                $note->( 'start', phase => 'stock', outcome => $live->{kind} );
                return refuse( { ok => 0, kind => 'not-payable', reason => 'stock', lines => $live->{lines}, error => 'something in your basket cannot be had in that quantity' } ) if $live->{kind} eq 'stock';
                return refuse( { ok => 0, kind => 'not-found', error => 'there is no such order to pay for' } ) if $live->{kind} eq 'not-found';
                return refuse( { ok => 0, kind => 'unavailable', reason => 'basket-read', error => 'the order cannot be checked just now; try again later' } );
            }
        }
        ( $amount, $currency, $version ) = ( $minor, $pay->{currency}, $pay->{version} );

# The quotation the visitor was shown is not the one Odoo holds now: refused,
# with the version it is at, so the page can show the quotation as it is.
# The quotation was read at this version: the record's, and with it the copy, follow it, so
# the next view of the basket is the one the payment was asked for.
        Lazysite::Odoo::Basket::Pay::settle( $lz, $okey, $version ) if $qrec && ( $qrec->{version} // '' ) ne $version;
        my $shown = $req->{version};
        if ( defined $shown && ( ref $shown || $shown ne $version ) ) {
            $note->( 'start', phase => 'version', outcome => 'changed' );
            return refuse( { ok => 0, kind => 'changed', version => $version, error => 'the order has changed since you saw it; look at it again before paying' } );
        }
    }
    elsif ( defined $named && ( ref $named || ( length $named && $named ne $order ) ) ) {
        $note->( 'start', phase => 'order', outcome => 'not-found' );
        return refuse( { ok => 0, kind => 'not-found', error => 'there is no such order to pay for' } );
    }

    my ( $secret, $kst ) = Lazysite::Payments::Keys::get( $lz, $class, $mode, 'secret' );
    unless ( defined $secret ) {
        $note->( 'start', phase => 'key', outcome => $kst );
        return refuse( { ok => 0, kind => 'payments-config',
                error => "the $mode secret key is " . ( $kst eq 'wrong-slot' ? 'not one that belongs in its slot' : $kst eq 'unreadable' ? 'present but cannot be read' : 'not set' ) } );
    }
    # SM1515 R2: the site's own timeout for a call to the provider.
    my %call = ( invoke_mode => 'public', mode => $mode, secret => $secret, timeout => $cfg->{payments_provider_timeout} );
    my $stripe = sub { # SM1515 R4: a call to the provider is timed as its own phase, described by the provider's id
        my ( $method, @args ) = @_;
        Lazysite::Timing::to('provider');
        Lazysite::Timing::desc( 'provider', $class->id );
        my $r = $class->$method(@args);
        Lazysite::Timing::to('render');
        return $r;
    };

    # One start per payer at a time: the scan below and the attempt made after it
    # are under one lock, so a second start finds the first's open attempt. The
    # handle is held to the end of this sub.
    my ( $lock, $lwhy ) = Lazysite::Payments::Record::start_lock( $lz, $actor );
    unless ($lock) {
        require Lazysite::Util;
        Lazysite::Util::log_event( 'WARN', 'payments', 'a payment start could not take the start lock', why => $lwhy );
        $note->( 'start', phase => 'lock', outcome => 'busy' );
        return refuse( { ok => 0, kind => 'unavailable', reason => 'busy',
                error => $lwhy eq 'timeout' ? 'another payment is being started for you; wait a moment and try again' : "the payment cannot be started just now: $lwhy" } );
    }
    # One open attempt per order and payer: reused when the amount is the same;
    # when it has changed, the old session is ended at the provider first.
    my $open = Lazysite::Payments::Record::open_attempt( $lz, order_ref => $order, actor => $actor, mode => $mode, provider => $class->id );
    if ($open) {
        if ( $open->{amount} == $amount && uc $open->{currency} eq uc $currency && defined $open->{url} && $class->redirect_ok( $open->{url} )
            && ( !defined $version || ( $open->{order_version} // '' ) eq $version ) )
        {
# An attempt made before the token was kept gets it now: this start has just proved it to Odoo.
            Lazysite::Payments::Record::set_token( $lz, $open->{id}, $token ) if defined $token && !defined $open->{access_token};
            $note->( 'start', phase => 'reuse', outcome => 'ok', attempt => $open->{id} );
            return _go( $open->{url} );
        }
        my $x = $stripe->( 'expire_session', %call, session => $open->{session_id} );
        $note->( 'expire', phase => 'call', outcome => $x->{ok} ? 'ok' : $x->{kind}, attempt => $open->{id} );
        return refuse( { ok => 0, kind => 'unavailable', reason => $x->{kind}, error => 'the earlier payment could not be ended just now; try again later' } )
            unless $x->{ok};
        Lazysite::Payments::Record::expired_by_us( $lz, $open->{id}, ip => $ip, actor => $actor );
    }

    my ( $att, $awhy ) = Lazysite::Payments::Record::new_attempt( $lz, provider => $class->id, mode => $mode, order_ref => $order,
        amount => $amount, currency => $currency, actor => $actor, ip => $ip, now => $now, ( defined $version ? ( version => $version ) : () ),
        ( defined $token ? ( access_token => $token ) : () ), ( defined $order_id ? ( order_id => $order_id ) : () ) );
    return refuse( { ok => 0, kind => 'unavailable', error => 'the payment cannot be recorded just now; try again later' } ) unless $att;

    require Lazysite::Notify;
    my $base = Lazysite::Notify::site_base($docroot);
    unless ( length $base ) {
        Lazysite::Payments::Record::refused( $lz, $att->{id}, refusal => 'no-site-url', ip => $ip, actor => $actor );
        $note->( 'create', phase => 'return', outcome => 'no-site-url', attempt => $att->{id} );
        return refuse( { ok => 0, kind => 'payments-config', error => 'the site\'s address (site_url) is not set, so the visitor cannot be sent back' } );
    }
    my $back = $base . $cfg->{payments_return_page} . '?payment=' . $att->{id};
    my $r = $stripe->( 'create_session', %call, attempt => $att->{id}, order_ref => $order, amount => $amount, currency => $currency,
        success_url => $back, cancel_url => "$back&cancelled=1", ( defined $version ? ( version => $version ) : () ) );
    unless ( $r->{ok} ) {
        Lazysite::Payments::Record::refused( $lz, $att->{id}, refusal => $r->{kind}, ip => $ip, actor => $actor );
        $note->( 'create', phase => 'call', outcome => $r->{kind}, attempt => $att->{id} );
        return refuse( { ok => 0, kind => 'unavailable', reason => $r->{kind}, error => 'the payment could not be started just now; try again later' } );
    }
    my ( $opened, $owhy ) = Lazysite::Payments::Record::opened( $lz, $att->{id}, session => $r->{session}, url => $r->{url}, ip => $ip, actor => $actor );
    $note->( 'create', phase => 'call', outcome => 'ok', attempt => $att->{id} );
    return refuse( { ok => 0, kind => 'unavailable', error => 'the payment cannot be recorded just now; try again later' } ) unless $opened;
    return _go( $r->{url} );
}

# The visitor is sent to $url: a 303 for a form post, {ok, url} for a script. The
# URL has already been checked against the provider's declared host.
sub _go {
    my ($url) = @_;
    return see_other($url) if ( $ENV{CONTENT_TYPE} // '' ) =~ m{\Aapplication/x-www-form-urlencoded\b}i;
    return reply( '200 OK', { ok => 1, url => $url } );
}

# ---- POST ?webhook=<provider> ------------------------------------------------

# The signature check the kit's read_signed_body asks of the provider module: the
# header, the raw bytes, the secrets of the modes that have one, the tolerance.
# undef when it holds - $$mode is then the mode whose secret verified it - else
# the refusal, with the reason named.
sub _verify_delivery {
    my ( $class, $cfg, $secrets, $mode, $reason, $raw ) = @_;
    my ( $ok, $why, $m ) = $class->verify_webhook( header => $ENV{ $class->signature_env }, body => $raw,
        secrets => $secrets, tolerance => $cfg->{payments_signature_tolerance} );
    if ($ok) { $$mode = $m; return undef }
    $$reason = $why;
    return [ '400 Bad Request', { ok => 0, kind => 'invalid', reason => $why, error => "the delivery is not verified: $why" } ];
}

sub _webhook {
    my ( $docroot, $lz, $named ) = @_;
    my $t0 = Time::HiRes::time();
    require Lazysite::Payments::Config;
    require Lazysite::Payments::Record;
    require Lazysite::Payments::Provider;
    require Lazysite::Payments::Keys;
    my ( $cfg, $why ) = Lazysite::Payments::Config::load($lz);
    return refuse( { ok => 0, kind => 'payments-config', error => "the payments configuration is faulty: $why" } ) unless $cfg;
    my $scheme = Lazysite::Payments::Config::scheme_refusal( $cfg, $ENV{HTTPS} );
    return refuse( { ok => 0, kind => 'payments-config', error => $scheme } ) if length $scheme;
    my ( $class, $pwhy ) = Lazysite::Payments::Provider::class_for( $cfg->{payments_provider} );
    return refuse( { ok => 0, kind => 'payments-config', error => "the payments provider is not usable: $pwhy" } ) unless $class;
    return refuse( { ok => 0, kind => 'not-found', error => 'this site takes no deliveries from that provider' } ) unless $named eq $class->id;

    # The webhook signing secret of each mode that has one; a secret in the wrong
    # slot or one that cannot be read is a fault to fix, never a mode to skip.
    my %secrets;
    for my $m ( Lazysite::Payments::Keys::modes() ) {
        my ( $v, $st ) = Lazysite::Payments::Keys::get( $lz, $class, $m, 'webhook' );
        if ( $st eq 'ok' ) { $secrets{$m} = $v }
        elsif ( $st ne 'absent' ) { return refuse( { ok => 0, kind => 'payments-config', error => "the $m webhook secret is " . ( $st eq 'wrong-slot' ? 'not one that belongs in its slot' : 'present but cannot be read' ) } ) }
    }
    my %line = ( actor => 'webhook:' . $class->id, ip => _ip($docroot), provider => $class->id );
    $line{kind} = 'webhook';
    my $note = sub { my (%o) = @_; Lazysite::Payments::Record::record_call( $lz, %line, ms => int( 1000 * ( Time::HiRes::time() - $t0 ) ), %o ) };
    # A call not yet verified comes from anyone: what its line can hold is bounded.
    my $unver = sub { my (%o) = @_; Lazysite::Payments::Record::record_unverified_call( $lz, %line, ms => int( 1000 * ( Time::HiRes::time() - $t0 ) ), %o ) };
    unless (%secrets) {
        $unver->( phase => 'verify', outcome => 'no-secret' );
        return refuse( { ok => 0, kind => 'payments-config', error => 'no webhook signing secret is set' } );
    }

    my ( $mode, $reason );
    my ( $raw, $refused ) = Lazysite::Endpoint::read_signed_body( $ENV{CONTENT_LENGTH}, $WEBHOOK_CAP,
        sub { _verify_delivery( $class, $cfg, \%secrets, \$mode, \$reason, $_[0] ) } );
    if ($refused) {
        # One line naming which check refused; no audit line; nothing else written.
        $unver->( phase => 'verify', outcome => $reason // ( $refused->[1]{kind} // 'refused' ) );
        return reply(@$refused);
    }
    $line{mode} = $mode;
    Lazysite::Payments::Record::seen_webhook( $lz, $mode );

    my ( $ev, $ewhy ) = $class->parse_event($raw);
    unless ($ev) {
        $note->( phase => 'parse', outcome => 'malformed-event' );
        return reply( '400 Bad Request', { ok => 0, kind => 'invalid', reason => 'malformed-event', error => "the delivery cannot be read: $ewhy" } );
    }
    my $res = Lazysite::Payments::Record::apply_event( $lz, provider => $class->id, mode => $mode, ev => $ev, ip => $line{ip} );
    $line{id}         = $ev->{id};
    $line{event_type} = $ev->{kind};
    if ( !$res->{ok} ) {
        $note->( phase => 'apply', outcome => $res->{reason} );
        return reply( '400 Bad Request', { ok => 0, kind => 'invalid', reason => $res->{reason}, error => $res->{detail} } )
            if $res->{reason} eq 'mode-mismatch';
        return refuse( { ok => 0, kind => 'unavailable', error => 'the delivery cannot be recorded just now; it will be sent again' } );
    }
    $note->( phase => 'apply', outcome => $res->{outcome}, ( $res->{attempt} ? ( attempt => $res->{attempt} ) : () ) );
    Lazysite::Payments::Record::prune_due( $lz, keep_days => $cfg->{payments_keep_days} );
    _start_handoff( $docroot, $lz, $cfg, $res->{attempt} ) if $res->{outcome} eq 'applied' && ( $res->{state} // '' ) eq 'paid';
    return reply( '200 OK', { ok => 1, outcome => $res->{outcome} } );
}

# SM1158: A PAID WEBHOOK STARTS THAT ATTEMPT'S HAND-OFF TO ODOO NOW, in a process detached
# from this request (Lazysite::Util::detach: the double fork the registry rebuild and the
# backups use), so the answer to the provider never waits on Odoo and a slow or failing Odoo
# cannot make the provider resend. The detached process does the one attempt's step of the
# five-minute job (Handoff::run_attempt: the same lock, due test and retries); a failure
# leaves the attempt `failed` for the job to retry, and the job stays the catch-up for
# anything this missed. Nothing starts for a site that cannot hand off (no binding, no
# postings) or for an attempt that is not an Odoo order's: the job says what is wrong there.
sub _start_handoff {
    my ( $docroot, $lz, $cfg, $id ) = @_;
    return 0 unless defined $id && defined $cfg->{payments_handoff_binding} && !@{ Lazysite::Payments::Config::missing_postings($cfg) };
    my ($att) = Lazysite::Payments::Record::get( $lz, $id );
    return 0 unless $att && Lazysite::Payments::Record::handoff_is_due( $att, time );
    require Lazysite::Util;
    require POSIX;
    my $d = Lazysite::Util::detach();
    return $d ? 1 : 0 if defined $d; # the request's process: 1 when started, 0 when it could not fork
        # the detached process: a copy of this request that answers nobody
    eval {
        require Lazysite::Payments::Handoff;
        Lazysite::Payments::Handoff::run_attempt( docroot => $docroot, attempt => $id );
        1;
    } or eval { Lazysite::Util::log_event( 'ERROR', 'payments', 'the on-demand hand-off failed to run', attempt => $id ) };
    POSIX::_exit(0);
}

# SM929: the visitor's address, not the front proxy's.
sub _ip {
    my ($docroot) = @_;
    require Lazysite::Util;
    require Lazysite::Paths;
    return Lazysite::Util::request_address(
        Lazysite::Util::trusted_proxy_spec( Lazysite::Paths::lazysite_dir($docroot) ) ) // '';
}

1;
