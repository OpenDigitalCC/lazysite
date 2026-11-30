#!/usr/bin/perl
# SM1158 S6 / ruling 338, 328: THE POSTINGS ARE CONFIG, CHOSEN FROM WHAT ODOO OFFERS,
# AND THE DAEMON'S JOB RUNS THE HAND-OFF.
#
#   * the config reads the three bindings and the three postings (whole numbers; a
#     binding is a handler id), none with a default; a value that is not one is a
#     fault naming the key; the order binding and the fixed order together are a
#     fault; missing_postings names what is not set
#   * payments-choices: what pay.choices says, ids and names, through the choices
#     binding, with the current selection; no binding set is a named refusal; Odoo
#     not answering is a refusal that does not repeat what it said
#   * payments-choices answers in OOM's shapes (journals {id,name,type}, method_lines
#     {id,name,journal_id,payment_provider_id} and no other name for them, providers
#     {id,name,code,state,journal_id} or null with providers_reason)
#   * payments-postings-set takes the chosen METHOD LINE: provider_id is that line's
#     payment_provider_id (providers are not readable for the service login, so nothing
#     reads them), a line with no provider is refused by name, and the journal must be
#     the line's own; the three are written to payments.conf together and the rest of
#     the file is as it was; a refusal writes nothing
#
# (The job is t/unit/payments/96: the hook loader refuses a module already loaded from
# outside the extension, so it runs in a file that has not loaded the extension's own.)
#
# Sabotage: take the offered check out of postings_set (the not-offered subtest
# writes the file).
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use FakeStripe qw(event_json);
use FakeOomPay ();
use PayTest    qw(pay_site);
use Lazysite::Paths                          ();
use Lazysite::Payments::Config               ();
use Lazysite::Payments::Actions              ();
use Lazysite::Payments::Record               ();
use Lazysite::Payments::Provider             ();

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';
my $oom = FakeOomPay->new;
{
    no warnings 'once';
    $Lazysite::Payments::Oom::CALLER = $oom->caller_sub;
}
sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh }
sub slurp { open my $fh, '<', $_[0] or return ''; local $/; return scalar <$fh> }

subtest 'the config: bindings and postings, no default, a fault names its key' => sub {
    my $lz = tempdir( CLEANUP => 1 );
    my ( $c, $why ) = Lazysite::Payments::Config::load($lz);
    ok( $c, 'no file: the defaults' ) or diag $why;
    ok( !defined $c->{$_}, "$_ has no default" ) for @Lazysite::Payments::Config::ODOO_KEYS;
    is_deeply( Lazysite::Payments::Config::missing_postings($c), [qw(payments_provider_id payments_journal_id payments_payment_method_line_id)], 'all three missing, in order' );
    spit( "$lz/payments.conf", "payments_order_binding: shop-payable\npayments_provider_id: 3\npayments_journal_id: 6\npayments_payment_method_line_id: 11\n" );
    ( $c, $why ) = Lazysite::Payments::Config::load($lz);
    is_deeply( [ @$c{qw(payments_order_binding payments_provider_id payments_journal_id)} ], [ 'shop-payable', 3, 6 ], 'read' );
    is_deeply( Lazysite::Payments::Config::missing_postings($c), [], 'none missing' );
    for my $bad ( [ payments_journal_id => '0' ], [ payments_journal_id => '6.5' ], [ payments_provider_id => 'abc' ], [ payments_payment_method_line_id => '-1' ],
        [ payments_order_binding => 'a b' ], [ payments_handoff_binding => '../x' ], [ payments_choices_binding => '' x 0 . 'x' x 65 ] )
    {
        spit( "$lz/payments.conf", "$bad->[0]: $bad->[1]\n" );
        ( $c, $why ) = Lazysite::Payments::Config::load($lz);
        ok( !$c && $why =~ /\A\Q$bad->[0]\E/, "$bad->[0] = '$bad->[1]' is a fault naming the key" );
    }
    spit( "$lz/payments.conf", "payments_order_binding: shop-payable\npayments_order_reference: SO1\npayments_order_amount: 100\npayments_order_currency: EUR\n" );
    ( $c, $why ) = Lazysite::Payments::Config::load($lz);
    ok( !$c && $why =~ /set one/, 'the order binding and the fixed order together are a fault' );
    is( Lazysite::Payments::Config::validate_binding('shop-record'), '', 'the validator takes a binding id' );
    like( Lazysite::Payments::Config::validate_odoo_id('x'), qr/whole number/, 'and a number' );
};

