#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY DOES WHAT THE SCRIPT DOES, THE WHOLE RUN (an existing site, and what ends a run early).
#
# `lazysite-hestia-domain deploy USER DOMAIN [options]` and `lazysite-hestia-deploy.sh USER
# DOMAIN [STAGE_DIR] [options]` are run here, each from the same fixture (t/lib/DeployParity.pm:
# a stand-in Hestia, a site under a Hestia-shaped path, systemctl, sudo, curl and the v-*
# commands as logging stubs, a stand-in FastCGI pool), and what they leave is compared: the
# exit status, stdout and stderr, every file and its mode, and the host commands in the order
# they ran. The script is root's and names the host's own paths, so the harness runs a copy of
# it with seven declared substitutions (the paths of the fixture); the verb is run as the verb
# runs, with only the root check stood in for. What the deb does differently is declared in the
# test (t/lib/DeployWhole.pm, deb), never by loosening the comparison.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path ();
use DeployParity qw(spit slurp);
use DeployWhole qw(init whole deb web_tpl $MARK $REG);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;
DeployWhole::init($fx);


subtest 'an existing tarball site is adopted, not refused: the upgrade path' => sub {
    my $dom = $fx->dom;
    my $doc = "$dom/public_html";
    my %tarball = (
        fixture => {
            tpl       => 'lazysite-fcgi',
            registry  => "docroot=$doc\ncgibin=$dom/cgi-bin\nowner=siteuser\nchannel=edge\npolicy=manual\npool=on\n",
            pool_conf => "# lazysite FastCGI pool for example.test - written by lazysite-hestia-deploy.sh\n# (tarball flow); consumed by lazysite\@.service.\nDOCROOT=$doc\nUSER=www-data\nGROUP=www-data\nCGIBIN=$dom/cgi-bin\nWORKERS=3\n",
            daemon_conf => "# lazysite persistent runtime for example.test - written by lazysite-hestia-deploy.sh\n# (tarball flow) on every deploy; consumed by lazysited\@.service.\nDOCROOT=$doc\nUSER=www-data\nENGINE=$dom\n",
        },
        setup => sub {
            $_[0]->provision_site;
            $_[0]->set_active('lazysite@example.test.service');
            spit( $_[0]->path('var/lib/lazysite/install-origin'), "origin=tarball\nversion=0.17.11\n" );
        },
    );
    my $r = whole( 'a pooled tarball site', args => [qw(siteuser example.test)], %tarball, deb( runtime => 1 ) );
    is( $r->{perl}{rc}, 0, 'upgraded and serviceable' ) or diag $r->{perl}{err};
    like( $r->{perl}{out}, qr/^==> existing lazysite install - leaving the Hestia web template unchanged$/m, 'the template is left alone' );
    like( $r->{perl}{out}, qr/^==> install\.pl --mode upgrade \(as siteuser\)$/m, 'an upgrade, not a first install' );
    unlike( $r->{perl}{calls}, qr/lazysite-app yes/, 'lazysite-app is not applied again' );
    like( $r->{perl}{files}{'etc/lazysite/pools/example.test.conf'}, qr/\nUSER=siteuser\n.*\nFRONT_DOOR=1\n/s, 'the pool conf is migrated: the site\'s own user, the front door' );
    like( $r->{perl}{files}{$MARK}, qr/\Afile 0644\norigin=tarball\nversion=0\.17\.11\n\z/, 'the marker the tarball wrote is left, not overwritten' );
    like( $r->{perl}{files}{$REG}, qr/\npool=on\n\z/, 'the registry entry, pool= and all, is left' );
    like( $r->{perl}{out}, qr/^    FastCGI pool restarted on the new release$/m, 'the running pool is restarted' );
    like( $r->{perl}{out}, qr/^    registry:  \S+ \(present, unchanged: only a first-time deploy writes it\)$/m, 'and the summary says the entry was not written' );

    $r = whole( 'LAZYSITE_APPLY_TEMPLATE=1 re-applies it', args => [qw(siteuser example.test)], %tarball, env => { LAZYSITE_APPLY_TEMPLATE => 1 }, deb( runtime => 1 ) );
    like( $r->{perl}{calls}, qr/^v-change-web-domain-tpl siteuser example\.test lazysite-app yes\n/m, 'the template is applied' );
};

