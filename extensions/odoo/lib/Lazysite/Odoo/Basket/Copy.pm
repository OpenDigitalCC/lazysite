package Lazysite::Odoo::Basket::Copy;

# SM1480 decision 4, ruling 327 (the data cache), ruling 371 (plan section 5): THE CACHED COPY OF A
# QUOTATION AND THE EVENTS THAT DROP IT.
#
# The record of a visitor in `quotation` state holds `copy`: the exact basket object the JSON call
# answers, with `at` (when Odoo was read), `version` (what pay.payable said), `who` (guest or account)
# and, for an account, `sess` (a hash of the signed-in session, so a different person on the same
# browser never gets the last person's copy). A view is served from it. Building it costs two reads:
# shop.basket (lines, totals, bands) and pay.payable (the version).
#
# THE COPY IS DROPPED (and the next read rebuilds it) on:
#   1  a write through the basket by this visitor        quotation_change
#   2  a refusal that says the quotation is not this visitor's basket any more, or pay.payable
#      answering cancelled, expired, already-paid, not-a-quotation: the record is `ended`
#   3  the payment start: a live version that differs replaces the copy (refresh); `changed` drops it
#   4  a payment event for the order (paid ends the record; others drop the copy)   order_event
#   5  sign-out (an account copy is never served without a session); a different session is a miss
#   6  its age: `basket_cache_ceiling` seconds (default 900; 0 is no ceiling). Nothing tells lazysite
#      of an edit made in Odoo, so this is what bounds it
#   7  a record shape not known (a miss, never an error)
# NOT an event, on purpose: a price change in Odoo. A line's price is fixed when Odoo makes it; the live
# read at payment catches the rest.
#
# A copy write never moves the record's `rev` (the tabs' compare-and-swap is about the basket, not
# about when it was read).
use strict;
use warnings;
use Digest::SHA                   qw(sha256_hex);
use Lazysite::Util                qw(log_event);
use Lazysite::Odoo::Basket        ();
use Lazysite::Odoo::Basket::Store ();
use Lazysite::Odoo::Basket::Lines ();
use Lazysite::Odoo::Basket::Match ();

our $CEILING_DEFAULT = 900;

sub _ceiling { my ($c) = @_; return defined $c && !ref $c && $c =~ /\A\d{1,7}\z/ ? $c + 0 : $CEILING_DEFAULT }
sub _binding { my ( $o, $role ) = @_; return ref $o->{bindings} eq 'HASH' ? $o->{bindings}{$role} : undef }
sub _ctx { my ($o) = @_; return ( mode => 'public', ( ref $o->{ctx} eq 'HASH' ? %{ $o->{ctx} } : () ) ) }
sub _sess { my ($o) = @_; my $s = ref $o->{ctx} eq 'HASH' ? $o->{ctx}{odoo_session} : undef; return defined $s && length $s ? substr( sha256_hex($s), 0, 16 ) : '' }

# The copy as it stands usable: { basket, rev, at } or undef.
# SM1513: a purge of `orders` (the read cache's own generation) retires every copy made before it; a copy with no `gen`
# counts as generation 0, so a basket copy made before the cache existed is read as it was until the first purge.
sub _orders_gen {
    my ($lz) = @_;
    require Lazysite::Odoo::ReadCache::Store;
    return Lazysite::Odoo::ReadCache::Store::gen( $lz, 'orders' );
}

