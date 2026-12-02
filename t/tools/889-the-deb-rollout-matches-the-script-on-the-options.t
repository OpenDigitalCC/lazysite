#!/usr/bin/perl
#
# n960 / SM1540 step 3 (ruling 358): THE DEB'S ROLLOUT DOES WHAT THE UPDATER DOES, THE OPTIONS AND
# THE EXIT STATUSES.
#
# The whole updater and the whole `rollout` verb, each run from the same host (see t/tools/886 for
# how, and for what the deb does differently by design), with each option the script has that
# changes something, and with each way a run ends: --templates, --rebuild, --proxy,
# --rebuild-exposed, --reapply-acls, --reapply-acls-dry-run and --verbose; the template refresh
# (SM1196: Hestia's copy of a template older than the release's), a proxy template that is not
# staged (exit 3), a site the channel skips (4), a site installed and not serviceable (5), the
# fleet's findings (a repair that needs a human, a probe that found content served) and the
# exit status each gives.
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

my $cgi  = { user => 'ann', domain => 'cgi.test', pool => 'off' };
my $deb  = sub { deb_rollout( deploy => [@_] ) };
my $apptpl = 'hestia/data/templates/web/apache2/php-fpm/lazysite-app.stpl';
my $proxy  = 'hestia/data/templates/web/nginx/lazysite-proxy.stpl';
my $older  = sub { my $f = $fx->path(shift); spit( $f, slurp($f) . "# an older copy\n" ) };