subtest 'payments-choices offers what Odoo has and says what is selected' => sub {
    my $s = pay_site( payments_choices_binding => 'shop-choices', payments_journal_id => 6 );
    my $r = Lazysite::Payments::Actions::choices( {}, { docroot => $s->{d} } );
    ok( $r->{ok}, 'ok' ) or diag explain $r;
    is_deeply( [ map { $_->{id} } @{ $r->{journals} } ], [ 6, 7 ], 'the journals' );
    is_deeply( [ map { $_->{name} } @{ $r->{method_lines} } ], [ 'Stripe', 'Manual' ], 'the method lines, by name' );
    is_deeply( [ map { $_->{id} } @{ $r->{providers} } ], [3], 'the providers, when Odoo says they are readable' );
    is_deeply( $r->{journals}[0], { id => 6, name => 'Stripe', type => 'bank' }, 'a journal is {id, name, type}' );
    is_deeply( $r->{method_lines}[0], { id => 11, name => 'Stripe', journal_id => 6, payment_provider_id => 3 }, 'a method line is {id, name, journal_id, payment_provider_id}' );
    is_deeply( $r->{method_lines}[1], { id => 12, name => 'Manual', journal_id => 7, payment_provider_id => undef }, 'a line with no provider has none' );
    is_deeply( $r->{providers}[0], { id => 3, name => 'Stripe', code => 'stripe', state => 'test', journal_id => 6 }, 'a provider is {id, name, code, state, journal_id}' );
    is( $r->{providers_readable}, 1, 'and that they are' );
    is_deeply( $r->{selected}, { payments_journal_id => 6 }, 'what is selected now' );
    $oom->{providers_readable} = 0;
    $r = Lazysite::Payments::Actions::choices( {}, { docroot => $s->{d} } );
    is( $r->{providers_readable}, 0, 'providers not readable for this login: said so' );
    ok( !defined $r->{providers}, 'and no list of them' );
    like( $r->{providers_reason}, qr/payment\.provider/, 'with Odoo\'s refusal as the reason' );
    $oom->{providers_readable} = 1;
    my $none = pay_site();
    $r = Lazysite::Payments::Actions::choices( {}, { docroot => $none->{d} } );
    is_deeply( [ @$r{qw(ok kind)} ], [ 0, 'payments-config' ], 'no choices binding: a named refusal' );
    like( $r->{error}, qr/payments_choices_binding/, '... naming it' );
    $oom->fail( { ok => 0, kind => 'transport-failure', error => 'down at /srv/secret' } );
    $r = Lazysite::Payments::Actions::choices( {}, { docroot => $s->{d} } );
    is( $r->{kind}, 'unavailable', 'Odoo not answering: unavailable' );
    unlike( $r->{error}, qr{/srv/secret}, 'and what it said is not repeated' );
    $oom->fail(undef);
};

subtest 'payments-choices has one name for the method lines' => sub {
    my $s = pay_site( payments_choices_binding => 'shop-choices' );
    my $r = do {
        local $Lazysite::Payments::Oom::CALLER = sub { return { ok => 1, report => { journals => [ { id => 6, name => 'J', type => 'bank' } ], payment_method_lines => [ { id => 11, name => 'L', journal_id => 6, payment_provider_id => 3 } ] } } };
        Lazysite::Payments::Actions::choices( {}, { docroot => $s->{d} } );
    };
    is_deeply( [ @$r{qw(ok kind)} ], [ 0, 'unavailable' ], 'an answer that says payment_method_lines is not read as method_lines' ) or diag explain $r;
};

