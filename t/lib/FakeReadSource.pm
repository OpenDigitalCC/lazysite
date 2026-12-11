package FakeReadSource;

# SM1513 (plan section 7): THE STAND-IN FOR THE READS BEHIND THE SHOP READ CACHE - OOM's shop.catalogue, shop.product,
# shop.availability and shop.categories answering as the shop pack's README says (boom packs/shop, 1.9.0), in the shape
# Lazysite::Odoo::call answers a read ( { ok => 1, report => {...} } ). Nothing here reaches an Odoo or a network; it is
# installed as $Lazysite::Odoo::ReadCache::FETCH, called as ( \%binding, \%params ).
#
#   shop.catalogue     report { count, page, rows[] }: each row has template, name, description, variant (the first),
#                      variants, price, price_total, band, orderable, reason, categories [ { id, name } ]. A row has no
#                      `free_qty` (boom's catalogue carries a band and no number today); catalogue_free_qty(1) adds it, as
#                      boom will when it is asked for it.
#   shop.product       report { rows => [ { template, name, orderable, reason, variants[], alternatives[] } ] }; a variant
#                      has price, band, orderable, reason, free_qty
#   shop.availability  report { rows[] } for `variants` (ids, comma separated): variant, found, template, band,
#                      orderable, reason, tracked, low_level, good_level, free_qty
#   shop.categories    report { rows[] }
#
# boom's band is worked out here from the count as the pack's README does (none at or below 0, low up to 5, else
# available), and is what the read cache must NOT use for a status.
#
# KNOBS: set_price, set_free_qty, set_orderable (behind the cache's back); fail_next(N) answers `ok => 0` for the next N
# reads; die_next(N) dies; pad(BYTES) makes every description that long; calls / count / reset_calls say what was asked.
use strict;
use warnings;

sub new {
    my ( $class, %o ) = @_;
    my $self = bless { calls => [], fail => 0, die => 0, pad => 0, cat_qty => 0, products => {}, categories => {}, %o }, $class;
    $self->{categories} = { 10 => 'Grains', 11 => 'Pulses', 12 => 'Sweet' } unless %{ $self->{categories} };
    return $self;
}

# add_product( 5, name => 'Rice', price => '3.20', categories => [10], variants => { 51 => 40, 52 => 0 } )
# `variants` maps a variant id to its free quantity.
sub add_product {
    my ( $self, $t, %o ) = @_;
    $self->{products}{$t} = { name => "Product $t", price => '1.00', categories => [10], variants => { $t * 10 + 1 => 20 }, %o };
    $self->{products}{$t}{orderable} //= {};    # variant => [ 0|1, reason ]
    return $self;
}

