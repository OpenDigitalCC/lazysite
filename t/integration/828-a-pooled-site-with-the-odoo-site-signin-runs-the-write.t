#!/usr/bin/perl
# n923b (SM1532): A POOLED SITE WITH THE ODOO SITE SIGN-IN, odoo_daemon ON, THE PAGE'S REAL SEQUENCE.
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
my $oomd = oomd_start( sub { Lazysite::Daemon::Service::Oomd::run( docroot => $d ) } );
ok( wait_until( sub { oomd_up($d) }, 30, $oomd ), 'oomd is up' ) or TestHelper::cannot_run('oomd did not start');
bind( $d, id => 'mine', operation => 'oomd.pid', credential => 'session', modes => 'authenticated', params => 'e=echo' );
bind( $d, id => 'my-add', operation => 'core.set', credential => 'session', modes => 'authenticated',
    apply => 'immediate', params => 'id=id,title=set.name', fixed => 'model=res.partner' );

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
    qw(LAZYSITE_DEV_SERVER LAZYSITE_EXTENSION_DIRS PERL5LIB ODOO_OOM_PACK_DIRS ODOO_OOM_SHARE XDG_RUNTIME_DIR XDG_STATE_HOME XDG_CACHE_HOME);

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

# The page's real sequence, as one browser runs it, in a fresh cookie jar. $env says what the
# worker is told of the extension directories: the dev-server pair the checkout's extensions need
# (LAZYSITE_DEV_SERVER and LAZYSITE_EXTENSION_DIRS), or only the directories, as the reporter's
# nginx passed them (Paths::dev_extension_dirs honours the directories only with the first).
sub sequence {
    my ( $keys, $unchecked ) = @_;
    %JAR = ();
    %OOM = ( %OOM, map { $_ => ( $keys->{$_} // '' ) } qw(LAZYSITE_DEV_SERVER LAZYSITE_EXTENSION_DIRS) );
    delete @OOM{ grep { !length $OOM{$_} } keys %OOM };
    my ( $st, $r, $raw ) = odoo();
    jar_take($raw);
    my $VT = $r->{visitor_token};
    my $signin = encode_json( { signin => 1, login => 'jane@example.com', password => $PW, visitor_token => $VT } );
    ( $st, $r, $raw ) = odoo( query => '', body => $signin, HTTP_COOKIE => cookie_header() );
    is( $st, 200, 'the sign-in, a POST through the pool, is answered' ) or diag $raw;
    jar_take($raw);
    ok( $JAR{lzs_odoo_session}, 'and sets the person\'s Odoo session cookie' ) or diag $raw;
    my ($gs, undef, $graw) = odoo( query => 'binding=mine&e=x', HTTP_COOKIE => cookie_header() );
    is( $gs, 200, 'an authenticated read is answered' ) or diag $graw;
    jar_take($graw);
    ( $st, $r, $raw ) = odoo( query => 'csrf=1', HTTP_COOKIE => cookie_header() );
    is( $st, 200, '?csrf=1 is answered' ) or diag $raw;
    jar_take($raw);
    if ($unchecked) {
        # RULING 340: fail closed, and say so. The check could not be made, so the Odoo session
        # ends (as for any verdict), the reply says why, and the write is refused for want of it.
        is( $r->{odoo_signed_in}, 0, '...and says the person is not signed in to Odoo (the session ended)' ) or diag $raw;
        is( $r->{site_session}, 'unchecked', '...and says the site session could not be checked' );
        is( $r->{site_session_reason}, 'odoo-failed', '...with the verdict, and no text of the fault' );
        ok( !$JAR{lzs_odoo_session}, '...and clears the Odoo session cookie' );
        my $ADD = encode_json( { binding => 'my-add', params => { id => 1, title => 'Clocked in' }, visitor_token => $r->{visitor_token} } );
        ( $st, $r, $raw ) = odoo( query => '', body => $ADD, HTTP_COOKIE => cookie_header() );
        is( $st, 401, 'the write is refused' );
        is( $r->{kind}, 'signin-required', '...as signin-required: the person signs in again' );
        my ($line) = grep { /the site session could not be checked/ } split /\n/, slurp($WARM_LOG);
        like( $line // '', qr/\[ERROR\]/, 'and an ERROR is logged' );
        like( $line // '', qr/why=odoo-failed/, '...naming the verdict' );
        like( $line // '', qr/hook index is stale for 'odoo'/, '...and the cause' );
        return;
    }
    is( $r->{odoo_signed_in}, 1, '...and says the person is still signed in to Odoo' ) or diag $raw;
    ok( !exists $r->{site_session}, '...and says nothing of the site session' );
    ok( $JAR{lzs_odoo_session}, '...and has not cleared the Odoo session cookie' );
    my $ADD = encode_json( { binding => 'my-add', params => { id => 1, title => 'Clocked in' }, visitor_token => $r->{visitor_token} } );
    ( $st, $r, $raw ) = odoo( query => '', body => $ADD, HTTP_COOKIE => cookie_header() );
    isnt( $r->{kind} // '', 'signin-required', 'the write is not refused as signin-required' ) or diag $raw;
    is( $st, 200, 'the write is answered' ) or diag $raw;
    return;
}

my %DEV = map { $_ => $ENV{$_} } qw(LAZYSITE_DEV_SERVER LAZYSITE_EXTENSION_DIRS);
subtest 'the worker is told the extension directories as the dev server tells them' => sub { sequence( \%DEV ) };
subtest 'the worker cannot run the sign-in provider (only the directories, not the dev-server flag): fail closed and said' => sub {
    sequence( { LAZYSITE_EXTENSION_DIRS => $DEV{LAZYSITE_EXTENSION_DIRS} }, 1 );
};

oomd_stop($warm);
oomd_stop($oomd);
oomd_stop($odoo);
done_testing;
