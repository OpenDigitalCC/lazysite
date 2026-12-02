#!/usr/bin/perl
# SM1361 R1 (n959; ruling 362): THE HEALTH CHECK TAKES A NUMERIC OWNER AND GROUP.
#
# A site in the shared container is a uid and a gid with no passwd or group entry, and the
# container passes install.pl `--serving-group GID`, which install.pl hands the check as
# `--group GID`. The check read both as names (getgrnam '20000' is nothing), so every path
# was "owned by the wrong group, expected -1". Digits are a number; a name is a name.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper    qw(repo_manifest_guard);
use PreRenameSite qw(new_site);
use PayloadStage  qw(make_stage make_writable run_install);

my $MF    = repo_manifest_guard();
my $image = make_stage( $MF->path, image => 1, links => [qw(form-handler payment-demo)] );
END { make_writable($image) if $image }

my ( $docroot, undef, $root ) = new_site();
my ( $rc, $out ) = run_install( $image, '--docroot', $docroot, '--cgibin', $image, '--mode', 'provision', '--engine', 'shared' );
is( $rc, 0, 'a site is provisioned on the shared engine' ) or diag $out;

my $gid   = ( split ' ', $( )[0];
my $gname = getgrgid($gid);
my $uid   = $<;

sub check {
    my (@args) = @_;
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    my $cmd = join ' ', map { quotemeta } $^X, "$image/tools/lazysite-check.pl", '--docroot', $docroot, '--cgibin', $image, @args;
    my $o = `$cmd 2>&1`;
    return ( $? >> 8, $o );
}

SKIP: {
    skip 'this user\'s group has no name here, so there is no name to compare with', 5 unless defined $gname;
    my ( $rn, $on ) = check( '--group', $gname );
    my ( $rg, $og ) = check( '--group', $gid );
    is( $rg, $rn, 'the group as a number: the same verdict as its name' );
    is( $og, $on, 'and the same report' );
    unlike( $og, qr/expected -1/, 'no path is held to a group that does not exist' );

    my ( $ro, $oo ) = check( '--owner', $uid, '--group', $gid );
    unlike( $oo, qr/expect-owner=\S*-1/, 'the owner as a number is read as one too' );
    is( $ro, $rn, 'with the same verdict' );
}

my ( $r2, $o2 ) = check( '--group', '59999' );
like( $o2, qr/expected 59999\b/, 'a number nobody has is still a number, and is the group the files are held to' );
isnt( $r2, 0, 'and the files, which are not in it, fail' );

done_testing();