subtest 'what ends a deploy early, and with what status' => sub {
    my $r = whole( 'a user Hestia does not hold', args => [qw(nobody example.test)], standin => undef, setup => sub { $_[0]->flag('refuse-v-list-user') }, deb() );
    is( $r->{perl}{rc}, 2, 'exit 2' );
    like( $r->{perl}{err}, qr/^lazysite-hestia-domain deploy: 'nobody' is not a Hestia user/m, 'named' );
    is( $r->{perl}{calls}, "v-list-user nobody\n", 'and nothing else was called' );

    $r = whole( 'no docroot', args => [qw(siteuser example.test)], standin => undef, fixture => { site => 0 }, deb() );
    is( $r->{perl}{rc}, 1, 'exit 1' );
    like( $r->{perl}{err}, qr{^lazysite-hestia-domain deploy: no docroot at \S+/public_html$}m, 'named' );

    $r = whole( 'Hestia refuses lazysite-app', args => [qw(siteuser example.test)], standin => undef, setup => sub { $_[0]->flag('refuse-tpl') }, deb() );
    is( $r->{perl}{rc}, 1, 'the refusal ends the deploy, with its status' );
    unlike( $r->{perl}{out}, qr/install\.pl --mode/, 'before the install' );

    $r = whole( '--force-security for a release that is not a security release', args => [qw(siteuser example.test)], standin => undef, env => { LAZYSITE_FORCE_SECURITY => 1 }, deb() );
    is( $r->{perl}{rc}, 2, 'exit 2' );
    like( $r->{perl}{err}, qr/^==> --force-security refused by install\.pl \(exit \d+\)\. Nothing touched\.$/m, 'nothing touched' );
    unlike( $r->{perl}{calls}, qr/v-change-web-domain-tpl/, 'and Hestia was not asked for anything' );

    $r = whole( 'the install fails', args => [qw(siteuser example.test)], standin => undef, setup => sub { $_[0]->install_stub(7) }, deb() );
    is( $r->{perl}{rc}, 7, 'with install.pl\'s status' );
    like( $r->{perl}{err}, qr/^ERROR: install failed \(exit 7\)$/m, 'named' );

    $r = whole( 'the site\'s update channel refuses the build (install.pl exit 3)', args => [qw(siteuser example.test)], standin => undef, setup => sub { $_[0]->install_stub(3) }, deb() );
    is( $r->{perl}{rc}, 4, 'exit 4: skipped' );
    like( $r->{perl}{out}, qr/^==> upgrade SKIPPED: this site is on the 'stable' update channel and this\n    release is an 'edge' build\. Nothing changed \(logged in the site audit\)\.$/m, 'said' );

    $r = whole( 'install.pl\'s own health check names a failure (exit 4), the final check passes',
        args => [qw(siteuser example.test)], setup => sub { $_[0]->install_stub( 4, real => 1 ) }, deb( origin => 1, runtime => 1, pool_conf => 1 ) );
    is( $r->{perl}{rc}, 0, 'serviceable' );
    like( $r->{perl}{out}, qr/^==> install\.pl's own health check named a failure before the permission pass and the repair \(exit 4\); the final check below decides$/m, 'a progress line, not a WARN' );
    like( $r->{perl}{out}, qr/^==> the install-time health check failure was cleared by the permission pass and the repair; the final check passes$/m, 'and the final check says it was cleared' );

    $r = whole( 'the final health check fails', args => [qw(siteuser example.test)], setup => sub { $_[0]->check_stub( 1, "[ FAIL ] something\n" ) }, deb( origin => 1, runtime => 1, pool_conf => 1 ) );
    is( $r->{perl}{rc}, 5, 'exit 5: installed, and not serviceable' );
    like( $r->{perl}{err}, qr/^NOT SERVICEABLE: example\.test installed, and its health check still names a failure\n  after the repair \(see above\)\. Run: lazysite check --domain example\.test$/m, 'named' );
    unlike( $r->{perl}{out}, qr/example\.test is deployed/, 'with no summary' );

    # install.pl's own answers to the channel check, before anything is touched.
    $r = whole( 'the channel check skips the site (install.pl --channel-check exit 3)', args => [qw(siteuser example.test)], standin => undef,
        setup => sub { $_[0]->channel_check_stub(3) }, deb() );
    is( $r->{perl}{rc}, 4, 'exit 4: skipped' );
    is( $r->{perl}{out}, "==> upgrade SKIPPED: stable channel, edge build. Nothing touched.\n", 'said, with nothing touched' );
    unlike( $r->{perl}{calls}, qr/v-change-web-domain-tpl|chown|sudo/, 'no host command beyond the check' );

    $r = whole( '--force-security, install.pl refusing with exit 2', args => [qw(siteuser example.test)], standin => undef, env => { LAZYSITE_FORCE_SECURITY => 1 },
        setup => sub { $_[0]->channel_check_stub(2) }, deb() );
    is( $r->{perl}{rc}, 2, 'exit 2' );
    like( $r->{perl}{err}, qr/^==> --force-security refused by install\.pl \(exit 2\)\. Nothing touched\.$/m, 'said' );

    $r = whole( '--force-security, the channel check skipping (exit 3) is not a refusal', args => [qw(siteuser example.test)], standin => undef, env => { LAZYSITE_FORCE_SECURITY => 1 },
        setup => sub { $_[0]->channel_check_stub(3) }, deb() );
    is( $r->{perl}{rc}, 4, 'the skip' );
};

done_testing();
