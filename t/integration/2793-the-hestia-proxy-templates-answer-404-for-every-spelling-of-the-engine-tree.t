#!/usr/bin/perl
# SM1685: the Hestia nginx proxy templates (lazysite-proxy.tpl and .stpl) answer 404 for
# every spelling of the engine tree, behind a REAL nginx.
#
# t/integration/42 asks one path of the tpl; this asks the spellings the owner's ruling
# names, of both templates, with a small origin standing where Apache is. The origin
# answers 200 for two pages and 404 for anything else and marks its answers with
# `X-Layer: origin`, so a spelling the guard does not match (it goes on to the origin)
# is told from one the guard answered itself. Nothing but the guard may answer the tree
# with a 404 of its own or let it through to a 200.
#
# For each spelling: the status is 404 (never 200, 301, 302, 403 or 502), there is no
# Location header, the body names neither the engine nor a file-system path, and the
# whole answer is the stock one (see below). An ordinary page, a static file and /lazysite-notes (a page whose
# name only starts with the word) are answered as they were.
#
# The body of the guard's 404 is nginx's stock not-found page. That page names nginx's
# version unless the host sets `server_tokens off`, which is the host's setting; the
# templates do not set it and nothing is added to them. So the property asserted is that
# the guard's answer is INDISTINGUISHABLE from a 404 nginx gives by itself (a fixture
# location answers one): same status, same header names and values (Date and Connection
# apart), same body.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Basename qw(dirname);
use IO::Socket::INET;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper    qw(repo_root site_tempdir);
use NginxHarness  qw(nginx_bin render write_conf free_port http_get start_nginx stop_nginx);
use ApacheHarness qw(make_certs);

my $NGINX = nginx_bin();
plan skip_all => 'nginx not installed (apt install nginx-light to run this)' unless $NGINX;

my $root = repo_root();

sub spit {
    my ( $p, $t ) = @_;
    make_path( dirname($p) );
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $t;
    close $fh;
    return;
}

my @SPELLINGS = (
    [ 'bare name',                       '/lazysite' ],
    [ 'the directory',                   '/lazysite/' ],
    [ 'a config file',                   '/lazysite/lazysite.conf' ],
    [ 'a store file',                    '/lazysite/auth/users' ],
    [ 'encoded first letter',            '/%6cazysite/x' ],
    [ 'encoded first letter, capital',   '/%6Cazysite/x' ],
    [ 'encoded inner letter',            '/laz%79site/x' ],
    [ 'doubled leading slash',           '//lazysite/x' ],
    [ 'dot-dot then doubled slash',      '/x/..//lazysite/x' ],
    [ 'dot segment',                     '/./lazysite/x' ],
    [ 'dot-dot segment',                 '/x/../lazysite/x' ],
    [ 'encoded slash after the name',    '/lazysite%2fx' ],
    [ 'capital letters',                 '/LAZYSITE/x' ],
    [ 'double-encoded first letter',     '/%256cazysite/x' ],
    [ 'with a query string',             '/lazysite/x?y=1' ],
    [ 'absolute-URI request line',       'ABSURI' ],
    [ 'doubled slash after the name',    '/lazysite//' ],
    [ 'dot segment before the name',     '/.//lazysite' ],
    [ 'a PUT to the tree',               '/lazysite/x', 'PUT' ],
    [ 'a PROPFIND to the tree',          '/lazysite/x', 'PROPFIND' ],
);

# Names that only look like the tree: NOT caught by the guard, so they reach the origin, which
# answers its own 404. They must be the origin's answer, not the guard's.
my @NOT_CAUGHT = (
    [ 'a trailing dot',                  '/lazysite.' ],
    [ 'a semicolon',                     '/lazysite;x' ],
    [ 'an encoded space',                '/lazysite%20' ],
    [ 'an encoded backslash',            '/lazysite%5cx' ],
    [ 'a longer name',                   '/lazysite-old/' ],
    [ 'the name below another folder',   '/x/lazysite/' ],
);

