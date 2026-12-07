#!/usr/bin/perl
# SM1541: A `?v=<hash>` STATIC ADDRESS GETS THE YEAR-LONG CACHE ON EVERY SERVING
# PATH THE ENGINE ANSWERS, AND THE PATHS A WEB SERVER ANSWERS ARE NAMED.
#
# SM1533 built the rule into the processor (0.17.10): a static file asked for
# with `?v=` the first 12 hex characters of its own SHA-256 is `public,
# max-age=31536000, immutable`; any other `?v=`, and none, keeps `no-cache,
# must-revalidate`; a protected file is never `public`. A site on 0.17.9-25 saw
# `no-cache` on every address because that engine predates it. This test is the
# trace of what answers on each path of the SHIPPED vhosts, observed through a
# real pool worker and real web servers rather than read from the processor:
#
#   engine answers (every request, or every request on a site with an ACL store):
#     - the pool worker alone (the front door, as the one-rule vhosts and the
#       container's nginx reach it);
#     - nginx, vhost-one-rule-pool.conf.example (all to the pool);
#     - nginx, vhost-fcgi.conf.example, on a site WITH an ACL store;
#     - Apache, installers/hestia/lazysite-fcgi.tpl, on a site WITH an ACL store.
#   the web server answers the file itself (a site with NO ACL store):
#     - nginx, vhost-fcgi.conf.example; Apache, lazysite-fcgi.tpl. A web server
#       cannot compare a hash: it sends its own validators and no year-long
#       `immutable`, whatever the `?v=` is.
#
# On every engine-answered path: a matching `?v=` is immutable; a stale `?v=` and
# no `?v=` are not; a changed file's old address is not and its new one is; and a
# protected file is never `public`, with a matching `?v=` or without one.
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path);
use File::Temp  ();
use Digest::SHA qw(sha256_hex);
use POSIX       qw(dup2);
use Socket      qw(AF_UNIX SOCK_STREAM sockaddr_un);
use Time::HiRes qw(sleep);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper   qw(repo_root env_passthrough site_tempdir);
use MiniFcgi     qw(fcgi_request);
use NginxHarness qw(nginx_bin render write_conf free_port http_get start_nginx stop_nginx);

plan skip_all => 'FCGI.pm not installed (the pool needs it)' unless eval { require FCGI; 1 };

my $root = repo_root();
$SIG{ALRM} = sub { die "t/integration/845: over its 300 s deadline\n" };
alarm 300;

my $IMMUTABLE  = 'public, max-age=31536000, immutable';
my $REVALIDATE = 'no-cache, must-revalidate';
my $APP_JS     = "console.log('app');\n";
my $APP_JS2    = "console.log('app, changed and longer');\n";

