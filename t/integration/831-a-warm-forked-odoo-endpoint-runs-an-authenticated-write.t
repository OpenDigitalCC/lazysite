#!/usr/bin/perl
# n923 (SM1532): A POOLED SITE'S ODOO WRITE, FOR A PERSON WHO HAS SIGNED IN.
#
# The report: on a pool (front door on, lazysited's warm-fork parent answering the
# Odoo endpoint), a person's signed-in READS answer 200 and their authenticated WRITE
# is refused 401 `signin-required` ("the call carries no sign-in"); the same write on
# the dev server works.
#
# THE ARRANGEMENT is as t/integration/325's - one pool worker with the front door
# on, the Odoo endpoint's warm-fork parent started by its lazysited service - with
# one difference that matters here: the person SIGNS IN through the pool (the
# endpoint's own sign-in, a POST), against a stand-in Odoo that is a real HTTP server
# on 127.0.0.1 (never a real Odoo), and then their cookies are what every later
# request carries, as a browser sends them.
#
# What is held, for the same signed-in person, the same cookies and the same token:
#   - a session READ and a session WRITE (a POST) are each answered 200 by the
#     parent's child, through the pool, with no CGI run;
#   - the same two with the parent stopped, answered by the CGI the front door relays
#     to, and straight to the parent's socket (the three routes a pooled site has);
#   - the write is made once at Odoo, as that person, and as nobody else;
#   - with no Odoo sign-in (no cookie, a cookie this host did not sign), the write is
#     refused 401 signin-required and Odoo is not asked - the one case that answers it.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(decode_json encode_json);
use POSIX      qw(dup2);
use Socket     qw(AF_UNIX SOCK_STREAM sockaddr_un);
use IO::Socket::INET ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root env_passthrough);
use MiniFcgi   qw(fcgi_request);
use OdooTest   qw(oom_or_skip bind write_conf);

plan skip_all => 'FCGI.pm not installed (the plain-CGI path is the fallback)'
    unless eval { require FCGI; 1 };
BEGIN { oom_or_skip() }
use OdooDaemonTest qw(oomd_site oomd_env oomd_start oomd_stop wait_until);
use OdooSessionHTTP;
use Lazysite::WarmFork::Wire                ();
use Lazysite::Daemon::Service::OdooEndpoint ();

my $root = repo_root();
oomd_env();
$ENV{PERL5LIB} .= ":$FindBin::Bin/../lib";    # the test pack the person's bindings run
my $d = oomd_site();
( my $base = $d ) =~ s{/public_html\z}{};
my $LZ = "$d/lazysite";

# --- the stand-in Odoo: a real HTTP server on loopback, playing Odoo's web routes ---
my $PW = 'Quite-a-long-password-for-Jane-1';
my $lsn = IO::Socket::INET->new( Listen => 5, LocalAddr => '127.0.0.1', LocalPort => 0, ReuseAddr => 1 )
    or die "listen: $!";
my $port = $lsn->sockport;
my $odoo = oomd_start( sub {
        require OdooTest;
        my $http = OdooSessionHTTP->new( fake => OdooTest::fake_shop(), people => {
                'jane@example.com' => { password => $PW, uid => 7, name => 'Jane', login => 'jane@example.com' },
        } );
        local $SIG{PIPE} = 'IGNORE';
        while ( my $c = $lsn->accept ) {
            local $SIG{ALRM} = sub { close $c; next };
            alarm 10;
            my $line = <$c> // '';
            my ( $m, $path ) = $line =~ m{\A(\w+)\s+(\S+)};
            my ( $len, $cookie ) = ( 0, '' );
            while ( defined( my $h = <$c> ) ) {
                last if $h =~ /\A\r?\n\z/;
                $len    = $1 if $h =~ /\AContent-Length:\s*(\d+)/i;
                $cookie = $1 if $h =~ /\ACookie:\s*(.*?)\r?\n\z/i;
            }
            my $body = '';
            read( $c, $body, $len ) if $len;
            my $r = $m eq 'POST'
                ? $http->post( "http://x$path", { content => $body, headers => { cookie => $cookie } } )
                : { status => 404, reason => 'Not Found', headers => {}, content => '' };
            my $sc = $r->{headers}{'set-cookie'};
            print {$c} "HTTP/1.1 $r->{status} $r->{reason}\r\nContent-Type: application/json\r\n"
                . join( '', map { "Set-Cookie: $_\r\n" } ref $sc ? @$sc : defined $sc ? ($sc) : () )
                . 'Content-Length: ' . length( $r->{content} ) . "\r\nConnection: close\r\n\r\n$r->{content}";
            close $c;
            alarm 0;
        }
        return 0;
} );
close $lsn;

