#!/usr/bin/perl
# SM1498 (ruling 290), end to end: the caching headers survive the real serving
# paths, and a front end that compresses does not compress a page twice.
#
# THE DEV SERVER first, because it is the one serving path that relays the CGI's
# bytes itself: it must pass a gzip body through whole (its own Content-Length,
# no breadcrumb rewriting of compressed bytes), a 304 with no body, and a
# conditional answer for the statics it hands over before the engine is asked.
#
# THEN nginx with `gzip on` in front of it, the way Debian's and Hestia's stock
# nginx.conf are. The engine now sends a Content-Encoding of its own for a cached
# page; nginx's gzip filter must leave that alone. If a front end did compress
# again the body would decompress to gzip, not to HTML - which is what this reads.
# (No template in installers/ turns compression on, and none is changed; the last
# subtest holds that. Apache's mod_deflate is not run on this host.)
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use IO::Socket::INET;
use IO::Uncompress::Gunzip qw(gunzip $GunzipError);
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use NginxHarness qw(nginx_bin free_port write_conf start_nginx stop_nginx);
use TestHelper   qw(repo_root setup_test_site site_tempdir);
use SocketRead   qw(read_all fail_timeout);

our $DEADLINE = 60;    # seconds one answer may take

my $root = repo_root();
my $dev  = "$root/tools/lazysite-server.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $dev ) unless -f $dev;

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $prose = join ' ', ('A page long enough to be worth compressing, with words that repeat.') x 14;
my $docroot = site_tempdir();
setup_test_site($docroot);
make_path("$docroot/lazysite-assets/lumen/sky");
spit( "$docroot/big.md",   "---\ntitle: Big\n---\n$prose\n" );
spit( "$docroot/apply.md", "---\ntitle: Apply\nform: apply\n---\n$prose\n\n::: form\nname | Name | required\nsubmit | Send\n:::\n" );
spit( "$docroot/lazysite-assets/lumen/sky/main.css",     "body{color:red}\n" );
spit( "$docroot/lazysite-assets/lumen/sky/.fingerprint", "0123456789ab\n" );

my $port = free_port();
my $pid  = fork();
die 'fork failed' unless defined $pid;
if ( !$pid ) {
    open STDOUT, '>', '/dev/null';
    open STDERR, '>', '/dev/null';
    exec $^X, $dev, '--docroot', $docroot, '--port', $port, '--cache';
    exit 1;
}
END { kill 'TERM', $pid if $pid }

# One request; returns ( status, \%headers (lower-cased), body, raw head ).
# The read is bounded (n980): a request the server never answers is a failed
# assertion naming the path, not an empty answer. $QUIET is for the start-up poll.
our ( $QUIET, $TIMED_OUT ) = ( 0, 0 );
sub req {
    my ( $p, $path, @hdr ) = @_;
    my $s = IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $p, Proto => 'tcp', Timeout => 20 ) or return ( 0, {}, '', '' );
    print {$s} "GET $path HTTP/1.0\r\nHost: probe.test\r\n" . join( '', map {"$_\r\n"} @hdr ) . "\r\n";
    my ( $raw, $why ) = read_all( $s, deadline => $DEADLINE, what => "GET $path" );
    close $s;
    if ( !defined $raw ) {
        $TIMED_OUT++;
        fail_timeout("req GET $path: $why") unless $QUIET;
        return ( 0, {}, '', '' );
    }
    my ( $head, $body ) = split /\r?\n\r?\n/, $raw, 2;
    my ($status) = $head =~ m{\A\S+\s+(\d+)};
    my %h;
    for my $l ( split /\r?\n/, $head ) { $h{ lc $1 } = $2 if $l =~ /\A([^:]+):\s*(.*)\z/ }
    return ( $status // 0, \%h, $body // '', $head );
}

