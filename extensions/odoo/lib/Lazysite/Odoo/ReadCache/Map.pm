package Lazysite::Odoo::ReadCache::Map;

# SM1513 (ruling 373 item 6, amending plan section 4.5): THE STOCK MAP IS THE SITE'S, MANAGED BY A PERSON, NOT HELD
# IN CODE. boom gives the numbers and maps nothing; lazysite maps them, here.
#
# A stock STATUS is one of `available`, `low`, `not-available`, `discontinued`. It is worked out from Odoo's own
# answer and the site's map, on a live read and at fill time alike, and the count it was worked out from is then
# taken out of the answer before it is stored or returned (ruling 327: a status, never a count).
#
#   discontinued   Odoo says `orderable` 0 with the reason `no-longer-available` (or a variant it does not know:
#                  `found` 0). It comes from Odoo's own answer and never from a number.
#   from the count the row's `free_qty` against the rule that applies to it:
#                    at or below `not_available_max`  -> not-available
#                    at or below `low_max`            -> low
#                    above that                       -> available
#   no count       `orderable` 0 (for stock, i.e. out-of-stock) -> not-available; any other row -> available.
#                  That is what a `shop.catalogue` row gets today: it carries a band and no number until boom
#                  adds `free_qty` to it (asked 2026-12-11); a row that carries `free_qty` is mapped like any other.
#
# THE MAP: a default rule, and rules for a product category or for a product (a template id or a variant id).
# The MOST SPECIFIC rule wins: a variant, then a template, then a category the row names, then the default.
# A rule is { not_available_max, low_max } in the unit of Odoo's free quantity, with
# 0 <= not_available_max <= low_max. A rule that leaves a number out takes the built-in default's.
#
# THE UNCONFIGURED DEFAULT (a site with no map): not-available at or below 0, low above 0 and up to 5, available
# above 5. Named in the guide.
#
# THE FILE: lazysite/odoo/readcache/stock-map.json, written atomically (0600) by `save`, which also adds 1 to the
# `stock` generation so no status worked out under the old map is served. Only the extension's manager page, its MCP
# twin and the guide's example edit it.
#
# What a CATEGORY rule can see: a row that carries its categories (a `shop.catalogue` row does). A `shop.product`
# or `shop.availability` row names no category, so only a variant, a template and the default can apply there.
use strict;
use warnings;
use JSON::PP                         ();
use Lazysite::Util                   qw(log_event write_private_atomic cannot_read);
use Lazysite::Odoo::ReadCache::Store ();

our %BUILTIN   = ( not_available_max => 0, low_max => 5 );
our $MAX_RULES = 1000;
our @STATUSES  = qw(available low not-available discontinued);

# The keys a stock-bearing row may carry that are COUNTS or the band they are worked out from: never stored,
# never returned. (`band` is boom's own reading of the count; the site's map replaces it, so a page never has two.)
our @COUNT_KEYS = qw(free_qty low_level good_level levels band);

my $J   = JSON::PP->new->canonical->utf8;
my $ID  = qr/\A[1-9][0-9]{0,9}\z/;
my $NUM = qr/\A(?:0|[1-9][0-9]{0,8})(?:\.[0-9]{1,3})?\z/;

sub file { my ($lz) = @_; return Lazysite::Odoo::ReadCache::Store::root($lz) . '/stock-map.json' }

sub builtin { return { v => 1, default => {%BUILTIN}, categories => {}, templates => {}, variants => {} } }

