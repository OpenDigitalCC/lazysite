package Lazysite::Odoo::Basket::Move;

# SM1480 decision 4, ruling 336, ruling 371 (plan section 4): THE MOMENT LINES BECOME A QUOTATION.
#
# Until a visitor gives a contact the basket is the store's lines (Lazysite::Odoo::Basket::Lines).
# From the contact on it IS an Odoo quotation and lazysite holds only its name, a guest's access
# token and a cached copy. This module makes that move, and nothing else.
#
# THE GUEST. `contact` takes the checkout contact form (ruling 371 q1): name, email, street, city,
# zip, country, and optional street2 and phone. An email or phone ALONE is kept in the record with
# the lines and nothing is made (shop.guest_basket needs the whole form and a guest cannot add an
# address afterwards). With the whole form:
#   1. the record is written ahead: state `creating`, the contact and an `idem` value (128 random
#      bits) - to disk BEFORE Odoo is asked, so a crash leaves what a retry needs;
#   2. shop.guest_basket runs with Idempotency-Key = idem, `public`, applied at once;
#   3. the answer's change `returned` carries `order`, `name` and `access_token` ONCE, and the token
#      is taken in this request, in memory, to the record;
#   4. the record becomes `quotation`: order name, token, `as` guest; lines and contact are gone
#      (Odoo holds the partner from then on); the by-order pointer is written.
# A REFUSED create (a held row, `usage`, a line out of stock) returns the record to `lines`, the
# contact kept for a retry until day 7, and says why by kind. An answer that cannot be told (the
# transport failed) also returns it to `lines` but keeps `idem`, so a retry with the same contact
# asks again with the same key.
#
# THE HAZARD (plan section 4, ruling 371 q6). If Odoo applied the change and the token was lost -
# the process died before step 4 wrote it, or the answer came without one because this was a repeat
# of an `idem` - the quotation exists and lazysite cannot reach it. It is logged BY NAME
# (`basket quotation unreachable`, with the order's name and a hash of the idem, never the token),
# the record goes back to `lines` with a fresh idem, and the visitor is told to give the contact
# again, which makes a second quotation. The shop.abandoned binding
# (a scheduled binding, credential: service) cancels the first. Better, and asked of OOM: a caller-supplied access_token.
#
# THE SIGNED-IN PERSON has a quotation from the first line (the account is the contact): the first
# add runs shop.line through the session binding; a person who signs in after lines were held has
# them moved by ONE shop.basket_from, and the rows Odoo held come back once as `held` notices.
# A guest who signs in after giving a contact keeps the guest quotation under its token: no merge,
# a `guest-basket` notice (ruling 371 q5).
#
# NEVER IN AN ANSWER OR A LOG: the token, the contact's values, Odoo's words.
use strict;
use warnings;
use Digest::SHA                   qw(sha256_hex);
use Lazysite::Util                qw(log_event);
use Lazysite::Endpoint            ();
use Lazysite::Odoo::Basket        ();
use Lazysite::Odoo::Basket::Store ();
use Lazysite::Odoo::Basket::Lines ();

our $CREATING_BUSY = 60;    # seconds a `creating` record is taken to be in flight

# FOR TESTS ONLY: called after Odoo applied the create and before the record is written.
our $AFTER_CREATE;

my @CONTACT = qw(name email street street2 city zip country phone);
my @NEEDED  = qw(name email street city zip country);

