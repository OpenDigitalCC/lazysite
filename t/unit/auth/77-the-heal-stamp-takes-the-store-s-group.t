#!/usr/bin/perl
# SM1518: the heal stamp (auth/groups-healed) takes the auth directory's group, as every
# store write does (Util::secure_write_perms), not the group of whoever wrote it.
#
# On a pooled Hestia site the pool runs as www-data and wrote the stamp 0660
# www-data:www-data; the site user could not read it, and lazysite check said so. The
# directory here is given a group the test user holds that is NOT its primary group and
# is not setgid, so the old bare chmod leaves the primary group and this test fails.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use Lazysite::Auth::Verify ();

my $primary = $) + 0;
my ($other) = grep { $_ != $primary } split ' ', $);
plan skip_all => 'the test user holds no group besides its primary one' unless defined $other;

my $base = tempdir( CLEANUP => 1 );
my $ls   = "$base/lazysite";
make_path("$ls/auth");
chown -1, $other, "$ls/auth" or plan skip_all => "cannot give the auth directory group $other: $!";
chmod 0770, "$ls/auth";    # no setgid: the group must come from the write, not the directory bit
my $tool = "$base/lazysite-users.pl";
open my $fh, '>', $tool or die $!;
close $fh;

ok( Lazysite::Auth::Verify::write_heal_stamp( $ls, $tool ), 'the stamp is written' );
my @st = stat "$ls/auth/groups-healed";
ok( @st, 'it exists' );
is( $st[5], $other, "it carries the auth directory's group ($other), not the writer's ($primary)" );
is( $st[2] & 07777, 0660, 'mode 0660' );
ok( Lazysite::Auth::Verify::heal_stamp_current( $ls, $tool ), 'and it reads back as current' );

done_testing;
