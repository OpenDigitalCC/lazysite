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
    register_client register_limits get_client mint_code redeem_code
    issue_token validate_token validate_token_scope token_scope parse_scope
    refresh_access revoke_partner
);

our $LAZYSITE_DIR;

our $CODE_TTL    = 120;           # authorization code: seconds
our $ACCESS_TTL  = 3600;          # access token: 1 hour
our $REFRESH_TTL = 30 * 86400;    # refresh token: 30 days

# SM1662 step 5 (C6): THE SCOPE A GRANT HOLDS. Three, and they are ranked: `mcp` is the
# account's own tools and the public ones, `public:write` is the public tools only (the
# ones that change something too), `public:read` is the public tools that only read. A
# request that names several is granted the widest of them, so that what is granted is one
# of the three and never a list.
#
# A RECORD IS READ BY ONE RULE (record_scope): a record with NO `scope` is `mcp` - every
# grant made before scopes existed is one, and a store is never rewritten for it - and a
# record that HAS a scope that is not one of the three is NOTHING: no access, not `mcp`.
# A value that is there and unreadable is a record that was damaged or changed by hand,
# and the answer to that is the narrow one. The absent and the unrecognised are different
# cases and are kept so.
my %SCOPE_RANK = ( 'public:read' => 1, 'public:write' => 2, 'mcp' => 3 );
our $MAX_SCOPE_LENGTH = 100;

# The scope a request asks for, as it is granted: `mcp` when none is asked (absent or
# empty), the widest member of a space-separated list of known scopes, and undef
# (invalid_scope) for anything else. The list is one space between members, no more.
sub parse_scope {
    my ($asked) = @_;
    return 'mcp' unless defined $asked && length $asked;
    return undef if ref $asked || length $asked > $MAX_SCOPE_LENGTH;
    return undef unless $asked =~ /\A[A-Za-z:]+(?: [A-Za-z:]+)*\z/;
    my $best;
    for my $member ( split / /, $asked ) {
        my $rank = $SCOPE_RANK{$member} or return undef;
        $best = $member if !defined $best || $rank > $SCOPE_RANK{$best};
    }
    return $best;
}

# The scope a stored record holds: see above. Absent is mcp; present and not one of the
# three, a null, a list, or anything but exactly one name, is undef.
sub _record_scope {
    my ($rec) = @_;
    return undef unless ref $rec eq 'HASH';
    return 'mcp' unless exists $rec->{scope};
    my $v = $rec->{scope};
    return ( defined $v && !ref $v && exists $SCOPE_RANK{$v} ) ? $v : undef;
}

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
    my ( $m, $now ) = @_;
    $now //= _now();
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

# SM1662 step 5 (C7): REGISTRATION IS BOUNDED. Anyone may register a client (a connector
# has no account to register as), so what bounds it is a shape and two counts.
#
# THE SHAPE of a redirect address is https with a host, or http on a loopback host
# (127.0.0.1, [::1], localhost), with no fragment and no user information, printable ASCII,
# bounded in length; at most five addresses to a client; a client name of at most 100
# characters holding no control character. Anything else is RFC 7591's
# invalid_redirect_uri or invalid_client_metadata. The custom schemes a native application
# registers (an address that is neither https nor a loopback address) are refused by C7.
#
# THE COUNTS are the registrations from one address in an hour, and the clients in the
# store. Both are settings in lazysite.conf (oauth_register_per_address_hour,
# oauth_register_total) with a default and a hard maximum, a value that is not a whole
# number in range taking the default and never "no limit". The count and the write are
# done under one lock (the store's sidecar), so two registrations at one moment cannot
# both pass at the limit. A count that cannot be taken - a store that is there and will not
# open, decode, or hold a clients map - refuses, and the store is not written.
#
# NOT A LOCK-OUT. Nothing pruned clients, so a site that reached its total would have
# refused every connector for ever. When the total is reached, a client that never completed
# an authorisation and is older than the age (oauth_register_unused_days, 7) goes first. A
# client is known to have never completed one only when it carries the marks this change
# writes (`reg_addr` at registration, `authorised` when a code is redeemed): a client from
# before them might hold a grant that a token record cannot be traced back to (a token does
# not name its client), so it is kept. Never a client that holds a live grant.
#
# THE REFUSAL IS WRITTEN TO THE AUDIT LOG ONCE AN HOUR FOR AN ADDRESS and kind, from a
# mark kept in the store (`reg_marks`, held to MAX_MARKS), so a flood grows nothing but at
# most that many marks; the line says a fixed reason and nothing the client sent.
my %REG_DEFAULT = ( per_address => 10,  total => 500,  unused_days => 7 );
my %REG_MAX     = ( per_address => 100, total => 5000, unused_days => 365 );
my %REG_SETTING = (
    per_address => 'oauth_register_per_address_hour',
    total       => 'oauth_register_total',
    unused_days => 'oauth_register_unused_days',
);
my %REG_LOGKIND = ( per_address => 'oauth-setting-per-address', total => 'oauth-setting-total', unused_days => 'oauth-setting-unused-days' );
our $MAX_REDIRECTS    = 5;
our $MAX_REDIRECT_LEN = 512;
our $MAX_NAME_LEN     = 100;
my $MAX_MARKS = 200;
my $LOCK_WAIT = 10;
my $REDIRECT_WORDS
    = 'redirect_uris must be https addresses, or http addresses on a loopback host, with no fragment and no user information';
