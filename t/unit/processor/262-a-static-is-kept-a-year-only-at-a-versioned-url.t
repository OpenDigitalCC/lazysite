#!/usr/bin/perl
# SM1498 (ruling 290): an engine-served static is `public, max-age=31536000,
# immutable` ONLY where the URL is versioned - its query carries a token that
# names these bytes, so a changed file is a different URL - and otherwise keeps
# max-age 0 with its ETag (SM387, SM388: protection must reach a visitor who has
# already fetched the file).
#
# Versioned today, and what this pins:
#   /lazysite-assets/<layout>[/<theme>]/...   v= the mirror's .fingerprint, or the
#                                             file's own 12-hex content hash
#                                             (theme-tokens.css is linked that way)
#   the engine's own /assets/lazysite-*.js|css  v= the installed engine version
# Not versioned: any other path, however it is spelt; any other token; a path
# the ACL governs, whatever it carries.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use Digest::SHA qw(sha256_hex);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(setup_auth_site run_processor site_tempdir);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub hdr { my ( $h, $n ) = @_; my ($v) = $h =~ /^\Q$n\E:\s*(.*?)\r?$/mi; return $v }

my $docroot = site_tempdir();
setup_auth_site($docroot);
make_path( "$docroot/lazysite/auth", "$docroot/lazysite-assets/lumen/sky", "$docroot/lazysite-assets/lumen/gated", "$docroot/assets" );
spit( "$docroot/lazysite/auth/acls.json", '{ "lazysite-assets/lumen/gated": { "read": ["alice"] } }' );    # routes statics through the engine
spit( "$docroot/lazysite-assets/lumen/sky/main.css",         "body{color:red}\n" );
spit( "$docroot/lazysite-assets/lumen/sky/theme-tokens.css", ":root{--a:1}\n" );
spit( "$docroot/lazysite-assets/lumen/sky/.fingerprint",     "0123456789ab\n" );
spit( "$docroot/lazysite-assets/lumen/gated/main.css",       "body{color:blue}\n" );
spit( "$docroot/lazysite-assets/lumen/gated/.fingerprint",   "0123456789ab\n" );
spit( "$docroot/assets/lazysite-chrome.css",                 "/* chrome */\n" );
spit( "$docroot/assets/logo.css",                            "/* the site's own */\n" );
spit( "$docroot/lazysite/.install-state.json",               '{"version":"9.9.9"}' );

my $IMMUTABLE = 'public, max-age=31536000, immutable';
my $REVALIDATE = 'no-cache, must-revalidate';

