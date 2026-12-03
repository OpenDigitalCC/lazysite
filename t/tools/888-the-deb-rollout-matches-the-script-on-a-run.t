#!/usr/bin/perl
#
# n960 / SM1540 step 3 (ruling 358): THE DEB'S ROLLOUT DOES WHAT THE UPDATER DOES, THE WHOLE RUN.
#
# The whole updater and the whole `rollout` verb, each run from the same host (see t/tools/886 for
# how, and for what the deb does differently by design), updating the sites: each site's deploy,
# the repair and the probe, the summary and the exit status. The per-site deploy is the one place
# where the two are not the same code: the script runs lazysite-hestia-deploy.sh, the verb its own
# deploy in a child process. What that shows in a run is declared once, in t/lib/DeployWhole.pm
# (deb_rollout, deploy): the install-origin marker the first deploy writes and says so, the runtime
# units the package ships, the conf headers that name the flow, and the line that says how to rerun
# the deploy.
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

# The rollout updates a site TO the release this tree is: its VERSION, never a literal. The
# release gate writes the next VERSION into its stage before the suite runs, so a literal here
# held on main and failed the gate (0.17.12). FROM is the fixture's installed version.
( my $TO = slurp("$FindBin::Bin/../../VERSION") ) =~ s/\s+\z//;
my $TO_RE = quotemeta $TO;

# A site on the CGI template: its pool is switched off, so the deploy leaves it on plain CGI.
my $cgi = { user => 'ann', domain => 'cgi.test', pool => 'off' };

subtest 'a host with a CGI site: updated, repaired and probed' => sub {
    my $r = rollout( 'one CGI site', args => [], sites => [$cgi], deb_rollout( deploy => ['cgi.test'] ) );
    is( $r->{perl}{rc}, 0, 'exit 0' ) or diag $r->{perl}{err};
    like( $r->{perl}{out}, qr/^  cgi\.test +ann +0\.17\.11 +stable +inside +current +in scope$/m, 'in the table' );
    like( $r->{perl}{out}, qr/^  cgi\.test +0\.17\.11 +$TO_RE +\S+ +current +updated$/m, 'updated in the summary' ) or diag $r->{perl}{out};
    like( $r->{perl}{out}, qr/^  1 updated, 0 failed, 0 not serviceable, 0 skipped, 0 out of scope, 0 excluded, 0 orphaned$/m, 'counted' );
    like( $r->{perl}{out}, qr/^  repair: 1 clean, 0 need a human$/m, 'repaired' );
    like( $r->{perl}{out}, qr/^  probe:  1 clean, 0 exposed, 0 could not run$/m, 'probed' );
    like( $r->{perl}{calls}, qr/lazysite-cli\.pl repair --domain cgi\.test\n.*lazysite-cli\.pl probe --domain cgi\.test\n/s, 'repair, then probe, for the one site' );
};

# A pooled site: Hestia's template is lazysite-fcgi and its registry entry says pool=on; the pool
# is the stand-in's, on the fixture's own domain.
my $pooled = { user => 'siteuser', domain => 'example.test', tpl => 'lazysite-fcgi', pool => 'on' };

subtest 'a pooled site: updated, the pool restarted on the new release' => sub {
    my $r = rollout(
        'one pooled site', args => [], sites => [$pooled], standin => 'ok',
        setup => sub { $_[0]->set_active('lazysite@example.test.service') },
        deb_rollout( deploy => ['example.test'], pool_conf => ['example.test'] )
    );
    is( $r->{perl}{rc}, 0, 'exit 0' ) or diag $r->{perl}{err};
    like( $r->{perl}{out}, qr/^  1 updated, 0 failed/m, 'updated' );
    like( $r->{perl}{calls}, qr/^systemctl restart lazysite\@example\.test\.service$/m, 'its pool was restarted' );
};

subtest 'a site whose deploy fails with status 6: installed, serving on lazysite-app, the pool did not start' => sub {
    my $r = rollout( 'status 6', args => [], sites => [ { user => 'ann', domain => 'cgi.test' } ], deb_rollout( deploy => ['cgi.test'], printed => 1, pool_conf => ['cgi.test'] ) );
    is( $r->{perl}{rc}, 1, 'exit 1: the rollout failed, a retry is meaningful' );
    like( $r->{perl}{out}, qr/^--- cgi\.test: FAILED \(status 6\), full output ---$/m, 'its whole output is printed' );
    like( $r->{perl}{out}, qr/^  cgi\.test +0\.17\.11 +$TO_RE +\S+ +current +FAILED \(status 6\)$/m, 'FAILED (status 6) in the summary' );
    like( $r->{perl}{out}, qr/^FAILED to upgrade: cgi\.test$/m, 'named' );
    like( $r->{perl}{out}, qr/^ROLLOUT FAILED: 1 site\(s\) failed to install, 0 proxy move\(s\) failed, 0 template refresh\(es\) failed\.$/m, 'ROLLOUT FAILED' );
    like( $r->{perl}{out}, qr/^  repair: 1 clean/m, 'the repair still ran: a site\'s failure does not stop the run' );
};

subtest 'an orphaned template domain (SM1537) is listed, never installed' => sub {
    my $r = rollout( 'an orphan beside a site', args => [], sites => [ $cgi, { user => 'eve', domain => 'orphan.test', registry => '' } ], deb_rollout( deploy => ['cgi.test'] ) );
    like( $r->{perl}{out}, qr/^  2 candidate\(s\): 1 in scope, 0 out of scope, 0 excluded, 1 orphaned$/m, 'counted' );
    like( $r->{perl}{out}, qr/^  1 updated, 0 failed, 0 not serviceable, 0 skipped, 0 out of scope, 0 excluded, 1 orphaned$/m, 'in the summary' );
    like( $r->{perl}{out}, qr/^  orphan\.test +0\.17\.11 +- +- +- +orphaned \(on the lazysite template, no registered site\)$/m, 'a row of its own' );
    like( $r->{perl}{out}, qr/orphaned \(on the lazysite template, no registered site\) - its site was deleted/, 'a finding with the Hestia remedy' );
    unlike( $r->{perl}{calls}, qr/orphan\.test|\beve\b/, 'nothing was run for it' );
    is( $r->{perl}{rc}, 0, 'exit 0: an orphan is reported, not a failure of the rollout' );
};

subtest 'a stale vhost (SM1510) is said, and --rebuild renders it again' => sub {
    my $stale = { user => 'ann', domain => 'cgi.test', pool => 'off', vhost => 'stale' };
    my $r = rollout( 'a stale vhost', args => [], sites => [$stale], deb_rollout( deploy => ['cgi.test'] ) );
    like( $r->{perl}{out}, qr/^  cgi\.test +ann +\S+ +stable +inside +rebuild +in scope$/m, 'the table says rebuild' );
    like( $r->{perl}{out}, qr/^  vhost:  1 site\(s\) render an older template/m, 'and the summary' );
    $r = rollout( 'a stale vhost, --rebuild', args => ['--rebuild'], sites => [$stale], deb_rollout( deploy => ['cgi.test'] ) );
    like( $r->{perl}{out}, qr/^==> rebuilding vhosts \(picks up the refreshed template\)$/m, 'rebuilding' );
    like( $r->{perl}{out}, qr/^    rebuilt: cgi\.test$/m, 'rebuilt' );
    like( $r->{perl}{calls}, qr/^v-rebuild-web-domain ann cgi\.test$/m, 'the Hestia command' );
};

done_testing();
