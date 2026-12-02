#!/usr/bin/perl
#
# n960 / SM1540 step 3 (ruling 358): THE DEB'S ROLLOUT DOES WHAT THE UPDATER DOES, THE TABLE.
#
# The whole updater and the whole `rollout` verb, each run from the same host (see
# t/tools/886 for how, and for what the deb does differently by design), with --list: the run that
# finds the sites, says which this release is for and what each runs, and stops having changed
# nothing. The host has a site on the CGI template, a pooled site, a site whose update channel
# refuses the release, a domain with a marker and a template moved away (excluded), a domain on the
# template with no registered site (SM1537, an orphan), and a site with a stale vhost.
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

my @host = (
    { user => 'ann', domain => 'cgi.test' },
    { user => 'bob', domain => 'pool.test', tpl => 'lazysite-fcgi', pool => 'on' },
    { user => 'cat', domain => 'stable.test', conf => "update_channel: stable\n", version => '0.16.0' },
    { user => 'dan', domain => 'moved.test', tpl => 'default' },
    { user => 'eve', domain => 'orphan.test', registry => '' },
    { user => 'fay', domain => 'stale.test', vhost => 'stale', version => '0.15.2' },
);
my $out_of_scope = sub { $_[0]->channel_check_stub( 3, domain => 'stable.test' ) };

subtest 'the table of a host with every kind of candidate' => sub {
    my $r = rollout( '--list', args => ['--list'], sites => \@host, setup => $out_of_scope, deb_rollout( hint => 1 ) );
    is( $r->{perl}{rc}, 0, 'exit 0: --list changes nothing' ) or diag $r->{perl}{err};
    like( $r->{perl}{out}, qr/^==> lazysite fleet update to \S+$/m, 'the heading' );
    like( $r->{perl}{out}, qr/^  6 candidate\(s\): 3 in scope, 1 out of scope, 1 excluded, 1 orphaned$/m, 'the counts' ) or diag $r->{perl}{out};
    like( $r->{perl}{out}, qr/^\s+stable\.test .* out of scope$/m, 'a site its channel refuses' );
    like( $r->{perl}{out}, qr/^\s+moved\.test .* excluded \(not on lazysite-app\)$/m, 'a domain off the template' );
    like( $r->{perl}{out}, qr/^\s+orphan\.test .* orphaned \(on the lazysite template, no registered site\)$/m, 'an orphan' );
    like( $r->{perl}{out}, qr/^\s+stale\.test .* rebuild\b/m, 'a stale vhost is said to need a rebuild' );
    like( $r->{perl}{out}, qr/^  Excluded: re-set the template or remove the stale marker to reconcile \(lazysite-hestia-domain rollout --list shows each\)\.$/m, 'the hint, its own' );
    unlike( $r->{perl}{calls}, qr/^v-(?:rebuild|change)/m, 'no Hestia command ran' );
};

subtest 'every site in scope, and none' => sub {
    my $r = rollout( '--list, every site in scope', args => ['--list'], sites => [ @host[ 0, 1 ] ] );
    like( $r->{perl}{out}, qr/^  2 candidate\(s\): 2 in scope, 0 out of scope, 0 excluded, 0 orphaned$/m, 'two' );
    $r = rollout( 'no site accepts this release', args => [], sites => [ $host[2] ], setup => $out_of_scope );
    is( $r->{perl}{rc}, 0, 'exit 0' );
    like( $r->{perl}{out}, qr/^==> no site on this host accepts this release\. Nothing to do\.$/m, 'nothing to do' );
    $r = rollout( 'only an orphan: the finding is still reported', args => [], sites => [ @host[ 2, 4 ] ], setup => $out_of_scope );
    is( $r->{perl}{rc}, 0, 'exit 0' );
    like( $r->{perl}{out}, qr/orphan\.test\t?.*orphaned/s, 'named' );
};

subtest '--force-security forces a channel-refused site in, when the release declares itself security-critical' => sub {
    my $crit = '{"version": "0.17.12", "security_critical": true}';
    my $r = rollout( '--force-security, --list', args => [qw(--force-security --list)], sites => [ @host[ 0, 2 ] ], manifest => $crit,
        setup => sub { $_[0]->channel_check_stub( 3, domain => 'stable.test' ); $_[0]->channel_check_stub( 0, domain => 'stable.test', force => 1 ) } );
    like( $r->{perl}{out}, qr/^  Forced in \(--force-security; the release declares security_critical\): stable\.test$/m, 'forced in' );
    like( $r->{perl}{out}, qr/in scope \(forced: security release\)/, 'the row says so' );
    $r = rollout( '--force-security, install.pl does not hold the override', args => [qw(--force-security --list)], sites => [ @host[ 0, 2 ] ], manifest => $crit,
        setup => sub { $_[0]->channel_check_stub( 3, domain => 'stable.test' ); $_[0]->channel_check_stub( 2, domain => 'stable.test', force => 1 ) } );
    like( $r->{perl}{out}, qr/1 out of scope/, 'it stays out' );
};

done_testing();
