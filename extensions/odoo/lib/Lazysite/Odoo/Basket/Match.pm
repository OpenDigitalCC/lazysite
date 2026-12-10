package Lazysite::Odoo::Basket::Match;

# SM1480 ruling 372 (items 2, 4 and 6), plan section 7 steps C2 to C5: A GUEST IS MATCHED TO THE CUSTOMER WHO
# HOLDS THEIR EMAIL ADDRESS, AFTER THE ADDRESS IS CONFIRMED AND THE ORDER PAID.
#
# THE ACTION is the basket route's `match` (Lazysite::Odoo::Basket::Route::_post), behind the same CSRF kit and
# caps as add, set, remove and contact. It is one action with three steps, by what the request carries and
# what the record holds:
#
#   { op: match }              no code is live and the address is not confirmed: mail a code (Confirm::start)
#   { op: match, code: NNNNNN } check it (Confirm::check); a right one goes straight on to the match
#   { op: match }              the address is confirmed and the match not done (Odoo was not reached): ask again
#
# WHEN IT IS OFFERED. On the return page, after payment only, never before: the order is paid and the record
# `ended` with `paid` set (Copy::order_event, or pay.payable saying already-paid). A guest's basket that is
# not paid is refused and nothing is mailed. A paid order's record keeps, until the match is done or the
# record is removed (the prune clears an ended record after a day): the guest's `email` (the code is mailed
# to it), and `match_token`, the access token the ended record would otherwise have forgotten, which the
# shop.guest_match call needs. The answer to a read says which step is offered (`match`), and never the
# address.
#
# THE CALL. shop.guest_match is run through the binding `basket_binding_match`, a binding with
# `credential: service` (the operation runs as the site's service login and refuses a portal one). Its
# parameters are the engine's: `order` (the integer id) and `access_token` (Binding::ENGINE_PARAMS).
#
# THE ANSWER. Odoo answers `matched`, `none` or `ambiguous`; the visitor is told one plain sentence for each,
# and none names a customer, an id or an address (a guest must not learn who holds an address). Then:
#   matched    the cached copy is dropped, `matched` is set, and the token and address are forgotten
#   none       the guest stays a guest; the token and address are forgotten
#   ambiguous  the guest stays a guest; a WARN line (the order's name, no address) is where staff see it
# NEVER IN AN ANSWER OR A LOG: the code, the address, a partner's id or name, the token.
use strict;
use warnings;
use Lazysite::Util                  qw(log_event);
use Lazysite::Odoo::Basket          ();
use Lazysite::Odoo::Basket::Store   ();
use Lazysite::Odoo::Basket::Lines   ();
use Lazysite::Odoo::Basket::Confirm ();

# The sentence for each outcome: ours, one plain sentence, naming no one.
our %SAY = (
    matched => 'Your email address is confirmed and this order is now linked to your account.',
    none => 'Your email address is confirmed. This order stays as a guest order.',
    ambiguous => 'Your email address is confirmed. This order could not be linked to an account, and the shop has been told.',
);

