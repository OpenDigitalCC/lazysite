#!/usr/bin/perl
# Ruling 311: THE LAUNCHER DROPS TO THE SITE USER, KEEPS ITS PRIMARY GROUP, AND ADDS THE
# POOL CONF'S GROUP (the socket's group, www-data on Hestia) AS ONE SUPPLEMENTARY GROUP.
#
# The drop used to set `$) = "$gid $gid"`: the supplementary groups collapsed to the primary
# group, so a pool running as the site user could not open a store file the web server's
# wrapper (www-data) had written, 0660 www-data:www-data. The group set is now the primary
# group and the socket's group and nothing else, no initgroups, and the launcher verifies it
# after the drop.
#
# The drop itself needs root, which a test never has, so the two decisions it makes are
# tested as the launcher states them: the list assigned to $) and the check of what $) then
# reads. Their text is taken from the launcher, so a launcher without them fails here, and
# a source check holds that the drop uses them and calls no initgroups.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $launcher = repo_root() . '/tools/lazysite-pool.pl';
open my $fh, '<', $launcher or TestHelper::cannot_run("cannot read $launcher: $!");
my $src = do { local $/; <$fh> };
close $fh;

my ( $list_sub, $ok_sub ) = ( $src =~ /^(sub drop_group_list \{.*?^\})/ms, $src =~ /^(sub group_set_ok \{.*?^\})/ms );
ok( $list_sub && $ok_sub, 'the launcher states the group list and its check as two subs' )
    or TestHelper::cannot_run('no drop_group_list / group_set_ok in the launcher (the drop still collapses the groups)');
eval "package LauncherUnderTest; $list_sub\n$ok_sub\n1" or TestHelper::cannot_run("the subs do not compile: $@");

is( LauncherUnderTest::drop_group_list( 1001, 33 ), '1001 1001 33', 'the effective gid, the primary group, the socket group' );
is( LauncherUnderTest::drop_group_list( 33, 33 ),   '33 33',        'the same group twice is kept once' );

ok( LauncherUnderTest::group_set_ok( 1001, 33, '1001 1001 33' ), 'the set the drop assigns is accepted' );
ok( LauncherUnderTest::group_set_ok( 1001, 33, '1001 33 1001' ), 'in any order of the supplementary groups' );
ok( LauncherUnderTest::group_set_ok( 33, 33, '33 33' ),          'a primary group that is the socket group' );
ok( !LauncherUnderTest::group_set_ok( 1001, 33, '1001 1001' ),   'the socket group missing is refused (the old collapsed set)' );
ok( !LauncherUnderTest::group_set_ok( 1001, 33, '1001 1001 33 100' ), 'a further group is refused' );
ok( !LauncherUnderTest::group_set_ok( 1001, 33, '0 0 1001 33' ), 'a root group is refused' );
ok( !LauncherUnderTest::group_set_ok( 1001, 33, '33 1001 33' ), 'the wrong effective gid is refused' );

# n959 (ruling 362): the group kept is $drop_group - the socket's group, unless
# KEEP_SOCKET_GROUP=0 (the shared container) keeps the primary group alone.
like( $src, qr/^my \$drop_group = \$keep_socket_group \? \$sock_gid : \$gid;/m, 'the group kept is the socket\'s, by default' );
like( $src, qr/\$\) = drop_group_list\( \$gid, \$drop_group \);/, 'the drop assigns that list' );
like( $src, qr/group_set_ok\( \$gid, \$drop_group, "\$\)" \)/, 'and checks the result after the drop' );
unlike( $src, qr/initgroups\s*\(|POSIX::setgroups/, 'no initgroups: the site user\'s other groups are not carried over' );
unlike( $src, qr/\$\) = "\$gid \$gid";/, 'the old collapsed assignment is gone' );

done_testing();