sub set_price { my ( $self, $t, $p ) = @_; $self->{products}{$t}{price} = $p; return $self }
sub set_free_qty { my ( $self, $v, $q ) = @_; $_->{variants}{$v} = $q for grep { exists $_->{variants}{$v} } values %{ $self->{products} }; return $self }
sub set_orderable { my ( $self, $v, $ok, $reason ) = @_; $_->{orderable}{$v} = [ $ok, $reason // '' ] for grep { exists $_->{variants}{$v} } values %{ $self->{products} }; return $self }
sub catalogue_free_qty { my ( $self, $on ) = @_; $self->{cat_qty} = $on ? 1 : 0; return $self }
sub fail_next          { my ( $self, $n ) = @_; $self->{fail} = $n // 1; return $self }
sub die_next           { my ( $self, $n ) = @_; $self->{die} = $n // 1; return $self }
sub pad                { my ( $self, $n ) = @_; $self->{pad} = $n; return $self }

sub calls { return @{ $_[0]{calls} } }
sub count { my ( $self, $op ) = @_; return scalar grep { $_->{operation} eq $op } @{ $self->{calls} } }
sub reset_calls { $_[0]{calls} = []; return $_[0] }

sub install { my ($self) = @_; no warnings 'once'; $Lazysite::Odoo::ReadCache::FETCH = sub { return $self->fetch(@_) }; return $self }
sub uninstall { no warnings 'once'; $Lazysite::Odoo::ReadCache::FETCH = undef; return }
sub fetch_ref { my ($self) = @_; return sub { return $self->fetch(@_) } }

sub _band { my ($q) = @_; return $q <= 0 ? 'none' : $q <= 5 ? 'low' : 'available' }

sub _variant {
    my ( $self, $p, $v ) = @_;
    my $q = $p->{variants}{$v};
    my $o = $p->{orderable}{$v} || [ $q > 0 ? 1 : 0, $q > 0 ? '' : 'out-of-stock' ];
    return { variant => $v + 0, free_qty => sprintf( '%.3f', $q ), band => _band($q), orderable => $o->[0], reason => $o->[1] };
}

sub _priced {
    my ( $self, $p, $v ) = @_;
    my %r = ( %{ $self->_variant( $p, $v ) }, name => "$p->{name} $v", price => $p->{price}, price_total => $p->{price}, message => '', uom => 'unit' );
    return \%r;
}

sub _row_stock {
    my ( $self, $p ) = @_;
    my @v   = sort { $a <=> $b } keys %{ $p->{variants} };
    my %row = ( band => 'none', orderable => 0, reason => 'out-of-stock' );
    for my $v (@v) {
        my $r = $self->_variant( $p, $v );
        next unless $r->{orderable};
        %row = ( band => $r->{band}, orderable => 1, reason => '', free_qty => $r->{free_qty} );
        last;
    }
    if ( !$row{orderable} && @v ) { my $r = $self->_variant( $p, $v[0] ); $row{reason} = $r->{reason}; $row{free_qty} = $r->{free_qty} }
    return %row;
}

sub fetch {
    my ( $self, $bind, $params ) = @_;
    my $op = $bind->{operation};
    push @{ $self->{calls} }, { operation => $op, params => { %{ $params || {} } } };
    if ( $self->{die} ) { $self->{die}--; die "the fake source was told to die\n" }
    if ( $self->{fail} ) { $self->{fail}--; return { ok => 0, kind => 'transport-failure', error => 'the fake source was told to fail' } }
    my $pad = $self->{pad} ? 'x' x $self->{pad} : '';
    if ( $op eq 'shop.catalogue' ) {
        my @rows;
        for my $t ( sort { $a <=> $b } keys %{ $self->{products} } ) {
            my $p = $self->{products}{$t};
            next if defined $params->{category} && !grep { $_ == $params->{category} } @{ $p->{categories} };
            my @v = sort { $a <=> $b } keys %{ $p->{variants} };
            my %s = $self->_row_stock($p);
            delete $s{free_qty} unless $self->{cat_qty};
            push @rows, { template => $t + 0, name => $p->{name}, code => "C$t", description => $pad, variant => $v[0] + 0, variants => scalar @v,
                price => $p->{price}, price_total => $p->{price}, tax_included => 1, quantity => '1', ribbon => undef, %s,
                categories => [ map { { id => $_ + 0, name => $self->{categories}{$_} // "Category $_" } } @{ $p->{categories} } ] };
        }
        return { ok => 1, report => { count => scalar @rows, page => ( $params->{page} // 1 ) + 0, page_size => 20, pages => 1, live => 1, rows => \@rows } };
    }
    if ( $op eq 'shop.product' ) {
        my $t = $params->{template};
        my $p = defined $t ? $self->{products}{$t} : undef;
        return { ok => 1, report => { count => 0, live => 1, rows => [] } } unless $p;
        my @v = sort { $a <=> $b } keys %{ $p->{variants} };
        my %s = $self->_row_stock($p);
        return { ok => 1, report => { count => 1, live => 1, rows => [ {
                        template => $t + 0, name => $p->{name}, description => $pad, orderable => $s{orderable}, reason => $s{reason}, variants => [ map { $self->_priced( $p, $_ ) } @v ],
                        alternatives => [ map { { template => $_ + 0, variant => ( $_ * 10 + 1 ), name => $self->{products}{$_}{name}, band => 'available', orderable => 1 } }
                            grep { $_ != $t } sort { $a <=> $b } keys %{ $self->{products} } ],
                        accessories => [] } ] } };
    }
    if ( $op eq 'shop.availability' ) {
        my @rows;
        for my $v ( split /,/, $params->{variants} // '' ) {
            my ($t) = grep { exists $self->{products}{$_}{variants}{$v} } keys %{ $self->{products} };
            if ( !defined $t ) { push @rows, { variant => $v + 0, found => 0, band => 'none', orderable => 0, reason => 'no-longer-available', tracked => 0 }; next }
            my $p = $self->{products}{$t};
            push @rows, { %{ $self->_variant( $p, $v ) }, found => 1, template => $t + 0, name => $p->{name}, tracked => 1, low_level => '5.000', good_level => undef };
        }
        return { ok => 1, report => { count => scalar @rows, live => 1, rows => \@rows } };
    }
    if ( $op eq 'shop.categories' ) {
        return { ok => 1, report => { count => scalar keys %{ $self->{categories} }, live => 1,
                rows => [ map { { id => $_ + 0, name => $self->{categories}{$_}, parent => undef, sequence => 1, depth => 0, products => undef } } sort { $a <=> $b } keys %{ $self->{categories} } ] } };
    }
    return { ok => 0, kind => 'no-operation', error => "the fake source has no $op" };
}

1;
