#!/usr/bin/perl
# SM688: the cache answer. A page holding a gated nav item is cached with a token
# for it, and that is safe only while every request for the file passes through
# the processor - which the front end does once auth/acls.json exists (SM688's
# filing). Without it the front end can hand the cached file out itself, so the
# page is not cached at all; and a page already behind a sign-in is never cached
# in the first place, so its menu is resolved for the one viewer.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(setup_auth_site run_processor site_tempdir);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $docroot = site_tempdir();
setup_auth_site($docroot);
spit( "$docroot/lazysite/layouts/test/layout.tt",
    '<html><body><ul>[% FOREACH item IN nav %]<li><a href="[% item.url | url_safe %]">[% item.label %]</a></li>[% END %]</ul>[% content %]</body></html>' );
spit( "$docroot/lazysite/nav.conf", "Home | /\nHandbook | /handbook | who: \@staff\n" );
spit( "$docroot/public.md", "---\ntitle: Public\n---\nA public page.\n" );
spit( "$docroot/inside.md", "---\ntitle: Inside\nauth: required\n---\nInside.\n" );

sub get {
    my ( $uri, %env ) = @_;
    my $out = run_processor( $docroot, $uri, %env );
    my ( $head, $body ) = split /\r?\n\r?\n/, $out, 2;
    return ( $head // '', $body // '' );
}
my %staff = ( HTTP_X_REMOTE_USER => 'bob',   HTTP_X_REMOTE_GROUPS => 'staff' );
my %other = ( HTTP_X_REMOTE_USER => 'carol', HTTP_X_REMOTE_GROUPS => 'other' );

# No acls.json: the front end may serve a cached file without asking.
ok( !-f "$docroot/lazysite/auth/acls.json", 'the site has no acls.json' );
my ( undef, $b1 ) = get( '/public', () );
unlike( $b1, qr/Handbook|lzsnavgate/, 'an anonymous visitor sees no gated item' );
ok( !-f "$docroot/public.html", 'and the page is NOT written to the cache, so the front end cannot serve a token' );
my ( undef, $b2 ) = get( '/public', %staff );
like( $b2, qr{>Handbook</a>}, 'a member still sees it, rendered for them' );

# A page with no gated item is cached as ever.
spit( "$docroot/lazysite/nav.conf", "Home | /\n" );
get( '/public', () );
ok( -f "$docroot/public.html", 'with no gated item the page is cached as before' );
unlink "$docroot/public.html";

# With acls.json the file is cached, tokens and all.
spit( "$docroot/lazysite/nav.conf", "Home | /\nHandbook | /handbook | who: \@staff\n" );
make_path("$docroot/lazysite/auth");
spit( "$docroot/lazysite/auth/acls.json", '{}' );
get( '/public', () );
ok( -f "$docroot/public.html", 'once acls.json exists the page is cached' );

# A page behind a sign-in is never cached, so the menu is the viewer's.
unlink "$docroot/inside.html";
my ( $h3, $b3 ) = get( '/inside', %staff );
like( $b3, qr{>Handbook</a>}, 'on a signed-in page a member sees the gated item' );
ok( !-f "$docroot/inside.html", 'and that page is not cached' );
my ( undef, $b4 ) = get( '/inside', %other );
unlike( $b4, qr/Handbook|lzsnavgate/, 'the next signed-in user, outside the gate, does not' );

done_testing;
