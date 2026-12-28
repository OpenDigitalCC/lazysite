#!/usr/bin/perl
# SM1662 step 5, after the security read: THE TOKEN STORE READS BACK WHAT IT WROTE.
#
# One anonymous registration with a client name holding a letter between U+0080 and U+00FF
# (for example `café`) and none above wrote the store as a raw Latin-1 byte, which the
# reader (UTF-8) refuses: every token and client lost, and with the bounded registration
# every later registration a 503. Held here through the real registration endpoint and in
# process: the store is written as UTF-8 so it always reads back, whatever the names hold;
# a name holding a C1 control, U+2028 or U+2029 is refused (it could break a log line in a
# viewer that reads Unicode); a zero-byte oauth.json is an empty store, as it always was,
# while a file with content that will not decode stays a fault.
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
use TestHelper            qw(repo_root site_tempdir run_child);
use Lazysite::Auth::OAuth ();

delete $ENV{LAZYSITE_LOG_LEVEL};
my $root  = repo_root();
my $oauth = "$root/lazysite-oauth.pl";
my $users = "$root/tools/lazysite-users.pl";
my $CB    = 'https://claude.ai/api/mcp/auth_callback';

sub b64url { my $d = encode_base64( $_[0], '' ); $d =~ tr{+/}{-_}; $d =~ s/=+$//; $d }
sub _enc   { my $s = shift; $s =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge; $s }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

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
    $ENV{REMOTE_ADDR}    = $o{addr} // '192.0.2.10';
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

my $CAFE  = "caf\x{e9}";
my $CJK   = "\x{4e2d}\x{6587} client";
my $MIXED = "caf\x{e9} \x{4e2d}\x{6587} \x{1F600}";

sub reg_named {
    my ( $name, $addr ) = @_;
    my $raw = run( $oauth, method => 'POST', qs => 'action=register',
        body => encode_json( { redirect_uris => [$CB], client_name => $name } ), addr => $addr );
    return ( status_of($raw), jbody($raw) );
}

subtest 'names outside ASCII never make the store unreadable (through the endpoint)' => sub {
    my $first = register();
    like( $first, qr/\Alzcid_/, 'a first client is registered' );
    my $cc   = authorize_post( $first, undef );
    my $code = code_of($cc);
    ok( $code, 'a flow is completed: a code' ) or diag $cc;
    my $tok = token_post( $first, $code );
    like( $tok->{access_token}, qr/\Alzat_/, 'the first token is issued' );
    my @ids;
    my $n = 0;
    for my $name ( $CAFE, $CJK, $MIXED ) {
        my ( $st, $b ) = reg_named( $name, '192.0.2.' . ( 50 + ++$n ) );
        is( $st, 201, 'a client named with characters outside ASCII is registered' ) or diag explain $b;
        push @ids, $b->{client_id};
        my $s = eval { decode_json( slurp("$d/lazysite/auth/oauth.json") ) };
        ok( $s && ref $s->{clients} eq 'HASH', 'the store still decodes' ) or diag 'store does not decode';
    }
    my $s = store();
    is( $s->{clients}{ $ids[0] }{client_name}, $CAFE, 'the name reads back as the same characters (U+00E9)' );
    is( $s->{clients}{ $ids[1] }{client_name}, $CJK,   'and one above U+00FF' );
    is( $s->{clients}{ $ids[2] }{client_name}, $MIXED, 'and one mixing both' );
    my ( $partner, $scope ) = Lazysite::Auth::OAuth::validate_token_scope( $tok->{access_token} );
    is( $partner, 'claude.ai', 'the first token still works' );
    my ( $r, $st ) = refresh_post( $tok->{refresh_token} );
    like( $r->{access_token} // '', qr/\Alzat_/, 'the first refresh token still works' ) or diag explain $r;
    my ( $st2, $b2 ) = reg_named( 'after', '192.0.2.99' );
    is( $st2, 201, 'a further registration is 201' ) or diag explain $b2;
    my $consent = run( $oauth, qs => "action=authorize&response_type=code&client_id=$ids[0]&redirect_uri=" . _enc($CB)
            . "&code_challenge=$challenge&code_challenge_method=S256&state=x" );
    like( $consent, qr/caf\xc3\xa9/, 'the consent page names the client with its letter, as UTF-8' );
};

subtest 'save_store and load_store round-trip names (in process)' => sub {
    my $dir = site_tempdir();
    make_path("$dir/lazysite/auth");
    local $Lazysite::Auth::OAuth::LAZYSITE_DIR = "$dir/lazysite";
    my %names = ( a => $CAFE, b => $CJK, c => $MIXED, d => "plain", e => "\x{ff}", f => "\x{80}x" );
    my $m = { clients => { map { ( "lzcid_$_" => { client_name => $names{$_}, redirect_uris => ['https://c.example/cb'] } ) } keys %names },
        codes => {}, tokens => {} };
    ok( Lazysite::Auth::OAuth::save_store($m), 'saved' );
    my $back = Lazysite::Auth::OAuth::load_store();
    is( $back->{clients}{"lzcid_$_"}{client_name}, $names{$_}, "name $_ reads back" ) for sort keys %names;
    my $raw = slurp("$dir/lazysite/auth/oauth.json");
    ok( eval { decode_json($raw); 1 }, 'the file is UTF-8 that decode_json reads' );
# The case that broke: a name with a letter up to U+00FF and none above, alone in the store.
    for my $only ( $CAFE, "\x{ff}", "\x{80}" ) {
        Lazysite::Auth::OAuth::save_store( { clients => { lzcid_z => { client_name => $only, redirect_uris => [] } }, codes => {}, tokens => {} } );
        ok( eval { decode_json( slurp("$dir/lazysite/auth/oauth.json") ); 1 }, 'a store whose names stay below U+0100 still decodes' );
        is( Lazysite::Auth::OAuth::load_store()->{clients}{lzcid_z}{client_name}, $only, 'and its name reads back' );
    }
    Lazysite::Auth::OAuth::save_store($m);
    my ($strict) = Lazysite::Auth::OAuth::_load_store_strict();
    is( $strict && $strict->{clients}{lzcid_a}{client_name}, $CAFE, 'the strict reader reads it too' );
};

subtest 'a name with a C1 control, U+2028 or U+2029 is refused' => sub {
    unlink "$d/lazysite/auth/oauth.json";
    my $n = 0;
    for my $cp ( 0x80, 0x85, 0x9f, 0x2028, 0x2029 ) {
        my $name = "a" . chr($cp) . "b";
        my ( $st, $b ) = reg_named( $name, '192.0.2.' . ( 120 + ++$n ) );
        is( $st, 400, sprintf 'U+%04X refused', $cp );
        is( $b->{error}, 'invalid_client_metadata', 'as invalid_client_metadata' );
    }
    my ( $st, $b ) = reg_named( "caf\x{e9}\x{a0}\x{ff}", '192.0.2.140' );
    is( $st, 201, 'letters and the no-break space outside the C1 range are still accepted' );
};

subtest 'a zero-byte store is an empty store; a file that will not decode is a fault' => sub {
    open my $z, '>', "$d/lazysite/auth/oauth.json" or die $!;
    close $z;
    is( -s "$d/lazysite/auth/oauth.json", 0, 'the file is there and empty' );
    my ( $st, $b ) = reg_named( 'fresh', '192.0.2.150' );
    is( $st, 201, 'registration over an empty file is 201' ) or diag explain $b;
    is( scalar keys %{ store()->{clients} || {} }, 1, 'and the store now holds that client' );
    open my $g, '>', "$d/lazysite/auth/oauth.json" or die $!;
    print {$g} "caf\xe9 not json";
    close $g;
    ( $st, $b ) = reg_named( 'x', '192.0.2.151' );
    is( $st, 503, 'a file with content that will not decode still refuses' );
    is( slurp("$d/lazysite/auth/oauth.json"), "caf\xe9 not json", 'and is not written' );
};

done_testing;
