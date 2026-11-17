#!/usr/bin/perl
# SM688 part 2: a nav with a NAME, placed where the builder wants it. The name is
# the styling hook (class nav-<name>); items carry the same per-viewer gate as the
# site menu; a change to the file refreshes the cached pages that carry it; and a
# host with a nav_file of its own keeps its own menu, with none of these.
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
make_path("$docroot/lazysite/navs");
spit( "$docroot/lazysite/auth/acls.json", '{}' );
spit( "$docroot/lazysite/nav.conf", "Home | /\n" );
spit( "$docroot/lazysite/navs/intranet.conf",
    "# the staff area\nRota | /staff/rota\nPay | /staff/pay | who: \@finance\n  Slips | /staff/pay/slips\n" );
spit( "$docroot/lazysite/navs/footer.conf", "Contact | /contact\n" );

# Placed in a PAGE body, which works under any layout (SM349: the shipped layouts
# drop the site nav; a named nav does not depend on them).
spit( "$docroot/where.md",
    "---\ntitle: Where\n---\nBefore.\n\n[% navs.intranet.html %]\n\nAfter [% navs.footer.items.0.label %].\n" );
spit( "$docroot/loop.md",
    "---\ntitle: Loop\n---\n[% FOREACH i IN navs.intranet.items %][% i.label %];[% END %]\n" );

sub get {
    my ( $uri, %env ) = @_;
    my $out = run_processor( $docroot, $uri, %env );
    my ( $head, $body ) = split /\r?\n\r?\n/, $out, 2;
    return ( $head // '', $body // '' );
}
my %fin  = ( HTTP_X_REMOTE_USER => 'bob', HTTP_X_REMOTE_GROUPS => 'finance' );
my %anon = ();

my ( undef, $b ) = get( '/where', %anon );
like( $b, qr{<nav class="nav-intranet" aria-label="intranet">}, 'the nav is drawn with its name as the class' );
like( $b, qr{<a href="/staff/rota" class="nav-link">Rota</a>}, 'an ungated item is in it' );
unlike( $b, qr/Pay|Slips|lzsnavgate/, 'the gated item and its child are not shown to a visitor outside the gate' );
like( $b, qr/After Contact\./, 'the items of another named nav are reachable too' );
like( $b, qr/Before\./, 'the page around it is untouched' );

my ( undef, $bf ) = get( '/where', %fin );
like( $bf, qr{<a href="/staff/pay" class="nav-link">Pay</a>}, 'a member of the gate sees the item' );
like( $bf, qr{<a href="/staff/pay/slips" class="nav-link nav-child">Slips</a>}, 'and its child, which took the parent\'s gate' );
unlike( $bf, qr/lzsnavgate/, 'with no token left' );

my ( undef, $bl ) = get( '/loop', %anon );
like( $bl, qr/Rota;/, 'the items are available to a layout\'s own markup' );
unlike( $bl, qr/Pay|lzsnavgate/, 'and a gated item is a token there, never its label, to someone outside the gate' );
my ( undef, $blf ) = get( '/loop', %fin );
like( $blf, qr/Pay;/, 'and its label to a member' );

# A change to the file refreshes the cached page.
ok( -f "$docroot/where.html", 'the page is cached' );
sleep 1;
spit( "$docroot/lazysite/navs/intranet.conf", "Rota | /staff/rota\nCanteen | /staff/canteen\n" );
my ( undef, $b2 ) = get( '/where', %anon );
like( $b2, qr{Canteen</a>}, 'editing a named nav file re-renders the cached page' );

# A nav added later is seen, and one removed is gone.
sleep 1;
unlink "$docroot/lazysite/navs/footer.conf";
my ( undef, $b3 ) = get( '/where', %anon );
unlike( $b3, qr/After Contact/, 'removing a named nav file re-renders the cached page' );

# A name that is not in the alphabet is not a nav.
spit( "$docroot/lazysite/navs/Bad_Name.conf", "X | /x\n" );
spit( "$docroot/where2.md", "---\ntitle: W2\n---\n[% navs.keys.join(',') %]\n" );
my ( undef, $b4 ) = get( '/where2', %anon );
unlike( $b4, qr/Bad_Name/, 'a file whose name is not lowercase letters, digits and hyphens is not offered' );
like( $b4, qr/intranet/, 'the valid one is' );

# A host that has a nav of its own keeps its own menu: no named navs.
open my $cf, '>>', "$docroot/lazysite/lazysite.conf" or die $!;
print {$cf} "alias_hosts: other.example.com, shared.example.com\nalias.other.example.com.nav_file: lazysite/nav-other.conf\n";
close $cf;
spit( "$docroot/lazysite/nav-other.conf", "Elsewhere | /elsewhere\n" );
my ( undef, $b5 ) = get( '/where2', HTTP_HOST => 'other.example.com' );
unlike( $b5, qr/intranet/, 'a host with its own nav_file gets no named navs' );
my ( undef, $b6 ) = get( '/where2', HTTP_HOST => 'shared.example.com' );
like( $b6, qr/intranet/, 'while a host that shares the default nav gets them (the control)' );

done_testing;
