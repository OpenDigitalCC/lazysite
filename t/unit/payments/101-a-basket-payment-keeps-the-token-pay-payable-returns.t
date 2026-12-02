#!/usr/bin/perl
# n965 (ruling 353, boom 0.54): A BASKET PAYMENT KEEPS THE ORDER'S ACCESS TOKEN THAT pay.payable RETURNS.
#
# A visitor paying for a basket names no order, so the request has no token. From boom 0.54 the
# basket answer of pay.payable carries the found order's portal token, and the start keeps it with
# the attempt, so pay.settle runs with it.
#
#   * a basket start whose answer carries a token: the attempt stores it, the hand-off sends it
#   * an answer with no token (an older boom): the attempt has none, and is held `no-access-token`
#   * a malformed token (a reference, too long, a space): dropped, the start is not refused
#   * a named order with its token: the request's token is the one kept, the answer's is ignored
#   * the token is in nothing the visitor, the status route or the log reads
#
# Sabotage: drop the `$token = $pay->{access_token}` line of lazysite-pay.pl (the first subtest goes red);
# let the answer's token replace the request's (the named-order subtest goes red); skip the format
# check in Oom::payable (the malformed subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeStripe qw(event_json);
use FakeOomPay ();
use PayTest    qw(pay_site hit visitor start);
use Lazysite::Payments::Handoff  ();
use Lazysite::Payments::Oom      ();
use Lazysite::Payments::Record   ();
use Lazysite::Payments::Provider ();

my %CFG = ( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
    payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record', payments_choices_binding => 'shop-choices',
    payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );

my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my $KEY = 'visitorkey0123456789';
my $oom;
my $N  = 0;
my $T0 = 1_700_000_000;

# The stand-in Odoo; the basket is found by the visitor key this wrapper puts in the context (the
# real one comes from the visitor's cookie).
sub fresh {
    my (%o) = @_;
    $oom = FakeOomPay->new(%o);
    my $inner = $oom->caller_sub;
    no warnings 'once';
    $Lazysite::Payments::Oom::CALLER = sub { my ( $role, $in, $eng, $ctx ) = @_; return $inner->( $role, $in, $eng, { %{ $ctx || {} }, visitor_key => $KEY } ) };
    return $oom;
}
sub order    { return $oom->add_order( sprintf( 'S%05d', ++$N ), @_ ) }
sub attempts { my ($s) = @_; my ($all) = Lazysite::Payments::Record::all_attempts( $s->{lz} ); return sort { $a->{created} <=> $b->{created} || $a->{id} cmp $b->{id} } @$all }
sub get      { my ( $s, $id ) = @_; my ($r) = Lazysite::Payments::Record::get( $s->{lz}, $id ); return $r }
sub flat     { return JSON::PP->new->canonical->encode( $_[0] ) }

# The attempt is paid, as the webhook would make it, and the hand-off runs.
sub settle {
    my ( $s, $a ) = @_;
    my ( $e, $w ) = $P->parse_event( event_json( attempt => $a->{id}, id => 'evt_b' . ++$N, session => $a->{session_id}, payment => "pi_b$N" ) );
    die $w unless $e;
    Lazysite::Payments::Record::apply_event( $s->{lz}, provider => 'stripe', mode => 'test', ev => $e, now => $T0 );
    return Lazysite::Payments::Handoff::run( docroot => $s->{d}, now => $T0 + 10 );
}

