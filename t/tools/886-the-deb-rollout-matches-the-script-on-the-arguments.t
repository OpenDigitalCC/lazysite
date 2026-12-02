#!/usr/bin/perl
#
# n960 / SM1540 step 3 (ruling 358): THE DEB'S ROLLOUT DOES WHAT THE UPDATER DOES, THE ARGUMENTS
# AND WHAT ENDS A RUN EARLY.
#
# `lazysite-hestia-domain rollout [options]` and `lazysite-hestia-update-all.sh [options] [STAGE_DIR]`
# are run here, each from the same fixture (t/lib/DeployParity.pm, `rollout => 1`: a stand-in Hestia
# with several sites under Hestia-shaped paths, the release as a stage directory of links into the
# tree with the deploy script a copy that names the fixture's paths, systemctl, sudo and the v-*
# commands as logging stubs, the release's CLI as a scripted stand-in), and what they leave is
# compared: the exit status, stdout and stderr, every file and its mode, and the host commands in
# the order they ran. The updater is root's and names Hestia's own path, so the harness runs a copy
# of it with one declared substitution; the verb is run as the verb runs, with only the root check
# stood in for. What the deb does differently is declared in the test (t/lib/DeployWhole.pm,
# deb_rollout), never by loosening the comparison.
#
# What the deb does differently here, by design: the release is the package's (a word that is not
# an option is a usage error where the script takes it for the release's directory); the script's
# three "no ... under STAGE" refusals (no deploy script, no vhost library, no lister) are one, that
# there is no release (no install.pl); and the hint after the excluded domains names `rollout
# --list`, where the script's names its lister, which the deb does not ship.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path ();
use DeployParity qw(spit slurp);
use DeployWhole qw(init rollout deb_rollout);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new( rollout => 1 );
DeployWhole::init($fx);

my $one = [ { user => 'siteuser', domain => 'example.test' } ];

subtest 'what is refused before anything is looked at' => sub {
    my $r = rollout( '--rebuild-exposed with --list', args => [qw(--rebuild-exposed --list)], sites => $one );
    is( $r->{perl}{rc}, 2, 'exit 2' );
    like( $r->{perl}{err}, qr/\Alazysite-hestia-domain rollout: --rebuild-exposed rebuilds vhosts and --list changes nothing - give one or the other\n\z/, 'named' );
    is( $r->{perl}{calls}, '', 'nothing was run' );

    my $notcrit = '{"version": "0.17.11", "security_critical": false}';
    $r = rollout( '--force-security for a release that does not declare itself security-critical', args => ['--force-security'], sites => $one, manifest => $notcrit );
    is( $r->{perl}{rc}, 2, 'exit 2' );
    like( $r->{perl}{err}, qr/--force-security refused: \S+\/release-manifest\.json does not declare\n.*"security_critical": true\..*\n.*own declaration; nothing was touched\.\n\z/s, 'refused, nothing touched' );

    $r = rollout( '--force-security with no manifest at all', args => ['--force-security'], sites => $one, bare => 1, deb_rollout() );
    is( $r->{perl}{rc}, 2, 'exit 2' );

    $r = rollout( 'not root', args => ['--list'], sites => $one, real_id => 1 );
    is( $r->{perl}{rc}, 1, 'exit 1' );
    is( $r->{perl}{err}, "lazysite-hestia-domain rollout: must run as root\n", 'must run as root' );
    is( $r->{perl}{out}, '', 'and nothing else' );

    $r = rollout( 'a release with nothing in it', args => ['--list'], sites => $one, bare => 1, deb_rollout( release => 1 ) );
    is( $r->{perl}{rc}, 2, 'exit 2' );
    like( $r->{perl}{err}, qr/: no install\.pl under STAGE '\S+\/stage'\n\z/, 'there is no release' );
};

subtest 'a word that is not an option is a usage error, where the script takes it for the release' => sub {
    $fx->reset( site => 0 );
    $fx->mixed_host(@$one);
    my $r = $fx->run_rollout( args => ['somewhere'] );
    is( $r->{rc}, 2, 'exit 2' );
    like( $r->{err}, qr/\Alazysite-hestia-domain rollout: unknown argument 'somewhere'\nusage: lazysite-hestia-domain rollout \[--list\] \[--verbose\|-v\] \[--templates\] \[--rebuild\] \[--rebuild-exposed\] \[--proxy\] \[--reapply-acls\] \[--reapply-acls-dry-run\] \[--force-security\]\n\z/, 'named, with the usage' );
    is( $r->{out}, '', 'nothing printed' );
    is( $r->{calls}, '', 'nothing run' );
    $r = $fx->run_rollout( args => ['--list'], perl_args => [ '--list', '--no-such-option' ] );
    is( $r->{rc}, 2, 'an option the verb does not have is the same' );
};

subtest 'a host with no lazysite site at all' => sub {
    my $r = rollout( 'no site', args => ['--list'] );
    is( $r->{perl}{rc}, 0, 'exit 0' );
    is( $r->{perl}{out}, "No lazysite site found on this host.\n", 'said' );
    is( $r->{perl}{err}, '', 'quietly' );
    $r = rollout( 'no site, a run', args => [] );
    is( $r->{perl}{rc}, 0, 'exit 0' );
};

done_testing();
