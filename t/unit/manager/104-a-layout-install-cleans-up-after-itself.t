#!/usr/bin/perl
# SM533 + SM1577: the three archive actions work in a folder of their own and
# leave nothing behind.
#
# SM533: a manifest install handed its working folder to a cleaner that did not
# recognise the name, so every install_layout call left its downloaded packages
# in /tmp and reported success as though it had tidied.
#
# SM1577: the theme upload, the catalogue actions and the manifest install used
# to work in /tmp/lazysite-<kind>-<pid>, a name fixed by the process id, made
# with make_path (which accepts a folder already there, whoever owns it), and
# extracted through the unresolved path (which Archive::Zip refuses when a
# link is in it: every macOS host). Now each is a folder made new by
# Common::make_working_dir under File::Spec->tmpdir, extracted into by its
# resolved path, and removed by Common::remove_working_dir, which removes only
# a folder this process made - not one found by its name.
use strict;
use warnings;
use Test::More;
use Cwd        ();
use File::Temp qw(tempdir);
use File::Path qw(make_path remove_tree);
use JSON::PP   qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(cannot_run);

# --- LWP::UserAgent stub: one queued response per ->get (as 06 does) ---
{
    package LWP::UserAgent;
    our @MOCK_RESPONSES;
    sub new { return bless {}, 'LWP::UserAgent' }
    sub get { return shift @MOCK_RESPONSES // die "mock LWP: no response queued\n" }
    package MockResponse;
    sub new        { my ( $c, %a ) = @_; return bless {%a}, $c }
    sub is_success { $_[0]{status} >= 200 && $_[0]{status} < 300 }
    sub content    { $_[0]{body} }
    sub status_line { $_[0]{status} . ' mock' }
}
$INC{'LWP/UserAgent.pm'} = 'mocked';
sub queue_zip { push @LWP::UserAgent::MOCK_RESPONSES, MockResponse->new( status => 200, body => $_[0] ) }

require Lazysite::Manager::Layouts;
require Lazysite::Manager::Themes;
require Lazysite::Manager::Common;
cannot_run('Archive::Zip is not installed') unless eval { require Archive::Zip; 1 };

# --- the fixture: a real folder for TMPDIR, a link to it, and a docroot ---
my $outer = tempdir( CLEANUP => 1 );
my $real  = "$outer/real-tmp";
my $link  = "$outer/link-tmp";
make_path($real);
symlink( $real, $link ) or die "symlink: $!";
$real = Cwd::realpath($real);

my $doc = "$outer/site/public_html";
make_path("$doc/lazysite/layouts/default");
sub spew { my ( $p, $s ) = @_; open my $f, '>', $p or die "$p: $!"; print {$f} $s; close $f }
spew( "$doc/lazysite/lazysite.conf", "layout: default\ntheme: default\nlayouts_repo: example/layouts\nmanager_upload_max_mb: 1\n" );
spew( "$doc/lazysite/layouts/default/layout.tt", "<html>[% content %]</html>\n" );
for my $m (qw(Common Themes Layouts)) {
    no strict 'refs';
    ${"Lazysite::Manager::${m}::DOCROOT"}      = $doc;
    ${"Lazysite::Manager::${m}::LAZYSITE_DIR"} = "$doc/lazysite";
}

# The names the old code used, made before anything runs. They are in the real
# /tmp, and the new code must neither use nor remove them.
my $decoy = "$outer/decoy";
make_path($decoy);
spew( "$decoy/marker", "decoy\n" );
my %OLD = (
    theme   => "/tmp/lazysite-theme-$$",
    layouts => "/tmp/lazysite-layouts-$$",
    install => "/tmp/lazysite-layout-install-$$",
);
END {
    for my $p ( values %OLD ) {
        if ( -l $p ) { unlink $p }
        elsif ( -d $p ) { remove_tree($p) }
    }
}

# --- archives ---
sub zip_bytes {
    my (%f) = @_;
    my $z = Archive::Zip->new;
    $z->addString( $f{$_}, $_ ) for sort keys %f;
    my $out = '';
    open my $fh, '>', \$out or die;
    binmode $fh;
    $z->writeToFileHandle($fh) == Archive::Zip::AZ_OK() or die 'zip write failed';
    close $fh;
    return $out;
}
sub theme_json { encode_json( { name => $_[0], version => '1', layouts => ['default'] } ) }
sub theme_zip  { zip_bytes( 'theme.json' => theme_json( $_[0] ), 'assets/main.css' => "body{}\n" ) }
my $W = 'OpenDigitalCC-lazysite-layouts-abc123';
sub release_zip { zip_bytes( "$W/layouts/default/themes/$_[0]/theme.json" => theme_json( $_[0] ), "$W/layouts/default/themes/$_[0]/assets/main.css" => "body{}\n" ) }

sub entries_in { my ($d) = @_; opendir my $dh, $d or die "$d: $!"; my @e = grep { !/^\./ } readdir $dh; closedir $dh; return sort @e }
sub clean_installed { remove_tree("$doc/lazysite/layouts/default/themes"); remove_tree("$doc/lazysite-assets") }

# --- the actions, each as one closure that returns its result ---
sub up_theme { my ($z) = @_; return Lazysite::Manager::Themes::action_theme_upload( $z, 't.zip' ) }
sub up_layouts {
    my ($z) = @_;
    queue_zip($z);
    return Lazysite::Manager::Layouts::action_layouts_install('{"tag":"v1.0.0"}');
}
sub up_release {
    my ($z) = @_;
    queue_zip($z);
    return Lazysite::Manager::Layouts::action_layouts_release_contents('v1.0.0');
}

# The manifest install: real _download_extract and real extraction, with the
# package bytes handed back by a stubbed _http_get. The two installers record
# what they found in the folder they were given.
my %seen;
sub up_manifest {
    my (%o) = @_;
    %seen = ();
    no warnings 'redefine';
    local *Lazysite::Manager::Layouts::_http_get = sub {
        my ($url) = @_;
        return ( 0, 'no such package' ) if $o{fail_download};
        return ( 1, '{}' ) if $url =~ /manifest\.json/;
        return ( 1, $url =~ /theme/ ? theme_zip('demo') : zip_bytes( 'layout.tt' => "<html></html>\n" ) );
    };
    local *Lazysite::Manager::Layouts::_resolve_manifest_install = sub {
        return { ok => 1, layout => { name => 'demo', package => 'layout.zip' },
            themes => [ { name => 'demo', package => 'theme.zip' } ] };
    };
    local *Lazysite::Manager::Layouts::_install_layout_from_dir = sub {
        my ($d) = @_;
        $seen{layout_dir}  = $d;
        $seen{layout_file} = -f "$d/layout.tt" ? 1 : 0;
        die "boom in layout install\n" if $o{die};
        return $o{layout_fails} ? { ok => 0, error => 'nope' } : { ok => 1 };
    };
    local *Lazysite::Manager::Layouts::_install_theme_from_dir = sub {
        my ($d) = @_;
        $seen{theme_file} = -f "$d/theme.json" ? 1 : 0;
        return { ok => 1 };
    };
    local *Lazysite::Manager::Layouts::_mirror_theme_assets = sub { 0 };
    return Lazysite::Manager::Layouts::action_layout_install('{"layout":"demo","theme":"demo"}');
}

# ---------------------------------------------------------------------------
subtest 'the helper makes a new resolved folder and removes only what it made' => sub {
    local $ENV{TMPDIR} = $link;
    my $a = Lazysite::Manager::Common::make_working_dir('theme');
    my $b = Lazysite::Manager::Common::make_working_dir('theme');
    ok( defined $a && defined $b, 'two folders made' );
    isnt( $a, $b, 'two calls give two different names' );
    ok( -d $a && -d $b, 'both exist' );
    is( $a, Cwd::realpath($a), 'the path is its own realpath' );
    like( $a, qr{\A\Q$real\E/lazysite-theme-\w+\z}, 'under the resolved temporary directory, named for its kind' );
    unlike( $a, qr{\Q$link\E}, 'the link is not in the path' );
    is( ( stat $a )[2] & 07777, 0700, 'private to the process user' );

    # A folder at a name of the old shape, beside them, made by someone else.
    my $other = "$real/lazysite-theme-123456";
    make_path($other);
    spew( "$other/marker", "x\n" );
    Lazysite::Manager::Common::remove_working_dir($other);
    ok( -f "$other/marker", 'a folder this process did not make is left alone' );
    Lazysite::Manager::Common::remove_working_dir($a);
    ok( !-e $a, 'a folder it made is removed' );
    ok( -d $b, 'and its sibling is not' );

    # Once removed, the name is no longer ours: made again by someone else, it stays.
    make_path($a);
    spew( "$a/marker", "y\n" );
    Lazysite::Manager::Common::remove_working_dir($a);
    ok( -f "$a/marker", 'a removed folder\'s name, made again by someone else, is not removed' );
    Lazysite::Manager::Common::remove_working_dir($b);
    ok( !-e $b, 'the sibling goes by its own path' );
    remove_tree( $other, $a );
    Lazysite::Manager::Common::remove_working_dir(undef);
    pass('undef is not an error');
};

subtest 'a temporary directory reached by a link: all three actions extract' => sub {
    local $ENV{TMPDIR} = $link;
    clean_installed();

    my $r = up_theme( theme_zip('plain') );
    ok( $r->{ok}, 'the theme upload succeeds' ) or diag explain $r;
    ok( -f "$doc/lazysite/layouts/default/themes/plain/theme.json", 'and the theme is installed' );
    clean_installed();

    $r = up_layouts( release_zip('alpha') );
    ok( $r->{ok}, 'the catalogue install succeeds' ) or diag explain $r;
    ok( -f "$doc/lazysite/layouts/default/themes/alpha/theme.json", 'and the theme is installed' );
    clean_installed();

    $r = up_release( release_zip('beta') );
    ok( $r->{ok}, 'the release preview succeeds' ) or diag explain $r;
    is_deeply( [ map { $_->{name} } @{ $r->{themes} } ], ['beta'], 'and finds the theme in the extracted release' );

    $r = up_manifest();
    ok( $r->{ok}, 'the manifest install succeeds' ) or diag explain $r;
    ok( $seen{layout_file}, 'the layout package was extracted where the installer looked' );
    ok( $seen{theme_file},  'the theme package was extracted where the installer looked' );
    unlike( $seen{layout_dir} // '', qr{\Q$link\E}, 'through a path with no link in it' );

    is_deeply( [ entries_in($real) ], [], 'and nothing is left in the temporary directory' );
};

subtest 'a folder already at the old name is neither used nor removed' => sub {
    delete local $ENV{TMPDIR};
    clean_installed();

    make_path( $OLD{theme} );
    spew( "$OLD{theme}/marker", "theme\n" );
    symlink( $decoy, $OLD{layouts} ) or die "symlink $OLD{layouts}: $!";
    make_path( $OLD{install} );
    spew( "$OLD{install}/marker", "install\n" );

    my @r = ( up_theme( theme_zip('plain') ), up_layouts( release_zip('alpha') ), up_release( release_zip('beta') ), up_manifest() );
    ok( $_->{ok}, 'the action succeeds beside the old name' ) or diag explain $_ for @r;

    ok( -f "$OLD{theme}/marker",   'the folder at the old theme name is untouched' );
    ok( -f "$OLD{install}/marker", 'the folder at the old install name is untouched' );
    ok( -f "$decoy/marker",        'the folder the old layouts name links to is untouched' );
    ok( -l $OLD{layouts},          'and so is the link' );
    my @strays = grep { -e } map { ( "$OLD{theme}/$_", "$OLD{install}/$_", "$decoy/$_" ) } qw(upload.zip release.zip pkg.zip extracted layout);
    is_deeply( \@strays, [], 'no archive or extracted folder was written into them' );
    clean_installed();
};

subtest 'the working folder is gone after a success and after each refusal' => sub {
    local $ENV{TMPDIR} = $real;
    clean_installed();
    my $links_zip = do {
        my $z = Archive::Zip->new;
        $z->addString( theme_json('linky'), 'theme.json' );
        $z->addString( '/etc/passwd',       'assets/passwd' );
        my $out = '';
        open my $fh, '>', \$out or die;
        binmode $fh;
        $z->writeToFileHandle($fh);
        close $fh;
        my $at = 0;
        while ( ( $at = index( $out, "PK\x01\x02", $at ) ) >= 0 ) {
            my $nl = unpack( 'v', substr( $out, $at + 28, 2 ) );
            if ( substr( $out, $at + 46, $nl ) eq 'assets/passwd' ) {
                substr( $out, $at + 5,  1 ) = chr(3);
                substr( $out, $at + 38, 4 ) = pack( 'V', 0120777 << 16 );
            }
            $at += 46 + $nl;
        }
        $out;
    };

    my @cases = (
        [ 'theme: a success'                 => sub { up_theme( theme_zip('plain') ) },                                           1 ],
        [ 'theme: not a zip'                 => sub { up_theme('this is not a zip') },                                            0 ],
        [ 'theme: a symbolic link'           => sub { up_theme($links_zip) },                                                     0 ],
        [ 'theme: a file type that runs'     => sub { up_theme( zip_bytes( 'theme.json' => theme_json('x'), 'assets/x.php' => '<?php ?>' ) ) }, 0 ],
        [ 'theme: an absolute entry'         => sub { up_theme( zip_bytes( '/abs.txt' => 'x', 'theme.json' => theme_json('x') ) ) }, 0 ],
        [ 'theme: a slip entry'              => sub { up_theme( zip_bytes( '../slip.txt' => 'x', 'theme.json' => theme_json('x') ) ) }, 0 ],
        [ 'theme: no theme.json'             => sub { up_theme( zip_bytes( 'assets/main.css' => 'x' ) ) },                         0 ],
        [ 'catalogue install: a success'     => sub { up_layouts( release_zip('alpha') ) },                                       1 ],
        [ 'catalogue install: not a zip'     => sub { up_layouts('this is not a zip') },                                          0 ],
        [ 'catalogue install: a slip entry'  => sub { up_layouts( zip_bytes( "$W/../slip" => 'x', "$W/layouts/a" => 'x' ) ) },     0 ],
        [ 'catalogue install: no wrapper'    => sub { up_layouts( zip_bytes( 'one/f' => 'x', 'two/f' => 'x' ) ) },                0 ],
        [ 'catalogue install: no layouts/'   => sub { up_layouts( zip_bytes( "$W/README" => 'x' ) ) },                            0 ],
        [ 'release preview: a success'       => sub { up_release( release_zip('beta') ) },                                        1 ],
        [ 'release preview: a slip entry'    => sub { up_release( zip_bytes( "$W/../slip" => 'x', "$W/layouts/a" => 'x' ) ) },     0 ],
        [ 'release preview: no layouts/'     => sub { up_release( zip_bytes( "$W/README" => 'x' ) ) },                            0 ],
        [ 'manifest install: a success'      => sub { up_manifest() },                                                            1 ],
        [ 'manifest install: no download'    => sub { up_manifest( fail_download => 1 ) },                                        0 ],
        [ 'manifest install: layout refused' => sub { up_manifest( layout_fails => 1 ) },                                         0 ],
    );
    for my $c (@cases) {
        my ( $name, $run, $want ) = @$c;
        clean_installed();
        my $r = $run->();
        is( $r->{ok} ? 1 : 0, $want, "$name: the result" ) or diag explain $r;
        is_deeply( [ entries_in($real) ], [], "$name: no working folder is left" );
    }
};

subtest 'the working folder is gone after a die inside the work' => sub {
    local $ENV{TMPDIR} = $real;
    clean_installed();
    no warnings 'redefine';

    {
        local *Lazysite::Manager::Themes::_install_theme_from_dir = sub { die "boom in theme install\n" };
        eval { up_theme( theme_zip('plain') ) };
        like( $@, qr/boom in theme install/, 'theme upload: the die goes on up' );
        is_deeply( [ entries_in($real) ], [], 'theme upload: no working folder is left' );
    }
    {
        local *Lazysite::Manager::Layouts::_install_theme_from_dir = sub { die "boom in catalogue install\n" };
        eval { up_layouts( release_zip('alpha') ) };
        like( $@, qr/boom in catalogue install/, 'catalogue install: the die goes on up' );
        is_deeply( [ entries_in($real) ], [], 'catalogue install: no working folder is left' );
    }
    {
        local *Lazysite::Manager::Layouts::_release_themes = sub { die "boom in release preview\n" };
        eval { up_release( release_zip('beta') ) };
        like( $@, qr/boom in release preview/, 'release preview: the die goes on up' );
        is_deeply( [ entries_in($real) ], [], 'release preview: no working folder is left' );
    }
    {
        eval { up_manifest( die => 1 ) };
        like( $@, qr/boom in layout install/, 'manifest install: the die goes on up' );
        is_deeply( [ entries_in($real) ], [], 'manifest install: no working folder is left' );
    }
};

subtest 'a hostile temporary directory: only the created folder is removed' => sub {
    local $ENV{TMPDIR} = $real;
    clean_installed();
    my @theirs = map { "$real/$_" } qw(lazysite-theme-1 lazysite-layouts-1 lazysite-layout-install-1);
    for my $t (@theirs) { make_path($t); spew( "$t/marker", "theirs\n" ) }

    my @r = ( up_theme( theme_zip('plain') ), up_layouts( release_zip('alpha') ), up_release( release_zip('beta') ), up_manifest() );
    ok( $_->{ok}, 'the action succeeds' ) or diag explain $_ for @r;
    ok( -f "$_/marker", "$_ is left" ) for @theirs;
    is_deeply( [ entries_in($real) ], [ sort map { s{.*/}{}r } @theirs ], 'and nothing else of ours is left' );
    remove_tree(@theirs);
    clean_installed();
};

done_testing();