sub spit {
    my ( $p, $t ) = @_;
    make_path( $p =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $p or die "$p: $!";
    binmode $fh;
    print {$fh} $t;
    close $fh;
    return;
}
sub h12 { return substr( sha256_hex( $_[0] ), 0, 12 ) }

my @workers;
my @servers;    # [ kind, prefix ] to stop

END {
    stop_nginx( $_->[1], $_->[2] ) for grep { $_->[0] eq 'nginx' } @servers;
    kill 'TERM', @workers if @workers;
    waitpid $_, 0 for @workers;
}

# One site: a docroot, a cgi-bin beside it, a pool worker running the front door.
sub make_site {
    my ( $tag, $acl ) = @_;
    my $doc = site_tempdir();    # one level down, so the siblings are cleaned up with it
    ( my $base = $doc ) =~ s{/public_html\z}{};
    my $cgi = "$base/cgi-bin";
    make_path($cgi);
    spit( "$doc/lazysite/lazysite.conf",   "site_name: T\n" );
    spit( "$doc/lazysite/auth/acls.json",  '{"private":{"read":["alice"]}}' . "\n" ) if $acl;
    spit( "$doc/shop/assets/app.js",       $APP_JS );
    spit( "$doc/private/assets/app.js",    $APP_JS );
    symlink "$root/lazysite-processor.pl", "$cgi/lazysite-processor.pl" or die "symlink: $!";
    symlink "$root/lazysite-auth.pl",      "$cgi/lazysite-auth.pl"      or die "symlink: $!";

    my $sock = "$base/pool.sock";
    socket( my $lsock, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!";
    bind( $lsock, sockaddr_un($sock) ) or die "bind: $!";
    listen( $lsock, 5 ) or die "listen: $!";
    my $pid = fork();
    die "fork: $!" unless defined $pid;
    if ( $pid == 0 ) {
        %ENV = (
            env_passthrough(),
            DOCUMENT_ROOT              => $doc,
            LAZYSITE_FCGI_MAX_REQUESTS => 1000,
            LAZYSITE_LOG_LEVEL         => 'WARN',
            LAZYSITE_FRONT_DOOR        => 1,
            LAZYSITE_CGIBIN            => $cgi,
        );
        dup2( fileno($lsock), 0 ) or die "dup2: $!";
        open STDERR, '>', "$base/$tag-worker-stderr.log" or die $!;
        exec $^X, "$root/lazysite-processor.pl";
        die "exec: $!";
    }
    close $lsock;
    push @workers, $pid;
    return { base => $base, doc => $doc, cgi => $cgi, sock => $sock, pid => $pid };
}

# A fetcher over the pool socket alone: ( status, headers (lower-cased), body ).
sub pool_fetcher {
    my ($site) = @_;
    return sub {
        my ($uri) = @_;
        my ( $path, $query ) = split /\?/, $uri, 2;
        my $r = fcgi_request(
            $site->{sock},
            {   REQUEST_METHOD => 'GET',
                REQUEST_URI    => $uri,
                REDIRECT_URL   => $path,
                QUERY_STRING   => $query // '',
                REMOTE_ADDR    => '198.51.100.1',
                DOCUMENT_ROOT  => $site->{doc},
            }
        );
        return parse_cgi( $r->{stdout} // '' );
    };
}

sub parse_cgi {
    my ($raw) = @_;
    my ( $head, $body ) = split /\r?\n\r?\n/, $raw, 2;
    my %h;
    for my $l ( split /\r?\n/, $head // '' ) { $h{ lc $1 } = $2 if $l =~ /\A([^:]+):\s*(.*)\z/ }
    my ($st) = ( $h{status} // '' ) =~ /\A(\d+)/;
    return ( $st // 200, \%h, $body // '' );
}

sub wait_up {
    my ( $fetch, $uri ) = @_;
    for ( 1 .. 80 ) {
        my ($st) = eval { $fetch->($uri) };
        return 1 if $st && $st =~ /\A[23]/;
        sleep 0.1;
    }
    return 0;
}

# The engine-answered contract, asked of any fetcher.
sub engine_contract {
    my ( $site, $fetch, %o ) = @_;
    my $v = h12($APP_JS);

    my ( $s, $h ) = $fetch->("/shop/assets/app.js?v=$v");
    is( $s, 200, 'a matching ?v=: served' );
    is( $h->{'cache-control'}, $IMMUTABLE, 'a matching ?v= is kept a year' );
    ok( exists $h->{'x-frame-options'}, 'by the engine (its security headers are on it)' );

    for my $q ( 'v=deadbeefdead', "v=${v}0", 'v=1', 'v=' ) {
        ( undef, $h ) = $fetch->("/shop/assets/app.js?$q");
        is( $h->{'cache-control'}, $REVALIDATE, "?$q keeps $REVALIDATE" );
    }
    ( undef, $h ) = $fetch->('/shop/assets/app.js');
    is( $h->{'cache-control'}, $REVALIDATE, 'no ?v= keeps the revalidating header' );

    if ( $o{acl} ) {
        for my $uri ( "/private/assets/app.js?v=$v", '/private/assets/app.js' ) {
            my ( $ps, $ph, $pb ) = $fetch->($uri);
            unlike( $ph->{'cache-control'} // '', qr/public|immutable|max-age=31536000/, "protected $uri: never public" );
            isnt( $ps, 200, "protected $uri: not served to a visitor with no identity" );
            unlike( $pb, qr/console\.log/, 'and its bytes are not in the answer' );
        }
    }

    # A changed file is a new address: the old hash is revalidated, the new one kept.
    spit( "$site->{doc}/shop/assets/app.js", $APP_JS2 );
    ( undef, $h ) = $fetch->("/shop/assets/app.js?v=$v");
    is( $h->{'cache-control'}, $REVALIDATE, 'a changed file: its old ?v= is revalidated' );
    ( undef, $h ) = $fetch->( '/shop/assets/app.js?v=' . h12($APP_JS2) );
    is( $h->{'cache-control'}, $IMMUTABLE, 'and its new hash is kept a year' );
    spit( "$site->{doc}/shop/assets/app.js", $APP_JS );    # for the next path
    return;
}

# What a web server that answers the file itself sends: never the engine's.
sub direct_contract {
    my ( $fetch, $what ) = @_;
    my $v = h12($APP_JS);
    for my $q ( "v=$v", 'v=deadbeefdead', '' ) {
        my ( $s, $h, $b ) = $fetch->( '/shop/assets/app.js' . ( length $q ? "?$q" : '' ) );
        is( $s, 200, "$what: ?$q is served" );
        is( $b, $APP_JS, "$what: with the file's bytes" );
        ok( !exists $h->{'x-frame-options'}, "$what: by the web server, not the engine, which adds its security headers (?$q)" );
        unlike( $h->{'cache-control'} // '', qr/immutable/,
            "$what: no year-long immutable, a web server cannot compare a hash (?$q)" );
    }
    return;
}

# ---------------------------------------------------------------------------
# 1. The pool worker, on a site with an ACL store and on one without.
# ---------------------------------------------------------------------------
my $acl_site   = make_site( 'acl',   1 );
my $plain_site = make_site( 'plain', 0 );
my $acl_pool   = pool_fetcher($acl_site);
ok( wait_up( $acl_pool, '/shop/assets/app.js' ), 'the pool worker (site with an ACL store) is up' ) or TestHelper::cannot_run('no worker');

# install.pl lays lazysite/auth/acls.json on EVERY site it installs (0660, empty
# until something is protected), so "a site with an ACL store" is every installed
# site, and the engine answers its statics. A site with no store at all is one
# nobody installed; the web server answers it, and the processor itself serves a
# docroot static only for a site that has a store (processor SM223 gate), so the
# pool is not asked here without one.
subtest 'the pool worker, a site with an ACL store' => sub { engine_contract( $acl_site, $acl_pool, acl => 1 ) };

# ---------------------------------------------------------------------------
# 2. nginx.
# ---------------------------------------------------------------------------
my $NGINX = nginx_bin();
SKIP: {
    skip 'nginx not installed', 5 unless $NGINX;

    my $n = 0;
    my $serve = sub {
        my ( $tpl, $site, %extra ) = @_;
        my $prefix = File::Temp::tempdir( CLEANUP => 1 );
        my $port   = free_port();
        my $conf   = render(
            "$root/installers/nginx/$tpl",
            "unix:/run/lazysite/__DOMAIN__.sock" => "unix:$site->{sock}",
            '__DOMAIN__'  => 'lazysite.test',
            '__DOCROOT__' => $site->{doc},
            '__CGIBIN__'  => $site->{cgi},
            '__PORT__'    => $port,
            '%%LOGDIR%%'  => "$prefix/logs/",
        );
        write_conf( $prefix, $conf );
        my ( $rc, $out ) = start_nginx( $NGINX, $prefix );
        push @servers, [ 'nginx', $NGINX, $prefix ] if $rc == 0;
        return ( $rc, $out, sub { my ($u) = @_; my ( $s, $b, $h ) = http_get( $port, $u ); return ( $s, $h, $b ) } );
    };

    subtest 'nginx, vhost-one-rule-pool.conf.example: every request is the pool\'s' => sub {
        my ( $rc, $out, $fetch ) = $serve->( 'vhost-one-rule-pool.conf.example', $acl_site );
        is( $rc, 0, 'nginx starts with the shipped vhost' ) or diag $out;
        engine_contract( $acl_site, $fetch, acl => 1 );
    };
    subtest 'nginx, vhost-fcgi.conf.example, a site WITH an ACL store: the pool answers' => sub {
        my ( $rc, $out, $fetch ) = $serve->( 'vhost-fcgi.conf.example', $acl_site );
        is( $rc, 0, 'nginx starts with the shipped vhost' ) or diag $out;
        engine_contract( $acl_site, $fetch, acl => 1 );
    };
    subtest 'nginx, vhost-fcgi.conf.example, a site with NO ACL store: nginx answers the file' => sub {
        my ( $rc, $out, $fetch ) = $serve->( 'vhost-fcgi.conf.example', $plain_site );
        is( $rc, 0, 'nginx starts' ) or diag $out;
        direct_contract( $fetch, 'nginx try_files' );
    };
    subtest 'nginx, vhost-cgi.conf.example, a site with NO ACL store: nginx answers the file' => sub {
        my ( $rc, $out, $fetch ) = $serve->( 'vhost-cgi.conf.example', $plain_site );
        is( $rc, 0, 'nginx starts' ) or diag $out;
        direct_contract( $fetch, 'nginx try_files (CGI vhost)' );
    };
    pass('nginx done');
}

# ---------------------------------------------------------------------------
# 3. Apache, the Hestia pool template.
# ---------------------------------------------------------------------------
my $APACHE = -x '/usr/sbin/apache2' ? '/usr/sbin/apache2' : '';
my $MODS   = '/usr/lib/apache2/modules';
SKIP: {
    skip 'apache2 not installed', 2 unless $APACHE;
    my @need = qw(rewrite headers proxy proxy_fcgi cgi mime alias authz_core env setenvif dir
        filter include mpm_prefork);
    my @gone = grep { !-f "$MODS/mod_$_.so" } @need;
    skip "apache2 modules missing: @gone", 2 if @gone;

    my $port0 = free_port();
    my $k     = 0;
    for my $case ( [ 'a site WITH an ACL store: the pool answers', $acl_site, 1 ],
        [ 'a site with NO ACL store: Apache answers the file', $plain_site, 0 ] )
    {
        my ( $label, $site, $acl ) = @{$case};
        subtest "Apache, installers/hestia/lazysite-fcgi.tpl, $label" => sub {
            my $t     = File::Temp::tempdir( CLEANUP => 1 );
            my $docroot = $site->{doc};
            make_path("$t/logs");
            my $port = $port0 + 1 + $k++;
            my $tpl  = do { open my $fh, '<', "$root/installers/hestia/lazysite-fcgi.tpl" or die $!; local $/; <$fh> };
            $tpl =~ s{/run/lazysite/%domain%\.sock}{$site->{sock}}g;
            $tpl =~ s{/var/log/%web_system%/domains/}{$t/logs/}g;
            my %v = (
                ip => '127.0.0.1', web_port => $port, domain_idn => 'example.test',
                domain => 'example.test', alias_string => '', email => 'a@example.test',
                docroot => $docroot, home => "$t/home", user => 'u', group => 'u',
                web_system => 'apache2',
            );
            $tpl =~ s/%(\w+)%/exists $v{$1} ? $v{$1} : "%$1%"/ge;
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
$tpl
CONF
            my $apache = sub { return system( $APACHE, '-f', "$t/httpd.conf", '-k', $_[0] ) == 0 };
            unless ( $apache->('start') ) {
                fail('apache2 would not start with the shipped template');
                return;
            }
            my $fetch = sub { my ($u) = @_; my ( $s, $b, $h ) = http_get( $port, $u ); return ( $s, $h, $b ) };
            for ( 1 .. 50 ) { my ($s) = $fetch->('/shop/assets/app.js'); last if $s; sleep 0.1 }
            if   ($acl) { engine_contract( $site, $fetch, acl => 1 ) }
            else        { direct_contract( $fetch, 'Apache' ) }
            $apache->('stop');
        };
    }
}

done_testing();
