package Lazysite::Paging;

# n919 (SM1361, "Paging"): ONE paging contract for every list that grows, in the
# manager, the control API and the connector tools.
#
#   request   limit   how many (default 50, at most 500: a larger one is
#                     clamped, and the reply says the limit it used)
#             cursor  opaque, exactly as the last reply's next_cursor gave it
#   reply     next_cursor   the cursor for the next page; ABSENT at the end
#             total         how many the list holds, where counting is cheap
#
# A call that sends neither limit nor cursor is not a paged call: each list
# answers it as it always did. A call that sends a cursor and no limit gets the
# default limit.
#
# THE CURSOR IS A POSITION IN ONE LIST, nothing more: a version tag, the list's
# kind and a count of entries already given, encoded so a caller treats it as a
# token and not as a number to compute. It carries no authority - every page is
# read and filtered for the caller as the first was - and it names its list, so
# a cursor from the groups is refused by the accounts, by name, and not read as
# an offset into a different list. A list that changes between two pages can
# skip or repeat an entry at the seam; that is the honest weakness of position
# paging and is stated in docs/reference/control-api-actions.md.

use strict;
use warnings;

our $DEFAULT_LIMIT = 50;
our $MAX_LIMIT     = 500;

# ( $paging, $refusal ) = request( $kind, $limit, $cursor )
#   no limit and no cursor  -> ( undef, undef ): not a paged call
#   a paged call            -> ( { kind, limit, offset }, undef )
#   a bad limit or cursor   -> ( undef, { ok => 0, kind => 'invalid', field => ..., error => ... } )
sub request {
    my ( $kind, $limit, $cursor ) = @_;
    my $has_limit  = defined $limit  && !ref $limit  && length $limit;
    my $has_cursor = defined $cursor && !ref $cursor && length $cursor;
    return ( undef, undef ) unless $has_limit || $has_cursor;

    my $n = $DEFAULT_LIMIT;
    if ($has_limit) {
        return ( undef,
            { ok => 0, kind => 'invalid', field => 'limit',
                error => "limit must be a whole number from 1 to $MAX_LIMIT (default $DEFAULT_LIMIT), "
                    . "not '$limit'." } )
            unless "$limit" =~ /\A[1-9][0-9]{0,8}\z/;
        $n = 0 + $limit;
        $n = $MAX_LIMIT if $n > $MAX_LIMIT;
    }

    my $offset = 0;
    if ($has_cursor) {
        $offset = decode( $kind, $cursor );
        return ( undef,
            { ok => 0, kind => 'invalid', field => 'cursor',
                error => 'cursor is not one this list gave: pass next_cursor exactly as the last '
                    . "reply returned it, to the same call ($kind). Leave it out to start again." } )
            unless defined $offset;
    }
    return ( { kind => $kind, limit => $n, offset => $offset }, undef );
}

sub encode {
    my ( $kind, $offset ) = @_;
    require MIME::Base64;
    my $t = MIME::Base64::encode_base64( "$kind:$offset", '' );
    $t =~ tr{+/}{-_};
    $t =~ s/=+\z//;
    return "p1.$t";
}

# The offset a cursor stands for, or undef when it is not a cursor for $kind.
sub decode {
    my ( $kind, $cursor ) = @_;
    return undef unless defined $cursor && $cursor =~ /\Ap1\.([A-Za-z0-9_-]{1,120})\z/;
    ( my $t = $1 ) =~ tr{-_}{+/};
    require MIME::Base64;
    my $raw = MIME::Base64::decode_base64($t);
    return undef unless defined $raw && $raw =~ /\A([a-z0-9_-]+):(0|[1-9][0-9]{0,9})\z/;
    return undef unless $1 eq $kind;
    return 0 + $2;
}

# ( \@page, \%extra ) = slice( $paging, \@all )
# The page of an already-built list, with next_cursor (absent at the end) and
# total (the whole list).
sub slice {
    my ( $pg, $all ) = @_;
    my $total = scalar @$all;
    my $from  = $pg->{offset};
    my $to    = $from + $pg->{limit} - 1;
    $to = $#$all if $to > $#$all;
    my @page = $from <= $#$all ? @{$all}[ $from .. $to ] : ();
    return ( \@page, extra( $pg, scalar @page, $total ) );
}

# What a paged reply adds: limit (as used), total when known, and next_cursor
# when entries remain past this page. $got is how many this page holds; $total
# is the list's size, or undef when counting it is not cheap - then
# `$more` says whether a further entry was seen.
sub extra {
    my ( $pg, $got, $total, $more ) = @_;
    my $next = $pg->{offset} + $got;
    $more = ( $next < $total ) if defined $total && !defined $more;
    return {
        limit => $pg->{limit},
        ( defined $total ? ( total       => $total )                       : () ),
        ( $more && $got  ? ( next_cursor => encode( $pg->{kind}, $next ) ) : () ),
    };
}

1;
