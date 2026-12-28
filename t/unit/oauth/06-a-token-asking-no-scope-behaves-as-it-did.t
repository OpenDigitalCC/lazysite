#!/usr/bin/perl
# SM1662 step 5 (C6): A TOKEN ISSUED BEFORE SCOPES, AND A REQUEST THAT ASKS FOR NO SCOPE,
# BEHAVE EXACTLY AS THEY DID.
#
# This file was written, and its golden answers captured, BEFORE any code of step 5
# (its first commit). Every answer of the flow is held WHOLE, with only the values
# that are random or are the clock replaced by a name: registration, the consent page,
# the authorisation redirect, the token answer, the refresh answer, the two metadata
# documents (less the list of scopes they gain), and the door's answers to a token the
# flow issued. The flow is run twice, once with no `scope` parameter and once with
# `scope=mcp`, and the two must be identical to each other and to the golden.
#
# The golden file is t/fixtures/oauth-scope/before-scopes.json. Its one deliberate
# change after step 5 is the consent page, which says in plain words what the scope
# allows and carries the scope as a hidden field; the commit that changes it says so.
# A store written by the code before step 5 (t/fixtures/oauth-scope/store-before-scopes.json,
# made with that code's own save_store) must keep working: its access token reaches the
# door, its refresh token mints a new pair that does too.
#
# To regenerate the golden: OAUTH_BEFORE_SCOPES_WRITE=<path> prove -l this file.
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use File::Copy   qw(copy);
use JSON::PP     qw(encode_json decode_json);
use Digest::SHA  qw(sha256);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root site_tempdir grant_caps run_child);

my $root   = repo_root();
my $oauth  = "$root/lazysite-oauth.pl";
my $users  = "$root/tools/lazysite-users.pl";
my $mcp    = "$root/lazysite-mcp.pl";
my $gold   = "$root/t/fixtures/oauth-scope/before-scopes.json";
my $oldstr = "$root/t/fixtures/oauth-scope/store-before-scopes.json";
my $CB     = 'https://claude.ai/api/mcp/auth_callback';

