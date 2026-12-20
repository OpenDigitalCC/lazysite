package Lazysite::Mod::Remap::Rules;

# The remap rules: parse and match. PURE - no I/O, no context, no state - so the
# request hook and the manager actions share ONE implementation. (Today the render
# path carries a marked copy of this parser, lazysite-processor/remap.pm, held to
# Lazysite::Remap by t/lint/129; in the module system there is one copy.)
#
# Rules text, one rule per line, file order is match order, '#' starts a comment:
#
#   <host>  <prefix>  <destination>  [301|302]
#
# THE DESTINATION NEVER COMES FROM THE REQUEST (ruled 2026-09-09, SM802). A
# '?to=' convenience would make every site an open redirect. Do not add one.

use strict;
use warnings;

our $VERSION = '1.0.0';

my $HOST_RE = qr/\A [a-z0-9] (?:[a-z0-9-]*[a-z0-9])? (?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)* \z/x;

# A prefix is a path matched on a SEGMENT boundary: /web matches /web and
# /web/login, never /website-terms.
sub valid_prefix {
    my ($p) = @_;
    return 0 unless defined $p && $p =~ m{\A/};
    return 0 if $p =~ /[\s?#"'<>\\]/;
    return 0 if $p =~ m{(?:\A|/)\.\.(?:/|\z)};
    return 0 if $p =~ m{//};
    return 1;
}

# An absolute http(s) URL, or an absolute path on this site. Never
# protocol-relative ('//host' is another host wearing a path's clothes), never
# whitespace, quotes or line breaks: it becomes a Location header.
sub valid_destination {
    my ($d) = @_;
    return 0 unless defined $d && length $d;
    return 0 if $d =~ /[\s"'<>\\]/;
    return 1 if $d =~ m{\Ahttps?://[A-Za-z0-9.-]+(?::\d{1,5})?(?:[/?].*)?\z};
    return 1 if $d =~ m{\A/(?!/)};
    return 0;
}

# ( \@rules, \@errors ). A rule is { host, prefix, dest, code, line }. An error is
# { line, code, value } where code is an i18n key suffix (see i18n/en.json); the
# caller words it. A line with an error is not a rule.
sub parse_rules {
    my ($text) = @_;
    my ( @rules, @errors, %seen );
    my $n = 0;
    for my $raw ( split /\r?\n/, ( $text // '' ) ) {
        $n++;
        ( my $l = $raw ) =~ s/#.*\z//;
        $l =~ s/^\s+|\s+$//g;
        next unless length $l;
        my @f = split /\s+/, $l;
        if ( @f < 3 || @f > 4 ) { push @errors, { line => $n, code => 'fields', value => '' }; next }
        my ( $host, $prefix, $dest, $code ) = @f;
        $host = lc $host;
        $code //= 302;
        if ( $host !~ $HOST_RE )           { push @errors, { line => $n, code => 'host',        value => $host };   next }
        if ( !valid_prefix($prefix) )      { push @errors, { line => $n, code => 'prefix',      value => $prefix }; next }
        if ( !valid_destination($dest) )   { push @errors, { line => $n, code => 'destination', value => $dest };   next }
        if ( $code !~ /\A30[12]\z/ )       { push @errors, { line => $n, code => 'status',      value => $code };   next }
        $prefix =~ s{(?<=.)/\z}{};    # /web/ and /web are the same prefix
        if ( $seen{"$host $prefix"}++ )    { push @errors, { line => $n, code => 'duplicate',   value => "$host $prefix" }; next }
        push @rules, { host => $host, prefix => $prefix, dest => $dest, code => $code + 0, line => $n };
    }
    return ( \@rules, \@errors );
}

# The first rule for this host whose prefix matches this path on a segment
# boundary, and the Location it sends to (path remainder and query kept).
# Returns ( $rule, $location ) or ().
sub match_rule {
    my ( $rules, $host, $path, $query ) = @_;
    return unless defined $host && length $host && defined $path;
    for my $r (@$rules) {
        next unless $r->{host} eq $host;
        my $p = $r->{prefix};
        my $rest;
        if    ( $p eq '/' )                  { $rest = $path }
        elsif ( $path eq $p )                { $rest = '' }
        elsif ( index( $path, "$p/" ) == 0 ) { $rest = substr( $path, length $p ) }
        else                                 { next }
        ( my $base = $r->{dest} ) =~ s{/\z}{};
        my ( $dpath, $dq ) = split /\?/, $base, 2;
        my $loc = $dpath . $rest;
        my @q   = grep { defined && length } ( $dq, $query );
        $loc .= '?' . join( '&', @q ) if @q;
        $loc =~ s/[\r\n]//g;
        return ( $r, $loc );
    }
    return;
}

1;
