#!/usr/bin/perl
# n986, n987: A WRITE THROUGH oomd RECORDS plan, plan-store, approve AND apply; THE PRUNE IS NOT IN IT.
#
# The endpoint timed one phase, `call`, around the whole engine call, so about 2.2
# seconds between oomd's plan answer and the approve request of a first write could
# not be placed (odoo/boomlab, 7 December 2026). The daemon path now enters, with
# the Lazysite::Timing stopwatch the endpoint already uses:
#
#   plan        oomd's `run` request
#   plan-store  the plan's folder, plan.json and meta.json
#   (prune)     n987: NOT inside the write; the endpoint prunes after its reply (t/unit/odoo/360)
#   approve     oomd's `approve` request
#   apply       oomd's `apply` request
#
# `apply: immediate` makes all four in one call; a plan that waits for its confirm
# makes plan and plan-store, and the confirm makes approve and apply. A read
# makes none of them. The REAL oomd runs here, as in t/unit/odoo/61.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root);
use OdooTest   qw(oom_or_skip bind quiet fake_shop);

BEGIN { oom_or_skip() }
use OdooDaemonTest qw(oomd_site oomd_env oomd_start oomd_stop oomd_up wait_until);
use Lazysite::Odoo  ();
use Lazysite::Timing ();
use Lazysite::Daemon::Service::Oomd ();

my $state = oomd_env();
my $d     = oomd_site();
$Lazysite::Odoo::DOCROOT = $d;
no warnings 'once';
$Lazysite::Odoo::TRANSPORT = fake_shop();

bind( $d, id => 'who', operation => 'oomd.pid', modes => 'public', params => 'e=echo' );
bind( $d, id => 'rename', operation => 'core.set', modes => 'authenticated', callers => 'staff',
    apply => 'immediate', params => 'id=id,title=set.name', fixed => 'model=res.partner' );
bind( $d, id => 'rename_later', operation => 'core.set', modes => 'authenticated', callers => 'staff',
    params => 'id=id,title=set.name', fixed => 'model=res.partner' );

my %STAFF = ( mode => 'authenticated', actor => 'alice', caps => { manage_connectors => 1 }, groups => ['staff'], ip => '192.0.2.7' );

my $svc = oomd_start( sub { Lazysite::Daemon::Service::Oomd::run( docroot => $d ) } );
ok( wait_until( sub { oomd_up($d) }, 30, $svc ), 'the real oomd is up' )
    or diag( 'oomd did not start: ' . Lazysite::Daemon::Service::Oomd::failure_reason($d) );

# The phases a block of work entered, as ( name => ms ), with the stopwatch begun first.
sub phases_of {
    my ($code) = @_;
    Lazysite::Timing::begin();
    my @r = quiet($code);
    Lazysite::Timing::finish();
    return ( { map { $_->[0] => $_->[1] } Lazysite::Timing::phases() }, $r[1] );
}

my @WRITE = qw(plan plan-store approve apply);    # n987: prune is no longer inside the write
my @ONE   = qw(plan-store run-apply);    # SM1588: the vendored oomd (boom 0.65) offers run-apply, so an immediate write is one request

subtest 'an apply: immediate write enters plan-store and run-apply, in the daemon' => sub {
    my ( $ph, $r ) = phases_of( sub {
            my ($b) = Lazysite::Odoo::find_binding('rename');
            Lazysite::Odoo::call( $b, { id => 1, title => 'Phased' }, %STAFF );
    } );
    ok( $r->{ok} && $r->{applied}, 'applied immediately' ) or diag explain $r;
    is( Lazysite::Odoo::last_via(), 'daemon', 'by the daemon' );
    for my $p (@ONE) {
        ok( defined $ph->{$p}, "the $p phase was recorded" ) or diag join ',', sort keys %$ph;
    }
    ok( !defined $ph->{prune}, 'and no prune phase: the write own wait holds none (n987)' ) or diag join ',', sort keys %$ph;
    my @order = map { $_->[0] } Lazysite::Timing::phases();
    ok( !defined $ph->{$_}, "and no separate $_ phase: it is one request" ) for qw(plan approve apply);
    is_deeply( [ grep { my $n = $_; grep { $_ eq $n } @ONE } @order ], [@ONE], 'in the order they happen' );
    Lazysite::Timing::operator(1);
    like( Lazysite::Timing::header_line(), qr/plan-store;dur=[\d.]+, run-apply;dur=[\d.]+/,
        'and the Server-Timing header names them' );
};

subtest 'a plan that waits records plan and plan-store; its confirm approve and apply' => sub {
    my $pid;
    my ( $ph, $r ) = phases_of( sub {
            my ($b) = Lazysite::Odoo::find_binding('rename_later');
            Lazysite::Odoo::call( $b, { id => 1, title => 'Later' }, %STAFF );
    } );
    ok( $r->{ok} && $r->{planned}, 'planned' ) or diag explain $r;
    ok( defined $ph->{$_}, "the plan recorded $_" ) for qw(plan plan-store);
    ok( !defined $ph->{$_}, "and not $_, which waits for the confirm" ) for qw(approve apply);

    my ( $ph2, $c ) = phases_of( sub { Lazysite::Odoo::confirm( $r->{plan}, %STAFF ) } );
    ok( $c->{ok} && $c->{applied}, 'confirmed' ) or diag explain $c;
    ok( defined $ph2->{$_}, "the confirm recorded $_" ) for qw(approve apply);
    ok( !defined $ph2->{$_}, "and not $_" ) for qw(plan plan-store);
};

subtest 'a read enters none of them' => sub {
    my ( $ph, $r ) = phases_of( sub {
            my ($b) = Lazysite::Odoo::find_binding('who');
            Lazysite::Odoo::call( $b, { e => 'x' }, mode => 'public', ip => '192.0.2.7' );
    } );
    ok( $r->{ok}, 'answered' ) or diag explain $r;
    ok( !defined $ph->{$_}, "no $_ phase" ) for @WRITE;
};

oomd_stop($svc);
done_testing;
