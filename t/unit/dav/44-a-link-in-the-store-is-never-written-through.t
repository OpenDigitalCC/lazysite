#!/usr/bin/perl
# SM1679: the folders a held-back write needs in the private store are made one
# segment at a time, and a link in the chain is refused. make_path followed a link
# that was already there, so a store holding `news` as a link to another directory
# made folders in that directory and the PUT wrote the file into it; a dangling link
# answered 500. Each way a link can sit in the chain, for each verb that can create
# something under a rule that holds the path back: the answer is a fixed refusal
# (403), and nothing is made or written outside the store.
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path remove_tree);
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

my @placements = (
    [ 'a link at the first segment', sub { my ( $st, $o, $other ) = @_; symlink( $o, "$st/news" ) or die $! } ],
    [ 'a link at a middle segment',  sub { my ( $st, $o, $other ) = @_; make_path("$st/news"); symlink( $o, "$st/news/sub2" ) or die $! } ],
    [ 'a dangling link',             sub { my ( $st, $o, $other ) = @_; symlink( "$o/gone", "$st/news" ) or die $! } ],
    [ 'a link at the last segment',  sub { my ( $st, $o, $other ) = @_; make_path("$st/news/sub2"); symlink( $o, "$st/news/sub2/inner" ) or die $! } ],
    [ 'a link into another site\'s tree', sub { my ( $st, $o, $other ) = @_; make_path("$other/news"); symlink( "$other/news", "$st/news" ) or die $! } ],
);

for my $pl (@placements) {
    my ( $label, $plant ) = @$pl;
    subtest $label => sub {
        my $s    = new_site( root => $root, conf => "control_api_enabled: true\nwebdav_enabled: true\n" );
        my $d    = $s->docroot;
        my $priv = Lazysite::Private::private_root($d);
        my $out  = "$d/../outside-$$-" . int( rand 1e6 );
        my $other = "$d/../othersite-$$-" . int( rand 1e6 );
        make_path( $out, $other );
        $s->add_user('dav');
        $s->grant( 'dav', 'pubs', [qw(ui webdav manage_content api)], \@ALL );
        make_path("$d/news/sub2/inner");
        spit( "$d/news/src.txt", "SOURCE\n" );
        for my $p (qw(news/sub2/inner/f.txt news/sub2/inner/dir)) {
            my $r = $s->call( 'dav', 'acl-set', groups => 1, query => "action=acl-set&path=$p",
                body => { draft => $T, read => 'dav', write => 'dav' } );
            ok( $r->{ok}, "a draft rule on $p" ) or diag( explain $r );
        }
        make_path($priv) unless -d $priv;
        $plant->( $priv, $out, $other );
        my $auth = 'Basic ' . encode_base64( 'dav:pw123456789-long-enough', '' );
        my $dav = sub { my ( $m, $p, %o ) = @_; run_dav( $d, $m, $p, HTTP_AUTHORIZATION => $auth, %o ) };
        my $tree = sub { my @f = split /\n/, `find '$_[0]' -mindepth 1 2>/dev/null`; scalar @f };

        for my $c (
            [ 'PUT',   '/news/sub2/inner/f.txt',   { body => "WRITTEN\n" } ],
            [ 'MKCOL', '/news/sub2/inner/dir',     {} ],
            [ 'LOCK',  '/news/sub2/inner/f.txt',   { body => '<?xml version="1.0"?><D:lockinfo xmlns:D="DAV:"><D:lockscope><D:exclusive/></D:lockscope><D:locktype><D:write/></D:locktype></D:lockinfo>' } ],
            [ 'COPY',  '/news/src.txt',            { HTTP_DESTINATION => 'http://h/dav/news/sub2/inner/f.txt' } ],
            [ 'MOVE',  '/news/src.txt',            { HTTP_DESTINATION => 'http://h/dav/news/sub2/inner/f.txt' } ],
            )
        {
            my ( $m, $p, $o ) = @$c;
            my $r = $dav->( $m, $p, %$o );
            is( $r->{code}, 403, "$m is refused with the fixed answer, not 500 and not 2xx" ) or diag( $r->{raw} . $r->{stderr} );
            is( $tree->($out), 0, "$m: nothing was made in the directory the link leads to" ) or diag( `find '$out'` );
            ok( !-e "$d/news/sub2/inner/f.txt" && !-e "$d/news/sub2/inner/dir", "$m: and nothing was written public" );
            ok( -e "$d/news/src.txt", "$m: the source of a copy or move is still there" );
        }
        is( $tree->("$other/news"), $label =~ /another site/ ? 0 : 0, 'the other site\'s tree is untouched' );
    };
}

done_testing;
