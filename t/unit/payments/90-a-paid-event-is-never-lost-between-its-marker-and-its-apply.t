#!/usr/bin/perl
# SM1531 (ruling 332) / SM1158 T22: A PAID EVENT IS NEVER LOST BETWEEN ITS MARKER
# AND ITS APPLY.
#
#   * the attempt's change fails (update answers false, the door answers 503):
#     the provider's resend is APPLIED, not answered `duplicate`
#   * the process dies after the marker and before the change: the pending marker
#     it left does not make the resend a duplicate; the resend is applied
#   * once applied, a resend is a duplicate, applies nothing twice, and the
#     marker is final (no `pending`)
#   * a marker made before this (no `pending` key) is final: a duplicate
#   * two resends of a pending event apply once (the attempt's list decides)
#   * the sweep names an attempt left `open` past the time an event is expected,
#     without asking the provider
#
# Sabotage: put the marker back to final-at-creation (the failure and crash
# subtests go red: the resend is `duplicate` and the attempt stays open); drop
# the events-list check from the change (the second-resend subtest applies twice).
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP   qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeStripe qw(event_json);
use Lazysite::Payments::Provider ();
use Lazysite::Payments::Record   ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my $lz = tempdir( CLEANUP => 1 ) . '/lazysite';
mkdir $lz;
my %NEW = ( provider => 'stripe', mode => 'test', order_ref => 'SO0042', amount => 1999, currency => 'eur', actor => 'visitor:0123456789abcdef' );

my $ORDERS = 0;
sub attempt { my $ord = sprintf "SO%04d", ++$ORDERS; my ( $rec, $w ) = Lazysite::Payments::Record::new_attempt( $lz, %NEW, order_ref => $ord, @_ ); die $w unless $rec; Lazysite::Payments::Record::opened( $lz, $rec->{id}, session => 'cs_test_s1', url => 'https://checkout.stripe.com/c/pay/s1' ); return $rec->{id} }
sub ev { my ( $e, $w ) = $P->parse_event( event_json(@_) ); die $w unless $e; return $e }
sub apply { my ($e) = @_; return Lazysite::Payments::Record::apply_event( $lz, provider => 'stripe', mode => 'test', ev => $e, ip => '198.51.100.7' ) }
sub get { my ($r) = Lazysite::Payments::Record::get( $lz, $_[0] ); return $r }
sub marker { my $f = "$lz/payments/events/stripe/$_[0]"; open my $fh, '<', $f or return undef; local $/; return decode_json(<$fh>) }
sub audit_lines { open my $fh, '<', "$lz/logs/audit.log" or return (); return grep { / \| payment \| / } <$fh> }

subtest 'T22: the change fails after the marker: the resend is applied' => sub {
    my $id = attempt();
    my $e  = ev( attempt => $id, id => 'evt_f1' );
    my $r;
    {
        no warnings 'redefine';
        local *Lazysite::Payments::Record::update = sub { return ( undef, 'the attempt\'s record cannot be written' ) };
        $r = apply($e);
    }
    ok( !$r->{ok} && $r->{reason} eq 'unavailable', 'the failed change is unavailable, so the provider retries' ) or diag explain $r;
    is( get($id)->{state}, 'open', 'the attempt is unchanged' );
    my $n = () = audit_lines();
    $r = apply($e);
    is( $r->{outcome}, 'applied', 'the resend is applied, not a duplicate' ) or diag explain $r;
    is( get($id)->{state}, 'paid', 'the attempt is paid' );
    is( get($id)->{handoff}{state}, 'pending', 'and handed off' );
    is( scalar( () = audit_lines() ), $n + 1, 'one audit line' );
    ok( !marker('evt_f1')->{pending}, 'the marker is final' );
    is( apply($e)->{outcome}, 'duplicate', 'a further resend is a duplicate' );
    is( scalar @{ get($id)->{events} }, 1, 'the event is listed once' );
};

subtest 'T22: the process dies between the marker and the change: the resend is applied' => sub {
    my $id = attempt();
    my $e  = ev( attempt => $id, id => 'evt_c1' );
    {
        no warnings 'redefine';
        local *Lazysite::Payments::Record::update = sub { die "killed\n" };
        eval { apply($e) };
        like( $@, qr/killed/, 'the call died after the marker' );
    }
    ok( marker('evt_c1')->{pending}, 'a pending marker was left' );
    is( get($id)->{state}, 'open', 'the attempt is unchanged' );
    my $r = apply($e);
    is( $r->{outcome}, 'applied', 'the resend is applied' ) or diag explain $r;
    is( get($id)->{state}, 'paid', 'paid' );
    ok( !marker('evt_c1')->{pending}, 'the marker is final' );
    is( apply($e)->{outcome}, 'duplicate', 'and then a duplicate' );
};

