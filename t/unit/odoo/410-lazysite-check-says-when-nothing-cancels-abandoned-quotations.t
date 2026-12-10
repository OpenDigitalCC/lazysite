#!/usr/bin/perl
# SM1480 decision 7, ruling 372 (item 1): `lazysite check` SAYS WHEN A SHOP THAT MAKES QUOTATIONS HAS
# NOTHING THAT CANCELS THE ONES NOBODY PAYS FOR.
#
#   * the basket makes quotations (basket_binding_create is set) and no schedule entry runs an enabled
#     shop.abandoned binding: a WARN naming the binding and the schedule to make
#   * an entry runs it through a binding that is neither `credential: service` nor given a login of its own
#     (SM1161): a WARN, as Odoo refuses it `service-only` every day
#   * a service binding, or a scheduled login of its own, is an OK line
#   * a site with no basket binding is told nothing
#
# Sabotage: let the check call a connection binding fine (the second subtest goes red).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use OdooTest qw(oom_or_skip shop_ready bind write_conf);

BEGIN { oom_or_skip() }
use Lazysite::Odoo        ();
use Lazysite::Odoo::Check ();
use Lazysite::Handlers    ();

my ( $d, undef ) = shop_ready();

sub conf { write_conf( $d, odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection', odoo_allow_writes => 'true', odoo_packs => OdooTest::shop_namespace(), @_ ) }
sub schedule {
    my (@ids) = @_;
    no warnings 'once';
    local $Lazysite::Handlers::DOCROOT = $d;
    my ($ok, $why) = Lazysite::Handlers::write_schedule( [ map { { id => "run-$_", handler => $_, every => 86400, enabled => 'true', payload => {} } } @ids ] );
    die "schedule not written: $why" unless $ok;
}
sub said {
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $d;
    return grep { $_->{text} =~ /shop\.abandoned/ } @{ Lazysite::Odoo::Check::run( $d, "$d/lazysite" ) };
}

subtest 'a site with no basket says nothing' => sub {
    conf();
    schedule();
    is_deeply( [ said() ], [], 'nothing' );
};

subtest 'quotations and no entry that runs shop.abandoned is a WARN, and a binding with no way to run is another' => sub {
    conf( basket_binding_create => 'mk' );
    my @s = said();
    is( scalar @s, 1, 'one line' ) or diag explain \@s;
    is( $s[0]{level}, 'WARN', 'a WARN' );
    like( $s[0]{text}, qr/no schedule entry runs shop\.abandoned/, 'naming what is missing' );
    like( $s[0]{fix}, qr/credential service.*scheduled.*apply immediate.*86400/, 'and how to make it' );

    bind( $d, id => 'sweep-conn', operation => 'shop.abandoned', modes => 'scheduled', apply => 'immediate', fixed => 'days=30,limit=200' );
    schedule('sweep-conn');
    @s = said();
    is( scalar @s, 1, 'one line' ) or diag explain \@s;
    is( $s[0]{level}, 'WARN', 'a WARN' );
    like( $s[0]{text}, qr/'run-sweep-conn'.*'sweep-conn'.*neither credential service nor a scheduled login of its own.*service-only/, 'naming the entry and the binding, and Odoo\'s refusal' );
    like( $s[0]{fix}, qr/credential: service.*odoo-secret-set/, 'with both ways to cure it' );
};

subtest 'a service binding, or a scheduled login of its own, is an OK' => sub {
    conf( basket_binding_create => 'mk', odoo_service_login => 'shop-service', odoo_service_key_file => '/nonexistent/key' );
    bind( $d, id => 'sweep', operation => 'shop.abandoned', modes => 'scheduled', apply => 'immediate', credential => 'service', fixed => 'days=30,limit=200' );
    schedule('sweep');
    my @s = said();
    is( scalar @s, 1, 'one line' ) or diag explain \@s;
    is( $s[0]{level}, 'OK', 'an OK' );
    like( $s[0]{text}, qr/shop\.abandoned runs from the schedule: run-sweep/, 'naming the entry' );

    schedule('sweep-conn');
    {
        no warnings 'once';
        local $Lazysite::Odoo::DOCROOT = $d;
        require Lazysite::Odoo::Secret;
        local $Lazysite::Odoo::Secret::DOCROOT = $d;
        my $r = Lazysite::Odoo::_set_scheduled_key( q(sweep-conn), q(sweep-login), q(k3y-for-sweep) );
        ok( $r->{ok}, q(a login of its own is set for the connection binding) ) or diag explain $r;
    }
    @s = said();
    is( scalar @s, 1, 'one line' );
    is( $s[0]{level}, 'OK', 'with a login of its own the connection binding is an OK too' ) or diag explain \@s;
};

done_testing;
