#!/usr/bin/perl
# SM1662 step 5 (C6): A SCOPE IS ASKED FOR, STORED ON EVERY RECORD OF A GRANT, AND NEVER WIDENED.
#
# The real lazysite-oauth.pl is run as a subprocess (registration, the authorisation
# request, the consent post, the token and refresh requests) against a temporary site with
# the real users tool, and the store lazysite/auth/oauth.json is read as written.
#
# Held here: the scope parameter (absent, empty, each of the three, a list that is the widest
# of its members, anything else is invalid_scope by the route RFC 6749 gives the stage it is
# found at); the consent page says in plain words what the scope allows; the code, token and
# refresh records carry the grant; a refresh keeps the scope, and cannot widen it, and asks
# for the same or nothing (a narrower one is refused as invalid_scope, which is what was
# built); a record with no scope is mcp and one with a scope that is not one of the three is
# no access; validate_token answers only for mcp; the manager's list of grants shows the
# scopes; the metadata lists the three; a scope or a redirect holding a newline and a forged
# log line reaches no log.
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(encode_json decode_json);
use Digest::SHA  qw(sha256 sha256_hex);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root site_tempdir run_child);
use Lazysite::Auth::OAuth ();

delete $ENV{LAZYSITE_LOG_LEVEL};
my $root  = repo_root();
my $oauth = "$root/lazysite-oauth.pl";
my $users = "$root/tools/lazysite-users.pl";
my $CB    = 'https://claude.ai/api/mcp/auth_callback';

