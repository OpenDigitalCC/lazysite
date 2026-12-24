#!/usr/bin/perl
# SM1650: the cached not-found page carried the first visitor's address.
#
# SEEN: the not-found page is rendered once and kept as 404.html, and reused
# while fresh. A layout builds its breadcrumb (and its og:url, and the marked
# current item of its menu) from the request path, so the FIRST missing address
# was baked into the file, and every later 404 showed that visitor's path.
#
# THE FIX: the page that is kept is rendered at the not-found page's own address
# (/404), whatever was asked, so nothing of a request is in the file and the
# breadcrumb is the same for every missing address. The layout below prints
# EVERY template variable that carries something of the request; each is checked
# in the answer to a second visitor and in the kept file.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(setup_test_site run_processor site_tempdir);

my $docroot = site_tempdir();
setup_test_site($docroot);

sub put {
    my ( $path, $text ) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh or die "$path: $!";
}

sub slurp {
    my ($path) = @_;
    open my $fh, '<', $path or die "$path: $!";
    local $/;
    return scalar <$fh>;
}

# A layout in the shape of a breadcrumbed one. Each variable that can carry the
# request is printed under its own tag, so a failure names which one it was.
put( "$docroot/lazysite/layouts/test/layout.tt", join '',
    '<!DOCTYPE html><html><head><title>[% page_title %]</title></head><body>',
    '<nav class="crumbs">~ [% request_uri %]</nav>',
    '<p>RU[[% request_uri %]]</p>',
    '<p>PU[[% page_url %]]</p>',
    '<p>PR[[% page_url_raw %]]</p>',
    '<p>QX[[% query.x %]]</p>',
    '<p>PX[[% params.x %]]</p>',
    '<p>PS[[% page_source %]]</p>',
    '<p>AU[[% auth_user %]]</p>',
    '<p>IP[[% client_ip %]]</p>',
    '<p>NAV[% FOREACH i IN nav %][% IF request_uri == i.url %]CURRENT:[% END %][% i.label %];[% END %]</p>',
    '<main>[% content %]</main></body></html>',
);
put( "$docroot/lazysite/nav.conf", "First | /first-missing-AAA\nSecond | /second-missing-BBB\n" );

# A render is kept only when its sources are not newer than it, and a file made
# this second can be: the layout, the menu and the page are dated well before now.
sub age {
    my ($path) = @_;
    my $past = time - 100;
    utime $past, $past, $path or die "utime $path: $!";
}
age($_) for "$docroot/lazysite/layouts/test/layout.tt", "$docroot/lazysite/nav.conf", "$docroot/404.md";

my $A = '/first-missing-AAA';
my $B = '/second-missing-BBB';

