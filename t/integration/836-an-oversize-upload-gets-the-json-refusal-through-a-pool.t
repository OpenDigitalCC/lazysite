#!/usr/bin/perl
# SM1539 (ruling 351): AN UPLOAD OVER THE LIMIT IS ANSWERED WITH THE ENGINE'S JSON REFUSAL, AND THE
# PROXY IN FRONT READS ALL OF IT.
#
# What was seen (edge 0.17.10): a 12 MB upload against the 10 MB default `manager_upload_max_mb` came
# back as the front's HTML 502 page, faster than a 9 MB success. The manager API's `file-upload` size
# gate answered before the body was read and ended; closing on a socket holding the unread body resets
# the connection, and the proxy that was still sending gave up its own page. The Files page was handed
# `<!doctype` where it reads JSON.
#
# On the 0.17.11 path the manager API runs in the pool, reached through the front door (SM1534). Two
# places can answer an over-limit upload before its body is read, and this drives both through a real
# pool as the proxy does, one FastCGI request with the whole body, reading the whole answer:
#
#   - the API's own gate: a body over `manager_upload_max_mb` and under the relay's cap gets the
#     `too-large` refusal, status 413, naming the limit and the setting. The refusal was already
#     JSON; its words did not name the setting, and nothing read the body it left.
#   - the relay's body cap (`front_max_body_mb`): a body over it, for a request to the manager API,
#     gets a JSON `too-large` refusal naming the setting, not a text/plain 413. Every other surface
#     keeps its plain answer. The body is read and thrown away first, so the answer is not a reset.
#
# The proxy's side is MiniFcgi, which writes the whole request before it reads: against a worker that
# answers without reading the body, its write dies on the reset and no answer is read at all.
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path);
use POSIX       qw(dup2);
use Socket      qw(AF_UNIX SOCK_STREAM sockaddr_un);
use JSON::PP    qw(decode_json);
use Digest::SHA qw(hmac_sha256_hex);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root env_passthrough site_tempdir grant_caps);
use MiniFcgi   qw(fcgi_request);

plan skip_all => 'FCGI.pm not installed (the pool needs it)' unless eval { require FCGI; 1 };

my $root = repo_root();
my $d    = site_tempdir();
( my $base = $d ) =~ s{/public_html\z}{};
my $LZ = "$d/lazysite";
make_path("$LZ/auth");

