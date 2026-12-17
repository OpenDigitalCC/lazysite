#!/usr/bin/perl
# SM1580: THE PLATFORMS PAGE NAMES ONLY WHAT THE TREE SHIPS, AND SAYS WHAT IT
# DOES NOT SUPPORT.
#
# docs/PLATFORMS.md is where a newcomer learns which hosts lazysite runs on. A
# page that promises a platform nothing in the tree backs sends them to the dead
# end this page exists to prevent. This cannot prove a platform works, and says
# nothing it cannot prove:
#   - each way of running it has its artefact, and every path the page names
#     exists;
#   - the container image the page names is the FROM line of the Dockerfile;
#   - every package the page names is in debian/control, and the debs are all
#     Architecture: all, as it says;
#   - the page says running directly on macOS or Windows is not supported, and
#     that Ubuntu and Docker Desktop "should work, and the project does not test
#     it" - deleting either sentence fails here;
#   - the pages that link to it do, so it is one click from the README, the
#     install guide and the implementor guide.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();

sub slurp {
    my ($p) = @_;
    open my $fh, '<', $p or return undef;
    local $/;
    return <$fh>;
}

my $page = slurp("$root/docs/PLATFORMS.md");
ok( defined $page, 'docs/PLATFORMS.md is there' ) or do { done_testing(); exit };
( my $flat = $page ) =~ s/\s+/ /g;

# --- every path it names exists -----------------------------------------------
my %path;
$path{$1}++ while $page =~ m{\b((?:debian|installers|docs|starter|tools|download)/[\w./-]*[\w/])}g;
cmp_ok( scalar keys %path, '>=', 8, 'the page names paths in the tree' );
my @gone = grep { !-e "$root/$_" } sort keys %path;
is_deeply( \@gone, [], 'every path the page names exists' )
    or diag( 'Named and absent: ' . join( ', ', @gone ) );

# --- each way of running has its artefact and its guide -----------------------
my %WAY = (
    'the debs' => [ 'debian/control', 'download/README.md' ],
    'the tarball' => [ 'starter/lazysite/templates/docs/install.md', 'tools/lazysite-cli.pl' ],
    'HestiaCP' => [ 'installers/hestia/INSTALL-RUNBOOK.md', 'installers/hestia/lazysite-hestia-deploy.sh' ],
    'Docker' => [ 'installers/docker/Dockerfile', 'installers/docker/README.md' ],
);
for my $way ( sort keys %WAY ) {
    for my $f ( @{ $WAY{$way} } ) {
        ok( -e "$root/$f", "$way: $f exists" );
    }
}
for my $guide ( 'download/README.md', 'starter/lazysite/templates/docs/install.md',
    'installers/hestia/INSTALL-RUNBOOK.md', 'installers/docker/README.md' )
{
    ok( index( $page, $guide ) >= 0, "the page points to $guide" );
}

# --- the container image is the Dockerfile's ----------------------------------
my $df = slurp("$root/installers/docker/Dockerfile");
my ($from) = $df =~ /^FROM\s+(\S+)/m;
ok( defined $from, 'the Dockerfile has a FROM line' ) or do { done_testing(); exit };
like( $page, qr/`\Q$from\E`/, "the page names the image the Dockerfile builds on ($from)" );
my @images = $page =~ /`(debian:[^`]+)`/g;
is_deeply( [ grep { $_ ne $from } @images ], [], 'and no other image' );
like( $df, qr/what the \.debs target/, 'the Dockerfile still says the image is the release the debs target' );
like( $flat, qr/names as the release the debs target/, 'the page cites that' );

# --- the packages it names, and their architecture ----------------------------
my $control = slurp("$root/debian/control");
my %pkg;
$pkg{$1} = 1 while $control =~ /^Package:\s*(\S+)/mg;
my @named = grep { !/\.(?:md|pl|sh|yaml)\z/ } $page =~ /`((?:lazysite|lib)[a-z0-9-]*)`/g;
cmp_ok( scalar @named, '>=', 4, 'the page names packages' );
my @unknown;
for my $n (@named) {
    next if $pkg{$n};
    next if $control =~ /^\s*\Q$n\E[\s,]*$/m;    # a Depends line of lazysite-common
    push @unknown, $n;
}
is_deeply( \@unknown, [], 'every package the page names is one debian/control has or depends on' )
    or diag( 'Not in debian/control: ' . join( ', ', @unknown ) );
my @arch = $control =~ /^Architecture:\s*(\S+)/mg;
is_deeply( [ grep { $_ ne 'all' } @arch ], [], 'every deb is Architecture: all, as the page says' );
like( $flat, qr/`Architecture: all`/, 'the page says so' );

# --- what is run, what should work, what is not supported ---------------------
my $dev = slurp("$root/docs/development.md");
like( $dev, qr/^### The docker smoke/m, 'docs/development.md has the docker smoke the page cites' );
like( $dev, qr/rootless Docker/, 'and it runs on rootless Docker' );
like( $flat, qr/The project's Docker smoke builds the image/, 'the page says what the smoke does' );

like( $flat, qr/Running the engine directly on macOS or Windows is not supported/,
    'the page says running directly on macOS or Windows is not supported' );
like( $flat, qr/try lazysite on a Mac or on Windows, run it in Docker/, 'and sends a Mac to Docker' );

my ($should) = $page =~ /^## (Should work, and the project does not test it)\n(.*?)(?=^## )/ms;
ok( defined $should, 'the page has the section for what should work and is not tested' );
my ($body) = $page =~ /^## Should work, and the project does not test it\n(.*?)(?=^## )/ms;
( my $b = $body // '' ) =~ s/\s+/ /g;
like( $b, qr/\*\*Ubuntu\.\*\*.*?should work, and the project does not test it/, 'Ubuntu is named there' );
like( $b, qr/\*\*Docker Desktop on macOS or Windows\.\*\*.*?should work, and the project does not test it/,
    'Docker Desktop is named there' );
unlike( $flat, qr/\b(?:Ubuntu|Docker Desktop)\b[^.]*\bis supported\b/i, 'neither is called supported' );

my $hestia = slurp("$root/installers/hestia/INSTALL-RUNBOOK.md");
unlike( $hestia, qr/HestiaCP\s+v?\d+\.\d+/, 'the runbook names no HestiaCP version, so the page names none' );
unlike( $flat, qr/Hestia(?:CP)?\s+v?\d/, 'the page names none' );

# --- the pages that link to it ------------------------------------------------
like( slurp("$root/README.md"), qr{docs/PLATFORMS\.md}, 'README.md links to it' );
like( slurp("$root/docs/IMPLEMENTOR.md"), qr{PLATFORMS\.md}, 'docs/IMPLEMENTOR.md links to it' );
like( slurp("$root/starter/lazysite/templates/docs/install.md"), qr{docs/PLATFORMS\.md},
    'the install guide links to it' );
like( slurp("$root/download/README.md"), qr{docs/PLATFORMS\.md}, 'download/README.md links to it' );

done_testing();
