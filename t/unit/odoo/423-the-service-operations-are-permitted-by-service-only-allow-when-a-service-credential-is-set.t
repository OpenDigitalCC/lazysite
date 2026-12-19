#!/usr/bin/perl
# SM1480 ruling 372 item 3: THE SERVICE OPERATIONS ARE PERMITTED BY `service_only_allow`, WRITTEN ONLY WHEN THE SITE
# HAS A SERVICE CREDENTIAL.
#
# boom 0.63 moves shop.abandoned, shop.guest_match, pay.link and shop.confirm_paid onto OOM's `service_only` path,
# and refuses each `refused/not-permitted` unless the ops config's `service_only_allow` names it (pay.settle alone is
# allowed by default). Before this change lazysite wrote the key nowhere, so a site on boom 0.63 would have had every
# one of them refused.
#
#   * one list names the four operations (and not pay.settle, which is allowed already), beside SERVICE_OPS
#   * the in-process ops config and the generated oomd config carry it when the site has a service credential, and
#     carry nothing when it has none (or its key file is one OOM may not use)
#   * an installed OOM before 0.63 does not know the key and would refuse it, so it is not written for one; the version is
#     the one installed NOW (the oomd service's own read), compared by component, and the vendored Config parses the text
#   * the REAL Odoo::Ops::Acting of the vendored boom (t/vendor/oom) refuses a service_only operation without the key
#     and runs it with the key: the in-process config lazysite builds is what makes the second happen
#
# Sabotage: leave service_only_allow_setting's `return () unless $has` out of Lazysite::Odoo (the no-credential subtest goes red);
# read the loaded $Odoo::Ops::Version::VERSION, not installed_version (the installed-now subtest goes red); drop
# shop.confirm_paid from Binding::service_only_allow (the list and the Acting subtests go red).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use OdooTest qw(oom_or_skip shop_ready);

BEGIN { oom_or_skip() }
use Lazysite::Odoo          ();
use Lazysite::Odoo::Binding ();
use Lazysite::Odoo::Daemon  ();
use Odoo::Ops::Config       ();
use Odoo::Ops::Context      ();
use Odoo::Ops::Acting       ();

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';

my $keydir = site_tempdir();
my $keyf   = "$keydir/service-credential";
{
    open my $fh, '>', $keyf or die $!;
    print {$fh} "SENTINEL-service-key\n";
    close $fh;
    chmod 0600, $keyf;
}
my %SVC  = ( odoo_service_login => 'shop-service', odoo_service_key_file => $keyf );
my @WANT = qw(pay.link shop.abandoned shop.confirm_paid shop.guest_match);

sub ctx_of {
    my ($d) = @_;
    my ($conn) = Lazysite::Odoo::connection();
    return Lazysite::Odoo::context( $conn, actor => 'test' );
}

subtest 'one list names the four operations, and not pay.settle' => sub {
    is( Lazysite::Odoo::Binding::service_only_allow(), join( ', ', sort @WANT ), 'shop.abandoned, shop.guest_match, pay.link and shop.confirm_paid' );
    ok( !( grep { $_ eq 'pay.settle' } split /, /, Lazysite::Odoo::Binding::service_only_allow() ), 'pay.settle is allowed by default and is not listed twice' );
    ok( $Lazysite::Odoo::Binding::SERVICE_OPS{$_}, "$_ is one a credential: service binding runs" ) for qw(shop.abandoned shop.guest_match pay.link);
    ok( !$Lazysite::Odoo::Binding::SERVICE_OPS{'shop.confirm_paid'}, 'shop.confirm_paid is run by the hand-off through a connection binding' );
};