write_conf( $d,
    odoo_url          => "http://127.0.0.1:$port",
    odoo_db           => 'shopdb',
    odoo_login        => 'site-connection',
    odoo_allow_writes => 'true',
    odoo_packs        => OdooTest::shop_namespace(),
    odoo_daemon       => 'off' );
bind( $d, id => 'mine', operation => 'shop.products', credential => 'session', modes => 'authenticated' );
bind( $d, id => 'my-add', operation => 'shop.add', credential => 'session', modes => 'authenticated',
    apply => 'immediate', params => 'product=product', fixed => 'basket_key=mine' );

sub slurp { open my $fh, '<', $_[0] or return ''; local $/; return scalar <$fh> // '' }
sub spit {
    my ( $p, $t ) = @_;
    make_path( $p =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $t;
    close $fh;
    return;
}

# --- the cgi-bin: a shim for the endpoint, so a CGI run is seen ---------------------
my $cgibin = "$base/cgi-bin";
my $RAN    = "$base/odoo-cgi-ran.log";
spit( "$cgibin/lazysite-odoo.pl", <<"PERL" );
#!/usr/bin/perl
open my \$fh, '>>', '$RAN' or die;
print {\$fh} ( \$ENV{REQUEST_METHOD} // '-' ), "\\n";
close \$fh;
exec \$^X, '$root/lazysite-odoo.pl';
PERL
chmod 0755, "$cgibin/lazysite-odoo.pl";
symlink "$root/lazysite-processor.pl", "$cgibin/lazysite-processor.pl" or die "symlink: $!";

# --- the warm-fork parent, the pool --------------------------------------------------
no warnings 'once';
$Lazysite::Daemon::Service::OdooEndpoint::SCRIPT = "$root/lazysite-odoo.pl";
my ($warm_sock) = Lazysite::WarmFork::Wire::socket_for( $LZ, 'lazysite-odoo.pl' );
sub warm_up {
    return 0 unless -S $warm_sock;
    socket( my $s, AF_UNIX, SOCK_STREAM, 0 ) or return 0;
    return connect( $s, sockaddr_un($warm_sock) ) ? 1 : 0;
}
my $warm = oomd_start( sub { Lazysite::Daemon::Service::OdooEndpoint::run( docroot => $d ) } );
ok( wait_until( \&warm_up, 30 ), 'the warm-fork parent is up, started by its service' )
    or TestHelper::cannot_run('the warm-fork parent did not start');

my $sock = "$base/pool.sock";
socket( my $lsock, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!";
CORE::bind( $lsock, sockaddr_un($sock) ) or die "bind: $!";    # OdooTest exports its own bind
listen( $lsock, 5 )                      or die "listen: $!";
my $pool = fork() // die "fork: $!";
if ( $pool == 0 ) {
    %ENV = ( env_passthrough(), PATH => $ENV{PATH}, DOCUMENT_ROOT => $d, LAZYSITE_FCGI_WORKERS => 1,
        LAZYSITE_FCGI_MAX_REQUESTS => 500, LAZYSITE_FRONT_DOOR => 1, LAZYSITE_CGIBIN => $cgibin );
    dup2( fileno($lsock), 0 ) or die "dup2: $!";
    open STDERR, '>', "$base/worker-stderr.log" or die $!;
    exec $^X, "$root/lazysite-processor.pl";
    die "exec: $!";
}
close $lsock;
END { if ($pool) { kill 'TERM', $pool; waitpid $pool, 0 } }

# The server's environment the CGI fallback needs to find the vendored OOM and the
# test pack, sent as parameters (a pool worker's environment is the request's).
my %OOM = map { $_ => $ENV{$_} } grep { defined $ENV{$_} }
    qw(PERL5LIB ODOO_OOM_PACK_DIRS ODOO_OOM_SHARE XDG_RUNTIME_DIR XDG_STATE_HOME XDG_CACHE_HOME);

# One endpoint request, as a browser behind a web server sends it. Returns
# ( status, decoded body, raw response, the CGI runs it caused ).
sub odoo {
    my (%p)  = @_;
    my $to   = delete $p{to} // $sock;
    my $body = delete $p{body};
    my $q    = delete $p{query} // 'csrf=1';
    my $ran0 = length slurp($RAN);
    my %params = ( %OOM,
        REQUEST_METHOD => ( defined $body ? 'POST'       : 'GET' ),
        CONTENT_LENGTH => ( defined $body ? length $body : 0 ),
        CONTENT_TYPE   => 'application/json',
        REMOTE_ADDR    => '198.51.100.1',
        HTTP_HOST      => 'site.test',
        DOCUMENT_ROOT  => $d,
        SCRIPT_NAME    => '/cgi-bin/lazysite-odoo.pl',
        REDIRECT_URL   => '/cgi-bin/lazysite-odoo.pl',
        REQUEST_URI    => "/cgi-bin/lazysite-odoo.pl" . ( length $q ? "?$q" : '' ),
        QUERY_STRING   => $q,
        %p );
    my $out;
    if ( $to eq $sock ) { $out = fcgi_request( $sock, \%params, $body )->{stdout} // '' }
    else { $out = Lazysite::WarmFork::Wire::request( $to, \%params, $body, timeout => 30 )->{out} // '' }
    my ($jb) = $out =~ /\r?\n\r?\n(.*)/s;
    my ($st) = $out =~ /\AStatus:\s*(\d+)/;
    return ( $st // 0, ( eval { decode_json( $jb // '' ) } || {} ), $out, substr( slurp($RAN), $ran0 ) );
}

# The browser's cookie jar: every Set-Cookie it was given, by name, kept unless cleared.
my %JAR;
sub jar_take {
    my ($raw) = @_;
    my ($head) = $raw =~ /\A(.*?)\r?\n\r?\n/s;
    for my $c ( ( $head // '' ) =~ /^Set-Cookie:\s*(.*?)\r?$/mg ) {
        my ( $n, $v ) = $c =~ /\A([^=]+)=([^;]*)/ or next;
        if   ( length $v ) { $JAR{$n} = $v }
        else               { delete $JAR{$n} }
    }
    return;
}
sub cookie_header { return join '; ', map { "$_=$JAR{$_}" } sort keys %JAR }

# --- the person signs in, through the pool -------------------------------------------
my ( $st, $r, $raw ) = odoo();
is( $st, 200, '?csrf=1 is answered' ) or diag $raw;
jar_take($raw);
my $VT = $r->{visitor_token};
ok( $VT && $JAR{lzs_odoo_visitor}, 'the page has its visitor cookie and token' );

my $signin = encode_json( { signin => 1, login => 'jane@example.com', password => $PW, visitor_token => $VT } );
( $st, $r, $raw ) = odoo( query => '', body => $signin, HTTP_COOKIE => cookie_header() );
is( $st, 200, 'the sign-in, a POST through the pool, is answered' ) or diag $raw;
jar_take($raw);
ok( $JAR{lzs_odoo_session}, 'and sets the person\'s Odoo session cookie' ) or diag $raw;

my $ADD = encode_json( { binding => 'my-add', params => { product => 1 }, visitor_token => $VT } );

subtest 'the signed-in person\'s read and write, through the pool, by the warm-fork parent' => sub {
    my ( $gs, $g, $graw, $gran ) = odoo( query => 'binding=mine', HTTP_COOKIE => cookie_header() );
    is( $gs, 200, 'the read is answered' ) or diag $graw;
    is( $gran, '', '...with no CGI run' );
    my ( $ps, $p, $praw, $pran ) = odoo( query => '', body => $ADD, HTTP_COOKIE => cookie_header() );
    is( $ps, 200, 'the write is answered, not refused' ) or diag $praw;
    isnt( $p->{kind} // '', 'signin-required', '...and not as signin-required' );
    ok( $p->{ok}, '...it ran' ) or diag $praw;
    is( $pran, '', '...with no CGI run' );
};

subtest 'straight to the parent\'s socket' => sub {
    my ( $gs, undef, $graw ) = odoo( to => $warm_sock, query => 'binding=mine', HTTP_COOKIE => cookie_header() );
    is( $gs, 200, 'the read is answered' ) or diag $graw;
    my ( $ps, $p, $praw ) = odoo( to => $warm_sock, query => '', body => $ADD, HTTP_COOKIE => cookie_header() );
    is( $ps, 200, 'the write is answered' ) or diag $praw;
    ok( $p->{ok}, '...it ran' ) or diag $praw;
};

subtest 'a request with no Odoo sign-in is the one refused as signin-required' => sub {
    my ( $ps, $p, $praw ) = odoo( query => '', body => $ADD, HTTP_COOKIE => "lzs_odoo_visitor=$JAR{lzs_odoo_visitor}" );
    is( $ps,        401,               'no session cookie: 401' ) or diag $praw;
    is( $p->{kind}, 'signin-required', 'signin-required' );
    my $forged = $JAR{lzs_odoo_session} =~ s/[0-9a-f]\z/0/r;
    $forged = $JAR{lzs_odoo_session} =~ s/[0-9a-f]\z/1/r if $forged eq $JAR{lzs_odoo_session};
    ( $ps, $p, $praw ) = odoo( query => '', body => $ADD,
        HTTP_COOKIE => "lzs_odoo_visitor=$JAR{lzs_odoo_visitor}; lzs_odoo_session=$forged" );
    is( $ps,        401,               'a cookie this host did not sign: 401' ) or diag $praw;
    is( $p->{kind}, 'signin-required', 'signin-required' );
};

# WHAT A FRONT END MUST PASS. The one parameter that decides where a browser sends the
# person's Odoo session back is SCRIPT_NAME: the session cookie is scoped to it
# (Session::_path, via the endpoint's _cookie_scope), where the identity cookie is
# site-wide. A front end that passes SCRIPT_NAME as anything but the endpoint's own
# path makes a cookie the browser never returns to the endpoint: the page shows the
# person signed in, and every call that runs as them is refused signin-required.
#
# SM1534: THROUGH THE FRONT DOOR a front end can no longer get this wrong. The door knows
# which surface it chose and tells it its own SCRIPT_NAME (/cgi-bin/<name>), whatever the
# web server passed, so the Hestia template, whose /cgi-bin/ location reaches the pool by
# any path, gives the endpoint its own. The cookie's Path is the endpoint's in every case
# below; the split templates, whose pool runs no front door, still need the front end to
# pass it (docs/OPERATOR.md, "What a front end must pass").
subtest 'the session cookie is scoped to SCRIPT_NAME, which the front door sets to the endpoint\'s own' => sub {
    my %path;
    for my $sn ( '/cgi-bin/lazysite-odoo.pl', '/cgi-bin/lazysite-processor.pl', '' ) {
        my ( $s2, undef, $r2 ) = odoo( query => '', body => $signin,
            HTTP_COOKIE => "lzs_odoo_visitor=$JAR{lzs_odoo_visitor}", SCRIPT_NAME => $sn );
        is( $s2, 200, "a sign-in with SCRIPT_NAME='$sn' is answered" ) or diag $r2;
        ( $path{$sn} ) = $r2 =~ /^Set-Cookie:\s*lzs_odoo_session=[^;]*;\s*Path=([^;]*)/m;
    }
    is( $path{'/cgi-bin/lazysite-odoo.pl'},        '/cgi-bin/lazysite-odoo.pl',        'the endpoint\'s path: the cookie comes back to it' );
    is( $path{'/cgi-bin/lazysite-processor.pl'}, '/cgi-bin/lazysite-odoo.pl', 'another path passed: the front door still gives the endpoint its own, so the cookie comes back to it (SM1534)' );
    is( $path{''},                                 '/cgi-bin/lazysite-odoo.pl',        'no SCRIPT_NAME: the endpoint\'s own path' );
};

subtest 'with the parent stopped, the CGI the front door relays to answers the same' => sub {
    oomd_stop($warm);
    ok( wait_until( sub { !-e $warm_sock }, 10 ), 'the parent is gone' );
    my ( $gs, undef, $graw, $gran ) = odoo( query => 'binding=mine', HTTP_COOKIE => cookie_header() );
    is( $gs, 200, 'the read is answered' ) or diag $graw;
    like( $gran, qr/GET/, '...by the CGI' );
    my ( $ps, $p, $praw, $pran ) = odoo( query => '', body => $ADD, HTTP_COOKIE => cookie_header() );
    is( $ps, 200, 'the write is answered' ) or diag $praw;
    ok( $p->{ok}, '...it ran' ) or diag $praw;
    like( $pran, qr/POST/, '...by the CGI' );
};

oomd_stop($odoo);
done_testing;