# The origin: a forked listener, plain or TLS. Returns its pid.
sub start_origin {
    my ( $port, %tls ) = @_;
    my $l;
    if (%tls) {
        require IO::Socket::SSL;
        $l = IO::Socket::SSL->new(
            LocalAddr => '127.0.0.1', LocalPort => $port, Listen => 20, ReuseAddr => 1,
            SSL_cert_file => $tls{crt}, SSL_key_file => $tls{key},
        ) or die "origin listen: $!";
    }
    else {
        $l = IO::Socket::INET->new( LocalAddr => '127.0.0.1', LocalPort => $port, Proto => 'tcp', Listen => 20, ReuseAddr => 1 )
            or die "origin listen: $!";
    }
    my $pid = fork();
    die "fork: $!" unless defined $pid;
    if ( !$pid ) {
        while ( my $c = $l->accept ) {
            my $in = '';
            while ( $in !~ /\r?\n\r?\n/ ) {
                my $n = sysread( $c, my $buf, 4096 );
                last unless $n;
                $in .= $buf;
            }
            my ($u) = $in =~ m{\A\S+\s+(\S+)};
            $u //= '';
            $u =~ s/\?.*//s;
            my ( $st, $body ) = $u =~ m{\A/(?:about|lazysite-notes)\z} ? ( '200 OK', "PAGE-BODY\n" ) : ( '404 Not Found', "Not found\n" );
            print {$c} "HTTP/1.0 $st\r\nContent-Type: text/plain\r\nX-Layer: origin\r\nContent-Length: " . length($body) . "\r\nConnection: close\r\n\r\n$body";
            close $c;
        }
        exit 0;
    }
    close $l;
    return $pid;
}

my $T = dirname( dirname( site_tempdir() ) );
my $n = 0;

