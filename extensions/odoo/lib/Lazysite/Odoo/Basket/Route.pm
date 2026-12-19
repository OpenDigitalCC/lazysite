package Lazysite::Odoo::Basket::Route;

# SM1480 decision 4, SM1514, ruling 371 (plan sections 6 and 7): THE JSON CALL.
#
#   GET  /cgi-bin/lazysite-odoo.pl?basket=1     read the basket (and mint a visitor key: the endpoint does)
#   POST /cgi-bin/lazysite-odoo.pl?basket=1     { op: add | set | remove | contact | match, ... }
#
# The endpoint (lazysite-odoo.pl) has done the guarding by the time this runs: the method, the body
# read through the kit, and for a POST the kit's post_guard (the visitor token bound to the cookie).
# This module decides what the call means and answers { ok, rev, basket, ... } or a refusal by kind;
# the endpoint maps a refusal's kind to its status by the extension's declared map. Nothing here
# reads the request or the environment: everything it needs is given, so a test drives it and the
# endpoint stays small.
#
# THE COLD PATH IS LIGHT: this module and the basket modules under it load no engine. The engine
# (Lazysite::Odoo) is loaded by Basket::send_op, only when a call to Odoo is made - an add to a held
# basket, a read of lines, never.
#
# SETTINGS (lazysite/odoo.conf, read here by a small parser of its own so the cold path needs no engine):
#   basket_binding_<role>        create member_create set member_set read member_read payable price bands match
#   basket_mail_from             the From of the confirmation code's mail (blank: the Form SMTP extension's own)
#   basket_hold_days             1 to 7, default 7 (clamped)
#   basket_cache_ceiling         seconds a quotation's copy may be served, default 900, 0 none
#   basket_pay_url               a same-site path, the basket component's Pay link (default /pay)
#   basket_max_records           records the store may hold, default 50000
#   basket_rate_per_visitor_hour  store operations per visitor per hour, default 600
#   basket_rate_per_hour          store operations per site per hour, default 20000
# The quotation writes are bindings, so their caps are the engine's own (the bindings' rate settings).
use strict;
use warnings;
use Lazysite::Util                qw(log_event cannot_read);
use Lazysite::Endpoint            ();
use Lazysite::Timing              ();
use Lazysite::Odoo::Basket        ();
use Lazysite::Odoo::Basket::Store ();
use Lazysite::Odoo::Basket::Lines ();
use Lazysite::Odoo::Basket::Move  ();
use Lazysite::Odoo::Basket::Match ();
use Lazysite::Paths               ();
use Lazysite::Odoo::Basket::Copy  ();

sub _num { my ( $v, $default, $max ) = @_; return $default unless defined $v && !ref $v && $v =~ /\A\d{1,9}\z/; $v += 0; return defined $max && $v > $max ? $max : $v }

# conf( $docroot ) -> { key => value } , {} when there is no file, undef when it cannot be read.
sub conf {
    my ($docroot) = @_;
    my $path = Lazysite::Paths::lazysite_dir($docroot) . "/odoo.conf";
    open my $fh, '<:utf8', $path or do {
        return {} if $!{ENOENT};
        cannot_read( 'the Odoo extension config', $path );
        return undef;
    };
    my %kv;
    while ( my $l = <$fh> ) {
        chomp $l;
        $l =~ s/^\s+|\s+$//g;
        next if $l =~ /^#/ || !length $l;
        my ( $k, $v ) = split /\s*:\s*/, $l, 2;
        $kv{$k} = $v // '' if defined $k && $k =~ /\Abasket_[a-z_]+\z/;
    }
    close $fh;
    return \%kv;
}

# The pay page's path: a same-site path as written, else /pay.
sub _pay_url {
    my ($v) = @_;
    return '/pay' unless defined $v && !ref $v;
    ( my $p = $v ) =~ s/\A\s+|\s+\z//g;
    return $p ne '/' && Lazysite::Util::sanitise_next($p) eq $p ? $p : '/pay';
}

