package Lazysite::Odoo::ReadCache::Admin;

# SM1513 (ruling 373 items 6 and 8; plan 4.9): THE READ CACHE'S MANAGER ACTIONS - the purge, and reading and
# saving the stock map. Each is the same function behind a manager page button, a control API action and its MCP
# twin, gated by manage_odoo checked HERE as well as at the door, so no path reaches them without it. The
# core Cache page does not list this purge (a generic hook for that is filed as a feature request, ruling 370); the
# extension's own page does.
#
#   purge( $lz, $what, %who )     $what: product | price | stock | orders | all
#   stock_map( $lz, %who )        the map as saved (or the built-in default) and its rule count
#   stock_map_set( $lz, $map, %who )   validate, write atomically, move the `stock` generation
#
# Each answers { ok => 1, ... } or { ok => 0, kind, error }. Nothing here returns an entry's value, a count or a key.

use strict;
use warnings;
use Lazysite::Util                   qw(log_event);
use Lazysite::Odoo::ReadCache::Class ();
use Lazysite::Odoo::ReadCache::Map   ();
use Lazysite::Odoo::ReadCache::Store ();

our $CAP = 'manage_odoo';

sub _refuse {
    my ( $kind, $why ) = @_;
    return { ok => 0, kind => $kind, error => $why };
}

sub _gate {
    my (%w) = @_;
    return ref $w{caps} eq 'HASH' && $w{caps}{$CAP} ? undef : _refuse( 'forbidden', "this needs $CAP" );
}

sub _record {
    my ( $decision, %w ) = @_;
    require Lazysite::Odoo;
    Lazysite::Odoo::record_call(
        call_id  => Lazysite::Odoo::new_call_id(),
        actor    => $w{user} // '',
        ip       => $w{ip}   // '',
        mode     => 'authenticated',
        phase    => 'readcache',
        decision => $decision,
        outcome  => 'answered'
    );
    log_event( 'INFO', 'odoo-readcache', "read cache $decision", actor => $w{user} // '' );
    return;
}

sub purge {
    my ( $lz, $what, %w ) = @_;
    my $no = _gate(%w);
    return $no if $no;
    return _refuse( 'invalid', 'what to purge is product, price, stock, orders or all' )
        unless defined $what && !ref $what && $what =~ /\A(?:product|price|stock|orders|all)\z/;
    return _refuse( 'unavailable', 'the site has no lazysite directory' ) unless defined $lz && length $lz;
    my @classes = $what eq 'all' ? @Lazysite::Odoo::ReadCache::Store::GEN_CLASSES : ($what);
    my %gen;
    for my $c (@classes) {
        my $g = Lazysite::Odoo::ReadCache::Store::bump( $lz, $c );
        return _refuse( 'unavailable', "the $c generation could not be moved: nothing was purged for it" ) unless defined $g;
        $gen{$c} = $g;
    }
    _record( "purge-$what", %w );
    return { ok => 1, purged => \@classes, generation => \%gen };
}

sub stock_map {
    my ( $lz, %w ) = @_;
    my $no = _gate(%w);
    return $no if $no;
    my ( $m, $st ) = Lazysite::Odoo::ReadCache::Map::load($lz);
    return _refuse( 'unreadable', "the saved stock map cannot be used ($st): save a new one, or remove the file" ) unless $m;
    return {
        ok         => 1,
        source     => $st eq 'ok' ? 'saved' : 'default',
        map        => $m,
        generation => Lazysite::Odoo::ReadCache::Store::gen( $lz, 'stock' ),
        builtin    => Lazysite::Odoo::ReadCache::Map::builtin()->{default},
    };
}

sub stock_map_set {
    my ( $lz, $map, %w ) = @_;
    my $no = _gate(%w);
    return $no if $no;
    return _refuse( 'unavailable', 'the site has no lazysite directory' ) unless defined $lz && length $lz;
    my ( $ok, $why, $m, $g ) = Lazysite::Odoo::ReadCache::Map::save( $lz, $map );
    return _refuse( 'invalid', $why ) unless $ok;
    _record( 'stock-map-set', %w );
    return { ok => 1, map => $m, generation => $g };
}

1;
