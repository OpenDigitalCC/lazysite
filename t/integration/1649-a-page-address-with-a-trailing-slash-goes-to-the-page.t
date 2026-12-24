#!/usr/bin/perl
# SM1649: `<path>/` where `<path>` is a page answers 301 to `<path>`.
#
# SEEN: `/list` is a page (list.md) and answers 200; `/list/` and `/list/?page=2`
# answered 404. An alias cannot send the one to the other: the alias reader
# strips the trailing slash from the alias and from the request, so `/list/` and
# `/list` are one entry, and that entry is the page itself.
#
# THE RULE: a request for `<path>/` that finds no page and no folder index, and
# whose `<path>` is a page the engine would serve, is a 301 to `<path>` with the
# query string kept. Only then. A folder with its own index keeps `<path>/`; an
# address that is nothing either way stays 404; `/` is untouched; two trailing
# slashes are the folder form and are not redirected. The Location is a path on
# the same host, built from the validated request path, never from a header.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(setup_minimal_site run_processor site_tempdir);

my $docroot = site_tempdir();
setup_minimal_site($docroot);

sub put {
    my ( $path, $text ) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh or die "$path: $!";
}

put( "$docroot/list.md",   "---\ntitle: List\n---\n\nThe list page.\n" );
put( "$docroot/legacy.html", "<html><body>LEGACY-STATIC</body></html>\n" );
put( "$docroot/a b.md",    "---\ntitle: Spaced\n---\n\nSpaced.\n" );
make_path("$docroot/a");
put( "$docroot/a/b.md", "---\ntitle: Deep\n---\n\nDeep page.\n" );
make_path("$docroot/folder");
put( "$docroot/folder/index.md", "---\ntitle: Folder\n---\n\nFOLDER-INDEX-BODY\n" );
make_path("$docroot/both");
put( "$docroot/both.md",         "---\ntitle: Both page\n---\n\nBOTH-PAGE-BODY\n" );
put( "$docroot/both/index.md",   "---\ntitle: Both index\n---\n\nBOTH-INDEX-BODY\n" );
make_path("$docroot/bare");
put( "$docroot/bare.md", "---\ntitle: Bare\n---\n\nBARE-PAGE-BODY\n" );

