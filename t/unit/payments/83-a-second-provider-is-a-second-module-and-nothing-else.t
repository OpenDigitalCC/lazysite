#!/usr/bin/perl
# SM1158 S2 (R1): THE PROVIDER SEAM. One module per provider behind one
# interface. A provider id is a lower-case word naming a module
# Lazysite::Payments::<Id>; the seam loads it and checks it answers the whole
# interface, naming what it lacks. A second provider - here a stand-in in a
# temporary lib - is the configuration's `payments_provider`, the secrets, the
# actions and the status with no other file changed: that is the seam holding.
#
# Sabotage: let class_for load an id that is not a lower-case word (../x), or
# skip the interface check.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use Lazysite::Paths ();
use Lazysite::Payments::Provider ();
use Lazysite::Payments::Config   ();
use Lazysite::Payments::Actions  ();
$ENV{LAZYSITE_LOG_LEVEL} = "ERROR";

my @REQ = qw(id secret_name key_ok create_session expire_session retrieve_payment verify_webhook parse_event redirect_ok signature_env);

my ( $c, $why ) = Lazysite::Payments::Provider::class_for('stripe');
is( $c, 'Lazysite::Payments::Stripe', 'stripe is a provider' );
ok( $c->can($_), "... and answers $_" ) for @REQ;
is( $c->signature_env, 'HTTP_STRIPE_SIGNATURE', '... and names the request variable its signature header arrives in' );

for my $bad ( undef, '', 'Stripe', '../stripe', 'stripe/x', 'a b', 'x' x 40, '1abc', 'stripe;', [], 'nope' ) {
    my ( $k, $w ) = Lazysite::Payments::Provider::class_for($bad);
    ok( !defined $k, 'refused: ' . ( ref $bad ? 'a ref' : defined $bad ? "'$bad'" : 'undef' ) );
    ok( length $w, '... with a sentence' );
}

# a stand-in provider module in a lib of its own
my $lib = File::Temp::tempdir( CLEANUP => 1 );
make_path("$lib/Lazysite/Payments");
sub write_provider {
    my ( $name, @methods ) = @_;
    my $class = 'Lazysite::Payments::' . ucfirst $name;
    my $body  = join '', map { "sub $_ { return 1 }\n" } @methods;
    open my $f, '>', "$lib/Lazysite/Payments/" . ucfirst($name) . '.pm' or die $!;
    print {$f} "package $class;\nuse strict; use warnings;\nsub id { '$name' }\n";
    print {$f} $body, "1;\n";
    close $f;
}
write_provider( 'halfway', grep { $_ ne 'id' } qw(secret_name key_ok) );
push @INC, $lib;
my ( $k, $w ) = Lazysite::Payments::Provider::class_for('halfway');
ok( !defined $k, 'a module that answers part of the interface is refused' );
like( $w, qr/does not answer create_session, expire_session, retrieve_payment, verify_webhook, parse_event, redirect_ok, signature_env/, "... naming what it lacks" );

# a full second provider
write_provider( 'acme', grep { $_ ne 'id' && $_ ne 'secret_name' && $_ ne 'key_ok' } @REQ );
{
    my $f = "$lib/Lazysite/Payments/Acme.pm";
    open my $h, '<', $f or die;
    local $/;
    my $t = <$h>;
    close $h;
    $t =~ s/1;\n\z/sub secret_name { my (\$c, \$m, \$k) = \@_; return "acme-\$m-\$k" }\nsub key_ok { my (\$c, \$m, \$k, \$v) = \@_; return \$v =~ \/\\Aacme_\$m\\z\/ ? (1, "") : (0, "an acme \$m key is acme_\$m") }\n1;\n/;
    open my $o, '>', $f or die;
    print {$o} $t;
    close $o;
}
( $k, $w ) = Lazysite::Payments::Provider::class_for('acme');
is( $k, 'Lazysite::Payments::Acme', 'a second provider is a second module' );
is( Lazysite::Payments::Config::validate_provider('acme'), '', 'the configuration accepts it' );

my $d  = site_tempdir();
my $lz = Lazysite::Paths::lazysite_dir($d);
mkdir $lz;
open my $cf, '>', "$lz/payments.conf" or die;
print {$cf} "payments_provider: acme\n";
close $cf;
my $ctx = { docroot => $d };
my $s = Lazysite::Payments::Actions::status( {}, $ctx );
is( $s->{provider}, 'acme', 'the status names it' );
my $set = Lazysite::Payments::Actions::secret_set( { mode => 'test', kind => 'secret', secret => 'acme_test' }, $ctx );
ok( $set->{ok}, 'a secret of its own kind is set' ) or diag explain $set;
ok( -f "$lz/payments/keys/acme-test-secret.key", '... in a file named for it' );
my $bad = Lazysite::Payments::Actions::secret_set( { mode => 'test', kind => 'secret', secret => 'sk_test_StripeKey1' }, $ctx );
ok( !$bad->{ok}, 'and a key of another provider\'s shape is refused by the module that owns the slot' );
like( $bad->{error}, qr/acme test key/, '... in its words' );
is( Lazysite::Payments::Actions::status( {}, $ctx )->{has_secret}{test}{secret}, 1, 'the status reports it' );

done_testing();
