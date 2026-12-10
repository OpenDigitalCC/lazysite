#!/usr/bin/perl
# SM1480 decision 7, ruling 372 (items 1 and 2): A BINDING WITH `credential: service` RUNS AS THE SERVICE
# LOGIN, AND shop.abandoned RUNS FROM THE SCHEDULE THROUGH ONE.
#
# boom 0.62's shop.abandoned, shop.guest_match and pay.link run as the service login and refuse a portal or
# public login `service-only`. lazysite's connection login is a portal user. OOM takes another login for a
# call as lazysite's own scheduled and grant logins already show: a context built with that login and the
# path of its key file (in process), or the label of one of the daemon's credentials (through oomd). The
# service login is that, with the key file the site already holds for SM1538.
#
# On the fixture LazysiteTest::OdooOps::ShopAbandoned (the vendored OOM is 0.44 and has no shop pack):
#   * a binding for shop.abandoned saves with only fixed fields in `scheduled` mode, and not as public or
#     authenticated; a service binding for another operation, or one that does not apply at once, is refused
#   * run as the connection login the answer is `refused/service-only`; the same call as a service binding is
#     run as the service login, with the service key file, and applies
#   * a site with no service login refuses the call by name and nothing reaches Odoo
#   * `days` and `limit` outside the pack's bounds reach no change
#   * the answer's counts reach one log line, and the line holds no partner name
#   * through oomd the request names the label the generated config gives the service credential
#
# Sabotage: let a service binding run as the connection login (the second subtest goes red).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use OdooTest qw(oom_or_skip shop_ready bind quiet);

BEGIN { oom_or_skip() }
use Lazysite::Odoo           ();
use Lazysite::Odoo::Binding  ();
use Lazysite::Odoo::Daemon   ();
use Lazysite::Odoo::Abandoned ();
use LazysiteTest::OdooOps::ShopAbandoned ();

my $keydir = site_tempdir();
my $keyf   = "$keydir/service-credential";
{
    open my $fh, '>', $keyf or die $!;
    print {$fh} "SENTINEL-service-key\n";
    close $fh;
    chmod 0600, $keyf;
}
my %SVC = ( odoo_service_login => 'shop-service', odoo_service_key_file => $keyf );
my ( $d, $fake ) = shop_ready( conf => {%SVC} );
$LazysiteTest::OdooOps::ShopAbandoned::STAFF = 'shop-service';

bind( $d, id => 'sweep', operation => 'shop.abandoned', modes => 'scheduled', apply => 'immediate', credential => 'service', fixed => 'days=30,limit=200' );
bind( $d, id => 'sweep-conn', operation => 'shop.abandoned', modes => 'scheduled', apply => 'immediate', fixed => 'days=30,limit=200' );

sub parse { my (%o) = @_; return Lazysite::Odoo::Binding::parse( { id => 'b', %o } ) }
sub run_as {
    my ($id) = @_;
    my ( $log, $r ) = quiet( sub {
            my ( $b, $why ) = Lazysite::Odoo::find_binding($id);
            return { ok => 0, kind => 'lookup', error => $why } unless $b;
            return Lazysite::Odoo::call( $b, {}, mode => 'scheduled', ip => '' );
    } );
    return ( $r, $log );
}
sub seen { return scalar @LazysiteTest::OdooOps::ShopAbandoned::SEEN }

subtest 'the binding saves for the operations that run as the service login, in the modes that fit' => sub {
    my ( $b, $why ) = parse( operation => 'shop.abandoned', modes => 'scheduled', apply => 'immediate', credential => 'service', fixed => 'days=30,limit=200' );
    ok( $b, 'shop.abandoned, scheduled, immediate, with only fixed fields' ) or diag $why;
    is( $b->{credential}, 'service', 'and says it runs as the service login' );
    for my $m (qw(public authenticated)) {
        ( $b, $why ) = parse( operation => 'shop.abandoned', modes => $m, apply => 'immediate', credential => 'service' );
        ok( !$b, "as $m: refused" );
        like( $why, qr/run by the schedule/, 'naming the schedule' );
    }
    ( $b, $why ) = parse( operation => 'shop.abandoned', modes => 'scheduled', apply => 'confirm', credential => 'service' );
    like( $why, qr/applies at once/, 'with apply: confirm: refused, there is no person to confirm' );
    ( $b, $why ) = parse( operation => 'shop.line', modes => 'public', apply => 'immediate', credential => 'service' );
    like( $why, qr/credential service is for pay\.link, shop\.abandoned, shop\.guest_match/, 'for another operation: refused, naming the three' );
    ( $b, $why ) = parse( operation => 'shop.guest_match', modes => 'public', apply => 'immediate', credential => 'service' );
    ok( $b, 'shop.guest_match answers a request, as public' ) or diag $why;
    ( $b, $why ) = parse( operation => 'pay.link', modes => 'scheduled', apply => 'immediate', credential => 'service' );
    like( $why, qr/answers a request/, 'pay.link is not scheduled' );
    ( $b, $why ) = parse( operation => 'shop.abandoned', modes => 'scheduled', credential => 'root' );
    like( $why, qr/connection, session or service/, 'an unknown credential is named' );
};

