#!/usr/bin/perl
# n851 (SM1445 R1): the ONE rule for a site's own bad-URL patterns (`bad_url_extra`), as the
# Config page's save and the agent's add both apply it. A pattern is a substring of the
# request path, so one that is short or plain blocks nearly every address, and one that
# sits inside an address the site serves blocks its own visitors: refused, naming the
# address. The add writes through the one conf writer, once, under its lock.
#
# Sabotage: make validate_extra return '' (or drop the _own_addresses test) and the
# refusal subtests fail; the old code had no rule at all (any text was stored).
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(site_tempdir);
use Lazysite::BadUrl ();
use Lazysite::Paths  ();
use Lazysite::Manager::BadUrl ();
use Lazysite::Manager::Common ();

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t }

my $d = site_tempdir();
make_path( "$d/lazysite", "$d/blog", "$d/docs/guide", "$d/.hidden" );
spit( "$d/lazysite/lazysite.conf", "site_name: T\nmanager_path: /admin-area\n" );
spit( "$d/index.md",             "---\ntitle: Home\n---\nHome\n" );
spit( "$d/about.md",             "---\ntitle: About\n---\nAbout\n" );
spit( "$d/blog/hello-world.md",  "---\ntitle: H\n---\nH\n" );
spit( "$d/docs/guide/index.md",  "---\ntitle: G\n---\nG\n" );
spit( "$d/.hidden/secret-page.md", "---\ntitle: S\n---\nS\n" );
my $lz = Lazysite::Paths::lazysite_dir($d);

sub why { return Lazysite::BadUrl::validate_extra( $_[0], $lz ) }

# --- accepted -------------------------------------------------------------------------
is( why('/secret-scan'),               '', 'an ordinary probe path is accepted' );
is( why('/backup.sql, .bak, /old-site/'), '', 'a list of them is accepted' );
is( why(''),                           '', 'and an empty list (clearing the key)' );

# --- refused: too broad ----------------------------------------------------------------
like( why('/'),   qr/'\/' is too short or too plain/, 'a lone slash would match every address' );
like( why('a'),   qr/too short/,                      'one character' );
like( why('ab'),  qr/too short/,                      'two characters' );
like( why('...'), qr/too short or too plain/,         'no letter or digit' );
like( why('/-/'), qr/too short or too plain/,         'punctuation only' );

# --- refused: not one clean path part ---------------------------------------------------
like( why("/a b/c"),     qr/holds a space, a control or a non-ASCII/, 'a space inside' );
like( why("/caf\x{e9}"), qr/non-ASCII/,                              'a non-ASCII character' );
like( why( '/' . ( 'x' x 130 ) ), qr/longer than 120/,                'longer than 120 characters' );

# --- refused: it would block the site's own pages ---------------------------------------
like( why('/about'),        qr/'\/about' would block the site's own address \/about/,    'a page of the site' );
like( why('/abou'),         qr/would block the site's own address \/about/,              'a part of a page address' );
like( why('hello-world'),   qr/would block the site's own address \/blog\/hello-world/, 'a part of a nested page' );
like( why('/docs/guide'),   qr/would block the site's own address \/docs\/guide/,        'a section index' );
like( why('/admin-area/x'), qr/would block the site's own address \/admin-area/,          "a path inside the manager's own area (manager_path)" );
like( why('/login'),        qr/would block the site's own address \/login/,              'the sign-in page' );
like( why('/lazysite-assets/css'), qr/would block the site's own address/,             "the engine's assets" );
is( why('/secret-page'), '', 'a page under a hidden folder is not served, so it is not the site\'s own address' );
my $both = why('/secret-scan, /about, /x');
like( $both, qr/'\/about' would block/, 'every refused item in a list is named' );
like( $both, qr/'\/x' is too short/,   '...' );
unlike( $both, qr/secret-scan/, 'and a good one in the list is not' );
like( why( join ',', map {"/p$_-xx"} 1 .. 101 ), qr/at most 100 patterns/, 'a list over 100 is refused' );

# --- the add: the same rule, one write, no duplicates ------------------------------------
$Lazysite::Manager::Common::DOCROOT = $d;
{
    local $ENV{LAZYSITE_ACTING_USER};
    my $r = Lazysite::Manager::BadUrl::action_pattern_add( $d, 'agent', '/secret-scan' );
    ok( $r->{ok} && $r->{added}, 'a good pattern is added' ) or diag explain $r;
    is_deeply( $r->{extra}, ['/secret-scan'], '...and the answer lists what the site now keeps' );
    like( slurp("$d/lazysite/lazysite.conf"), qr/^bad_url_extra: \/secret-scan$/m, 'written to lazysite.conf' );
    like( slurp("$d/lazysite/lazysite.conf"), qr/^manager_path: \/admin-area$/m,   'beside the settings it found' );

    my $r2 = Lazysite::Manager::BadUrl::action_pattern_add( $d, 'agent', '/other-trap' );
    ok( $r2->{ok} && $r2->{added}, 'a second pattern is added' );
    is_deeply( $r2->{extra}, [ '/secret-scan', '/other-trap' ], '...to the list, keeping the first' );
    like( slurp("$d/lazysite/lazysite.conf"), qr/^bad_url_extra: \/secret-scan,\/other-trap$/m, 'one line' );

    my $r3 = Lazysite::Manager::BadUrl::action_pattern_add( $d, 'agent', ' /secret-scan ' );
    ok( $r3->{ok} && !$r3->{added}, 'adding one already there is not an error, and adds nothing' );
    is( scalar( () = slurp("$d/lazysite/lazysite.conf") =~ /^bad_url_extra:/mg ), 1, 'and the key is still one line' );

    my $before = slurp("$d/lazysite/lazysite.conf");
    for my $bad ( '/about', '/', 'a,b', '', undef, [] ) {
        my $x = Lazysite::Manager::BadUrl::action_pattern_add( $d, 'agent', $bad );
        ok( !$x->{ok}, 'refused: ' . ( defined $bad ? ( ref $bad ? 'a reference' : "'$bad'" ) : 'undef' ) ) or diag explain $x;
    }
    is( slurp("$d/lazysite/lazysite.conf"), $before, 'a refused add writes nothing' );

    my $none = Lazysite::Manager::BadUrl::action_pattern_add( $d, '', '/trap-two' );
    is( $none->{kind}, 'forbidden', 'no account asking: refused (the conf is written for an account)' );

    my $refused = Lazysite::Manager::BadUrl::action_pattern_add( $d, 'agent', '/about' );
    like( $refused->{error}, qr/'pattern' is refused: '\/about' would block the site's own address \/about/,
        'the refusal names the field and the address' );
}

# --- the Config page's save asks the same rule --------------------------------------------
my $desc = qx($^X \Q$FindBin::Bin/../../extensions/bad-url-blocker.pl\E --describe);
like( $desc, qr/"key":"bad_url_extra"[^}]*"validate":"Lazysite::BadUrl::validate_extra"|"validate":"Lazysite::BadUrl::validate_extra"[^}]*"key":"bad_url_extra"/,
    'bad_url_extra names the validator the add uses' );

done_testing;