subtest 'the in-process config carries it with a service credential and not without' => sub {
    my ($d) = shop_ready( conf => {%SVC} );
    my $cfg = ctx_of($d)->config;
    is( $cfg->get('service_only_allow'), join( ', ', sort @WANT ), 'a site with a service credential: service_only_allow is the list' );
    ok( defined $cfg->get('act_as_conf'), 'beside act_as_conf' );

    my ($d2) = shop_ready();
    $cfg = ctx_of($d2)->config;
    ok( !defined $cfg->get('service_only_allow'), 'a site with no service credential: nothing is written' );
    ok( !defined $cfg->get('act_as_conf'),        'as act_as_conf is not' );

    chmod 0640, $keyf;
    my ($d3) = shop_ready( conf => {%SVC} );
    $cfg = ctx_of($d3)->config;
    ok( !defined $cfg->get('service_only_allow'), 'a key file OOM may not use is no credential: nothing is written' );
    chmod 0600, $keyf;
};

subtest 'the generated oomd config carries it beside act_as, with a service credential only' => sub {
    my ($d) = shop_ready( conf => {%SVC} );
    my ( $text, $why ) = Lazysite::Odoo::Daemon::render_conf($d);
    ok( $text, 'rendered' ) or diag $why;
    like( $text, qr/^act_as = service$/m, 'act_as names the service credential' );
    my ($line) = $text =~ /^service_only_allow = (.*)$/m;
    is( $line, join( ', ', sort @WANT ), 'the whole list' );

    my ($d2) = shop_ready();
    ( $text, $why ) = Lazysite::Odoo::Daemon::render_conf($d2);
    ok( $text, 'rendered with no service credential' ) or diag $why;
    unlike( $text, qr/service_only_allow|act_as/, 'neither key is written' );
};

subtest 'a version is compared by component, so 0.100 is later than 0.63' => sub {
    my $at = sub { Lazysite::Odoo::version_at_least(@_) };
    ok( $at->( '0.63',    '0.63' ), '0.63 is at least 0.63' );
    ok( $at->( '0.65',    '0.63' ), '0.65 is' );
    ok( $at->( '0.100',   '0.63' ), '0.100 is: a decimal compare would say 0.1 is not' );
    ok( $at->( '1.0',     '0.63' ), '1.0 is' );
    ok( $at->( '0.63.1',  '0.63' ), '0.63.1 is' );
    ok( $at->( '9.99-test', '0.63' ), 'trailing words are ignored' );
    ok( !$at->( '0.62',   '0.63' ), '0.62 is not' );
    ok( !$at->( '0.9',    '0.63' ), '0.9 is not: 9 is less than 63' );
    ok( !$at->( '0',      '0.63' ), '0 is not' );
    ok( !$at->( 'abc',    '0.63' ), 'a word is not a version' );
    ok( !$at->( '',       '0.63' ), 'nor is nothing' );
    ok( !$at->( undef,    '0.63' ), 'nor undef' );
};

# The version is read where the oomd service reads it (Lazysite::Daemon::Service::Oomd::installed_version, which loads
# the file afresh), not from the copy a warm process loaded at its start: a package upgraded under it must be seen.
subtest 'the OOM version is the one installed now, not the one a warm process loaded' => sub {
    my ($d) = shop_ready( conf => {%SVC} );
    my $want = join( ', ', sort @WANT );

    # installed 0.62 on disk: no key, whatever a loaded copy says
    {
        no warnings 'once';
        local $Lazysite::Daemon::Service::Oomd::INSTALLED_VERSION = sub { '0.62' };
        local $Odoo::Ops::Version::VERSION = '0.65';    # the stale loaded copy is new
        ok( !defined ctx_of($d)->config->get('service_only_allow'), 'installed 0.62, loaded 0.65: no key in process' );
        my ( $text, undef ) = Lazysite::Odoo::Daemon::render_conf($d);
        unlike( $text, qr/service_only_allow/, 'and none in the oomd config' );
        like( $text, qr/^act_as = service$/m, 'act_as is as it was' );
    }

    # installed 0.63 on disk: the key, whatever a loaded copy says
    {
        no warnings 'once';
        local $Lazysite::Daemon::Service::Oomd::INSTALLED_VERSION = sub { '0.63' };
        local $Odoo::Ops::Version::VERSION = '0.62';    # the stale loaded copy is old
        is( ctx_of($d)->config->get('service_only_allow'), $want, 'installed 0.63, loaded 0.62: the key in process' );
        my ( $text, undef ) = Lazysite::Odoo::Daemon::render_conf($d);
        my ($line) = $text =~ /^service_only_allow = (.*)$/m;
        is( $line, $want, 'and in the oomd config' );
    }

    # installed 0.100: later than 0.63
    {
        no warnings 'once';
        local $Lazysite::Daemon::Service::Oomd::INSTALLED_VERSION = sub { '0.100' };
        is( ctx_of($d)->config->get('service_only_allow'), $want, 'installed 0.100: the key' );
    }

    # nothing installed: no key
    {
        no warnings 'once';
        local $Lazysite::Daemon::Service::Oomd::INSTALLED_VERSION = sub { undef };
        ok( !defined ctx_of($d)->config->get('service_only_allow'), 'no version found: no key' );
    }
};