# settings( \%conf ) -> { bindings => { role => id }, hold_days, ceiling, max_records, rate_visitor, rate_site }
sub settings {
    my ($kv) = @_;
    $kv = {} unless ref $kv eq 'HASH';
    my %b;
    for my $role (qw(create member_create set member_set read member_read payable price bands match)) {
        my $v = $kv->{"basket_binding_$role"};
        $b{$role} = $v if defined $v && $v =~ /\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/;
    }
    return {
        bindings => \%b,
        mail_from => ( defined $kv->{basket_mail_from} && $kv->{basket_mail_from} =~ /\A\s*([^\s,;<>]{1,254})\s*\z/ ? $1 : '' ),
        hold_days => Lazysite::Odoo::Basket::Store::hold_days( _num( $kv->{basket_hold_days}, 7, 7 ) || 7 ),
        pay_url      => _pay_url( $kv->{basket_pay_url} ),
        ceiling      => _num( $kv->{basket_cache_ceiling},         900 ),
        max_records  => _num( $kv->{basket_max_records},           50000 ),
        rate_visitor => _num( $kv->{basket_rate_per_visitor_hour}, 600 ),
        rate_site    => _num( $kv->{basket_rate_per_hour},         20000 ),
    };
}

# ---- the store-only rate -------------------------------------------------------

# One file a clock hour (lazysite/odoo/basket/rate/<hour>), a line per counted call: the visitor's
# 16-hex id. Counted and noted in one pass. A count that cannot be taken is undef, which
# Egress::within_caps refuses on (the E-8 rule), so a broken counter never reads as "none".
sub _count {
    my ( $lz, $vid, $now ) = @_;
    my $dir = Lazysite::Odoo::Basket::Store::root($lz) . '/rate';
    return ( undef, undef ) unless Lazysite::Odoo::Basket::Store::ensure($lz) && ( -d $dir || mkdir( $dir, 0700 ) || -d $dir );
    my $hour = int( $now / 3600 );
    my $file = "$dir/$hour";
    my ( $mine, $all ) = ( 0, 0 );
    if ( open my $in, '<:raw', $file ) {
        while ( my $l = <$in> ) { $all++; $mine++ if substr( $l, 0, 16 ) eq $vid }
        close $in;
    }
    elsif ( !$!{ENOENT} ) { return ( undef, undef ) }
    return ( $mine, $all, $file );
}

sub within_rate {
    my ( $lz, $vid, $now, $s ) = @_;
    my ( $mine, $all, $file ) = _count( $lz, $vid, $now );
    require Lazysite::Egress;
    my ( $ok, $why ) = Lazysite::Egress::within_caps(
        what => 'basket',
        axes => [
            { name => 'per-visitor', limit => $s->{rate_visitor}, used => $mine, window => 'hour', setting => 'basket_rate_per_visitor_hour' },
            { name => 'site', limit => $s->{rate_site}, used => $all, window => 'hour', setting => 'basket_rate_per_hour' },
        ]
    );
    return ( 0, $why ) unless $ok;
    my $old   = umask 077;
    my $wrote = open( my $out, '>>:raw', $file );
    umask $old;
    return ( 0, 'the basket counter cannot be written' ) unless $wrote;
    print {$out} "$vid\n";
    close $out;

# the hour before last is no use to anyone: one cheap sweep when a new hour's file is first made
    if ( $all == 0 ) {
        my $dir = $file =~ s{/[^/]+\z}{}r;
        opendir my $dh, $dir or return ( 1, '' );
        for my $n ( grep { /\A\d+\z/ && $_ < int( $now / 3600 ) - 1 } readdir $dh ) { unlink "$dir/$n" }
        closedir $dh;
    }
    return ( 1, '' );
}

# ---- pre-contact prices ---------------------------------------------------------