my $up = 0;
{
    local $QUIET    = 1;
    local $DEADLINE = 5;
    for ( 1 .. 80 ) {
        my ($st) = req( $port, '/' );
        if ( $st =~ /^[23]/ ) { $up = 1; last }
        select undef, undef, undef, 0.25;
    }
}
if ( !$up && $TIMED_OUT ) {
    fail('the dev server accepted a request and never answered it');
    done_testing;
    exit;
}
TestHelper::cannot_run('the dev server did not come up') unless $up;    # n984: set-up that fails FAILS

# Fill the cache. A timeout here fails the file (req says so); the answer is
# also held to be a page, so an empty one cannot pass by default.
my ($s_fill) = req( $port, '/big' );
is( $s_fill, 200, 'the cache-filling request was answered' );
my ( $s0, $h0, $b0 ) = req( $port, '/big' );
my ( $s1, $h1, $b1, $raw1 ) = req( $port, '/big', 'Accept-Encoding: gzip' );

subtest 'the dev server relays the compressed copy whole' => sub {
    is( $s0, 200, 'identity: 200' );
    is( $h0->{'cache-control'}, 'public, max-age=0, must-revalidate', 'identity: public, max-age 0, revalidate' );
    like( $h0->{etag} // '', qr/\A"[0-9a-f]{32}"\z/, 'identity: a strong ETag' );
    is( $s1, 200, 'gzip: 200' );
    is( $h1->{'content-encoding'}, 'gzip', 'gzip: Content-Encoding' );
    is( $h1->{'content-length'}, length $b1, 'gzip: the server\'s Content-Length is the compressed length' );
    like( $h1->{etag} // '', qr/-gz"\z/, 'gzip: its own ETag' );
    my $plain;
    gunzip( \$b1 => \$plain ) or diag $GunzipError;
    is( $plain, $b0, 'it decompresses to the page the identity answer carries' );
};

subtest 'a conditional request is a 304 with no body' => sub {
    for my $r ( [ identity => $h0->{etag}, () ], [ gzip => $h1->{etag}, 'Accept-Encoding: gzip' ] ) {
        my ( $what, $etag, @more ) = @$r;
        my ( $s, $h, $b ) = req( $port, '/big', "If-None-Match: $etag", @more );
        is( $s, 304, "$what: 304" );
        is( length $b, 0, "$what: no body" );
        is( $h->{etag}, $etag, "$what: the validator" );
        is( $h->{'content-length'}, 0, "$what: Content-Length 0" );
    }
    my ( $s, undef, $b ) = req( $port, '/big', 'If-None-Match: "0123456789abcdef0123456789abcdef"' );
    is( $s, 200, 'another version is sent in full' );
    is( $b, $b0, 'with the page' );
};

subtest 'a page that is not shared answers as it did' => sub {
    req( $port, '/apply' );
    for my $c ( [ plain => () ], [ gzip => 'Accept-Encoding: gzip' ], [ conditional => 'If-None-Match: *' ] ) {
        my ( $what, @h ) = @$c;
        my ( $s, $h, $b ) = req( $port, '/apply', @h );
        is( $s, 200, "form page, $what: 200" );
        is( $h->{'cache-control'}, 'no-store, private', "form page, $what: no-store, private" );
        ok( !exists $h->{etag} && !exists $h->{'content-encoding'}, "form page, $what: no validator, not compressed" );
    }
    for my $path ( '/manager/', '/cgi-bin/lazysite-manager-api.pl?action=whoami' ) {
        my ( $s, $h ) = req( $port, $path, 'If-None-Match: *', 'Accept-Encoding: gzip' );
        unlike( $h->{'cache-control'} // '', qr/\bpublic\b/, "$path: no public Cache-Control (status $s)" );
        ok( !exists $h->{etag} && !exists $h->{'content-encoding'}, "$path: no validator, not compressed" );
        isnt( $s, 304, "$path: not 304" );
    }
};

subtest 'the dev server answers a static as the engine does' => sub {
    my $url = '/lazysite-assets/lumen/sky/main.css';
    my ( $s, $h, $b ) = req( $port, $url );
    is( $s, 200, 'served' );
    is( $h->{'cache-control'}, 'no-cache, must-revalidate', 'no token: max-age 0 with revalidation' );
    like( $h->{etag} // '', qr/\AW\/"/, 'with an ETag' );
    ok( $h->{'last-modified'}, 'and Last-Modified' );
    my ( $s2, $h2 ) = req( $port, $url, "If-None-Match: $h->{etag}" );
    is( $s2, 304, 'a conditional request is 304' );
    my ( $s3, $h3 ) = req( $port, $url, "If-Modified-Since: $h->{'last-modified'}" );
    is( $s3, 304, 'and so is the date' );
    my ( $s4, $h4 ) = req( $port, "$url?v=0123456789ab" );
    is( $h4->{'cache-control'}, 'public, max-age=31536000, immutable', 'a versioned URL is kept a year' );
    my ( $s5, $h5 ) = req( $port, "$url?v=ffffffffffff" );
    is( $h5->{'cache-control'}, 'no-cache, must-revalidate', 'a token that names nothing is not versioned' );
};

SKIP: {
    my $nginx = nginx_bin();
    skip 'nginx not installed', 1 unless $nginx;
    my $prefix = tempdir( 'lazysite-cache-ngx-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    my $nport  = free_port();
    my $conf   = <<"SITE";
server {
    listen $nport;
    server_name probe.test;
    location / { proxy_pass http://127.0.0.1:$port; }
}
SITE
    write_conf( $prefix, $conf, extra_http => 'gzip on; gzip_types text/html text/css; gzip_min_length 1; gzip_proxied any;' );
    my ( $nrc, $err ) = start_nginx( $nginx, $prefix );
    if ( $nrc != 0 ) { fail("nginx is installed but would not start: $err"); last SKIP }    # n984

    subtest 'nginx with gzip on leaves the engine\'s compressed page alone' => sub {
        my ( $s, $h, $b, $raw ) = req( $nport, '/big', 'Accept-Encoding: gzip' );
        my @enc = $raw =~ /^Content-Encoding:/mgi;
        is( $s, 200, 'answered 200' );
        is( scalar @enc, 1, 'exactly one Content-Encoding header' );
        my $once;
        gunzip( \$b => \$once ) or diag $GunzipError;
        like( $once // '', qr/\A<!DOCTYPE html>/, 'one gunzip gives the page, not another gzip stream' );
        unlike( $h->{etag} // '', qr{\AW/}, 'the strong ETag is not weakened' );
        like( $h->{etag} // '', qr/-gz"\z/, 'it is the engine\'s own' );
        my ( $s2, undef, $b2 ) = req( $nport, '/big', "If-None-Match: $h->{etag}", 'Accept-Encoding: gzip' );
        is( $s2, 304, 'a conditional request is answered 304 through it' );
        is( length $b2, 0, 'with no body' );

        # What nginx compresses itself is its own business and still one layer.
        my ( $s3, $h3, $b3, $raw3 ) = req( $nport, '/apply', 'Accept-Encoding: gzip' );
        my $form;
        gunzip( \$b3 => \$form ) or diag $GunzipError;
        like( $form // '', qr/\A<!DOCTYPE html>/, 'a no-store page nginx compresses is one layer too' );
        is( $h3->{'cache-control'}, 'no-store, private', 'and keeps its no-store' );
    };
    stop_nginx( $nginx, $prefix );
}

subtest 'no shipped template turns compression on' => sub {
    my @hits;
    for my $f ( split /\n/, `cd \Q$root\E && find installers -type f 2>/dev/null` ) {
        open my $fh, '<', "$root/$f" or next;
        my $t = do { local $/; <$fh> };
        close $fh;
        push @hits, $f if $t =~ /^\s*gzip\s+on\b|SetOutputFilter\s+DEFLATE|AddOutputFilterByType\s+DEFLATE|mod_deflate/mi;
    }
    is_deeply( \@hits, [], 'nothing under installers/ enables gzip or mod_deflate' );
};

done_testing();
