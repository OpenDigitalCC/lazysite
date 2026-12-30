#!/usr/bin/perl
# SM1519: a COOKIE-LESS static request on a site with an ACL store is decided and
# served by the pool, as a page is. A request with a session cookie keeps the
# auth wrapper.
#
# The SM223 rules sent every existing static file on a site with an ACL store to
# /cgi-bin/lazysite-auth.pl, so the engine could decide access. That wrapper is a
# CGI: it starts perl and the processor for each request (460 ms for a 184-byte
# file on edge at 0.17.7, where a page took 145 ms from the pool).
#
# The change is only safe if the pooled processor, with NO identity, decides a
# static exactly as the wrapper's anonymous path does. Part 1 is that proof, made
# on the processor itself: the same requests run through the real wrapper (no
# cookie) and through a real pool worker (FastCGI, no X-Remote-* headers), and
# the two answers are compared whole - status, Location, Content-Type,
# Cache-Control, ETag, Last-Modified, body. If they ever differ the template
# change must not stand (the pool is anonymous by design and is not widened to
# make a static pass).
#
# Part 2 drives the shipped templates through a real Apache in front of a real
# worker, with a marker in the wrapper so the ROUTE is observed, not inferred:
#
#   - no cookie: a protected file is refused (302 to sign in), a file outside
#     every rule is served, and the wrapper never ran;
#   - a session cookie: the wrapper ran, as before;
#   - a client-sent X-Remote-User gets nothing on the new route;
#   - /lazysite/ and /cgi-bin/ stay where they were.
use strict;
use warnings;
use Test::More;
use Time::HiRes qw(sleep);
use File::Path  qw(make_path);
use File::Temp ();
use POSIX      qw(dup2);
use Socket      qw(AF_UNIX SOCK_STREAM sockaddr_un);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root env_passthrough run_script run_child site_tempdir);
use MiniFcgi   qw(fcgi_request);

plan skip_all => 'FCGI.pm not installed (the pool needs it)' unless eval { require FCGI; 1 };

my $root = repo_root();
my $d    = site_tempdir();
( my $base = $d ) =~ s{/public_html\z}{};

