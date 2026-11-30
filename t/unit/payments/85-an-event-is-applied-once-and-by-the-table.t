#!/usr/bin/perl
# SM1158 S3 / T1, T7, T8, T9, T10 (at the record): AN EVENT IS APPLIED ONCE, AND
# BY THE STATE MACHINE.
#
#   T1   a paid event: attempt `paid`, hand-off `pending`, ONE marker, ONE audit
#        line, and the event listed on the attempt
#   T9   unpaid -> processing, then async succeeded -> paid; async failed ->
#        failed; expired -> expired
#   T10  a paid amount (or currency) that is not the attempt's, and one that
#        does not say, is flagged amount-mismatch; a second paid attempt for one
#        order is flagged second-payment; neither changes the state
#   T7   a test-mode event against a live attempt, and an event whose livemode
#        is not the mode of the secret that verified it, are refused BEFORE any
#        marker is written
#   T8   an event for an attempt this site did not make -> unknown-attempt; an
#        unhandled type (a refund) -> ignored; both leave a marker, so the
#        provider's retry is a duplicate
#   a delivery of the same event again -> duplicate, nothing applied twice
#   an event the table does not allow (a late `expired` on a paid attempt) is
#        out-of-order: recorded on the attempt, state unchanged
#   the same state twice -> no-change
#
# Sabotage: create the marker with a plain open instead of O_EXCL (the
# duplicate subtest applies twice); check the modes after the marker rather
# than before (the T7 subtest finds a marker); let `paid` skip the flags.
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
sub apply { my ( $e, %o ) = @_; return Lazysite::Payments::Record::apply_event( $lz, provider => 'stripe', mode => $o{mode} // 'test', ev => $e, ip => '198.51.100.7' ) }
sub markers { opendir my $d, "$lz/payments/events/stripe" or return (); return sort grep { !/^\./ } readdir $d }
sub get { my ($r) = Lazysite::Payments::Record::get( $lz, $_[0] ); return $r }
sub audit_lines { open my $fh, '<', "$lz/logs/audit.log" or return (); return grep { / \| payment \| / } <$fh> }

subtest 'T1: a paid event is applied: state, hand-off, one marker, one audit line' => sub {
    my $id = attempt();
    my $n  = () = audit_lines();
    my $r  = apply( ev( attempt => $id, id => 'evt_t1', session => 'cs_test_s1', payment => 'pi_t1' ) );
    is_deeply( [ @$r{qw(ok outcome state attempt)} ], [ 1, 'applied', 'paid', $id ], 'applied, paid' ) or diag explain $r;
    my $a = get($id);
    is( $a->{state}, 'paid', 'the record says paid' );
    is_deeply( $a->{handoff}, { state => 'pending', attempts => 0 }, 'the hand-off is pending' );
    is( $a->{payment_id}, 'pi_t1', 'the payment id is recorded' );
    is_deeply( $a->{flags}, [], 'no flags' );
    is_deeply( [ map { $_->{id} } @{ $a->{events} } ], ['evt_t1'], 'the event is listed' );
    is( $a->{events}[0]{type}, 'checkout.session.completed', 'with its type' );
    is_deeply( [ markers() ], ['evt_t1'], 'one marker, named by the event id' );
    is( sprintf( '%04o', ( stat "$lz/payments/events/stripe/evt_t1" )[2] & 07777 ), '0660', 'not world-readable' );
    is( scalar( () = audit_lines() ), $n + 1, 'one audit line' );
    like( ( audit_lines() )[-1], qr/ \| webhook:stripe \| payment \| \Q$id\E \| 198\.51\.100\.7 \| paid \| payments \| from=open mode=test event=evt_t1/,
        'naming the webhook, the attempt, the new state, the state it left and the event' );
    unlike( join( '', audit_lines() ), qr/sk_|whsec_|t=\d+,v1=/, 'and no secret or signature' );
};

subtest 'a delivery of the same event again is a duplicate and applies nothing' => sub {
    my $id = attempt();
    my $e  = ev( attempt => $id, id => 'evt_dup', payment => 'pi_dup' );
    my $r1 = apply($e);
    my $n  = () = audit_lines();
    my $r2 = apply($e);
    is( $r2->{outcome}, 'duplicate', 'duplicate' );
    ok( $r2->{ok}, 'and answered ok (200), so the provider stops retrying' );
    is( scalar @{ get($id)->{events} }, 1, 'the event is listed once' );
    is( scalar( () = audit_lines() ), $n, 'no second audit line' );
    is( $r1->{outcome}, 'applied', 'the first was applied' );
};

subtest 'T9: unpaid then async succeeded; async failed; expired' => sub {
    my $a = attempt();
    my $r = apply( ev( attempt => $a, id => 'evt_t9a', payment_status => 'unpaid' ) );
    is( $r->{state}, 'processing', 'unpaid: processing' );
    is( get($a)->{handoff}, undef, 'and no hand-off yet' );
    $r = apply( ev( attempt => $a, id => 'evt_t9b', type => 'checkout.session.async_payment_succeeded' ) );
    is( $r->{state}, 'paid', 'async succeeded: paid' );
    is( get($a)->{handoff}{state}, 'pending', 'hand-off pending' );
    my $b = attempt();
    apply( ev( attempt => $b, id => 'evt_t9c', payment_status => 'unpaid' ) );
    $r = apply( ev( attempt => $b, id => 'evt_t9d', type => 'checkout.session.async_payment_failed' ) );
    is( $r->{state}, 'failed', 'async failed: failed' );
    my $c = attempt();
    $r = apply( ev( attempt => $c, id => 'evt_t9e', type => 'checkout.session.expired' ) );
    is( $r->{state}, 'expired', 'expired: expired' );
};

subtest 'the table decides: a late event cannot take paid back; money after a failure is recorded' => sub {
    my $a = attempt();
    apply( ev( attempt => $a, id => 'evt_o1' ) );
    my $r = apply( ev( attempt => $a, id => 'evt_o2', type => 'checkout.session.expired' ) );
    is( $r->{outcome}, 'out-of-order', 'a late expiry on a paid attempt: out-of-order' );
    is( get($a)->{state}, 'paid', 'the state is unchanged' );
    is( scalar @{ get($a)->{events} }, 2, 'but the event is on the record' );
    $r = apply( ev( attempt => $a, id => 'evt_o3' ) );
    is( $r->{outcome}, 'no-change', 'a second paid event: no change' );
    my $f = attempt();
    apply( ev( attempt => $f, id => 'evt_o4', type => 'checkout.session.async_payment_failed' ) );
    $r = apply( ev( attempt => $f, id => 'evt_o5' ) );
    is( $r->{state}, 'paid', 'a payment that succeeds after a failure is recorded as paid' );
};

subtest 'T10: an amount that is not the attempt\'s, one that does not say, and a second payment are flagged' => sub {
    my $a = attempt();
    my $r = apply( ev( attempt => $a, id => 'evt_m1', amount => 2999 ) );
    is( $r->{state}, 'paid', 'money was taken, so it is paid' );
    is_deeply( get($a)->{flags}, ['amount-mismatch'], 'flagged amount-mismatch' );
    my $b = attempt();
    apply( ev( attempt => $b, id => 'evt_m2', currency => 'usd' ) );
    is_deeply( get($b)->{flags}, ['amount-mismatch'], 'another currency: flagged' );
    my $c = attempt( order_ref => 'SO0099' );
    apply( ev( attempt => $c, id => 'evt_m3' ) );
    is_deeply( get($c)->{flags}, [], 'a clean payment for another order: no flag' );
    my $d = attempt( order_ref => 'SO0099' );
    apply( ev( attempt => $d, id => 'evt_m4' ) );
    is_deeply( get($d)->{flags}, ['second-payment'], 'a second paid attempt for one order: second-payment' );
    is_deeply( get($c)->{flags}, [], 'the first is not re-flagged' );
    my $e = attempt( order_ref => 'SO0099' );
    apply( ev( attempt => $e, id => 'evt_m5', amount => 1 ) );
    is_deeply( get($e)->{flags}, [ 'amount-mismatch', 'second-payment' ], 'both flags, once each' );
    my $raw = decode_json( event_json( attempt => $c, id => 'x' ) );
    delete $raw->{data}{object}{amount_total};
    my $f = attempt( order_ref => 'SO0100' );
    $raw->{data}{object}{client_reference_id} = $raw->{data}{object}{metadata}{lazysite_payment} = $f;
    $raw->{id} = 'evt_m6';
    my ($noamt) = $P->parse_event( JSON::PP->new->encode($raw) );
    apply($noamt);
    is_deeply( get($f)->{flags}, ['amount-mismatch'], 'an event that does not say its amount cannot be told to match' );
};

subtest 'T7: the modes are compared before any marker is written' => sub {
    my $live = attempt( mode => 'live' );
    my @before = markers();
    my $r = apply( ev( attempt => $live, id => 'evt_x1' ), mode => 'test' );
    ok( !$r->{ok} && $r->{reason} eq 'mode-mismatch', 'a test-mode event against a live attempt: mode-mismatch' ) or diag explain $r;
    is_deeply( [ markers() ], \@before, 'no marker was written' );
    is( get($live)->{state}, 'open', 'the attempt is untouched' );
    my $t = attempt();
    $r = apply( ev( attempt => $t, id => 'evt_x2', livemode => 1 ), mode => 'test' );
    ok( !$r->{ok} && $r->{reason} eq 'mode-mismatch', 'livemode true, verified by the test secret: mode-mismatch' ) or diag explain $r;
    $r = apply( ev( attempt => $t, id => 'evt_x3', livemode => 0 ), mode => 'live' );
    ok( !$r->{ok} && $r->{reason} eq 'mode-mismatch', 'livemode false, verified by the live secret: mode-mismatch' );
    is_deeply( [ grep { /^evt_x/ } markers() ], [], 'still no marker' );
    is( get($t)->{state}, 'open', 'and the attempt is untouched' );
    $r = apply( ev( attempt => $live, id => 'evt_x4', livemode => 1 ), mode => 'live' );
    is( $r->{outcome}, 'applied', 'the same event in its own mode applies' );
};

subtest 'T8: an attempt this site did not make, an unhandled type: recorded and answered ok' => sub {
    my $r = apply( ev( attempt => 'a' x 32, id => 'evt_u1' ) );
    ok( $r->{ok}, 'ok' );
    is( $r->{outcome}, 'unknown-attempt', 'unknown-attempt' );
    is( apply( ev( attempt => 'a' x 32, id => 'evt_u1' ) )->{outcome}, 'duplicate', 'and its retry is a duplicate' );
    $r = apply( ev( no_attempt => 1, id => 'evt_u2' ) );
    is( $r->{outcome}, 'unknown-attempt', 'an event that names no attempt' );
    my $a = attempt();
    $r = apply( ev( attempt => $a, id => 'evt_u3', type => 'charge.dispute.created' ) );    # ruling 332: a refund is recorded now (t/unit/payments/91)
    is( $r->{outcome}, 'ignored', 'an unhandled type: ignored' );
    is( get($a)->{state}, 'open', 'the attempt is untouched' );
    ok( ( grep { $_ eq 'evt_u3' } markers() ), 'but it left a marker' );
    $r = apply( ev( id => 'evt_u4', type => 'charge.dispute.created', livemode => 1 ), mode => 'test' );
    ok( !$r->{ok} && $r->{reason} eq 'mode-mismatch', 'an unhandled event is still held to the mode check' );
};

subtest 'an unusable event or mode is refused, writing nothing' => sub {
    my @before = markers();
    for my $bad ( { ev => undef }, { ev => { id => 'x y', livemode => 0 } }, { mode => 'prod' }, { provider => '../x' } ) {
        my $r = Lazysite::Payments::Record::apply_event( $lz, provider => 'stripe', mode => 'test', ev => ev( id => 'evt_bad' ), %$bad );
        ok( !$r->{ok}, 'refused' );
    }
    is_deeply( [ markers() ], \@before, 'no marker written' );
};

subtest 'a marker that cannot be made is a refusal the provider retries, and the attempt is unchanged' => sub {
    my $a = attempt();
    my $dir = "$lz/payments/events/stripe";
    chmod 0500, $dir;
    SKIP: {
        skip 'a root process is not stopped by a directory mode', 2 if $> == 0;
        my $r = apply( ev( attempt => $a, id => 'evt_nm' ) );
        ok( !$r->{ok} && $r->{reason} eq 'unavailable', 'unavailable' );
        is( get($a)->{state}, 'open', 'the attempt is unchanged' );
    }
    chmod 0770, $dir;
};

done_testing();
