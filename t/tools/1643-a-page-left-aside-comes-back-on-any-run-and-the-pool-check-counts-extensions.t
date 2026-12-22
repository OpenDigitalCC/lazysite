#!/usr/bin/perl
# SM1630: A PAGE LEFT ASIDE COMES BACK ON ANY RUN, AND THE POOL CHECK COUNTS EXTENSION CODE.
#
# SM1590 sets an unedited pay page aside while it asks the engine, and a run killed in that time leaves
# .pay.md.sm1590-aside. Part of t/tools/998's scenarios (the rig is t/lib/PayPageUpgrade.pm):
#
#   * a run the channel ladder skips (exit 3), one the serving-group check refuses (exit 2) and one with
#     nothing to do (already current): the page is back after the run, and the output says so
#   * a dry run of a skipped run says it would put the page back and changes nothing
#   * --restore-full of a backup that has no pay page, with aside files in the docroot: no aside file
#     remains, the page is as the backup has it, and a link planted at an aside name is removed and
#     never followed
#   * an upgrade that changes only an extension's descriptor: a pool that answers is stale and the
#     copy stays; one that changes only an extension's non-code file leaves the pool current
use strict;
use warnings;
use Test::More;
use File::Basename qw(dirname);
use File::Copy     ();
use File::Path     qw(make_path);
use JSON::PP       ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_manifest_guard run_child);
use PayPageUpgrade qw(spit slurp site lay_pay reinstall pay_now pool_for lay_renders $HOST_COPY);

my $ROOT    = "$FindBin::Bin/../..";
my $INSTALL = "$ROOT/install.pl";
my $GROUP   = getgrgid( $) + 0 ) // ( $) + 0 );

my $MF_GUARD = repo_manifest_guard();

# The pay page, its render and the host's render, all aside as a killed run leaves them.
sub lay_aside {
    my ($d) = @_;
    my $f = lay_pay($d);
    lay_renders($d);
    my %a = (
        copy => [ $f,            "$d/.pay.md.sm1590-aside" ],
        html => [ "$d/pay.html", "$d/.pay.html.sm1590-aside" ],
        host => [ "$d/$HOST_COPY", "$d/lazysite/cache/hosts/shop.example/.pay.html.sm1590-aside" ],
    );
    for my $p ( values %a ) { rename $p->[0], $p->[1] or die "$p->[0]: $!" }
    return \%a;
}

sub all_back {
    my ($a) = @_;
    return ( grep { -f $_->[0] && !-e $_->[1] } values %$a ) == keys %$a;
}

sub none_back {
    my ($a) = @_;
    return ( grep { !-e $_->[0] && -f $_->[1] } values %$a ) == keys %$a;
}

# The installed version made older, so that --mode upgrade is an upgrade.
sub make_older {
    my ($d) = @_;
    my $sf  = "$d/lazysite/.install-state.json";
    my $st  = JSON::PP->new->decode( slurp($sf) );
    $st->{version} = '0.0.1';
    spit( $sf, JSON::PP->new->canonical->pretty->encode($st) );
    return;
}

subtest 'an upgrade the channel ladder skips: the page is put back, and the output says so' => sub {
    my $d = site( on => 1 );
    my $a = lay_aside($d);
    make_older($d);
    spit( "$d/lazysite/lazysite.conf", slurp("$d/lazysite/lazysite.conf") . "\nupdate_channel: stable\n" );
    my ( $out, $rc ) = reinstall( $d, mode => 'upgrade', dry_run => 1 );
    is( $rc, 3, 'a dry run of it is skipped by the channel rule, exit 3' ) or diag $out;
    like( $out, qr{would put back: \S*/pay\.md}, 'the dry run says it would put the page back' );
    ok( none_back($a), '...and changes nothing' );
    ( $out, $rc ) = reinstall( $d, mode => 'upgrade' );
    is( $rc, 3, 'the run is skipped by the channel rule, exit 3' ) or diag $out;
    like( $out, qr{Upgrade SKIPPED},         'the output says it was skipped' );
    like( $out, qr{restored:\s+\S*/pay\.md}, 'and says it put the page back' );
    ok( all_back($a), 'the copy, its render and the host render are back' );
    ok( pay_now($d),  '/pay answers' );
};

subtest 'a refusal before planning (the serving group): the page is put back, and the output says so' => sub {
    my $d = site( on => 1 );
    my $a = lay_aside($d);
    my ( $out, $rc ) = reinstall( $d, group => 'no-such-group-sm1630' );
    is( $rc, 2, 'the run is refused, exit 2' ) or diag $out;
    like( $out, qr{is not a group on this host}, 'the refusal is the group check' );
    like( $out, qr{restored:\s+\S*/pay\.md},     'the output says it put the page back' );
    ok( all_back($a), 'the copy, its render and the host render are back' );
};

subtest 'a run with nothing to do: the page is put back' => sub {
    my $d = site( on => 1 );
    my $a = lay_aside($d);
    my ( $out, $rc ) = reinstall( $d, mode => 'upgrade' );
    is( $rc, 0, 'the upgrade is a no-op, exit 0' ) or diag $out;
    like( $out, qr{nothing to upgrade},      'it says so' );
    like( $out, qr{restored:\s+\S*/pay\.md}, 'and says it put the page back' );
    ok( all_back($a), 'the copy, its render and the host render are back' );
};

