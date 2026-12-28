#!/usr/bin/perl
# SM1662 step 5 (C7): DYNAMIC CLIENT REGISTRATION IS BOUNDED.
#
# The real lazysite-oauth.pl is run as a subprocess for the answers a connector sees
# (status and body), and Lazysite::Auth::OAuth is called in this process for what needs
# the clock moved (an hour, a week) or a store written by hand.
#
# Held: the shapes of a redirect address that are accepted (https with a host; http on
# 127.0.0.1, [::1] or localhost) and each shape that is refused (RFC 7591
# invalid_redirect_uri), the bounds on the number of addresses and on the client name
# (invalid_client_metadata); the count of registrations from one address in an hour (429)
# and the total of clients (503), each a setting in lazysite.conf with a default and a
# hard maximum, a value out of range taking the default; a count that cannot be read
# refuses and does not touch the store; the total is not a lock-out (a client that never
# completed an authorisation and is older than the age is pruned first, one that has, or
# one the store cannot tell, never is); the audit line of a registration as it was, and one
# line an hour for an address for a refusal, with no text the client sent.
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path);
use JSON::PP    qw(encode_json decode_json);
use Digest::SHA qw(sha256 sha256_hex);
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
sub spit   { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

my $d = site_tempdir();
make_path( "$d/lazysite/auth", "$d/lazysite/logs" );
$Lazysite::Auth::OAuth::LAZYSITE_DIR = "$d/lazysite";
my $conf_base = "site_name: T\noauth_enabled: true\nmcp_enabled: true\n";

sub set_conf {
    my (%kv) = @_;
    spit( "$d/lazysite/lazysite.conf", $conf_base . join( '', map { "$_: $kv{$_}\n" } sort keys %kv ) );
    return;
}
set_conf();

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

sub jbody { my ($r) = @_; my ($b) = $r =~ /\r?\n\r?\n(.*)/s; return eval { decode_json( $b // '{}' ) } // { _raw => $b } }
sub status_of { my ($r) = @_; my ($s) = $r =~ /^Status:\s*(\d+)/m; return $s }
sub store { my $s = eval { decode_json( slurp("$d/lazysite/auth/oauth.json") ) }; return $s || {} }
sub nclients { return scalar keys %{ store()->{clients} || {} } }
sub audit { return grep { /\| oauth-register \|/ } split /\n/, slurp("$d/lazysite/logs/audit.log") }

# One registration through the program: ( status, body, raw ).
sub reg {
    my ( $uris, $name, %o ) = @_;
    my %body = ( redirect_uris => $uris );
    $body{client_name} = $name if defined $name;
    my $raw = run( $oauth, method => 'POST', qs => 'action=register', body => ( $o{raw} // encode_json( \%body ) ), addr => $o{addr} );
    return ( status_of($raw), jbody($raw), $raw );
}

# n clients in the store, with the given extra fields; aged by $age seconds.
sub fill {
    my ( $n, %o ) = @_;
    my $m   = Lazysite::Auth::OAuth::load_store();
    my $now = time;
    for my $i ( 1 .. $n ) {
        my $id = sprintf 'lzcid_%s%05d', $o{prefix} // 'fill', $i;
        $m->{clients}{$id} = {
            redirect_uris => ['https://c.example/cb'], client_name => 'f', created => $now - ( $o{age} // 0 ),
            ( $o{extra} ? %{ $o{extra} } : () ),
        };
    }
    Lazysite::Auth::OAuth::save_store($m);
    return;
}

sub reset_store {
    unlink "$d/lazysite/auth/oauth.json", "$d/lazysite/logs/audit.log", "$d/lazysite/logs/public-calls-logged.tsv";
    $LAST_ERR = '';
    return;
}

# ---- the shape of a redirect address ---------------------------------------------------------
subtest 'a redirect address that is https, or http on a loopback host, is accepted' => sub {
    set_conf();
    my $n = 100;
    for my $u (
        'https://claude.ai/api/mcp/auth_callback', 'https://chatgpt.com/connector_platform_oauth_redirect',
        'https://c.example:8443/cb?x=1', 'https://localhost/cb', 'http://127.0.0.1:33418/cb', 'http://localhost:3000/callback',
        'http://localhost', 'http://[::1]:8080/cb', 'http://127.0.0.1/', 'https://sub.domain.example/a/b/c'
    ) {
        my ( $st, $b ) = reg( [$u], 'client', addr => '192.0.2.' . ++$n );
        is( $st, 201, "$u: registered" ) or diag explain $b;
        is_deeply( $b->{redirect_uris}, [$u], 'and echoed' ) if $st == 201;
    }
    my ( $st, $b ) = reg( [ 'https://a.example/cb', 'http://localhost:1/cb' ], 'two', addr => '192.0.2.201' );
    is( $st, 201, 'two addresses' );
    ( $st, $b ) = reg( ['https://a.example/cb'], undef, addr => '192.0.2.202' );
    is( $st, 201, 'no client name' );
};

subtest 'every other shape is invalid_redirect_uri, and nothing is stored' => sub {
    reset_store();
    set_conf();
    my $before = nclients();
    my @bad = (
        'http://example.com/cb', 'http://claude.ai/cb', 'ftp://x.example/cb', 'cursor://anysphere.cursor-retrieval/oauth/callback',
        'vscode://x/cb', 'javascript:alert(1)', 'data:text/html,x', 'file:///etc/passwd', 'com.example.app:/cb', '/relative/path', 'claude.ai/cb', '',
        'https://', 'https:///cb', 'https://user@host.example/cb', 'https://user:pw@host.example/cb', 'https://host.example/cb#frag',
        'https://host.example/cb#', "https://host.example/ cb", "https://host.example/cb\n", "https://host.example/cb\r\nX: y",
        "https://host.example/cb\x00", "https://host.example/\x7fcb", 'https://ho st.example/cb', 'https://host.example:99999/cb',
        'https://host.example:0x50/cb', 'https://host.example:/cb', 'http://127.0.0.2/cb', 'http://localhost.evil.example/cb',
        'http://127.0.0.1.evil.example/cb', 'http://[::2]/cb', 'http://0.0.0.0/cb', 'http://[::1/cb', 'http://localhost@evil.example/cb',
        'http://evil.example@localhost/cb', 'https://' . ( 'a' x 600 ) . '.example/cb', 'https://host.example/' . ( 'p' x 600 ),
    );
    for my $u (@bad) {
        my ( $st, $b ) = reg( [$u], 'c' );
        ( my $show = $u ) =~ s/([^\x20-\x7e])/sprintf '\x%02x', ord $1/ge;
        $show = substr( $show, 0, 60 );
        is( $st, 400, "'$show': refused" );
        is( $b->{error}, 'invalid_redirect_uri', 'as invalid_redirect_uri' );
    }
    my ( $st, $b ) = reg( [ 'https://ok.example/cb', 'http://evil.example/cb' ], 'c' );
    is( $b->{error}, 'invalid_redirect_uri', 'one bad address in a list refuses the whole registration' );
    ( $st, $b ) = reg( [ ('https://a.example/cb') x 6 ], 'c' );
    is( $st, 400, 'more than five addresses: refused' );
    is( $b->{error}, 'invalid_redirect_uri', 'as invalid_redirect_uri' );
    ( $st, $b ) = reg( [ map {"https://a$_.example/cb"} 1 .. 5 ], 'c' );
    is( $st, 201, 'five are accepted' );
    $before++;
    for my $v ( 5, {}, [], undef ) {
        ( $st, $b ) = reg( [$v], 'c' );
        is( $st, 400, 'an address that is not text: refused' );
        is( $b->{error}, 'invalid_redirect_uri', 'as invalid_redirect_uri' );
    }
    ( $st, $b ) = reg( [], 'c' );
    is( $b->{error}, 'invalid_redirect_uri', 'no address: as it was' );
    ( $st, $b ) = reg( undef, 'c', raw => encode_json( { redirect_uris => 'https://a.example/cb' } ) );
    is( $b->{error}, 'invalid_redirect_uri', 'an address that is not a list: as it was' );
    ( $st, $b ) = reg( undef, 'c', raw => 'not json' );
    is( $b->{error}, 'invalid_redirect_uri', 'a body that is not JSON: as it was' );
    is( nclients(), $before, 'and no refused registration stored a client' );
};

subtest 'a client name is bounded and holds no control character' => sub {
    set_conf();
    for my $n ( 'x' x 101, "bad\nname", "bad\x00name", "bad\x1bname", "bad\x7fname", "tab\tname" ) {
        my ( $st, $b ) = reg( ['https://a.example/cb'], $n );
        is( $st, 400, 'name refused' );
        is( $b->{error}, 'invalid_client_metadata', 'as invalid_client_metadata' );
    }
    my ( $st, $b ) = reg( ['https://a.example/cb'], { a => 1 } );
    is( $b->{error}, 'invalid_client_metadata', 'a name that is not text: invalid_client_metadata' );
    ( $st, $b ) = reg( ['https://a.example/cb'], 'x' x 100 );
    is( $st, 201, 'a hundred characters is accepted' );
    ( $st, $b ) = reg( ['https://a.example/cb'], "Claude \x{e9}t\x{e9}" );
    is( $st, 201, 'a name with letters outside ASCII is accepted' ) or diag explain $b;
    ( $st, $b ) = reg( undef, 'c', raw => encode_json( { redirect_uris => ['https://a.example/cb'], client_name => 'x', pad => 'p' x 20000 } ) );
    is( $st, 400, 'a body past 16 KiB is refused' );
    is( $b->{error}, 'invalid_client_metadata', 'as invalid_client_metadata' );
};

# ---- the count from one address -------------------------------------------------------------
subtest 'registrations from one address in an hour are bounded: 429, a fixed body' => sub {
    reset_store();
    set_conf( oauth_register_per_address_hour => 3 );
    for my $n ( 1 .. 3 ) {
        my ($st) = reg( ['https://a.example/cb'], "c$n", addr => '192.0.2.50' );
        is( $st, 201, "registration $n from the address" );
    }
    my ( $st, $b, $raw ) = reg( ['https://a.example/cb'], 'SECRETNAME', addr => '192.0.2.50' );
    is( $st, 429, 'the fourth: 429' );
    is_deeply( $b, { error => 'temporarily_unavailable', error_description => 'Too many registrations from this address. Try again later.' },
        'a fixed OAuth error body' );
    unlike( $raw, qr/SECRETNAME/, 'which holds nothing the client sent' );
    is( nclients(), 3, 'and stored nothing' );
    ($st) = reg( ['https://a.example/cb'], 'c', addr => '192.0.2.51' );
    is( $st, 201, 'another address is its own count' );
    ($st) = reg( ['https://a.example/cb'], 'c', addr => '2001:db8:1:2::1' );
    is( $st, 201, 'an IPv6 address' );
    ($st) = reg( ['https://a.example/cb'], 'c', addr => '2001:db8:1:2::2' );
    ($st) = reg( ['https://a.example/cb'], 'c', addr => '2001:db8:1:2:ffff::3' );
    ($st) = reg( ['https://a.example/cb'], 'c', addr => '2001:db8:1:2:0:0:0:4' );
    is( $st, 429, 'the fourth of one /64 is refused: a whole /64 is one visitor' );
    ($st) = reg( ['https://a.example/cb'], 'c', addr => '2001:db8:1:3::1' );
    is( $st, 201, 'and the next /64 is another' );
};

subtest 'the hour moves, and the count with it' => sub {
    reset_store();
    set_conf( oauth_register_per_address_hour => 2 );
    my $t0 = 1_800_000_000;
    for my $n ( 1 .. 2 ) {
        my $id = Lazysite::Auth::OAuth::register_client( ['https://a.example/cb'], 'c', '192.0.2.60', now => $t0 + $n );
        like( $id, qr/\Alzcid_/, "registration $n" );
    }
    my ( $id, $r ) = Lazysite::Auth::OAuth::register_client( ['https://a.example/cb'], 'c', '192.0.2.60', now => $t0 + 3 );
    is( $id, undef, 'the third is refused' );
    is( $r->{status}, 429, 'with 429' );
    ( $id, $r ) = Lazysite::Auth::OAuth::register_client( ['https://a.example/cb'], 'c', '192.0.2.60', now => $t0 + 3500 );
    is( $id, undef, '3500 seconds on, still refused' );
    ( $id, $r ) = Lazysite::Auth::OAuth::register_client( ['https://a.example/cb'], 'c', '192.0.2.60', now => $t0 + 3602 );
    like( $id, qr/\Alzcid_/, 'an hour after the first, one more is allowed' ) or diag explain $r;
};

# ---- the total -------------------------------------------------------------------------------
subtest 'the total of clients is bounded: 503, a fixed body' => sub {
    reset_store();
    set_conf( oauth_register_total => 5 );
    fill( 5, age => 60 );
    my ( $st, $b, $raw ) = reg( ['https://a.example/cb'], 'SECRETNAME' );
    is( $st, 503, 'the sixth: 503' );
    is_deeply( $b, { error => 'temporarily_unavailable', error_description => 'This site is not accepting new registrations just now.' },
        'a fixed OAuth error body' );
    unlike( $raw, qr/SECRETNAME/, 'with nothing the client sent' );
    is( nclients(), 5, 'nothing stored' );
};

subtest 'the total is no lock-out: an unused old client is pruned first, and no other' => sub {
    reset_store();
    set_conf( oauth_register_total => 6 );
    my $week = 8 * 86400;
    fill( 2, prefix => 'unusedold', age => $week, extra => { reg_addr => 'aaaaaaaaaaaaaaaa' } );
    fill( 1, prefix => 'young',     age => 3600,  extra => { reg_addr => 'aaaaaaaaaaaaaaaa' } );
    fill( 1, prefix => 'authd',     age => $week * 4, extra => { reg_addr => 'aaaaaaaaaaaaaaaa', authorised => time - $week } );
    fill( 1, prefix => 'legacy',    age => $week * 4 );
    fill( 1, prefix => 'sixth',     age => $week * 4, extra => { authorised => time - 100 } );
    is( nclients(), 6, 'six clients: the total' );
    my ( $st, $b ) = reg( ['https://a.example/cb'], 'new' );
    is( $st, 201, 'a registration at the total succeeds' ) or diag explain $b;
    my %have = map { $_ => 1 } keys %{ store()->{clients} };
    ok( !grep( {/unusedold/} keys %have ), 'both unused old clients were pruned' );
    ok( $have{lzcid_young00001}, 'a young unused client was kept' );
    ok( $have{lzcid_authd00001}, 'a client that completed an authorisation was kept, however old' );
    ok( $have{lzcid_legacy00001}, 'a client the store cannot tell (no marks of this change) was kept' );
    ok( $have{lzcid_sixth00001}, 'and one that completed an authorisation just now' );
    is( nclients(), 5, 'five: four kept and the new one' );

    # Now full of clients none of which may go: 503, nothing pruned.
    fill( 1, prefix => 'more', age => 100 );
    ( $st, $b ) = reg( ['https://a.example/cb'], 'new' );
    is( $st, 503, 'when nothing may be pruned the total refuses' );
    is( nclients(), 6, 'and nothing was removed' );
};

subtest 'the age of an unused client is a setting, and the prune is by real use' => sub {
    reset_store();
    set_conf( oauth_register_total => 3, oauth_register_unused_days => 1 );
    fill( 3, prefix => 'day', age => 2 * 86400, extra => { reg_addr => 'bbbbbbbbbbbbbbbb' } );
    my ($st) = reg( ['https://a.example/cb'], 'new' );
    is( $st, 201, 'two days old is past a one-day age' );
    reset_store();
    set_conf( oauth_register_total => 3 );
    fill( 3, prefix => 'day', age => 2 * 86400, extra => { reg_addr => 'bbbbbbbbbbbbbbbb' } );
    ($st) = reg( ['https://a.example/cb'], 'new' );
    is( $st, 503, 'and with the default age (seven days) it is not' );
};

subtest 'a client that completed an authorisation through the programs is never pruned' => sub {
    reset_store();
    set_conf( oauth_register_total => 4 );
    uapi( { action => 'add', username => 'claude.ai', password => 'x-long-enough-pw' } );
    uapi( { action => 'settings-set', username => 'claude.ai', key => 'ui', value => 'off' } );
    my ( $st, $b ) = reg( [$CB], 'real' );
    my $cid       = $b->{client_id};
    my $verifier  = 'verifier-' . ( 'a' x 50 );
    my $challenge = b64url( sha256($verifier) );
    my $cc        = uapi( { action => 'connect-code', username => 'claude.ai' } )->{code};
    my $ar        = run( $oauth, method => 'POST', qs => 'action=authorize',
        body => "client_id=$cid&redirect_uri=" . _enc($CB) . "&code_challenge=$challenge&state=s&connect_code=$cc" );
    my ($code) = $ar =~ /[?&]code=([^&\s]+)/;
    my $t = jbody( run( $oauth, method => 'POST', qs => 'action=token',
            body => "grant_type=authorization_code&code=$code&code_verifier=$verifier&redirect_uri=" . _enc($CB) . "&client_id=$cid" ) );
    like( $t->{access_token}, qr/\Alzat_/, 'a token was issued to it' );
    my $m = store();
    ok( $m->{clients}{$cid}{authorised}, 'and the client record is marked as having completed an authorisation' );
    $m->{clients}{$cid}{created} -= 30 * 86400;
    Lazysite::Auth::OAuth::save_store($m);
    fill( 3, prefix => 'idle', age => 30 * 86400, extra => { reg_addr => 'cccccccccccccccc' } );
    ( $st, $b ) = reg( ['https://a.example/cb'], 'new' );
    is( $st, 201, 'the total was reached and the idle clients were pruned' ) or diag explain $b;
    ok( store()->{clients}{$cid}, 'the client that holds a live grant is still there' );
    is( Lazysite::Auth::OAuth::validate_token( $t->{access_token} ), 'claude.ai', 'and its token still works' );
};

sub uapi {
    my ($p) = @_;
    my $r = run_child( [ $^X, $users, '--api', '--docroot', $d ], stdin => encode_json($p) )->{out};
    return decode_json($r);
}

# ---- the settings ----------------------------------------------------------------------------
subtest 'a setting out of range takes the default, never no limit' => sub {
    for my $bad ( 'abc', '0', '-1', '101', '1e3', '', '3.5' ) {
        reset_store();
        set_conf( oauth_register_per_address_hour => $bad );
        my @st = map { ( reg( ['https://a.example/cb'], 'c', addr => '192.0.2.70' ) )[0] } 1 .. 11;
        is( scalar( grep { $_ == 201 } @st ), 10, "'$bad': the default of ten an hour" );
        is( $st[10], 429, 'and the eleventh is refused' );
        like( $LAST_ERR, qr/oauth_register_per_address_hour is not a whole number from 1 to 100/, 'said in the log' ) if length $bad;
    }
    reset_store();
    set_conf( oauth_register_per_address_hour => 100 );
    is( Lazysite::Auth::OAuth::register_limits( "$d/lazysite" )->{per_address}, 100, 'the hard maximum itself is allowed' );
    set_conf( oauth_register_per_address_hour => 101 );
    is( Lazysite::Auth::OAuth::register_limits( "$d/lazysite" )->{per_address}, 10, 'one past it is the default' );
    set_conf( oauth_register_total => 5000 );
    is( Lazysite::Auth::OAuth::register_limits( "$d/lazysite" )->{total}, 5000, 'the total: its hard maximum is allowed' );
    set_conf( oauth_register_total => 5001 );
    is( Lazysite::Auth::OAuth::register_limits( "$d/lazysite" )->{total}, 500, 'one past it is the default' );
    set_conf( oauth_register_total => 0 );
    is( Lazysite::Auth::OAuth::register_limits( "$d/lazysite" )->{total}, 500, 'zero is the default too' );
    set_conf( oauth_register_unused_days => 366 );
    is( Lazysite::Auth::OAuth::register_limits( "$d/lazysite" )->{unused_days}, 7, 'a year and a day is the default age' );
    set_conf();
    is_deeply( Lazysite::Auth::OAuth::register_limits( "$d/lazysite" ), { per_address => 10, total => 500, unused_days => 7 }, 'with no setting: 10, 500 and 7' );
};

subtest 'the default total of 500 holds' => sub {
    reset_store();
    set_conf();
    fill( 500, age => 60 );
    my ( $st, $b ) = reg( ['https://a.example/cb'], 'c' );
    is( $st, 503, 'at five hundred clients the next is refused' );
    is( nclients(), 500, 'and nothing was stored' );
};

# ---- a count that cannot be read -------------------------------------------------------------
subtest 'a count that cannot be read refuses, and the store is not touched' => sub {
    set_conf();
    for my $pair ( [ 'garbage' => 'this is not json {{{' ], [ 'an array' => '[1,2,3]' ], [ 'clients not a hash' => '{"clients":[],"codes":{},"tokens":{}}' ],
        [ 'clients a string' => '{"clients":"x","codes":{},"tokens":{}}' ] ) {
        my ( $label, $text ) = @$pair;
        reset_store();
        spit( "$d/lazysite/auth/oauth.json", $text );
        chmod 0660, "$d/lazysite/auth/oauth.json";
        my ( $st, $b, $raw ) = reg( ['https://a.example/cb'], 'c' );
        is( $st, 503, "$label: 503" ) or diag $raw;
        is( $b->{error}, 'temporarily_unavailable', 'with the fixed OAuth error' );
        is( slurp("$d/lazysite/auth/oauth.json"), $text, 'and the store is exactly as it was' );
    }
    reset_store();
    my ( $st, $b ) = reg( ['https://a.example/cb'], 'c' );
    is( $st, 201, 'an absent store is a site with no clients' );
};

# ---- the audit trail -------------------------------------------------------------------------
subtest 'the audit line of a registration is as it was; a refusal by a bound writes one line an hour for an address' => sub {
    reset_store();
    set_conf( oauth_register_per_address_hour => 1, oauth_register_total => 3 );
    my ( $st, $b ) = reg( ['https://a.example/cb'], 'Claude', addr => '192.0.2.80' );
    is( $st, 201, 'registered' );
    my @a = audit();
    is( scalar @a, 1, 'one line' );
    like( $a[0], qr/\|  \| oauth-register \| \Q$b->{client_id}\E \| 192\.0\.2\.80 \| ok \| mcp \| Claude\z/, 'the line it was: no user, the client id, the address, ok, mcp, the name' );

    for my $n ( 1 .. 4 ) { reg( ['https://a.example/cb'], "FLOOD$n", addr => '192.0.2.80' ) }
    @a = audit();
    is( scalar @a, 2, 'four refusals from the address wrote one line' );
    like( $a[1], qr/\|  \| oauth-register \|  \| 192\.0\.2\.80 \| fail \| mcp \| refused: address limit\z/, 'the line: the address, fail, and a fixed reason' );
    unlike( join( "\n", @a ), qr/FLOOD/, 'with nothing the client sent' );
    reg( ['https://a.example/cb'], 'x', addr => '192.0.2.81' );
    reg( ['https://a.example/cb'], 'x', addr => '192.0.2.81' );
    @a = audit();
    is( scalar( grep {/192\.0\.2\.81 \| fail/} @a ), 1, 'another address has its own line' );

    # The total.
    reset_store();
    set_conf( oauth_register_total => 1 );
    reg( ['https://a.example/cb'], 'first', addr => '192.0.2.82' );
    for ( 1 .. 3 ) { reg( ['https://a.example/cb'], 'SECOND', addr => '192.0.2.83' ) }
    @a = audit();
    is( scalar( grep {/refused: site limit/} @a ), 1, 'the total writes one line an hour for an address' );
    unlike( join( "\n", @a ), qr/SECOND/, 'with nothing the client sent' );

    # A shape that is refused.
    reset_store();
    set_conf();
    for ( 1 .. 3 ) { reg( ["http://evil.example/\x{e9}"], 'EVILNAME', addr => '192.0.2.84' ) }
    @a = audit();
    is( scalar @a, 1, 'a refused shape writes one line an hour for an address' );
    like( $a[0], qr/\| fail \| mcp \| refused: invalid registration\z/, 'a fixed reason' );
    unlike( join( "\n", @a ), qr/EVILNAME|evil\.example/, 'with nothing the client sent' );
    unlike( $LAST_ERR, qr/EVILNAME|evil\.example/, 'and the error log has none of it either' );
};

subtest 'the hour, for the audit line' => sub {
    reset_store();
    set_conf( oauth_register_per_address_hour => 1 );
    my $h  = 500_000 * 3600;    # the start of an hour
    my $t0 = $h + 100;
    Lazysite::Auth::OAuth::register_client( [ 'https://a.example/cb' ], 'c', '192.0.2.90', now => $t0 );
    my %flag;
    for my $dt ( 100, 200, 3500, 3560 ) {    # the first two in the hour, the next two in the hour after (and still within an hour of the first registration)
        my ( $id, $r ) = Lazysite::Auth::OAuth::register_client( [ 'https://a.example/cb' ], 'c', '192.0.2.90', now => $t0 + $dt );
        is( $id, undef, "at +$dt: refused" );
        $flag{$dt} = $r && $r->{audit} ? 1 : 0;
    }
    is_deeply( \%flag, { 100 => 1, 200 => 0, 3500 => 1, 3560 => 0 }, 'one line the first time in each hour, none after' );
};

done_testing();
