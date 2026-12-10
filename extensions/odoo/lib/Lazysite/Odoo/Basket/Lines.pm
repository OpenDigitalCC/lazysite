package Lazysite::Odoo::Basket::Lines;

# SM1480 decision 4, ruling 336, SM1514 R1, ruling 371 (plan sections 3 and 7): THE LINES
# MODEL. What a visitor does to a basket BEFORE a contact is given - add, set, remove
# and read - and the one shape every answer takes, so that the JSON route, the page
# script and the no-script form post all say the same thing for the same sequence.
#
# NOTHING HERE REACHES ODOO. Before a quotation exists the basket is a few lines in
# the store (Lazysite::Odoo::Basket::Store): a variant id and a quantity, which is text,
# as OOM takes it, and is never a float here (it is added in millionths, whole numbers).
# Prices, names, bands and totals are Odoo's and are never computed here: an answer
# carries them only when the caller gives a `priced` table read from Odoo (the route
# does, plan section 9), and carries them empty, with totals.complete 0, when it does not.
#
# THE VERBS. `add` adds the quantity to what the basket holds (and makes the line);
# `set` is the absolute quantity, and `0` removes; `remove` is `set` with 0, and removing
# what is not there is no error. A basket holds at most 50 lines, as shop.basket_from
# takes at most 50.
#
# `rev` IS OPTIONAL. When a caller sends one and it is not the record's, nothing is
# changed and the answer is kind `changed` with the basket as it now is, so two tabs
# never overwrite each other. A basket that does not exist yet is revision 0.
#
# THE ANSWER. { ok => 1, rev, basket => {...} } or { ok => 0, kind, error, basket => {...} }.
# The basket is the plan's section 7 object. NEVER in it: the token, the visitor key,
# the record's name, Odoo's words. A notice carries a kind and a fixed plain text of
# ours, never text from Odoo.
#
# STATE. Only a record in `lines` (or none, or an `ended` one, which starts a fresh
# cycle) is changed here. A record in `creating` or `quotation` is not a pre-contact
# basket: the answer is kind `not-lines` naming the state, and the route sends it on.
use strict;
use warnings;
use POSIX                         ();
use Lazysite::Odoo::Basket::Store ();

our $MAX_LINES = 50;
our $SCALE     = 1_000_000;

# The notices a basket answer may carry, each with the plain text that is said for it.
# The text is ours and never Odoo's. A kind not here is never made.
my %NOTICE = (
    'price-changed'       => 'A price has changed since you added this.',
    'stock'               => 'There is not enough of this in stock.',
    'held'                => 'This could not be added to your basket.',
    'no-longer-available' => 'This is no longer available.',
    'guest-basket'        => 'You have a basket that was started before you signed in.',
    'expired-hold'        => 'Your basket was held for 7 days and has been cleared.',
);

sub notice_kinds { my @k = sort keys %NOTICE; return @k }