# What oomd will read: the vendored boom's own Config parses the generated text, with the key (OOM 0.65) or without it (0.62).
subtest 'the vendored Odoo::Ops::Config parses the generated oomd config with and without the key' => sub {
    my ($d) = shop_ready( conf => {%SVC} );
    my @extra = qw(credentials act_as workers socket log);
    my $n     = 0;
    my $parse = sub {
        my ($text) = @_;
        my $f = "$keydir/oomd-" . ( ++$n ) . '.conf';
        open my $fh, '>', $f or die $!;
        print {$fh} $text;
        close $fh;
        chmod 0600, $f;
        my ( $cfg, $extra ) = eval { Odoo::Ops::Config->load_with_extra( $f, @extra ) };
        return ( $cfg, $extra, "$@" );
    };
    for my $case ( [ '0.65', 1 ], [ '0.62', 0 ] ) {
        my ( $v, $has ) = @$case;
        no warnings 'once';
        local $Lazysite::Daemon::Service::Oomd::INSTALLED_VERSION = sub { $v };
        my ( $text, $why ) = Lazysite::Odoo::Daemon::render_conf($d);
        ok( $text, "$v: rendered" ) or diag $why;
        my ( $cfg, $extra, $err ) = $parse->($text);
        ok( $cfg, "$v: the vendored Config parses it" ) or diag $err;
        next unless $cfg;
        is( $cfg->get('service_only_allow'), ( $has ? join( ', ', sort @WANT ) : undef ), $has ? "$v: the key is read" : "$v: there is no key" );
        is( $extra->{act_as}, 'service', "$v: act_as is read as daemon-only" );
    }
};

# The test that would have caught the gap: the vendored boom's own Acting, not a copy of its rule.
subtest 'the real Odoo::Ops::Acting refuses a service_only operation without the key and runs it with it' => sub {
    require Odoo::Ops::Acting;
    my ($d) = shop_ready( conf => {%SVC} );
    my $ctx = ctx_of($d);
    my $src = eval { Odoo::Ops::Acting->require_service( $ctx, 'shop.confirm_paid', service_only => 1 ) };
    ok( $src, 'the service credential it acts with is found (act_as_conf)' ) or diag "$@";

    for my $name (@WANT) {
        ok( eval { Odoo::Ops::Acting->service_only_allowed( $ctx, $name ); 1 }, "$name is permitted by the config lazysite builds" ) or diag "$@";
    }

    # the same config without the key: what lazysite wrote before this change
    require Odoo::Ops::Config;
    my $bare = Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( url => 'http://odoo.invalid', db => 'x', login => 'l', credential => 'file',
            api_key_file => $keyf, act_as_conf => $ctx->config->get('act_as_conf') ), actor => 'test', retries => [0], cache => 0 );
    for my $name (@WANT) {
        eval { Odoo::Ops::Acting->service_only_allowed( $bare, $name ); 1 };
        my $e = $@;
        is( ref $e && $e->can('code') ? $e->code : ( ref $e ? ( $e->{code} // '' ) : "$e" ), 'not-permitted', "$name without service_only_allow: refused not-permitted" );
    }
    ok( eval { Odoo::Ops::Acting->service_only_allowed( $bare, 'pay.settle' ); 1 }, 'while pay.settle, the default, is permitted either way' );
};

done_testing;