my $NAME_WORDS = 'client_name is too long or holds a control character';

# The three limits, from lazysite.conf: { per_address, total, unused_days }.
sub register_limits {
    my ( $lazysite_dir, $now ) = @_;
    my $text = '';
    if ( defined $lazysite_dir && length $lazysite_dir ) {
        my $path = "$lazysite_dir/lazysite.conf";
        if ( open my $fh, '<', $path ) {
            local $/;
            $text = <$fh> // '';
            close $fh;
        }
        else {
            cannot_read( 'lazysite.conf', $path ) unless $!{ENOENT};
        }
    }
    my %out;
    for my $k ( sort keys %REG_SETTING ) {
        my $v = Lazysite::Util::conf_text_value( $text, $REG_SETTING{$k} );
        if ( defined $v && $v =~ /\A[1-9]\d{0,3}\z/ && $v <= $REG_MAX{$k} ) {
            $out{$k} = 0 + $v;
            next;
        }
        if ( defined $v && length $v ) {
            require Lazysite::PublicCalls;
            Lazysite::PublicCalls::warn_hourly( $lazysite_dir, $REG_LOGKIND{$k},
                "$REG_SETTING{$k} is not a whole number from 1 to $REG_MAX{$k}, so the default $REG_DEFAULT{$k} is used", $now );
        }
        $out{$k} = $REG_DEFAULT{$k};
    }
    return \%out;
}

# A host: an IPv6 literal in brackets, or a name or IPv4 address of letters, digits, dots and hyphens.
my $HOST_WORDS = qr/ \[ [0-9A-Fa-f:.]+ \] | [A-Za-z0-9] (?: [A-Za-z0-9.-]* [A-Za-z0-9] )? /x;

# One redirect address: is it of the shape C7 allows?
sub _redirect_ok {
    my ($u) = @_;
    return 0 if !defined $u || ref $u || length $u > $MAX_REDIRECT_LEN;
    return 0 unless $u =~ /\A[\x21-\x7e]+\z/;
    my ( $scheme, $authority, $rest ) = $u =~ m{\A([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]*)(.*)\z}s or return 0;
    $scheme = lc $scheme;
    return 0 unless $scheme eq 'https' || $scheme eq 'http';
    return 0 if $rest =~ /#/ || $authority =~ /@/;
    my ( $host, $port ) = $authority =~ / \A ( $HOST_WORDS ) (?: : ( [0-9]{1,5} ) )? \z /x or return 0;
    return 0 if defined $port && ( $port < 1 || $port > 65535 );
    return 1 if $scheme eq 'https';
    return ( lc $host eq '127.0.0.1' || lc $host eq '[::1]' || lc $host eq 'localhost' ) ? 1 : 0;
}