# 1 when a match is offered for this record: a guest's paid order whose match is not done.
sub open_record {
    my ($rec) = @_;
    return 0 unless ref $rec eq 'HASH' && ( $rec->{state} // '' ) eq 'ended' && ( $rec->{as} // '' ) eq 'guest';
    return 0 unless defined $rec->{paid} && !$rec->{match_outcome};
    return 1;
}

# status( $rec, $now ) -> { step, ... } for a read of the basket, or undef when no match is offered.
#   step `send`     a code can be asked for
#   step `code`     a code was mailed: type it (`left` tries)
#   step `retry`    the address is confirmed and Odoo has not answered: the match can be asked again
#   step `done`     answered: `outcome` and `message`
sub status {
    my ( $rec, $now ) = @_;
    return undef unless ref $rec eq 'HASH' && ( $rec->{state} // '' ) eq 'ended' && ( $rec->{as} // '' ) eq 'guest' && defined $rec->{paid};
    $now //= time;
    if ( my $o = $rec->{match_outcome} ) { return { step => 'done', outcome => $o, message => $SAY{$o} } if $SAY{$o}; return undef }
    return { step => 'retry' } if $rec->{email_confirmed};
    my $c = $rec->{confirm};
    return { step => 'code', left => $Lazysite::Odoo::Basket::Confirm::TRIES - ( $c->{tries} // 0 ) } if ref $c eq 'HASH' && defined $c->{h} && $now < ( $c->{exp} // 0 );
    return undef unless defined $rec->{email} && length $rec->{email};
    return { step => 'send' };
}

sub _fail {
    my ( $kind, $rec, $error, %extra ) = @_;
    my $a = Lazysite::Odoo::Basket::Lines::refusal( $kind, $rec, error => $error );
    $a->{basket} = Lazysite::Odoo::Basket::Lines::shape(undef);
    $a->{match} = { %{ status( $rec, $extra{now} ) || {} }, %{ $extra{match} || {} } } if $rec;
    delete $a->{match} unless $a->{match} && %{ $a->{match} };
    return $a;
}

sub _ok {
    my ( $rec, $now, %extra ) = @_;
    return { ok => 1, rev => $rec->{rev} + 0, basket => Lazysite::Odoo::Basket::Lines::shape(undef), match => { %{ status( $rec, $now ) || {} }, %extra } };
}

# action( $lz, docroot =>, key =>, bindings => { match }, ctx =>, code => , now =>, mail_from => ) -> an answer
sub action {
    my ( $lz, %o ) = @_;
    my $now = $o{now} // time;
    my $id  = Lazysite::Odoo::Basket::Store::id_for( $o{key} );
    return Lazysite::Odoo::Basket::Lines::refusal( 'invalid', undef, error => 'There is no visitor key.' ) unless defined $id;
    my ($rec) = Lazysite::Odoo::Basket::Store::get( $lz, $id, now => $now );
    my $code = $o{code};
    $code = undef if defined $code && !ref $code && $code eq '';
    return _fail( 'invalid', $rec, 'The code is six digits.' ) if defined $code && !Lazysite::Odoo::Basket::Confirm::valid_code($code);

# a match is for a guest's paid order, and for nothing else: not before payment, not a signed-in basket
    return _fail( 'invalid', $rec, 'There is nothing to link to an account.' ) unless $rec && ( ( $rec->{state} // '' ) eq 'ended' ) && ( $rec->{as} // '' ) eq 'guest' && defined $rec->{paid};

    # already answered: the same sentence again, and nothing is asked of Odoo
    if ( my $out = $rec->{match_outcome} ) { return _ok( $rec, $now ) if $SAY{$out} }

    if ( !$rec->{email_confirmed} ) {
        if ( !defined $code ) {
            my $s = Lazysite::Odoo::Basket::Confirm::start( $lz, $id, docroot => $o{docroot}, now => $now, from => $o{mail_from} );
            unless ( $s->{ok} ) {
                my %say = (
                    rate => [ 'rate', 'A code was sent to that address a moment ago. Check your mail, or try again in a few minutes.' ],
                    mail => [ 'unavailable', 'A code could not be sent just now. Try again.' ],
                    'no-email' => [ 'invalid', 'There is nothing to link to an account.' ],
                    io => [ 'unavailable', 'A code could not be sent just now. Try again.' ],
                    'no-record' => [ 'invalid', 'There is nothing to link to an account.' ],
                );
                my ( $kind, $say ) = @{ $say{ $s->{why} } || $say{io} };
                my ($now_rec) = Lazysite::Odoo::Basket::Store::get( $lz, $id, now => $now );
                return _fail( $kind, $now_rec, $say, now => $now );
            }
            my ($now_rec) = Lazysite::Odoo::Basket::Store::get( $lz, $id, now => $now );
            return _ok( $now_rec, $now, sent => 1 );
        }
        my $c = Lazysite::Odoo::Basket::Confirm::check( $lz, $id, $code, now => $now );
        unless ( $c->{ok} ) {
            my %say = (
                wrong       => 'That code is not right.',
                expired     => 'That code has run out. Ask for a new one.',
                ended       => 'That was the third try. Ask for a new code.',
                'no-code'   => 'Ask for a code first.',
                invalid     => 'The code is six digits.',
                'no-record' => 'There is nothing to link to an account.',
            );
            my ($now_rec) = Lazysite::Odoo::Basket::Store::get( $lz, $id, now => $now );
            return _fail( 'invalid', $now_rec, $say{ $c->{why} } // $say{wrong}, now => $now );
        }
        ($rec) = Lazysite::Odoo::Basket::Store::get( $lz, $id, now => $now );
        return _fail( 'unavailable', undef, 'That could not be done just now.' ) unless $rec;
    }
    return _call( $lz, $id, $rec, %o, now => $now );
}

# The call to Odoo, the answer to the visitor and the record's change.
sub _call {
    my ( $lz, $id, $rec, %o ) = @_;
    my $now    = $o{now};
    my $engine = _engine($rec);
    unless ($engine) {
        log_event( 'WARN', 'odoo-basket', 'a guest match was skipped: the record holds no order id or no access token', order => $rec->{order} // '', case => 'no-order-id' );
        return _fail( 'unavailable', $rec, 'Linking this order to an account is not available just now.', now => $now );
    }
    my $r = Lazysite::Odoo::Basket::send_op( $o{docroot}, ref $o{bindings} eq 'HASH' ? $o{bindings}{match} : undef, 'match', {}, $engine, mode => 'public', ( ref $o{ctx} eq 'HASH' ? %{ $o{ctx} } : () ) );
    my $out;
    if ( ref $r eq 'HASH' && $r->{ok} ) {
        my $ret = Lazysite::Odoo::Basket::returned($r);
        $out = $ret->{outcome} if defined $ret->{outcome} && !ref $ret->{outcome} && $ret->{outcome} =~ /\A(?:matched|none|ambiguous)\z/;
    }
    elsif ( ref $r eq 'HASH' && ( $r->{code} // '' ) eq 'not-a-guest' ) {

        # a second match, or an order Odoo already moved: it is done
        $out = 'matched';
    }
    unless ($out) {
        my $f = Lazysite::Odoo::Basket::failure($r);
        log_event( 'WARN', 'odoo-basket', 'a guest match was not answered', order => $rec->{order} // '', kind => $f->{kind}, code => $f->{code} // '' );
        return _fail( 'unavailable', $rec, 'Linking this order to an account is not available just now.', now => $now );
    }
    my ($done) = Lazysite::Odoo::Basket::Store::update(
        $lz, $id,
        sub {
            my ($x) = @_;
            $x->{match_outcome} = $out;
            $x->{matched}       = 1 if $out eq 'matched';
            $x->{email}         = undef;
            $x->{confirm}       = undef;
            $x->{match_token}   = undef;
            $x->{copy} = undef; # plan C5: the partner changed, so the pricelist and the totals may
            return 1;
        },
        now => $now
    );
    log_event( 'WARN', 'odoo-basket', 'a guest order matched more than one customer and stays a guest: link it in Odoo if it is wanted', order => $rec->{order} // '' )
        if $out eq 'ambiguous';
    log_event( 'INFO', 'odoo-basket', 'a guest match was answered', order => $rec->{order} // '', outcome => $out );
    return _fail( 'unavailable', undef, 'That could not be done just now.' ) unless $done;
    return _ok( $done, $now );
}

# The engine's parameters of shop.guest_match: the order's integer id and the access token; undef when the
# record has either missing (an order made before the id was kept is skipped, and says so in the log).
sub _engine {
    my ($rec) = @_;
    return undef unless Lazysite::Odoo::Basket::Store::valid_order_id( $rec->{order_id} ) && defined $rec->{match_token} && !ref $rec->{match_token} && length $rec->{match_token};
    return { order => $rec->{order_id} + 0, access_token => $rec->{match_token} };
}

1;