# What the response says: status code, headers by lowercase name (the first of
# each), and the body.
sub parse {
    my ($out) = @_;
    my ( $head, $body ) = split /\r?\n\r?\n/, $out, 2;
    $head //= '';
    my ( $status, %h ) = ( '', () );
    for my $line ( split /\r?\n/, $head ) {
        if ( $line =~ /\AStatus:\s*(\d+)/i ) { $status = $1; next }
        $h{ lc $1 } //= $2 if $line =~ /\A([A-Za-z0-9-]+):\s*(.*)\z/;
    }
    return ( $status, \%h, $body // '', $head );
}

sub ask {
    my ( $path, %env ) = @_;
    return parse( run_processor( $docroot, $path, %env ) );
}

# --- the field case ---------------------------------------------------------
subtest '/list is the page; /list/ is a 301 to it' => sub {
    my ( $s, $h ) = ask('/list');
    is( $s, 200, '/list answers 200' );

    ( $s, $h ) = ask('/list/');
    is( $s,              301,     '/list/ answers 301' );
    is( $h->{location}, '/list', 'to /list, a path and nothing else' );
    ok( !-e "$docroot/404.html", 'no 404.html was written by it' );
    ok( !-e "$docroot/list/index.html" && !-d "$docroot/list", 'and no folder or page file was made' );
};

subtest 'the query string is kept as it came' => sub {
    my ( $s, $h ) = ask( '/list/', QUERY_STRING => 'page=2' );
    is( $s,              301,           '/list/?page=2 answers 301' );
    is( $h->{location}, '/list?page=2', 'and the query string travels' );

    ( $s, $h ) = ask( '/list/', QUERY_STRING => 'a=1&b=%20x&c' );
    is( $h->{location}, '/list?a=1&b=%20x&c', 'several parameters, encoded and bare, as received' );

    # The other front: no REDIRECT_URL, the path and query both in REQUEST_URI.
    ( $s, $h ) = ask( '/ignored', REDIRECT_URL => undef, REQUEST_URI => '/list/?page=2', QUERY_STRING => 'page=2' );
    is( $s,              301,           'from REQUEST_URI alone: 301' );
    is( $h->{location}, '/list?page=2', 'and the same address' );

    ( $s, $h ) = ask( '/list/', QUERY_STRING => '' );
    is( $h->{location}, '/list', 'an empty query adds no ?' );
};

subtest 'a page under a folder, a spaced name, a .html address, a legacy static page' => sub {
    my ( $s, $h ) = ask('/a/b/');
    is( $s, 301, '/a/b/ is 301' );
    is( $h->{location}, '/a/b', 'to /a/b' );

    ( $s, $h ) = ask('/a b/');
    is( $s,              301,     '/a b/ (a space in the name) is 301' );
    is( $h->{location}, '/a%20b', 'the Location is percent-encoded, never a raw space' );

    ( $s, $h ) = ask('/list.html/');
    is( $s,              301,          '/list.html/ is 301' );
    is( $h->{location}, '/list.html', 'to /list.html, which the engine serves as the page' );
    my ($s2) = ask('/list.html');
    is( $s2, 200, '/list.html does answer 200' );

    ( $s, $h ) = ask('/legacy/');
    is( $s,              301,      '/legacy/ for a source-less static page is 301' );
    is( $h->{location}, '/legacy', 'to /legacy' );
    ( $s2, undef, my $body ) = ask('/legacy');
    like( $body, qr/LEGACY-STATIC/, '/legacy serves that page' );
};

subtest 'a folder with its own index keeps /path/' => sub {
    my ( $s, $h, $body ) = ask('/folder/');
    is( $s, 200, '/folder/ answers 200' );
    like( $body, qr/FOLDER-INDEX-BODY/, 'with the folder index' );
    ok( !defined $h->{location}, 'and no Location' );

    ( $s, $h, $body ) = ask('/both/');
    is( $s, 200, '/both/ (a page and a folder index of the one name) answers 200' );
    like( $body, qr/BOTH-INDEX-BODY/, 'with the folder index, as today' );
    unlike( $body, qr/BOTH-PAGE-BODY/, 'not the page' );

    ( $s, $h, $body ) = ask('/both');
    like( $body, qr/BOTH-PAGE-BODY/, '/both is still the page' );

    # A real folder with no index, beside a page of its name: left as the 404 it
    # was. A web server that sends /bare to /bare/ because the folder exists would
    # loop on a 301 back.
    ( $s, $h ) = ask('/bare/');
    is( $s, 404, '/bare/ (a real folder with no index, and bare.md) stays 404' );
    ok( !defined $h->{location}, 'with no Location' );
    ( $s, $h, $body ) = ask('/bare');
    like( $body, qr/BARE-PAGE-BODY/, '/bare is still the page' );
};

subtest 'an address that is nothing either way stays 404' => sub {
    for my $p ( '/nothing/', '/nothing/at/all/', '/nothing' ) {
        my ( $s, $h ) = ask($p);
        is( $s, 404, "$p is 404" );
        ok( !defined $h->{location}, "$p has no Location" );
    }
    my ( $s, $h ) = ask( '/nothing/', QUERY_STRING => 'page=2' );
    is( $s, 404, '/nothing/?page=2 is 404' );
};

subtest '/ is untouched' => sub {
    my ( $s, $h, $body ) = ask('/');
    is( $s, 200, '/ answers 200' );
    like( $body, qr/Home page/, 'with the home page' );
    ok( !defined $h->{location}, 'and no Location' );
};

subtest 'two trailing slashes are the folder form: pinned as they are today' => sub {
    # /list// is read as the folder `list` and asks for its index, as /folder//
    # does. No index, so 404; a folder with an index answers it.
    my ( $s, $h ) = ask('/list//');
    is( $s, 404, '/list// is 404 (the folder form, no index)' );
    ok( !defined $h->{location}, 'and is not redirected' );

    ( $s, $h ) = ask('/folder//');
    is( $s, 200, '/folder// is the folder index, as today' );
};

subtest 'the Location is a path on this host and cannot be steered' => sub {
    # A second slash first makes `//host`, a redirect to another site.
    for my $p ( '//list/', '//evil.example/list/', '///list/', '/a//b/', '/\\evil.example/list/', '/list\\/' ) {
        my ( $s, $h ) = ask($p);
        isnt( $s, 301, "$p is not redirected" );
        ok( !defined $h->{location}, "$p has no Location" );
    }

    # A header the visitor sends is never read.
    my ( $s, $h ) = ask(
        '/list/',
        HTTP_HOST             => 'evil.example',
        HTTP_X_FORWARDED_HOST => 'evil.example',
        HTTP_X_FORWARDED_PROTO => 'https',
        HTTP_REFERER          => 'https://evil.example/',
        SERVER_NAME           => 'evil.example',
    );
    is( $s,              301,     'with hostile host headers it is still 301' );
    is( $h->{location}, '/list', 'and the Location names no scheme and no host' );

    # CR, LF and other controls in the path: the page whose file name carries them
    # exists, and the redirect still refuses to put them in a header.
    my $evil = "evil\r\nX-Injected: 1";
    put( "$docroot/$evil.md", "---\ntitle: Evil\n---\n\nEvil.\n" );
    my ( $s3, $h3, undef, $head3 ) = ask("/$evil/");
    isnt( $s3, 301, 'a path with CR LF in it is not redirected' );
    ok( !defined $h3->{location}, 'no Location' );
    ok( !defined $h3->{'x-injected'}, 'no header was split off' );
    unlink "$docroot/$evil.md";

    my ( $s4, $h4 ) = ask( "/list/", QUERY_STRING => "page=2\r\nX-Evil: 1\r\nSet-Cookie: s=1" );
    ok( !defined $h4->{'x-evil'} && !defined $h4->{'set-cookie'}, 'CR LF in a query string splits no header' );
    unlike( $h4->{location} // '', qr/[\x00-\x1f\x7f]/, 'and no control character is in the Location' );
    like( $h4->{location} // '', qr{\A/list}, 'which still names the page' );

    my ( $s5, $h5 ) = ask( "/list/", QUERY_STRING => "page=2\0x" );
    unlike( $h5->{location} // '', qr/\0/, 'a NUL in a query string is dropped' );

    # Only GET and HEAD: a 301 would turn a POST into a GET.
    my ( $s6, $h6 ) = ask( '/list/', REQUEST_METHOD => 'POST' );
    isnt( $s6, 301, 'a POST to /list/ is not redirected' );
    ( $s6, $h6 ) = ask( '/list/', REQUEST_METHOD => 'HEAD' );
    is( $s6, 301, 'a HEAD is' );
};

subtest 'a page a visitor may not see is no more visible through the slash' => sub {
    put( "$docroot/members.md", "---\ntitle: Members\nauth: required\n---\n\nMEMBERS-ONLY\n" );
    my ( $s, $h, $body ) = ask('/members');
    is( $s, 302, '/members sends an anonymous visitor to log in' );
    unlike( $body, qr/MEMBERS-ONLY/, 'and shows nothing' );

    ( $s, $h, $body ) = ask('/members/');
    is( $s,              301,        '/members/ is 301 to the page' );
    is( $h->{location}, '/members', 'to /members, which then answers as it always does' );
    unlike( $body, qr/MEMBERS-ONLY/, 'and the 301 shows nothing' );

    # A page held back as a draft answers the public 404 so as not to be known.
    make_path("$docroot/lazysite/auth");
    put( "$docroot/lazysite/auth/acls.json", '{"held.md":{"draft":true}}' );
    put( "$docroot/held.md", "---\ntitle: Held\n---\n\nHELD-BODY\n" );
    ( $s, $h, $body ) = ask('/held');
    is( $s, 404, '/held (a draft) is a 404 to the public' );
    ( $s, $h, $body ) = ask('/held/');
    is( $s, 404, '/held/ is a 404 too: the slash does not tell that the page is there' );
    ok( !defined $h->{location}, 'with no Location' );
    unlink "$docroot/lazysite/auth/acls.json";
};

subtest 'a page in the private store with no rule over it stays the 404 it is' => sub {
    # From the independent review: with the store guard taken out of the helper,
    # /unruled/ answered 301 where /unruled answers 404, and no test noticed.
    my $store = "$docroot-lazysite-private";
    make_path($store);
    put( "$store/unruled.md", "---\ntitle: Unruled\n---\n\nUNRULED-BODY\n" );
    my ( $s, $h, $body ) = ask('/unruled');
    is( $s, 404, '/unruled (private store, no rule) is a 404' );
    ( $s, $h, $body ) = ask('/unruled/');
    is( $s, 404, '/unruled/ is a 404 too' );
    ok( !defined $h->{location}, 'with no Location' );
    unlike( $body, qr/UNRULED-BODY/, 'and nothing of the page' );
    unlink "$store/unruled.md";
    rmdir $store;
};

subtest 'an alias is answered first, as before' => sub {
    put( "$docroot/aliased.md", "---\ntitle: Aliased\n---\n\nAliased.\n" );
    make_path("$docroot/lazysite");
    put( "$docroot/lazysite/aliases.json", '{"/aliased":"/elsewhere"}' );
    my ( $s, $h ) = ask('/aliased/');
    is( $s,              301,         '/aliased/ is 301' );
    is( $h->{location}, '/elsewhere', 'to the alias target, not to the page the slash names' );
    unlink "$docroot/lazysite/aliases.json";
};

subtest 'the 301 is not kept as a page and writes no 404.html' => sub {
    unlink "$docroot/404.html";
    ask('/list/');
    ask( '/list/', QUERY_STRING => 'page=3' );
    ok( !-e "$docroot/404.html", 'no 404.html' );
    ok( !-d "$docroot/list", 'and no folder for the address with the slash' );
};

done_testing();
