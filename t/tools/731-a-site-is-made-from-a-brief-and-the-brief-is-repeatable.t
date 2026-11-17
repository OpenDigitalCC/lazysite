#!/usr/bin/perl
# SM1361 (ruling 205): CREATE FROM A BRIEF.
#
# tools/lazysite-site-create.pl fills an installed site from one JSON brief: its
# name, layout and theme, owner, pages and preloaded rows. The claims:
#
#   - one run makes everything the brief says and prints what it made;
#   - a second run changes nothing: what is as the brief says is `kept`, and the
#     owner is not given a second claim link;
#   - a page that exists with different bytes is a CONFLICT: the run is refused,
#     naming it, and writes nothing (no other page, no row, no layout change);
#   - a layout the site lacks is copied from --catalogue, and refused without one;
#   - a typo in the brief, an unknown table, a bad page path, and invalid JSON are
#     refused before anything is written;
#   - rows are preloaded only into an empty table, and a row that is refused
#     undoes the rows this run had made.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir setup_test_site);

my $root = repo_root();
my $tool = "$root/tools/lazysite-site-create.pl";
my $have_db = eval { require DBI; require DBD::SQLite; require YAML::PP; 1 } ? 1 : 0;

sub put {
    my ( $path, $text ) = @_;
    make_path( $path =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh;
}
sub get { my ($p) = @_; open my $fh, '<', $p or return undef; local $/; return scalar <$fh> }

sub run {
    my (@cmd) = @_;
    my $pid = open( my $fh, '-|' ) // die;
    if ( !$pid ) { open STDERR, '>&', \*STDOUT; exec(@cmd) or exit 127 }
    my $out = do { local $/; <$fh> };
    close $fh;
    return ( $? >> 8, $out );
}

sub layout {
    my ( $lz, $name, $theme ) = @_;
    put( "$lz/layouts/$name/layout.tt",   '<html><body>[% content %]</body></html>' );
    put( "$lz/layouts/$name/layout.json", qq({"name":"$name","version":"1.0"}\n) );
    put( "$lz/layouts/$name/themes/$theme/theme.json",       qq({"name":"$theme","version":"1.0","layouts":["$name"],"config":{}}\n) );
    put( "$lz/layouts/$name/themes/$theme/assets/main.css", "body{}\n" );
}

my $t   = site_tempdir() =~ s{/site/public_html\z}{}r;
my $doc = "$t/site1";
setup_test_site($doc);
my $lz = "$doc/lazysite";
layout( $lz, 'cafe', 'warm' );
if ($have_db) {
    put( "$lz/db/tables/hours.yaml", "public: true\nkey: day\nfields:\n  day:\n    type: text\n    required: true\n  opens:\n    type: text\n" );
    require Lazysite::Data::Tables;
    Lazysite::Data::Tables::apply_schema( $doc, 'hours' );
}
my $catalogue = "$t/catalogue";
put( "$catalogue/bistro/layout.tt",   '<html><body>[% content %]</body></html>' );
put( "$catalogue/bistro/layout.json", qq({"name":"bistro","version":"1.0"}\n) );
put( "$catalogue/bistro/themes/dusk/theme.json",       qq({"name":"dusk","version":"1.0","layouts":["bistro"],"config":{}}\n) );
put( "$catalogue/bistro/themes/dusk/assets/main.css", "body{}\n" );

my $brief = {
    site_name => 'Cafe Roma',
    layout    => 'cafe',
    theme     => 'warm',
    owner     => 'kim',
    pages     => [
        { path => 'cafe.md', content => "---\ntitle: Cafe\n---\nHello.\n" },
        { path => 'menu/index.md', content => "---\ntitle: Menu\n---\nCoffee.\n" },
    ],
    ( $have_db ? ( data => { hours => [ { day => 'Mon', opens => '8' }, { day => 'Tue', opens => '8' } ] } ) : () ),
};
my $bf = "$t/brief.json";
put( $bf, encode_json($brief) );
my @base = ( $^X, $tool, '--docroot', $doc, '--brief', $bf );

# ---- dry run, then the run ---------------------------------------------------------
my ( $rc, $out ) = run( @base, '--dry-run' );
is( $rc, 0, 'dry run: exits 0' ) or diag $out;
like( $out, qr/would\s+layout cafe, theme warm/, 'dry run: says what it would do' );
ok( !-e "$doc/cafe.md" && get("$lz/lazysite.conf") !~ /Cafe Roma/, 'dry run: writes nothing' );

( $rc, $out ) = run(@base);
is( $rc, 0, 'run: exits 0' ) or diag $out;
like( $out, qr/made\s+site_name 'Cafe Roma'/,    'run: prints what it made: the name' );
like( $out, qr/made\s+layout cafe, theme warm/,  'run: the layout and theme' );
like( $out, qr/made\s+owner account 'kim'/,      'run: the owner' );
like( $out, qr/made\s+page menu\/index\.md/,     'run: a page' );
like( $out, qr{/claim\?u=kim&c=lzc_}, 'run: the owner gets a single-use link' );
my $conf = get("$lz/lazysite.conf");
like( $conf, qr/^site_name: Cafe Roma$/m, 'run: site_name is in the conf' );
like( $conf, qr/^layout: cafe$/m,         'run: the layout is active' );
like( $conf, qr/^theme: warm$/m,          'run: the theme is active' );
is( get("$doc/cafe.md"), "---\ntitle: Cafe\n---\nHello.\n", 'run: the page is written as the brief has it' );
ok( -f "$doc/menu/index.md", 'run: and a page in a folder' );
if ($have_db) {
    like( $out, qr/made\s+data hours \(2 rows\)/, 'run: the rows' );
    my $r = Lazysite::Data::Tables::read_rows( $doc, 'hours', as => 'operator' );
    is( scalar @{ $r->{rows} }, 2, 'run: both rows are in the table' );
}

# ---- repeat: nothing changes ---------------------------------------------------------
my $conf1 = get("$lz/lazysite.conf");
( $rc, $out ) = run(@base);
is( $rc, 0, 'again: exits 0' ) or diag $out;
unlike( $out, qr/\bmade\b/, 'again: nothing is made' );
like( $out, qr/kept\s+owner account 'kim' \(already there\)/, 'again: the owner is kept' );
unlike( $out, qr{/claim\?}, 'again: no second claim link' );
like( $out, qr/kept\s+page cafe\.md/, 'again: the page is kept' );
like( $out, qr/kept\s+data hours \(2 rows already\)/, 'again: the table is kept' ) if $have_db;
is( get("$lz/lazysite.conf"), $conf1, 'again: the conf is as it was' );

# ---- a conflict writes nothing --------------------------------------------------------
put( "$doc/cafe.md", "---\ntitle: Cafe\n---\nThe owner's own words.\n" );
my $b2 = { %$brief, site_name => 'Another', pages => [ @{ $brief->{pages} }, { path => 'extra.md', content => "---\ntitle: X\n---\nx\n" } ] };
put( $bf, encode_json($b2) );
( $rc, $out ) = run(@base);
is( $rc, 1, 'conflict: refused' );
like( $out, qr/page 'cafe\.md' exists and differs/, 'conflict: names the page' );
ok( !-e "$doc/extra.md", 'conflict: no other page was written' );
is( get("$lz/lazysite.conf"), $conf1, 'conflict: nor the name changed' );
is( get("$doc/cafe.md"), "---\ntitle: Cafe\n---\nThe owner's own words.\n", 'conflict: and the owner\'s page is as they left it' );
put( $bf, encode_json($brief) );

# ---- refused before a write ------------------------------------------------------------
sub refuses {
    my ( $label, $b, $re, @extra ) = @_;
    put( $bf, ref $b ? encode_json($b) : $b );
    my ( $r, $o ) = run( @base, @extra );
    is( $r, 1, "$label: refused" ) or diag $o;
    like( $o, $re, "$label: says why" );
    return;
}
refuses( 'a typo in a key', { site_nam => 'x' }, qr/key this tool does not know: site_nam/ );
refuses( 'invalid JSON', '{ nope', qr/not valid JSON/ );
refuses( 'a layout the site lacks', { layout => 'nowhere' }, qr/layout 'nowhere' is not installed on this site; give --catalogue/ );
refuses( 'a theme the layout lacks', { layout => 'cafe', theme => 'cold' }, qr/theme 'cold' is not installed under layout 'cafe'/ );
refuses( 'a path that leaves the site', { pages => [ { path => '../out.md', content => 'x' } ] }, qr/is not a page path/ );
refuses( 'a page in the engine tree', { pages => [ { path => 'lazysite/lazysite.md', content => 'x' } ] }, qr/is not a page path/ );
refuses( 'content and file together', { pages => [ { path => 'a.md', content => 'x', file => 'y' } ] }, qr/give content or file/ );
refuses( 'an unknown table', { data => { nothere => [ { a => 1 } ] } }, qr/declares no table of that name/ );
refuses( 'a bad owner name', { owner => 'a b' }, qr/owner must be an account name/ );
ok( !-e "$doc/out.md" && !-e "$doc/../out.md", 'refused: nothing was written' );

# ---- the catalogue -----------------------------------------------------------------------
put( $bf, encode_json( { layout => 'bistro', theme => 'dusk' } ) );
( $rc, $out ) = run( @base, '--catalogue', $catalogue );
is( $rc, 0, 'catalogue: exits 0' ) or diag $out;
like( $out, qr/made\s+layout bistro, copied from the catalogue/, 'catalogue: the layout is copied' );
ok( -f "$lz/layouts/bistro/themes/dusk/theme.json", 'catalogue: with its theme' );
like( get("$lz/lazysite.conf"), qr/^layout: bistro$/m, 'catalogue: and active' );
ok( -f "$catalogue/bistro/layout.json", 'catalogue: the catalogue itself is untouched' );

# ---- a refused row undoes the rows made ----------------------------------------------------
if ($have_db) {
    put( "$lz/db/tables/specials.yaml", "public: true\nkey: item\nfields:\n  item:\n    type: text\n    required: true\n" );
    Lazysite::Data::Tables::apply_schema( $doc, 'specials' );
    put( $bf, encode_json( { pages => [ { path => 'later.md', content => "---\ntitle: L\n---\nl\n" } ],
                data => { specials => [ { item => 'soup' }, { item => undef } ] } } ) );
    ( $rc, $out ) = run(@base);
    is( $rc, 1, 'a refused row: the run is refused' ) or diag $out;
    like( $out, qr/a row was refused/, 'a refused row: says so' );
    my $r = Lazysite::Data::Tables::read_rows( $doc, 'specials', as => 'operator' );
    is( scalar @{ $r->{rows} }, 0, 'a refused row: the row made before it is undone' );
    ok( !-e "$doc/later.md", 'a refused row: and no page was written' );
}

done_testing();
