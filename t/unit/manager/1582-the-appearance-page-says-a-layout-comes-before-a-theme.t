#!/usr/bin/perl
# SM1582: A NEW USER IS SHOWN THAT A THEME NEEDS ITS LAYOUT INSTALLED FIRST.
#
# The Appearance page's own functions, run under node against a stubbed fetch,
# confirm and file reader (t/lib/appearance-layout-harness.js). Held here:
#   - with no layout installed the page says so at the top, asks for the
#     catalogue itself (once), turns the Upload button off, and its empty text
#     points BELOW, where the catalogue is; with layouts it names them and the
#     button is on;
#   - a refusal that says the repository offers the layout is offered to the
#     caller: on yes the page posts layout-install, then the SAME bytes to
#     theme-upload again - two calls, in that order, no whoami in between (an
#     operator holds the grant without listing it; the server's gate decides);
#   - on no, only the first post is made and the refusal is shown;
#   - a caller refused by the server's gate is told whom to ask, and no theme is
#     posted again;
#   - the layout installed and the theme refused is said as it is;
#   - a refusal not offered, or whose repository could not be read, makes no offer.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root);
use PageScript ();

my $root = repo_root();
chomp( my $node = `sh -c 'command -v node || command -v nodejs' 2>/dev/null` );
plan skip_all => 'node not installed' unless length $node && -x $node;

my $page = "$root/starter/manager/appearance.md";
my $src  = PageScript::page_source($page);
my $js   = join "\n", map { PageScript::extract_function( $src, $_, 'appearance.md' ) }
    qw(renderLayoutState renderInstalled postThemeZip themeUploaded installMissingLayouts
    offerLayoutInstall uploadTheme);

my $harness = do {
    open my $h, '<', "$root/t/lib/appearance-layout-harness.js" or die "harness: $!";
    local $/;
    <$h>;
};
my $mgjs = PageScript::layout_js('mgJson') . PageScript::fake_response_js();
$harness =~ s{/\*FUNCTIONS\*/}{$mgjs\n$js} or die 'no FUNCTIONS marker in the harness';

my $dir = tempdir( CLEANUP => 1 );
open my $o, '>', "$dir/run.js" or die $!;
print {$o} $harness;
close $o;
my $raw = `\Q$node\E \Q$dir/run.js\E 2>&1`;
my $r   = eval { JSON::PP->new->decode($raw) } or TestHelper::cannot_run("node said: $raw");

sub urls { return [ map { $_->{url} } @{ $_[0]{posts} } ] }

# --- the state of the page ---
ok( !$r->{noteNone}, 'no layout: the note at the top is shown' );
ok( $r->{btnNone}, '...the Upload button is off' );
like( $r->{titleNone}, qr/Install a layout first/, '...and says why' );
like( $r->{cardNone}, qr/none installed yet/, '...the upload card says none is installed' );
is( $r->{'no layout'}{cats}, 1, '...the catalogue is asked for without a click, once' );
like( $r->{emptyText}, qr/from the catalogue below/, '...and the empty text points below' );
unlike( $r->{emptyText}, qr/above/, '...not above' );
ok( $r->{noteOne}, 'one layout: no note' );
ok( !$r->{btnOne}, '...the Upload button is on' );
is( $r->{cardOne}, 'Installed layouts: default.', '...and the upload card names the layout' );
is( $r->{cardTwo}, 'Installed layouts: default, studio.', '...and each layout there is' );
is( $r->{'one layout'}{cats}, 0, '...the catalogue is not asked for' );

like( $src, qr/Installs under each layout its <code>theme\.json<\/code> names; every one must be installed/,
    'the upload card says every layout the theme names must be installed' );
unlike( $src, qr/Installs under the active layout/, '...and no longer says the active layout' );
like( $src, qr/id="theme-upload-btn"/, 'the Upload button can be turned off' );
like( $src, qr/id="no-layout-note"[^>]*hidden>This site has no layout yet\. Install a layout from Browse the repo below, then add themes\./,
    'the note sits above the cards, hidden until there is no layout' );

# --- the one-step offer ---
my $s = $r->{'offer accepted'};
is_deeply( urls($s),
    [ '/api?action=theme-upload&filename=kit.zip', '/api?action=layout-install', '/api?action=theme-upload&filename=kit.zip' ],
    'accepted: the theme is posted, the layout installed, the theme posted again - in that order' );
is( $s->{posts}[0]{body}, 'ZIPBYTES', '...the first post is the zip' );
is( $s->{posts}[2]{body}, 'ZIPBYTES', '...and the second is the SAME bytes, without asking for the file again' );
is_deeply( JSON::PP::decode_json( $s->{posts}[1]{body} ), { layout => 'studio' }, '...the layout install names the layout' );
is( scalar @{ $s->{asked} }, 1, '...one confirm' );
like( $s->{asked}[0], qr/needs the layout studio.*The repository offers it.*Nothing is activated/s, '...naming the layout and that nothing is activated' );
ok( ( grep { $_ eq 'Theme uploaded: kit' } @{ $s->{said} } ) ? 1 : 0, '...and the theme is reported uploaded' );
ok( !( grep { m{whoami} } @{ urls($s) } ), '...no whoami: the server\'s gate decides, and an operator is offered it' );

$s = $r->{'offer declined'};
is_deeply( urls($s), ['/api?action=theme-upload&filename=kit.zip'], 'declined: nothing is posted after the first call' );
like( $s->{said}[-1], qr/^ERR Theme targets missing layout\(s\): studio\./, '...and the refusal is shown' );

$s = $r->{'no grant'};
is_deeply( urls($s), [ '/api?action=theme-upload&filename=kit.zip', '/api?action=layout-install' ],
    'refused by the gate: the theme is not posted again' );
like( $s->{said}[-1], qr/requires the 'manage_layouts' permission\. Ask someone who holds manage_layouts to install it\. The theme is not installed/,
    '...and the page says whom to ask' );

$s = $r->{'theme refused after the layout'};
like( $s->{said}[-1], qr/^ERR Layout studio is installed, and the theme is not: Invalid theme\.json/,
    'the layout installed and the theme refused: the page says so' );
cmp_ok( $s->{loads}, '>=', 1, '...and shows the layout now installed' );

for my $name ( 'not offered', 'repository unread' ) {
    $s = $r->{$name};
    is_deeply( urls($s), ['/api?action=theme-upload&filename=kit.zip'], "$name: no second call" );
    is( scalar @{ $s->{asked} }, 0, "$name: no offer" );
    like( $s->{said}[-1], qr/^ERR Theme targets missing layout/, "$name: the refusal is shown" );
}

$s = $r->{'plain upload'};
is_deeply( urls($s), ['/api?action=theme-upload&filename=kit.zip'], 'an ordinary upload is one call' );
is( $s->{said}[-1], 'Theme uploaded: kit', '...reported as before' );
is( $s->{fileValue}, '', '...and the file input cleared' );

done_testing;