# validate( $raw ) -> ( \%map, '' ) or ( undef, why ). $raw is a decoded JSON object, or its text. Every refusal names
# what is wrong; nothing is guessed or repaired.
sub validate {
    my ($raw) = @_;
    if ( defined $raw && !ref $raw ) {
        return ( undef, 'the stock map is empty' ) unless length $raw;
        $raw = eval { JSON::PP->new->utf8->decode($raw) };
        return ( undef, 'the stock map is not JSON' ) unless defined $raw;
    }
    return ( undef, 'the stock map must be a JSON object' ) unless ref $raw eq 'HASH';
    my %ok = map { $_ => 1 } qw(v default categories templates variants);
    for my $k ( sort keys %$raw ) { return ( undef, "the stock map has no part '$k' (it has default, categories, templates and variants)" ) unless $ok{$k} }
    return ( undef, "the stock map's v must be 1" ) if defined $raw->{v} && ( ref $raw->{v} || $raw->{v} ne '1' );
    my %map = ( v => 1, categories => {}, templates => {}, variants => {} );
    my ( $d, $why ) = _rule( $raw->{default} // {}, 'default' );
    return ( undef, $why ) unless $d;
    $map{default} = $d;
    my $n = 0;
    for my $part (qw(categories templates variants)) {
        my $h = $raw->{$part} // {};
        return ( undef, "$part must be an object of id: rule" ) unless ref $h eq 'HASH';
        for my $id ( sort keys %$h ) {
            return ( undef, "$part: '$id' is not an id (a whole number above 0)" ) unless $id =~ $ID;
            my ( $r, $rw ) = _rule( $h->{$id}, "$part $id" );
            return ( undef, $rw ) unless $r;
            $map{$part}{ $id + 0 } = $r;
            return ( undef, "the stock map has more than $MAX_RULES rules" ) if ++$n > $MAX_RULES;
        }
    }
    return ( \%map, '' );
}

sub _rule {
    my ( $r, $where ) = @_;
    return ( undef, "$where: a rule is an object with not_available_max and low_max" ) unless ref $r eq 'HASH';
    my %ok = map { $_ => 1 } keys %BUILTIN;
    for my $k ( sort keys %$r ) { return ( undef, "$where: '$k' is not a threshold (not_available_max or low_max)" ) unless $ok{$k} }
    my %out = %BUILTIN;
    for my $k ( sort keys %BUILTIN ) {
        next unless exists $r->{$k};
        my $v = $r->{$k};
        return ( undef, "$where: $k must be a number of 0 or more" ) if !defined $v || ref $v || "$v" !~ $NUM;
        $out{$k} = 0 + $v;
    }
 # a rule that names only one threshold keeps the other's default, which may no longer fit
    return ( undef, "$where: not_available_max ($out{not_available_max}) is above low_max ($out{low_max})" ) if $out{not_available_max} > $out{low_max};
    return ( \%out, '' );
}

# load( $lz ) -> ( \%map, 'ok' | 'default' ) or ( undef, 'unreadable' | 'shape' ). A map that is not there is the
# built-in default; one that is there and cannot be read or understood is NOT silently the default.
sub load {
    my ($lz) = @_;
    my $f = file($lz);
    open my $fh, '<:raw', $f or do {
        return ( builtin(), 'default' ) if $!{ENOENT};
        cannot_read( 'the stock map', $f );
        return ( undef, 'unreadable' );
    };
    my $raw = do { local $/; <$fh> };
    close $fh;
    my ( $m, $why ) = validate($raw);
    unless ($m) { log_event( 'WARN', 'odoo-readcache', 'the stock map is not well formed and is not used', why => $why ); return ( undef, 'shape' ) }
    return ( $m, 'ok' );
}

# save( $lz, $raw ) -> ( 1, '', \%map ) or ( 0, why ). Refuses a map that is not well formed and writes nothing.
# A saved map moves the `stock` generation, so a status worked out under the old map is never served.
sub save {
    my ( $lz, $raw ) = @_;
    my ( $m,  $why ) = validate($raw);
    return ( 0, $why )                                      unless $m;
    return ( 0, 'the read cache directory cannot be made' ) unless Lazysite::Odoo::ReadCache::Store::ensure($lz);
    my ( $ok, $werr ) = write_private_atomic( file($lz), $J->encode($m) . "\n", 0600 );
    return ( 0, $werr ) unless $ok;
    my $g = Lazysite::Odoo::ReadCache::Store::bump( $lz, 'stock' );
    return ( 0, 'the map was saved but the stock generation could not be moved: statuses worked out under the old map may be served' ) unless defined $g;
    return ( 1, '', $m, $g );
}

# The rule that applies to a row, and where it came from: ( \%rule, 'variant' | 'template' | 'category' | 'default' ).
# $ctx carries what the row's ancestors know ( template, categories ) for a variant row that has no template of its own.
sub rule_for {
    my ( $map, $row, $ctx ) = @_;
    $ctx ||= {};
    my $variant  = _id( $row->{variant} );
    my $template = _id( $row->{template} ) // _id( $ctx->{template} );
    return ( $map->{variants}{$variant}, 'variant' ) if defined $variant && $map->{variants}{$variant};
    return ( $map->{templates}{$template}, 'template' ) if defined $template && $map->{templates}{$template};
    my $cats = ref $row->{categories} eq 'ARRAY' ? $row->{categories} : ref $ctx->{categories} eq 'ARRAY' ? $ctx->{categories} : [];
    for my $c (@$cats) {
        my $id = _id( ref $c eq 'HASH' ? $c->{id} : $c );
        return ( $map->{categories}{$id}, 'category' ) if defined $id && $map->{categories}{$id};
    }
    return ( $map->{default}, 'default' );
}

sub _id { my ($v) = @_; return defined $v && !ref $v && $v =~ /\A[0-9]{1,10}\z/ ? $v + 0 : undef }

# status( \%map, \%row [, \%ctx] ) -> one of the four statuses.
sub status {
    my ( $map, $row, $ctx ) = @_;
    my $orderable = $row->{orderable};
    my $reason    = defined $row->{reason} && !ref $row->{reason} ? $row->{reason} : '';
    return 'discontinued' if defined $orderable && !$orderable && $reason eq 'no-longer-available';
    return 'discontinued' if exists $row->{found} && defined $row->{found} && !$row->{found};
    my $fq = $row->{free_qty};
    if ( defined $fq && !ref $fq && $fq =~ /\A-?[0-9]{1,12}(?:\.[0-9]{1,6})?\z/ ) {
        my ($r) = rule_for( $map, $row, $ctx );
        return 'not-available' if $fq <= $r->{not_available_max};
        return 'low'           if $fq <= $r->{low_max};
        return 'available';
    }
    return 'not-available' if defined $orderable && !$orderable;
    return 'available';
}

# project( \%map, $report ) : the report changed IN PLACE - every row that carries a count or a band gets a `status`
# and loses them. Returns the number of rows it changed. $report is a data structure of hashes and lists; a hash is a
# stock row when it holds any of @COUNT_KEYS. A variant row under a template row inherits its template and categories.
sub project {
    my ( $map, $node, $ctx ) = @_;
    my $n = 0;
    if ( ref $node eq 'ARRAY' ) {
        $n += project( $map, $_, $ctx ) for @$node;
    }
    elsif ( ref $node eq 'HASH' ) {
        my %next = %{ $ctx || {} };
        $next{template} = $node->{template} if defined $node->{template} && !ref $node->{template};
        $next{categories} = $node->{categories} if ref $node->{categories} eq 'ARRAY';
        if ( grep { exists $node->{$_} } @COUNT_KEYS ) {
            $node->{status} = status( $map, $node, $ctx );
            delete $node->{$_} for @COUNT_KEYS;
            $n++;
        }
        for my $k ( sort keys %$node ) {
            next unless ref $node->{$k};
            $n += project( $map, $node->{$k}, \%next );
        }
    }
    return $n;
}

# strip( $report ) : the counts and the band taken out and nothing put in (a classed answer that does not name
# `stock`: availability is not part of what it was marked to hold, and is never stored).
sub strip {
    my ($node) = @_;
    if    ( ref $node eq 'ARRAY' ) { strip($_) for @$node }
    elsif ( ref $node eq 'HASH' ) {
        delete $node->{$_} for @COUNT_KEYS;
        for my $k ( keys %$node ) { strip( $node->{$k} ) if ref $node->{$k} }
    }
    return;
}

1;