sub cc_of {
    my ( $uri, $query, %env ) = @_;
    my $out = run_processor( $docroot, $uri, QUERY_STRING => $query, %env );
    my ($h) = split /\r?\n\r?\n/, $out, 2;
    like( $h // '', qr{^Content-type: text/css}mi, "$uri?$query served by the engine" ) or diag($out);
    return ( hdr( $h, 'Cache-Control' ), hdr( $h, 'ETag' ), $h );
}

my $tokens_hash = substr( sha256_hex(":root{--a:1}\n"), 0, 12 );
my $main_hash   = substr( sha256_hex("body{color:red}\n"), 0, 12 );

subtest 'the theme mirror, by its fingerprint or the file\'s own hash' => sub {
    is( ( cc_of( '/lazysite-assets/lumen/sky/main.css', 'v=0123456789ab' ) )[0], $IMMUTABLE, 'the mirror fingerprint' );
    is( ( cc_of( '/lazysite-assets/lumen/sky/theme-tokens.css', "v=$tokens_hash" ) )[0], $IMMUTABLE, 'the file\'s own content hash (the theme-tokens.css link)' );
    is( ( cc_of( '/lazysite-assets/lumen/sky/main.css', "v=$main_hash" ) )[0], $IMMUTABLE, 'a file may be linked by its own hash as well' );
    is( ( cc_of( '/lazysite-assets/lumen/sky/main.css', 'x=1&v=0123456789ab&y=2' ) )[0], $IMMUTABLE, 'among other parameters' );
};

subtest 'not versioned: no token, a wrong one, or an old one' => sub {
    for my $q ( '', 'v=', 'v=deadbeefdead', 'v=0123456789ac', 'version=0123456789ab', 'xv=0123456789ab', 'v=0123456789ab/../x' ) {
        my ( $cc, $etag ) = cc_of( '/lazysite-assets/lumen/sky/main.css', $q );
        is( $cc, $REVALIDATE, "?$q keeps no-cache, must-revalidate" );
        like( $etag // '', qr/\AW\//, 'with its weak ETag' );
    }
};

subtest 'the engine\'s own assets, by the installed version' => sub {
    is( ( cc_of( '/assets/lazysite-chrome.css', 'v=9.9.9' ) )[0], $IMMUTABLE, 'v= the installed version' );
    is( ( cc_of( '/assets/lazysite-chrome.css', 'v=9.9.8' ) )[0], $REVALIDATE, 'v= another version is not versioned (an older page, an old link)' );
    is( ( cc_of( '/assets/lazysite-chrome.css', '' ) )[0], $REVALIDATE, 'and no token is not versioned' );
};

subtest 'a path the engine cannot vouch for is never versioned' => sub {
    is( ( cc_of( '/assets/logo.css', 'v=9.9.9' ) )[0], $REVALIDATE, 'a site\'s own /assets file: the token names nothing the engine can check' );
    # SM1533 (ruling 339) SUPERSEDES the second half of this: a file's own content
    # hash IS something the engine can check, anywhere under the docroot, so it is
    # kept (t/unit/processor/265). A token that is NOT the file's hash stays here.
    is( ( cc_of( '/assets/logo.css', "v=" . substr( sha256_hex("/* the site's own */\n"), 0, 12 ) ) )[0], $IMMUTABLE,
        'a content hash outside the theme mirror, since SM1533' );
    is( ( cc_of( '/assets/logo.css', "v=" . substr( sha256_hex("/* an older copy */\n"), 0, 12 ) ) )[0], $REVALIDATE,
        'a stale content hash is not' );
};

subtest 'an ACL-governed asset is never kept, whatever its token says' => sub {
    my ( $cc, undef, $h ) = cc_of( '/lazysite-assets/lumen/gated/main.css', 'v=0123456789ab', HTTP_X_REMOTE_USER => 'alice' );
    ok( defined $cc && $cc =~ /no-store/, 'no-store' ) or diag($h);
    unlike( $h, qr/immutable/, 'and not immutable' );
};

subtest 'the 304 repeats the rule of the 200' => sub {
    my ( undef, $etag ) = cc_of( '/lazysite-assets/lumen/sky/main.css', 'v=0123456789ab' );
    my $out = run_processor( $docroot, '/lazysite-assets/lumen/sky/main.css', QUERY_STRING => 'v=0123456789ab', HTTP_IF_NONE_MATCH => $etag );
    my ($h) = split /\r?\n\r?\n/, $out, 2;
    like( $h, qr/^Status: 304/mi, 'a conditional request is 304' );
    is( hdr( $h, 'Cache-Control' ), $IMMUTABLE, 'with the same Cache-Control' );
    $out = run_processor( $docroot, '/lazysite-assets/lumen/sky/main.css', QUERY_STRING => 'v=stale0000000', HTTP_IF_NONE_MATCH => $etag );
    ($h) = split /\r?\n\r?\n/, $out, 2;
    is( hdr( $h, 'Cache-Control' ), $REVALIDATE, 'and an unversioned 304 keeps revalidating' );
};

subtest 'asset_max_age still dials the URLs that are not versioned' => sub {
    open my $cf, ">>", "$docroot/lazysite/lazysite.conf" or die $!;
    print {$cf} "asset_max_age: 120\n";
    close $cf;
    is( ( cc_of( '/lazysite-assets/lumen/sky/main.css', '' ) )[0], 'public, max-age=120, must-revalidate', 'an unversioned URL takes the operator\'s window' );
    is( ( cc_of( '/lazysite-assets/lumen/sky/main.css', 'v=0123456789ab' ) )[0], $IMMUTABLE, 'a versioned one is a year, whatever the window' );
};

done_testing();
