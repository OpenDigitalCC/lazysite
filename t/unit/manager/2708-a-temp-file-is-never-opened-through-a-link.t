#!/usr/bin/perl
# SM1679 (fourth pass): WebDAV opens its temp file O_CREAT|O_EXCL|O_NOFOLLOW. The two other
# writers that stage a file under a predictable name and rename it over the target did
# not: the rule store (`acls.json.tmp.<pid>`) and the manager's save (`<name>.<pid>.tmp`,
# the text save in Common::write_file_checked and the binary save in Files) opened it with a
# plain open, which follows a link planted at that name and writes the bytes behind it. Each
# now removes a stale file of that name and opens it O_EXCL and O_NOFOLLOW, so a planted
# link is removed, never followed. The tests run the writers in this process, whose pid
# is the one in the name.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                qw(repo_root site_tempdir);
use ManagerSession            qw(new_site);
use Lazysite::Auth::Acl       ();
use Lazysite::Manager::Common ();
use Lazysite::Manager::Files  ();

my $root = repo_root();
my $s    = new_site( root => $root, conf => "control_api_enabled: true\n" );
my $d    = $s->docroot;
$Lazysite::Auth::Acl::DOCROOT       = $d;
$Lazysite::Manager::Common::DOCROOT = $d;
$Lazysite::Manager::Files::DOCROOT  = $d;

sub slurp { open my $fh, '<', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $away = site_tempdir();
spit( "$away/victim.txt", "VICTIM\n" );

subtest 'the rule store' => sub {
    my $store = "$d/lazysite/auth/acls.json";
    symlink( "$away/victim.txt", "$store.tmp.$$" ) or die $!;
    ok( Lazysite::Auth::Acl::save_acls( { 'pub/x.txt' => { owner => 'ann' } } ), 'the store is written' );
    is( slurp("$away/victim.txt"), "VICTIM\n", 'the file behind the planted link is unchanged' );
    ok( !-l "$store.tmp.$$" && !-e "$store.tmp.$$", 'the planted name is gone' );
    like( slurp($store) // '', qr/pub\/x\.txt/, 'and the store holds the rule' );
    spit( "$store.tmp.$$", "STALE\n" );
    ok( Lazysite::Auth::Acl::save_acls( { 'pub/y.txt' => { owner => 'ann' } } ), 'a stale temp file does not stop the write' );
    like( slurp($store) // '', qr/pub\/y\.txt/, 'and the store holds the new rule' );
    symlink( "$away/nowhere.txt", "$store.tmp.$$" ) or die $!;
    ok( Lazysite::Auth::Acl::save_acls( { 'pub/z.txt' => { owner => 'ann' } } ), 'a dangling planted link is no obstacle' );
    ok( !-e "$away/nowhere.txt", 'and nothing was created behind it' );
};

subtest 'the manager text save' => sub {
    my $target = "$d/pub/t.txt";
    make_path("$d/pub");
    symlink( "$away/victim.txt", "$target.$$.tmp" ) or die $!;
    my ( $ok, $err ) = Lazysite::Manager::Common::write_file_checked( $target, "NEW TEXT\n" );
    ok( $ok, 'the file is written' ) or diag( $err // '' );
    is( slurp("$away/victim.txt"), "VICTIM\n", 'the file behind the planted link is unchanged' );
    is( slurp($target),            "NEW TEXT\n", 'the target holds the new text' );
    ok( !-l "$target.$$.tmp" && !-e "$target.$$.tmp", 'the planted name is gone' );
    symlink( "$away/nowhere2.txt", "$target.$$.tmp" ) or die $!;
    ( $ok, $err ) = Lazysite::Manager::Common::write_file_checked( $target, "AGAIN\n" );
    ok( $ok && !-e "$away/nowhere2.txt", 'a dangling planted link creates nothing behind it' ) or diag( $err // '' );
};

subtest 'the manager binary save' => sub {
    my $target = "$d/pub/b.bin";
    symlink( "$away/victim.txt", "$target.$$.tmp" ) or die $!;
    my $r = Lazysite::Manager::Files::action_save_binary( 'pub/b.bin', 'ann', "BIN\x00BYTES\n" );
    ok( $r->{ok}, 'the file is saved' ) or diag( join ' ', map { "$_=" . ( $r->{$_} // '' ) } sort keys %$r );
    is( slurp("$away/victim.txt"), "VICTIM\n", 'the file behind the planted link is unchanged' );
    is( slurp($target),            "BIN\x00BYTES\n", 'the target holds the bytes' );
    ok( !-l "$target.$$.tmp" && !-e "$target.$$.tmp", 'the planted name is gone' );
};

done_testing;
