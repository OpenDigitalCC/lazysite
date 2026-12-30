#!/usr/bin/perl
# SM1679: one check, used by every verb for every name it is about to create or
# write, in BOTH trees: a link AT the name - dangling or not - is refused with the
# fixed 403 and nothing is written. `-e` is false for a dangling link, so COPY
# skipped its removal of the old destination and File::Copy opened THROUGH the link
# (201, the file written outside); MKCOL answered 500; a collection COPY died in
# copy_tree with no status.
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper        qw(repo_root run_dav);
use ManagerSession    qw(new_site);
use Lazysite::Private ();

my $root = repo_root();
my $T    = JSON::PP::true;
my @ALL  = qw(ui manage_content webdav api mcp);
sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $s    = new_site( root => $root, conf => "control_api_enabled: true\nwebdav_enabled: true\n" );
my $d    = $s->docroot;
my $priv = Lazysite::Private::private_root($d);
my $out  = "$d/../outside-$$-" . int( rand 1e6 );
make_path($out);
$s->add_user('dav');
$s->grant( 'dav', 'pubs', [qw(ui webdav manage_content api)], \@ALL );
my $auth = 'Basic ' . encode_base64( 'dav:pw123456789-long-enough', '' );
sub dav { my ( $m, $p, %o ) = @_; return run_dav( $d, $m, $p, HTTP_AUTHORIZATION => $auth, %o ) }
sub outside_count { my @f = split /\n/, `find '$out' -mindepth 1 2>/dev/null`; return scalar @f }
my $LOCKBODY = '<?xml version="1.0"?><D:lockinfo xmlns:D="DAV:"><D:lockscope><D:exclusive/></D:lockscope><D:locktype><D:write/></D:locktype></D:lockinfo>';

make_path("$d/news/sub2/inner");
spit( "$d/news/src.txt",        "SOURCE\n" );
spit( "$d/news/colsrc/a.txt",   "A\n" );
spit( "$d/news/real-target.txt", "T\n" );
spit( "$out/existing.txt",      "OUTSIDE-ORIGINAL\n" );

# --- links in the docroot -----------------------------------------------------------
symlink( "$out/gone",         "$d/news/dang.txt" )    or die $!;
symlink( "$out/gonedir",      "$d/news/dangdir" )     or die $!;
symlink( "$out/existing.txt", "$d/news/outlink.txt" ) or die $!;
symlink( "$d/news/real-target.txt", "$d/news/inlink.txt" ) or die $!;

subtest 'a link at the name in the docroot' => sub {
    for my $name (qw(dang.txt outlink.txt inlink.txt)) {
        for my $c (
            [ 'PUT',  "/news/$name",           { body => "WRITTEN\n" } ],
            [ 'COPY', '/news/src.txt',         { HTTP_DESTINATION => "http://h/dav/news/$name" } ],
            [ 'MOVE', '/news/src.txt',         { HTTP_DESTINATION => "http://h/dav/news/$name" } ],
            )
        {
            my ( $m, $p, $o ) = @$c;
            my $r = dav( $m, $p, %$o );
            is( $r->{code}, 403, "$m onto $name is refused with the fixed answer" ) or diag( $r->{raw} . $r->{stderr} );
        }
    }
    is( dav( 'LOCK', '/news/dang.txt', body => $LOCKBODY )->{code}, 403, 'a LOCK that would create the name is refused' );
    is( outside_count(), 1, 'nothing was made outside (only the file that was there)' );
    is( do { open my $f, '<', "$out/existing.txt"; local $/; <$f> }, "OUTSIDE-ORIGINAL\n", 'and the outside file is unchanged' );
    ok( -e "$d/news/src.txt", 'the source of a copy or move is still there' );
    ok( -l "$d/news/dang.txt" && -l "$d/news/inlink.txt", 'and the links are as they were' );
    is( do { open my $f, '<', "$d/news/real-target.txt"; local $/; <$f> }, "T\n", 'the link target in the docroot is unchanged' );
};

subtest 'MKCOL and a collection COPY onto a dangling link' => sub {
    my $m = dav( 'MKCOL', '/news/dangdir' );
    is( $m->{code}, 403, 'MKCOL is refused (it answered 500)' ) or diag( $m->{raw} );
    my $c = dav( 'COPY', '/news/colsrc', HTTP_DESTINATION => 'http://h/dav/news/dangdir' );
    is( $c->{code}, 403, 'a collection COPY is refused (it died with no status)' ) or diag( $c->{raw} . $c->{stderr} );
    my $v = dav( 'MOVE', '/news/colsrc', HTTP_DESTINATION => 'http://h/dav/news/dangdir' );
    is( $v->{code}, 403, 'a collection MOVE is refused' ) or diag( $v->{raw} . $v->{stderr} );
    is( outside_count(), 1, 'nothing was made outside' );
    ok( -d "$d/news/colsrc", 'the source collection is still there' );
};

# --- links in the store -------------------------------------------------------------
subtest 'a link at the name in the private store' => sub {
    for my $p (qw(news/sub2/inner/f.txt news/sub2/inner/dd)) {
        my $r = $s->call( 'dav', 'acl-set', groups => 1, query => "action=acl-set&path=$p",
            body => { draft => $T, read => 'dav', write => 'dav' } );
        ok( $r->{ok}, "a draft rule on $p" ) or diag( explain $r );
    }
    make_path("$priv/news/sub2/inner");
    symlink( "$out/gone",    "$priv/news/sub2/inner/f.txt" ) or die $!;
    symlink( "$out/gonedir", "$priv/news/sub2/inner/dd" )    or die $!;
    for my $c (
        [ 'PUT',  '/news/sub2/inner/f.txt', { body => "WRITTEN\n" } ],
        [ 'LOCK', '/news/sub2/inner/f.txt', { body => $LOCKBODY } ],
        [ 'COPY', '/news/src.txt',          { HTTP_DESTINATION => 'http://h/dav/news/sub2/inner/f.txt' } ],
        [ 'MOVE', '/news/src.txt',          { HTTP_DESTINATION => 'http://h/dav/news/sub2/inner/f.txt' } ],
        [ 'MKCOL', '/news/sub2/inner/dd',   {} ],
        [ 'COPY', '/news/colsrc',           { HTTP_DESTINATION => 'http://h/dav/news/sub2/inner/dd' } ],
        )
    {
        my ( $m, $p, $o ) = @$c;
        my $r = dav( $m, $p, %$o );
        is( $r->{code}, 403, "$m $p" . ( $o->{HTTP_DESTINATION} ? " -> $o->{HTTP_DESTINATION}" : '' ) . ' is refused' )
            or diag( $r->{raw} . $r->{stderr} );
    }
    is( outside_count(), 1, 'nothing was made outside the store' );
    ok( !-e "$d/news/sub2/inner/f.txt", 'and nothing was written public' );
};

done_testing;
