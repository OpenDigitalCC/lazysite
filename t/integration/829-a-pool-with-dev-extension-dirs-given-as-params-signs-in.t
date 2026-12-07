#!/usr/bin/perl
# n923b (SM1532): THE SIGN-IN DIALOG'S REAL SEQUENCE ON A POOL WHOSE EXTENSIONS ARE IN A DEV DIRECTORY,
# the two variables given ONLY as FastCGI parameters (no process of the pool has either).
#
# Reported: with LAZYSITE_DEV_SERVER=1 added beside LAZYSITE_EXTENSION_DIRS as fastcgi_params, the
# sign-in leaves lzs_odoo_session, lzs_odoo_visitor, lzs_odoo_identity and lazysite_auth but NOT
# lzs_session, and the app page (readable by an Odoo-mapped group) bounces to /login.
#
# (the header below is the arrangement of t/integration/828)
#
# Reported: sign in through the dialog on a pool; authenticated GET reads answer 200,
# GET ?csrf=1 answers 200 (110 bytes: odoo_signed_in 0), and the POST write seconds later
# is refused 401 signin-required. The dev server answers the write.
#
# The arrangement is the reporter's: a pool worker with the front door on, lazysited's
# oomd and warm-fork parent, odoo_daemon on, odoo_site_signin on, a stand-in Odoo on
# loopback, and the FastCGI parameters their nginx passes (and not the ones it does not).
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
use TestHelper qw(repo_root env_passthrough grant_caps);
use MiniFcgi   qw(fcgi_request);
use OdooTest   qw(oom_or_skip bind write_conf);

plan skip_all => 'FCGI.pm not installed (the plain-CGI path is the fallback)'
    unless eval { require FCGI; 1 };
BEGIN { oom_or_skip() }
use OdooDaemonTest qw(oomd_site oomd_env oomd_start oomd_stop oomd_up wait_until);
use Lazysite::Daemon::Service::Oomd ();
use OdooSessionHTTP;
use Lazysite::WarmFork::Wire                ();
use Lazysite::Daemon::Service::OdooEndpoint ();

my $root = repo_root();
oomd_env();
$ENV{PERL5LIB} .= ":$FindBin::Bin/../lib";    # the test pack the person's bindings run
my $d = oomd_site();
my %DEV = map { $_ => $ENV{$_} } qw(LAZYSITE_DEV_SERVER LAZYSITE_EXTENSION_DIRS);
( my $base = $d ) =~ s{/public_html\z}{};
my $LZ = "$d/lazysite";

# --- the stand-in Odoo: a real HTTP server on loopback, playing Odoo's web routes ---
my $PW = 'Quite-a-long-password-for-Jane-1';
my $lsn = IO::Socket::INET->new( Listen => 5, LocalAddr => '127.0.0.1', LocalPort => 0, ReuseAddr => 1 )
    or die "listen: $!";
