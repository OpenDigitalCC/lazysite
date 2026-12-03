#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY DOES WHAT THE SCRIPT DOES, THE WHOLE RUN (the steps that depend on the host).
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


subtest 'the steps that depend on the host' => sub {
    my $r = whole( 'LAZYSITE_RELOAD_NGINX', args => [qw(siteuser example.test)], env => { LAZYSITE_RELOAD_NGINX => 1 }, deb( origin => 1, runtime => 1, pool_conf => 1 ) );
    like( $r->{perl}{out}, qr/^==> reloading nginx \(LAZYSITE_RELOAD_NGINX set\)$/m, 'said' );
    like( $r->{perl}{calls}, qr/^systemctl reload nginx$/m, 'and done' );

    $r = whole( 'nginx that will not reload', args => [qw(siteuser example.test)], env => { LAZYSITE_RELOAD_NGINX => 1 },
        setup => sub { $_[0]->flag($_) for qw(systemctl-fail-reload systemctl-fail-reload-or-restart) }, deb( origin => 1, runtime => 1, pool_conf => 1 ) );
    like( $r->{perl}{out}, qr/^  \(could not reload nginx automatically - run: systemctl reload nginx\)$/m, 'says so' );
    like( $r->{perl}{calls}, qr/systemctl reload nginx\nsystemctl reload-or-restart nginx\n/, 'after the second try' );

    $r = whole( 'no systemd on the host', args => [qw(siteuser example.test)], standin => undef,
        setup => sub { File::Path::remove_tree( $_[0]->path('run') ) }, deb( origin => 1 ) );
    is( $r->{perl}{rc}, 0, 'the deploy still finishes' );
    like( $r->{perl}{out}, qr/^==> persistent runtime: no systemd on this host - not provisioned \(the daemon extension will report it\)$/m, 'and says the runtime is not provisioned' );
    unlike( $r->{perl}{out}, qr/FastCGI pool/, 'the pool is not touched' );

    # An existing site (so lazysite-app is not applied over its template) on another template. n975:
    # an existing site is one with a registry entry; with none, lazysite is not on for the domain.
    $r = whole( 'a site on another template with a running pool: restarted, since the pool is not this deploy\'s', args => [qw(siteuser example.test)],
        fixture => { tpl => 'lazysite-cgi', registry => "docroot=/x\ncgibin=/y\nowner=siteuser\nchannel=edge\npolicy=manual\n" }, standin => undef, setup => sub { $_[0]->provision_site; $_[0]->set_active('lazysite@example.test.service') }, deb( origin => 1, runtime => 1 ) );
    like( $r->{perl}{out}, qr/^    FastCGI pool restarted on the new release$/m, 'restarted' );
    is( web_tpl( $r->{perl} ), 'lazysite-cgi', 'on its own template' );

    $r = whole( 'LAZYSITE_STARTER=1 asks for the starter pages on a new site', args => [qw(siteuser example.test)], env => { LAZYSITE_STARTER => 1 }, deb( origin => 1, runtime => 1, pool_conf => 1 ) );
    like( $r->{perl}{calls}, qr/install\.pl --mode provision .* --health-check-by-caller --starter$/m, 'install.pl is given --starter' );

    # old-name: begin (SM1142, the deploy removes the directory the upgrade empties)
    # The old extension directory: install.pl empties it when it can; here the install is a
    # stand-in that installs nothing, so what the deploy does with a directory it finds is seen
    # (the verification that follows then fails, which both sides do alike).
    $r = whole( 'a directory left by the old extension name, still holding a file', args => [qw(siteuser example.test)], standin => undef,
        setup => sub { $_[0]->install_stub(0); File::Path::make_path( $_[0]->dom . '/plugins' ); DeployParity::spit( $_[0]->dom . '/plugins/keep.txt', "x\n" ) }, deb() );
    like( $r->{perl}{out}, qr/^==> \S+\/plugins is not empty - left in place; nothing reads it \(see the install summary above\)$/m, 'it is left, and said' );
    is( $r->{perl}{rc}, 1, 'the verification then fails, as it must' );
    like( $r->{perl}{err}, qr/^ERROR: post-deploy verification FAILED - installed code does not match the$/m, 'and says so' );

    $r = whole( 'an empty one', args => [qw(siteuser example.test)], standin => undef,
        setup => sub { $_[0]->install_stub(0); File::Path::make_path( $_[0]->dom . '/plugins' ) }, deb() );
    like( $r->{perl}{out}, qr/^==> removed the emptied \S+\/plugins \(SM1142\)$/m, 'it is removed, and said' );

    # old-name: end
};

done_testing();