sub spit {
    my ( $p, $t, $m ) = @_;
    make_path( $p =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $t;
    close $fh;
    chmod $m, $p if $m;
    return;
}
sub slurp { open my $fh, '<', $_[0] or return ''; local $/; return scalar <$fh> // '' }

my $SECRET = 'e' x 64;
my $CONF   = "site_name: T\nmanager: enabled\n";
spit( "$LZ/lazysite.conf", $CONF );
spit( "$LZ/auth/.secret",  "$SECRET\n" );
chmod 0600, "$LZ/auth/.secret";
spit( "$LZ/auth/users", "boss:x\n" );
grant_caps( $d, 'boss', qw(ui manage_users manage_content manage_config) );
spit( "$d/index.md", "---\ntitle: Home\n---\nHOME BODY\n" );

my $cgibin = "$base/cgi-bin";
make_path($cgibin);
symlink "$root/lazysite-processor.pl", "$cgibin/lazysite-processor.pl" or die "symlink: $!";
spit( "$cgibin/lazysite-manager-api.pl", "#!/usr/bin/perl\nexec \$^X, '$root/lazysite-manager-api.pl';\n", 0755 );
spit( "$cgibin/lazysite-envprobe.pl",    "#!$^X\nprint \"Status: 200 OK\\r\\nContent-Type: text/plain\\r\\n\\r\\nPROBE-RAN\\n\";\n", 0755 );

sub sid_for { my $h = hmac_sha256_hex( "sid-$_[0]", 'y' ); return substr( $h, 0, 16 ) }
sub cookie_for {
    my ($user) = @_;
    my $payload = join ':', $user, time(), sid_for($user), '';
    return "lazysite_auth=$payload:" . hmac_sha256_hex( $payload, $SECRET );
}
sub csrf_for { return hmac_sha256_hex( 'csrf:' . $_[0] . ':' . int( time() / 3600 ), $SECRET ) }

my $sock = "$base/pool.sock";
my $LOG  = "$base/worker-stderr.log";
socket( my $lsock, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!";
bind( $lsock, sockaddr_un($sock) )           or die "bind: $!";
listen( $lsock, 5 )                          or die "listen: $!";
my $pid = fork() // die "fork: $!";
if ( $pid == 0 ) {
    %ENV = ( env_passthrough(), PATH => $ENV{PATH}, DOCUMENT_ROOT => $d, LAZYSITE_FCGI_MAX_REQUESTS => 500,
        LAZYSITE_FRONT_DOOR => 1, LAZYSITE_CGIBIN => $cgibin );
    dup2( fileno($lsock), 0 ) or die "dup2: $!";
    open STDERR, '>', $LOG or die $!;
    exec $^X, "$root/lazysite-processor.pl";
    die "exec: $!";
}
close $lsock;
END { if ($pid) { kill 'TERM', $pid; waitpid $pid, 0 } }

# One POST of an upload of $size bytes as the Files page sends it. Returns the response, or the
# error the proxy's side met.
sub upload {
    my ( $size, %p ) = @_;
    my $b    = '----n951boundary';
    my $body = "--$b\r\nContent-Disposition: form-data; name=\"overwrite\"\r\n\r\n0\r\n"
        . "--$b\r\nContent-Disposition: form-data; name=\"file\"; filename=\"big$size.mp4\"\r\n"
        . "Content-Type: video/mp4\r\n\r\n" . ( 'x' x $size ) . "\r\n--$b--\r\n";
    my $q = 'action=file-upload&path=%2F';
    my $r = eval {
        fcgi_request( $sock,
            {   REQUEST_METHOD  => 'POST',
                CONTENT_LENGTH  => length $body,
                CONTENT_TYPE    => "multipart/form-data; boundary=$b",
                REMOTE_ADDR     => '198.51.100.1',
                HTTP_USER_AGENT => 'Mozilla/5.0 UploadTest',
                HTTP_HOST       => 'site.test',
                DOCUMENT_ROOT   => $d,
                SCRIPT_NAME     => '/cgi-bin/lazysite-manager-api.pl',
                REDIRECT_URL    => '/cgi-bin/lazysite-manager-api.pl',
                REQUEST_URI     => "/cgi-bin/lazysite-manager-api.pl?$q",
                QUERY_STRING    => $q,
                HTTP_COOKIE     => cookie_for('boss'),
                HTTP_X_CSRF_TOKEN => csrf_for('boss'),
                %p,
            },
            $body );
    };
    return { err => $@ } unless $r;
    my $out = $r->{stdout} // '';
    my ($head, $jb) = $out =~ /\A(.*?)\r?\n\r?\n(.*)\z/s;
    return { raw => $out, head => $head // '', status => ( ( $head // '' ) =~ /^Status:\s*(\d+)/m )[0], json => eval { decode_json( $jb // '' ) } };
}

my $up;
for ( 1 .. 50 ) {
    $up = eval { fcgi_request( $sock, { REQUEST_METHOD => 'GET', DOCUMENT_ROOT => $d, REDIRECT_URL => '/',
                REQUEST_URI => '/', REMOTE_ADDR => '198.51.100.1' } )->{stdout} };
    last if $up && $up =~ /HOME BODY/;
    select( undef, undef, undef, 0.1 );
}
like( $up // '', qr/HOME BODY/, 'the one-worker pool is up with the front door on' )
    or do { diag( slurp($LOG) ); done_testing(); exit };

my $MB = 1024 * 1024;

subtest 'an upload inside the limit is saved (the gate refuses only what is over)' => sub {
    my $r = upload( 1 * $MB );
    ok( !$r->{err}, 'the proxy read an answer' ) or diag( $r->{err} );
    ok( $r->{json} && $r->{json}{ok}, 'saved' ) or diag( $r->{raw} // $r->{err} );
    ok( -f "$d/big" . ( 1 * $MB ) . '.mp4', 'and the file is there' );
};

subtest 'an upload over manager_upload_max_mb gets the JSON too-large refusal, read whole by the proxy' => sub {
    my $r = upload( 12 * $MB );
    ok( !$r->{err}, 'the proxy read a complete answer, not a reset' ) or diag( $r->{err} );
    is( $r->{status}, 413, 'with the status the action uses for too-large' ) or diag( $r->{head} // '' );
    like( $r->{head} // '', qr{^Content-Type:\s*application/json}mi, 'as JSON, not a proxy\'s HTML page' );
    is( $r->{json}{ok}, JSON::PP::false, 'ok is false' );
    is( $r->{json}{kind}, 'too-large', 'of kind too-large' );
    like( $r->{json}{error} // '', qr/10 MB/, 'the refusal names the limit' );
    like( $r->{json}{error} // '', qr/manager_upload_max_mb/, 'and the setting that raises it' );
    ok( !-f "$d/big" . ( 12 * $MB ) . '.mp4', 'nothing was written' );
    is( ( upload( 100 ) )->{json}{ok} ? 1 : 0, 1, 'and the worker, which read and dropped that body, serves the next upload' );
};

subtest 'a body over the relay\'s own cap, to the manager API, is a JSON refusal naming front_max_body_mb' => sub {
    spit( "$LZ/lazysite.conf", $CONF . "front_max_body_mb: 1\n" );
    my $r = upload( 3 * $MB );
    ok( !$r->{err}, 'the proxy read a complete answer, not a reset' ) or diag( $r->{err} );
    is( $r->{status}, 413, 'status 413' ) or diag( $r->{head} // '' );
    like( $r->{head} // '', qr{^Content-Type:\s*application/json}mi, 'as JSON the Files page can read' );
    is( $r->{json}{kind}, 'too-large', 'of kind too-large' ) or diag( $r->{raw} // '' );
    like( $r->{json}{error} // '', qr/1 MB/, 'naming the limit' );
    like( $r->{json}{error} // '', qr/front_max_body_mb/, 'and the setting' );

    # Another surface keeps its plain answer: only the manager API's caller reads JSON.
    my $b = 'y' x ( 3 * $MB );
    my $o = eval {
        fcgi_request( $sock,
            {   REQUEST_METHOD => 'POST', CONTENT_LENGTH => length $b, CONTENT_TYPE => 'application/octet-stream',
                REMOTE_ADDR => '198.51.100.1', HTTP_USER_AGENT => 'Mozilla/5.0 UploadTest', HTTP_HOST => 'site.test',
                DOCUMENT_ROOT => $d, SCRIPT_NAME => '/cgi-bin/lazysite-envprobe.pl',
                REDIRECT_URL => '/cgi-bin/lazysite-envprobe.pl', REQUEST_URI => '/cgi-bin/lazysite-envprobe.pl' },
            $b );
    };
    ok( $o, 'a body over the cap to another surface is also read whole by the proxy' ) or diag($@);
    like( $o->{stdout} // '', qr/^Status: 413 /m, 'and refused 413' );
    like( $o->{stdout} // '', qr{^Content-Type: text/plain}mi, 'in plain text, as before' );
    unlike( $o->{stdout} // '', qr/PROBE-RAN/, 'without running' );
    spit( "$LZ/lazysite.conf", $CONF );
};

ok( kill( 0, $pid ), 'the one worker served every request above and is still running' );
kill 'TERM', $pid;
waitpid $pid, 0;
$pid = 0;

done_testing();
