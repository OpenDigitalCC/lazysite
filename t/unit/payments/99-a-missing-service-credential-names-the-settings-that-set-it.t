#!/usr/bin/perl
# SM1538 (rulings 351, 352): `pay.record` acts for a person. Its `no-service-credential`
# refusal told the operator to set `act_as_conf` "on the Odoo connection", a setting
# the extension did not have. It names the two the Odoo connection has now,
# odoo_service_login and odoo_service_key_file. Its `no-person` refusal, which the
# scheduled hand-off meets because it runs with no signed-in customer (ruling 352),
# says so, and says the payment is recorded in Odoo by hand until OOM supports it.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();

use Lazysite::Payments::Oom ();

my $nsc = Lazysite::Payments::Oom::classify('no-service-credential');
is( $nsc->{kind}, 'config', 'no-service-credential is a configuration refusal' );
like( $nsc->{fix},     qr/odoo_service_login/,    'its fix names odoo_service_login' );
like( $nsc->{fix},     qr/odoo_service_key_file/, 'and odoo_service_key_file' );
like( $nsc->{setting}, qr/odoo_service_login and odoo_service_key_file/, 'and the setting is those two' );
unlike( $nsc->{fix} . $nsc->{setting}, qr/act_as_conf/, 'not a setting the extension does not have' );

my $np = Lazysite::Payments::Oom::classify('no-person');
is( $np->{kind}, 'config', 'no-person is a configuration refusal' );
like( $np->{fix}, qr/scheduled hand-off runs with none/,         'its fix says the hand-off has no signed-in customer' );
like( $np->{fix}, qr/record the payment in Odoo by hand/,       'and to record the payment by hand' );
like( $np->{fix}, qr/until OOM supports/,                       'until OOM supports it' );

done_testing();
