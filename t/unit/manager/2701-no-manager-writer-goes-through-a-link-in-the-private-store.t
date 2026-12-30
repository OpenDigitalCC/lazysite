#!/usr/bin/perl
# SM1679: the walk that follows no link is the only way code makes or writes a path in
# the private store. The manager's save, mkdir, copy and move made the store's
# folders with make_path after checking only the docroot's anchor, so a store folder
# that was a link to another directory took the file (answer ok, written outside);
# `acl-set` on a folder held in both trees reached Private::_merge_in, which made
# folders through the link. A link standing at the destination NAME of a copy was
# written through as well.
use strict;
use warnings;
use Test::More;
use File::Path    qw(make_path);
use JSON::PP      ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper        qw(repo_root);
use ManagerSession    qw(new_site);
use Lazysite::Private ();

my $root = repo_root();
my $T    = JSON::PP::true;
my @ALL  = qw(ui manage_content webdav api mcp);
sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $s    = new_site( root => $root, conf => "control_api_enabled: true\n" );
my $d    = $s->docroot;
my $priv = Lazysite::Private::private_root($d);
my $out  = "$d/../outside-$$-" . int( rand 1e6 );
make_path("$out/ex");
$s->add_user('ann');
$s->grant( 'ann', 'authors', [qw(ui manage_content api)], \@ALL );
sub outside_count { my @f = split /\n/, `find '$out' -mindepth 3 2>/dev/null`; return scalar @f }
sub rule {
    my ($p) = @_;
    my $r = $s->call( 'ann', 'acl-set', groups => 1, query => "action=acl-set&path=$p",
        body => { draft => $T, read => 'ann', write => 'ann' } );
    ok( $r->{ok}, "a draft rule on $p" ) or diag( explain $r );
}
sub call { my ( $act, $q, $body ) = @_; return $s->call( 'ann', $act, groups => 1, query => "action=$act&$q", body => $body ) }

make_path("$d/q/sub/dd");
spit( "$d/q/src.txt",  "SRC\n" );
spit( "$d/q/src2.txt", "SRC2\n" );
rule($_) for qw(q/sub/dd/new.txt q/sub/dd/newdir q/sub/dd/c.txt q/sub/dd/m.txt q/sub/dd/n.bin);

# store/q/sub is a link to an outside directory that already holds `dd`
make_path("$priv/q");
make_path("$out/ex/dd");
symlink( "$out/ex", "$priv/q/sub" ) or die $!;

subtest 'save, mkdir, copy and move through a store folder that is a link' => sub {
    my $r = call( 'save', 'path=q/sub/dd/new.txt', { content => "STAGED\n" } );
    ok( !$r->{ok}, 'save is refused' ) or diag( explain $r );
    $r = call( 'mkdir', 'path=q/sub/dd/newdir', {} );
    ok( !$r->{ok}, 'mkdir is refused' ) or diag( explain $r );
    $r = call( 'copy', 'path=q/src.txt&to=q/sub/dd/c.txt', {} );
    ok( !$r->{ok}, 'copy is refused' ) or diag( explain $r );
    $r = call( 'move', 'path=q/src2.txt&to=q/sub/dd/m.txt', {} );
    ok( !$r->{ok}, 'move is refused' ) or diag( explain $r );
    is( outside_count(), 0, 'nothing was made or written outside the store' ) or diag(`find '$out'`);
    ok( -e "$d/q/src.txt" && -e "$d/q/src2.txt", 'the sources of the copy and the move are still there' );
    ok( !-e "$d/q/sub/dd/new.txt" && !-e "$d/q/sub/dd/c.txt" && !-e "$d/q/sub/dd/m.txt", 'and nothing was written public' );
};

subtest 'a link at the name of a copy, in either tree' => sub {
    system( 'rm', '-f', "$priv/q/sub" );
    make_path("$priv/q/sub/dd");
    symlink( "$out/gone", "$priv/q/sub/dd/c.txt" ) or die $!;
    my $r = call( 'copy', 'path=q/src.txt&to=q/sub/dd/c.txt', {} );
    ok( !$r->{ok}, 'a copy onto a dangling link in the store is refused' ) or diag( explain $r );
    symlink( "$out/gone2", "$d/q/pubdang.txt" ) or die $!;
    $r = call( 'copy', 'path=q/src.txt&to=q/pubdang.txt', {} );
    ok( !$r->{ok}, 'and onto one in the docroot' ) or diag( explain $r );
    ok( !-e "$out/gone" && !-e "$out/gone2", 'nothing was written through either' );
};

subtest 'acl-set on a folder held in both trees (_merge_in) follows no link' => sub {
    make_path("$d/m/sub");
    spit( "$d/m/sub/x.txt", "HELD\n" );
    make_path("$out/ex2");
    symlink( "$out/ex2", "$priv/m" ) or die $!;    # the whole folder in the store is a link
    my $r = $s->call( 'ann', 'acl-set', groups => 1, query => 'action=acl-set&path=m/',
        body => { draft => $T, read => 'ann', write => 'ann' } );
    ok( !$r->{ok} || $r->{content_move_failed} || $r->{kind}, 'the move is reported as not done' ) or diag( explain $r );
    ok( !-e "$out/ex2/sub" && !-e "$out/ex2/x.txt", "nothing was made in the directory the link leads to" );
    ok( -e "$d/m/sub/x.txt", 'it is still where it was' );
};

subtest '_merge_in makes no folder through a link below the folder' => sub {
    make_path("$d/m2/sub/deeper");
    spit( "$d/m2/sub/deeper/x.txt", "HELD\n" );
    make_path( "$priv/m2", "$out/ex3" );
    symlink( "$out/ex3", "$priv/m2/sub" ) or die $!;
    $s->call( 'ann', 'acl-set', groups => 1, query => 'action=acl-set&path=m2/',
        body => { draft => $T, read => 'ann', write => 'ann' } );
    ok( !-e "$out/ex3/deeper", 'no folder was made in the directory the link leads to' ) or diag(`find '$out/ex3'`);
    ok( -e "$d/m2/sub/deeper/x.txt", 'and the file is still where it was' );
};

done_testing;