# notice( $kind [, variant => N, text => 'our own words'] ) -> { kind, [variant], text }, or undef for an unknown kind.
sub notice {
    my ( $kind, %o ) = @_;
    return undef unless defined $kind && exists $NOTICE{$kind};
    return { kind => $kind, ( defined $o{variant} ? ( variant => $o{variant} + 0 ) : () ), text => $o{text} // $NOTICE{$kind} };
}

# ---- quantities: text in, text out, whole millionths between ----------------

# The quantity in millionths, or undef when it is not a number of this shape: digits,
# at most 9 before the point and 6 after it. A reference, a sign, an exponent and
# text of any other shape are not quantities.
sub qty_parse {
    my ($t) = @_;
    return undef unless defined $t && !ref $t && "$t" =~ /\A([0-9]{1,9})(?:\.([0-9]{1,6}))?\z/;
    my ( $w, $f ) = ( $1, $2 // '' );
    $f .= '0' x ( 6 - length $f );
    return $w * $SCALE + $f;
}

sub qty_text {
    my ($m) = @_;
    my $w   = int( $m / $SCALE );
    my $f   = sprintf( '%06d', $m % $SCALE );
    $f =~ s/0+\z//;
    return length $f ? "$w.$f" : "$w";
}

sub _variant {
    my ($v) = @_;
    return undef unless defined $v && !ref $v && "$v" =~ /\A[1-9][0-9]{0,9}\z/ && $v <= 2147483647;
    return $v + 0;
}

# ---- the answer -------------------------------------------------------------

sub _iso { my ($t) = @_; return POSIX::strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime $t ) }

# shape( $record_or_undef [, priced => { variant => { name, uom, unit, subtotal, total, band, orderable, reason } },
#                           currency => 'GBP', notices => [ ... ] ] ) -> the basket object
#
# A line a `priced` table does not know is shown with what we hold (its variant and
# quantity) and nulls for the rest. totals.complete is 0 until a quotation exists.
sub shape {
    my ( $rec, %o ) = @_;
    my $priced = ref $o{priced} eq 'HASH' ? $o{priced} : {};
    my @lines;
    my $units = 0;
    for my $l ( @{ ref $rec eq 'HASH' && ref $rec->{lines} eq 'ARRAY' ? $rec->{lines} : [] } ) {
        my $p = ref $priced->{ $l->{variant} } eq 'HASH' ? $priced->{ $l->{variant} } : {};
        push @lines, {
            variant   => $l->{variant} + 0,
            quantity  => "$l->{quantity}",
            name      => $p->{name},
            uom       => $p->{uom},
            unit      => $p->{unit},
            subtotal  => $p->{subtotal},
            total     => $p->{total},
            band      => $p->{band},
            orderable => defined $p->{orderable} ? ( $p->{orderable} ? 1 : 0 ) : undef,
            reason    => $p->{reason},
        };
        $units += qty_parse( $l->{quantity} ) // 0;
    }
    my $state = ref $rec eq 'HASH' ? $rec->{state} : 'lines';
    return {
        state    => $state,
        order    => ( ref $rec eq 'HASH' && $state ne 'lines' ? $rec->{order} : undef ),
        as       => ref $rec eq 'HASH' ? ( $rec->{as} // 'guest' ) : 'guest',
        currency => $o{currency},
        lines    => \@lines,
        units    => qty_text($units),
        totals => { untaxed => undef, tax => undef, delivery => undef, total => undef, complete => 0 },
        version => undef,
        expires => ( ref $rec eq 'HASH' && $state eq 'lines' && defined $rec->{expires} ? _iso( $rec->{expires} ) : undef ),
        notices => [ grep { ref $_ eq 'HASH' } @{ $o{notices} || [] } ],
        can_pay => 0,
    };
}

# from_report( $record, \%report [, notices => [...], version => 'v1:...'] ) -> the basket object of a
# quotation, from what shop.basket reports: the lines with their name, unit, price, band, orderable
# and reason, and the totals, every figure as the decimal text Odoo gave and none computed here.
# `can_pay` is 1 when there is something to pay for and every line can be had.
sub from_report {
    my ( $rec, $rep, %o ) = @_;
    $rep = {} unless ref $rep eq 'HASH';
    my $text = sub { my ($v) = @_; return defined $v && !ref $v ? "$v" : undef };
    my @lines;
    my $units = 0;
    for my $l ( grep { ref $_ eq 'HASH' } @{ ref $rep->{lines} eq 'ARRAY' ? $rep->{lines} : [] } ) {
        push @lines, {
            variant   => $l->{variant} + 0,
            name      => $text->( $l->{name} ),
            quantity  => $text->( $l->{quantity} ) // '0',
            uom       => $text->( $l->{uom} ),
            unit      => $text->( $l->{unit} ),
            subtotal  => $text->( $l->{subtotal} ),
            total     => $text->( $l->{total} ),
            band      => $text->( $l->{band} ),
            orderable => $l->{orderable} ? 1 : 0,
            reason    => ( length( $l->{reason} // '' ) ? $text->( $l->{reason} ) : '' ),
        };
        $units += qty_parse( $l->{quantity} ) // 0;
    }
    my $t = ref $rep->{totals} eq 'HASH' ? $rep->{totals} : {};
    return {
        state    => 'quotation',
        order    => $rec->{order},
        as       => $rec->{as} // 'guest',
        currency => $text->( $rep->{currency} ),
        lines    => \@lines,
        units    => qty_text($units),
        totals => { ( map { $_ => $text->( $t->{$_} ) } qw(untaxed tax delivery total) ), complete => 1 },
        version => $o{version} // $rec->{version},
        expires => undef,
        notices => [ grep { ref $_ eq 'HASH' } @{ $o{notices} || [] } ],
        can_pay => ( @lines && !grep { !$_->{orderable} } @lines ) ? 1 : 0,
    };
}

sub _ok {
    my ( $rec, %o ) = @_;
    return { ok => 1, rev => ref $rec eq 'HASH' ? $rec->{rev} + 0 : 0, basket => shape( $rec, %o ) };
}

# The refusals' words are ours. `kind` is the route's to map to a status.
my %WORDS = (
    invalid     => 'That request is not valid.',
    changed     => 'The basket has changed since you last saw it.',
    busy        => 'The basket is being changed. Try again.',
    full        => 'No more baskets can be held just now.',
    expired     => 'Your basket was held for 7 days and has been cleared.',
    'not-lines' => 'This basket is already a quotation.',
    unavailable => 'The basket cannot be read just now.',
);

sub refusal {
    my ( $kind, $rec, %o ) = @_;
    return { ok => 0, kind => $kind, error => $o{error} // $WORDS{$kind} // $WORDS{invalid}, rev => ref $rec eq 'HASH' ? $rec->{rev} + 0 : 0,
        basket => shape( $rec, %o ), ( defined $o{state} ? ( state => $o{state} ) : () ) };
}

# ---- reading ----------------------------------------------------------------

# view( $lz, key => visitor key [, now, priced, currency] ) -> an answer, and no record
# is made by looking. A basket held 7 days and gone says so once, in a notice.
sub view {
    my ( $lz, %o ) = @_;
    my $id = Lazysite::Odoo::Basket::Store::id_for( $o{key} );
    return refusal( 'invalid', undef, error => 'There is no visitor key.' ) unless defined $id;
    my ( $rec, $why ) = Lazysite::Odoo::Basket::Store::get( $lz, $id, now => $o{now} );
    return _ok( $rec, %o )                                         if $rec;
    return _ok( undef, %o, notices => [ notice('expired-hold') ] ) if $why eq 'expired';
    return refusal( 'unavailable', undef, %o ) if $why eq 'unreadable' || $why eq 'shape';
    return _ok( undef, %o );
}

# ---- changing ---------------------------------------------------------------

# change( $lz, key => visitor key, op => add | set | remove, variant => N [, quantity => text,
#         rev => N, now => N, hold_days => N, max_records => N, priced, currency ] ) -> an answer
sub change {
    my ( $lz, %o ) = @_;
    my $id = Lazysite::Odoo::Basket::Store::id_for( $o{key} );
    return refusal( 'invalid', undef, error => 'There is no visitor key.' ) unless defined $id;
    my $op = $o{op};
    return refusal( 'invalid', undef, error => 'The operation is add, set or remove.' )
        unless defined $op && !ref $op && $op =~ /\A(?:add|set|remove)\z/;
    my $variant = _variant( $o{variant} );
    return refusal( 'invalid', undef, error => 'The product is not one that can be ordered.' ) unless defined $variant;
    return refusal( 'invalid', undef, error => 'The revision is a whole number.' )
        if defined $o{rev} && ( ref $o{rev} || $o{rev} !~ /\A[0-9]{1,12}\z/ );
    my $qty;
    if ( $op ne 'remove' ) {
        $qty = qty_parse( $o{quantity} );
        return refusal( 'invalid', undef, error => 'The quantity is a number, with at most 6 decimals.' ) unless defined $qty;
        return refusal( 'invalid', undef, error => 'The quantity to add is more than nothing.' ) if $op eq 'add' && $qty == 0;
    }
    else { $qty = 0 }

    my %res;
    my $cb = sub {
        my ($r) = @_;
        if ( ( $r->{state} // '' ) eq 'ended' ) {
            my $fresh = Lazysite::Odoo::Basket::Store::new_record( $id, now => $o{now} // time, hold_days => $o{hold_days}, visitor => $r->{visitor} );
            %$r = %$fresh;
        }
        if ( $r->{state} ne 'lines' ) { $res{state} = $r->{state}; $res{not_lines} = 1; return 0 }
        if ( defined $o{rev} && $o{rev} != $r->{rev} ) { $res{changed} = 1; return 0 }
        my ($line) = grep { $_->{variant} == $variant } @{ $r->{lines} };
        my $to = $op eq 'add' ? ( $line ? qty_parse( $line->{quantity} ) : 0 ) + $qty : $qty;
        return refusal_in( \%res, 'The quantity is more than a basket can hold.' ) if $to >= 1_000_000_000 * $SCALE;
        if ( $to == 0 ) {
            return 0 unless $line;    # nothing there to remove
            $r->{lines} = [ grep { $_->{variant} != $variant } @{ $r->{lines} } ];
            return 1;
        }
        if ($line) { $line->{quantity} = qty_text($to) }
        else {
            return refusal_in( \%res, "A basket holds at most $MAX_LINES different products." ) if @{ $r->{lines} } >= $MAX_LINES;
            push @{ $r->{lines} }, { variant => $variant, quantity => qty_text($to) };
        }
        return 1;
    };
    my $make = $op eq 'remove' ? undef : { visitor => Lazysite::Odoo::Basket::Store::visitor_for( $o{key} ) };
    my ( $rec, $why, $info ) = Lazysite::Odoo::Basket::Store::update(
        $lz, $id, $cb,
        ( $make ? ( create => $make ) : () ),
        now => $o{now}, hold_days => $o{hold_days}, max_records => $o{max_records}, wait => $o{wait}
    );
    $info ||= {};
    my $note = $info->{expired} ? [ notice('expired-hold') ] : [];
    if ($rec) {
        return refusal( 'not-lines', $rec, %o, state => $res{state} ) if $res{not_lines};
        return refusal( 'changed', $rec, %o )                         if $res{changed};
        return refusal( 'invalid', $rec, %o, error => $res{error} )   if $res{error};
        return _ok( $rec, %o, notices => $note );
    }
    return refusal( 'not-lines', undef, %o, state => $res{state} ) if $res{not_lines};
    return refusal( 'changed', undef, %o )                         if $res{changed};
    return refusal( 'invalid', undef, %o, error => $res{error} )   if $res{error};
    return refusal( 'expired', undef, %o, notices => [ notice('expired-hold') ] ) if $why eq 'expired' || ( $info->{expired} && $why eq 'absent' );
    return refusal( 'changed', undef, %o ) if $why eq 'absent' && defined $o{rev} && $o{rev} != 0;
    return _ok( undef, %o ) if $why eq 'absent';    # a remove of what was never held
    return refusal( 'busy', undef, %o ) if $why eq 'busy';
    return refusal( 'full', undef, %o ) if $why eq 'full';
    return refusal( 'invalid', undef, %o, error => 'That basket cannot hold that.' ) if $why =~ /\A(?:invalid|too large)/;
    return refusal( 'unavailable', undef, %o );
}

sub refusal_in { my ( $res, $text ) = @_; $res->{error} = $text; return 0 }

1;