subtest 'the marker could not be made final: the resend is still a duplicate' => sub {
    my $id = attempt();
    my $e  = ev( attempt => $id, id => 'evt_p1' );
    is( apply($e)->{outcome}, 'applied', 'applied' );
    my $f = "$lz/payments/events/stripe/evt_p1";
    open my $fh, '>', $f or die $!;
    print {$fh} qq({"id":"evt_p1","pending":1}\n);
    close $fh;
    my $n = () = audit_lines();
    is( apply($e)->{outcome}, 'duplicate', 'the attempt lists the event, so it is not applied again' );
    is( scalar( () = audit_lines() ), $n, 'no second audit line' );
    is( scalar @{ get($id)->{events} }, 1, 'the event is listed once' );
};

subtest 'a marker with no `pending` key is final' => sub {
    my $id = attempt();
    my $dir = "$lz/payments/events/stripe";
    open my $fh, '>', "$dir/evt_old" or die $!;
    print {$fh} qq({"at":1,"id":"evt_old","kind":"checkout.session.completed"}\n);
    close $fh;
    is( apply( ev( attempt => $id, id => 'evt_old' ) )->{outcome}, 'duplicate', 'a duplicate' );
    is( get($id)->{state}, 'open', 'nothing applied' );
};

subtest 'an event that names no attempt and an ignored one leave a final marker' => sub {
    apply( ev( attempt => 'a' x 32, id => 'evt_n1' ) );
    ok( !marker('evt_n1')->{pending}, 'unknown-attempt: final' );
    my $a = attempt();
    apply( ev( attempt => $a, id => 'evt_n2', type => 'charge.refunded' ) );
    ok( !marker('evt_n2')->{pending}, 'ignored: final' );
    is( apply( ev( attempt => $a, id => 'evt_n2', type => 'charge.refunded' ) )->{outcome}, 'duplicate', 'and its retry is a duplicate' );
};

subtest 'the sweep names an attempt left open, and asks nobody' => sub {
    my $NOW = 1_800_000_000;
    my $old = attempt();
    my $new = attempt();
    my $nosess;
    {
        my ( $rec ) = Lazysite::Payments::Record::new_attempt( $lz, %NEW, order_ref => 'SO7777' );
        $nosess = $rec->{id};
    }
    for my $pair ( [ $old, $NOW - 7200 ], [ $new, $NOW - 60 ], [ $nosess, $NOW - 7200 ] ) {
        Lazysite::Payments::Record::update( $lz, $pair->[0], sub { $_[0]{created} = $pair->[1]; return 1 }, now => $pair->[1] );
    }
    my @ids = map { $_->{id} } @{ Lazysite::Payments::Record::open_unsettled( $lz, now => $NOW ) };
    ok( ( grep { $_ eq $old } @ids ), 'an attempt open for two hours is named' );
    ok( !( grep { $_ eq $new } @ids ), 'one open for a minute is not' );
    ok( !( grep { $_ eq $nosess } @ids ), 'one that never reached the provider is not' );
    my $paid = attempt();
    Lazysite::Payments::Record::update( $lz, $paid, sub { $_[0]{state} = 'paid'; return 1 }, now => $NOW - 7200 );
    ok( !( grep { $_->{id} eq $paid } @{ Lazysite::Payments::Record::open_unsettled( $lz, now => $NOW ) } ), 'a paid one is not' );

    my @logged;
    {
        no warnings 'redefine';
        local *Lazysite::Payments::Record::log_event = sub { push @logged, [@_] };
        my $n = Lazysite::Payments::Record::reconcile_open( $lz, now => $NOW );
        ok( $n >= 1, 'the count is returned' );
    }
    is( scalar @logged, 1, 'one log line' );
    is( $logged[0][0], 'WARN', 'a warning' );
    like( { @{ $logged[0] }[ 3 .. $#{ $logged[0] } ] }->{attempts}, qr/\Q$old\E/, 'naming the attempt' );
};

done_testing();
