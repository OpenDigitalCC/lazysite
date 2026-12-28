package Lazysite::Auth::OAuth;

# SM076 OAuth 2.1 store + helpers for the MCP authorization server. Holds the
# registered clients, short-lived authorization codes (PKCE-bound), and the
# opaque access/refresh tokens that map to a lazysite partner. Shared by
# lazysite-oauth.pl (the endpoints) and lazysite-mcp.pl (token validation).
# Records are keyed by sha256 of the high-entropy secret (no salt needed for
# random tokens) so a presented secret can be looked up in O(1). Context:
# $LAZYSITE_DIR. The store lives in the write-denied lazysite/auth/ tree, 0660 (SM1183
# corrected the header, which said 0600): the CGI writes it as the web user and the
# operator tool (revoke, keys-list) reads and rewrites it as the panel user, who
# shares only the setgid auth dir's group (SM760), so 0600 would lock one of them
# out and `lazysite check` fails an auth secret the CGI cannot read. Never world,
# and never wider than 0660 even in the temp file (Lazysite::Util::write_private_atomic).

use strict;
use warnings;
use JSON::PP                   ();
use Lazysite::Util             qw(cannot_read write_private_atomic);
use File::Path                 qw(make_path);
use File::Basename             qw(dirname);
use Digest::SHA                qw(sha256_hex sha256);
use MIME::Base64               qw(encode_base64);
use Lazysite::Auth::Credential qw(generate_random_hex);
use Exporter 'import';

our @EXPORT_OK = qw(
    register_client get_client mint_code redeem_code
    issue_token validate_token refresh_access revoke_partner
);

our $LAZYSITE_DIR;

our $CODE_TTL    = 120;           # authorization code: seconds
our $ACCESS_TTL  = 3600;          # access token: 1 hour
our $REFRESH_TTL = 30 * 86400;    # refresh token: 30 days

sub _now  { time }
sub _hash { sha256_hex( $_[0] ) }

# base64url(no padding) - for PKCE S256 challenge comparison.
sub _b64url {
    my $d = encode_base64( $_[0], '' );
    $d =~ tr{+/}{-_};
    $d =~ s/=+$//;
    return $d;
}

sub _path { "$LAZYSITE_DIR/auth/oauth.json" }