# validate_contact( \%in ) -> ( \%clean, 0, $error ). Limits as shop.guest_basket states them: at
# most 128 characters, no control character, no angle bracket, an email shape. A field that is not
# one of the contact's is dropped.
sub validate_contact {
    my ($in) = @_;
    return ( undef, 0, 'The contact is not valid.' ) unless ref $in eq 'HASH';
    my %c;
    for my $f (@CONTACT) {
        my $v = $in->{$f};
        next unless defined $v;
        return ( undef, 0, "The $f is not valid." ) if ref $v;
        $v =~ s/\A\s+|\s+\z//g;
        next unless length $v;
        return ( undef, 0, "The $f is not valid." ) if length $v > 128 || $v =~ /[\x00-\x1f\x7f<>]/;
        $c{$f} = $v;
    }
    return ( undef, 0, 'The email is not valid.' ) if defined $c{email} && $c{email} !~ /\A[^@\s]{1,64}\@[^@\s]{1,100}\.[^@\s.]{2,}\z/;
    return ( undef, 0, 'The phone number is not valid.' ) if defined $c{phone} && $c{phone} !~ /\A[0-9+().\- ]{5,32}\z/;
    return ( undef, 0, 'The country is a two-letter code.' ) if defined $c{country} && $c{country} !~ /\A[A-Za-z]{2}\z/;
    $c{country} = uc $c{country} if defined $c{country};
    return ( \%c, 0, '' );
}

sub _ctx {
    my (%o) = @_;
    return ( mode => 'public', ( ref $o{ctx} eq 'HASH' ? %{ $o{ctx} } : () ) );
}

sub _binding { my ( $o, $role ) = @_; return ref $o->{bindings} eq 'HASH' ? $o->{bindings}{$role} : undef }

# ---- the guest -------------------------------------------------------------

