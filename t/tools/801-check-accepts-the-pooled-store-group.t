#!/usr/bin/perl
# n925 (ruling 311): on a pooled Hestia site the stores are <site user>:www-data, 2770 setgid.
# The pool runs as the site user with www-data as its one supplementary group; the site user
# is NOT in www-data, by design. `lazysite check` must not warn that layout from the
# store-group check (it said "its group (www-data) is one the site user is not in"), and
# `--fix` must not queue a chgrp to the site's group (that undoes ruling 311). The ownership
# check (report_pool_store_owners, ruling 313) and the store-group check must agree on every
# layout, so each layout is run here and both checks' words are looked for.
#
# The test user stands in for the site user, its second group for www-data, and `nobody` for
# a user who is not in that group (--owner names the site user).
#
# SABOTAGE: with the pool-gid exemption taken out of report_store_groups, the pooled
# subtests (1 and 5) fail.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $check = repo_root() . '/tools/lazysite-check.pl';
plan skip_all => 'running as root' if $> == 0;

my $me    = getpwuid($>);
my $mygid = ( split ' ', $) )[0];
my $mygrp = getgrgid($mygid);
my ($other) = grep { $_ != $mygid && defined getgrgid($_) } split ' ', $);
plan skip_all => 'the test user has no second group to stand for www-data' unless defined $other;
my $web = getgrgid($other);
my @nb  = getpwnam('nobody');
plan skip_all => 'no user "nobody" to stand for a site user outside the web group'
    unless @nb && $nb[3] != $other && !grep { $_ eq 'nobody' } split ' ', ( ( getgrgid $other )[3] // '' );

sub spit { open my $h, '>', $_[0] or die "$_[0]: $!"; print {$h} $_[1]; close $h }

# A docroot whose stores are in $group; a pool conf (USER/GROUP) when given.
sub site {
    my ( $group, $conf ) = @_;
    my $d = site_tempdir();
    make_path( "$d/lazysite/auth", "$d/lazysite/forms" );
    spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
    spit( "$d/lazysite/auth/user-settings.json", "{}\n" );
    my $gid = getgrnam($group);
    for my $p ( "$d/lazysite/auth", "$d/lazysite/forms", "$d/lazysite/auth/user-settings.json" ) {
        chown -1, $gid, $p or die "chgrp $group $p: $!";
    }
    chmod 02770, "$d/lazysite/auth", "$d/lazysite/forms";
    chmod 0660, "$d/lazysite/auth/user-settings.json";
    my $pools = "$d-pools";
    make_path($pools);
    spit( "$pools/example.test.conf", "DOCROOT=$d\nUSER=$conf->{user}\nGROUP=$conf->{group}\n" ) if $conf;
    return ( $d, $pools );
}

sub run_check {
    my ( $d, $pools, @args ) = @_;
    local $ENV{LAZYSITE_POOLS_DIR} = $pools;
    local $ENV{LAZYSITE_WEB_USER}  = 'nobody';
    return run_child( [ $^X, $check, '--docroot', $d, @args ], stderr => 'merge' )->{out} // '';
}

my $own_grp   = qr/does not belong to the site's own group/;
my $owner_msg = qr/store path\(s\) are owned by a user that is neither/;
my $group_msg = qr/store path\(s\) are not in group/;
my $web_msg   = qr/is not in the site's group/;

subtest '1. site user:web group, pool conf GROUP is that group: clean, and --fix queues nothing' => sub {
    my ( $d, $pools ) = site( $web, { user => $me, group => $web } );
    for my $mode ( [], ['--fix'] ) {
        my $out = run_check( $d, $pools, '--owner', 'nobody', @$mode );
        unlike( $out, $own_grp,   "@$mode: the store-group check does not warn" ) or diag $out;
        unlike( $out, $web_msg,   "@$mode: nor name a web user outside a group" ) or diag $out;
        unlike( $out, $owner_msg, "@$mode: the ownership check agrees" ) or diag $out;
        unlike( $out, $group_msg, "@$mode: and so does its group check" ) or diag $out;
        unlike( $out, qr/chgrp|cannot be read by the site user/, "@$mode: no chgrp is named or queued" ) or diag $out;
    }
    like( run_check( $d, $pools, '--owner', 'nobody' ), qr/the stores are owned by .* and belong to group \Q$web\E, as the pool conf says/,
        'the pool check gives the all-clear' );
};

subtest '2. site user:web group, no pool conf: the existing warning' => sub {
    my ( $d, $pools ) = site($web);
    my $out = run_check( $d, $pools, '--owner', 'nobody' );
    like( $out, qr{lazysite/auth/ \(2770, \Q$me\E:\Q$web\E\) does not belong to the site's own group},
        'named' ) or diag $out;
    like( $out, qr/its group \(\Q$web\E\) is one the site user nobody is not in/, 'with the reason' );
};

subtest '3. site user:site group: clean' => sub {
    my ( $d, $pools ) = site($mygrp);
    my $out = run_check( $d, $pools );
    unlike( $out, $own_grp, 'no store-group warning' ) or diag $out;
    unlike( $out, qr/pool conf/, 'and no pool message, as there is no conf' );
};

subtest '4. a pool conf naming another group: the store is still warned' => sub {
    my ( $d, $pools ) = site( $web, { user => $me, group => $mygrp } );
    my $out = run_check( $d, $pools, '--owner', 'nobody' );
    like( $out, $own_grp, 'a group that is neither the site\'s nor the pool\'s is named' ) or diag $out;
    like( $out, $group_msg, 'and the ownership check names it too' );
};

subtest '5. owner is not the site user or the pool user (www-data:www-data stand-in): the ownership warning only' => sub {
    my ( $d, $pools ) = site( $web, { user => 'nobody', group => $web } );
    my $out = run_check( $d, $pools, '--owner', 'daemon' );
    like( $out, $owner_msg, 'the ownership warning' ) or diag $out;
    unlike( $out, $own_grp, 'no store-group warning' ) or diag $out;
    unlike( $out, $group_msg, 'no group warning, the group is the conf\'s' ) or diag $out;
    unlike( $out, qr/cannot be read by the site user/, 'no unreadable-file warning' ) or diag $out;
};

done_testing;
