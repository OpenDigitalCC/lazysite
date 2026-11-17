#!/usr/bin/perl
# n864 (SM1461, option D): lazysite-fix-perms GIVES A SITE'S STORES ITS OWN GROUP.
#
# The repair front-end hands lazysite/auth (and forms/) to the site user's own group -
# directories 2770, files 0660 - where the web server's user is already a member of it,
# and writes nothing where it is not (handing the stores over first would lock the web
# server out of them): there it prints the usermod to run first. A dry run changes
# nothing.
#
# SABOTAGE: with the @store_group_fixes pass out of apply_fixes in
# tools/lazysite-check.pl, the group stays the shared one and subtest 1 fails.
#
# The test user is both site user and web user (LAZYSITE_WEB_USER), so it is in its own
# group; a second group it belongs to stands for the shared web group (--group).
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $root = repo_root();
my $fix  = "$root/tools/lazysite-fix-perms.pl";
plan skip_all => 'running as root - the site user is the docroot owner' if $> == 0;

my $me     = getpwuid($>);
my $mygid  = ( split ' ', $) )[0];
my $mygrp  = getgrgid($mygid);
my ($other) = grep { $_ != $mygid && defined getgrgid($_) } split ' ', $);
plan skip_all => 'the test user has no second group to stand for the shared web group'
    unless defined $other;
my $shared = getgrgid($other);
my $nobody_gid = ( getpwnam('nobody') )[3];

sub spit { open my $h, '>', $_[0] or die "$_[0]: $!"; print {$h} $_[1]; close $h }

sub site {
    my $d = site_tempdir();
    make_path( "$d/../cgi-bin", "$d/lazysite/auth", "$d/lazysite/forms" );
    spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
    spit( "$d/lazysite/auth/user-settings.json", "{}\n" );
    spit( "$d/lazysite/auth/acls.json",          "{}\n" );
    for my $p ( "$d/lazysite/auth", "$d/lazysite/forms", "$d/lazysite/auth/user-settings.json", "$d/lazysite/auth/acls.json" ) {
        chown -1, $other, $p or die "chgrp $shared $p: $!";
    }
    chmod 02770, "$d/lazysite/auth", "$d/lazysite/forms";
    chmod 0644, "$d/lazysite/auth/user-settings.json";    # the mode a stray umask leaves
    chmod 0640, "$d/lazysite/auth/acls.json";
    return $d;
}

sub fix_perms {
    my ( $d, $web, @args ) = @_;
    local $ENV{LAZYSITE_WEB_USER}  = $web;
    local $ENV{LAZYSITE_QUIET_HINTS} = 1;
    return run_child( [ $^X, $fix, '--docroot', $d, '--group', $shared, @args ], stderr => 'merge' )->{out} // '';
}

sub st { my @s = stat $_[0]; return ( $s[2] & 07777, scalar getgrgid $s[5] ) }

subtest 'a dry run changes nothing' => sub {
    my $d = site();
    fix_perms( $d, $me );
    my ( $m, $g ) = st("$d/lazysite/auth");
    is( $g, $shared, 'the group is untouched' );
    is( ( st("$d/lazysite/auth/user-settings.json") )[1], $shared, 'and so is the file\'s' );
};

subtest '--apply hands the stores to the site group: dirs 2770, files 0660' => sub {
    my $d   = site();
    my $out = fix_perms( $d, $me, '--apply' );
    for my $rel (qw(lazysite/auth lazysite/forms)) {
        my ( $m, $g ) = st("$d/$rel");
        is( $g, $mygrp, "$rel is in the site's group" ) or diag $out;
        is( sprintf( '%04o', $m ), '2770', "$rel is 2770" );
    }
    for my $f (qw(user-settings.json acls.json)) {
        my ( $m, $g ) = st("$d/lazysite/auth/$f");
        is( $g, $mygrp, "$f is in the site's group" );
        is( sprintf( '%04o', $m ), '0660', "$f is 0660" );
    }
    like( $out, qr/fixed: chgrp \Q$mygrp\E \Q$d\E\/lazysite\/auth/, 'and says what it did' );
};

SKIP: {
    skip 'no user "nobody" outside the test user\'s group', 1
        unless defined $nobody_gid && $nobody_gid != $mygid;
    subtest 'where the web user is not in the site group nothing moves, and the usermod is named' => sub {
        my $d   = site();
        my $out = fix_perms( $d, 'nobody', '--apply' );
        is( ( st("$d/lazysite/auth") )[1], $shared, 'the group is untouched, the web server keeps its access' ) or diag $out;
        like( $out, qr/usermod -aG \Q$mygrp\E nobody/, 'the operator command is printed' );
    };
}

done_testing;