my $port = $lsn->sockport;
my $odoo = oomd_start( sub {
        require OdooTest;
        my $http = OdooSessionHTTP->new( fake => OdooTest::fake_shop( fake => { methods => { 'res.users.has_group' => sub { 1 } } } ), people => {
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
    odoo_packs        => 'Odoo::Test::OomdOps',
    odoo_daemon       => 'on',
    odoo_site_signin  => 'on',
    odoo_group_map    => 'base.group_user = staff' );
make_path("$LZ/auth");
grant_caps( $d, 'boss', 'ui' );    # a secured site: the verifier makes no Odoo person anyone on an unsecured one
{ open my $sf, '>', "$LZ/auth/.secret" or die $!; print {$sf} 'a' x 64, "\n"; close $sf }
bind( $d, id => 'mine', operation => 'oomd.pid', credential => 'session', modes => 'authenticated', params => 'e=echo' );
bind( $d, id => 'my-add', operation => 'core.set', credential => 'session', modes => 'authenticated',
    apply => 'immediate', params => 'id=id,title=set.name', fixed => 'model=res.partner' );

delete @ENV{qw(LAZYSITE_DEV_SERVER LAZYSITE_EXTENSION_DIRS)} unless ( $ENV{N923_MODE} // '' ) eq 'process';    # no process of the pool has either
my $oomd = oomd_start( sub { Lazysite::Daemon::Service::Oomd::run( docroot => $d ) } );
ok( wait_until( sub { oomd_up($d) }, 30, $oomd ), 'oomd is up' ) or TestHelper::cannot_run('oomd did not start');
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
my $WARM_LOG = "$base/warm.log";    # the parent's and its children's event log, read below
my $warm = oomd_start( sub { open STDERR, '>>', $WARM_LOG or die $!; Lazysite::Daemon::Service::OdooEndpoint::run( docroot => $d ) } );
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
    # EXACTLY what the reporter's nginx passes, and not HTTPS, PATH_INFO or SCRIPT_FILENAME.
    my %params = (
        %OOM,
        REQUEST_METHOD    => ( defined $body ? 'POST'       : 'GET' ),
        CONTENT_LENGTH    => ( defined $body ? length $body : 0 ),
        CONTENT_TYPE      => ( defined $body ? 'application/json' : '' ),
        QUERY_STRING      => $q,
        REQUEST_URI       => '/cgi-bin/lazysite-odoo.pl' . ( length $q ? "?$q" : '' ),
        DOCUMENT_URI      => '/cgi-bin/lazysite-odoo.pl',
        SERVER_PROTOCOL   => 'HTTP/1.1',
        REQUEST_SCHEME    => 'https',
        GATEWAY_INTERFACE => 'CGI/1.1',
        SERVER_SOFTWARE   => 'nginx/1.26.3',
        REMOTE_ADDR       => '198.51.100.1',
        REMOTE_PORT       => '51234',
        SERVER_ADDR       => '127.0.0.1',
        SERVER_PORT       => '443',
        SERVER_NAME       => 'site.test',
        ( map { $_ => '' } qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS HTTP_X_REMOTE_NAME HTTP_X_REMOTE_EMAIL
                HTTP_X_PAYMENT_VERIFIED HTTP_X_PAYMENT_PAYER) ),
        SCRIPT_NAME       => '/cgi-bin/lazysite-odoo.pl',
        REDIRECT_URL      => '/cgi-bin/lazysite-odoo.pl',
        DOCUMENT_ROOT     => $d,
        HTTP_HOST         => 'site.test',
        HTTP_ORIGIN       => 'https://site.test',
        HTTP_ACCEPT       => 'application/json',
        ( defined $body ? ( HTTP_CONTENT_TYPE => 'application/json' ) : () ),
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


{ open my $pf, '>', "$d/app.md" or die; print {$pf} "---\ntitle: App\nauth: required\nauth_groups:\n  - staff\n---\nAPP-BODY\n"; close $pf }
{ open my $pf, '>', "$d/login.md" or die; print {$pf} "---\ntitle: Login\nauth: none\n---\nLOGIN-PAGE\n"; close $pf }
{ open my $cf, '>>', "$LZ/lazysite.conf" or die; print {$cf} "auth_redirect: /login\n"; close $cf }

our %DEVP;
sub page {
    my ( $path, %p ) = @_;
    my %params = ( %OOM, %DEVP, REQUEST_METHOD => 'GET', CONTENT_LENGTH => 0, CONTENT_TYPE => '', QUERY_STRING => '',
        REQUEST_URI => $path, DOCUMENT_URI => $path, REDIRECT_URL => $path, DOCUMENT_ROOT => $d,
        SERVER_PROTOCOL => 'HTTP/1.1', REQUEST_SCHEME => 'https', GATEWAY_INTERFACE => 'CGI/1.1',
        REMOTE_ADDR => '198.51.100.1', SERVER_NAME => 'site.test', HTTP_HOST => 'site.test', %p );
    my $out = fcgi_request( $sock, \%params, '' )->{stdout} // '';
    my ($st) = $out =~ /\AStatus:\s*(\d+)/;
    my ($loc) = $out =~ /^Location:\s*(\S+)/mi;
    return ( $st // 200, $loc // '', $out );
}

sub run_case {
    my ($label) = @_;
    %JAR = ();
    my ( $st, $r, $raw ) = odoo();
    jar_take($raw);
    my $signin = encode_json( { signin => 1, login => 'jane@example.com', password => $PW, visitor_token => $r->{visitor_token} } );
    ( $st, $r, $raw ) = odoo( query => '', body => $signin, HTTP_COOKIE => cookie_header() );
    is( $st, 200, "$label: the sign-in is answered" ) or diag $raw;
    jar_take($raw);
    diag "$label: cookies after sign-in: " . join( ',', sort keys %JAR );
    my ( $ps, $loc, $praw ) = page( '/app', HTTP_COOKIE => cookie_header() );
    diag "$label: /app -> $ps $loc";
    jar_take($praw);
    diag "$label: cookies after /app: " . join( ',', sort keys %JAR );
    like( $praw, qr/APP-BODY/, "$label: the app page opens" );
    ok( $JAR{lzs_session} && $JAR{lazysite_auth} && $JAR{lzs_odoo_session} && $JAR{lzs_odoo_identity} && $JAR{lzs_odoo_visitor}, "$label: all five cookies" );
    my ( $gs, undef, $graw ) = odoo( query => 'binding=mine&e=x', HTTP_COOKIE => cookie_header() );
    is( $gs, 200, "$label: the authenticated read answers" ) or diag $graw;
    ( $st, $r, $raw ) = odoo( query => 'csrf=1', HTTP_COOKIE => cookie_header() );
    is( $r->{odoo_signed_in}, 1, "$label: ?csrf=1 says signed in" ) or diag $raw;
    ok( !exists $r->{site_session}, "$label: ...with nothing unchecked" );
    my $ADD = encode_json( { binding => 'my-add', params => { id => 1, title => 'Clocked in' }, visitor_token => $r->{visitor_token} } );
    ( $st, $r, $raw ) = odoo( query => '', body => $ADD, HTTP_COOKIE => cookie_header() );
    is( $st, 200, "$label: the write answers" ) or diag $raw;
    ok( $r->{ok} && $r->{applied}, "$label: ...and is applied" ) or diag $raw;
    return ( $ps, $loc, $r );
}

%OOM = ( %OOM, %DEV ); %DEVP = ();
run_case( ( $ENV{N923_MODE} // '' ) eq 'process' ? 'both in the process environment and as params' : 'both as params only' );
%OOM = (); 
oomd_stop($warm);
oomd_stop($oomd);
oomd_stop($odoo);
done_testing;