sub load_store {
    my $p     = _path();
    my $empty = { clients => {}, codes => {}, tokens => {} };
    # SM778: `&& -f $p` used to ride along on the configuration check, and
    # lint 121 did not see it - its regex wanted the -f immediately after the
    # `unless`. An auth directory this process may not search answers false to
    # the stat, so a token store that exists read as "no clients, no codes, no
    # tokens" in silence: every OAuth grant on the site, gone, with nothing in
    # the log. The two halves are separate questions. Whether the script set
    # the directory is one this module answers; whether the file is there is
    # the open's to answer, and cannot_read stays silent on ENOENT.
    return $empty unless defined $LAZYSITE_DIR;
    open my $fh, '<', $p or return ( cannot_read( 'oauth.json', $p ) // $empty );
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $m = eval { JSON::PP::decode_json( $raw // '{}' ) };
    return ref $m eq 'HASH' ? { %$empty, %$m } : $empty;
}

sub save_store {
    my ($m) = @_;
    my $p   = _path();
    my $dir = dirname($p);
    make_path($dir) unless -d $dir;
    # SM1183: the temp is created 0660 from the start. This was open + print +
    # chmod, so the tokens sat in a umask-mode (0664) file until the chmod.
    # SM1674: ->utf8, the pair of load_store's decode_json. Encoded to characters, a
    # name with a letter such as U+00E9 was written as one raw byte and the store no
    # longer decoded.
    my ($ok) = write_private_atomic( $p, JSON::PP->new->canonical->utf8->encode($m), 0660 );
    return $ok ? 1 : 0;
}

# Drop expired codes/tokens whenever we write (cheap housekeeping).
sub _gc {
    my ($m) = @_;
    my $now = _now();
    for my $k ( keys %{ $m->{codes} } ) {
        delete $m->{codes}{$k} if ( $m->{codes}{$k}{exp} || 0 ) < $now;
    }
    for my $k ( keys %{ $m->{tokens} } ) {
        my $t = $m->{tokens}{$k};
        delete $m->{tokens}{$k}
            if ( $t->{refresh_exp} || $t->{exp} || 0 ) < $now;
    }
    return $m;
}

# --- clients (RFC 7591) ---------------------------------------------------

sub register_client {
    my ( $redirect_uris, $name ) = @_;
    my $id = 'lzcid_' . generate_random_hex(16);
    my $m  = load_store();
    $m->{clients}{$id} = {
        redirect_uris => $redirect_uris,
        client_name   => ( $name // '' ),
        created       => _now(),
    };
    save_store( _gc($m) );
    return $id;
}

sub get_client { return load_store()->{clients}{ $_[0] } }

# --- authorization codes (PKCE-bound) -------------------------------------

sub mint_code {
    my ( $client_id, $partner, $challenge, $redirect_uri ) = @_;
    my $code = 'lzac_' . generate_random_hex(24);
    my $m    = load_store();
    $m->{codes}{ _hash($code) } = {
        client_id    => $client_id,
        partner      => $partner,
        challenge    => $challenge,
        redirect_uri => $redirect_uri,
        exp          => _now() + $CODE_TTL,
    };
    save_store( _gc($m) );
    return $code;
}

# Validate + consume a code. Returns the partner on success, or undef. Checks
# the client, the redirect_uri, expiry, and the PKCE S256 verifier.
sub redeem_code {
    my ( $code, $client_id, $verifier, $redirect_uri ) = @_;
    my $m   = load_store();
    my $k   = _hash( $code // '' );
    my $rec = $m->{codes}{$k} or return undef;
    delete $m->{codes}{$k};    # single use, even on failure
    save_store($m);
    return undef if ( $rec->{exp} || 0 ) < _now();
    return undef unless ( $rec->{client_id}    // '' ) eq ( $client_id    // '' );
    return undef unless ( $rec->{redirect_uri} // '' ) eq ( $redirect_uri // '' );
    return undef unless defined $verifier
        && _b64url( sha256($verifier) ) eq ( $rec->{challenge} // '' );
    return $rec->{partner};
}

# --- access / refresh tokens ----------------------------------------------

sub issue_token {
    my ($partner) = @_;
    my $access    = 'lzat_' . generate_random_hex(32);
    my $refresh   = 'lzrt_' . generate_random_hex(32);
    my $m         = load_store();
    $m->{tokens}{ _hash($access) } = {
        partner      => $partner,
        exp          => _now() + $ACCESS_TTL,
        refresh_hash => _hash($refresh),
        refresh_exp  => _now() + $REFRESH_TTL,
    };
    save_store( _gc($m) );
    return ( $access, $refresh, $ACCESS_TTL );
}

# DA-26: the guard-load-hash lookup the three token questions share. Returns
# the record or undef; each caller keeps its own answer for "no such token",
# because they differ ('unknown' for token_status, undef for the other two).
sub _token_rec {
    my ($access) = @_;
    return undef unless defined $access && length $access;
    return load_store()->{tokens}{ _hash($access) };
}

# Resolve a presented access token to its partner, or undef if unknown/expired.
sub validate_token {
    my ($access) = @_;
    my $rec = _token_rec($access) or return undef;
    return undef if ( $rec->{exp} || 0 ) < _now();
    return $rec->{partner};
}

# The access token's expiry (epoch), so a caller can surface the session
# lifetime; undef if the token is unknown.
sub token_expiry {
    my ($access) = @_;
    my $rec = _token_rec($access) or return undef;
    return $rec->{exp};
}

# SM200: WHY a token failed to validate, so the 401 can say a distinct reason
# instead of the generic sign-in-incomplete. 'valid' | 'expired' (the record
# exists but is past its exp - reconnect / refresh) | 'unknown' (no such token -
# revoked, malformed, or the site HMAC secret was rotated).
sub token_status {
    my ($access) = @_;
    my $rec = _token_rec($access) or return 'unknown';
    return ( ( $rec->{exp} || 0 ) < _now() ) ? 'expired' : 'valid';
}

# Exchange a refresh token for a fresh access (+ rotated refresh) token.
sub refresh_access {
    my ($refresh) = @_;
    return () unless defined $refresh && length $refresh;
    my $m  = load_store();
    my $rh = _hash($refresh);
    my ( $key, $rec );
    for my $k ( keys %{ $m->{tokens} } ) {
        if ( ( $m->{tokens}{$k}{refresh_hash} // '' ) eq $rh ) { $key = $k; $rec = $m->{tokens}{$k}; last }
    }
    return () unless $rec && ( $rec->{refresh_exp} || 0 ) >= _now();
    delete $m->{tokens}{$key};    # rotate
    save_store($m);
    return issue_token( $rec->{partner} );
}

# SM439: drop every OAuth grant belonging to a partner. Returns how many.
#
# Revoking an access key blanked the credential in the users file and stopped
# there, and NOTHING here consults that file: validate_token reads this store
# and an expiry, refresh_access reads this store and an expiry. So a revoked
# partner kept working to the end of its access token and then minted a new
# one from its refresh token, for as long as refresh_exp allowed.
#
# MEASURED, not reasoned: a probe issued a token, blanked the credential
# exactly as cmd_key_revoke does, and then watched validate_token still resolve
# the partner AND refresh_access still return a fresh token. That is the whole
# case for this function.
#
# Both halves of the record go: the access token and the refresh token that
# would replace it. Deleting one and not the other leaves the grant alive.
# SM668: the live grants, per partner, for the Keys page.
#
# An MCP client authorised over OAuth authenticates per request with a bearer
# token from THIS store. It creates no cookie, so Sessions cannot show it by
# construction, and keys-list skipped any account holding no stored credential -
# which is exactly an OAuth-only partner. The one live connection an operator
# most wants to see was the one neither page could show, and the only lever they
# could find was disabling the account.
#
# REFRESH EXPIRY IS REPORTED, not just access expiry. An access token expiring
# in an hour is not "disconnected" when a refresh token good for weeks sits
# behind it, and a page showing only the first would answer the operator's
# question reassuringly and wrongly.
sub partner_grants {
    my $m   = load_store();
    my $now = _now();
    my %by;
    for my $rec ( values %{ $m->{tokens} || {} } ) {
        my $p = $rec->{partner} // '';
        next unless length $p;
        # Expired but not yet collected is not a live grant. _gc prunes on
        # write, so the store can hold one; reporting it would name a
        # connection that cannot authenticate.
        next if ( $rec->{exp} || 0 ) < $now && ( $rec->{refresh_exp} || 0 ) < $now;
        $by{$p} ||= { grants => 0, exp => 0, refresh_exp => 0 };
        $by{$p}{grants}++;
        for my $k (qw(exp refresh_exp)) {
            $by{$p}{$k} = $rec->{$k} if ( $rec->{$k} || 0 ) > $by{$p}{$k};
        }
    }
    return \%by;
}

sub revoke_partner {
    my ($partner) = @_;
    return 0 unless defined $partner && length $partner;
    my $m = load_store();
    my $n = 0;
    for my $k ( keys %{ $m->{tokens} || {} } ) {
        next unless ( $m->{tokens}{$k}{partner} // '' ) eq $partner;
        delete $m->{tokens}{$k};
        $n++;
    }
    save_store($m) if $n;
    return $n;
}

1;
