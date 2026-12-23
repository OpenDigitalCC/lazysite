#!/usr/bin/perl
# SM1620 (ruled 21 December 2026, "Manager only on main with redirect"): /manager
# and /manager/... at every declared alias domain, with a content root of its own or
# without, answer a redirect to the same path and query at the main address - the
# origin of the base site_url of lazysite.conf, never the request's Host. GET and
# HEAD get 302, any other method 308. The main address, an undeclared host, a
# disabled manager and an instance with no usable site_url answer as they did.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_processor site_tempdir);

my $root = repo_root();
my $MAIN = 'https://main.example.test';

# %o: site_url (undef = none), manager ('enabled'), base_croot, manager_path.
sub build {
    my (%o) = @_;
    my $docroot = site_tempdir();
    system( 'cp', '-r', "$root/starter/.", $docroot ) == 0 or die 'copy starter';
    make_path("$docroot/lazysite/cache");
    system( 'cp', "$docroot/lazysite.conf.example", "$docroot/lazysite/lazysite.conf" )
        if -f "$docroot/lazysite.conf.example" && !-f "$docroot/lazysite/lazysite.conf";
    make_path("$docroot/sites/blog");
    open my $pf, '>', "$docroot/sites/blog/index.md" or die $!;
    print {$pf} "---\ntitle: Blog\n---\n\nHello\n";
    close $pf;
    open my $cf, '>>', "$docroot/lazysite/lazysite.conf" or die $!;
    print {$cf} "\nmanager: " . ( $o{manager} // 'enabled' ) . "\n";
    print {$cf} "site_url: $o{site_url}\n"         if defined $o{site_url};
    print {$cf} "content_root: $o{base_croot}\n"   if defined $o{base_croot};
    print {$cf} "manager_path: $o{manager_path}\n" if defined $o{manager_path};
    print {$cf} "alias_hosts: blog.example.test, plain.example.test\n";
    print {$cf} "alias.blog.example.test.content_root: sites/blog\n";
    print {$cf} "alias.blog.example.test.site_url: https://blog.example.test\n";
    close $cf;
    return $docroot;
}

sub status_of { my ($r) = @_; my ($s) = $r =~ /Status:\s*(\d+)/;      return $s // 200 }
sub loc_of    { my ($r) = @_; my ($l) = $r =~ /^Location:\s*(\S*)/mi; return $l }

sub get {
    my ( $docroot, $host, $uri, %e ) = @_;
    return run_processor( $docroot, $uri, HTTP_HOST => $host, QUERY_STRING => '', %e );
}

my $d = build( site_url => $MAIN );

# An alias with a content root of its own, and one with none: both redirected.
for my $host ( 'blog.example.test', 'plain.example.test' ) {
    for my $case (
        [ '/manager/',      '',                      "$MAIN/manager/" ],
        [ '/manager',       '',                      "$MAIN/manager" ],
        [ '/manager/users', 'x=1',                   "$MAIN/manager/users?x=1" ],
        [ '/manager/a b',   '',                      "$MAIN/manager/a%20b" ],
        [ '/manager/u',     'a=%41&b=' . "\xc3\xa9", "$MAIN/manager/u?a=%41&b=%C3%A9" ],
        )
    {
        my ( $uri, $qs, $want ) = @$case;
        my $out = get( $d, $host, $uri, QUERY_STRING => $qs );
        is( status_of($out), 302, "$host $uri: a redirect" ) or diag( substr( $out, 0, 300 ) );
        is( loc_of($out), $want, '...to the same path and query at the main address' );
    }
}

# The query from REQUEST_URI when no REDIRECT_URL is set.
{
    my $out = get( $d, 'plain.example.test', undef,
        REDIRECT_URL => undef, REQUEST_URI => '/manager/users?x=1&y=%C3%A9' );
    is( status_of($out), 302, 'REQUEST_URI form: a redirect' ) or diag( substr( $out, 0, 300 ) );
    is( loc_of($out), "$MAIN/manager/users?x=1&y=%C3%A9", '...with the query from REQUEST_URI' );
}

# A line break in the path or query is encoded, never a header.
{
    my $out = get( $d, 'blog.example.test', "/manager/x\r\nSet-Cookie: a=b", QUERY_STRING => "y=1\r\nX: z" );
    my ($head) = split /\r?\n\r?\n/, $out, 2;
    is( loc_of($out), "$MAIN/manager/x%0D%0ASet-Cookie%3A%20a%3Db?y=1%0D%0AX:%20z",
        'CR LF in the path and the query is percent-encoded in Location' );
    unlike( $head, qr/^Set-Cookie:/mi, 'a line break in the path starts no header' );
    unlike( $head, qr/^X: z/m,         '...nor one in the query' );
}

# GET and HEAD 302; another method 308.
is( status_of( get( $d, 'blog.example.test', '/manager/', REQUEST_METHOD => 'HEAD' ) ), 302, 'HEAD: 302' );
for my $m (qw(POST PUT DELETE)) {
    my $out = get( $d, 'blog.example.test', '/manager/api', REQUEST_METHOD => $m );
    is( status_of($out), 308, "$m: 308, so the method and body are kept" );
    is( loc_of($out),    "$MAIN/manager/api", '...to the same target' );
}

# The host is the configured one, whatever the request names.
for my $h ( 'evil.example.test', 'blog.example.test:8080@evil.example.test' ) {
    local $ENV{HTTP_X_FORWARDED_HOST}  = $h;
    local $ENV{HTTP_X_FORWARDED_PROTO} = 'http';
    my $out = get( $d, 'blog.example.test', '/manager/' );
    is( loc_of($out), "$MAIN/manager/", "a forwarded host header ($h) does not change the target" );
}
{
    my $out = get( $d, 'evil.example.test', '/manager/' );
    like( loc_of($out) // '', qr{\A/login}, 'an undeclared Host is not redirected to anything named by it' );
    unlike( $out, qr/evil\.example\.test/, '...and its name appears nowhere in the answer' );
}

# The main address answers as before: the sign-in.
{
    my $out = get( $d, 'main.example.test', '/manager/' );
    is( status_of($out), 302, 'the main address: the manager answers' );
    like( loc_of($out) // '', qr{\A/login\?next=%2Fmanager%2F\z}, '...with the sign-in, not a redirect away' );
}

# A path sanitise_uri rejects is not redirected.
{
    my $out = get( $d, 'blog.example.test', '/manager/../x' );
    unlike( loc_of($out) // '', qr/main\.example\.test/, 'a path with .. gives no redirect to the main address' );
}

# A manager disabled at the site is refused, not redirected.
{
    my $d2  = build( site_url => $MAIN, manager => 'disabled' );
    my $out = get( $d2, 'blog.example.test', '/manager/' );
    is( status_of($out), 403, 'manager disabled: 403' );
    ok( !defined loc_of($out), '...and no redirect' );
}

# An alias that inherits a base content root is redirected as every alias is.
{
    my $d2  = build( site_url => $MAIN, base_croot => 'sites/blog' );
    my $out = get( $d2, 'plain.example.test', '/manager/' );
    is( loc_of($out), "$MAIN/manager/", 'an alias inheriting the base content_root is redirected' );
}

# A custom manager_path.
{
    my $d2  = build( site_url => $MAIN, manager_path => '/admin' );
    my $out = get( $d2, 'blog.example.test', '/admin/x' );
    is( loc_of($out), "$MAIN/admin/x", 'a custom manager_path is redirected at its own path' );
}

# The shape of site_url: origin only, port kept; userinfo and IDN give none.
for my $case (
    [ "$MAIN/some/path/",                'https://main.example.test/manager/' ],
    [ 'https://main.example.test:8443/', 'https://main.example.test:8443/manager/' ],
    [ 'http://main.example.test',        'http://main.example.test/manager/' ],
    )
{
    my ( $su, $want ) = @$case;
    my $out = get( build( site_url => $su ), 'blog.example.test', '/manager/' );
    is( loc_of($out), $want, "site_url $su: the origin only, port kept" );
}
for my $su ( 'https://user:pw@main.example.test', "https://m\xc3\xbcnchen.example.test",
    undef, '${REQUEST_SCHEME}://${SERVER_NAME}', 'main.example.test', 'ftp://main.example.test',
    'https://blog.example.test' )
{
    my $out = get( build( site_url => $su ), 'blog.example.test', '/manager/' );
    like( loc_of($out) // '', qr{\A/login}, 'site_url ' . ( $su // '(unset)' ) . ': no redirect' );
}

# SM1642: the site_url install.pl writes, `${REQUEST_SCHEME}://<host>`, names the main
# address: the host is the conf's literal one, the scheme is the one a page's
# ${REQUEST_SCHEME} gets (the web server's REQUEST_SCHEME, no forwarded header).
# The redirect acts before the sign-in judgement, so a signed-in request takes the
# same path as the no-session one.
my $INST = '${REQUEST_SCHEME}://main.example.test';
{
    my $di = build( site_url => $INST );
    for my $case (
        [ 'GET',  '/manager',        '',    'http://main.example.test/manager' ],
        [ 'GET',  '/manager/users',  'x=1', 'http://main.example.test/manager/users?x=1' ],
        [ 'HEAD', '/manager',        '',    'http://main.example.test/manager' ],
        )
    {
        my ( $m, $uri, $qs, $want ) = @$case;
        my $out = get( $di, 'blog.example.test', $uri,
            REQUEST_METHOD => $m, QUERY_STRING => $qs, REQUEST_SCHEME => 'http' );
        is( status_of($out), 302, "installed form, $m $uri: a redirect" ) or diag( substr( $out, 0, 300 ) );
        is( loc_of($out), $want, '...to the main address, path and query kept, the request\'s scheme (http)' );
        ( my $w = $want ) =~ s/\Ahttp:/https:/;
        $out = get( $di, 'plain.example.test', $uri,
            REQUEST_METHOD => $m, QUERY_STRING => $qs, REQUEST_SCHEME => 'https' );
        is( loc_of($out), $w, '...and with https when the request is https' );
    }
    {
        my $out = get( $di, 'blog.example.test', '/manager/api', REQUEST_METHOD => 'POST', REQUEST_SCHEME => 'https' );
        is( status_of($out), 308, 'installed form, POST: 308' );
        is( loc_of($out), 'https://main.example.test/manager/api', '...to the same target' );
    }

    # A forged forwarded scheme, host or Host changes nothing: the scheme is the
    # web server's REQUEST_SCHEME, as a page's is, and the host is the conf's.
    for my $h ( 'evil.example.test', 'blog.example.test:8080@evil.example.test' ) {
        local $ENV{HTTP_X_FORWARDED_HOST}  = $h;
        local $ENV{HTTP_X_FORWARDED_PROTO} = 'https';
        local $ENV{HTTP_X_FORWARDED_SSL}   = 'on';
        my $out = get( $di, 'blog.example.test', '/manager/', REQUEST_SCHEME => 'http' );
        is( loc_of($out), 'http://main.example.test/manager/',
            "installed form: forwarded host ($h) and a forged forwarded scheme change neither host nor scheme" );
    }
    {
        my $out = get( $di, 'evil.example.test', '/manager/', REQUEST_SCHEME => 'http' );
        like( loc_of($out) // '', qr{\A/login}, 'installed form: a forged Host selects no alias, so no redirect' );
        unlike( $out, qr/evil\.example\.test/, '...and its name appears nowhere in the answer' );
    }

    # The scheme is the processor's own rule: a page's ${REQUEST_SCHEME} in a conf
    # value takes the same ENV value (interpolate_env), nothing else.
    for my $s ( undef, '', 'ftp', 'javascript' ) {
        my $out = get( $di, 'blog.example.test', '/manager/', REQUEST_SCHEME => $s );
        like( loc_of($out) // '', qr{\A/login}, 'installed form, REQUEST_SCHEME ' . ( $s // '(unset)' ) . ': no redirect' );
    }

    # A scheme that is more than a scheme: a front end that filled REQUEST_SCHEME
    # from a client header would otherwise let the request name the host, the
    # rest of the value reading as a path.
    for my $s ( 'http://evil.example.test/?', 'http://evil.example.test:80/@', 'https://evil.example.test/#', 'http:', 'https ' ) {
        my $out = get( $di, 'blog.example.test', '/manager/', REQUEST_SCHEME => $s );
        like( loc_of($out) // '', qr{\A/login}, "installed form, REQUEST_SCHEME '$s': no redirect" );
        unlike( $out, qr/evil\.example\.test/, '...and the host it names appears nowhere in the answer' );
    }

    # The scheme is written in lower case whatever the server's spelling.
    {
        my $out = get( $di, 'blog.example.test', '/manager/', REQUEST_SCHEME => 'HTTPS' );
        is( loc_of($out), 'https://main.example.test/manager/', 'installed form, REQUEST_SCHEME HTTPS: the Location is lower case' );
    }

    # The main address itself answers as before (the loop guard), whatever the scheme.
    for my $su ( '${REQUEST_SCHEME}://blog.example.test', '${REQUEST_SCHEME}://BLOG.example.test:8443/' ) {
        my $out = get( build( site_url => $su ), 'blog.example.test', '/manager/', REQUEST_SCHEME => 'https' );
        like( loc_of($out) // '', qr{\A/login}, "loop guard with $su: no redirect to the same address" );
    }
    {
        my $out = get( $di, 'main.example.test', '/manager/', REQUEST_SCHEME => 'http' );
        like( loc_of($out) // '', qr{\A/login\?next=%2Fmanager%2F\z}, 'installed form, the main address: the sign-in, as before' );
    }

    # Port and path in the template: the port is kept, the path is dropped.
    {
        my $out = get( build( site_url => '${REQUEST_SCHEME}://main.example.test:8443/some/path' ),
            'blog.example.test', '/manager/', REQUEST_SCHEME => 'https' );
        is( loc_of($out), 'https://main.example.test:8443/manager/', 'installed form with port and path: origin only, port kept' );
    }

    # Refused forms: nothing from the request is named, the request falls through.
    for my $su (
        '${REQUEST_SCHEME}://${HTTP_HOST}',
        '${REQUEST_SCHEME}://${SERVER_NAME}',
        '${HTTP_HOST}',
        '${REQUEST_SCHEME}s://main.example.test',
        'x${REQUEST_SCHEME}://main.example.test',
        '${REQUEST_SCHEME}://main.example.test/${X}',
        '${REQUEST_SCHEME}://main.example.test/${REQUEST_SCHEME}',
        '${REQUEST_SCHEME}://main.${SERVER_NAME}',
        '${REQUEST_SCHEME}://user@main.example.test',
        '${REQUEST_SCHEME}main.example.test',
        '${REQUEST_SCHEME}://',
        '${SERVER_PORT}://main.example.test',
        )
    {
        my $out = get( build( site_url => $su ), 'blog.example.test', '/manager/', REQUEST_SCHEME => 'https' );
        like( loc_of($out) // '', qr{\A/login}, "refused form $su: no redirect" );
        unlike( $out, qr/main\.example\.test/, '...and the answer names no configured main host' );
    }
}

done_testing();
