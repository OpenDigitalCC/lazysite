#!/usr/bin/perl
# SM1685: every shipped Apache template that guards the engine tree answers 404 for
# every spelling of it, behind a REAL Apache.
#
# t/lint/2790 pins the directive by text. This asks a running Apache, because what a
# RewriteRule is matched against (the path as sent, or decoded and merged) is a fact
# about the server, and the 0.17.23 edge test found a 403 where the front door's
# answer is a 404. Each template is rendered the way Hestia renders it (its %name%
# placeholders; the examples' __NAME__ ones), started on a free port of its own, and
# asked for the engine tree in every spelling the owner's ruling covers.
#
# The engine is a stub that answers 200 for two pages and 404 for anything else, and
# marks its answers with `X-Layer: engine`. A spelling that reaches it and gets its
# 404 is a 404 and passes; the test name says which layer answered. A pooled template
# (lazysite-fcgi, the fcgi example) is backed by a small FastCGI responder with the
# same answers, standing where the pool's socket is.
#
# For each spelling: the status is 404 (never 200, 301, 302 or 403), there is no
# Location header, and the body names neither the engine, a file-system path nor the
# server's version. An ordinary page, a static file and /lazysite-notes (a page whose
# name only starts with the word) are answered as they were.
#
# A spelling that cannot be 404 by construction is NOT weakened here: it fails, and
# the failure is the finding.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Basename qw(dirname);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper    qw(repo_root site_tempdir);
use NginxHarness  qw(free_port http_get);
use ApacheHarness qw(apache_bin start_apache_conf stop_apache_conf);

my $root   = repo_root();
my $apache = apache_bin();
plan skip_all => 'apache2 not installed' unless $apache;
my $MODS = '/usr/lib/apache2/modules';
for my $m (qw(mpm_event authz_core authz_host alias mime dir rewrite headers setenvif proxy proxy_fcgi cgid include)) {
    plan skip_all => "apache module $m not found" unless -f "$MODS/mod_$m.so";
}

sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; my $s = <$fh>; close $fh; return $s }

sub spit {
    my ( $p, $t, $mode ) = @_;
    make_path( dirname($p) );
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $t;
    close $fh;
    chmod $mode, $p if $mode;
    return;
}

# The stub engine, as a CGI and as the FastCGI responder's rule.
my $PAGES = qr{\A/(?:about|lazysite-notes)\z};
my $CGI   = <<'CGI';
#!/usr/bin/perl
my $u = $ENV{REQUEST_URI} // '';
$u =~ s/\?.*//s;
if ( $u =~ m{\A/(?:about|lazysite-notes)\z} ) {
    print "Status: 200 OK\r\nContent-Type: text/plain\r\nX-Layer: engine\r\n\r\nPAGE-BODY\n";
}
else {
    print "Status: 404 Not Found\r\nContent-Type: text/plain\r\nX-Layer: engine\r\n\r\nNot found\n";
}
CGI

# The engine tree in every spelling the ruling names. Each is sent as the request target.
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
    [ 'encoded slash after the name (answered by Apache core before any rule: AllowEncodedSlashes Off)', '/lazysite%2fx' ],
    [ 'capital letters (not matched, reaches the engine)',                 '/LAZYSITE/x' ],
    [ 'double-encoded first letter (not matched, reaches the engine)',     '/%256cazysite/x' ],
    [ 'with a query string',             '/lazysite/x?y=1' ],
    [ 'absolute-URI request line',       'ABSURI' ],
    [ 'doubled slash after the name',    '/lazysite//' ],
    [ 'dot segment before the name',     '/.//lazysite' ],
    [ 'a PUT to the tree',               '/lazysite/x', 'PUT' ],
    [ 'a PROPFIND to the tree',          '/lazysite/x', 'PROPFIND' ],
);

# Names that only look like the tree: NOT caught by the guard, so they reach the engine (the stub),
# which answers its own 404. They must be the engine's answer, not the guard's.
my @NOT_CAUGHT = (
    [ 'a trailing dot',                  '/lazysite.' ],
    [ 'a semicolon',                     '/lazysite;x' ],
    [ 'an encoded space',                '/lazysite%20' ],
    [ 'an encoded backslash',            '/lazysite%5cx' ],
    [ 'a longer name',                   '/lazysite-old/' ],
    [ 'the name below another folder',   '/x/lazysite/' ],
);