# The shape of a registration: () when it is allowed, else ( $error, $description ).
sub _registration_shape {
    my ( $uris, $name ) = @_;
    return ( 'invalid_redirect_uri', 'redirect_uris required' ) unless ref $uris eq 'ARRAY' && @$uris;
    return ( 'invalid_redirect_uri', $REDIRECT_WORDS ) if @$uris > $MAX_REDIRECTS;
    for my $u (@$uris) { return ( 'invalid_redirect_uri', $REDIRECT_WORDS ) unless _redirect_ok($u) }
    if ( defined $name ) {
        return ( 'invalid_client_metadata', $NAME_WORDS )
            if ref $name || length $name > $MAX_NAME_LEN || $name =~ /[\x00-\x1f\x7f-\x9f\x{2028}\x{2029}]/;
    }
    return ();
}

# The store for a count: ( \%store ) or () when it cannot be told. An absent file is a
# site with no clients; a file that is there and will not open, or does not decode to a
# map with maps of clients, codes and tokens, is a count that cannot be taken.
sub _load_store_strict {
    my $p     = _path();
    my $empty = { clients => {}, codes => {}, tokens => {} };
    open my $fh, '<', $p or return ( $!{ENOENT} ? ($empty) : do { cannot_read( 'oauth.json', $p ); () } );
    my $raw = do { local $/; <$fh> };
    close $fh;
    # A zero-byte file is an empty store, as load_store has always read it; a file with
    # content that will not decode stays a fault.
    return ($empty) unless length( $raw // '' );
    my $m = eval { JSON::PP::decode_json($raw) };
    return () unless ref $m eq 'HASH';
    for my $k (qw(clients codes tokens)) {
        return () if exists $m->{$k} && ref $m->{$k} ne 'HASH';
    }
    return ( { %$empty, %$m } );
}

# The first refusal of a kind for an address in an hour: true once, and the mark is kept in
# the store (the caller saves it). False when it is already marked or the marks are full.
sub _mark_first {
    my ( $m, $hour, $kind, $ah ) = @_;
    my $marks = $m->{reg_marks} = ref $m->{reg_marks} eq 'HASH' ? $m->{reg_marks} : {};
    for my $k ( keys %$marks ) { delete $marks->{$k} if ( $k =~ /\A(\d+)\|/ ? $1 : 0 ) < $hour }
    my $key = "$hour|$kind|$ah";
    return 0 if $marks->{$key};
    return 0 if keys %$marks >= $MAX_MARKS;
    $marks->{$key} = 1;
    return 1;
}

# Drop the clients that never completed an authorisation and are older than $days.
sub _prune_unused_clients {
    my ( $m, $now, $days ) = @_;
    my %coded = map { ( $_->{client_id} // '' ) => 1 } grep { ref $_ eq 'HASH' } values %{ $m->{codes} };
    my $n = 0;
    for my $id ( keys %{ $m->{clients} } ) {
        my $c = $m->{clients}{$id};
        next unless ref $c eq 'HASH' && defined $c->{reg_addr} && !$c->{authorised};
        next if $coded{$id};
        next unless ( $c->{created} || 0 ) < $now - $days * 86400;
        delete $m->{clients}{$id};
        $n++;
    }
    return $n;
}

# Register a client. $ip is the request address (the visitor, not the proxy). %opt: now.
# Returns the client id; on a refusal, undef and, in list context, a hash of
# { error, status, description, audit } where `audit` is the fixed line for the audit log
# when this is the first refusal of its kind for the address in the hour, else undef.
sub register_client {
    my ( $redirect_uris, $name, $ip, %opt ) = @_;
    my $now = $opt{now} // _now();
    my $dir = $LAZYSITE_DIR;
    require Lazysite::PublicCalls;
    my $ah     = substr( sha256_hex( Lazysite::PublicCalls::address_key($ip) ), 0, 16 );
    my $hour   = int( $now / 3600 );
    my $lim    = register_limits( $dir, $now );
    my $refuse = sub {
        my ( $status, $error, $why, $kind, $text, $m ) = @_;
        my $audit;
        if ($m) {
            if ( _mark_first( $m, $hour, $kind, $ah ) ) {
                $audit = $text;
                save_store($m);
            }
        }
        elsif ( Lazysite::PublicCalls::once_an_hour( $dir, "oauth-register-$kind", $now ) ) {
            $audit = $text;
        }
        my %r = ( status => $status, error => $error, description => $why, audit => $audit );
        return wantarray ? ( undef, \%r ) : undef;
    };

    my @bad  = _registration_shape( $redirect_uris, $name );
    my $dirp = dirname( _path() );
    make_path($dirp) unless -d $dirp;
    my $lock  = Lazysite::Util::store_lock( _path(), $LOCK_WAIT );
    my @store = $lock ? _load_store_strict() : ();
    unless (@store) {
        Lazysite::PublicCalls::warn_hourly( $dir, 'oauth-register-count',
            'the OAuth store cannot be counted, so no client is registered: it will not open or decode, or its lock is held', $now );
        return $refuse->( 503, 'temporarily_unavailable', 'This site is not accepting new registrations just now.', 'count',
            'refused: registrations cannot be counted' );
    }
    my $m = $store[0];

    return $refuse->( 400, $bad[0], $bad[1], 'invalid', 'refused: invalid registration', $m ) if @bad;

    my $used = grep { ref $_ eq 'HASH' && ( $_->{reg_addr} // '' ) eq $ah && ( $_->{created} || 0 ) > $now - 3600 } values %{ $m->{clients} };
    return $refuse->( 429, 'temporarily_unavailable', 'Too many registrations from this address. Try again later.', 'address',
        'refused: address limit', $m )
        if $used >= $lim->{per_address};

    if ( keys %{ $m->{clients} } >= $lim->{total} ) {
        _prune_unused_clients( $m, $now, $lim->{unused_days} );
        return $refuse->( 503, 'temporarily_unavailable', 'This site is not accepting new registrations just now.', 'total',
            'refused: site limit', $m )
            if keys %{ $m->{clients} } >= $lim->{total};
    }

    my $id = 'lzcid_' . generate_random_hex(16);
    $m->{clients}{$id} = {
        redirect_uris => [@$redirect_uris],
        client_name   => ( $name // '' ),
        created       => $now,
        reg_addr      => $ah,
    };
    unless ( save_store( _gc( $m, $now ) ) ) {
        return $refuse->( 503, 'temporarily_unavailable', 'This site is not accepting new registrations just now.', 'count',
            'refused: registrations cannot be counted' );
    }
    return $id;
}

sub get_client { return load_store()->{clients}{ $_[0] } }

# --- authorization codes (PKCE-bound) -------------------------------------

# $scope is the scope the grant is made for (see parse_scope); none is mcp. A scope that is
# not one of the three mints no code.
sub mint_code {
    my ( $client_id, $partner, $challenge, $redirect_uri, $scope ) = @_;
    $scope = 'mcp' unless defined $scope;
    return undef unless exists $SCOPE_RANK{$scope};
    my $code = 'lzac_' . generate_random_hex(24);
    my $m    = load_store();
    $m->{codes}{ _hash($code) } = {
        client_id    => $client_id,
        partner      => $partner,
        challenge    => $challenge,
        redirect_uri => $redirect_uri,
        scope        => $scope,
        exp          => _now() + $CODE_TTL,
    };
    save_store( _gc($m) );
    return $code;
}

# Validate + consume a code. Returns the partner on success, or undef; in list context the
# partner and the scope the code was minted for. Checks the client, the redirect_uri,
# expiry, and the PKCE S256 verifier. A code that holds a scope that is not one of the
# three (a store changed by hand) redeems for nothing. A code with none (minted before
# scopes) is mcp. A code that is redeemed marks its client as having completed an
# authorisation, which is what keeps it from being pruned (C7).
sub redeem_code {
    my ( $code, $client_id, $verifier, $redirect_uri ) = @_;
    my $m   = load_store();
    my $k   = _hash( $code // '' );
    my $rec = $m->{codes}{$k} or return undef;
    delete $m->{codes}{$k};    # single use, even on failure
    my $answer = sub {
        save_store($m);
        return undef unless @_;
        return wantarray ? @_ : $_[0];
    };
    return $answer->() if ( $rec->{exp} || 0 ) < _now();
    return $answer->() unless ( $rec->{client_id}    // '' ) eq ( $client_id    // '' );
    return $answer->() unless ( $rec->{redirect_uri} // '' ) eq ( $redirect_uri // '' );
    return $answer->() unless defined $verifier
        && _b64url( sha256($verifier) ) eq ( $rec->{challenge} // '' );
    my $scope = _record_scope($rec);
    return $answer->() unless defined $scope;
    $m->{clients}{$client_id}{authorised} = _now() if ref $m->{clients}{$client_id} eq 'HASH';
    return $answer->( $rec->{partner}, $scope );
}

# --- access / refresh tokens ----------------------------------------------

# $scope: the scope granted (none is mcp). A scope that is not one of the three issues nothing.
sub issue_token {
    my ( $partner, $scope ) = @_;
    $scope = 'mcp' unless defined $scope;
    return () unless exists $SCOPE_RANK{$scope};
    my $access  = 'lzat_' . generate_random_hex(32);
    my $refresh = 'lzrt_' . generate_random_hex(32);
    my $m       = load_store();
    $m->{tokens}{ _hash($access) } = {
        partner      => $partner,
        scope        => $scope,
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

# Resolve a presented access token to its partner and the scope it holds, or () if it is
# unknown, expired, or holds a scope that is not one of the three (see _record_scope).
# THE MCP DOOR is the one caller that may take a token that is not `mcp`.
sub validate_token_scope {
    my ($access) = @_;
    my $rec = _token_rec($access) or return ();
    return () if ( $rec->{exp} || 0 ) < _now();
    my $scope = _record_scope($rec);
    return () unless defined $scope;
    return ( $rec->{partner}, $scope );
}

# Resolve a presented access token to its partner, or undef if unknown/expired. ONLY A
# TOKEN OF SCOPE `mcp` IS AN ACCOUNT'S: a `public:read` or `public:write` token resolves to
# nothing here, so that any program that turns a token into an account (there is one, the
# MCP door, which asks validate_token_scope instead) can never give a narrower token the
# standing of a full one by forgetting to ask.
sub validate_token {
    my ($access) = @_;
    my ( $partner, $scope ) = validate_token_scope($access);
    return ( defined $partner && $scope eq 'mcp' ) ? $partner : undef;
}

# The scope a known token holds (an expired one too), or undef if it is unknown or holds
# a scope that is not one of the three.
sub token_scope {
    my ($access) = @_;
    my $rec = _token_rec($access) or return undef;
    return _record_scope($rec);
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
#
# SM1662 step 5 (C6): THE SCOPE IS KEPT, AND NEVER WIDENED. The new pair holds the scope the
# old record held (an absent one as mcp). A refresh request may carry a `scope`: the same
# scope as the grant is honoured (and changes nothing); a wider one, a narrower one, or one
# that is not a scope is ( undef, 'invalid_scope' ) and the refresh token is NOT spent. A
# narrower one is refused rather than honoured for that access token alone: honouring it
# needs a second scope on the record (what this access token holds, apart from what the
# grant holds) read by the door, which is more than the narrowing is worth. A record whose
# scope is not one of the three refreshes nothing (invalid_grant: it is no grant).
sub refresh_access {
    my ( $refresh, $asked ) = @_;
    return () unless defined $refresh && length $refresh;
    my $m  = load_store();
    my $rh = _hash($refresh);
    my ( $key, $rec );
    for my $k ( keys %{ $m->{tokens} } ) {
        if ( ( $m->{tokens}{$k}{refresh_hash} // '' ) eq $rh ) { $key = $k; $rec = $m->{tokens}{$k}; last }
    }
    return () unless $rec && ( $rec->{refresh_exp} || 0 ) >= _now();
    my $scope = _record_scope($rec);
    return () unless defined $scope;
    if ( defined $asked && length $asked ) {
        my $want = parse_scope($asked);
        return ( undef, 'invalid_scope' ) unless defined $want && $want eq $scope;
    }
    delete $m->{tokens}{$key};    # rotate
    save_store($m);
    return issue_token( $rec->{partner}, $scope );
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
        # SM1662 step 5: the scope each grant holds, listed once each (an absent one as
        # mcp, one that is not a scope as `unrecognised`), for the manager's list.
        $by{$p}{scopes}{ _record_scope($rec) // 'unrecognised' } = 1;
        for my $k (qw(exp refresh_exp)) {
            $by{$p}{$k} = $rec->{$k} if ( $rec->{$k} || 0 ) > $by{$p}{$k};
        }
    }
    for my $p ( keys %by ) { $by{$p}{scopes} = [ sort keys %{ $by{$p}{scopes} } ] }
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
