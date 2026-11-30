#!/usr/bin/perl
# SM1533 (ruling 339): a static file under the docroot, asked for with `?v=` the
# first 12 hex characters of its own SHA-256, is `public, max-age=31536000,
# immutable`; a wrong or stale `?v=` keeps the revalidating header; a path the
# access rules protect never gets `public`. Each of these fails on main, which
# kept a year only at the theme mirror and for the engine version.
#
#   R1  /assets/lazysite-odoo.js (an extension's asset) is kept at the installed
#       version, as the engine's other assets are;
#   R2  any static, at its own hash - a site's /<app>/assets/ file, the engine's
#       own asset linked by hash - and a changed file with the old hash is NOT;
#   R3  a site with no .install-state.json links the engine's assets with a
#       stable, non-empty `?v=`, and the engine keeps them at it - until one changes.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use Digest::SHA qw(sha256_hex);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root env_passthrough site_tempdir setup_auth_site index_extensions);

my $root = repo_root();

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub hdr { my ( $h, $n ) = @_; my ($v) = $h =~ /^\Q$n\E:\s*(.*?)\r?$/mi; return $v }
sub h12 { return substr( sha256_hex( $_[0] ), 0, 12 ) }

my $IMMUTABLE  = 'public, max-age=31536000, immutable';
my $REVALIDATE = 'no-cache, must-revalidate';

sub get {
    my ( $dir, $uri, $query, %env ) = @_;
    local %ENV = (
        env_passthrough(),
        DOCUMENT_ROOT  => $dir,
        REDIRECT_URL   => $uri,
        REQUEST_URI    => $uri . ( length $query ? "?$query" : '' ),
        QUERY_STRING   => $query,
        REQUEST_METHOD => 'GET',
        HTTP_HOST      => 'example.test',
        %env,
    );
    delete $ENV{LAZYSITE_AUTH_TRUSTED};
    return qx($^X \Q$root/lazysite-processor.pl\E 2>/dev/null);
}

