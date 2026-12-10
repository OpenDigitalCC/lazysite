package FakeOomShop;

# SM1480 (plan section 13): THE STAND-IN FOR OOM'S shop.* AND pay.payable OPERATIONS, answering as the
# shop pack's README says (boom packs/shop, 1.9.0) and in the shape Lazysite::Odoo::call answers - so the
# basket's own reading of an answer is what a test exercises. Nothing here reaches an Odoo or a network;
# it is installed as $Lazysite::Odoo::Basket::CALLER, called as ( $role, \%input, \%engine, \%ctx ).
#
#   create         (shop.guest_basket)  requires name, email, street, city, zip, country and at least one line
#                  (else refused `usage`); a line must be a variant it knows (else `no-longer-available`) and
#                  in stock (else `out-of-stock`, `insufficient-stock`). Answers the change's `returned`:
#                  { order, name, access_token } ONCE. A repeat with the same Idempotency-Key (ctx idem_key)
#                  answers the same order and NO token.
#   member_create  (shop.basket_from)   needs the ctx's odoo_session (else the call's `signin-required`);
#                  raises or adds the person's basket; rows it cannot add are HELD and named
#                  { variant, reason }; returned { name, held }
#   set / member_set (shop.line)        sets a variant's quantity, 0 removes; refusals `no-longer-available`,
#                  `out-of-stock`, `insufficient-stock`, `quantity` (a fraction of a unit that rounds to 1);
#                  a guest's call must carry the engine's order and access_token and they must match
#                  (else `not-yours`); returned { name }
#   read / member_read (shop.basket)    report { name, state, currency, lines, totals }, each line with band,
#                  orderable and reason computed live; a wrong token is `not-yours`; an order that is not a
#                  draft quotation is `not-a-basket`
#   payable        (pay.payable)        report { payable, refusal, order, amount, currency, version }; the
#                  version is v1: and a SHA-256 of the order's lines and total, so a change moves it
#   price          (shop.product)       report { name, uom, price, price_subtotal, price_total } for a
#                  variant at a quantity
#   bands          (shop.availability)  report { variants: [ { variant, name, band, orderable, reason } ] }
#   match          (shop.guest_match)   ruling 372, boom 0.62: the engine's order (the integer id) and access_token.
#                  A table of customers by email, trimmed and compared without case. Answers the custom entry's
#                  `returned`: { outcome => matched | none | ambiguous, order, partner } (the partner's id only when
#                  matched; the stand-in never says a name or an email). `service-only` when match_login says the
#                  call ran as the connection login; `not-yours` for a wrong token or an unknown order; `not-a-basket`
#                  for an order that is not a draft, sent or confirmed one; `not-a-guest` for an order already matched.
#                  A guest partner left by an earlier order (guests_left) is not a customer and is not counted. A
#                  match writes the order's owner; none and ambiguous write nothing.
#
# KNOBS: fail($answer) answers that for every call until fail(undef); fail_role($role => $answer);
# lose_answer(N) makes the next N creates APPLY and then answer a transport failure (the plan's hazard);
# staff_edit($name, $variant => $qty) changes an order behind lazysite's back; cancel($name); rounding.
#
# Money is whole pence and is said as decimal text; tax is 20%; delivery 0.00; currency GBP.
use strict;
use warnings;
use JSON::PP    ();
use Digest::SHA qw(sha256_hex);

sub new {
    my ( $class, %o ) = @_;
    return bless { catalogue => {}, orders => {}, calls => [], fail => undef, fail_role => {}, idem => {}, seq => 41, lose => 0, %o }, $class;
}

# add_variant( 12, name => 'Rice', price => '3.20', stock => 10, uom => 'kg', whole => 0 )
sub add_variant {
    my ( $self, $id, %o ) = @_;
    $self->{catalogue}{$id} = { name => "Product $id", price => '1.00', stock => 100, uom => 'unit', whole => 0, %o };
    return $self;
}
sub variant { return $_[0]{catalogue}{ $_[1] } }

