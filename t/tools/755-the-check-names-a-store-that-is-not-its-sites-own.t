#!/usr/bin/perl
# n864 (SM1461, option D): A SITE'S STORES BELONG TO ITS OWN GROUP.
#
# FROM THE 0.17.0 FIELD WALK (T2.2). The web server's user wrote
# lazysite/auth/user-settings.json at 0660 in the shared web group, and the site user
# the refusal sends an operator to - the owner of the directory, not in that group -
# could not open it. The release manager ruled (272) that a site's stores belong to a
# per-site group, the site user's own: the site user and the web user are both in it,
# no other site's user is. `lazysite check` names a store that is not in it, a web user
# that is not a member, and a store file the site user cannot read, each with the
# command to run and the real paths and names, never a placeholder.
#
# SABOTAGE: with report_store_groups (and its call in run_checks) taken out of
# tools/lazysite-check.pl, every subtest but the healthy one fails.
#
# The groups are the ones the test user really has: its own as the site's group, a
# second one it belongs to as the stand-in for the shared web group (--group), and the
# user `nobody` as a web user or site user that is in neither. A host that cannot set
# that up skips, saying why.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $root  = repo_root();
my $check = "$root/tools/lazysite-check.pl";
plan skip_all => 'running as root - the site user is the docroot owner' if $> == 0;

my $me     = getpwuid($>);
my $mygid  = ( split ' ', $) )[0];
my $mygrp  = getgrgid($mygid);
my ($other) = grep { $_ != $mygid && defined getgrgid($_) } split ' ', $);
plan skip_all => 'the test user has no second group to stand for the shared web group'
    unless defined $other;
my $shared = getgrgid($other);
my @nb = getpwnam('nobody');
plan skip_all => 'no user "nobody" to stand for a user outside the site group'
    unless @nb && $nb[3] != $mygid;
my $nogrp = getgrgid( $nb[3] );
plan skip_all => 'the user "nobody" is in the test user\'s group' if grep { $_ eq 'nobody' } split ' ', ( ( getgrgid $mygid )[3] // '' );

sub spit { open my $h, '>', $_[0] or die "$_[0]: $!"; print {$h} $_[1]; close $h }

# A docroot whose auth/ is in $group with a user-settings.json in it.
sub site {
    my ($group) = @_;
    my $d = site_tempdir();
    make_path( "$d/../cgi-bin", "$d/lazysite/auth", "$d/lazysite/forms" );
    spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
    spit( "$d/lazysite/auth/user-settings.json", "{}\n" );
    my $gid = getgrnam($group);
    for my $p ( "$d/lazysite/auth", "$d/lazysite/forms", "$d/lazysite/auth/user-settings.json" ) {
        chown -1, $gid, $p or die "chgrp $group $p: $!";
    }
    chmod 02770, "$d/lazysite/auth", "$d/lazysite/forms";
    chmod 0660, "$d/lazysite/auth/user-settings.json";
    return $d;
}

sub run_check {
    my ( $d, $web, @args ) = @_;
    local $ENV{LAZYSITE_WEB_USER} = $web;
    return run_child( [ $^X, $check, '--docroot', $d, '--group', $shared, @args ], stderr => 'merge' )->{out} // '';
}

subtest 'a store in the shared web group is named, with the real commands' => sub {
    my $d   = site($shared);
    my $out = run_check( $d, 'nobody' );
    like( $out, qr{lazysite/auth/ \(2770, \Q$me\E:\Q$shared\E\) does not belong to the site's own group \Q$mygrp\E},
        'the directory, its mode, owner and group, and the site group' ) or diag $out;
    like( $out, qr/its group is the shared web group \(\Q$shared\E\)/, 'it says why' );
    like( $out, qr/usermod -aG \Q$mygrp\E nobody/, 'the web user joining the group, as an operator command' );
    like( $out, qr{chgrp -R \Q$mygrp\E '\Q$d\E/lazysite/auth' && chmod 2770 '\Q$d\E/lazysite/auth'},
        'the chgrp and chmod, with the real docroot' );
    unlike( $out, qr/SITEGROUP|WEBUSER|SITEUSER|DOCROOT/, 'no placeholder' );
};

subtest 'a web user that is not in the site group is named' => sub {
    my $d   = site($mygrp);
    my $out = run_check( $d, 'nobody' );
    like( $out, qr/the web server's user nobody is not in the site's group \Q$mygrp\E/, 'named' ) or diag $out;
    like( $out, qr/usermod -aG \Q$mygrp\E nobody/, 'with the operator command' );
    unlike( $out, qr/does not belong to the site's own group/, 'the directory itself is right' );
};

subtest 'a store in a group the site user is not in is named' => sub {
    my $d   = site($mygrp);
    my $out = run_check( $d, 'nobody', '--owner', 'nobody' );
    like( $out,
        qr{lazysite/auth/ \(2770, \Q$me\E:\Q$mygrp\E\) does not belong to the site's own group \Q$nogrp\E - its group \(\Q$mygrp\E\) is one the site user nobody is not in},
        'the group the site user is not in' ) or diag $out;
    like( $out, qr{chgrp -R \Q$nogrp\E '\Q$d\E/lazysite/auth'}, 'the fix names the real group and path' );
};

subtest 'THE CASE IN THE FIELD: a store file the site user cannot read' => sub {
    my $d   = site($mygrp);
    my $out = run_check( $d, 'nobody', '--owner', 'nobody' );
    like( $out,
        qr{lazysite/auth/user-settings.json \(0660, \Q$me\E:\Q$mygrp\E\) cannot be read by the site user nobody},
        'the file, its mode, owner and group, and who cannot read it' ) or diag $out;
    like( $out, qr{chgrp \Q$nogrp\E '\Q$d\E/lazysite/auth/user-settings.json' && chmod 0660},
        'with the command' );

    my $own = run_check( $d, $me );
    unlike( $own, qr/cannot be read by the site user/, 'a file the site user can read is not named' ) or diag $own;
};

subtest 'a store in the site group with the web user in it is healthy' => sub {
    my $d   = site($mygrp);
    my $out = run_check( $d, $me );
    like( $out, qr/the stores belong to the site's group \Q$mygrp\E, and \Q$me\E is in it/, 'said' ) or diag $out;
    unlike( $out, qr/does not belong to the site's own group|is not in the site's group/, 'no finding' );
};

done_testing;