subtest '--restore-full of a backup without the page: no aside file is left, and a planted link is not followed' => sub {
    my $d  = site( on => 1 );
    my $cg = dirname($d) . '/cgi-bin';

    require Lazysite::Manager::Backups;
    {
        no warnings 'once';
        $Lazysite::Manager::Backups::DOCROOT      = $d;
        $Lazysite::Manager::Backups::LAZYSITE_DIR = "$d/lazysite";
    }
    my $made = Lazysite::Manager::Backups::action_backup_create('full');
    ok( $made->{ok}, 'a full backup is taken of a site with no pay page' ) or diag explain $made;
    my $name = $made->{name} // '';
    my $kept = dirname($d) . '/kept-backup.tar.gz';
    File::Copy::copy( "$d/lazysite/backups/$name", $kept ) or die "cannot copy the backup out: $!";

    my $a      = lay_aside($d);
    my $victim = dirname($d) . '/victim.txt';
    spit( $victim, "OUTSIDE THE SITE\n" );
    symlink $victim, "$d/.planted.sm1590-aside" or die $!;

    my $r = run_child( [ $^X, $INSTALL, '--restore-full', $kept, '--docroot', $d, '--cgibin', $cg, '--serving-group', $GROUP ], stderr => 'merge' );
    like( $r->{out}, qr{Full restore complete}, 'the restore completes' ) or diag $r->{out};
    like( $r->{out}, qr{aside:\s+removed \S*/\.pay\.md\.sm1590-aside}, 'the output says it removed the aside copy' );
    ok( !glob("$d/.*.sm1590-aside"), 'no aside file is left in the docroot' );
    ok( !glob("$d/lazysite/cache/hosts/shop.example/.*.sm1590-aside"), '...nor in the host cache' );
    ok( !-e "$d/pay.md",                'the page is as the backup has it: not there' );
    ok( !-l "$d/.planted.sm1590-aside", 'the planted link is gone' );
    is( slurp($victim), "OUTSIDE THE SITE\n", 'and what it pointed at is untouched' );

    my ( $out, $rc ) = reinstall($d);
    unlike( $out, qr{restored:}, 'the next run has nothing to put back' );
    ok( !-e "$d/pay.md", '...and the page the backup did not have does not come back' );
};

subtest '--restore-full that fails at the extraction keeps the page aside, for the next run to put back' => sub {
    my $d   = site( on => 1 );
    my $cg  = dirname($d) . '/cgi-bin';
    my $a   = lay_aside($d);
    my $bad = dirname($d) . '/not-a-backup.tar.gz';
    spit( $bad, "this is not a tar archive\n" );
    my $r = run_child( [ $^X, $INSTALL, '--restore-full', $bad, '--docroot', $d, '--cgibin', $cg, '--serving-group', $GROUP ], stderr => 'merge' );
    isnt( $r->{status}, 0, 'the restore fails' ) or diag $r->{out};
    unlike( $r->{out}, qr{aside:\s+removed}, 'it removes no aside file' );
    ok( none_back($a), 'the copy and its renders are still aside, not lost' );
    my ( $out, $rc ) = reinstall($d);
    like( $out, qr{restored:\s+\S*/pay\.md}, 'the next run puts the page back' );
    ok( !( grep { -e $_->[1] } values %$a ), '...and nothing is left aside' );
    ok( pay_now($d), '/pay answers (the copy, or the extension once SM1590 has removed it)' );
};

subtest 'an upgrade that changes only an extension\'s code makes a pool that answers stale; its other files do not' => sub {
    my $root = sub { dirname( $_[0] ) };

    my $d = site( on => 1 );
    my $f = lay_pay($d);
    spit( $root->($d) . '/extensions/payments.pl', slurp( $root->($d) . '/extensions/payments.pl' ) . "\n# a change in the descriptor only\n" );
    my ( $pools, $srv ) = pool_for($d);
    my ( $out,   $rc )  = reinstall( $d, pools_dir => $pools );
    like( $out, qr{Installer:}, 'the reinstall ran' );
    unlike( slurp( $root->($d) . '/extensions/payments.pl' ), qr/a change in the descriptor only/, 'the install laid the extension\'s descriptor again' );
    ok( -f $f, 'the copy is kept' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: a pool for this site is running with the engine it had before this upgrade}, 'the output says to restart the pool' );

    my $e       = site( on => 1 );
    my $g       = lay_pay($e);
    my $manager = $root->($e) . '/extensions/payments/manager/attempts.md';
    spit( $manager, slurp($manager) . "\nthe site's own words\n" );
    my ( $pools2, $srv2 ) = pool_for($e);
    ( $out, $rc ) = reinstall( $e, pools_dir => $pools2 );
    like( $out, qr{Installer:}, 'the reinstall ran' );
    unlike( slurp($manager), qr/the site's own words/, 'the install laid the extension\'s manager file again' );
    unlike( $out, qr/a pool for this site is running/, 'a change outside its code does not make the pool stale' );
    ok( !-e $g, 'the copy is removed: the extension serves the page' );
};

done_testing;