# contact( $lz, docroot => , key => , contact => {...}, bindings => { create => id }, ctx => {...} [, now, hold_days] )
#   -> an answer ( Lines' shape )
sub contact {
    my ( $lz, %o ) = @_;
    my $id = Lazysite::Odoo::Basket::Store::id_for( $o{key} );
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'There is no visitor key.' ) unless defined $id;
    my ( $clean, $unused, $err ) = validate_contact( $o{contact} );
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => $err ) unless $clean;
    my $now = $o{now} // time;

    # 1. write ahead
    my %res;
    my $cb = sub {
        my ($r) = @_;
        my $was = $r->{state} // '';
        if ( $was ne 'lines' && $was ne 'creating' ) { $res{not_lines} = $was; return 0 }
        if ( $was eq 'creating' && $now - ( $r->{creating_at} // 0 ) < $CREATING_BUSY ) { $res{busy} = 1; return 0 }
        unless ( @{ $r->{lines} } ) { $res{empty} = 1; return 0 }
        my $same = $was eq 'creating' || defined $r->{idem};
        my $prev = $r->{contact}      || {};
        $r->{contact} = { %$prev, %$clean };
        unless ( defined $r->{contact}{email} || defined $r->{contact}{phone} ) { $res{noreach} = 1; return 0 }
        my $complete = ( grep { !defined $r->{contact}{$_} } @NEEDED ) ? 0 : 1;
        unless ($complete) { $res{partial} = 1; return 1 }
        my $same_contact = $same && defined $r->{idem} && join( "\x1f", map { $prev->{$_} // '' } @CONTACT ) eq join( "\x1f", map { $r->{contact}{$_} // '' } @CONTACT );
        $r->{idem}  = $same_contact ? $r->{idem} : Lazysite::Endpoint::random_hex(16);
        $res{idem}  = $r->{idem};
        $r->{state} = 'creating';
        $r->{creating_at} = $now + 0;
        $res{lines}       = [ map { { %$_ } } @{ $r->{lines} } ];
        $res{contact}     = { %{ $r->{contact} } };
        return 1;
    };
    my ( $rec, $why ) = Lazysite::Odoo::Basket::Store::update( $lz, $id, $cb, now => $now, hold_days => $o{hold_days}, wait => $o{wait} );
    unless ($rec) {
        return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'Give an email address or a phone number.' ) if $res{noreach};
        return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'Add something to the basket first.' ) if $res{empty};
        return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'Add something to the basket first.' ) if $why eq 'absent';
        return Lazysite::Odoo::Basket::Lines::refusal( 'busy', undef ) if $why eq 'busy';
        return Lazysite::Odoo::Basket::Lines::refusal( 'expired', undef, notices => [ Lazysite::Odoo::Basket::Lines::notice('expired-hold') ] ) if $why eq 'expired';
        return Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', undef );
    }
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', $rec, error => 'Give an email address or a phone number.' ) if $res{noreach};
    return Lazysite::Odoo::Basket::Lines::refusal( 'not-lines', $rec, state => $res{not_lines} ) if $res{not_lines};
    return Lazysite::Odoo::Basket::Lines::refusal( 'busy', $rec ) if $res{busy};
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', $rec, error => 'Add something to the basket first.' ) if $res{empty};
    return { ok => 1, rev => $rec->{rev} + 0, basket => Lazysite::Odoo::Basket::Lines::shape($rec) } if $res{partial};

    # 2. ask Odoo, with the idem as the idempotency key
    my %in = ( %{ $res{contact} }, lines => [ map { { variant => $_->{variant} + 0, quantity => "$_->{quantity}" } } @{ $res{lines} } ] );
    my $r = Lazysite::Odoo::Basket::send_op( $o{docroot}, _binding( \%o, 'create' ), 'create', \%in, {}, _ctx(%o), idem_key => $res{idem} );

# a refusal: back to lines, the contact kept; an answer that cannot be told keeps the idem
    unless ( ref $r eq 'HASH' && $r->{ok} ) {
        my $f    = Lazysite::Odoo::Basket::failure($r);
        my $keep = $f->{kind} eq 'unavailable' ? 1 : 0;
        my ($back) = Lazysite::Odoo::Basket::Store::update( $lz, $id, sub { my ($x) = @_; return 0 unless ( $x->{state} // '' ) eq 'creating'; $x->{state} = 'lines'; delete $x->{creating_at}; delete $x->{idem} unless $keep; return 1 }, now => $now );
        my %text = ( stock => 'Something in your basket cannot be had in that quantity.', invalid => 'Your details were not accepted.', quantity => 'That quantity is not allowed.',
            'not-found' => 'Your basket cannot be started.', unavailable => 'Your basket cannot be started just now. Try again.' );
        my $kind = $f->{kind} eq 'not-found' ? 'unavailable' : $f->{kind};
        log_event( 'WARN', 'odoo-basket', 'a quotation was refused', kind => $kind, code => $f->{code} // '' );
        return { %{ Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', $back, error => $text{ $f->{kind} } ) }, kind => $kind, ( defined $f->{code} && length $f->{code} ? ( code => $f->{code} ) : () ) };
    }

    # 3. the order, and the token that comes once
    my $ret = Lazysite::Odoo::Basket::returned($r);
    my ( $name, $token ) = ( $ret->{name}, $ret->{access_token} );
    unless ( defined $name && !ref $name && $name =~ /\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/ && defined $token && !ref $token && $token =~ /\A[\x21-\x7e]{1,256}\z/ ) {
        _lost( $lz, $id, $name, $res{idem}, $now );
        return Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', undef, error => 'Your basket could not be started. Give your details again.' );
    }
    $AFTER_CREATE->() if $AFTER_CREATE;

    # 4. the record is the quotation's pointer from now on
    my ( $done, $dwhy ) = Lazysite::Odoo::Basket::Store::update(
        $lz, $id,
        sub {
            my ($x) = @_;
            @$x{qw(state order token as)} = ( 'quotation', $name, $token, 'guest' );
            $x->{order_id} = Lazysite::Odoo::Basket::Store::valid_order_id( $ret->{order} ) ? $ret->{order} + 0 : undef;
            $x->{lines}   = [];
            $x->{contact} = undef;

# ruling 372 (item 4): the address alone is kept, for the code a match needs after payment (the
# record is 0600); it is wiped when the code is checked or the record ends. The rest of the contact is Odoo's.
            $x->{email} = $res{contact}{email};
            delete $x->{idem};
            delete $x->{creating_at};
            $x->{copy} = undef;
            return 1;
        },
        now => $now
    );
    unless ($done) {
        log_event( 'ERROR', 'odoo-basket', 'basket quotation unreachable: Odoo made it and the record could not be written', order => $name, idem => substr( sha256_hex( $res{idem} ), 0, 16 ), why => $dwhy );
        return Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', undef, error => 'Your basket could not be started. Give your details again.' );
    }
    Lazysite::Odoo::Basket::Store::set_pointer( $lz, $name, $id );
    my %show = ( %$done, lines => $res{lines} );
    return { ok => 1, rev => $done->{rev} + 0, basket => Lazysite::Odoo::Basket::Lines::shape( \%show ) };
}

# The quotation exists in Odoo and its token was not got: say it by name, and start over.
sub _lost {
    my ( $lz, $id, $name, $idem, $now ) = @_;
    log_event( 'ERROR', 'odoo-basket', 'basket quotation unreachable: Odoo made it and no access token came back',
        order => ( defined $name && !ref $name ? $name : '' ), idem => substr( sha256_hex( $idem // '' ), 0, 16 ) );
    Lazysite::Odoo::Basket::Store::update( $lz, $id, sub { my ($x) = @_; return 0 unless ( $x->{state} // '' ) eq 'creating'; $x->{state} = 'lines'; delete $x->{idem}; delete $x->{creating_at}; return 1 }, now => $now );
    return;
}

# ---- the signed-in person ----------------------------------------------------

# member_change( $lz, docroot, key, op, variant, quantity, bindings => { member_set, member_read }, ctx )
#   the first change of a signed-in person: shop.line through the session binding makes (or finds)
#   their basket; the record goes straight to `quotation` as `account`.
sub member_change {
    my ( $lz, %o ) = @_;
    my $id = Lazysite::Odoo::Basket::Store::id_for( $o{key} );
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'There is no visitor key.' ) unless defined $id;
    my $now = $o{now} // time;
    my $qty = $o{quantity};
    if ( $o{op} eq 'add' ) {
        my $have = member_read_report( \%o );
        my $cur  = 0;
        if ( $have && ref $have->{lines} eq 'ARRAY' ) { my ($l) = grep { $_->{variant} == $o{variant} } @{ $have->{lines} }; $cur = Lazysite::Odoo::Basket::Lines::qty_parse( $l->{quantity} ) // 0 if $l }
        my $add = Lazysite::Odoo::Basket::Lines::qty_parse($qty);
        return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'The quantity is a number, with at most 6 decimals.' ) unless defined $add;
        $qty = Lazysite::Odoo::Basket::Lines::qty_text( $cur + $add );
    }
    elsif ( $o{op} eq 'remove' ) { $qty = '0' }
    my $r = Lazysite::Odoo::Basket::send_op( $o{docroot}, _binding( \%o, 'member_set' ), 'member_set', { variant => $o{variant} + 0, quantity => "$qty" }, {}, _ctx(%o) );
    unless ( ref $r eq 'HASH' && $r->{ok} ) {
        my $f    = Lazysite::Odoo::Basket::failure($r);
        my $kind = $f->{kind} eq 'not-found' ? 'unavailable' : $f->{kind};
        return { %{ Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', undef, error => 'That could not be changed just now.' ) }, kind => $kind, ( length( $f->{code} // '' ) ? ( code => $f->{code} ) : () ) };
    }
    my $rep = member_read_report( \%o ) or return Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', undef );
    return _become_account( $lz, $id, $rep, $now, [] );
}

# The person's basket as shop.basket reports it, or undef.
sub member_read_report {
    my ($o) = @_;
    my $r = Lazysite::Odoo::Basket::send_op( $o->{docroot}, _binding( $o, 'member_read' ), 'member_read', {}, {}, _ctx(%$o) );
    return undef unless ref $r eq 'HASH' && $r->{ok} && ref $r->{report} eq 'HASH';
    return $r->{report};
}

sub _become_account {
    my ( $lz, $id, $rep, $now, $notices, %o ) = @_;
    my $name = $rep->{name};
    return Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', undef ) unless defined $name && !ref $name && $name =~ /\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/;
    my ($rec) = Lazysite::Odoo::Basket::Store::update(
        $lz, $id,
        sub {
            my ($x) = @_;
            @$x{qw(state order as)} = ( 'quotation', $name, 'account' );
            $x->{order_id} = Lazysite::Odoo::Basket::Store::valid_order_id( $rep->{order} ) ? $rep->{order} + 0 : undef;
            @$x{qw(lines contact token copy)} = ( [], undef, undef, undef );
            delete $x->{idem};
            return 1;
        },
        create => { visitor => $o{visitor} // '' },
        now    => $now
    );
    return Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', undef ) unless $rec;
    Lazysite::Odoo::Basket::Store::set_pointer( $lz, $name, $id );
    return { ok => 1, rev => $rec->{rev} + 0, basket => Lazysite::Odoo::Basket::Lines::from_report( $rec, $rep, notices => $notices ) };
}

# sync( $lz, docroot, key, session => 1, bindings, ctx [, now] ) -> { moved, notices, answer }
#
# Called by the first basket call that sees a signed-in person. A record in `lines` with lines is
# moved by ONE shop.basket_from: the person's basket takes the held lines, and the rows Odoo held come
# back as `held` notices, once (the record is a quotation after, so the next call has no lines to move).
# A guest quotation of a person who has since signed in is left under its token and named in a
# `guest-basket` notice, on every call while it stands.
sub sync {
    my ( $lz, %o ) = @_;
    my %out = ( moved => 0, notices => [] );
    return \%out unless $o{session};
    my $id = Lazysite::Odoo::Basket::Store::id_for( $o{key} );
    return \%out unless defined $id;
    my $now = $o{now} // time;
    my ( $rec, $why ) = Lazysite::Odoo::Basket::Store::get( $lz, $id, now => $now );
    return \%out unless $rec;
    if ( ( $rec->{state} // '' ) eq 'quotation' && ( $rec->{as} // '' ) eq 'guest' ) {
        push @{ $out{notices} }, Lazysite::Odoo::Basket::Lines::notice('guest-basket');
        return \%out;
    }
    return \%out unless ( $rec->{state} // '' ) eq 'lines' && @{ $rec->{lines} };
    my @lines = map { { variant => $_->{variant} + 0, quantity => "$_->{quantity}" } } @{ $rec->{lines} };
    my $r = Lazysite::Odoo::Basket::send_op( $o{docroot}, _binding( \%o, 'member_create' ), 'member_create', { lines => \@lines }, {}, _ctx(%o) );
    unless ( ref $r eq 'HASH' && $r->{ok} ) {
        my $f = Lazysite::Odoo::Basket::failure($r);
        $out{answer} = { %{ Lazysite::Odoo::Basket::Lines::refusal( 'unavailable', $rec, error => 'Your basket could not be moved to your account just now.' ) }, kind => ( $f->{kind} eq 'not-found' ? 'unavailable' : $f->{kind} ) };
        return \%out;
    }
    my $ret  = Lazysite::Odoo::Basket::returned($r);
    my @held = ref $ret->{held} eq 'ARRAY' ? @{ $ret->{held} } : ();
    my @notices = map { Lazysite::Odoo::Basket::Lines::notice( 'held', variant => $_->{variant} ) } grep { ref $_ eq 'HASH' && defined $_->{variant} } @held;
    my $rep = member_read_report( \%o ) || { name => $ret->{name}, lines => [], totals => {} };
    my $ans = _become_account( $lz, $id, $rep, $now, \@notices, visitor => $rec->{visitor} );
    $out{moved}   = $ans->{ok} ? 1 : 0;
    $out{answer}  = $ans;
    $out{notices} = \@notices;
    return \%out;
}

1;
