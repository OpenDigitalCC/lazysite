#!/usr/bin/perl
#
# n975: a deploy after `remove` puts the domain back on.
#
# `remove` takes a Hestia domain off lazysite (the templates put back, the entry gone, the pool
# stopped) and leaves the docroot alone, engine included, and a record in
# /var/lib/lazysite/removed/DOMAIN. A later `deploy` that finds an engine, no entry and that record
# does everything a first deploy does to put the domain on, keeps the docroot's content and engine,
# and deletes the record (the Hestia lab, 3 December 2026: the second deploy left the domain off).
# An engine and no entry and no record is a site deployed before the registry existed: deployed as
# it always was, no template switch and no entry.
#
# Part one: both deploys (t/lib/DeployParity.pm fails on any difference) from an engine, no entry
# and a record. Part two: a domain that has an entry is as it was. Part three: engine, no entry, no
# record. Part four: deploy, remove (the record), deploy, remove on one domain, for each flow.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp);
use DeployWhole qw(init whole deb web_tpl $REG);
use TestHelper qw(repo_root run_child);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $ROOT = repo_root();
my $fx   = DeployParity->new;
DeployWhole::init($fx);

my $WC   = sub { $_[0]->path('hestia/data/users/siteuser/web.conf') };
my $PAGE = sub { $_[0]->doc . '/mine.md' };
my @A    = ( args => [qw(siteuser example.test)], deb( origin => 1, runtime => 1, pool_conf => 1 ) );

# The domain was on `default` / `default` before lazysite; the engine is in its docroot (the install
# marker is there), the operator's page is in the docroot, and there is no registry entry.
my $off = sub {
    my ($f) = @_;
    my $wc = $WC->($f);

    # The install and its verify are stand-ins (the fixture's tools/ is a link into the checkout, which a
    # real upgrade cannot copy over); the tests are about what the deploy does around them.
    $f->install_stub(0);
    spit( $f->path('script/install-verify-rc'), "0\n" );
    spit( $wc, slurp($wc) =~ s/PROXY_TPL='lazysite-proxy'/PROXY_TPL='default'/r );
    spit( $PAGE->($f), "---\ntitle: mine\n---\nThe operator's own page.\n" );
};

my $RECORD = 'var/lib/lazysite/removed/example.test';