sub b64url { my $d = encode_base64( $_[0], '' ); $d =~ tr{+/}{-_}; $d =~ s/=+$//; $d }
sub _enc   { my $s = shift; $s =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge; $s }
sub slurp  { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

my $d = site_tempdir();
make_path( "$d/lazysite/auth", "$d/lazysite/logs" );
{
    open my $oc, '>', "$d/lazysite/lazysite.conf" or die $!;
    print $oc "site_name: T\noauth_enabled: true\nmcp_enabled: true\n";
    close $oc;
}
$Lazysite::Auth::OAuth::LAZYSITE_DIR = "$d/lazysite";

my $LAST_ERR = '';

sub run {
    my ( $script, %o ) = @_;
    local %ENV = %ENV;
    $ENV{DOCUMENT_ROOT}  = $d;
    $ENV{QUERY_STRING}   = $o{qs} // '';
    $ENV{REQUEST_METHOD} = $o{method} || 'GET';
    $ENV{CONTENT_LENGTH} = defined $o{body} ? length $o{body} : 0;
    $ENV{REMOTE_ADDR}    = '192.0.2.10';
    $ENV{HTTP_HOST}      = 'site.example';
    my $r = run_child( [ $^X, $script ], stdin => ( defined $o{body} ? $o{body} : '' ) );
    $LAST_ERR .= $r->{err} // '';
    return $r->{out};
}

sub uapi {
    my ($p) = @_;
    my $r = run_child( [ $^X, $users, '--api', '--docroot', $d ], stdin => encode_json($p) )->{out};
    return decode_json($r);
}

sub jbody { my ($r) = @_; my ($b) = $r =~ /\r?\n\r?\n(.*)/s; return eval { decode_json( $b // '{}' ) } // { _raw => $b } }
sub status_of { my ($r) = @_; my ($s) = $r =~ /^Status:\s*(\d+)/m; return $s }
sub store { my $s = eval { decode_json( slurp("$d/lazysite/auth/oauth.json") ) }; return $s || {} }

uapi( { action => 'add', username => 'claude.ai', password => 'x-long-enough-pw' } );
uapi( { action => 'settings-set', username => 'claude.ai', key => 'ui', value => 'off' } );

my $verifier  = 'verifier-' . ( 'a' x 50 );
my $challenge = b64url( sha256($verifier) );

sub register {
    my $r = jbody( run( $oauth, method => 'POST', qs => 'action=register',
            body => encode_json( { redirect_uris => [$CB], client_name => 'claude.ai' } ) ) );
    return $r->{client_id};
}

# The authorisation request (GET), $scope the text of the parameter already encoded, or undef for none.
sub authorize_get {
    my ( $client, $scope ) = @_;
    my $sp = defined $scope ? "&scope=$scope" : '';
    return run( $oauth, qs => "action=authorize&response_type=code&client_id=$client&redirect_uri=" . _enc($CB)
            . "&code_challenge=$challenge&code_challenge_method=S256&state=xyz$sp" );
}

# The consent post. $scope as above. Returns the whole answer.
sub authorize_post {
    my ( $client, $scope ) = @_;
    my $cc = uapi( { action => 'connect-code', username => 'claude.ai' } )->{code};
    my $sp = defined $scope ? "&scope=$scope" : '';
    return run( $oauth, method => 'POST', qs => 'action=authorize',
        body => "client_id=$client&redirect_uri=" . _enc($CB) . "&code_challenge=$challenge&state=xyz$sp&connect_code=$cc" );
}

sub token_post {
    my ( $client, $code ) = @_;
    return jbody( run( $oauth, method => 'POST', qs => 'action=token',
            body => "grant_type=authorization_code&code=$code&code_verifier=$verifier&redirect_uri=" . _enc($CB) . "&client_id=$client" ) );
}

sub code_of { my ($r) = @_; my ($c) = $r =~ /[?&]code=([^&\s]+)/; return $c }

sub refresh_post {
    my ( $refresh, $scope ) = @_;
    my $sp = defined $scope ? "&scope=$scope" : '';
    my $raw = run( $oauth, method => 'POST', qs => 'action=token', body => "grant_type=refresh_token&refresh_token=$refresh$sp" );
    return ( jbody($raw), status_of($raw) );
}

my $client = register();
like( $client, qr/\Alzcid_/, 'a client is registered' );

# ---- the parameter ---------------------------------------------------------------------------
subtest 'the scope parameter: what is accepted, and what it is granted as' => sub {
    my @ok = (
        [ 'absent',                            undef,                                   'mcp' ],
        [ 'empty',                             '',                                      'mcp' ],
        [ 'mcp',                               'mcp',                                   'mcp' ],
        [ 'public:read',                       _enc('public:read'),                     'public:read' ],
        [ 'public:write',                      _enc('public:write'),                    'public:write' ],
        [ 'read and write: the wider',         'public%3Aread+public%3Awrite',          'public:write' ],
        [ 'write and read: the wider',         'public%3Awrite%20public%3Aread',        'public:write' ],
        [ 'mcp and read: mcp',                 'public%3Aread+mcp',                     'mcp' ],
        [ 'all three: mcp',                    'public%3Aread+public%3Awrite+mcp',      'mcp' ],
        [ 'a member twice',                    'public%3Aread+public%3Aread',           'public:read' ],
    );
    for my $c (@ok) {
        my ( $label, $param, $want ) = @$c;
        my $raw = authorize_get( $client, $param );
        is( status_of($raw), 200, "$label: the consent page is shown" ) or diag $raw;
        like( $raw, qr/name="scope" value="\Q$want\E"/, "$label: and carries the scope $want as it will be granted" );
    }
    my @bad = (
        [ 'a name that is not one',     'admin' ],
        [ 'one good and one not',       'mcp+admin' ],
        [ 'capitalised',                'MCP' ],
        [ 'a prefix',                   'public' ],
        [ 'a colon and nothing',        'public%3A' ],
        [ 'a comma list',               'public%3Aread%2Cpublic%3Awrite' ],
        [ 'a tab between members',      'public%3Aread%09public%3Awrite' ],
        [ 'a newline',                  'mcp%0Aforged' ],
        [ 'a very long value',          ( 'x' x 400 ) ],
        [ 'an almost',                  'mcp%00' ],
    );
    for my $c (@bad) {
        my ( $label, $param ) = @$c;
        my $raw = authorize_get( $client, $param );
        is( status_of($raw), 302, "$label: refused by a redirect to the registered address (RFC 6749 4.1.2.1)" ) or diag $raw;
        my ($loc) = $raw =~ /^Location:\s*(\S+)/m;
        like( $loc // '', qr/\A\Q$CB\E\?error=invalid_scope(?:&|\z)/, "$label: error=invalid_scope" );
        like( $loc // '', qr/[?&]state=xyz\b/, "$label: with the state" );
        unlike( $raw, qr/<form|name="scope"/, "$label: and no consent page" );
    }
    # Not at the stage of a client or redirect that is unknown: that is the error it always was.
    my $raw = run( $oauth, qs => 'action=authorize&response_type=code&client_id=nope&redirect_uri=https://x&scope=admin' );
    is( jbody($raw)->{error}, 'invalid_client', 'an unknown client with a bad scope is still invalid_client (no redirect)' );
    $raw = run( $oauth, qs => "action=authorize&response_type=code&client_id=$client&redirect_uri=" . _enc('https://evil.example/cb') . '&scope=admin' );
    is( jbody($raw)->{error}, 'invalid_redirect_uri', 'an unregistered redirect with a bad scope is still invalid_redirect_uri (no redirect to it)' );
};

subtest 'the consent page says in plain words what the scope allows' => sub {
    my %words = (
        'mcp'          => qr/act as this account.*every tool.*public tools/is,
        'public:write' => qr/only the public tools.*(?:submit|change).*no account/is,
        'public:read'  => qr/only.*public tools that read.*(?:nothing|none).*(?:change|submit).*no account/is,
    );
    for my $s ( sort keys %words ) {
        my $raw = authorize_get( $client, _enc($s) );
        my ($p) = $raw =~ m{<p class="scope">(.*?)</p>}s;
        ok( defined $p, "$s: the scope has its own paragraph" ) or next;
        like( $p, $words{$s}, "$s: in plain words" );
    }
    my $none = authorize_get( $client, undef );
    like( $none, qr{<p class="scope">.*every tool}s, 'with no scope asked it says what mcp allows' );
};

# ---- the grant's records -------------------------------------------------------------------
subtest 'the code, the token and the refresh record carry the granted scope' => sub {
    for my $pair ( [ undef, 'mcp' ], [ 'mcp', 'mcp' ], [ _enc('public:read'), 'public:read' ], [ _enc('public:write'), 'public:write' ],
        [ 'public%3Aread+public%3Awrite', 'public:write' ] ) {
        my ( $param, $want ) = @$pair;
        my $label = $param // 'none';
        my $ar = authorize_post( $client, $param );
        is( status_of($ar), 302, "$label: authorised" ) or diag $ar;
        my $code = code_of($ar);
        my @crec = grep { ( $_->{scope} // '' ) ne '' } values %{ store()->{codes} };
        is( scalar @crec, 1, "$label: the code record carries a scope" );
        is( $crec[0]{scope}, $want, "$label: it is $want" ) if @crec;
        my $t = token_post( $client, $code );
        like( $t->{access_token}, qr/\Alzat_/, "$label: a token is issued" ) or diag explain $t;
        is( $t->{scope}, $want, "$label: the token answer states the granted scope" );
        my $rec = store()->{tokens}{ sha256_hex( $t->{access_token} ) };
        is( $rec->{scope}, $want, "$label: and the token record (which the refresh token belongs to) carries it" );
        is( Lazysite::Auth::OAuth::validate_token( $t->{access_token} ), ( $want eq 'mcp' ? 'claude.ai' : undef ),
            "$label: validate_token answers for mcp and for no other scope" );
        my ( $p, $s ) = Lazysite::Auth::OAuth::validate_token_scope( $t->{access_token} );
        is_deeply( [ $p, $s ], [ 'claude.ai', $want ], "$label: validate_token_scope names the partner and the scope" );
        is( Lazysite::Auth::OAuth::token_scope( $t->{access_token} ), $want, "$label: token_scope says the scope" );
    }
};

subtest 'the audit line of a connect says a scope that is not mcp; the line of mcp is as it was' => sub {
    my $audit = slurp("$d/lazysite/logs/audit.log");
    like( $audit, qr/\| claude\.ai \| connect \| oauth \| 192\.0\.2\.10 \| ok \| mcp\n/, 'a connect for mcp is the line it was' );
    like( $audit, qr/\| claude\.ai \| connect \| oauth \| 192\.0\.2\.10 \| ok \| mcp \| scope public:read\n/, 'a connect for a public scope names it' );
};

# ---- refresh -------------------------------------------------------------------------------
subtest 'a refresh keeps the scope and cannot widen it' => sub {
    for my $scope (qw(public:read public:write mcp)) {
        my $ar   = authorize_post( $client, _enc($scope) );
        my $t    = token_post( $client, code_of($ar) );
        my $wide = $scope eq 'mcp' ? undef : 'mcp';

        # No scope: kept.
        my ( $t2, $st ) = refresh_post( $t->{refresh_token} );
        is( $st, 200, "$scope: a refresh with no scope succeeds" ) or diag explain $t2;
        is( $t2->{scope}, $scope, "$scope: and keeps the scope" );
        is( store()->{tokens}{ sha256_hex( $t2->{access_token} ) }{scope}, $scope, "$scope: on the new record too" );
        my @gone = Lazysite::Auth::OAuth::validate_token_scope( $t->{access_token} );
        is( scalar @gone, 0, "$scope: the old access token is gone" );

        # The same scope asked: honoured.
        ( my $t3, $st ) = refresh_post( $t2->{refresh_token}, _enc($scope) );
        is( $st, 200, "$scope: the same scope asked is honoured" ) or diag explain $t3;
        is( $t3->{scope}, $scope, "$scope: and states it" );
        my $rt = $t3->{refresh_token};

        # Wider: refused, and the refresh token is not spent.
        if ( defined $wide ) {
            my ( $e, $es ) = refresh_post( $rt, _enc($wide) );
            is( $es, 400, "$scope: asking for $wide on a refresh: 400" );
            is( $e->{error}, 'invalid_scope', "$scope: invalid_scope" );
            is( $e->{access_token}, undef, "$scope: and no token" );
            ( $e, $es ) = refresh_post( $rt, 'public%3Aread+public%3Awrite+mcp' );
            is( $e->{error}, 'invalid_scope', "$scope: a list that holds a wider member is invalid_scope" ) if $scope ne 'mcp';
        }
        my ( $e, $es ) = refresh_post( $rt, 'bogus' );
        is( $e->{error}, 'invalid_scope', "$scope: an unknown scope on a refresh is invalid_scope" );
        is( $es, 400, '400' );
        ( $e, $es ) = refresh_post( $rt, 'mcp%0Aforged' );
        is( $e->{error}, 'invalid_scope', "$scope: and one with a newline" );

        # Narrower: refused (the refreshed pair would have to be narrower for good).
        my $less = $scope eq 'mcp' ? 'public:write' : $scope eq 'public:write' ? 'public:read' : undef;
        if ( defined $less ) {
            ( $e, $es ) = refresh_post( $rt, _enc($less) );
            is( $e->{error}, 'invalid_scope', "$scope: a narrower scope than the grant is refused as invalid_scope" );
        }

        # And the refresh token survived every refusal.
        my ( $t4, $s4 ) = refresh_post($rt);
        is( $s4, 200, "$scope: the refresh token was not spent by the refusals" ) or diag explain $t4;
        is( $t4->{scope}, $scope, "$scope: still the scope of the grant" );
    }
};

# ---- the store, written by hand ------------------------------------------------------------
subtest 'a record with no scope is mcp, one with a scope that is not one is nothing' => sub {
    my ( $access, $refresh ) = Lazysite::Auth::OAuth::issue_token( 'claude.ai', 'public:read' );
    my $set = sub {
        my ( $how, $val ) = @_;
        my $m = Lazysite::Auth::OAuth::load_store();
        my $r = $m->{tokens}{ sha256_hex($access) };
        if    ( $how eq 'delete' ) { delete $r->{scope} }
        elsif ( $how eq 'null' )   { $r->{scope} = undef }
        else                       { $r->{scope} = $val }
        Lazysite::Auth::OAuth::save_store($m);
    };
    $set->('delete');
    is( Lazysite::Auth::OAuth::validate_token($access), 'claude.ai', 'no scope: validate_token answers' );
    is( Lazysite::Auth::OAuth::token_scope($access),    'mcp',       'no scope: mcp' );
    my ( $t, $st ) = refresh_post($refresh);
    is( $st, 200, 'no scope: a refresh succeeds' ) or diag explain $t;
    is( $t->{scope}, 'mcp', 'and the new pair says mcp' );
    for my $bad ( [ 'bogus' ], [ 'MCP' ], [ 'mcp public:read' ], [''], [ undef, 'null' ] ) {
        my ( $v, $how ) = @$bad;
        ( $access, $refresh ) = Lazysite::Auth::OAuth::issue_token( 'claude.ai', 'mcp' );
        $set->( $how // 'set', $v );
        my $l = defined $v ? $v : 'null';
        is( Lazysite::Auth::OAuth::validate_token($access), undef, "scope '$l': validate_token is nothing" );
        is_deeply( [ Lazysite::Auth::OAuth::validate_token_scope($access) ], [], "scope '$l': validate_token_scope is nothing" );
        is( Lazysite::Auth::OAuth::token_scope($access), undef, "scope '$l': token_scope is nothing" );
        ( $t, $st ) = refresh_post($refresh);
        is( $st, 400, "scope '$l': its refresh token is refused" );
        is( $t->{error}, 'invalid_grant', "scope '$l': as invalid_grant" );
    }

    # A code, as a record.
    my $cl = register();
    my $ar = authorize_post( $cl, undef );
    my $m  = Lazysite::Auth::OAuth::load_store();
    my ($ck) = grep { $m->{codes}{$_}{client_id} eq $cl } keys %{ $m->{codes} };
    delete $m->{codes}{$ck}{scope};
    Lazysite::Auth::OAuth::save_store($m);
    my $tt = token_post( $cl, code_of($ar) );
    is( $tt->{scope}, 'mcp', 'a code with no scope redeems as mcp' ) or diag explain $tt;
    $ar = authorize_post( $cl, undef );
    $m  = Lazysite::Auth::OAuth::load_store();
    ($ck) = grep { $m->{codes}{$_}{client_id} eq $cl && !exists $tt->{x} } keys %{ $m->{codes} };
    $m->{codes}{$ck}{scope} = 'bogus';
    Lazysite::Auth::OAuth::save_store($m);
    $tt = token_post( $cl, code_of($ar) );
    is( $tt->{error}, 'invalid_grant', 'a code with a scope that is not one is invalid_grant' ) or diag explain $tt;
};

# ---- the manager's list --------------------------------------------------------------------
subtest 'the list of grants shows each grant\'s scope' => sub {
    my $m = Lazysite::Auth::OAuth::load_store();
    $m->{tokens} = {};
    Lazysite::Auth::OAuth::save_store($m);
    Lazysite::Auth::OAuth::issue_token( 'claude.ai', 'public:read' );
    Lazysite::Auth::OAuth::issue_token( 'claude.ai', 'mcp' );
    my ($old) = Lazysite::Auth::OAuth::issue_token( 'claude.ai', 'mcp' );
    $m = Lazysite::Auth::OAuth::load_store();
    delete $m->{tokens}{ sha256_hex($old) }{scope};
    Lazysite::Auth::OAuth::save_store($m);
    my $g = Lazysite::Auth::OAuth::partner_grants()->{'claude.ai'};
    is( $g->{grants}, 3, 'three grants' );
    is_deeply( $g->{scopes}, [ 'mcp', 'public:read' ], 'whose scopes are listed once each, an absent one as mcp' );
    my $k = uapi( { action => 'keys-list' } );
    my ($row) = grep { $_->{user} eq 'claude.ai' } @{ $k->{keys} || [] };
    ok( $row, 'the account is listed on the keys page' ) or diag explain $k;
    is_deeply( $row->{oauth_scopes}, [ 'mcp', 'public:read' ], 'with its scopes' ) if $row;
};

subtest 'the metadata lists the three scopes and changes nothing else' => sub {
    my $as = slurp("$root/starter/.well-known/oauth-authorization-server.md");
    like( $as, qr/"scopes_supported":\s*\["mcp",\s*"public:read",\s*"public:write"\]/, 'the authorisation server lists the three' );
    ( my $rest = $as ) =~ s/"scopes_supported":[^\n]*\n//;
    like( $rest, qr/"code_challenge_methods_supported":\s*\["S256"\]/, 'and PKCE is as it was' );
    my $pr = slurp("$root/starter/.well-known/oauth-protected-resource.md");
    like( $pr, qr/"scopes_supported":\s*\["mcp",\s*"public:read",\s*"public:write"\]/, 'the protected resource lists them too' );
};

# ---- a forged line ---------------------------------------------------------------------------
subtest 'a scope or a redirect holding a newline and a forged log line reaches no log' => sub {
    my $forged = "[2026-12-28 03:00:00] [ERROR] [lazysite] [oauth] FORGEDLINE";
    $LAST_ERR = '';
    my $raw = authorize_get( $client, _enc("mcp\n$forged") );
    is( status_of($raw), 302, 'the scope is refused' );
    unlike( $raw, qr/FORGEDLINE/, 'and not echoed in the answer' );
    $raw = authorize_post( $client, _enc("mcp\n$forged") );
    is( status_of($raw), 302, 'the consent post with it is refused' );
    my ($rt) = refresh_post( 'lzrt_nonsuch', _enc("mcp\n$forged") );
    $raw = run( $oauth, method => 'POST', qs => 'action=register',
        body => encode_json( { redirect_uris => ["https://x.example/cb\n$forged"], client_name => "n\n$forged" } ) );
    is( status_of($raw), 400, 'a redirect holding a newline is refused' );
    $raw = run( $oauth, method => 'POST', qs => 'action=register',
        body => encode_json( { redirect_uris => [$CB], client_name => "n\n$forged" } ) );
    is( status_of($raw), 400, 'and a client name holding one' );
    unlike( $LAST_ERR, qr/FORGEDLINE/, 'the error log has none of it' );
    my $audit = slurp("$d/lazysite/logs/audit.log");
    unlike( $audit, qr/FORGEDLINE/, 'nor the audit log' );
    unlike( slurp("$d/lazysite/auth/oauth.json"), qr/FORGEDLINE/, 'nor the store' );
};

done_testing();
