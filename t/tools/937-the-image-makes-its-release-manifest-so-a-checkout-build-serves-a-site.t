#!/usr/bin/perl
# SM1547: AN IMAGE BUILT FROM A CHECKOUT SERVES A SITE, BECAUSE THE IMAGE MAKES ITS OWN RELEASE MANIFEST.
#
# The smoke (tools/docker-smoke.sh) builds the image from a checkout, and a checkout has no
# release-manifest.json (it is gitignored: a release tarball carries it). install.pl then makes
# one from the tree at the site's first start, and tools/build-manifest.pl refuses a tree with an
# unclassified file: the Dockerfile adds three after the COPY (SHARED-ENGINE and the two endpoint
# links). install.pl died, the supervisor refused the site ("install.pl provision failed"), and the
# site's block answered 503 for the whole smoke while /lazysite-health answered 204.
#
# Docker is never run here. The test makes the image's tree the way the Dockerfile does and runs
# the Dockerfile's own manifest command and the install the supervisor runs, with fakes for
# nothing but the paths:
#
#   - the control: the tree with the three files and no manifest, the install the supervisor runs:
#     it is refused, naming the three (this is the fault, reproduced);
#   - the Dockerfile's manifest step, run on the tree as COPY leaves it, makes the manifest;
#   - then the three files are added and the same install runs: it is not refused for want of a
#     manifest and it lays the site;
#   - the step comes before the three are added, and only when the tree has no manifest of its own.
#
# Sabotage: delete the manifest RUN from the Dockerfile and the second install is refused again.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $root = repo_root();
my $t    = site_tempdir() =~ s{/site/public_html\z}{}r;

sub slurp {
    open my $f, '<', $_[0] or return '';
    local $/;
    my $x = <$f>;
    close $f;
    return $x;
}

my $docker = slurp("$root/installers/docker/Dockerfile");

# ---- the Dockerfile ------------------------------------------------------------------
my ($step) = $docker =~ m{^RUN (if \[ ! -f /usr/share/lazysite/release-manifest\.json \]; then(?: \\\n)?.*?\bfi)$}ms;
ok( defined $step, 'the Dockerfile has a RUN that makes release-manifest.json when the tree has none' );
like( $step // '', qr{tools/build-manifest\.pl --staged /usr/share/lazysite --out /usr/share/lazysite/release-manifest\.json},
    'it is made by the builder, from the tree, into the engine root' );
my $at_copy     = index( $docker, "\nCOPY . /usr/share/lazysite\n" );
my $at_manifest = index( $docker, 'RUN if [ ! -f /usr/share/lazysite/release-manifest.json ]' );
my $at_marker   = index( $docker, 'SHARED-ENGINE' );
my $at_marker_run = index( $docker, 'RUN printf' );
cmp_ok( $at_copy,     '>=', 0,           'the release is copied' );
cmp_ok( $at_manifest, '>',  $at_copy,    'the manifest is made after it is copied' );
cmp_ok( $at_manifest, '<',  $at_marker_run, 'and before the marker and the links are added, which the builder would refuse' );
cmp_ok( $at_marker,   '>',  -1,          'the marker is still written' );

# ---- the image's tree ----------------------------------------------------------------
my $img = "$t/img";
make_path($img);
my $rc = system( 'tar', '-C', $root, '--exclude=./.git', '--exclude=./tmp', '--exclude=./release-manifest.json',
    '--exclude=./download', '--exclude=./cover_db*', '-cf', "$t/tree.tar", '.' );
is( $rc, 0, 'the checkout is copied, as COPY leaves it: no manifest' );
$rc = system( 'tar', '-C', $img, '-xf', "$t/tree.tar" );
is( $rc, 0, 'and unpacked as the image tree' );
ok( !-e "$img/release-manifest.json", 'the tree has no release-manifest.json' );

my ($links) = slurp("$root/install.pl") =~ m{^sub endpoint_links \{ return qw\(([^)]+)\) \}$}m;
my @links = split ' ', $links // '';
ok( scalar @links, 'install.pl names the endpoint links the image makes' );

sub add_the_three {
    open my $m, '>', "$img/SHARED-ENGINE" or die "marker: $!";
    print {$m} "this engine is shared and read-only (SM1361)\n";
    close $m;
    symlink( "extensions/$_.pl", "$img/$_.pl" ) or die "link $_: $!" for @links;
    return;
}

# The install the supervisor runs for a new site (entrypoint.sh, install_site), as the test's user.
my $n = 0;

sub install_site {
    my $dr = "$t/dr" . ++$n;
    make_path("$dr/html");
    my $r = run_child(
        [ $^X, "$img/install.pl", '--docroot', "$dr/html", '--cgibin', $img, '--mode', 'provision', '--engine', 'shared',
            '--domain', 'smoke.example.test' ],
        stderr => 'merge'
    );
    return ( $r->{status} >> 8, $r->{out}, $dr );
}

# ---- the control: what the smoke met -------------------------------------------------
add_the_three();
my ( $crc, $cout ) = install_site();
isnt( $crc, 0, 'control: with the three files and no manifest the install fails' );
isnt( $crc, 4, 'control: and it is not a health check naming a failure (exit 4): it did not run' );
like( $cout, qr/REFUSING - 3 unclassified file\(s\)/, 'control: because the manifest cannot be made from a tree with the three files' );
like( $cout, qr/SHARED-ENGINE/, 'control: naming the marker' );

# ---- the Dockerfile's step, then the same install ------------------------------------
unlink "$img/SHARED-ENGINE", map {"$img/$_.pl"} @links;
( my $cmd = $step ) =~ s{ \\\n}{ }g;
$cmd =~ s{/usr/share/lazysite}{$img}g;
my $built = run_child( [ '/bin/sh', '-c', $cmd ], stderr => 'merge' );
is( $built->{status}, 0, "the Dockerfile's manifest step runs on the tree as COPY leaves it" ) or diag $built->{out};
ok( -s "$img/release-manifest.json", 'and leaves release-manifest.json in the engine root' );
my $again = run_child( [ '/bin/sh', '-c', $cmd ], stderr => 'merge' );
my $size  = -s "$img/release-manifest.json";
is( $again->{status}, 0, 'a tree that has one is left alone: the step is a no-op' );
is( -s "$img/release-manifest.json", $size, 'and the manifest is not rewritten' );

add_the_three();
my ( $irc, $iout, $dr ) = install_site();
unlike( $iout, qr/unclassified|release-manifest\.json not found/, 'the install is not refused for want of a manifest' );
ok( $irc == 0 || $irc == 4, "the install ran to its health check (exit $irc: 0, or 4 where this user is not the serving group)" ) or diag $iout;
ok( -f "$dr/html/lazysite/.install-state.json",
    'and the site is laid' );

done_testing;