subtest 'payments-postings-set takes the method line and derives the provider from it' => sub {
    my $s = pay_site( payments_choices_binding => 'shop-choices' );
    my $file = "$s->{lz}/payments.conf";
    my $before = slurp($file);
    my %good = ( journal_id => 6, payment_method_line_id => 11 );
    for my $f ( sort keys %good ) {
        my $r = Lazysite::Payments::Actions::postings_set( { %good, $f => 99 }, { docroot => $s->{d} } );
        is_deeply( [ @$r{qw(ok kind field)} ], [ 0, 'invalid', $f ], "$f not offered: refused, naming it" );
    }
    my $r = Lazysite::Payments::Actions::postings_set( { %good, journal_id => 'six' }, { docroot => $s->{d} } );
    is( $r->{kind}, 'invalid', 'a value that is not a number: refused' );
    $r = Lazysite::Payments::Actions::postings_set( { journal_id => 6 }, { docroot => $s->{d} } );
    is_deeply( [ @$r{qw(ok kind field)} ], [ 0, 'invalid', 'payment_method_line_id' ], 'no method line: refused' );
    # a method line with no provider is refused, naming it
    $r = Lazysite::Payments::Actions::postings_set( { journal_id => 7, payment_method_line_id => 12 }, { docroot => $s->{d} } );
    is_deeply( [ @$r{qw(ok kind field)} ], [ 0, 'invalid', 'payment_method_line_id' ], 'a line with no provider: refused' );
    like( $r->{error}, qr/payment method line 12 \(Manual\) has no payment provider/, '... naming the line' );
    # the journal must be the line's own
    $r = Lazysite::Payments::Actions::postings_set( { %good, journal_id => 7 }, { docroot => $s->{d} } );
    is_deeply( [ @$r{qw(ok kind field)} ], [ 0, 'invalid', 'journal_id' ], 'a journal that is not the line\'s: refused' );
    like( $r->{error}, qr/not the journal of payment method line 11/, '... saying whose it is' );
    is( slurp($file), $before, 'nothing was written by any refusal' );
    $r = Lazysite::Payments::Actions::postings_set( {%good}, { docroot => $s->{d} } );
    ok( $r->{ok}, 'the line and its journal: selected' ) or diag explain $r;
    is_deeply( $r->{selected}, { payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 }, 'the provider is the line\'s' );
    my $after = slurp($file);
    like( $after, qr/^payments_provider_id: 3$/m, 'provider id written' );
    like( $after, qr/^payments_journal_id: 6$/m, 'journal written' );
    like( $after, qr/^payments_payment_method_line_id: 11$/m, 'method line written' );
    like( $after, qr/^payments_choices_binding: shop-choices$/m, 'the rest of the file is as it was' );
    my ($cfg) = Lazysite::Payments::Config::load( $s->{lz} );
    is_deeply( Lazysite::Payments::Config::missing_postings($cfg), [], 'and the config reads them' );
    # a provider id in the request is not taken: the line's is
    $r = Lazysite::Payments::Actions::postings_set( { %good, provider_id => 99 }, { docroot => $s->{d} } );
    ok( $r->{ok} && $r->{selected}{payments_provider_id} == 3, 'a provider_id in the request is not taken' );
    is( scalar( () = slurp($file) =~ /^payments_journal_id:/mg ), 1, 'one line for the journal after a second selection' );
    # providers not readable: the same, because nothing reads them
    $oom->{providers_readable} = 0;
    $r = Lazysite::Payments::Actions::postings_set( {%good}, { docroot => $s->{d} } );
    ok( $r->{ok} && $r->{selected}{payments_provider_id} == 3, 'with providers not readable the provider is still the line\'s' ) or diag explain $r;
    $oom->{providers_readable} = 1;
};

done_testing();
