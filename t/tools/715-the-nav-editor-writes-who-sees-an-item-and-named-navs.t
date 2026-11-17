#!/usr/bin/perl
# SM688: the nav's save and read carry an item's gate (`who`) and a nav's name.
#
# nav.conf's current form stays valid and unchanged: an item with no gate writes
# the line it always wrote. A gate is a third field of principals as an ACL read
# list names them. A bad principal is refused, not written (a typo must not
# publish an item to the people it was meant for). A named nav is its own file
# under lazysite/navs/, belongs to the primary site, and is removed by saving it
# with no items.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(site_tempdir);
use Lazysite::Manager::Nav     ();
use Lazysite::Manager::Domains ();
use Lazysite::Manager::Themes  ();

sub slurp { my ($p) = @_; open my $fh, '<', $p or return undef; local $/; my $t = <$fh>; close $fh; return $t }

my $d = site_tempdir();
make_path( "$d/lazysite", "$d/lazysite/cache" );
open my $c, '>', "$d/lazysite/lazysite.conf" or die $!;
print {$c} "site_name: T\n";
close $c;
$Lazysite::Manager::Nav::DOCROOT         = $d;
$Lazysite::Manager::Nav::LAZYSITE_DIR    = "$d/lazysite";
$Lazysite::Manager::Domains::DOCROOT     = $d;
$Lazysite::Manager::Themes::DOCROOT      = $d;
$Lazysite::Manager::Themes::LAZYSITE_DIR = "$d/lazysite";
$Lazysite::Manager::Common::token_auth       = 0;
$Lazysite::Manager::Common::REQUEST_CONFINED = 0;
@Lazysite::Manager::Common::REQUEST_SCOPES   = ();

# --- the site menu: an ungated item writes the line it always did ------------
my $r = Lazysite::Manager::Nav::action_nav_save(
    [ { label => 'Home', url => '/', children => [] },
        { label => 'Docs', url => '/docs', children => [ { label => 'Install', url => '/docs/install' } ] } ],
    '' );
ok( $r->{ok}, 'a menu with no gate saves' ) or diag $r->{error};
my $text = slurp("$d/lazysite/nav.conf");
like( $text, qr{^Home \| /$}m, 'an ungated item is the line Label | url' );
like( $text, qr{^  Install \| /docs/install$}m, 'and an ungated child likewise' );
unlike( $text, qr{/docs/install \|}, 'with no third field' );

# --- a gate is a third field -------------------------------------------------
$r = Lazysite::Manager::Nav::action_nav_save(
    [ { label => 'Home', url => '/', children => [] },
        { label => 'Handbook', url => '/handbook', who => '@staff,  alice', children => [] },
        { label => 'Heading', url => '', who => '@staff', children => [ { label => 'Rota', url => '/rota', who => 'bob' } ] } ],
    '' );
ok( $r->{ok}, 'a menu with gates saves' ) or diag $r->{error};
$text = slurp("$d/lazysite/nav.conf");
like( $text, qr{^Handbook \| /handbook \| who: \@staff, alice$}m, 'a gate is written as the third field, tidied' );
like( $text, qr{^Heading \|  \| who: \@staff$}m, 'a heading with a gate keeps its empty address' );
like( $text, qr{^  Rota \| /rota \| who: bob$}m, 'a child may have a gate of its own' );

my $read = Lazysite::Manager::Nav::action_nav_read('');
is( $read->{items}[1]{who}, '@staff, alice', 'nav-read hands the gate back as written' );
is( $read->{items}[0]{who}, '', 'an ungated item reads with a blank gate' );
is( $read->{items}[2]{children}[0]{who}, 'bob', 'and a child its own' );
is_deeply( $read->{navs}, [], 'and lists no named navs yet' );

# --- the marker, and the format as it was --------------------------------------
require Lazysite::Util;
is_deeply( [ Lazysite::Util::nav_split_who('A | /x?a|b') ], [ 'A | /x?a|b', undef ], 'a line with no marker is whole, a later | in its address kept' );
is_deeply( [ Lazysite::Util::nav_split_who('A | /a | who: @g, u') ], [ 'A | /a', ' @g, u' ], 'the marker splits the gate off the end' );
is_deeply( Lazysite::Util::nav_unsafe_entries("A | /a | who: \@g\nB | javascript:x | who: \@g\n"), [ { line => 2, label => 'B', scheme => 'javascript' } ],
    'the unsafe-address check reads the address, not the gate' );