# Every shipped Apache template that guards the tree. kind: hestia (%name%) or example (__NAME__).
my @TEMPLATES = (
    ( map { [ "installers/hestia/$_", 'hestia' ] } qw(
        lazysite-app.tpl lazysite-app.stpl lazysite-cgi.tpl lazysite-cgi.stpl
        lazysite-fcgi.tpl lazysite-fcgi.stpl lazysite.tpl lazysite.stpl ) ),
    ( map { [ "installers/apache/$_", 'example' ] } qw( vhost-cgi.conf.example vhost-fcgi.conf.example ) ),
);

my $T = dirname( dirname( site_tempdir() ) );    # one scratch tree for the whole file
my $n = 0;

# Render a template for one run: placeholders filled, SSL lines dropped (the fixture is plain
# HTTP on one port), log paths moved under the scratch tree, the pool's socket pointed at ours.
sub render {
    my ( $rel, $kind, $d, $port, $sock ) = @_;
    my $t = slurp("$root/$rel");
    $t =~ s/^[ \t]*(?:%ssl_ca_str%)?SSL\w+\b[^\n]*\n//mg;
    my $doc = "$d/h/u/web/site.test/public_html";
    my %h   = (
        ip => '127.0.0.1', web_port => $port, web_ssl_port => $port, domain_idn => 'site.test',
        domain => 'site.test', alias_string => '', email => 'webmaster@site.test',
        docroot => $doc, sdocroot => $doc, home => "$d/h", user => 'u', group => 'u', web_system => 'apache2',
    );
    my %x = ( PORT => $port, DOMAIN => 'site.test', DOCROOT => $doc, CGIBIN => "$d/h/u/web/site.test/cgi-bin" );
    $t =~ s/%(\w+)%/exists $h{$1} ? $h{$1} : "%$1%"/ge          if $kind eq 'hestia';
    $t =~ s/__([A-Z]+)__/exists $x{$1} ? $x{$1} : "__$1__"/ge   if $kind eq 'example';
    $t =~ s{/var/log/apache2/domains/}{$d/logs/}g;
    $t =~ s{/run/lazysite/site\.test\.sock}{$sock}g;
    return $t;
}

sub wait_gone {
    my ( $pidfile, $c ) = @_;
    my ($apid) = ( -f $pidfile ? slurp($pidfile) : '' ) =~ /^(\d+)/;
    stop_apache_conf($c);
    for ( 1 .. 100 ) {
        last unless -f $pidfile || ( $apid && kill( 0, $apid ) );
        select( undef, undef, undef, 0.1 );
    }
    if ( $apid && kill( 0, $apid ) ) {
        diag "apache did not stop in 10 s: killed pid $apid";
        kill 'KILL', $apid;
        select( undef, undef, undef, 0.3 );
        unlink $pidfile;
    }
    return;
}

# A FastCGI responder standing where the pool's socket is. Returns its pid.
sub start_responder {
    my ($sock) = @_;
    my $pid = fork();
    die "fork: $!" unless defined $pid;
    if ( !$pid ) {
        my $s   = FCGI::OpenSocket( $sock, 20 );
        my $req = FCGI::Request( \*STDIN, \*STDOUT, \*STDERR, \%ENV, $s );
        while ( $req->Accept >= 0 ) {
            my $u = $ENV{REQUEST_URI} // '';
            $u =~ s/\?.*//s;
            if ( $u =~ $PAGES ) {
                print "Status: 200 OK\r\nContent-Type: text/plain\r\nX-Layer: engine\r\n\r\nPAGE-BODY\n";
            }
            else {
                print "Status: 404 Not Found\r\nContent-Type: text/plain\r\nX-Layer: engine\r\n\r\nNot found\n";
            }
        }
        exit 0;
    }
    for ( 1 .. 50 ) { last if -S $sock; select( undef, undef, undef, 0.1 ) }
    return $pid;
}