sub b64url { my $d = encode_base64( $_[0], '' ); $d =~ tr{+/}{-_}; $d =~ s/=+$//; $d }
sub _enc   { my $s = shift; $s =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge; $s }
sub slurp { my ($p) = @_; open my $fh, '<', $p or die "$p: $!"; local $/; my $t = <$fh>; close $fh; return $t }

my $d = site_tempdir();
make_path( "$d/lazysite/auth", "$d/lazysite/logs" );
{
    open my $oc, '>', "$d/lazysite/lazysite.conf" or die $!;
    print $oc "site_name: T\noauth_enabled: true\nmcp_enabled: true\n";
    close $oc;
}

sub run {
    my ( $script, %o ) = @_;
    local %ENV = %ENV;
    $ENV{DOCUMENT_ROOT}  = $d;
    $ENV{QUERY_STRING}   = $o{qs} // '';
    $ENV{REQUEST_METHOD} = $o{method} || 'GET';
    $ENV{CONTENT_LENGTH} = defined $o{body} ? length $o{body} : 0;
    $ENV{REMOTE_ADDR}    = '192.0.2.10';
    $ENV{HTTP_HOST}      = 'site.example';
    delete $ENV{HTTP_AUTHORIZATION};
    $ENV{HTTP_AUTHORIZATION} = $o{auth} if defined $o{auth};
    return run_child( [ $^X, $script ], stdin => ( defined $o{body} ? $o{body} : '' ), stderr => 'inherit' )->{out};
}

sub uapi {
    my ($p) = @_;
    my $r = run_child( [ $^X, $users, '--api', '--docroot', $d ], stdin => encode_json($p), stderr => 'inherit' )->{out};
    return decode_json($r);
}

# A whole CGI answer as { status, headers (less the ones that are the clock), body }. A body
# that is JSON is compared as a structure (key order is not an answer), with the random
# values and the clock named.
sub _scrub {
    my ( $v, $sub ) = @_;
    if ( ref $v eq 'HASH' ) {
        for my $k ( keys %$v ) {
            if ( $k =~ /\A(?:client_id_issued_at|expires_at|exp|mtime)\z/ && !ref $v->{$k} ) { $v->{$k} = 'TIME'; next }
            if ( $k eq 'text' && !ref $v->{$k} && ( $v->{$k} // '' ) =~ /\A\{/ ) {
                my $in = eval { decode_json( $v->{$k} ) };
                if ( ref $in ) { $v->{$k} = _scrub( $in, $sub ); next }
            }
            if ( $k eq 'id' && !ref $v->{$k} && ( $v->{$k} // '' ) =~ /\A\d+\z/ ) { $v->{$k} = 'N'; next }
            _scrub( $v->{$k}, $sub );
            $v->{$k} = _name( $v->{$k}, $sub ) unless ref $v->{$k};
        }
    }
    elsif ( ref $v eq 'ARRAY' ) {
        for my $i ( 0 .. $#$v ) { _scrub( $v->[$i], $sub ); $v->[$i] = _name( $v->[$i], $sub ) unless ref $v->[$i] }
    }
    return $v;
}

sub _name {
    my ( $s, $sub ) = @_;
    return $s unless defined $s && !ref $s;
    for my $k ( sort keys %$sub ) { my $x = $sub->{$k}; $s =~ s/\Q$x\E/$k/g if defined $x && length $x }
    return $s;
}

sub whole {
    my ( $raw,  %sub )  = @_;
    my ( $head, $body ) = $raw =~ /\A(.*?)\r?\n\r?\n(.*)\z/s;
    $head //= $raw;
    $body //= '';
    my ($status) = $head =~ /^Status:\s*(\d+)/m;
    my @h = map { _name( $_, \%sub ) } grep { !/^Status:/ && !/^Server-Timing:/ } split /\r?\n/, $head;
    my $j = $body =~ /\A\s*[\{\[]/ ? eval { decode_json($body) } : undef;
    if ( ref $j ) {
        _scrub( $j, \%sub );
        $body = $j;
    }
    else {
        $body = _name( $body, \%sub );
    }
    return { status => $status, headers => \@h, body => $body };
}

uapi( { action => 'add', username => 'claude.ai', password => 'x-long-enough-pw' } );
uapi( { action => 'settings-set', username => 'claude.ai', key => 'ui', value => 'off' } );
grant_caps( $d, 'claude.ai', 'mcp', 'manage_content' );

my $rpc = 0;
sub door {
    my ( $access, $method, $params ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => ++$rpc, method => $method, params => $params // {} } );
    return run( $mcp, method => 'POST', body => $body, auth => "Bearer $access" );
}

# The flow, once. $scope is undef (ask for none), or the text of the scope parameter.
sub flow {
    my ($scope) = @_;
    my %got;
    my $sp  = defined $scope ? "&scope=$scope" : '';
    my $raw = run( $oauth, method => 'POST', qs => 'action=register',
        body => encode_json( { redirect_uris => [$CB], client_name => 'claude.ai' } ) );
    my ($jb) = $raw =~ /\r?\n\r?\n(.*)/s;
    my $client = decode_json($jb)->{client_id};
    $got{register} = whole( $raw, CLIENTID => $client );

    my $verifier  = 'verifier-' . ( 'a' x 50 );
    my $challenge = b64url( sha256($verifier) );
    my $q = "action=authorize&response_type=code&client_id=$client&redirect_uri=" . _enc($CB)
        . "&code_challenge=$challenge&code_challenge_method=S256&state=xyz$sp";
    $got{consent} = whole( run( $oauth, qs => $q ), CLIENTID => $client, CHALLENGE => $challenge );

    my $cc = uapi( { action => 'connect-code', username => 'claude.ai' } )->{code};
    my $form = "client_id=$client&redirect_uri=" . _enc($CB) . "&code_challenge=$challenge&state=xyz$sp&connect_code=$cc";
    my $ar     = run( $oauth, method => 'POST', qs => 'action=authorize', body => $form );
    my ($code) = $ar =~ /[?&]code=([^&\s]+)/;
    $got{authorize} = whole( $ar, CLIENTID => $client, CODE => $code );

    my $tr = run( $oauth, method => 'POST', qs => 'action=token',
        body => "grant_type=authorization_code&code=$code&code_verifier=$verifier&redirect_uri=" . _enc($CB) . "&client_id=$client" );
    ($jb) = $tr =~ /\r?\n\r?\n(.*)/s;
    my $t = decode_json($jb);
    $got{token} = whole( $tr, ACCESS => $t->{access_token}, REFRESH => $t->{refresh_token} );

    my $rr = run( $oauth, method => 'POST', qs => 'action=token',
        body => "grant_type=refresh_token&refresh_token=$t->{refresh_token}&client_id=$client" );
    ($jb) = $rr =~ /\r?\n\r?\n(.*)/s;
    my $t2 = decode_json($jb);
    $got{refresh} = whole( $rr, ACCESS2 => $t2->{access_token}, REFRESH2 => $t2->{refresh_token} );

    $got{door_whoami} = whole( door( $t2->{access_token}, 'tools/call', { name => 'whoami', arguments => {} } ) );
    $got{door_list} = whole( door( $t2->{access_token}, 'tools/list' ) );
    $got{door_list_dir} = whole( door( $t2->{access_token}, 'tools/call', { name => 'list_files', arguments => { path => '/' } } ) );
    $got{door_nosuch} = whole( door( $t2->{access_token}, 'tools/call', { name => 'no_such_tool', arguments => {} } ) );
    $got{door_denied} = whole( door( $t2->{access_token}, 'tools/call', { name => 'set_nav', arguments => {} } ) );
    $got{door_old_token} = whole( door( $t->{access_token}, 'tools/call', { name => 'whoami', arguments => {} } ) ); # rotated away
    return \%got;
}

sub metadata {
    my %m;
    for my $n (qw(oauth-authorization-server oauth-protected-resource)) {
        my $t = slurp("$root/starter/.well-known/$n.md");
        $t =~ s/^[ \t]*"scopes_supported":[^\n]*\n//m;    # the list of scopes the metadata gained (step 5), left out
        $m{$n} = $t;
    }
    return \%m;
}

my $none = flow(undef);
my $mcp1 = flow('mcp');
$none->{metadata} = $mcp1->{metadata} = metadata();

if ( my $w = $ENV{OAUTH_BEFORE_SCOPES_WRITE} ) {
    open my $o, '>', $w or die "$w: $!";
    print {$o} JSON::PP->new->canonical->pretty->encode($none);
    close $o;
}

is_deeply( $mcp1, $none, 'the whole flow with scope=mcp is the flow with no scope' );

my $golden = decode_json( slurp($gold) );
for my $k ( sort keys %$golden ) {
    is_deeply( $none->{$k}, $golden->{$k}, "the answer '$k' is as it was before step 5" );
}
is_deeply( [ sort keys %$none ], [ sort keys %$golden ], 'and no answer was added or dropped' );
is( $none->{door_whoami}{status}, 200, 'the door took the token (a real run, not an empty golden)' );
is( $none->{door_whoami}{body}{result}{structuredContent}{user}, 'claude.ai', 'and named the partner' );
ok( $none->{door_list_dir}{body}{result}{structuredContent}{ok}, 'a tool call over the token ran' );

# ---- a store written by the code before step 5 -----------------------------------------------
subtest 'a store written before step 5 works unchanged' => sub {
    my $access  = 'lzat_' . ( '0123456789abcdef' x 4 );
    my $refresh = 'lzrt_' . ( 'fedcba9876543210' x 4 );
    copy( $oldstr, "$d/lazysite/auth/oauth.json" ) or die "copy: $!";
    chmod 0660, "$d/lazysite/auth/oauth.json";
    my $w = whole( door( $access, 'tools/call', { name => 'whoami', arguments => {} } ) );
    is( $w->{status}, 200, 'the old access token is accepted by the door' );
    is( $w->{body}{result}{structuredContent}{user}, 'claude.ai', 'as the partner' );
    my $l = whole( door( $access, 'tools/list' ) );
    ok( ( grep { $_->{name} eq 'list_files' } @{ $l->{body}{result}{tools} } ), 'and lists the account tools, as an mcp token does' );
    my $rr = run( $oauth, method => 'POST', qs => 'action=token',
        body => "grant_type=refresh_token&refresh_token=$refresh&client_id=lzcid_00000000000000000000000000000001" );
    like( $rr, qr/Status:\s*200/, 'its refresh token is accepted' );
    my ($jb) = $rr =~ /\r?\n\r?\n(.*)/s;
    my $t = decode_json($jb);
    is( $t->{scope}, 'mcp', 'the new pair says mcp' );
    my $w2 = whole( door( $t->{access_token}, 'tools/call', { name => 'whoami', arguments => {} } ) );
    is( $w2->{status}, 200, 'and the new access token reaches the door' );
    is( $w2->{body}{result}{structuredContent}{user}, 'claude.ai', 'as the same partner' );
};

done_testing();