subtest 'a basket start keeps the token the answer carries, and the hand-off sends it' => sub {
    fresh( basket_token => 1 );
    my $s = pay_site(%CFG);
    my $o = order( visitor => $KEY );
    my ( $c, $t ) = visitor($s);
    my ( $st, $r ) = start( $s, $c, $t );
    is( $st, 200, 'started, with no order named' );
    my ($a) = attempts($s);
    is( $a->{order_ref}, $o->{name}, 'for the basket\'s order' );
    is( $a->{access_token}, $o->{token}, 'the attempt holds the token pay.payable returned' );
    unlike( flat($r), qr/\Q$o->{token}\E/, 'it is not in the answer to the visitor' );
    my ( $sst, $sr ) = hit( $s, qs => "status=$a->{id}" );
    unlike( flat($sr), qr/\Q$o->{token}\E/, 'nor in the status route' );
    my ( $rows, $why ) = Lazysite::Payments::Record::read_calls( $s->{lz} );
    unlike( flat($rows), qr/\Q$o->{token}\E/, 'nor in the call record' );
    my ($p) = $oom->calls_of('payable');
    ok( !exists $p->{input}{access_token}, 'the request to pay.payable named no token' );

    settle( $s, $a );
    my ($c1) = $oom->calls_of('record');
    is( $c1->{engine}{access_token}, $o->{token}, 'the hand-off sends it in pay.settle' );
    is( get( $s, $a->{id} )->{handoff}{state}, 'done', 'and the payment is recorded' );
};

subtest 'an answer with no token (an older boom): the attempt has none, as before' => sub {
    fresh();
    my $s = pay_site(%CFG);
    my $o = order( visitor => $KEY );
    my ( $c, $t ) = visitor($s);
    my ( $st, undef ) = start( $s, $c, $t );
    is( $st, 200, 'started' );
    my ($a) = attempts($s);
    ok( !exists $a->{access_token}, 'the attempt has no token' );
    settle( $s, $a );
    is( scalar( () = $oom->calls_of('record') ), 0, 'pay.settle was not called' );
    my $h = get( $s, $a->{id} )->{handoff};
    is_deeply( [ @$h{qw(state reason)} ], [ 'flagged', 'no-access-token' ], 'held, with the reason' );
};

subtest 'a malformed token in the answer is dropped, and the start goes on' => sub {
    for my $bad ( [ 'a reference', { a => 1 } ], [ 'too long', 'x' x 129 ], [ 'a space', 'has space' ], [ 'empty', '' ], [ 'a newline', "a\nb" ] ) {
        my ( $name, $val ) = @$bad;
        fresh( basket_token => $val );
        my $s = pay_site(%CFG);
        order( visitor => $KEY );
        my ( $c, $t ) = visitor($s);
        my ($st) = start( $s, $c, $t );
        is( $st, 200, "$name: the start is not refused" );
        my ($a) = attempts($s);
        ok( !exists $a->{access_token}, "$name: no token is kept" );
    }
    # the largest that is allowed
    fresh( basket_token => 'y' x 128 );
    my $s = pay_site(%CFG);
    order( visitor => $KEY );
    my ( $c, $t ) = visitor($s);
    start( $s, $c, $t );
    my ($a) = attempts($s);
    is( $a->{access_token}, 'y' x 128, '128 visible characters are kept' );

    # the wrapper itself
    my $r = Lazysite::Payments::Oom::payable( $s->{d}, 'shop-payable', {}, mode => 'public' );
    is( $r->{access_token}, 'y' x 128, 'Oom::payable passes a good token through' );
};

subtest 'a named order with its token: the request\'s token is kept, the answer\'s is ignored' => sub {
    fresh( basket_token => 'tok-from-the-answer' );
    my $s = pay_site(%CFG);
    my $o = order();
    my ( $c, $t ) = visitor($s);
    my ($st) = start( $s, $c, $t, body => { order => $o->{name}, access_token => $o->{token} } );
    is( $st, 200, 'started' );
    my ($a) = attempts($s);
    is( $a->{access_token}, $o->{token}, 'the attempt holds the request\'s token' );

    # even when the answer does carry one (it does not, with an order named, from boom 0.54)
    fresh();
    my $cb = $Lazysite::Payments::Oom::CALLER;
    local $Lazysite::Payments::Oom::CALLER = sub {
        my $x = $cb->(@_);
        $x->{report}{access_token} = 'tok-forced' if ref $x eq 'HASH' && ref $x->{report} eq 'HASH';
        return $x;
    };
    my $s2 = pay_site(%CFG);
    my $p = order();
    my ( $c2, $t2 ) = visitor($s2);
    start( $s2, $c2, $t2, body => { order => $p->{name}, access_token => $p->{token} } );
    ($a) = attempts($s2);
    is( $a->{access_token}, $p->{token}, 'a token in the answer does not replace the one the request named' );
};

done_testing();