sub _usable {
    my ( $rec, $o, $now, $lz ) = @_;
    my $c = $rec->{copy};
    return undef unless ref $c eq 'HASH' && ( $c->{v} // '' ) eq '1' && ref $c->{basket} eq 'HASH';
    return undef unless ( $c->{who} // '' ) eq ( $rec->{as} // 'guest' );
    return undef if ( $rec->{as} // '' ) eq 'account' && ( $c->{sess} // '' ) ne _sess($o);
    my $ceil = _ceiling( $o->{ceiling} );
    return undef if $ceil && ( $now - ( $c->{at} // 0 ) ) >= $ceil;
    return undef unless defined $c->{at} && $c->{at} =~ /\A\d{1,12}\z/;
    if ( defined $lz ) {
        my $g = _orders_gen($lz);
        return undef unless defined $g && $g == ( $c->{gen} // 0 );
    }
    return $c;
}

# SM1514: THE BASKET AS A PAGE MAY DRAW IT - from what is held, never from Odoo, and without a write.
# cached_view( $lz, key => visitor key [, now, ceiling, ctx => { odoo_session }, session => 0|1] ) -> one of
#   { ok => 1, state => 'empty' }                                 no key, no record, a hold that ended, or one that is unreadable
#   { ok => 1, state => 'lines', rev, basket }                    held lines, unpriced (prices are Odoo's; a page never asks)
#   { ok => 1, state => 'quotation', rev, basket }                the cached copy, while it is usable
#   { ok => 1, state => 'ended', rev, basket, [match] }           a paid or closed basket: nothing to draw, the match step if offered
#   { ok => 1, state => 'unknown', rev }                          a quotation with no usable copy (missing, aged out, retired,
#                                                                 another session's): the page script reads it live
# The record is read with peek (an expired hold is not unlinked: a render writes nothing), so a held-out
# record is simply empty here and the next call that may write removes it.
# A record this code cannot read as a basket (a line that is not a mapping, a revision that is not a number, a
# state it does not know) is `unknown`, never a dead page: the script reads it live and the endpoint decides.
sub cached_view {
    my ( $lz, %o ) = @_;
    my $out = eval { _cached_view( $lz, %o ) };
    return ref $out eq 'HASH' ? $out : { ok => 1, state => 'unknown', rev => 0 };
}

sub _cached_view {
    my ( $lz, %o ) = @_;
    my $now = $o{now} // time;
    my $id  = Lazysite::Odoo::Basket::Store::id_for( $o{key} );
    return { ok => 1, state => 'empty' } unless defined $id;
    my ( $rec, $st ) = Lazysite::Odoo::Basket::Store::peek( $lz, $id );
    return { ok => 1, state => 'empty' } unless $rec;
    return { ok => 1, state => 'empty' } if Lazysite::Odoo::Basket::Store::held_out( $rec, $now );
    my $state = $rec->{state} // '';
    return { ok => 1, state => 'unknown', rev => 0 } unless defined $rec->{rev} && !ref $rec->{rev} && $rec->{rev} =~ /\A[0-9]{1,12}\z/;
    my $rev = $rec->{rev} + 0;
    if ( $state eq 'lines' ) {
        my $sound = ref $rec->{lines} eq 'ARRAY' && !grep { ref $_ ne 'HASH' || !defined $_->{variant} || !defined $_->{quantity} } @{ $rec->{lines} };
        return { ok => 1, state => 'unknown', rev => $rev } unless $sound;
        return { ok => 1, state => 'lines', rev => $rev, basket => Lazysite::Odoo::Basket::Lines::shape($rec) };
    }
    if ( $state eq 'ended' ) {
        my $m = Lazysite::Odoo::Basket::Match::status( $rec, $now );
        return { ok => 1, state => 'ended', rev => $rev, basket => Lazysite::Odoo::Basket::Lines::shape(undef), ( $m ? ( match => $m ) : () ) };
    }
    if ( $state eq 'quotation' ) {
        my $acct = ( $rec->{as} // '' ) eq 'account';
        return { ok => 1, state => 'unknown', rev => $rev } if $acct && !$o{session};
        my $c = _usable( $rec, \%o, $now, $lz );
        return $c ? { ok => 1, state => 'quotation', rev => $rev, basket => $c->{basket} } : { ok => 1, state => 'unknown', rev => $rev };
    }
    return { ok => 1, state => 'unknown', rev => $rev }; # `creating`, or a state not known
}

# The live reads: ( $report, $payable, $failure ) - failure is { kind, code } when either read failed.
sub _live {
    my ( $rec, $o ) = @_;
    my $acct   = ( $rec->{as} // '' ) eq 'account';
    my %engine = $acct ? () : %{ Lazysite::Odoo::Basket::Store::shop_engine($rec) };
    my %pay = $acct ? () : ( order => $rec->{order}, access_token => $rec->{token} ); # pay.payable takes the name
    my $r = Lazysite::Odoo::Basket::send_op( $o->{docroot}, _binding( $o, $acct ? 'member_read' : 'read' ), $acct ? 'member_read' : 'read', {}, \%engine, _ctx($o) );
    return ( undef, undef, Lazysite::Odoo::Basket::failure($r) ) unless ref $r eq 'HASH' && $r->{ok} && ref $r->{report} eq 'HASH';
    my $p = Lazysite::Odoo::Basket::send_op( $o->{docroot}, _binding( $o, 'payable' ), 'payable', {}, \%pay, _ctx($o) );
    return ( undef, undef, Lazysite::Odoo::Basket::failure($p) ) unless ref $p eq 'HASH' && $p->{ok} && ref $p->{report} eq 'HASH';
    return ( $r->{report}, $p->{report}, undef );
}

my %ENDS = (
    'cancelled'       => 1,
    'expired'         => 1,
    'already-paid'    => 1,
    'not-a-quotation' => 1,
);

# read( $lz, key, docroot, bindings => { read, member_read, payable }, ctx => { odoo_session }, session => 0|1
#       [, now, ceiling] ) -> { ok => 1, rev, [cached], [stale], [ended], basket } | a refusal
sub view {
    my ( $lz, %o ) = @_;
    my $now = $o{now} // time;
    my $id  = Lazysite::Odoo::Basket::Store::id_for( $o{key} );
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'There is no visitor key.' ) unless defined $id;
    my ( $rec, $why ) = Lazysite::Odoo::Basket::Store::get( $lz, $id, now => $now );
    if ( $rec && ( $rec->{state} // '' ) eq 'ended' ) {
        my $m = Lazysite::Odoo::Basket::Match::status( $rec, $now ); # offered after payment only
        return { ok => 1, rev => $rec->{rev} + 0, basket => Lazysite::Odoo::Basket::Lines::shape(undef), ( $m ? ( match => $m ) : () ) };
    }
    return Lazysite::Odoo::Basket::Lines::view( $lz, %o, now => $now ) unless $rec && ( $rec->{state} // '' ) eq 'quotation';
    my $acct = ( $rec->{as} // '' ) eq 'account';
    if ( $acct && !$o{session} ) {                                   # event 5: signed out
        drop_copy( $lz, $id );
        return Lazysite::Odoo::Basket::Lines::refusal( 'signin-required', $rec, error => 'Sign in to see your basket.' );
    }
    if ( my $c = _usable( $rec, \%o, $now, $lz ) ) {
        return { ok => 1, rev => $rec->{rev} + 0, cached => 1, basket => $c->{basket} };
    }
    $o{orders_gen} = _orders_gen($lz); # taken before the reads: a purge during them leaves this copy retired
    my ( $rep, $pay, $f ) = _live( $rec, \%o );
    if ($f) {
        if ( $f->{kind} eq 'not-found' ) { finish( $lz, $id ); return { ok => 1, rev => $rec->{rev} + 0, ended => 1, basket => Lazysite::Odoo::Basket::Lines::shape(undef) } }
        my $old = ref $rec->{copy} eq 'HASH' && ref $rec->{copy}{basket} eq 'HASH' ? $rec->{copy}{basket} : undef;
        return { ok => 1, rev => $rec->{rev} + 0, cached => 1, stale => 1, basket => $old } if $old;
        return Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', $rec );
    }
    if ( defined $pay->{refusal} && $ENDS{ $pay->{refusal} } ) {
        finish( $lz, $id, $pay->{refusal} eq 'already-paid' ? 1 : 0 );
        return { ok => 1, rev => $rec->{rev} + 0, ended => 1, basket => Lazysite::Odoo::Basket::Lines::shape(undef) };
    }
    return build( $lz, $id, $rec, $rep, $pay, \%o, $now );
}

# build: shape the basket from the two reads, say what moved since the last copy, store the copy.
sub build {
    my ( $lz, $id, $rec, $rep, $pay, $o, $now ) = @_;
    my @notices;
    my $old = ref $rec->{copy} eq 'HASH' && ref $rec->{copy}{basket} eq 'HASH' ? $rec->{copy}{basket} : undef;
    my $tmp = { %$rec, order => ( ( $rec->{as} // '' ) eq 'account' && defined $rep->{name} ? $rep->{name} : $rec->{order} ) };
    my $b = Lazysite::Odoo::Basket::Lines::from_report( $tmp, $rep, version => ( $pay->{payable} ? $pay->{version} : undef ) );
    my %was = $old ? map { $_->{variant} => $_ } @{ $old->{lines} || [] } : ();
    for my $l ( @{ $b->{lines} } ) {
        push @notices, Lazysite::Odoo::Basket::Lines::notice( 'price-changed', variant => $l->{variant} ) if $was{ $l->{variant} } && ( $was{ $l->{variant} }{unit} // '' ) ne ( $l->{unit} // '' );
        push @notices, Lazysite::Odoo::Basket::Lines::notice( 'no-longer-available', variant => $l->{variant} ) if !$l->{orderable} && ( $l->{reason} // '' ) eq 'no-longer-available';
        push @notices, Lazysite::Odoo::Basket::Lines::notice( 'stock', variant => $l->{variant} ) if !$l->{orderable} && ( $l->{reason} // '' ) =~ /stock/;
    }
    $b->{notices} = \@notices;
    my $acct = ( $rec->{as} // '' ) eq 'account';
    my ($new) = Lazysite::Odoo::Basket::Store::update(
        $lz, $id,
        sub {
            my ($x) = @_;
            return 0 unless ( $x->{state} // '' ) eq 'quotation';
            if ($acct) {
                $x->{order} = $tmp->{order};
                $x->{order_id} = $rep->{order} + 0 if Lazysite::Odoo::Basket::Store::valid_order_id( $rep->{order} );
            }
            $x->{version} = $b->{version};
            $x->{copy} = { v => 1, at => $now + 0, gen => ( $o->{orders_gen} // 0 ), who => $x->{as} // 'guest', ( $acct ? ( sess => _sess($o) ) : () ), version => $b->{version}, basket => $b };
            return 1;
        },
        now => $now, keep_rev => 1
    );
    Lazysite::Odoo::Basket::Store::set_pointer( $lz, $tmp->{order}, $id ) if $acct && $new && defined $tmp->{order};
    return { ok => 1, rev => ( $new || $rec )->{rev} + 0, basket => $b };
}

# event 1 and the payment start's own: drop (or replace) the copy.
sub drop_copy {
    my ( $lz, $id, $bump ) = @_;
    my ($r) = Lazysite::Odoo::Basket::Store::update( $lz, $id, sub { my ($x) = @_; return 0 unless defined $x->{copy} || $bump; $x->{copy} = undef; return 1 }, ( $bump ? () : ( keep_rev => 1 ) ) );
    return $r ? 1 : 0;
}

# event 2: the quotation is not this visitor's basket any more.
sub finish {
    my ( $lz, $id, $paid ) = @_;
    my ($r) = Lazysite::Odoo::Basket::Store::update(
        $lz, $id,
        sub {
            my ($x) = @_;
            return 0 unless ( $x->{state} // '' ) eq 'quotation';
            _end( $x, $paid );
            return 1;
        }
    );
    return $r ? 1 : 0;
}

# Ends a quotation's record: the token and the copy are forgotten. A guest's PAID order keeps what its match
# needs (ruling 372 item 4; Lazysite::Odoo::Basket::Match): the address, and the token under another name,
# until the match is done or the ended record is removed. An order that was not paid is never matched, and
# its address goes with the record's end.
sub _end {
    my ( $x, $paid ) = @_;
    my $token = $x->{token};
    @$x{qw(state copy token version)} = ( 'ended', undef, undef, undef );
    if ( $paid && ( $x->{as} // '' ) eq 'guest' && defined $x->{email} ) {
        $x->{paid}        = time;
        $x->{match_token} = $token;
    }
    else { @$x{qw(email confirm match_token)} = ( undef, undef, undef ) }
    return;
}

# event 3: the payment start read live and says what the quotation is now.
# refresh( $lz, key, version => 'v1:..' [, basket => {...}, now ] ) replaces the copy's version (and the
# basket when given); no basket drops the copy so the next read rebuilds it.
sub refresh {
    my ( $lz, %o ) = @_;
    my $id  = Lazysite::Odoo::Basket::Store::id_for( $o{key} ) // return 0;
    my $now = $o{now}                                          // time;
    my ($r) = Lazysite::Odoo::Basket::Store::update(
        $lz, $id,
        sub {
            my ($x) = @_;
            return 0 unless ( $x->{state} // '' ) eq 'quotation';
            $x->{version} = $o{version};
            if ( ref $o{basket} eq 'HASH' ) { $x->{copy} = { v => 1, at => $now + 0, gen => ( _orders_gen($lz) // 0 ), who => $x->{as} // 'guest', ( defined $o{sess} ? ( sess => $o{sess} ) : () ), version => $o{version}, basket => $o{basket} } }
            else                            { $x->{copy} = undef }
            return 1;
        },
        now => $now, keep_rev => 1
    );
    return $r ? 1 : 0;
}

# event 4: a payment event for an order. `paid` ends the record (and forgets the token); the others drop
# the copy. The record is found through by-order/<name>. Returns 1 when a record was changed.
sub order_event {
    my ( $lz, $order, $what ) = @_;
    my ( $id, $st ) = Lazysite::Odoo::Basket::Store::id_for_order( $lz, $order );
    return 0 unless defined $id;
    my $paid = defined $what && $what eq 'paid' ? 1 : 0;
    my ($r) = Lazysite::Odoo::Basket::Store::update(
        $lz, $id,
        sub {
            my ($x) = @_;
            return 0 unless ( $x->{state} // '' ) eq 'quotation' && ( $x->{order} // '' ) eq $order;
            if ($paid) { _end( $x, 1 ) }
            else       { $x->{copy} = undef }
            return 1;
        }
    );
    return $r ? 1 : 0;
}

# event 1: a change to a quotation's lines. The caller's key, the op, variant and quantity; for an
# add the quantity is added to what Odoo holds now. Answers the rebuilt basket, or a refusal by kind.
sub quotation_change {
    my ( $lz, %o ) = @_;
    my $now = $o{now} // time;
    my $id  = Lazysite::Odoo::Basket::Store::id_for( $o{key} );
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'There is no visitor key.' ) unless defined $id;
    my ($rec) = Lazysite::Odoo::Basket::Store::get( $lz, $id, now => $now );
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'There is no quotation.' ) unless $rec && ( $rec->{state} // '' ) eq 'quotation';
    my $acct = ( $rec->{as} // '' ) eq 'account';
    return Lazysite::Odoo::Basket::Lines::refusal( 'signin-required', $rec, error => 'Sign in to change your basket.' ) if $acct && !$o{session};
    return Lazysite::Odoo::Basket::Lines::refusal( 'changed', $rec, error => 'The basket changed in another window.' ) if defined $o{rev} && $o{rev} != $rec->{rev};
    my $op  = $o{op} // '';
    my $qty = $o{quantity};
    if ( $op eq 'add' ) {
        my ( $rep, undef, $f ) = _live( $rec, \%o );
        return _failed( $lz, $id, $rec, $f ) if $f;
        my ($l) = grep { $_->{variant} == $o{variant} } @{ $rep->{lines} || [] };
        my $cur = $l ? Lazysite::Odoo::Basket::Lines::qty_parse( $l->{quantity} ) // 0 : 0;
        my $add = Lazysite::Odoo::Basket::Lines::qty_parse($qty);
        return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', $rec, error => 'The quantity is a number, with at most 6 decimals.' ) unless defined $add && $add > 0;
        $qty = Lazysite::Odoo::Basket::Lines::qty_text( $cur + $add );
    }
    elsif ( $op eq 'remove' ) { $qty = '0' }
    elsif ( $op ne 'set' ) { return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', $rec, error => 'The operation is add, set or remove.' ) }
    my %engine = $acct ? () : %{ Lazysite::Odoo::Basket::Store::shop_engine($rec) };
    my $role   = $acct ? 'member_set' : 'set';
    my $r = Lazysite::Odoo::Basket::send_op( $o{docroot}, _binding( \%o, $role ), $role, { variant => $o{variant} + 0, quantity => "$qty" }, \%engine, _ctx( \%o ), ( defined $o{idem} ? ( idem_key => $o{idem} ) : () ) );
    unless ( ref $r eq 'HASH' && $r->{ok} ) { return _failed( $lz, $id, $rec, Lazysite::Odoo::Basket::failure($r), variant => $o{variant} ) }
    drop_copy( $lz, $id, 1 );    # event 1: a change, so rev moves
    return view( $lz, %o, now => $now );
}

# A refusal from Odoo, in the basket's own words: stock and quantity keep the basket as it stands; gone
# ends the record; the rest is unavailable.
sub _failed {
    my ( $lz, $id, $rec, $f, %o ) = @_;
    my $kind = $f->{kind};
    if ( $kind eq 'not-found' ) {
        finish( $lz, $id );
        return { %{ Lazysite::Odoo::Basket::Lines::refusal( 'expired', undef, error => 'That basket is no longer open.' ) }, ended => 1 };
    }
    my %text = ( stock => 'That cannot be had in that quantity.', quantity => 'That quantity is not allowed.', invalid => 'That was not accepted.', unavailable => 'That could not be changed just now.' );
    my $out = Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', $rec, error => $text{$kind} // $text{unavailable} );
    $out->{kind}    = $kind;
    $out->{code}    = $f->{code}      if length( $f->{code} // '' );
    $out->{variant} = $o{variant} + 0 if defined $o{variant};
    return $out;
}

1;
