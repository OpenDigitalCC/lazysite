#!/usr/bin/perl
# SM1158 S6: THE DAEMON'S payments-handoff JOB RUNS THE HAND-OFF THROUGH THE EXTENSION.
#
#   * payments-handoff is in the scheduler's closed set, every five minutes, needing
#     run_jobs and nothing else (the capability is the destination's, as schedule-run's)
#   * its body reaches the extension's own function through the hook loader - core
#     names the function and no other part of the extension - and a paid attempt on
#     an Odoo order is handed over, against the stand-in for OOM's operations
#   * with the extension off it is not a failure
#
# This file loads none of the extension's own modules before the job runs: the loader
# refuses a module already loaded from outside the extension's payload lib.
#
# Sabotage: let the job call the hand-off by a plain require (the loader's refusal of
# an extension that is off is lost: the last subtest is red).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use FakeStripe qw(event_json);
use FakeOomPay ();
use PayTest    qw(pay_site);
use Lazysite::Paths                      ();
use Lazysite::Daemon::Jobs               ();
use Lazysite::Daemon::Service::Scheduler ();

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';
my $oom = FakeOomPay->new;

subtest 'the job is in the closed set and runs the hand-off through the extension' => sub {
    my %JOBS = %{ Lazysite::Daemon::Service::Scheduler::jobs() };
    ok( $JOBS{'payments-handoff'}, 'payments-handoff is a job' );
    is( $JOBS{'payments-handoff'}{every}, 300, 'every five minutes' );
    ok( !defined $JOBS{'payments-handoff'}{needs}, 'it needs run_jobs and nothing else' );
    is( $JOBS{'payments-handoff'}{run}, \&Lazysite::Daemon::Jobs::payments_handoff, 'and runs the body in Jobs' );

    require Lazysite::Payments::Oom;
    no warnings 'once';
    $Lazysite::Payments::Oom::CALLER = $oom->caller_sub;
    my $s = pay_site( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
        payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record',
        payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );
    my $o = $oom->add_order('S70001');
    require Lazysite::Payments::Record;
    require Lazysite::Payments::Provider;
    my ($rec) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => 'S70001', amount => 1999, currency => 'EUR',
        actor => 'visitor:0123456789abcdef', version => $oom->version_of($o), access_token => $o->{token} );
    Lazysite::Payments::Record::opened( $s->{lz}, $rec->{id}, session => 'cs_test_j1', url => 'https://checkout.stripe.com/c/pay/j' );
    my ($class) = Lazysite::Payments::Provider::class_for('stripe');
    my ($ev) = $class->parse_event( event_json( attempt => $rec->{id}, id => 'evt_j1', session => 'cs_test_j1', payment => 'pi_j1' ) );
    Lazysite::Payments::Record::apply_event( $s->{lz}, provider => 'stripe', mode => 'test', ev => $ev );
    my $r = Lazysite::Daemon::Jobs::payments_handoff( docroot => $s->{d}, actor => 'job', now => time );
    ok( $r->{ok}, 'the job ran' ) or diag explain $r;
    is( $r->{detail}{done}, 1, 'and handed one attempt over' );
    my ($after) = Lazysite::Payments::Record::get( $s->{lz}, $rec->{id} );
    is( $after->{handoff}{state}, 'done', 'done' );
    is( scalar( () = $oom->tx ), 1, 'Odoo holds the payment' );

    my $off = site_tempdir();
    mkdir Lazysite::Paths::lazysite_dir($off);
    $r = Lazysite::Daemon::Jobs::payments_handoff( docroot => $off, actor => 'job' );
    ok( $r->{ok}, 'with the extension off it is not a failure' ) or diag explain $r;
};

done_testing();