sub spit {
    my ( $p, $t ) = @_;
    make_path( $p =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $p or die "$p: $!";
    binmode $fh;
    print {$fh} $t;
    close $fh;
    return;
}

sub lay_site {
    my ($docroot) = @_;
    spit( "$docroot/lazysite/lazysite.conf", "site_name: T\n" );
    spit( "$docroot/lazysite/auth/acls.json", '{"private":{"read":["alice"]}}' . "\n" );
    spit( "$docroot/private/brief.pdf",  'PRIVATE-PDF-BYTES' );
    spit( "$docroot/private/page.html",  '<h1>PRIVATE-PAGE</h1>' );
    spit( "$docroot/public/open.pdf",    'PUBLIC-PDF-BYTES-0123456789' );
    spit( "$docroot/public/page.html",   '<h1>PUBLIC-PAGE</h1>' );
    spit( "$docroot/index.html",         '<h1>STATIC-HOME</h1>' );
    return;
}
lay_site($d);

# ---------------------------------------------------------------------------
# Part 1: the pooled processor and the wrapper's anonymous path decide alike.
# ---------------------------------------------------------------------------
my $cgibin = "$base/cgi-bin";
make_path($cgibin);
symlink "$root/lazysite-processor.pl", "$cgibin/lazysite-processor.pl" or die "symlink: $!";

my @workers;

sub spawn {
    my ( $tag, $docroot ) = @_;
    my $sock_path = "$base/$tag.sock";
    socket( my $lsock, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!";
    bind( $lsock, sockaddr_un($sock_path) )      or die "bind: $!";
    listen( $lsock, 5 )                          or die "listen: $!";
    my $pid = fork();
    die "fork: $!" unless defined $pid;
    if ( $pid == 0 ) {
        %ENV = (
            env_passthrough(),
            DOCUMENT_ROOT              => $docroot,
            LAZYSITE_FCGI_MAX_REQUESTS => 1000,
            LAZYSITE_LOG_LEVEL         => 'WARN',
        );
        dup2( fileno($lsock), 0 ) or die "dup2: $!";
        open STDERR, '>', "$base/$tag-stderr.log" or die $!;
        exec $^X, "$root/lazysite-processor.pl";
        die "exec: $!";
    }
    close $lsock;
    push @workers, $pid;
    return $sock_path;
}

# What Apache hands either surface for a request with no REDIRECT_* (a rewrite in
# server context sets none): REQUEST_URI, the method, the address, the headers.
sub params {
    my ( $uri, %extra ) = @_;
    return {
        REQUEST_METHOD => 'GET',
        REQUEST_URI    => $uri,
        QUERY_STRING   => '',
        REMOTE_ADDR    => '198.51.100.1',
        DOCUMENT_ROOT  => $d,
        %extra,
    };
}

sub via_pool {
    my ( $sock, $uri, %extra ) = @_;
    my $r = fcgi_request( $sock, params( $uri, %extra ) );
    return $r->{stdout} // '';
}

# The wrapper, no cookie: what the SM223 rules send a request to today.
sub via_wrapper {
    my ( $uri, %extra ) = @_;
    my %p = %{ params( $uri, %extra ) };
    return run_script(
        'lazysite-auth.pl',
        env => {
            ( map { $_ => $p{$_} } keys %p ),
            LAZYSITE_PROCESSOR => "$root/lazysite-processor.pl",
            HTTP_COOKIE        => undef,
            REDIRECT_URL       => undef,
        }
    );
}

sub split_response {
    my ($raw) = @_;
    my ( $head, $body ) = split /\r?\n\r?\n/, $raw, 2;
    my @lines = split /\r?\n/, $head // '';
    my %h;
    for (@lines) { $h{ lc $1 } = $2 if /^([^:]+):\s*(.*)$/ }
    return { head => $head // '', headers => \%h, body => $body // '' };
}

my $sock = spawn( 'a', $d );
my $up   = 0;
for ( 1 .. 50 ) {
    my $o = eval { via_pool( $sock, '/public/open.pdf' ) } // '';
    if ( $o =~ /PUBLIC-PDF-BYTES/ ) { $up = 1; last }
    sleep 0.1;
}
ok( $up, 'the pool worker is up and serves a static of this site' )
    or TestHelper::cannot_run('no pool worker');

# Each case: a label, the URI, extra params, and what the answer must be (so the
# comparison cannot pass by both sides being wrong in the same way).
my $PUB = split_response( via_wrapper('/public/open.pdf') );
my $etag = $PUB->{headers}{etag} // '';
my @cases = (
    [ 'a protected file',               '/private/brief.pdf', {}, qr{\A302}, 'PRIVATE-PDF-BYTES' ],
    [ 'a protected file, clean URL',    '/private/page',      {}, qr{\A302}, 'PRIVATE-PAGE' ],
    [ 'a file outside every rule',      '/public/open.pdf',   {}, qr{\A200}, undef ],
    [ 'a clean URL outside every rule', '/public/page',       {}, qr{\A200}, undef ],
    [ 'the static home',                '/',                  {}, qr{\A200}, undef ],
    [   'a conditional GET (ETag)', '/public/open.pdf',
        { HTTP_IF_NONE_MATCH => $etag }, qr{\A304}, undef
    ],
    [   'a byte range', '/public/open.pdf',
        { HTTP_RANGE => 'bytes=0-9' }, qr{\A206}, undef
    ],
    [   'a client-sent identity, no verified cookie', '/private/brief.pdf',
        { HTTP_X_REMOTE_USER => 'alice', HTTP_X_REMOTE_GROUPS => 'staff' }, qr{\A302}, 'PRIVATE-PDF-BYTES'
    ],
    [   'the sentinel as a parameter', '/private/brief.pdf',
        { LAZYSITE_AUTH_TRUSTED => '1', HTTP_X_REMOTE_USER => 'alice' }, qr{\A302}, 'PRIVATE-PDF-BYTES'
    ],
);

for my $c (@cases) {
    my ( $label, $uri, $extra, $want_status, $must_not ) = @{$c};
    subtest "the pool decides as the wrapper's anonymous path does: $label" => sub {
        my $p = split_response( via_pool( $sock, $uri, %{$extra} ) );
        # The wrapper cannot be handed a sentinel from outside (Apache sets none),
        # so it is asked the same request without the parameters that only a
        # forged request could carry.
        my %wx = %{$extra};
        delete @wx{qw(LAZYSITE_AUTH_TRUSTED)};
        my $w = split_response( via_wrapper( $uri, %wx ) );

        my ($ps) = $p->{head} =~ /^Status:\s*(.*)$/m;
        my ($ws) = $w->{head} =~ /^Status:\s*(.*)$/m;
        like( $ws // '', $want_status, 'the wrapper answers as expected (the control)' )
            or diag( $w->{head} );
        is( $ps, $ws, 'the same status' );
        for my $h (qw(location content-type cache-control etag last-modified content-length
            content-range accept-ranges x-content-type-options)) {
            is( $p->{headers}{$h}, $w->{headers}{$h}, "the same $h" );
        }
        is( $p->{body}, $w->{body}, 'the same body' );
        unlike( $p->{body}, qr/\Q$must_not\E/, 'and the protected bytes are not in it' )
            if defined $must_not;
    };
}

kill 'TERM', @workers;
waitpid $_, 0 for @workers;
@workers = ();

# ---------------------------------------------------------------------------
# Part 2: the shipped templates, through a real Apache and a real pool worker.
# ---------------------------------------------------------------------------
my $APACHE = -x '/usr/sbin/apache2' ? '/usr/sbin/apache2' : '';
my $MODS   = '/usr/lib/apache2/modules';
SKIP: {
    skip 'apache2 not installed', 1 unless $APACHE;
    my @need = qw(rewrite headers proxy proxy_fcgi cgi mime alias authz_core env setenvif dir
        filter include mpm_prefork);
    my @gone = grep { !-f "$MODS/mod_$_.so" } @need;
    skip "apache2 modules missing: @gone", 1 if @gone;
    skip 'no curl', 1 unless system('sh -c "command -v curl >/dev/null 2>&1"') == 0;

    my $port0 = do {
        require IO::Socket::INET;
        my $s = IO::Socket::INET->new( LocalAddr => '127.0.0.1', Proto => 'tcp' ) or die 'no port';
        my $p = $s->sockport;
        close $s;
        $p;
    };
    my $n = 0;

    # Each template: where its text lives, and how a site is rendered from it.
    my @templates = (
        {   name => 'installers/apache/vhost-fcgi.conf.example',
            file => 'installers/apache/vhost-fcgi.conf.example',
            pool_sock_re => qr{/run/lazysite/__DOMAIN__\.sock},
            layout => sub {
                my ($t) = @_;
                return ( "$t/site/public_html", "$t/site/cgi-bin" );
            },
            render => sub {
                my ( $text, $t, $port, $docroot, $cgi, $sock ) = @_;
                $text =~ s{/run/lazysite/__DOMAIN__\.sock}{$sock}g;
                $text =~ s/__PORT__/$port/g;
                $text =~ s/__DOMAIN__/example.test/g;
                $text =~ s/__DOCROOT__/$docroot/g;
                $text =~ s/__CGIBIN__/$cgi/g;
                return $text;
            },
        },
        {   name => 'installers/hestia/lazysite-fcgi.tpl',
            file => 'installers/hestia/lazysite-fcgi.tpl',
            # SM1534 (ruling 341): this template's pool runs the front door and every dynamic request,
            # a session-bearing one included, is the pool's; Apache runs no CGI.
            front_door => 1,
            layout => sub {
                my ($t) = @_;
                return ( "$t/home/u/web/example.test/public_html", "$t/home/u/web/example.test/cgi-bin" );
            },
            render => sub {
                my ( $text, $t, $port, $docroot, $cgi, $sock ) = @_;
                $text =~ s{/run/lazysite/%domain%\.sock}{$sock}g;
                $text =~ s{/var/log/%web_system%/domains/}{$t/logs/}g;
                my %v = (
                    ip => '127.0.0.1', web_port => $port, domain_idn => 'example.test',
                    domain => 'example.test', alias_string => '', email => 'a@example.test',
                    docroot => $docroot, home => "$t/home", user => 'u', group => 'u',
                    web_system => 'apache2',
                );
                $text =~ s/%(\w+)%/exists $v{$1} ? $v{$1} : "%$1%"/ge;
                return $text;
            },
        },
    );

    for my $tp (@templates) {
        subtest "$tp->{name}: through a real Apache and a real pool worker" => sub {
            my $t = File::Temp::tempdir( CLEANUP => 1 );
            my ( $docroot, $cgi ) = $tp->{layout}->($t);
            make_path( $docroot, $cgi, "$t/logs" );
            lay_site($docroot);
            spit( "$docroot/lazysite/lazysite.conf", "site_name: T\n" );

            # The wrapper is a shim that leaves a mark and runs the real wrapper, so
            # the route a request took is observed.
            my $mark = "$t/wrapper-ran";
            symlink "$root/lazysite-processor.pl", "$cgi/lazysite-processor.pl" or die "symlink: $!";
            spit( "$cgi/lazysite-auth.pl",
                      "#!$^X\nopen my \$m, '>>', '$mark' or die; "
                    . "print {\$m} \"\$ENV{REQUEST_URI}\\n\"; close \$m;\n"
                    . "exec { \$^X } \$^X, '$root/lazysite-auth.pl' or die \"exec: \$!\\n\";\n" );
            chmod 0755, "$cgi/lazysite-auth.pl";

            my $port = $port0 + ++$n;
            my $psock = "$t/pool.sock";
            my $tpl = do { open my $fh, '<', "$root/$tp->{file}" or die $!; local $/; <$fh> };
            my $vhost = $tp->{render}->( $tpl, $t, $port, $docroot, $cgi, $psock );
            spit( "$t/httpd.conf", <<"CONF" );
ServerRoot "$t"
ServerName 127.0.0.1
Define APACHE_LOG_DIR $t/logs
Listen 127.0.0.1:$port
PidFile "$t/httpd.pid"
ErrorLog "$t/logs/error.log"
LoadModule mpm_prefork_module $MODS/mod_mpm_prefork.so
LoadModule authz_core_module $MODS/mod_authz_core.so
LoadModule alias_module $MODS/mod_alias.so
LoadModule mime_module $MODS/mod_mime.so
LoadModule cgi_module $MODS/mod_cgi.so
LoadModule env_module $MODS/mod_env.so
LoadModule setenvif_module $MODS/mod_setenvif.so
LoadModule dir_module $MODS/mod_dir.so
LoadModule filter_module $MODS/mod_filter.so
LoadModule include_module $MODS/mod_include.so
LoadModule headers_module $MODS/mod_headers.so
LoadModule rewrite_module $MODS/mod_rewrite.so
LoadModule proxy_module $MODS/mod_proxy.so
LoadModule proxy_fcgi_module $MODS/mod_proxy_fcgi.so
TypesConfig /etc/mime.types
$vhost
CONF

            # The worker: the real processor, listening where the template says.
            socket( my $lsock, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!";
            bind( $lsock, sockaddr_un($psock) ) or die "bind: $!";
            listen( $lsock, 5 ) or die "listen: $!";
            my $pid = fork();
            die "fork: $!" unless defined $pid;
            if ( $pid == 0 ) {
                %ENV = ( env_passthrough(), DOCUMENT_ROOT => $docroot, LAZYSITE_FCGI_MAX_REQUESTS => 1000,
                    LAZYSITE_LOG_LEVEL => 'WARN',
                    ( $tp->{front_door} ? ( LAZYSITE_FRONT_DOOR => 1, LAZYSITE_CGIBIN => $cgi ) : () ) );
                dup2( fileno($lsock), 0 ) or die "dup2: $!";
                open STDERR, '>', "$t/worker-stderr.log" or die $!;
                exec $^X, "$root/lazysite-processor.pl";
                die "exec: $!";
            }
            close $lsock;
            push @workers, $pid;

            my $apache = sub { return system( $APACHE, '-f', "$t/httpd.conf", '-k', $_[0] ) == 0 };
            my $started = $apache->('start');
            unless ($started) {
                my $err = '';
                if ( open my $fh, '<', "$t/logs/error.log" ) { local $/; $err = <$fh>; close $fh }
                kill 'TERM', $pid;
                waitpid $pid, 0;
                fail("apache2 would not start with $tp->{name}: $err");
                return;
            }

            my $fetch = sub {
                my ( $path, @h ) = @_;
                my @cmd = ( 'curl', '-s', '-i', '--max-time', '10',
                    ( map { ( '-H', $_ ) } @h ), "http://127.0.0.1:$port$path" );
                my $out = run_child( \@cmd, stderr => 'discard' )->{out};
                my $r = split_response( $out // '' );
                my ($status) = $r->{head} =~ m{\AHTTP/\S+ (\d{3})};
                $r->{status} = $status // '';
                return $r;
            };
            my $ran = sub {
                return 0 unless -f $mark;
                open my $fh, '<', $mark or return 0;
                local $/;
                my $s = <$fh>;
                close $fh;
                return $s;
            };
            my $reset = sub { unlink $mark };

            my $r0;
            for ( 1 .. 50 ) {
                $r0 = $fetch->('/public/open.pdf');
                last if $r0->{status} =~ /\d/;
                sleep 0.1;
            }

            my $COOKIE = 'Cookie: lazysite_auth=not-a-valid-session';

            $reset->();
            my $pub = $fetch->('/public/open.pdf');
            is( $pub->{status}, '200', 'no cookie: a file outside every rule is served' )
                or diag( $pub->{head} . "\n" . ( -f "$t/logs/error.log" ? do { open my $f, '<', "$t/logs/error.log"; local $/; <$f> } : '' )
                    . "\nworker stderr:\n" . ( -f "$t/worker-stderr.log" ? do { open my $f, '<', "$t/worker-stderr.log"; local $/; <$f> } : '' ) );
            like( $pub->{body}, qr/PUBLIC-PDF-BYTES/, 'with its bytes' );
            ok( !$ran->(), 'by the pool: the auth wrapper did not run' ) or diag( $ran->() );

            $reset->();
            my $priv = $fetch->('/private/brief.pdf');
            is( $priv->{status}, '302', 'no cookie: a protected file bounces to sign in' )
                or diag( $priv->{head} );
            like( $priv->{headers}{location} // '', qr{/login}, 'to the login page' );
            unlike( $priv->{body}, qr/PRIVATE-PDF-BYTES/, 'and its bytes are not served' );
            ok( !$ran->(), 'by the pool: the auth wrapper did not run' );

            $reset->();
            my $pcl = $fetch->('/private/page');
            is( $pcl->{status}, '302', 'no cookie: a protected clean URL bounces too' ) or diag( $pcl->{head} );
            unlike( $pcl->{body}, qr/PRIVATE-PAGE/, 'and is not served' );
            ok( !$ran->(), 'by the pool' );

            $reset->();
            my $open_cl = $fetch->('/public/page');
            is( $open_cl->{status}, '200', 'no cookie: a clean URL outside every rule is served' );
            like( $open_cl->{body}, qr/PUBLIC-PAGE/, 'with its bytes' );
            ok( !$ran->(), 'by the pool' );

            $reset->();
            my $home = $fetch->('/');
            is( $home->{status}, '200', 'no cookie: a static home is served' );
            like( $home->{body}, qr/STATIC-HOME/, 'with its bytes' );
            ok( !$ran->(), 'by the pool' );

            # A client-sent identity is not one. The template unsets the header; the
            # worker would ignore it besides.
            $reset->();
            my $forged = $fetch->( '/private/brief.pdf', 'X-Remote-User: alice', 'X-Remote-Groups: staff' );
            is( $forged->{status}, '302', 'a client-sent X-Remote-User opens nothing on the new route' )
                or diag( $forged->{head} );
            unlike( $forged->{body}, qr/PRIVATE-PDF-BYTES/, 'and no bytes' );
            ok( !$ran->(), 'it was the pool that refused it' );

            # With a session cookie the wrapper keeps the request, as pages do.
            $reset->();
            my $withc = $fetch->( '/public/open.pdf', $COOKIE );
            is( $withc->{status}, '200', 'a session cookie: the file is served' );
            if ( $tp->{front_door} ) { ok( !$ran->(), 'by the pool, in the worker: no CGI wrapper runs (SM1534)' ) }
            else { like( $ran->() || '', qr{/public/open\.pdf}, 'by the auth wrapper, as before' ) }
            for my $h (qw(content-type cache-control etag last-modified accept-ranges)) {
                is( $pub->{headers}{$h}, $withc->{headers}{$h}, "the same $h by either route" );
            }
            is( $pub->{body}, $withc->{body}, 'and the same body' );

            $reset->();
            my $pc = $fetch->( '/private/brief.pdf', $COOKIE );
            is( $pc->{status}, '302', 'a (bad) session cookie on a protected file: refused as before' );
            unlike( $pc->{body}, qr/PRIVATE-PDF-BYTES/, 'no bytes' );
            if ( $tp->{front_door} ) { ok( !$ran->(), 'by the pool, in the worker: no CGI wrapper runs (SM1534)' ) }
            else { like( $ran->() || '', qr{/private/brief\.pdf}, 'by the auth wrapper' ) }

            # What stays out: the engine tree and the script surface.
            $reset->();
            my $conf = $fetch->('/lazysite/lazysite.conf');
            unlike( $conf->{body}, qr/site_name/, '/lazysite/ is not served' );
            # SM1685: the template's own first rewrite rule answers 404 for the engine tree, on
            # every template and with an ACL store, before any rule that routes to the wrapper or
            # the pool. (Before it, a non-pooled template sent the file to the wrapper, which
            # refused it, and a pooled one had the front door refuse it in the worker.)
            is( $conf->{status}, '404', '/lazysite/ is answered 404 by the template\'s own rule (SM1685)' );
            ok( !$ran->(), 'and neither the auth wrapper nor the pool is reached for it' );

            $reset->();
            $fetch->('/cgi-bin/lazysite-auth.pl');
            like( $ran->() || '', qr{/cgi-bin/lazysite-auth\.pl},
                $tp->{front_door} ? '/cgi-bin/ is the pool\'s: the front door relays the wrapper surface (SM1534)' : '/cgi-bin/ is still the CGI' );

            $apache->('stop');
            kill 'TERM', $pid;
            waitpid $pid, 0;
            @workers = ();
        };
    }
}

kill 'TERM', @workers;
waitpid $_, 0 for @workers;

done_testing();
