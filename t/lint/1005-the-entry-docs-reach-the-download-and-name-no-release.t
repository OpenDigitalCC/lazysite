#!/usr/bin/perl
# SM1580: THE ENTRY DOCS SEND A NEWCOMER TO download/, AND NAME NO RELEASE.
#
# A newcomer asked which release to take, and no entry page said: the README, the
# platforms page and the Docker guide never named download/, the one folder that
# holds the current stable release. And a number written into any of them is
# stale at the next cut, because tools/release.sh rewrites the old version in
# download/README.md only (its sed after the stable copy), never in another doc.
#
# So this proves two things about the three pages a newcomer starts from:
#   1. each names download/ (the stable release lives there);
#   2. none carries a release number that goes stale: not one of the numbers the
#      tree is at now (VERSION, NEXT_VERSION, the newest stable row of the gate
#      log, the files in download/), and not a versioned file or image name
#      (lazysite-N.N.N..., lazysite:N.N.N) that a reader would copy and run.
# A placeholder (X.Y.Z) is how the pages spell a version, and is not a number.
# A past release named as history ("the 0.16.1 recipe") never goes stale and is
# not flagged.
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

my @PAGES = qw(README.md docs/PLATFORMS.md installers/docker/README.md);

# --- the numbers the tree is at now ------------------------------------------
my %current;
for my $f (qw(VERSION NEXT_VERSION)) {
    my $v = slurp("$root/$f");
    $current{$1} = $f if defined $v && $v =~ /(\d+\.\d+\.\d+)/;
}
my $gate = slurp("$root/docs/releases/GATE-LOG.md");
if ( defined $gate ) {
    while ( $gate =~ /^\|\s*(\d+\.\d+\.\d+)\s*\|\s*stable\s*\|/mg ) {
        $current{$1} ||= 'a stable row of the gate log';
    }
}
if ( opendir my $dh, "$root/download" ) {
    for my $f ( readdir $dh ) {
        $current{$1} ||= "download/$f" if $f =~ /(\d+\.\d+\.\d+)/;
    }
    closedir $dh;
}
cmp_ok( scalar keys %current, '>=', 3,
    'the numbers the tree is at were found (VERSION, NEXT_VERSION, the stable rows, download/)' );

for my $rel (@PAGES) {
    my $text = slurp("$root/$rel");
    ok( defined $text, "$rel is there" ) or next;

    like( $text, qr{\bdownload/}, "$rel names download/, where the stable release is" );

    my @stale = grep { $text =~ /(?<![\d.])\Q$_\E(?![\d.])/ } sort keys %current;
    is_deeply( \@stale, [], "$rel names none of the release numbers the tree is at" )
        or diag( "A number here is stale at the next cut: " . join( ', ', @stale ) );

    my @named = $text =~ /\b(lazysite[-:_]\d+\.\d+\.\d+\S*)/g;
    is_deeply( \@named, [], "$rel gives no versioned file or image name to copy" )
        or diag('Spell it lazysite-X.Y.Z.tar.gz and send the reader to download/.');
}

done_testing();