subtest 'run as the connection login it is refused service-only; as a service binding it runs as the service login' => sub {
    @LazysiteTest::OdooOps::ShopAbandoned::ORDERS = ( { id => 7, name => 'S00007', partner => 'Mrs Private Person' }, { id => 8, name => 'S00008', partner => 'Mr Other', changed => 1 } );
    @LazysiteTest::OdooOps::ShopAbandoned::SEEN   = ();
    my ( $r, $log ) = run_as('sweep-conn');
    ok( !$r->{ok}, 'a connection binding is not run' ) or diag explain $r;
    is( $r->{kind}, 'refused', 'refused' );
    is( ( $r->{code} // '' ) . ( $r->{error} // '' ) =~ /service-only|service login/ ? 1 : 0, 1, 'as service-only' ) or diag explain $r;
    is( $LazysiteTest::OdooOps::ShopAbandoned::SEEN[0]{login}, 'site-connection', 'it ran as the connection login' );

    @LazysiteTest::OdooOps::ShopAbandoned::SEEN = ();
    ( $r, $log ) = run_as('sweep');
    ok( $r->{ok} && $r->{applied}, 'the service binding applies' ) or diag explain $r;
    my $s = $LazysiteTest::OdooOps::ShopAbandoned::SEEN[0];
    is( $s->{login},    'shop-service', 'as the service login' );
    is( $s->{key_file}, $keyf,          'with the service key file' );
    is( $s->{days},     30,             'days 30' );
    is( $s->{limit},    200,            'limit 200' );
    is( scalar @{ $r->{result}{changes} }, 2, 'one change for each order' );
};

subtest 'a site with no service login refuses the call by name, and Odoo is not asked' => sub {
    my ( $d2, undef ) = shop_ready();
    bind( $d2, id => 'sweep', operation => 'shop.abandoned', modes => 'scheduled', apply => 'immediate', credential => 'service' );
    @LazysiteTest::OdooOps::ShopAbandoned::SEEN = ();
    my ( $r, $log ) = run_as('sweep');
    ok( !$r->{ok}, 'refused' );
    is( $r->{kind}, 'config', 'as a setting' );
    like( $r->{error}, qr/odoo_service_login and odoo_service_key_file/, 'naming both settings' );
    is( seen(), 0, 'and nothing was run' );
    };

subtest 'days and limit outside the pack\'s bounds apply nothing' => sub {
    my ( $d3, undef ) = shop_ready( conf => {%SVC} );
    @LazysiteTest::OdooOps::ShopAbandoned::ORDERS = ( { id => 7, name => 'S00007' } );
    for my $f ( 'days=0,limit=200', 'days=30,limit=0', 'days=30,limit=1001' ) {
        bind( $d3, id => 'bad', operation => 'shop.abandoned', modes => 'scheduled', apply => 'immediate', credential => 'service', fixed => $f );
        my ( $r, undef ) = run_as('bad');
        ok( !$r->{ok} || !$r->{applied}, "$f: nothing applied" ) or diag explain $r;
        is( $r->{kind}, 'invalid', "$f: refused as a usage error" ) or diag explain $r;
    }
};

subtest 'the answer\'s counts reach one log line and the line holds no partner name' => sub {
    my ( $d4, undef ) = shop_ready( conf => {%SVC} );
    bind( $d4, id => 'sweep', operation => 'shop.abandoned', modes => 'scheduled', apply => 'immediate', credential => 'service', fixed => 'days=30,limit=200' );
    @LazysiteTest::OdooOps::ShopAbandoned::ORDERS = (
        { id => 7, name => 'S00007', partner => 'Mrs Private Person' },
        { id => 8, name => 'S00008', partner => 'Mr Other Customer', changed => 1 },
        { id => 9, name => 'S00009', partner => 'Ms Third' },
    );
    my $log = '';
    open my $fh, '>', \$log or die;
    my $r;
    {
        local *STDERR = $fh;
        local $ENV{LAZYSITE_LOG_LEVEL} = 'DEBUG';
        my ( $b, undef ) = Lazysite::Odoo::find_binding('sweep');
        $r = Lazysite::Odoo::call( $b, {}, mode => 'scheduled', ip => '' );
    }
    ok( $r->{ok}, 'ran' ) or diag explain $r;
    is_deeply( Lazysite::Odoo::Abandoned::counts($r), { cancelled => 2, skipped => 1 }, 'two cancelled, one skipped' );
    like( $log, qr/shop\.abandoned cancelled 2, skipped 1/, 'said in one line' );
    unlike( $log, qr/Private Person|Other Customer|Third/, 'with no partner\'s name' );
    is( scalar( () = $log =~ /shop\.abandoned cancelled/g ), 1, 'once' );
};

subtest 'through oomd the request names the daemon\'s service credential label' => sub {
    my ($d6) = shop_ready( conf => {%SVC} );
    my ($conn) = Lazysite::Odoo::connection();
    my ( $cc, $why ) = Lazysite::Odoo::_as_service($conn);
    ok( $cc, 'the connection as the service login sees it' ) or diag $why;
    is( $cc->{login}, 'shop-service', 'its login' );
    is_deeply( Lazysite::Odoo::_daemon_credential( { operation => 'shop.abandoned', credential => 'service' }, $cc, {} ), { label => 'service' }, 'the label the generated config gives it' );
    is_deeply( Lazysite::Odoo::_daemon_credential( { operation => 'shop.abandoned' }, $conn, {} ), { label => 'conn' }, 'a connection binding names the connection\'s' );
    my ( $text, $err ) = Lazysite::Odoo::Daemon::render_conf($d6);
    like( $text // '', qr/credentials = .*\bservice:shop-service:\Q$keyf\E/, 'and the config holds a credential of that label' );
};

done_testing;
