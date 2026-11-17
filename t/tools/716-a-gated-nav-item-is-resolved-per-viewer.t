#!/usr/bin/perl
# SM688: a nav item visible only to named users or groups. The page is rendered
# and cached ONCE, for everyone; the item is a token in it, and the response is
# resolved for the viewer asking. The hazard this guards is the one the filing
# names: one viewer's gated menu leaking to another through the shared cache.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(setup_auth_site run_processor site_tempdir);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return undef; local $/; my $t = <$fh>; close $fh; return $t }

my $docroot = site_tempdir();
setup_auth_site($docroot);

# A layout that draws the nav the way the fallback does, inside a list.
spit( "$docroot/lazysite/layouts/test/layout.tt",
    '<!DOCTYPE html><html><head><title>[% page_title %]</title></head><body>'
        . '<ul>[% FOREACH item IN nav %]<li><a href="[% item.url | url_safe %]" class="nav-link">[% item.label %]</a>[% FOREACH c IN item.children %]<a href="[% c.url | url_safe %]" class="nav-child">[% c.label %]</a>[% END %]</li>[% END %]</ul>'
        . '[% content %]</body></html>' );
spit( "$docroot/lazysite/nav.conf",
    "Home | /\n"
        . "Handbook | /handbook | who: \@staff\n"
        . "Payroll | /payroll | who: alice\n" );
spit( "$docroot/public.md", "---\ntitle: Public\n---\nA public page.\n" );

sub get {
    my (%env) = @_;
    my $out = run_processor( $docroot, '/public', %env );
    my ( $head, $body ) = split /\r?\n\r?\n/, $out, 2;
    return ( $head // '', $body // '' );
}
my %anon   = ();
my %staff  = ( HTTP_X_REMOTE_USER => 'bob',   HTTP_X_REMOTE_GROUPS => 'staff' );
my %alice  = ( HTTP_X_REMOTE_USER => 'alice', HTTP_X_REMOTE_GROUPS => 'other' );
my %nobody = ( HTTP_X_REMOTE_USER => 'carol', HTTP_X_REMOTE_GROUPS => 'other' );

# auth/acls.json is what routes the front end through the CGI; the site has it.
spit( "$docroot/lazysite/auth/acls.json", '{}' );

# The first request is anonymous and fills the cache.
my ( $h0, $b0 ) = get(%anon);
like( $b0, qr{href="/"[^>]*>Home</a>}, 'the ungated item is there for an anonymous visitor' );
unlike( $b0, qr/Handbook|Payroll|lzsnavgate/, 'an anonymous visitor sees neither gated item, and no token' );
unlike( $b0, qr{<li>\s*</li>}, 'and no empty list item is left behind' );

my $cached = slurp("$docroot/public.html");
ok( defined $cached, 'the public page is cached' ) or diag 'no public.html';
unlike( $cached // '', qr/Handbook|Payroll/, 'LEAK GUARD: the cached file holds no gated label' );
unlike( $cached // '', qr{href="/handbook"|href="/payroll"}, 'LEAK GUARD: nor a gated address' );
like( $cached // '', qr/lzsnavgate1l/, 'it holds the token instead' );

# Served from that cache, each viewer gets their own answer.
my ( $h1, $b1 ) = get(%staff);
like( $b1, qr{<a href="/handbook" class="nav-link">Handbook</a>}, 'a member of @staff sees the group item' );
unlike( $b1, qr/Payroll/, 'and not the item named for another user' );
unlike( $b1, qr/lzsnavgate/, 'no token reaches the member' );

my ( $h2, $b2 ) = get(%alice);
like( $b2, qr{<a href="/payroll" class="nav-link">Payroll</a>}, 'a user named in the gate sees the item' );
unlike( $b2, qr/Handbook/, 'and not the group item they are not in' );

my ( $h3, $b3 ) = get(%nobody);
unlike( $b3, qr/Handbook|Payroll|lzsnavgate/, 'a signed-in user in neither sees neither' );

my ( $h4, $b4 ) = get(%anon);
unlike( $b4, qr/Handbook|Payroll|lzsnavgate/, 'an anonymous visitor after the others still sees neither (nothing carried over)' );
is( slurp("$docroot/public.html"), $cached, 'and the cached file did not change under any viewer' );

# The response is per viewer, so no shared cache may keep it.
like( $h1, qr/^Cache-Control: no-store, private/mi, 'a response with a gated item is no-store, private' );
like( $h0, qr/^Cache-Control: no-store, private/mi, 'including the one that showed the visitor nothing extra' );

# A site whose nav has no gate keeps its public cache headers.
spit( "$docroot/lazysite/nav.conf", "Home | /\nAbout | /about\n" );
unlink "$docroot/public.html";
my ( $h5, $b5 ) = get(%anon);
unlike( $h5, qr/no-store/i, 'with no gated item the page is as cacheable as before' );
like( $b5, qr{About</a>}, 'and renders its items' );

# A gate that names nobody valid hides the item from everybody.
spit( "$docroot/lazysite/nav.conf", "Home | /\nTypo | /typo | who: ???\n" );
unlink "$docroot/public.html";
my ( $h6, $b6 ) = get(%alice);
unlike( $b6, qr/Typo/, 'a gate with no valid principal shows the item to nobody' );

# A child takes its parent's gate.
spit( "$docroot/lazysite/nav.conf", "Home | /\nStaff | /staff | who: \@staff\n  Rota | /staff/rota\n" );
unlink "$docroot/public.html";
my ( $h7, $b7 ) = get(%nobody);
unlike( $b7, qr/Staff|Rota/, 'a child of a gated parent is hidden with it' );
unlike( $b7, qr{<li>\s*</li>}, 'and leaves no empty list item' );
my ( $h8, $b8 ) = get(%staff);
like( $b8, qr{Staff</a>.*Rota</a>}s, 'and shown with it' );

# nav.conf's current form is unchanged: a later `|` in an address is still the
# address (the marker `| who:` is what makes a gate, nothing positional).
spit( "$docroot/lazysite/nav.conf", "Home | /\nQuery | /x?a|b\nWho | /who | who:\n" );
unlink "$docroot/public.html";
my ( $h9, $b9 ) = get(%anon);
like( $b9, qr{href="/x\?a\|b"[^>]*>Query</a>}, 'an address holding a later | reads as it always did' );
like( $b9, qr{href="/who"[^>]*>Who</a>}, 'and an empty gate is no gate' );

done_testing;