sub cc {
    my ( $dir, $uri, $query, %env ) = @_;
    my $out = get( $dir, $uri, $query, %env );
    my ($h) = split /\r?\n\r?\n/, $out, 2;
    return ( hdr( $h // '', 'Cache-Control' ), $h // '', $out );
}

my $docroot = site_tempdir( extensions => 1 );
setup_auth_site($docroot);
make_path( "$docroot/lazysite/auth", "$docroot/shop/assets", "$docroot/assets", "$docroot/private/assets" );
spit( "$docroot/lazysite/auth/acls.json", '{ "private": { "read": ["alice"] } }' );
my $app_js = "console.log('app');\n";
spit( "$docroot/shop/assets/app.js", $app_js );
spit( "$docroot/private/assets/app.js", $app_js );
spit( "$docroot/assets/lazysite-chrome.js", "/* chrome */\n" );
spit( "$docroot/assets/logo.css", "/* the site's own */\n" );

subtest 'R2: a site\'s own file, at its own hash' => sub {
    my $v = h12($app_js);
    is( ( cc( $docroot, '/shop/assets/app.js', "v=$v" ) )[0], $IMMUTABLE, 'the file\'s own 12 hex is kept a year' );
    is( ( cc( $docroot, '/shop/assets/app.js', "a=1&v=$v&b=2" ) )[0], $IMMUTABLE, 'among other parameters' );
    for my $q ( '', 'v=', 'v=deadbeefdead', "v=" . uc $v, "v=${v}0", 'v=1', 'v=9.9.9', "x=$v", "xv=$v" ) {
        is( ( cc( $docroot, '/shop/assets/app.js', $q ) )[0], $REVALIDATE, "?$q keeps no-cache, must-revalidate" );
    }
    like( ( cc( $docroot, '/shop/assets/app.js', "v=$v" ) )[1], qr/^ETag: W\//mi, 'and the validator is still sent' );
    is( ( cc( $docroot, '/assets/logo.css', 'v=' . h12("/* the site's own */\n") ) )[0], $IMMUTABLE, 'under /assets/ too: a hash names the bytes wherever they sit' );
};

subtest 'R2: a changed file with the old hash is revalidated' => sub {
    my $old = h12($app_js);
    spit( "$docroot/shop/assets/app.js", "console.log('changed');\n" );
    is( ( cc( $docroot, '/shop/assets/app.js', "v=$old" ) )[0], $REVALIDATE, 'the old ?v= on a changed file gets the ordinary header' );
    is( ( cc( $docroot, '/shop/assets/app.js', 'v=' . h12("console.log('changed');\n") ) )[0], $IMMUTABLE, 'and the new hash is kept' );
    # Same size, so only the content tells: a stat-keyed cache must not answer for it.
    my $same = "console.log('CHANGED');\n";
    spit( "$docroot/shop/assets/app.js", $same );
    utime( 1_000_000_000, 1_000_000_000, "$docroot/shop/assets/app.js" );
    is( ( cc( $docroot, '/shop/assets/app.js', 'v=' . h12("console.log('changed');\n") ) )[0], $REVALIDATE, 'a rewrite of the same size is not the old hash' );
    is( ( cc( $docroot, '/shop/assets/app.js', "v=" . h12($same) ) )[0], $IMMUTABLE, 'it is the new one' );
};

subtest 'R2: a protected path is never public, whatever it carries' => sub {
    my $v = h12($app_js);
    my ( $c, $h, $out ) = cc( $docroot, '/private/assets/app.js', "v=$v" );
    unlike( $c // '', qr/public|immutable|max-age=31536000/, 'no long header on a protected path' );
    is( $c, 'no-store', 'it is no-store, as before' );
    unlike( $out, qr/console\.log\('app'\)/, 'and the file is not handed to an anonymous visitor' );
};

subtest 'R1: an extension\'s asset, at the installed version or its own hash' => sub {
    my $d = site_tempdir( extensions => 1 );
    make_path( "$d/lazysite", "$d/assets" );
    spit( "$d/lazysite/lazysite.conf", "site_name: T\nextensions:\n  - extensions/odoo.pl\n" );
    spit( "$d/lazysite/.install-state.json", '{"version":"9.9.9"}' );
    index_extensions($d);
    my $uri = '/assets/lazysite-odoo.js';
    my ( $c, $h ) = cc( $d, $uri, 'v=9.9.9' );
    like( $h, qr{^Content-Type: (?:text/javascript|application/javascript)}mi, 'the helper is served' ) or diag($h);
    is( $c, $IMMUTABLE, 'at the installed version it is kept a year' );
    is( ( cc( $d, $uri, 'v=9.9.8' ) )[0], $REVALIDATE, 'at another version it is not' );
    is( ( cc( $d, $uri, '' ) )[0], $REVALIDATE, 'with none it is not' );
    open my $fh, '<:raw', "$root/extensions/odoo/assets/lazysite-odoo.js" or die $!;
    local $/;
    my $bytes = <$fh>;
    close $fh;
    is( ( cc( $d, $uri, 'v=' . h12($bytes) ) )[0], $IMMUTABLE, 'and at its own hash' );

    # A page that loads it is given a version that matches.
    spit( "$d/region.md", "---\ntitle: R\n---\n\n<div data-ls-odoo=\"shop-list\"><template><li data-ls-field=\"name\"></li></template></div>\n" );
    my $html = get( $d, '/region', '' );
    like( $html, qr{/assets/lazysite-odoo\.js\?v=9\.9\.9"}, 'the page links it at the installed version' );
};

subtest 'R3: a site with no install state links the engine\'s assets at a stable version' => sub {
    my $d = site_tempdir( extensions => 1 );
    make_path( "$d/lazysite/auth", "$d/assets" );
    spit( "$d/lazysite/auth/acls.json", '{}' );    # routes statics through the engine, as 262 does
    spit( "$d/lazysite/lazysite.conf", "site_name: T\nextensions:\n  - extensions/odoo.pl\n" );
    ok( !-e "$d/lazysite/.install-state.json", 'no .install-state.json (the dev server\'s case)' );
    for my $f (qw(lazysite-chrome.css lazysite-chrome.js lazysite-data.js lazysite-account.js lazysite-app.js)) {
        spit( "$d/assets/$f", "/* $f */\n" );
    }
    index_extensions($d);
    spit( "$d/p.md", "---\ntitle: P\n---\n\nWords.\n" );
    my $html = get( $d, '/p', '' );
    my ($v) = $html =~ m{/assets/lazysite-chrome\.js\?v=([^"]*)"};
    ok( defined $v && length $v, 'the chrome link carries a non-empty ?v=' ) or diag($html);
    like( $v // '', qr/\Adev-[0-9a-f]{12}\z/, 'a stable string made of the assets\' own bytes' );
    my ($v2) = get( $d, '/p', '' ) =~ m{/assets/lazysite-chrome\.js\?v=([^"]*)"};
    is( $v2, $v, 'the same on the next request' );
    my ($c5, $h5) = cc( $d, '/assets/lazysite-chrome.js', "v=$v" );
    like( $h5, qr{^Content-type: (?:text/javascript|application/javascript)}mi, 'the asset is served by the engine' ) or diag($h5);
    is( $c5, $IMMUTABLE, 'and the engine keeps the asset at it' );
    is( ( cc( $d, '/assets/lazysite-chrome.js', 'v=' ) )[0], $REVALIDATE, 'the empty one still names nothing' );

    spit( "$d/assets/lazysite-chrome.js", "/* chrome, edited */\n" );
    is( ( cc( $d, '/assets/lazysite-chrome.js', "v=$v" ) )[0], $REVALIDATE, 'an asset changed: the old version is revalidated, never kept' );
    spit( "$d/p2.md", "---\ntitle: P2\n---\n\nOther words.\n" );    # a page rendered after the edit; one already cached keeps its link
    my ($v3) = get( $d, '/p2', '' ) =~ m{/assets/lazysite-chrome\.js\?v=([^"]*)"};
    isnt( $v3, $v, 'and a page carries a new version' );
    is( ( cc( $d, '/assets/lazysite-chrome.js', "v=$v3" ) )[0], $IMMUTABLE, 'which is kept' );

    # An extension's asset on such a site is linked by its own hash, never by the
    # core assets' version (it is not in it, so a change to it would be kept stale).
    spit( "$d/region.md", "---\ntitle: R\n---\n\n<div data-ls-odoo=\"shop-list\"><template><li data-ls-field=\"name\"></li></template></div>\n" );
    my ($ov) = get( $d, '/region', '' ) =~ m{/assets/lazysite-odoo\.js\?v=([^"]*)"};
    like( $ov // '', qr/\A[0-9a-f]{12}\z/, 'the odoo helper is linked by its own hash' );
    is( ( cc( $d, '/assets/lazysite-odoo.js', "v=$ov" ) )[0], $IMMUTABLE, 'and kept at it' );
    is( ( cc( $d, '/assets/lazysite-odoo.js', "v=$v3" ) )[0], $REVALIDATE, 'the core assets\' dev version does not vouch for it' );
};

done_testing();
