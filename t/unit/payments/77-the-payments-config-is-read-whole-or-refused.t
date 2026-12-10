#!/usr/bin/perl
# SM1158 S1: the payments configuration is read once, whole, or refused by the
# key's name (ruling 206: a value that is not one of the key's values is a
# fault, never a default). The save-time validators say the same words. A live
# mode over plain http is refused. The three fixed-order keys stand or fall
# together.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                 qw(site_tempdir);
use Lazysite::Paths            ();
use Lazysite::Payments::Config ();

my $d  = site_tempdir();
my $lz = Lazysite::Paths::lazysite_dir($d);
mkdir $lz unless -d $lz;
sub put { open my $f, '>', "$lz/payments.conf" or die $!; print {$f} $_[0]; close $f }

my ( $c, $why ) = Lazysite::Payments::Config::load($lz);
ok( $c, "no file: the defaults ($why)" );
is( $c->{payments_provider}, 'stripe', 'provider stripe' );
is( $c->{payments_mode},     'test',   'mode test: a site is never live by default' );
is( $c->{payments_return_page},           '/payment', 'return page' );
is( $c->{payments_signature_tolerance},   300,        'tolerance 300' );
is( $c->{payments_rate_per_visitor_hour}, 10,         'visitor cap 10' );
is( $c->{payments_rate_per_hour},         200,        'site cap 200' );
is( $c->{payments_keep_days},             400,        'keep 400 days' );
is( $c->{payments_provider_timeout}, 20, 'SM1515 R2: the provider call timeout defaults to 20 seconds' );
ok( !defined $c->{payments_order_reference}, 'no fixed order' );

put("payments_mode: live\npayments_signature_tolerance: 600\n# a comment\npayments_return_page: /thanks/paid\n");
( $c, $why ) = Lazysite::Payments::Config::load($lz);
is( $c->{payments_mode},                'live', 'a value set is read' );
is( $c->{payments_signature_tolerance}, 600,    'the tolerance maximum' );
put("payments_provider_timeout: 5\n");
( $c, $why ) = Lazysite::Payments::Config::load($lz);
is( $c->{payments_provider_timeout}, 5, 'SM1515 R2: the provider call timeout a site sets is read' );
put("payments_provider_timeout: 60\n");
( $c, $why ) = Lazysite::Payments::Config::load($lz);
is( $c->{payments_provider_timeout}, 60, 'and its maximum' );
put("payments_mode: live\npayments_signature_tolerance: 600\n# a comment\npayments_return_page: /thanks/paid\n");
( $c, $why ) = Lazysite::Payments::Config::load($lz);

# every value that is not one of the key's values is refused, by key
my @bad = (
    [ 'payments_mode: Live',                          'payments_mode' ],
    [ 'payments_mode: sandbox',                       'payments_mode' ],
    [ 'payments_provider: paypal',                    'payments_provider' ],
    [ 'payments_provider: ../stripe',                 'payments_provider' ],
    [ 'payments_return_page: https://evil.example/x', 'payments_return_page' ],
    [ 'payments_return_page: payment',                'payments_return_page' ],
    [ 'payments_return_page: /a/../b',                'payments_return_page' ],
    [ 'payments_signature_tolerance: 59',             'payments_signature_tolerance' ],
    [ 'payments_signature_tolerance: 601',            'payments_signature_tolerance' ],
    [ 'payments_signature_tolerance: soon',           'payments_signature_tolerance' ],
    [ 'payments_rate_per_hour: 0',                    'payments_rate_per_hour' ],
    [ 'payments_rate_per_visitor_hour: -1',           'payments_rate_per_visitor_hour' ],
    [ 'payments_keep_days: 6',                        'payments_keep_days' ],
    [ 'payments_provider_timeout: 0',                 'payments_provider_timeout' ],
    [ 'payments_provider_timeout: 61',                'payments_provider_timeout' ],
    [ 'payments_provider_timeout: slow',              'payments_provider_timeout' ],
);
for my $b (@bad) {
    put("$b->[0]\n");
    ( $c, $why ) = Lazysite::Payments::Config::load($lz);
    ok( !$c, "refused: $b->[0]" );
    like( $why, qr/\A\Q$b->[1]\E:/, '... naming the key' );
}

# the fixed order: all three or none
put("payments_order_reference: ORDER-1\npayments_order_amount: 1999\n");
( $c, $why ) = Lazysite::Payments::Config::load($lz);
ok( !$c, 'two of the three order keys is a fault' );
like( $why, qr/together or not at all/, 'and says so' );
put("payments_order_reference: ORDER-1\npayments_order_amount: 1999\npayments_order_currency: EUR\n");
( $c, $why ) = Lazysite::Payments::Config::load($lz);
is_deeply( [ @$c{qw(payments_order_reference payments_order_amount payments_order_currency)} ],
    [ 'ORDER-1', 1999, 'EUR' ], 'all three are read' );
for my $b ( 'payments_order_amount: 0', 'payments_order_amount: 19.99', 'payments_order_currency: EURO', 'payments_order_reference: a b' ) {
    put("payments_order_reference: ORDER-1\npayments_order_amount: 1999\npayments_order_currency: EUR\n$b\n");
    ( $c, $why ) = Lazysite::Payments::Config::load($lz);
    ok( !$c, "refused: $b" );
}

# the save-time validators: '' when storable, else a sentence
is( Lazysite::Payments::Config::validate_mode('live'), '', 'validate_mode accepts live' );
like( Lazysite::Payments::Config::validate_mode('prod'), qr/must be one of test, live/, 'and refuses prod' );
like( Lazysite::Payments::Config::validate_tolerance('5'), qr/60 to 600/, 'validate_tolerance' );
like( Lazysite::Payments::Config::validate_return('//x'), qr/path on this site/, 'validate_return' );
like( Lazysite::Payments::Config::validate_provider('nope'), qr/not a provider/, 'validate_provider' );
is( Lazysite::Payments::Config::validate_provider('stripe'), '', 'stripe is one' );

# live over plain http
my ($t) = Lazysite::Payments::Config::load( do { put(''); $lz } );
is( Lazysite::Payments::Config::scheme_refusal( $t, 0 ), '', 'test mode over http: fine' );
my %live = ( %$t, payments_mode => 'live' );
like( Lazysite::Payments::Config::scheme_refusal( \%live, 0 ), qr/not over https/, 'live over http: refused' );
is( Lazysite::Payments::Config::scheme_refusal( \%live, 1 ), '', 'live over https: fine' );

SKIP: {
    skip 'root reads anything', 2 if $> == 0;
    put("payments_mode: test\n");
    chmod 0000, "$lz/payments.conf";
    { my $log = ''; open my $fh, '>', \$log or die; local *STDERR = $fh; ( $c, $why ) = Lazysite::Payments::Config::load($lz); }
    chmod 0600, "$lz/payments.conf";
    ok( !$c, 'a config that cannot be read is a fault, not the defaults' );
    like( $why, qr/cannot be read/, 'and says so' );
}

done_testing();