sub caller_ref { my ($self) = @_; return sub { return $self->call(@_) } }
sub install { my ($self) = @_; no warnings 'once'; $Lazysite::Odoo::Basket::CALLER = $self->caller_ref; return $self }
sub uninstall { no warnings 'once'; $Lazysite::Odoo::Basket::CALLER = undef; return }

sub fail        { my ( $self, $a ) = @_; $self->{fail} = $a; return $self }
sub fail_role   { my ( $self, $r, $a ) = @_; $self->{fail_role}{$r} = $a; return $self }
sub lose_answer { my ( $self, $n ) = @_; $self->{lose} = $n // 1; return $self }
sub hook        { my ( $self, $code ) = @_; $self->{hook} = $code; return $self }
sub order       { return $_[0]{orders}{ $_[1] } }
sub orders      { return values %{ $_[0]{orders} } }
sub newest { my @o = sort { $b->{name} cmp $a->{name} } values %{ $_[0]{orders} }; return @o }
sub calls { return @{ $_[0]{calls} } }
sub calls_for { my ( $self, $role ) = @_; return grep { $_->{role} eq $role } @{ $self->{calls} } }
sub reset_calls { $_[0]{calls} = []; return $_[0] }

# customers( 'a@example.org' => 1 ) - how many real customers hold the address (the match knob)
sub customers { my ( $self, %o ) = @_; $self->{customers}{ lc $_ } = $o{$_} for keys %o; return $self }

# guests_left( 'a@example.org' => 2 ) - guest partners of earlier unmatched orders: not customers, not counted
sub guests_left { my ( $self, %o ) = @_; $self->{guests_left}{ lc $_ } = $o{$_} for keys %o; return $self }

# match_login('connection') - the match binding was run as the connection login, which the pack refuses
sub match_login { my ( $self, $l ) = @_; $self->{match_login} = $l; return $self }

# pay($name) - the order was paid and confirmed in Odoo
sub pay { my ( $self, $name ) = @_; $self->{orders}{$name}{state} = 'sale'; return $self }
sub cancel { my ( $self, $name ) = @_; $self->{orders}{$name}{state} = 'cancelled'; return $self }
sub staff_edit {
    my ( $self, $name, $variant, $qty ) = @_;
    my $o = $self->{orders}{$name};
    $o->{lines} = [ grep { $_->{variant} != $variant } @{ $o->{lines} } ];
    push @{ $o->{lines} }, { variant => $variant, quantity => $qty } if $qty;
    return $self;
}

my $SCALE = 1_000_000;
sub _micro { my ($t) = @_; return undef unless defined $t && !ref $t && "$t" =~ /\A([0-9]{1,9})(?:\.([0-9]{1,6}))?\z/; my $f = $2 // ''; $f .= '0' x ( 6 - length $f ); return $1 * $SCALE + $f }
sub _text { my ($m) = @_; my $w = int( $m / $SCALE ); my $f = sprintf( '%06d', $m % $SCALE ); $f =~ s/0+\z//; return length $f ? "$w.$f" : "$w" }
sub _pence { my ($t) = @_; my ( $w, $f ) = split /\./, $t; $f = ( $f // '' ) . '00'; return $w * 100 + substr( $f, 0, 2 ) }
sub _money { my ($p) = @_; return sprintf( '%d.%02d', int( $p / 100 ), $p % 100 ) }

sub _refused { my ( $code, $msg ) = @_; return { ok => 0, kind => 'refused', code => $code, error => $msg // $code } }
sub _wrote { my (%returned) = @_; return { ok => 1, applied => 1, plan => 'p' x 32, result => { total => 1, changes => [ { action => 'custom', outcome => 'done', key => 'c1', returned => {%returned} } ] } } }
sub _report { my ($r) = @_; return { ok => 1, report => $r } }

sub call {
    my ( $self, $role, $input, $engine, $ctx ) = @_;
    push @{ $self->{calls} }, { role => $role, input => $input, engine => $engine, ctx => $ctx };
    $self->{hook}->( $role, $input, $ctx ) if $self->{hook};
    return $self->{fail}                   if $self->{fail};
    return $self->{fail_role}{$role}       if $self->{fail_role}{$role};
    my $m = $self->can("_op_$role") or return _refused( 'usage', "unknown role $role" );
    return $m->( $self, $input // {}, $engine // {}, $ctx // {} );
}

sub _new_order {
    my ( $self, %o ) = @_;
    my $name = sprintf( 'S%05d', ++$self->{seq} );
    my $o = $self->{orders}{$name} = { name => $name, id => 9000 + $self->{seq}, token => 'tok-' . $name . '-secret', state => 'draft', lines => [], %o };
    $self->{by_id}{ $o->{id} } = $o;
    return $o;
}

sub _stock_refusal {
    my ( $self, $variant, $micro ) = @_;
    my $v = $self->{catalogue}{$variant} or return 'no-longer-available';
    return 'out-of-stock'       if $v->{stock} <= 0;
    return 'insufficient-stock' if $micro > $v->{stock} * $SCALE;
    return undef;
}

sub _op_create {
    my ( $self, $in, $engine, $ctx ) = @_;
    for my $f (qw(name email street city zip country)) { return _refused( 'usage', "$f is required" ) unless defined $in->{$f} && length $in->{$f} }
    my $lines = $in->{lines};
    return _refused( 'usage', 'lines is required' ) unless ref $lines eq 'ARRAY' && @$lines;
    my $key = $ctx->{idem_key};
    if ( defined $key && $self->{idem}{$key} ) {
        my $o = $self->{orders}{ $self->{idem}{$key} };
        return _wrote( order => $o->{id}, name => $o->{name} ); # the same order, no token
    }
    for my $l (@$lines) {
        my $why = $self->_stock_refusal( $l->{variant}, _micro( $l->{quantity} ) // 0 );
        return _refused($why) if $why;
    }
    my $o = $self->_new_order( owner => 'guest', email => $in->{email}, lines => [ map { { variant => $_->{variant} + 0, quantity => "$_->{quantity}" } } @$lines ] );
    $self->{idem}{$key} = $o->{name} if defined $key;
    if ( $self->{lose} > 0 ) {
        $self->{lose}--;
        return { ok => 0, kind => 'transport-failure', error => 'the answer never came' };
    }
    return _wrote( order => $o->{id}, name => $o->{name}, access_token => $o->{token} );
}

sub _member_order {
    my ( $self, $ctx, $make ) = @_;
    my $sess = $ctx->{odoo_session};
    return undef unless $sess;
    my ($o) = grep { ( $_->{owner} // '' ) eq "member:$sess" && $_->{state} eq 'draft' } values %{ $self->{orders} };
    return $o if $o || !$make;
    return $self->_new_order( owner => "member:$sess" );
}

sub _need_session { my ($ctx) = @_; return $ctx->{odoo_session} ? undef : { ok => 0, kind => 'signin-required', error => 'sign in first' } }

sub _op_member_create {
    my ( $self, $in, $engine, $ctx ) = @_;
    if ( my $r = _need_session($ctx) ) { return $r }
    my $o = $self->_member_order( $ctx, 1 );
    my @held;
    for my $l ( @{ $in->{lines} || [] } ) {
        my $add    = _micro( $l->{quantity} ) // 0;
        my ($have) = grep { $_->{variant} == $l->{variant} } @{ $o->{lines} };
        my $want   = $add + ( $have ? _micro( $have->{quantity} ) : 0 );
        if ( my $why = $self->_stock_refusal( $l->{variant}, $want ) ) { push @held, { variant => $l->{variant} + 0, reason => $why }; next }
        if ($have) { $have->{quantity} = _text($want) } else { push @{ $o->{lines} }, { variant => $l->{variant} + 0, quantity => _text($want) } }
    }
    return _wrote( name => $o->{name}, held => \@held );
}

sub _set_line {
    my ( $self, $o, $in ) = @_;
    my $variant = $in->{variant};
    my $micro   = _micro( $in->{quantity} );
    return _refused('quantity') unless defined $micro;
    if ($micro) {
        my $v = $self->{catalogue}{$variant};
        return _refused('quantity') if $v && $v->{whole} && $micro % $SCALE;
        my $why = $self->_stock_refusal( $variant, $micro );
        return _refused($why) if $why;
    }
    $o->{lines} = [ grep { $_->{variant} != $variant } @{ $o->{lines} } ];
    push @{ $o->{lines} }, { variant => $variant + 0, quantity => _text($micro) } if $micro;
    return _wrote( name => $o->{name} );
}

sub _guest_order {
    my ( $self, $engine ) = @_;
    # the pack's `order` is an integer id (shop.line, shop.basket ...): a name finds nothing
    my $o = defined $engine->{order} && $engine->{order} =~ /\A[1-9][0-9]*\z/ ? $self->{by_id}{ $engine->{order} } : undef;
    return undef unless $o && defined $engine->{access_token} && $engine->{access_token} eq $o->{token};
    return $o;
}

sub _op_set {
    my ( $self, $in, $engine, $ctx ) = @_;
    my $o = $self->_guest_order($engine) or return _refused('not-yours');
    return _refused('not-a-basket') unless $o->{state} eq 'draft';
    return $self->_set_line( $o, $in );
}

sub _op_member_set {
    my ( $self, $in, $engine, $ctx ) = @_;
    if ( my $r = _need_session($ctx) ) { return $r }
    return $self->_set_line( $self->_member_order( $ctx, 1 ), $in );
}

sub _line_view {
    my ( $self, $l ) = @_;
    my $v = $self->{catalogue}{ $l->{variant} } || { name => 'gone', price => '0.00', stock => 0, uom => 'unit' };
    my $q   = _micro( $l->{quantity} );
    my $sub = int( ( $q * _pence( $v->{price} ) + $SCALE / 2 ) / $SCALE );
    my $why = $self->_stock_refusal( $l->{variant}, $q );
    my $band = !$self->{catalogue}{ $l->{variant} } ? 'unavailable' : $v->{stock} <= 0 ? 'out' : $v->{stock} < 5 ? 'low' : 'available';
    return { variant => $l->{variant} + 0, name => $v->{name}, quantity => "$l->{quantity}", uom => $v->{uom}, unit => _money( _pence( $v->{price} ) ),
        subtotal => _money($sub), total => _money( $sub + int( $sub * 0.2 + 0.5 ) ), band => $band, orderable => $why ? 0 : 1, reason => $why // '', _sub => $sub };
}

sub _basket_report {
    my ( $self, $o ) = @_;
    my @lines = map { $self->_line_view($_) } sort { $a->{variant} <=> $b->{variant} } @{ $o->{lines} };
    my $un = 0;
    $un += $_->{_sub} for @lines;
    my $tax = int( $un * 0.2 + 0.5 );
    delete $_->{_sub} for @lines;
    return { order => $o->{id}, name => $o->{name}, state => $o->{state}, currency => 'GBP', lines => \@lines,
        totals => { untaxed => _money($un), tax => _money($tax), delivery => '0.00', total => _money( $un + $tax ) } };
}

sub _op_read {
    my ( $self, $in, $engine, $ctx ) = @_;
    my $o = $self->_guest_order($engine) or return _refused('not-yours');
    return _refused('not-a-basket') unless $o->{state} eq 'draft';
    return _report( $self->_basket_report($o) );
}

sub _op_member_read {
    my ( $self, $in, $engine, $ctx ) = @_;
    if ( my $r = _need_session($ctx) ) { return $r }
    my $o = $self->_member_order( $ctx, 0 ) or return _refused('no-basket');
    return _report( $self->_basket_report($o) );
}

sub version_of {
    my ( $self, $o ) = @_;
    my $r = $self->_basket_report($o);
    return 'v1:' . sha256_hex( JSON::PP->new->canonical->encode( { total => $r->{totals}{total}, lines => $r->{lines} } ) );
}

sub _op_payable {
    my ( $self, $in, $engine, $ctx ) = @_;
    my $name  = $engine->{order}        // $in->{order};
    my $token = $engine->{access_token} // $in->{access_token};
    my $o;
    if ( defined $name ) { $o = $self->{orders}{$name}; $o = undef unless $o && defined $token && $token eq $o->{token} }
    else                 { $o = $self->_member_order( $ctx, 0 ) }
    return _refused('not-found') unless $o;
    return _report( { payable => 0, refusal => 'cancelled' } ) if $o->{state} eq 'cancelled';
    return _report( { payable => 0, refusal => 'already-paid' } ) if $o->{state} eq 'sale';
    my $b = $self->_basket_report($o);
    return _report( { payable => 0, refusal => 'nothing-to-pay' } ) unless @{ $o->{lines} };
    return _report( { payable => 1, order => $o->{name}, amount => $b->{totals}{total}, currency => 'GBP', version => $self->version_of($o), partner_name => 'A. Customer' } );
}

sub _op_match {
    my ( $self, $in, $engine, $ctx ) = @_;
    return _refused( 'service-only', 'the call ran as the connection login' ) if ( $self->{match_login} // 'service' ) ne 'service';
    return _refused( 'usage', 'order is an integer id' ) unless defined $engine->{order} && $engine->{order} =~ /\A[1-9][0-9]*\z/;
    return _refused( 'usage', 'access_token is required' ) unless defined $engine->{access_token} && length $engine->{access_token};
    my $o = $self->_guest_order($engine) or return _refused('not-yours');
    return _refused('not-a-basket') unless $o->{state} =~ /\A(?:draft|sent|sale)\z/;
    return _refused('not-a-guest') if ( $o->{owner} // '' ) ne 'guest';
    my $email = lc( ( $o->{email} // '' ) =~ s/\A\s+|\s+\z//gr );
    my $n     = $self->{customers}{$email} // 0;
    return _wrote( outcome => 'none', order => $o->{id} )      if $n == 0;
    return _wrote( outcome => 'ambiguous', order => $o->{id} ) if $n > 1;
    $o->{owner}    = 'customer';
    $o->{customer} = 7000 + $o->{id};
    return _wrote( outcome => 'matched', order => $o->{id}, partner => $o->{customer}, previous => { partner => 6000 + $o->{id} } );
}

sub _op_price {
    my ( $self, $in, $engine, $ctx ) = @_;
    my $v = $self->{catalogue}{ $in->{variant} // 0 } or return _refused('no-longer-available');
    my $q   = _micro( $in->{quantity} // '1' ) // $SCALE;
    my $sub = int( ( $q * _pence( $v->{price} ) + $SCALE / 2 ) / $SCALE );
    return _report( { name => $v->{name}, uom => $v->{uom}, price => _money( _pence( $v->{price} ) ), price_subtotal => _money($sub), price_total => _money( $sub + int( $sub * 0.2 + 0.5 ) ) } );
}

sub _op_bands {
    my ( $self, $in, $engine, $ctx ) = @_;
    my @out;
    for my $id ( @{ $in->{variants} || [] } ) {
        my $v = $self->{catalogue}{$id};
        push @out, { variant => $id + 0, name => $v ? $v->{name} : '', band => !$v ? 'unavailable' : $v->{stock} <= 0 ? 'out' : $v->{stock} < 5 ? 'low' : 'available',
            orderable => $v && $v->{stock} > 0 ? 1 : 0, reason => !$v ? 'no-longer-available' : $v->{stock} <= 0 ? 'out-of-stock' : '' };
    }
    return _report( { variants => \@out } );
}

1;