for my $tpl (@TEMPLATES) {
    my ( $rel, $kind ) = @$tpl;
    subtest $rel => sub {
        my $pooled = $rel =~ /fcgi/ ? 1 : 0;
        if ($pooled) {
            eval { require FCGI; 1 } or plan skip_all => 'the perl FCGI module is not installed, so no pooled backend can answer';
        }
        my $d = "$T/r" . ++$n;
        my $base = "$d/h/u/web/site.test";
        my $doc  = "$base/public_html";
        my $cgi  = "$base/cgi-bin";
        make_path( $cgi, "$d/logs", "$base/stats", "$base/document_errors", "$doc/lazysite/auth" );
        spit( "$doc/static.txt",                  "STATIC-FILE\n" );
        spit( "$doc/lazysite/lazysite.conf",      "SECRET-CONF-BYTES\n" );
        spit( "$doc/lazysite/auth/users",         "SECRET-USERS-BYTES\n" );
        spit( "$cgi/lazysite-auth.pl",            $CGI, 0755 );
        spit( "$cgi/lazysite-processor.pl",       $CGI, 0755 );

        my $port = free_port();
        my $sock = "$d/pool.sock";
        my $rpid = $pooled ? start_responder($sock) : 0;
        my $vhost = render( $rel, $kind, $d, $port, $sock );
        unlike( $vhost, qr/%\w+%|__[A-Z]+__/, 'every placeholder of the template was filled in' ) or diag join ' ', $vhost =~ /(%\w+%|__[A-Z]+__)/g;
        my @load = map { "LoadModule ${_}_module $MODS/mod_$_.so\n" } qw(mpm_event authz_core authz_host alias mime dir rewrite headers setenvif proxy proxy_fcgi cgid include);
        my $conf = "$d/httpd.conf";
        spit( $conf,
              "ServerRoot /etc/apache2\nServerName 127.0.0.1\nListen 127.0.0.1:$port\nPidFile $d/httpd.pid\n"
            . "ErrorLog $d/logs/global-error.log\nScriptSock $d/cgisock\nDefine APACHE_LOG_DIR $d/logs\n"
            . join( '', @load )
            . "TypesConfig /etc/mime.types\n"
            . "LogFormat \"%h %l %u %t \\\"%r\\\" %>s %b\" combined\nLogFormat \"%O %I\" bytes\n"
            . "<Directory \"$d\">\n    Require all granted\n</Directory>\n"
            . $vhost );

        my ( $rc, $said ) = start_apache_conf($conf);
        if ($rc) {
            fail('apache would not start with the rendered template');
            diag "apache said: $said";
            kill 'TERM', $rpid if $rpid;
            return;
        }
        my $ok = eval {
            my $up = 0;
            for ( 1 .. 50 ) {
                ($up) = http_get( $port, '/static.txt', host => 'site.test' );
                last if $up;
                select( undef, undef, undef, 0.1 );
            }
            ok( $up, 'the server answers' ) or die "no answer\n";

            # What must still work.
            my ( $st, $body ) = http_get( $port, '/static.txt', host => 'site.test' );
            is( $st, 200, 'a static file answers 200' );
            like( $body, qr/STATIC-FILE/, 'with its bytes' );
            ( $st, $body ) = http_get( $port, '/about', host => 'site.test' );
            is( $st, 200, 'an ordinary page answers 200' ) or diag $body;
            like( $body, qr/PAGE-BODY/, 'with the engine\'s page' );
            ( $st, $body ) = http_get( $port, '/lazysite-notes', host => 'site.test' );
            is( $st, 200, '/lazysite-notes (a page whose name only starts with the word) is not caught by the guard' ) or diag $body;
            like( $body, qr/PAGE-BODY/, 'it is the engine\'s page' );

            # THE REFERENCE ANSWERS. The body of a 404 the server writes itself is the server's stock
            # not-found page, and what matters is that the guard's answer is that page and nothing
            # else: indistinguishable from the server's own not-found. Two references:
            #  - the server's own: a path with an encoded slash, which Apache refuses with a 404 of
            #    its own before any template rule is consulted (AllowEncodedSlashes Off; recorded in
            #    docs/plans/refactor/phase0/VHOST-CHECK.md), so no template rule is involved;
            #  - the engine's: a path no page answers, for the spellings that reach the engine.
            my @ref_server = http_get( $port, '/fixture%2fown-not-found', host => 'site.test' );
            my @ref_engine = http_get( $port, '/no-such-page',            host => 'site.test' );
            is( $ref_server[0], 404, 'the reference: the server\'s own not-found answers 404' );
            is( $ref_engine[0], 404, 'the reference: the engine\'s not-found answers 404' );

            # The engine tree, in every spelling.
            for my $sp (@SPELLINGS) {
                my ( $label, $target, $method ) = @$sp;
                $target = "http://site.test:$port/lazysite/x" if $target eq 'ABSURI';
                my ( $code, $b, $hdr ) = http_get( $port, $target, host => 'site.test', method => $method || 'GET' );
                my $layer = ( $hdr->{'x-layer'} // '' ) eq 'engine' ? 'the engine\'s 404' : 'the server';
                is( $code, 404, "$label ($target): 404, answered by $layer" ) or diag "body: $b";
                ok( !exists $hdr->{location}, "$label: no Location header" ) or diag "Location: $hdr->{location}";
                my @bad;
                push @bad, 'the word lazysite' if $b =~ /lazysite/i;
                push @bad, 'a file-system path' if index( $b, $d ) >= 0 || $b =~ m{(?:^|[\s"'(=<>])/(?:srv|home|usr|var|etc|tmp|opt|root|run)/};
                push @bad, 'the server version' if $b =~ m{Apache/\d|nginx/\d|\b2\.4\.\d+};
                push @bad, 'a canary file\'s bytes' if $b =~ /SECRET-(?:CONF|USERS)-BYTES/;
                ok( !@bad, "$label: the body names " . ( @bad ? join( ', ', @bad ) : 'nothing it should not' ) ) or diag "body: $b";

                # Indistinguishable from the reference of the layer that answered: the same status,
                # the same header names and values (Date and Connection apart) and the same body.
                my $ref = ( $hdr->{'x-layer'} // '' ) eq 'engine' ? \@ref_engine : \@ref_server;
                my $refname = $ref == \@ref_engine ? "the engine's own not-found" : "the server's own not-found";
                my %ha  = %$hdr;
                my %hb  = %{ $ref->[2] || {} };
                # Content-Length and Transfer-Encoding are left out for every layer: Apache adds a
                # Content-Length to a CGI or FastCGI answer only when the output is complete as the
                # headers go out, so it is the fixture's timing and not the guard's. The body is
                # compared byte for byte below, which is what the length stands for.
                delete @ha{qw(date connection content-length transfer-encoding)};
                delete @hb{qw(date connection content-length transfer-encoding)};
                ok( $code == $ref->[0] && $b eq $ref->[1] && join( "\n", map { "$_: $ha{$_}" } sort keys %ha ) eq join( "\n", map { "$_: $hb{$_}" } sort keys %hb ),
                    "$label: the answer is the stock one, the same as $refname" )
                    or diag explain { got => [ $code, \%ha, $b ], want => [ $ref->[0], \%hb, $ref->[1] ] };
            }

            # Names that only look like the tree are not caught: the engine answers them, with its own 404.
            for my $sp (@NOT_CAUGHT) {
                my ( $label, $target ) = @$sp;
                my ( $code, $b, $hdr ) = http_get( $port, $target, host => 'site.test' );
                is( $code, 404, "$label ($target): 404" ) or diag "body: $b";
                is( $hdr->{'x-layer'} // '', 'engine', "$label: not caught by the guard, the engine's own answer" ) or diag "body: $b";
                ok( !exists $hdr->{location}, "$label: no Location header" );
            }
            1;
        };
        my $err = $@;
        wait_gone( "$d/httpd.pid", $conf );
        if ($rpid) { kill 'TERM', $rpid; waitpid $rpid, 0 }
        die $err unless $ok;
    };
}

done_testing();
