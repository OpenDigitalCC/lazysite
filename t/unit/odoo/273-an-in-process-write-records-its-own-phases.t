#!/usr/bin/perl
# n986, n987: THE IN-PROCESS PATH RECORDS plan, plan-store, approve AND apply TOO; THE PRUNE IS NOT IN IT.
#
# t/unit/odoo/272 proves the daemon path. With no daemon the engine runs the
# operation itself - the plan is the operation's own run, the plan folder is
# written here, and the approval and the apply are OOM's Runner's - and the same five
# phases are entered, so a site without oomd reads its write the same way
# (Lazysite::Timing, the stopwatch the endpoint already uses):
#
#   an `apply: immediate` binding enters plan, plan-store, approve, apply;
#   a plan that waits enters plan, plan-store, and its confirm approve, apply;
#   a read enters none.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use OdooTest qw(oom_or_skip shop_ready bind quiet);

BEGIN { oom_or_skip() }
use Lazysite::Odoo   ();
use Lazysite::Timing ();

my ( $d, $fake ) = shop_ready( shop => { records => { 'x.basket' => [] } } );
bind( $d, id => 'add', operation => 'shop.add', modes => 'public', apply => 'immediate',
    params => 'product=product, qty=qty', visitor_param => 'basket_key' );
bind( $d, id => 'staff-add', operation => 'shop.add', modes => 'authenticated', callers => 'staff',
    params => 'product=product', fixed => 'basket_key=counter' );
bind( $d, id => 'list', operation => 'shop.products', modes => 'public', params => 'n=limit' );

my %STAFF = ( mode => 'authenticated', actor => 'sam', groups => ['staff'] );
my @WRITE = qw(plan plan-store approve apply);    # n987: prune is no longer inside the write

# The phases a block of work entered, as ( name => ms ), the stopwatch begun first.
sub phases_of {
    my ($code) = @_;
    Lazysite::Timing::begin();
    my @r = quiet($code);
    Lazysite::Timing::finish();
    return ( { map { $_->[0] => $_->[1] } Lazysite::Timing::phases() }, $r[1] );
}

# SM1576: the phases of what a read pays and a stored path does not. The first read in a process
# loads OOM in full and builds the registry; a second finds the registry held. With no stopwatch
# begun, neither phase is recorded.
subtest 'a read that loads OOM and builds the registry says so' => sub {
    my ($b) = Lazysite::Odoo::find_binding('list');
    my @none = quiet( sub { Lazysite::Odoo::call( $b, {}, mode => 'public', ip => '192.0.2.7' ) } );
    ok( $none[1]{ok}, 'a call with no stopwatch is answered' ) or diag explain \@none;
    is_deeply( [ Lazysite::Timing::phases() ], [], '...and no phase name is recorded: the stopwatch was never begun' );
    my ( $ph, $r ) = phases_of( sub { Lazysite::Odoo::call( $b, {}, mode => 'public', ip => '192.0.2.7' ) } );
    ok( $r->{ok}, 'answered' ) or diag explain $r;
    ok( defined $ph->{'oom-load'}, 'the oom-load phase is recorded' ) or diag join ',', sort keys %$ph;
    ok( !defined $ph->{registry}, 'and no registry phase once the registry is held (the first call built it; t/unit/odoo/73 proves the phase where it is built)' ) or diag join ',', sort keys %$ph;
};

subtest 'an apply: immediate write enters all five' => sub {
    my ( $ph, $r ) = phases_of( sub {
            my ($b) = Lazysite::Odoo::find_binding('add');
            Lazysite::Odoo::call( $b, { product => 1, qty => 2 }, mode => 'public', visitor_key => 'a' x 64, ip => '192.0.2.7' );
    } );
    ok( $r->{ok} && $r->{applied}, 'applied in the request' ) or diag explain $r;
    is( Lazysite::Odoo::last_via(), 'in-process', 'by this process' );
    for my $p (@WRITE) {
        ok( defined $ph->{$p}, "the $p phase was recorded" ) or diag join ',', sort keys %$ph;
    }
    ok( !defined $ph->{prune}, 'and no prune phase: the write own wait holds none (n987)' ) or diag join ',', sort keys %$ph;
    my @order = map { $_->[0] } Lazysite::Timing::phases();
    is_deeply( [ grep { my $n = $_; grep { $_ eq $n } @WRITE } @order ], [@WRITE], 'in the order they happen' );
};

subtest 'a plan that waits, and its confirm' => sub {
    my ( $ph, $r ) = phases_of( sub {
            my ($b) = Lazysite::Odoo::find_binding('staff-add');
            Lazysite::Odoo::call( $b, { product => 1 }, %STAFF, strict => 1 );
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
            my ($b) = Lazysite::Odoo::find_binding('list');
            Lazysite::Odoo::call( $b, {}, mode => 'public', ip => '192.0.2.7' );
    } );
    ok( $r->{ok}, 'answered' ) or diag explain $r;
    ok( !defined $ph->{$_}, "no $_ phase" ) for @WRITE;
};

done_testing;