for my $ext (qw(tpl stpl)) {
    subtest "installers/hestia/lazysite-proxy.$ext" => sub {
        my $tls = $ext eq 'stpl' ? 1 : 0;
        if ($tls) {
            eval { require IO::Socket::SSL; 1 } or plan skip_all => 'IO::Socket::SSL is not installed, so the SSL template cannot be asked';
        }
        my $prefix = "$T/n" . ++$n;
        my $doc    = "$prefix/docroot";
        make_path( "$doc/lazysite/auth", "$prefix/logs", "$prefix/home/siteuser/conf/web/lazysite.test" );
        spit( "$doc/static.txt",             "STATIC-FILE\n" );
        spit( "$doc/lazysite/lazysite.conf", "SECRET-CONF-BYTES\n" );
        spit( "$doc/lazysite/auth/users",    "SECRET-USERS-BYTES\n" );

        my $port   = free_port();
        my $origin = free_port();
        my ( $crt, $key ) = ( '', '' );
        if ($tls) {
            make_certs( "$prefix/certs", 'lazysite.test' );
            ( $crt, $key ) = ( "$prefix/certs/lazysite.test.crt", "$prefix/certs/lazysite.test.key" );
        }
        my $conf = render(
            "$root/installers/hestia/lazysite-proxy.$ext",
            '%ip%'               => '127.0.0.1',
            '%proxy_port%'       => $port,
            '%proxy_ssl_port%'   => $port,
            '%web_port%'         => $origin,
            '%web_ssl_port%'     => $origin,
            '%domain_idn%'       => 'lazysite.test',
            '%alias_idn%'        => 'www.lazysite.test',
            '%domain%'           => 'lazysite.test',
            '%docroot%'          => $doc,
            '%sdocroot%'         => $doc,
            '%home%'             => "$prefix/home",
            '%user%'             => 'siteuser',
            '%web_system%'       => 'apache2',
            '%proxy_extensions%' => 'jpg|jpeg|png|pdf|txt|gz|xml|md',
            '%ssl_pem%'          => $crt,
            '%ssl_key%'          => $key,
            '%%LOGDIR%%'         => "$prefix/logs/",
        );
        unlike( $conf, qr/%\w+%/, 'every placeholder of the template was filled in' ) or diag join ' ', $conf =~ /(%\w+%)/g;
        # The fixture's own not-found: one location, ahead of the template's guard, that nginx
        # answers by itself (the reference for "indistinguishable from nginx's own 404").
        $conf =~ s{(\n[ \t]*location \^~ /lazysite/ \{)}{\n    location = /fixture-own-not-found { return 404; }$1};
        like( $conf, qr{location = /fixture-own-not-found}, 'the fixture\'s own not-found location is in the rendered block' );
        write_conf( $prefix, $conf, hestia => 1 );

        my $opid = start_origin( $origin, $tls ? ( crt => $crt, key => $key ) : () );
        my ( $rc, $out ) = start_nginx( $NGINX, $prefix );
        if ($rc) {
            fail('nginx would not start with the shipped template');
            diag $out;
            kill 'TERM', $opid;
            return;
        }
        my $ok = eval {
            my %o = ( $tls ? ( tls => 1 ) : () );
            my $up = 0;
            for ( 1 .. 50 ) {
                ($up) = http_get( $port, '/static.txt', %o );
                last if $up;
                select( undef, undef, undef, 0.1 );
            }
            ok( $up, 'the server answers' ) or die "no answer\n";

            my ( $st, $body ) = http_get( $port, '/static.txt', %o );
            is( $st, 200, 'a static file answers 200' );
            like( $body, qr/STATIC-FILE/, 'with its bytes' );
            ( $st, $body ) = http_get( $port, '/about', %o );
            is( $st, 200, 'an ordinary page answers 200 (from the origin)' ) or diag $body;
            like( $body, qr/PAGE-BODY/, 'with the origin\'s page' );
            ( $st, $body ) = http_get( $port, '/lazysite-notes', %o );
            is( $st, 200, '/lazysite-notes (a page whose name only starts with the word) is not caught by the guard' ) or diag $body;
            like( $body, qr/PAGE-BODY/, 'it is the origin\'s page' );

            # THE REFERENCE ANSWERS. The body of a 404 nginx writes itself is nginx's stock
            # not-found page, and it names the version unless the host sets `server_tokens off`;
            # the templates do not and nothing is added to them. What matters is that the guard's
            # answer is that page and nothing else: indistinguishable from nginx's own not-found.
            #  - the server's own: a fixture location (put into the rendered server block, no
            #    template rule involved) that answers 404 by itself;
            #  - the origin's: a path no page answers, for the spellings that reach the origin.
            my @ref_server = http_get( $port, '/fixture-own-not-found', %o );
            my @ref_origin = http_get( $port, '/no-such-page',          %o );
            is( $ref_server[0], 404, 'the reference: nginx\'s own not-found answers 404' );
            is( $ref_origin[0], 404, 'the reference: the origin\'s not-found answers 404' );

            for my $sp (@SPELLINGS) {
                my ( $label, $target, $method ) = @$sp;
                $target = "http://lazysite.test:$port/lazysite/x" if $target eq 'ABSURI';
                my ( $code, $b, $hdr ) = http_get( $port, $target, %o, method => $method || 'GET' );
                my $layer = ( $hdr->{'x-layer'} // '' ) eq 'origin' ? 'the origin\'s 404' : 'the guard';
                is( $code, 404, "$label ($target): 404, answered by $layer" ) or diag "body: $b";
                ok( !exists $hdr->{location}, "$label: no Location header" ) or diag "Location: $hdr->{location}";
                my @bad;
                push @bad, 'the word lazysite' if $b =~ /lazysite/i;
                push @bad, 'a file-system path' if index( $b, $prefix ) >= 0 || $b =~ m{(?:^|[\s"'(=<>])/(?:srv|home|usr|var|etc|tmp|opt|root|run)/};
                push @bad, 'a canary file\'s bytes' if $b =~ /SECRET-(?:CONF|USERS)-BYTES/;
                ok( !@bad, "$label: the body names " . ( @bad ? join( ', ', @bad ) : 'nothing it should not' ) ) or diag "body: $b";

                # Indistinguishable from the reference of the layer that answered: the same status,
                # the same header names and values (Date and Connection apart) and the same body.
                my $origin  = ( $hdr->{'x-layer'} // '' ) eq 'origin';
                my $ref     = $origin ? \@ref_origin : \@ref_server;
                my $refname = $origin ? "the origin's own not-found" : "nginx's own not-found";
                my %ha      = %$hdr;
                my %hb      = %{ $ref->[2] || {} };
                delete @ha{qw(date connection)};
                delete @hb{qw(date connection)};
                ok( $code == $ref->[0] && $b eq $ref->[1] && join( "\n", map { "$_: $ha{$_}" } sort keys %ha ) eq join( "\n", map { "$_: $hb{$_}" } sort keys %hb ),
                    "$label: the answer is the stock one, the same as $refname" )
                    or diag explain { got => [ $code, \%ha, $b ], want => [ $ref->[0], \%hb, $ref->[1] ] };
            }

            # Names that only look like the tree are not caught: the origin answers them, with its own 404.
            for my $sp (@NOT_CAUGHT) {
                my ( $label, $target ) = @$sp;
                my ( $code, $b, $hdr ) = http_get( $port, $target, %o );
                is( $code, 404, "$label ($target): 404" ) or diag "body: $b";
                is( $hdr->{'x-layer'} // '', 'origin', "$label: not caught by the guard, the origin's own answer" ) or diag "body: $b";
                ok( !exists $hdr->{location}, "$label: no Location header" );
            }
            1;
        };
        my $err = $@;
        stop_nginx( $NGINX, $prefix );
        kill 'TERM', $opid;
        waitpid $opid, 0;
        die $err unless $ok;
    };
}

done_testing();