# Prices are Odoo's, never lazysite's (decision 10). A `lines` basket is priced by shop.product reads
# (one per distinct variant, at most 10) and one shop.availability read for the bands. With no price
# binding, or a read that fails, the lines are shown unpriced: that is `totals.complete` 0 and says so.
sub _priced {
    my ( $o, $s, $rec ) = @_;
    return {} unless ref $rec eq 'HASH' && @{ $rec->{lines} || [] };
    my %p;
    my @lines = @{ $rec->{lines} };
    if ( $s->{bindings}{price} ) {
        for my $l ( @lines[ 0 .. ( $#lines > 9 ? 9 : $#lines ) ] ) {
            my $r = Lazysite::Odoo::Basket::send_op( $o->{docroot}, $s->{bindings}{price}, 'price', { variant => $l->{variant} + 0, quantity => "$l->{quantity}" }, {}, _ctx($o) );
            next unless ref $r eq 'HASH' && $r->{ok} && ref $r->{report} eq 'HASH';
            my $rep = $r->{report};
            $p{ $l->{variant} } = { name => $rep->{name}, uom => $rep->{uom}, unit => $rep->{price}, subtotal => $rep->{price_subtotal}, total => $rep->{price_total} };
        }
    }
    if ( $s->{bindings}{bands} ) {
        my $r = Lazysite::Odoo::Basket::send_op( $o->{docroot}, $s->{bindings}{bands}, 'bands', { variants => [ map { $_->{variant} + 0 } @lines ] }, {}, _ctx($o) );
        if ( ref $r eq 'HASH' && $r->{ok} && ref $r->{report}{variants} eq 'ARRAY' ) {
            for my $v ( grep { ref $_ eq 'HASH' } @{ $r->{report}{variants} } ) {
                my $e = $p{ $v->{variant} } //= {};
                @$e{qw(band orderable reason)} = @$v{qw(band orderable reason)};
                $e->{name} //= $v->{name};
            }
        }
    }
    return \%p;
}

sub _pence { my ($t) = @_; return defined $t && $t =~ /\A([0-9]{1,9})\.([0-9]{2})\z/ ? $1 * 100 + $2 : undef }

# The sum of the lines' totals, as decimal text, only when every line has one in two decimals.
sub _sum {
    my ($basket) = @_;
    my $sum = 0;
    return undef unless @{ $basket->{lines} };
    for my $l ( @{ $basket->{lines} } ) {
        my $p = _pence( $l->{total} );
        return undef unless defined $p;
        $sum += $p;
    }
    return sprintf( '%d.%02d', int( $sum / 100 ), $sum % 100 );
}

sub _ctx { my ($o) = @_; return { %{ $o->{ctx} || {} } } }

# The options every basket function takes, from the call.
sub _opts {
    my ( $o, $s ) = @_;
    return (
        docroot => $o->{docroot}, key => $o->{visitor}, bindings => $s->{bindings}, ctx => _ctx($o), session => $o->{odoo_session} ? 1 : 0,
        now => $o->{now}, hold_days => $s->{hold_days}, max_records => $s->{max_records}, ceiling => $s->{ceiling}, mail_from => $s->{mail_from},
    );
}

# ---- the call -------------------------------------------------------------------

# handle( docroot, visitor => key, odoo_session => sid or '', method => GET|POST, req => {...},
#         ctx => { ip, host, mode.. }, idem, now, settings ) -> an answer (a hash with ok)
sub handle {
    my (%o) = @_;
    my $now = $o{now} // time;
    $o{now} = $now;
    Lazysite::Timing::to('basket');
    my $lz = Lazysite::Paths::lazysite_dir( $o{docroot} );
    my $kv = $o{settings} // conf( $o{docroot} );
    return Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', undef ) unless ref $kv eq 'HASH';
    my $s = $o{settings} // settings($kv);
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'There is no visitor key.' ) unless defined $o{visitor} && length $o{visitor};
    my $vid = Lazysite::Endpoint::visitor_id( $o{visitor} );
    my %opt = _opts( \%o, $s );
    my @notices;

    if ( $o{method} eq 'POST' ) {
        my ( $ok, $why ) = within_rate( $lz, $vid, $now, $s );
        unless ($ok) {
            log_event( 'WARN', 'odoo-basket', 'a basket call was refused by its cap', why => $why );
            return { ok => 0, kind => 'rate', error => 'Too many basket changes just now. Try again in a little while.' };
        }
    }

    # a signed-in person's held lines move once; a guest quotation of theirs is named
    if ( $opt{session} ) {
        my $sync = Lazysite::Odoo::Basket::Move::sync( $lz, %opt );
        push @notices, @{ $sync->{notices} || [] };
        if ( $sync->{answer} && !$sync->{answer}{ok} && $o{method} ne 'POST' ) { return $sync->{answer} }
    }

    my $a;
    if ( $o{method} eq 'POST' ) { $a = _post( \%o, $s, \%opt, $lz ) }
    else                        { $a = _get( \%o, $s, \%opt, $lz ) }
    if ( ref $a eq 'HASH' && ref $a->{basket} eq 'HASH' && @notices ) {
        push @{ $a->{basket}{notices} }, @notices;
    }
    return $a;
}

sub _get {
    my ( $o, $s, $opt, $lz ) = @_;
    Lazysite::Timing::to('copy');
    my ($rec) = Lazysite::Odoo::Basket::Store::peek( $lz, Lazysite::Odoo::Basket::Store::id_for( $o->{visitor} ) );
    my $a = Lazysite::Odoo::Basket::Copy::view( $lz, %$opt, ( $rec && ( $rec->{state} // '' ) =~ /\A(?:lines|creating)\z/ ? ( priced => _priced( $o, $s, $rec ) ) : () ) );
    _finish($a);
    return $a;
}

# totals of a priced `lines` basket: the sum, never a claim of completeness
sub _finish {
    my ($a) = @_;
    return unless ref $a eq 'HASH' && ref $a->{basket} eq 'HASH' && ( $a->{basket}{state} // '' ) eq 'lines';
    my $t = _sum( $a->{basket} );
    $a->{basket}{totals}{total} = $t if defined $t;
    return;
}

sub _post {
    my ( $o, $s, $opt, $lz ) = @_;
    my $req = ref $o->{req} eq 'HASH' ? $o->{req} : {};
    my $op  = $req->{op};
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'The operation is add, set, remove, contact or match.' )
        unless defined $op && !ref $op && $op =~ /\A(?:add|set|remove|contact|match)\z/;
    my $rev = $req->{rev};
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'The revision is a whole number.' ) if defined $rev && ( ref $rev || $rev !~ /\A[0-9]{1,12}\z/ );
    my ($rec) = Lazysite::Odoo::Basket::Store::peek( $lz, Lazysite::Odoo::Basket::Store::id_for( $o->{visitor} ) );
    my $state = $rec ? $rec->{state} // 'lines' : 'lines';
    $state = 'lines' if $state eq 'ended';

# ruling 372 (item 6): the match is one more POST action, behind the same kit and caps as the rest. It is for
# a guest's paid order (Lazysite::Odoo::Basket::Match decides), and never for a signed-in person's basket.
    if ( $op eq 'match' ) {
        my $code = $req->{code};
        return Lazysite::Odoo::Basket::Match::action( $lz, %$opt, code => $code );
    }

    if ( $op eq 'contact' ) {
        return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', $rec, error => 'A signed-in basket needs no contact: your account is the contact.' ) if $opt->{session} && $state eq 'lines' && !( $rec && @{ $rec->{lines} } );
        my %form = map { $_ => $req->{$_} } grep { exists $req->{$_} } qw(name email street street2 city zip country phone);
        my $a = Lazysite::Odoo::Basket::Move::contact( $o->{docroot} ? $lz : $lz, %$opt, contact => \%form );
        return _tidy($a);
    }

    my %c = ( op => $op, variant => $req->{variant}, quantity => $req->{quantity}, rev => $rev );
    if ( $state eq 'quotation' ) {
        return _tidy( Lazysite::Odoo::Basket::Copy::quotation_change( $lz, %$opt, %c, ( defined $o->{idem} ? ( idem => $o->{idem} ) : () ) ) );
    }
    if ( $opt->{session} && $state eq 'lines' ) {
        my $v = $req->{variant};
        return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', $rec, error => 'The product is not one that can be ordered.' ) unless defined $v && !ref $v && $v =~ /\A[1-9][0-9]{0,9}\z/;
        my $a = Lazysite::Odoo::Basket::Move::member_change( $lz, %$opt, op => $op, variant => $v, quantity => $req->{quantity} );
        return _tidy($a);
    }
    Lazysite::Timing::to('basket');
    my $a = Lazysite::Odoo::Basket::Lines::change( $lz, %$opt, %c );
    if ( ref $a eq 'HASH' && $a->{ok} && ref $a->{basket} eq 'HASH' ) {
        my ($r2) = Lazysite::Odoo::Basket::Store::peek( $lz, Lazysite::Odoo::Basket::Store::id_for( $o->{visitor} ) );
        my $priced = _priced( $o, $s, $r2 );
        $a = Lazysite::Odoo::Basket::Lines::view( $lz, %$opt, priced => $priced, notices => $a->{basket}{notices} ) if %$priced;
    }
    return _tidy($a);
}

# A refusal of Lines is the route's own kinds: `not-lines` is a bad request to this call.
sub _tidy {
    my ($a) = @_;
    return $a unless ref $a eq 'HASH';
    if ( !$a->{ok} && ( $a->{kind} // '' ) eq 'not-lines' ) { $a->{kind} = 'invalid'; $a->{error} = 'That basket is already started. Give your details only once.' }
# the extension's declared kind for a stale rev (payments declares its own `changed`, for a version)
    $a->{kind} = 'basket-changed' if !$a->{ok} && ( $a->{kind} // '' ) eq 'changed';
    _finish($a);
    return $a;
}

1;