subtest 'an engine, no entry and a removal record: both deploys put the domain back on' => sub {
    my $r = whole(
        'engine, no entry, record', @A,
        fixture => { site => 1, state => 1, tpl => "default", registry => "", conf => "update_channel: edge\n" },
        setup   => sub { $off->( $_[0] ); spit( $_[0]->path($RECORD), "removed=2026-12-03T10:00:00Z\nprior_template=default\nprior_proxy=default\nowner=siteuser\n" ) },
    );
    is( $r->{perl}{rc}, 0, 'installed' ) or diag $r->{perl}{err};
    like( $r->{perl}{out}, qr/^==> example\.test: lazysite was removed from it \(the engine is in the docroot, no registry entry\), so it is put back on$/m, 'the output names the state, in one line' );
    is( scalar( () = $r->{perl}{out} =~ /put back on/g ), 1, 'once' );
    ok( !exists $r->{perl}{files}{$RECORD}, 'the record is deleted once the entry is written' );
    like( $r->{perl}{files}{$REG}, qr/\Afile 0644\ndocroot=\S+\ncgibin=\S+\nowner=siteuser\nchannel=edge\npolicy=manual\nprior_template=default\nprior_proxy=default\npool=on\n\z/, 'the entry is written, with the prior templates and the pool; the channel is the site\'s' );
    like( $r->{perl}{calls}, qr/^v-change-web-domain-tpl siteuser example\.test lazysite-app yes\n/m, 'the web template is switched' );
    like( $r->{perl}{calls}, qr/^v-change-web-domain-proxy-tpl siteuser example\.test lazysite-proxy\n/m, 'and the proxy template' );
    is( web_tpl( $r->{perl} ), 'lazysite-fcgi', 'the pool is on: the domain is on the FastCGI template' );
    like( $r->{perl}{files}{'etc/lazysite/pools/example.test.conf'}, qr/\S/, 'the pool is prepared' );
    like( $r->{perl}{calls}, qr/^perl \S*install\.pl --mode upgrade /m, 'the engine is kept: the install is an upgrade, not a provision' );
    my $page = $r->{perl}{files}{'home/siteuser/web/example.test/public_html/mine.md'};
    like( $page, qr/The operator's own page\./, 'the docroot content is kept' );
};

subtest 'a domain with an entry is as it was' => sub {
    my $r = whole(
        'engine and entry', @A,
        fixture => { site => 1, state => 1, tpl => 'default', conf => "update_channel: edge\n", registry => "docroot=/x\ncgibin=/y\nowner=siteuser\nchannel=edge\npolicy=manual\n" },
        setup   => sub { $off->( $_[0] ) },
    );
    is( $r->{perl}{rc}, 0, 'installed' ) or diag $r->{perl}{err};
    unlike( $r->{perl}{out},   qr/put back on/,                   'no put-back line' );
    unlike( $r->{perl}{calls}, qr/^v-change-web-domain-tpl .* lazysite-app/m, 'the web template is not touched' );
    unlike( $r->{perl}{files}{$REG}, qr/prior_/, 'no prior_ key is added' );
    like( $r->{perl}{out}, qr/existing lazysite install - leaving the Hestia web template unchanged/, 'it says so' );
};

subtest 'an engine, no entry and no record (a site from before the registry): deployed as it always was' => sub {
    my $r = whole(
        'engine, no entry, no record', @A,
        fixture => { site => 1, state => 1, tpl => 'default', conf => "update_channel: edge\n", registry => '' },
        setup   => sub { $off->( $_[0] ) },
    );
    is( $r->{perl}{rc}, 0, 'installed' ) or diag $r->{perl}{err};
    unlike( $r->{perl}{out},   qr/put back on/, 'no put-back line' );
    unlike( $r->{perl}{calls}, qr/^v-change-web-domain-(?:proxy-)?tpl siteuser example\.test lazysite-(?:app|proxy)/m, 'no template is switched to lazysite\'s' );
    is( web_tpl( $r->{perl} ), 'default', 'the domain stays on its own template' );
    ok( !exists $r->{perl}{files}{$REG}, 'no entry is written' );
    like( $r->{perl}{out}, qr/existing lazysite install - leaving the Hestia web template unchanged/, 'the existing-site path, as before' );
};

# ---- deploy, remove, deploy, remove

my $remove = sub {
    my ($f) = @_;
    my $driver = $f->path('remove-driver.pl');
    spit( $driver, <<"DRV" );
use strict; use warnings;
\$0 = '$ROOT/tools/lazysite-hestia-domain.pl';
{ local \@ARGV = (); my \$rv = do '$ROOT/tools/lazysite-hestia-domain.pl'; die \$\@ if \$\@; }
{ no warnings qw(redefine once); *main::require_root = sub { return }; *main::first_existing = sub { return undef }; }
\@ARGV = ('example.test');
exit main::cmd_remove();
DRV
    my %env = $f->env;
    local @ENV{ keys %env } = values %env;
    return run_child( [ $^X, $driver ], label => 'remove' );
};

# Hestia's stand-in switches the proxy template in its record too, so what `remove` puts back shows.
my $proxy_stub = sub {
    my ($f) = @_;
    my $wc  = $WC->($f);
    my $log = $f->path('calls.log');
    spit( $f->path('hestia/bin/v-change-web-domain-proxy-tpl'),
        qq{#!/bin/bash\necho "v-change-web-domain-proxy-tpl \$*" >> '$log'\nsed -i "/^DOMAIN='\$2' /s/ PROXY_TPL='[^']*'/ PROXY_TPL='\$3'/" '$wc'\nexit 0\n}, 0755 );
};

my $proxy_of = sub { slurp( $WC->( $_[0] ) ) =~ /DOMAIN='example\.test' .* PROXY_TPL='([^']*)'/ ? $1 : '?' };
my $tpl_of   = sub { slurp( $WC->( $_[0] ) ) =~ /DOMAIN='example\.test' .* TPL='([^']*)'/ ? $1 : '?' };

for my $flow (qw(verb script)) {
    subtest "deploy, remove, deploy, remove on one domain ($flow)" => sub {

        # Cycle 1 is the domain's first deploy (no install marker, no entry); the install is a stand-in,
        # so the marker the real install leaves is written here once the first deploy is done.
        $fx->reset( site => 1, tpl => 'default', registry => '', hestia_tpl => 'all', conf => "update_channel: edge\n" );
        $off->($fx);
        $proxy_stub->($fx);
        $fx->check_stub( 0, "check (stand-in): ok\n" );
        my $run = $flow eq 'verb' ? 'run_verb' : 'run_script';
        my $ent = $fx->path($REG);
        for my $cycle ( 1, 2 ) {
            my $pid = $fx->standin_start('ok');
            my $r = $fx->$run( args => [qw(siteuser example.test)] );
            $fx->standin_stop($pid);
            is( $r->{rc}, 0, "deploy $cycle: installed" ) or diag $r->{err}, $r->{out};
            is( $tpl_of->($fx),   'lazysite-fcgi',   "deploy $cycle: the web template is lazysite's" );
            is( $proxy_of->($fx), 'lazysite-proxy', "deploy $cycle: and the proxy template" );
            ok( -f $ent, "deploy $cycle: there is an entry" );
            my $e = -f $ent ? slurp($ent) : '';
            like( $e, qr/^prior_template=default$/m, "deploy $cycle: it records the web template the domain had" );
            like( $e, qr/^prior_proxy=default$/m,    "deploy $cycle: and the proxy" );
            like( $e, qr/^pool=on$/m,                "deploy $cycle: and the pool" );
            ok( -f $fx->path('etc/lazysite/pools/example.test.conf'), "deploy $cycle: the pool conf is there" );
            if ( $cycle == 1 ) { unlike( $r->{out}, qr/put back on/, 'deploy 1: a first deploy, not a put-back' ) }
            else               { like( $r->{out}, qr/lazysite was removed from it .* so it is put back on/, 'deploy 2: says so' ) }
            ok( !-e $fx->path($RECORD), "deploy $cycle: no removal record is left" );
            ok( -f $PAGE->($fx), "deploy $cycle: the operator's page is there" );
            spit( $fx->lz . '/.install-state.json', "{}\n" ) unless -f $fx->lz . '/.install-state.json';

            my $d = $remove->($fx);
            is( $d->{status}, 0, "remove $cycle: exit 0" ) or diag $d->{err}, $d->{out};
            my $rec = -f $fx->path($RECORD) ? slurp( $fx->path($RECORD) ) : '';
            like( $rec, qr/\Aremoved=\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\nprior_template=default\nprior_proxy=default\nowner=siteuser\n\z/, "remove $cycle: the removal record is written" );
            is( ( stat $fx->path($RECORD) )[2] & 07777, 0644, "remove $cycle: mode 0644" );
            is( $tpl_of->($fx),   'default', "remove $cycle: the web template is put back" );
            is( $proxy_of->($fx), 'default', "remove $cycle: and the proxy template" );
            ok( !-e $ent, "remove $cycle: the entry is gone" );
            ok( !-e $fx->path('etc/lazysite/pools/example.test.conf'), "remove $cycle: and the pool conf" );
            like( slurp( $PAGE->($fx) ), qr/The operator's own page\./, "remove $cycle: the operator's page survives" );
            ok( -f $fx->lz . '/.install-state.json', "remove $cycle: the engine is still there" );
        }
    };
}

done_testing();
