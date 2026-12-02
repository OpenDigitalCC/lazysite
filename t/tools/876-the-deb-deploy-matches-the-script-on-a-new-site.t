#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY DOES WHAT THE SCRIPT DOES, THE WHOLE RUN (a new site).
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


subtest 'a new site, the pool on by default: the whole of the first deploy' => sub {
    # The domain has a page of its own beside Hestia's stock index.html (a site lazysite overlays).
    my $r = whole( 'a new site', args => [qw(siteuser example.test)], deb( origin => 1, runtime => 1, pool_conf => 1 ),
        setup => sub { spit( $_[0]->doc . '/index.md', "---\ntitle: Home\n---\nHello\n" ) } );
    is( $r->{perl}{rc}, 0, 'installed and serviceable' ) or diag $r->{perl}{err};
    is( web_tpl( $r->{perl} ), 'lazysite-fcgi', 'the site is on the pool' );
    like( $r->{perl}{files}{$REG}, qr/\Afile 0644\ndocroot=\S+\ncgibin=\S+\nowner=siteuser\nchannel=edge\npolicy=manual\npool=on\n\z/, 'its registry entry is the five lines and pool=on' );
    ok( exists $r->{perl}{files}{'etc/lazysite/pools/example.test.conf'}, 'a pool conf' );
    like( $r->{perl}{files}{'etc/lazysite/daemon/example.test.conf'}, qr/\nENGINE=\S+example\.test\n\z/, 'a daemon conf naming the site\'s own engine' );
    like( $r->{perl}{files}{$MARK}, qr/\nversion=\d/, 'the install-origin marker, with the version' );
    like( $r->{perl}{out}, qr/^==> install\.pl --mode provision \(as siteuser\)$/m, 'a first-time install' );
    like( $r->{perl}{out}, qr/^==> setting site_url to https:\/\/example\.test$/m, 'its address set' );
    like( $r->{perl}{out}, qr/^Note: the homepage \('\/'\) must route through the processor/m, 'the stock index.html beside the new index.md is noted' );
    like( $r->{perl}{out}, qr/^==> no accounts on this site yet/m, 'and the no-accounts note' );
    like( $r->{perl}{out}, qr/^==> example\.test is deployed$/m, 'and the summary' );
    like( $r->{perl}{calls}, qr/^v-change-web-domain-tpl siteuser example\.test lazysite-app yes\n/m, 'lazysite-app applied first' );
};

subtest 'a first operator: --sysop NAME' => sub {
    my $link = "Created operator 'sjm'.\nOne-time link (valid 24 hours):\n  /claim?u=sjm&c=abc123def\n";
    my $r = whole( 'with --sysop', args => [qw(siteuser example.test --sysop sjm)], deb( origin => 1, runtime => 1, pool_conf => 1 ),
        setup => sub { $_[0]->users_stub( 0, $link ) } );
    is( $r->{perl}{rc}, 0, 'installed' );
    like( $r->{perl}{out}, qr{^    claim:     https://example\.test/claim\?u=sjm&c=abc123def$}m, 'the summary holds the claim link' );
    unlike( $r->{perl}{out}, qr/no accounts on this site yet/, 'and no no-accounts note' );

    $r = whole( 'a sysop whose setup fails', args => [qw(siteuser example.test --sysop sjm)], deb( origin => 1, runtime => 1, pool_conf => 1 ),
        setup => sub { $_[0]->users_stub( 3, "boom\n" ) } );
    is( $r->{perl}{rc}, 1, 'the deploy is done, and says so by its status' );
    like( $r->{perl}{err}, qr/^ERROR: setup-sysop for 'sjm' failed \(exit 3\)/m, 'the failure is named' );
    like( $r->{perl}{out}, qr/^    claim:     none - setup-sysop for 'sjm' did not finish \(see above\)$/m, 'and the summary says so' );
};

subtest 'the options: --pool off, --channel' => sub {
    my $r = whole( '--pool off', args => [qw(siteuser example.test --pool off)], deb( origin => 1, runtime => 1 ) );
    is( $r->{perl}{rc}, 0, 'installed' );
    is( web_tpl( $r->{perl} ), 'lazysite-app', 'the site stays on lazysite-app' );
    like( $r->{perl}{files}{$REG}, qr/\npool=off\n\z/, 'and the opt-out is recorded' );
    ok( !exists $r->{perl}{files}{'etc/lazysite/pools/example.test.conf'}, 'no pool conf' );

    $r = whole( '--channel beta', args => [qw(siteuser example.test --channel beta)], deb( origin => 1, runtime => 1, pool_conf => 1 ) );
    like( $r->{perl}{out}, qr/^==> update channel: beta$/m, 'the channel is set' );
    like( $r->{perl}{files}{$REG}, qr/\nchannel=beta\n/, 'and registered' );
    like( $r->{perl}{files}{'home/siteuser/web/example.test/public_html/lazysite/lazysite.conf'}, qr/^update_channel: beta$/m, 'and in the site\'s conf' );
};

subtest 'a pool that does not start leaves the site on lazysite-app, with a FAIL and exit 6 (ruling 356)' => sub {
    my $r = whole( 'no answer from the pool', args => [qw(siteuser example.test)], standin => undef, deb( origin => 1, runtime => 1, pool_conf => 1 ),
        setup => sub { $_[0]->journal_stub("Dec 02 03:00:01 host lazysite-pool[12]: Can't locate FCGI/ProcManager.pm in \@INC\nDec 02 03:00:01 host systemd[1]: lazysite\@example.test.service: Failed\n") } );
    is( $r->{perl}{rc}, 6, 'the deploy ends with exit 6' );
    is( web_tpl( $r->{perl} ), 'lazysite-app', 'the site stays on lazysite-app, which keeps serving' );
    like( $r->{perl}{out}, qr/^FAIL: pool: example\.test: the pool did not answer on \S+example\.test\.sock \(cannot connect: No such file or directory\); the site stays on lazysite-app \(plain CGI\)\. Fix that and run this deploy again\.$/m, 'one FAIL line' );
    like( $r->{perl}{out}, qr/^    the unit's last journal lines \(journalctl -u lazysite\@example\.test\):\n      Dec 02 03:00:01 host lazysite-pool\[12\]: Can't locate FCGI\/ProcManager\.pm in \@INC\n      Dec 02 03:00:01 host systemd\[1\]: lazysite\@example\.test\.service: Failed$/m,
        'quoting the unit\'s journal' );
    like( $r->{perl}{out}, qr/^    pool:      FAIL - the pool did not answer on \S+example\.test\.sock \(cannot connect: No such file or directory\); the site is serving on lazysite-app \(plain CGI\)$/m, 'and the summary says FAIL' );
    like( $r->{perl}{calls}, qr/^journalctl -u lazysite\@example\.test\.service -n 10 --no-pager -o cat$/m, 'the journal was read' );
};

subtest 'a pool that does not start, and a first operator whose setup fails: the pool is the status' => sub {
    my $r = whole( 'both', args => [qw(siteuser example.test --sysop sjm)], standin => undef, deb( origin => 1, runtime => 1, pool_conf => 1 ),
        setup => sub { $_[0]->users_stub( 3, "boom\n" ) } );
    is( $r->{perl}{rc}, 6, 'exit 6, the failure the ruling is about' );
    like( $r->{perl}{err}, qr/^ERROR: setup-sysop for 'sjm' failed \(exit 3\)/m, 'the sysop failure is still named' );
};

done_testing();
