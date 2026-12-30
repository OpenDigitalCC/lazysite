#!/usr/bin/perl
# SM1679: Private::public_parent_dir, safe_mkpath and move_in.
#
# public_parent_dir answers whether the parent folder of a name is a folder of the
# docroot; a `.`, `..` or empty segment answers no, and so does a link that leaves
# the docroot. safe_mkpath makes the store's folder chain one segment at a time and
# refuses a link at any segment, as the installer does (SM268 H5): make_path follows
# a link that is already in the chain. move_in uses it, so a link in the store
# stops a move into it and leaves the content where it was.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use Lazysite::Private qw(private_root public_parent_dir safe_mkpath ensure_private_parent move_in);

my $base = tempdir( CLEANUP => 1 );
my $doc  = "$base/public_html";
my $out  = "$base/elsewhere";
make_path( "$doc/news/deep", $out );
sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub outside_entries {
    my @e = glob("$out/* $out/.[!.]*");
    return scalar @e;
}
my $store = private_root($doc);

subtest 'public_parent_dir' => sub {
    ok( public_parent_dir( $doc, 'news/x.txt' ),      'a folder of the docroot' );
    ok( public_parent_dir( $doc, 'news/deep/x.txt' ), 'two levels down' );
    ok( public_parent_dir( $doc, 'x.txt' ),           'the docroot itself, for a top-level name' );
    ok( !public_parent_dir( $doc, 'nowhere/x.txt' ),  'a folder the docroot lacks' );
    ok( !public_parent_dir( $doc, 'news/../x.txt' ),  'a .. segment' );
    ok( !public_parent_dir( $doc, '../x.txt' ),       'a leading ..' );
    ok( !public_parent_dir( $doc, 'news/./x.txt' ),   'a . segment' );
    ok( !public_parent_dir( $doc, 'news//x.txt' ),    'an empty segment' );
    ok( !public_parent_dir( $doc, 'news/deep/../../../x.txt' ), 'a climb out of the docroot' );
    symlink( $out, "$doc/jump" ) or die $!;
    ok( !public_parent_dir( $doc, 'jump/x.txt' ), 'a link that leaves the docroot' );
};

subtest 'safe_mkpath makes the chain, with the store permissions' => sub {
    my ( $ok, $why ) = safe_mkpath( $doc, "$store/news/deep" );
    ok( $ok && !defined $why, 'made' );
    ok( -d "$store/news/deep", 'the folder is there' );
    is( sprintf( '%04o', ( stat "$store/news" )[2] & 07777 ), '2770', 'with the store mode' );
    ok( ( safe_mkpath( $doc, "$store/news/deep" ) )[0], 'and again, as a no-op' );
    my @r = safe_mkpath( $doc, "$base/elsewhere/x" );
    ok( !$r[0] && $r[1], 'a folder outside the store is refused' );
    ok( !( safe_mkpath( $doc, "$store/a/../b" ) )[0], 'a .. segment is refused' );
};

sub fresh_store { system( 'rm', '-rf', $store, $out ); make_path($out); make_path($store); return }

for my $case (
    [ 'a link at the first segment',  sub { symlink( $out, "$store/news" ) or die $! } ],
    [ 'a link at a middle segment',   sub { make_path("$store/news"); symlink( $out, "$store/news/deep" ) or die $! } ],
    [ 'a dangling link',              sub { symlink( "$out/gone", "$store/news" ) or die $! } ],
    [ 'a link at the last segment',   sub { make_path("$store/news"); symlink( $out, "$store/news/last" ) or die $! } ],
    [ 'a link to another site\'s tree', sub { make_path("$base/other-site-private/news"); symlink( "$base/other-site-private/news", "$store/news" ) or die $! } ],
    [ 'a file where a folder belongs', sub { spit( "$store/news", "in the way\n" ) } ],
    )
{
    my ( $label, $plant ) = @$case;
    subtest $label => sub {
        fresh_store();
        $plant->();
        my $sub = $label =~ /last/ ? "news/last" : "news/deep";
        make_path("$doc/$sub/more");
        my $dir = "$store/$sub/more";
        my ( $ok, $why ) = safe_mkpath( $doc, $dir );
        ok( !$ok, 'safe_mkpath refuses' );
        ok( $why && $why =~ /link|file/, 'and says why' ) or diag( $why // 'undef' );
        is( outside_entries(), 0, 'nothing is made outside the store' );
        ok( !-e "$base/other-site-private/news/deep", 'nor in another site\'s tree' );
        my @e = ensure_private_parent( $doc, "$sub/more/x.txt" );
        ok( !$e[0], 'ensure_private_parent refuses too' );
        is( outside_entries(), 0, 'and makes nothing outside' );

        # move_in: the same walk before the move
        make_path("$doc/$sub/more");
        spit( "$doc/$sub/more/x.txt", "HELD\n" );
        my ( $mok, $mwhy ) = move_in( $doc, "$sub/more/x.txt" );
        ok( !$mok, 'move_in refuses' ) or diag( $mwhy // '' );
        ok( -e "$doc/$sub/more/x.txt", 'and the content stays where it was' );
        is( outside_entries(), 0, 'nothing moved outside the store' );
        system( 'rm', '-rf', "$doc/$sub/more" );
    };
}

done_testing;
