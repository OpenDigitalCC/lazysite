#!/usr/bin/perl
# SM1158 S0 (R2): THE PAYMENTS EXTENSION'S SECRETS ARE KEPT BY THE ONE STORE.
#
# The filing planned Lazysite::SecretFile, the 0600 file mechanics lifted out
# of Lazysite::Odoo::Secret. SM1369 X6 (ruling 55) had already done exactly that
# and more: Lazysite::Secrets is the one store, Odoo's key file is one of its
# files, and any extension uses it by its id. So S0 builds no second module (a
# second copy of the 0600 discipline is what R2 refused); this holds that the
# store does for the owner `payments` what R2 asks:
#
#   * each secret in its own file, lazysite/payments/keys/<name>.key, 0600 from
#     the moment it exists, in a 0700 directory;
#   * written alone through a temporary file and renamed into place;
#   * never listed, and has() answering 1, 0 or undef (cannot tell);
#   * a secret that exists and cannot be read is never written past.
#
# t/unit/odoo/06 is unchanged and holds the Odoo half of the same store.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use Lazysite::Paths   ();
use Lazysite::Secrets ();

my $d  = site_tempdir();
my $lz = Lazysite::Paths::lazysite_dir($d);

is( Lazysite::Secrets::path( $lz, 'payments', 'stripe-test-secret' ), "$lz/payments/keys/stripe-test-secret.key",
    'the four Stripe secrets live where the filing says: lazysite/payments/keys/<name>.key' );
is( Lazysite::Secrets::has( $lz, 'payments', 'stripe-test-secret' ), 0, 'none yet: 0' );

my ( $ok, $why ) = Lazysite::Secrets::put( $lz, 'payments', 'stripe-test-secret', 'sk_test_unit76' );
ok( $ok, "set ($why)" );
is( Lazysite::Secrets::has( $lz, 'payments', 'stripe-test-secret' ), 1, 'now 1' );
my $p = Lazysite::Secrets::path( $lz, 'payments', 'stripe-test-secret' );
is( sprintf( '%04o', ( stat $p )[2] & 07777 ),                 '0600', 'the file is 0600' );
is( sprintf( '%04o', ( stat "$lz/payments/keys" )[2] & 07777 ), '0700', 'its directory is 0700' );
is_deeply( [ glob("$lz/payments/keys/*.tmp.*") ], [], 'no temporary file is left beside it' );
my ( $v, $state ) = Lazysite::Secrets::get( $lz, 'payments', 'stripe-test-secret' );
is( $v, 'sk_test_unit76', 'read back, one line' );

# alone: a second secret is a second file, the first is untouched
Lazysite::Secrets::put( $lz, 'payments', 'stripe-test-webhook', 'whsec_unit76' );
( $v, $state ) = Lazysite::Secrets::get( $lz, 'payments', 'stripe-test-secret' );
is( $v, 'sk_test_unit76', 'a second secret leaves the first as it was' );
opendir my $dh, "$lz/payments/keys" or die $!;
is_deeply( [ sort grep { !/\A\./ } readdir $dh ], [ 'stripe-test-secret.key', 'stripe-test-webhook.key' ],
    'one file per secret, nothing else in the directory' );
closedir $dh;

ok( !( Lazysite::Secrets::put( $lz, 'payments', 'stripe-test-secret', "two\nlines" ) )[0], 'a value of two lines is refused' );
ok( !( Lazysite::Secrets::put( $lz, 'payments', '../x', 'v' ) )[0],                       'a name cannot step out of the directory' );
ok( !defined Lazysite::Secrets::path( $lz, 'Payments', 'x' ),                             'an owner is a lower-case id' );

# the owner is the extension's own: another owner's file is not reached by this one's name
is( Lazysite::Secrets::has( $lz, 'odoo', 'stripe-test-secret' ), 0, 'another owner has none of these' );

SKIP: {
    skip 'root reads anything', 3 if $> == 0;
    chmod 0000, $p;
    open my $errfh, '>', \my $log or die $!;
    local *STDERR = $errfh;
    is( Lazysite::Secrets::has( $lz, 'payments', 'stripe-test-secret' ), undef, 'a file that exists and cannot be opened is undef, not 0' );
    my ( $w, $wwhy ) = Lazysite::Secrets::put( $lz, 'payments', 'stripe-test-secret', 'sk_test_other' );
    ok( !$w, 'and nothing is written past it' );
    like( $wwhy, qr/cannot be read/, 'the refusal says why' );
    chmod 0600, $p;
}

ok( ( Lazysite::Secrets::clear( $lz, 'payments', 'stripe-test-secret' ) )[0], 'cleared' );
ok( !-e $p, 'and gone' );
ok( ( Lazysite::Secrets::clear( $lz, 'payments', 'stripe-test-secret' ) )[0], 'clearing nothing is not an error' );
is( Lazysite::Secrets::has( $lz, 'payments', 'stripe-test-secret' ), 0, '0 again' );

done_testing;
