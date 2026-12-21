#!/usr/bin/perl
# SM1620 (ruled 21 December 2026, "Manager only on main with redirect"): /manager
# and /manager/... at a domain that has a content root of its own answer a 302 to
# the same path and query at the main address - the base site_url of lazysite.conf,
# never the request's Host. The main address, a domain with no content root and an
# instance with no usable site_url answer as they did.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_processor site_tempdir);

my $root = repo_root();

sub build {
    my ($site_url) = @_;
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
    print {$cf} "\nmanager: enabled\n";
    print {$cf} "site_url: $site_url\n" if defined $site_url;
    print {$cf} "alias_hosts: blog.example.test, plain.example.test\n";
    print {$cf} "alias.blog.example.test.content_root: sites/blog\n";
    print {$cf} "alias.blog.example.test.site_url: https://blog.example.test\n";
    close $cf;
    return $docroot;
}

sub status_of { my ($r) = @_; my ($s) = $r =~ /Status:\s*(\d+)/; return $s // 200 }
sub loc_of    { my ($r) = @_; my ($l) = $r =~ /^Location:\s*(\S*)/mi; return $l }

sub get {
    my ( $docroot, $host, $uri, $qs ) = @_;
    return run_processor( $docroot, $uri, HTTP_HOST => $host, QUERY_STRING => $qs // '' );
}

my $d = build('https://main.example.test');

for my $case ( [ '/manager/', '', 'https://main.example.test/manager/' ],
    [ '/manager', '', 'https://main.example.test/manager' ],
    [ '/manager/users', 'x=1', 'https://main.example.test/manager/users?x=1' ],
    [ '/manager/a b', '', 'https://main.example.test/manager/a%20b' ], )
{
    my ( $uri, $qs, $want ) = @$case;
    my $out = get( $d, 'blog.example.test', $uri, $qs );
    is( status_of($out), 302, "$uri at the domain with its own content root answers a redirect" )
        or diag( substr( $out, 0, 300 ) );
    is( loc_of($out), $want, '...to the same path and query at the main address' );
}

# The path arrives decoded; a decoded CR LF never reaches the header.
{
    my $out = run_processor( $d, "/manager/x\r\nSet-Cookie: a=b",
        HTTP_HOST => 'blog.example.test', QUERY_STRING => "y=1\r\nX: z" );
    my ($head) = split /\r?\n\r?\n/, $out, 2;
    unlike( $head, qr/^Set-Cookie:/mi, 'a line break in the path starts no header' );
    unlike( $head, qr/^X: z/m, '...nor one in the query' );
}

# The host is the configured one, whatever the request names.
for my $h ( 'evil.example.test', 'blog.example.test:8080@evil.example.test' ) {
    local $ENV{HTTP_X_FORWARDED_HOST} = $h;
    local $ENV{HTTP_X_FORWARDED_PROTO} = 'http';
    my $out = get( $d, 'blog.example.test', '/manager/', '' );
    is( loc_of($out), 'https://main.example.test/manager/', "a forwarded host header ($h) does not change the target" );
}
{
    my $out = get( $d, 'evil.example.test', '/manager/', '' );
    like( loc_of($out) // '', qr{\A/login}, 'an undeclared Host is not redirected to anything named by it' );
    unlike( $out, qr/evil\.example\.test/, '...and its name appears nowhere in the answer' );
}

# The main address and a domain with no content root answer as before: the sign-in.
for my $host ( 'main.example.test', 'plain.example.test' ) {
    my $out = get( $d, $host, '/manager/', '' );
    is( status_of($out), 302, "$host: the manager answers" );
    like( loc_of($out) // '', qr{\A/login\?next=%2Fmanager%2F\z}, '...with the sign-in, not a redirect away' );
}

# No site_url, or one that is not an absolute http(s) URL: today's answer.
for my $su ( undef, '${REQUEST_SCHEME}://${SERVER_NAME}', 'main.example.test', 'ftp://main.example.test' ) {
    my $d2  = build($su);
    my $out = get( $d2, 'blog.example.test', '/manager/', '' );
    like( loc_of($out) // '', qr{\A/login}, 'site_url ' . ( $su // '(unset)' ) . ': no redirect to a manager address' );
}

# A site_url naming the domain itself is no target (it would loop).
{
    my $d3  = build('https://blog.example.test');
    my $out = get( $d3, 'blog.example.test', '/manager/', '' );
    like( loc_of($out) // '', qr{\A/login}, 'a site_url that is this very domain redirects nowhere' );
}

done_testing();