subtest 'the first missing address is not shown to the second visitor' => sub {
    unlink "$docroot/404.html";

    my $first = run_processor( $docroot, $A, QUERY_STRING => 'x=QUERY-AAA', REMOTE_ADDR => '203.0.113.77' );
    like( $first, qr/Status: 404/, 'the first request is a 404' );

    my $second = run_processor( $docroot, $B, QUERY_STRING => 'x=QUERY-BBB' );
    like( $second, qr/Status: 404/, 'the second request is a 404' );
    unlike( $second, qr/first-missing-AAA/, 'the second answer carries nothing of the first address' )
        or diag( join "\n", grep { /AAA|RU\[|PU\[|PR\[|crumbs/ } split /\n/, $second );
    unlike( $second, qr/QUERY-AAA/, 'nor of the first query string' );

    ok( -f "$docroot/404.html", 'the not-found page is kept as a file' );
    my $kept = slurp("$docroot/404.html");
    unlike( $kept, qr/first-missing-AAA|second-missing-BBB/, 'the kept file names neither address' )
        or diag( join "\n", grep { /missing|RU\[|PU\[|PR\[|crumbs/ } split /\n/, $kept );
    unlike( $kept, qr/QUERY-AAA|QUERY-BBB/, 'and neither query string' );
    unlike( $kept, qr/203\.0\.113\.77/, 'nor the first visitor\'s own address' );
    unlike( $second, qr/203\.0\.113\.77/, 'which the second visitor is not shown either' );
};

subtest 'what the kept file holds for each request-derived variable' => sub {
    unlink "$docroot/404.html";
    run_processor( $docroot, $A, QUERY_STRING => 'x=QUERY-AAA', REMOTE_ADDR => '203.0.113.77' );
    my $kept = slurp("$docroot/404.html");

    like( $kept, qr{IP\[\]},                          'client_ip: empty' );
    like( $kept, qr{~ /404<},                       'the breadcrumb is the not-found page\'s own address' );
    like( $kept, qr{RU\[/404\]},                      'request_uri: /404' );
    like( $kept, qr{PU\[http://localhost/404\]},      'page_url: the configured host and /404' );
    like( $kept, qr{PR\[http://localhost/404\]},      'page_url_raw: the same' );
    like( $kept, qr{QX\[\]},                          'query.x: empty' );
    like( $kept, qr{PX\[\]},                          'params.x: empty' );
    like( $kept, qr{PS\[/404\.md\]},                  'page_source: the not-found page\'s own source' );
    like( $kept, qr{AU\[\]},                          'auth_user: empty for the anonymous render' );
    like( $kept, qr{NAV[^<]*First;Second;},           'the menu marks no item as current' );
    unlike( $kept, qr{CURRENT:},                      'no menu item is current' );
};

subtest 'a visitor who is signed in is not baked in either' => sub {
    unlink "$docroot/404.html";
    run_processor(
        $docroot, $A,
        LAZYSITE_AUTH_TRUSTED => '1',
        HTTP_X_REMOTE_USER    => 'visitor-ZED',
    );
    my $kept = -f "$docroot/404.html" ? slurp("$docroot/404.html") : '';
    unlike( $kept, qr/visitor-ZED/, 'the kept file names no user' );
    my $next = run_processor( $docroot, $B );
    unlike( $next, qr/visitor-ZED/, 'and the next visitor is not shown one' );
};

subtest 'a render made for one visitor never replaces the kept file' => sub {
    # A layout that asks the visitor's address makes its render that visitor's:
    # process_md keeps it out of the kept file. not_found wrote its result back to
    # a STALE file it found there, to keep the robots tag in it, and so put the
    # visitor's render in place of the kept one.
    my $layout = "$docroot/lazysite/layouts/test/layout.tt";
    my $plain  = slurp($layout);
    put( $layout, $plain . "<!-- [% visitor.in_profile('office') ? 'IN' : 'OUT' %] -->" );

    unlink "$docroot/404.html";
    my $made = run_processor( $docroot, $A );
    like( $made, qr/Status: 404/, 'the page asking the address answers 404' );
    ok( !-f "$docroot/404.html", 'and its render is not kept' );

    # A kept file from before, now stale because 404.md was edited after it.
    put( "$docroot/404.html", "<!DOCTYPE html><html><head></head><body>STALE-KEPT</body></html>\n" );
    my $future = time + 120;
    utime $future, $future, "$docroot/404.md" or die "utime: $!";
    run_processor( $docroot, $B );
    like( slurp("$docroot/404.html"), qr/STALE-KEPT/,
        'the visitor\'s render did not replace the file' );

    put( $layout, $plain );
    age("$docroot/lazysite/layouts/test/layout.tt");
    unlink "$docroot/404.html";
    my $past = time - 100;    # a source edited this second is not kept, so well before now
    utime $past, $past, "$docroot/404.md" or die "utime: $!";
};

subtest 'a 404 on the common path is a read of the kept file, not a render' => sub {
    unlink "$docroot/404.html";
    run_processor( $docroot, $A );
    my $path = "$docroot/404.html";

    # The kept file is changed by hand: a request that renders would lose the
    # mark, one that reads the kept file shows it.
    my $kept = slurp($path);
    $kept =~ s{</body>}{<!--KEPT-MARK--></body>};
    put( $path, $kept );
    my $future = time + 60;
    utime $future, $future, $path or die "utime: $!";
    my @before = stat $path;

    for my $p ( $B, '/third-missing-CCC', '/a/b/c' ) {
        my $out = run_processor( $docroot, $p );
        like( $out, qr/KEPT-MARK/, "$p is answered from the kept file" );
    }
    my @after = stat $path;
    is( $after[9],  $before[9],  'the file is not rewritten (mtime)' );
    is( $after[1],  $before[1],  'nor replaced (inode)' );
    is( slurp($path), $kept, 'and holds what it held' );
};

subtest 'the page asked for at /404 is the same page' => sub {
    unlink "$docroot/404.html";
    my $out = run_processor( $docroot, '/404' );
    like( $out, qr{RU\[/404\]}, '/404 renders at its own address' );
    my $kept = slurp("$docroot/404.html");
    like( $kept, qr{RU\[/404\]}, 'and keeps that' );
};

done_testing();
