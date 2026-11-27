#!/usr/bin/perl
# SM1498 (ruling 290): the dev server hands over some statics itself, before the
# engine sees the request, so it must answer them as the engine does - a validator
# and a 304, max-age 0 with revalidation, and a year only at a versioned URL.
#
# `_dev_static_versioned` is a DELIBERATE COPY of the processor's
# `_static_versioned` (the processor's render path loads no module; this server
# runs no processor for a static). A copy is held by value: this drives both over
# one table of URLs and requires the same answer, so a rule changed in one place
# fails here. The dev side is called in-process; the engine side is a real
# processor request, whose Cache-Control says what it decided.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use Digest::SHA qw(sha256_hex);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root setup_test_site run_processor site_tempdir);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub hdr { my ( $h, $n ) = @_; my ($v) = $h =~ /^\Q$n\E:\s*(.*?)\r?$/mi; return $v }

my $server = repo_root() . '/tools/lazysite-server.pl';
require $server;
can_ok( 'main', '_dev_static_versioned' );
can_ok( 'main', '_dev_not_modified' );

my $docroot = site_tempdir();
setup_test_site($docroot);
make_path( "$docroot/lazysite/auth", "$docroot/lazysite-assets/lumen/sky", "$docroot/assets" );
spit( "$docroot/lazysite/auth/acls.json",                    '{}' );
spit( "$docroot/lazysite-assets/lumen/sky/main.css",         "body{color:red}\n" );
spit( "$docroot/lazysite-assets/lumen/sky/theme-tokens.css", ":root{--a:1}\n" );
spit( "$docroot/lazysite-assets/lumen/sky/.fingerprint",     "0123456789ab\n" );
spit( "$docroot/assets/lazysite-chrome.css",                 "/* chrome */\n" );
spit( "$docroot/assets/logo.css",                            "/* the site's own */\n" );
spit( "$docroot/lazysite/.install-state.json",               '{"version":"9.9.9"}' );
my $tok = substr( sha256_hex(":root{--a:1}\n"), 0, 12 );

my @table = (
    [ '/lazysite-assets/lumen/sky/main.css',         'v=0123456789ab' ],
    [ '/lazysite-assets/lumen/sky/main.css',         'v=0123456789ac' ],
    [ '/lazysite-assets/lumen/sky/main.css',         '' ],
    [ '/lazysite-assets/lumen/sky/main.css',         'a=1&v=0123456789ab' ],
    [ '/lazysite-assets/lumen/sky/theme-tokens.css', "v=$tok" ],
    [ '/lazysite-assets/lumen/sky/theme-tokens.css', 'v=000000000000' ],
    [ '/assets/lazysite-chrome.css',                 'v=9.9.9' ],
    [ '/assets/lazysite-chrome.css',                 'v=9.9.8' ],
    [ '/assets/logo.css',                            'v=9.9.9' ],
);
for my $row (@table) {
    my ( $uri, $q ) = @$row;
    my $out = run_processor( $docroot, $uri, QUERY_STRING => $q );
    my ($h) = split /\r?\n\r?\n/, $out, 2;
    my $engine = ( hdr( $h, 'Cache-Control' ) // '' ) =~ /immutable/ ? 1 : 0;
    my $dev = main::_dev_static_versioned( "$docroot$uri", $uri, $q, "$docroot/lazysite" ) ? 1 : 0;
    is( $dev, $engine, "$uri?$q: the dev server and the engine agree (" . ( $engine ? 'versioned' : 'not' ) . ')' );
}

subtest 'the conditional rule' => sub {
    my $etag = 'W/"65e0-1f"';
    ok( main::_dev_not_modified( $etag, 1000, $etag, undef ), 'the same ETag is not modified' );
    ok( main::_dev_not_modified( $etag, 1000, qq{"x", $etag}, undef ), 'among others' );
    ok( main::_dev_not_modified( $etag, 1000, '*', undef ), '*' );
    ok( !main::_dev_not_modified( $etag, 1000, 'W/"other"', undef ), 'another ETag is modified' );
    ok( main::_dev_not_modified( $etag, 1000, undef, 'Thu, 01 Jan 1970 00:20:00 GMT' ), 'a date at the mtime is not modified' );
    ok( !main::_dev_not_modified( $etag, 1000, undef, 'Thu, 01 Jan 1970 00:10:00 GMT' ), 'an earlier date is modified' );
    ok( !main::_dev_not_modified( $etag, 1000, 'W/"other"', 'Thu, 01 Jan 1970 00:20:00 GMT' ), 'If-None-Match decides alone' );
    ok( !main::_dev_not_modified( $etag, 1000, undef, 'garbage' ), 'a date it cannot read sends the file' );
};

done_testing();
