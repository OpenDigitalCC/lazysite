#!/usr/bin/perl
# n919 (SM1361, "Paging"): one contract for every list that grows - request
# `limit` (default 50, at most 500) and `cursor` (opaque), reply `next_cursor`
# (absent at the end) and, where cheap, `total`.
#
# This holds the module the lists share. Each list's own pages are held in
# t/unit/manager/986 (the control-API and connector lists) and t/unit/users/117
# (the accounts).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use Lazysite::Paging ();

subtest 'no limit and no cursor is not a paged call' => sub {
    my ( $pg, $refused ) = Lazysite::Paging::request( 'groups', undef, undef );
    ok( !$pg && !$refused, 'nothing asked, nothing paged' );
    ( $pg, $refused ) = Lazysite::Paging::request( 'groups', '', '' );
    ok( !$pg && !$refused, 'an empty limit and cursor are nothing asked' );
};

subtest 'the limit: default 50, at most 500, a whole number' => sub {
    my ($pg) = Lazysite::Paging::request( 'groups', 7, undef );
    is( $pg->{limit}, 7, 'the limit asked for' );
    is( $pg->{offset}, 0, 'from the start' );
    ($pg) = Lazysite::Paging::request( 'groups', 5000, undef );
    is( $pg->{limit}, 500, 'one over the maximum is clamped to 500' );
    my $c = Lazysite::Paging::encode( 'groups', 3 );
    ($pg) = Lazysite::Paging::request( 'groups', undef, $c );
    is( $pg->{limit}, 50, 'a cursor with no limit gets the default 50' );
    is( $pg->{offset}, 3, '...and its position' );
    for my $bad ( 0, -1, 'ten', '1.5', '1e3', '0x10' ) {
        my ( $p, $r ) = Lazysite::Paging::request( 'groups', $bad, undef );
        ok( !$p && $r && !$r->{ok}, "limit '$bad' is refused" );
        is( $r->{field}, 'limit', '...naming limit' );
    }
};

subtest 'a bad cursor is refused by name' => sub {
    my $good = Lazysite::Paging::encode( 'groups', 10 );
    for my $bad ( 'nonsense', '10', 'p1.', 'p1.!!!', "$good-altered", 'p2.Z3JvdXBzOjEw' ) {
        my ( $p, $r ) = Lazysite::Paging::request( 'groups', 5, $bad );
        ok( !$p && $r && !$r->{ok}, "cursor '$bad' is refused" );
        is( $r->{field}, 'cursor', '...naming cursor' );
        like( $r->{error}, qr/\bcursor\b/, '...in words' );
    }
    my ( $p, $r ) = Lazysite::Paging::request( 'accounts', 5, $good );
    ok( !$p && $r->{field} eq 'cursor', 'a cursor from the groups is refused by the accounts' );
    ( $p, $r ) = Lazysite::Paging::request( 'groups', 5, $good );
    is( $p->{offset}, 10, 'and read by the list that gave it' );
};

subtest 'a list is paged to its end, and next_cursor is absent there' => sub {
    my @all = ( 1 .. 11 );
    my ( @seen, $cursor, $pages );
    do {
        my ($pg) = Lazysite::Paging::request( 'groups', 4, $cursor );
        my ( $page, $extra ) = Lazysite::Paging::slice( $pg, \@all );
        push @seen, @$page;
        is( $extra->{total}, 11, 'total is the whole list' ) if !$pages;
        $cursor = $extra->{next_cursor};
        $pages++;
    } while ( defined $cursor && $pages < 10 );
    is( $pages, 3, 'three pages of 4, 4, 3' );
    is_deeply( \@seen, \@all, 'every entry once, in order' );

    my ($pg) = Lazysite::Paging::request( 'groups', 11, undef );
    my ( $page, $extra ) = Lazysite::Paging::slice( $pg, \@all );
    ok( !exists $extra->{next_cursor}, 'a page that ends the list carries no next_cursor' );
    ($pg) = Lazysite::Paging::request( 'groups', 5, Lazysite::Paging::encode( 'groups', 40 ) );
    ( $page, $extra ) = Lazysite::Paging::slice( $pg, \@all );
    is_deeply( $page, [], 'a position past the end is an empty page' );
    ok( !exists $extra->{next_cursor}, '...with no next_cursor' );
};

done_testing;