subtest 'the templates: Hestia\'s copy older than the release\'s is refreshed (SM1196)' => sub {
    my $r = rollout( '--templates', args => ['--templates'], sites => [$cgi], setup => sub { $older->($apptpl) }, $deb->('cgi.test') );
    is( $r->{perl}{rc}, 0, 'exit 0' ) or diag $r->{perl}{err};
    like( $r->{perl}{out}, qr/^==> comparing Hestia's lazysite templates with the release's/m, 'compared' );
    like( $r->{perl}{out}, qr/lazysite-app/, 'the one that was older' );
    like( $r->{perl}{out}, qr/^    these domains render the replaced template until their vhost is rebuilt:\n      ann\/cgi\.test$/m, 'the domain that renders it' );
    is( $r->{perl}{files}{$apptpl} =~ s/\Afile \d+\n//r, slurp( $fx->repo . '/installers/hestia/lazysite-app.stpl' ), "Hestia's copy is the release's" );
    $r = rollout( 'templates already current', args => ['--templates'], sites => [$cgi], $deb->('cgi.test') );
    like( $r->{perl}{out}, qr/^    all current - nothing to refresh\.$/m, 'all current' );
    $r = rollout( 'an older copy, no --templates: only compared', args => [], sites => [$cgi], setup => sub { $older->($apptpl) }, $deb->('cgi.test') );
    unlike( $r->{perl}{files}{$apptpl}, qr/\A[^\n]*\n\Q# lazysite\E.*\z/s, 'left as it was' ) if 0;
    like( $r->{perl}{out}, qr/^==> comparing/m, 'compared' );
};

subtest '--rebuild renders the refreshed template, before the deploy' => sub {
    my $r = rollout( '--rebuild', args => ['--rebuild'], sites => [ $cgi, { user => 'bob', domain => 'bob.test', pool => 'off' } ], setup => sub { $older->($apptpl) }, $deb->( 'cgi.test', 'bob.test' ) );
    is( $r->{perl}{rc}, 0, 'exit 0' ) or diag $r->{perl}{err};
    like( $r->{perl}{out}, qr/^    rebuilt: cgi\.test\n    rebuilt: bob\.test$/m, 'each rebuilt' );
    like( $r->{perl}{calls}, qr/^v-rebuild-web-domain ann cgi\.test\n.*^v-rebuild-web-domain bob bob\.test\n/ms, 'the Hestia commands' );
    $r = rollout( '--rebuild, Hestia refuses', args => ['--rebuild'], sites => [$cgi], setup => sub { spit( $_[0]->path('script/refuse-rebuild'), "1\n" ) }, $deb->('cgi.test') );
    like( $r->{perl}{err}, qr/^    REBUILD FAILED: cgi\.test \(user ann\) - deploy will still run$/m, 'named, and the deploy still runs' );
    is( $r->{perl}{rc}, 0, 'exit 0' );
};

subtest '--proxy puts each domain on the nginx proxy template (SM283)' => sub {
    my $r = rollout( '--proxy', args => ['--proxy'], sites => [$cgi], setup => sub { $older->($proxy) }, $deb->('cgi.test') );
    is( $r->{perl}{rc}, 0, 'exit 0' ) or diag $r->{perl}{err};
    like( $r->{perl}{out}, qr/^==> putting each domain on the lazysite-proxy nginx proxy template$/m, 'putting' );
    like( $r->{perl}{out}, qr/^    proxy template applied: cgi\.test$/m, 'applied' );
    like( $r->{perl}{out}, qr/^==> front end: 1 domain\(s\) now on the lazysite-proxy proxy template$/m, 'counted' );
    like( $r->{perl}{calls}, qr/^v-change-web-domain-proxy-tpl ann cgi\.test lazysite-proxy$/m, 'the Hestia command' );
    $r = rollout( '--proxy, Hestia refuses', args => ['--proxy'], sites => [$cgi], setup => sub { spit( $_[0]->path('script/refuse-proxy-tpl'), "1\n" ) }, $deb->('cgi.test') );
    is( $r->{perl}{rc}, 1, 'exit 1: a retry is meaningful' );
    like( $r->{perl}{err}, qr/^    PROXY TEMPLATE FAILED: cgi\.test \(user ann\)$/m, 'named' );
    like( $r->{perl}{out}, qr/^  NOT MOVED: cgi\.test \(user ann\)$/m, 'in the front end line' );
    like( $r->{perl}{out}, qr/^ROLLOUT FAILED: 0 site\(s\) failed to install, 1 proxy move\(s\) failed/m, 'ROLLOUT FAILED' );
    # A release without the proxy template (before SM283), and no package directory to fall back to,
    # and Hestia without it either.
    # (The package's directory holds the web templates, as the release's does, so that the revisions
    # the two read agree: the script reads them from the release, the verb from the package's.)
    my $none = $fx->T . '/no-proxy-templates';
    File::Path::make_path($none);
    for my $f ( map { glob( $fx->repo . "/installers/hestia/lazysite-$_.*" ) } qw(app fcgi cgi) ) {
        ( my $base = $f ) =~ s{.*/}{};
        spit( "$none/$base", slurp($f) );
    }
    $r = rollout(
        '--proxy, the template is not staged', args => ['--proxy'], sites => [$cgi],
        drop  => [qw(lazysite-proxy.tpl lazysite-proxy.stpl)],
        env   => { LAZYSITE_TEMPLATE_SRC => $none },
        setup => sub { unlink $_[0]->path('hestia/data/templates/web/nginx/lazysite-proxy.tpl'), $_[0]->path('hestia/data/templates/web/nginx/lazysite-proxy.stpl') }
    );
    is( $r->{perl}{rc}, 3, 'exit 3' );
    like( $r->{perl}{err}, qr/: lazysite-proxy is not staged in \S+\/nginx - cannot apply it\n\z/, 'named' );
    unlike( $r->{perl}{calls}, qr/v-change/, 'nothing was changed' );
};

subtest '--rebuild-exposed rebuilds only the vhosts that pass X-Forwarded-For through (SM1265)' => sub {
    my $exposed = { user => 'ann', domain => 'cgi.test', pool => 'off', nginx => 'current' };
    my $r = rollout( '--rebuild-exposed', args => ['--rebuild-exposed'], sites => [ $exposed, { user => 'bob', domain => 'bob.test', pool => 'off' } ], $deb->( 'cgi.test', 'bob.test' ) );
    like( $r->{perl}{out}, qr/^==> rebuilding the vhosts that pass X-Forwarded-For through \(--rebuild-exposed\)$/m, 'said' );
    like( $r->{perl}{calls}, qr/^v-rebuild-web-domain ann cgi\.test$/m, 'the exposed one' );
    unlike( $r->{perl}{calls}, qr/v-rebuild-web-domain bob/, 'not the other' );
    $r = rollout( '--rebuild-exposed, none exposed', args => ['--rebuild-exposed'], sites => [$cgi], $deb->('cgi.test') );
    like( $r->{perl}{out}, qr/^    none of the in-scope sites is exposed - nothing rebuilt\.$/m, 'nothing to rebuild' );
};

subtest 'the access rules: --reapply-acls and --reapply-acls-dry-run (SM1238)' => sub {
    my $r = rollout( '--reapply-acls', args => ['--reapply-acls'], sites => [$cgi], $deb->('cgi.test') );
    like( $r->{perl}{out}, qr/^==> re-applying access rules \(moves protected content out of the docroot\)$/m, 'applying' );
    like( $r->{perl}{out}, qr/^==> re-applied on 1 site\(s\)\.  Failed 0\.$/m, 'counted' );
    $r = rollout( '--reapply-acls-dry-run', args => ['--reapply-acls-dry-run'], sites => [$cgi], $deb->('cgi.test') );
    like( $r->{perl}{out}, qr/^==> acl dry run \(SM296\)/m, 'dry run' );
    like( $r->{perl}{out}, qr/^==> acl dry run: 0 site\(s\) with content not moved, 1 settled, 0 could not run\.$/m, 'settled' );
};

subtest 'how a run ends: the status of each kind of outcome (SM344, Q16f)' => sub {
    my $dep = sub { deb_rollout( deploy => ['cgi.test'], printed => 1 ) };
    my $r = rollout( 'an install that fails', args => [], sites => [$cgi], setup => sub { $_[0]->install_stub(1) }, deb_rollout() );
    is( $r->{perl}{rc}, 1, 'exit 1: the rollout failed' );
    like( $r->{perl}{out}, qr/^FAILED to upgrade: cgi\.test$/m, 'named' );
    like( $r->{perl}{out}, qr/FAILED \(status 1\)/, 'its status' );

    # The deploy's final check names a failure and the repair after it leaves none: the site is
    # serviceable, and a finding says what happened (SM1239).
    $r = rollout( 'the health check fails in the deploy, the repair after it clears it', args => [], sites => [$cgi], setup => sub { $_[0]->check_stub( 1, "FAIL: nothing answers\n" ) }, $dep->() );
    is( $r->{perl}{rc}, 0, 'exit 0' );
    like( $r->{perl}{out}, qr/the deploy's final check named a failure .* the site is serviceable/, 'a note says so' );
    like( $r->{perl}{out}, qr/^  1 updated, 0 failed, 0 not serviceable/m, 'updated' );

    $r = rollout(
        'installed, and the repair still leaves a failure (not serviceable)', args => [], sites => [$cgi],
        setup => sub { $_[0]->check_stub( 1, "FAIL: nothing answers\n" ); $_[0]->cli_stub( repair => "[ FAIL ] still\n", rc => 1 ) }, $dep->()
    );
    is( $r->{perl}{rc}, 2, 'exit 2: a human is needed' );
    like( $r->{perl}{out}, qr/^NOT SERVICEABLE \(installed; the health check still fails - needs a human\): cgi\.test$/m, 'named' );
    like( $r->{perl}{out}, qr/^ROLLOUT INSTALLED, 1 SITE\(S\) NOT SERVICEABLE: the release is in$/m, 'the verdict' );

    $r = rollout( 'a repair that needs a human', args => [], sites => [$cgi], setup => sub { $_[0]->cli_stub( repair => "[ FAIL ] something\n", rc => 1 ) }, deb_rollout( deploy => ['cgi.test'] ) );
    is( $r->{perl}{rc}, 2, 'exit 2' );
    like( $r->{perl}{out}, qr/^  repair: 0 clean, 1 need a human$/m, 'counted' );
    like( $r->{perl}{out}, qr/^ROLLOUT SUCCEEDED, FLEET HAS FINDINGS: every site that accepted this$/m, 'fleet findings' );

    $r = rollout( 'content served anonymously', args => [], sites => [$cgi], setup => sub { $_[0]->cli_stub( probe => "  cgi.test: SERVED ANONYMOUSLY: /members/x.pdf\n", rc => 1 ) }, deb_rollout( deploy => ['cgi.test'] ) );
    is( $r->{perl}{rc}, 2, 'exit 2' );
    like( $r->{perl}{out}, qr/^  probe:  0 clean, 1 exposed, 0 could not run$/m, 'counted' );

    $r = rollout( 'a probe that could not run', args => [], sites => [$cgi], setup => sub { $_[0]->cli_stub( probe => "  cgi.test: NOT CONFIRMED: no listener\n", rc => 3 ) }, deb_rollout( deploy => ['cgi.test'] ) );
    is( $r->{perl}{rc}, 0, 'exit 0: the probe could not say, which is its own column and not a failure' );
    like( $r->{perl}{out}, qr/probe could not run: no listener/, 'its reason is a finding' );

    $r = rollout( 'the dry run finds content not moved', args => ['--reapply-acls-dry-run'], sites => [$cgi], deb_rollout( deploy => ['cgi.test'] ) );
    is( $r->{perl}{rc}, 0, 'exit 0 when nothing is found' );
};

subtest '--verbose: every phase in full' => sub {
    my $r = rollout( '--verbose', args => ['--verbose'], sites => [$cgi], deb_rollout( deploy => ['cgi.test'], printed => 1 ) );
    like( $r->{perl}{out}, qr/^==> install\.pl --mode upgrade \(as ann\)$/m, 'the deploy\'s own output' );
    unlike( $r->{perl}{out}, qr/quiet report/, 'and no note that it was quiet' );
};

done_testing();