# --- the url rule still reads the address, not the gate ----------------------
$r = Lazysite::Manager::Nav::action_nav_save(
    [ { label => 'Bad', url => 'javascript:alert(1)', who => '@staff', children => [] } ], '' );
ok( !$r->{ok}, 'an address that can run script is still refused when the item has a gate' );
is( $r->{kind}, 'nav-unsafe-url', 'by the same rule' );

# --- a bad principal is refused, nothing written ------------------------------
my $before = slurp("$d/lazysite/nav.conf");
$r = Lazysite::Manager::Nav::action_nav_save(
    [ { label => 'Oops', url => '/o', who => '@staff; drop', children => [] } ], '' );
ok( !$r->{ok}, 'a gate that is not a list of users and @groups is refused' );
is( $r->{kind}, 'nav-who', 'with its own kind' );
like( $r->{error}, qr/Oops/, 'naming the item' );
is( slurp("$d/lazysite/nav.conf"), $before, 'and the file is not touched' );

# --- named navs ------------------------------------------------------------
$r = Lazysite::Manager::Nav::action_nav_save(
    [ { label => 'Rota', url => '/staff/rota', children => [] },
        { label => 'Pay', url => '/staff/pay', who => '@finance', children => [] } ],
    '', name => 'intranet' );
ok( $r->{ok}, 'a named nav saves' ) or diag $r->{error};
ok( -f "$d/lazysite/navs/intranet.conf", 'into lazysite/navs/<name>.conf' );
like( slurp("$d/lazysite/navs/intranet.conf"), qr{^Pay \| /staff/pay \| who: \@finance$}m, 'with the gate' );
is( slurp("$d/lazysite/nav.conf"), $before, 'and the site menu is untouched' );

$read = Lazysite::Manager::Nav::action_nav_read( '', name => 'intranet' );
ok( $read->{ok}, 'a named nav reads' );
is( $read->{items}[1]{label}, 'Pay', 'its items' );
is( $read->{nav_file}, 'lazysite/navs/intranet.conf', 'and says which file it is' );
is_deeply( $read->{navs}, ['intranet'], 'the list of navs names it' );
$read = Lazysite::Manager::Nav::action_nav_read('');
is_deeply( $read->{navs}, ['intranet'], 'and so does the site menu\'s read' );

for my $bad ( 'Intranet', 'a b', '../x', '9lives', 'main', 'x' x 40 ) {
    $r = Lazysite::Manager::Nav::action_nav_save( [ { label => 'X', url => '/x', children => [] } ], '', name => $bad );
    ok( !$r->{ok}, "the name '" . substr( $bad, 0, 12 ) . "' is refused" );
}
ok( !-e "$d/lazysite/navs/main.conf", 'and nothing was written for it' );

# --- named navs are the primary's ---------------------------------------------
$r = Lazysite::Manager::Nav::action_nav_save( [ { label => 'X', url => '/x', children => [] } ], 'other.example', name => 'extra' );
ok( !$r->{ok}, 'a named nav is not written for a domain' );
like( $r->{error}, qr/primary/, 'and the refusal says it belongs to the primary site' );
ok( !-e "$d/lazysite/navs/extra.conf", 'nothing written' );

# --- removing --------------------------------------------------------------
$r = Lazysite::Manager::Nav::action_nav_save( [], '', name => 'intranet' );
ok( $r->{ok} && $r->{removed}, 'saving a named nav with no items removes it' );
ok( !-e "$d/lazysite/navs/intranet.conf", 'the file is gone' );
$r = Lazysite::Manager::Nav::action_nav_save( [], '' );
ok( $r->{ok}, 'the site menu saved empty is still a menu (not a removal)' );
ok( -f "$d/lazysite/nav.conf", 'its file stays' );

done_testing;
