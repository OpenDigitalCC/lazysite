#!/usr/bin/perl
# SM1480 decision 4, ruling 327, ruling 371 (plan section 5, test cases 13 to 17): THE CACHED COPY OF A
# QUOTATION AND THE EVENTS THAT DROP IT, against the stand-in FakeOomShop.
#
#   * 13 a write drops the copy; a read rebuilds it from shop.basket and pay.payable; a read within the
#        ceiling is served from the copy with no call to Odoo
#   * 14 a staff edit behind lazysite's back is not seen before the ceiling and is seen after it; a
#        ceiling of 0 is none
#   * 15 a `paid` payment event for the order ends the record through by-order (here through the real
#        Payments::Record::apply_event); other events drop the copy; the token is forgotten at paid
#   * 16 `changed` at the payment start: refresh replaces the copy's version and basket; with no basket
#        it drops the copy
#   * 17 sign-out drops an account copy and refuses a read; a different session never gets the last
#        person's copy
#   * also: a cancelled order ends the record; an unreachable Odoo serves the last copy marked stale;
#        a record of a shape the code does not know is a miss; a copy write does not move `rev`
#
# Sabotage: serve the copy whatever its age (the ceiling subtest goes red); do not end the record on a
# `paid` event (the event subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use lib "$FindBin::Bin/../../../extensions/payments/lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper                    qw(site_tempdir);
use FakeOomShop                   ();
use Lazysite::Odoo::Basket::Store ();
use Lazysite::Odoo::Basket::Lines ();
use Lazysite::Odoo::Basket::Move  ();
use Lazysite::Odoo::Basket::Copy  ();
use Lazysite::Payments::Record    ();

my $S       = 'Lazysite::Odoo::Basket::Store';
my $C       = 'Lazysite::Odoo::Basket::Copy';
my $NOW     = 1_800_000_000;
my $docroot = site_tempdir();
my $lz      = "$docroot/lazysite";
mkdir $lz;

my $fake = FakeOomShop->new;
$fake->add_variant( 12, name => 'Rice', price => '3.20', stock => 10, uom => 'kg' );
$fake->add_variant( 13, name => 'Beans', price => '1.10', stock => 20 );
$fake->install;
my %BIND = ( create => 'b-create', member_create => 'b-mc', member_set => 'b-ms', member_read => 'b-mr', read => 'b-read', set => 'b-set', payable => 'b-pay' );
my %FORM = ( name => 'A. Customer', email => 'a@example.org', street => '1 High St', city => 'Leeds', zip => 'LS1 1AA', country => 'GB' );

sub rec_of { my ($k) = @_; my ($r) = $S->can('peek')->( $lz, $S->can('id_for')->($k) ); return $r }
sub guest {
    my ( $k, %lines ) = @_;
    for my $v ( sort keys %lines ) { Lazysite::Odoo::Basket::Lines::change( $lz, key => $k, op => 'add', variant => $v, quantity => $lines{$v}, now => $NOW ) }
    my $a = Lazysite::Odoo::Basket::Move::contact( $lz, docroot => $docroot, key => $k, contact => {%FORM}, bindings => \%BIND, now => $NOW );
    die 'no quotation: ' . encode_json($a) unless $a->{ok} && $a->{basket}{state} eq 'quotation';
    return $a->{basket}{order};
}
sub rd { my ( $k, %o ) = @_; return $C->can('view')->( $lz, docroot => $docroot, key => $k, bindings => \%BIND, now => $NOW, %o ) }

subtest 'a write drops the copy and a read rebuilds it from two reads' => sub {
    my $k    = 'guest-one-' . ( 'a' x 30 );
    my $name = guest( $k, 12 => '2' );
    is( rec_of($k)->{copy}, undef, 'a new quotation holds no copy' );
    $fake->reset_calls;
    my $a = rd($k);
    ok( $a->{ok},      'read' ) or diag explain $a;
    ok( !$a->{cached}, 'the first read is built' );
    is_deeply( [ map { $_->{role} } $fake->calls ], [qw(read payable)], 'from shop.basket and pay.payable' );
    is( $a->{basket}{totals}{total}, '7.68', 'totals as Odoo gives' );
    like( $a->{basket}{version}, qr/\Av1:[0-9a-f]{64}\z/, 'with the version' );
    is( $a->{basket}{can_pay}, 1, 'payable' );
    my $rev  = rec_of($k)->{rev};
    my $copy = rec_of($k)->{copy};
    is( $copy->{version}, $a->{basket}{version}, 'the record holds the copy and its version' );
    is( $copy->{at},      $NOW,                  'and when it was read' );
    $fake->reset_calls;
    my $b = rd($k);
    ok( $b->{cached}, 'a second read is the copy' );
    is( scalar $fake->calls, 0, 'and asks Odoo nothing' );
    is_deeply( $b->{basket}, $a->{basket}, 'the same basket' );
    is( $b->{rev}, $rev, 'a copy write did not move rev' );
    unlike( encode_json($b), qr/\Q$fake->{orders}{$name}{token}\E/, 'the answer has no token' );

    $fake->reset_calls;
    my $w = $C->can('quotation_change')->( $lz, docroot => $docroot, key => $k, bindings => \%BIND, op => 'add', variant => 13, quantity => '3', now => $NOW );
    ok( $w->{ok}, 'a write' ) or diag explain $w;
    is_deeply( [ map { $_->{role} } $fake->calls ], [qw(read payable set read payable)], 'reads the lines to add to, writes, then rebuilds from two reads' );
    is_deeply( [ map { "$_->{variant}:$_->{quantity}" } @{ $w->{basket}{lines} } ], [ '12:2', '13:3' ], 'the answer has the new line' );
    isnt( $w->{basket}{version}, $a->{basket}{version}, 'and a new version' );
    my $call = ( $fake->calls_for('set') )[0];
    is( $call->{engine}{order}, $fake->order($name)->{id}, 'the write named the order, by its id, as the engine\'s parameter' );
    is( $call->{engine}{access_token}, $fake->order($name)->{token}, 'and the token' );
    is( $call->{input}{quantity},      '3', 'the quantity as text' );
    ok( $w->{rev} > $rev, 'a write moves rev' ) or diag "rev $w->{rev} vs $rev";
    $w = $C->can('quotation_change')->( $lz, docroot => $docroot, key => $k, bindings => \%BIND, op => 'set', variant => 13, quantity => '1', now => $NOW, rev => 0 );
    is( $w->{kind}, 'changed', 'a stale rev is `changed`' );
    $w = $C->can('quotation_change')->( $lz, docroot => $docroot, key => $k, bindings => \%BIND, op => 'remove', variant => 13, now => $NOW );
    is( scalar @{ $w->{basket}{lines} }, 1, 'a remove' );
    $fake->fail_role( set => { ok => 0, kind => 'refused', code => 'insufficient-stock' } );
    $w = $C->can('quotation_change')->( $lz, docroot => $docroot, key => $k, bindings => \%BIND, op => 'set', variant => 13, quantity => '99', now => $NOW );
    is( $w->{kind},    'stock',              'a stock refusal is `stock`' );
    is( $w->{code},    'insufficient-stock', 'naming which' );
    is( $w->{variant}, 13,                   'and the line' );
    $fake->fail_role( set => undef );
};

subtest 'a staff edit is not seen before the ceiling and is after it' => sub {
    my $k    = 'guest-two-' . ( 'b' x 30 );
    my $name = guest( $k, 12 => '1' );
    my $a    = rd( $k, ceiling => 900 );
    is( $a->{basket}{lines}[0]{quantity}, '1', 'read' );
    $fake->staff_edit( $name, 12, '4' );
    my $b = rd( $k, ceiling => 900, now => $NOW + 899 );
    ok( $b->{cached}, 'within the ceiling it is the copy' );
    is( $b->{basket}{lines}[0]{quantity}, '1', 'which does not show the edit' );
    my $c = rd( $k, ceiling => 900, now => $NOW + 900 );
    ok( !$c->{cached}, 'at the ceiling it is rebuilt' );
    is( $c->{basket}{lines}[0]{quantity}, '4', 'and shows the edit' );
    $fake->staff_edit( $name, 12, '5' );
    my $d = rd( $k, ceiling => 0, now => $NOW + 100000 );
    ok( $d->{cached}, 'a ceiling of 0 is none' );
    my $e = rd( $k, now => $NOW + 901 + 900 );
    ok( !$e->{cached}, 'the default is 900 seconds' );
    is( $e->{basket}{lines}[0]{quantity}, '5', 'and shows it' );
};

subtest 'a payment event for the order ends or drops, through by-order' => sub {
    my $k    = 'guest-three-' . ( 'c' x 30 );
    my $name = guest( $k, 12 => '1' );
    rd($k);
    ok( rec_of($k)->{copy}, 'a copy' );
    my $id = $S->can('id_for')->($k);
    my $att = ( Lazysite::Payments::Record::new_attempt( $lz, provider => 'stripe', mode => 'test', order_ref => $name, amount => 384, currency => 'GBP', actor => 'visitor:' . ( 'a' x 16 ), now => $NOW ) )[0];
    ok( $att, 'an attempt for the order' );
    my %ev = ( id => 'evt_1', kind => 'checkout.session.completed', livemode => 0, attempt => $att->{id}, created => $NOW, amount => 384, currency => 'GBP', session => 'cs_1', payment => 'pi_1' );
    my $r = Lazysite::Payments::Record::apply_event( $lz, provider => 'stripe', mode => 'test', ev => { %ev, outcome => 'processing' }, now => $NOW );
    is( $r->{outcome}, 'applied', 'a processing event is applied' ) or diag explain $r;
    is( rec_of($k)->{copy},  undef,       'and drops the copy' );
    is( rec_of($k)->{state}, 'quotation', 'the quotation stands' );
    rd($k);
    $r = Lazysite::Payments::Record::apply_event( $lz, provider => 'stripe', mode => 'test', ev => { %ev, id => 'evt_2', outcome => 'paid' }, now => $NOW );
    is( $r->{state}, 'paid', 'a paid event is applied' ) or diag explain $r;
    my $rec = rec_of($k);
    is( $rec->{state}, 'ended', 'and ends the basket' );
    is( $rec->{token}, undef,   'the token is forgotten' );
    is( $rec->{copy},  undef,   'and the copy' );
    is( $rec->{order}, $name,   'the order is kept' );
    my $after = rd($k);
    is( $after->{basket}{state}, 'lines', 'a read after is a fresh basket' );
    is( $C->can('order_event')->( $lz, 'S99999', 'paid' ), 0, 'an order no record names changes nothing' );
    is( $C->can('order_event')->( $lz, '../x', 'paid' ), 0, 'nor an order that is not a name' );
    my $k2 = 'guest-four-' . ( 'd' x 30 );
    my $n2 = guest( $k2, 13 => '1' );
    rd($k2);
    ok( $C->can('order_event')->( $lz, $n2, 'refunded' ), 'a refund' );
    is( rec_of($k2)->{copy},  undef,       'drops the copy' );
    is( rec_of($k2)->{state}, 'quotation', 'and does not end it' );
};

subtest 'the payment start replaces the copy or drops it' => sub {
    my $k    = 'guest-five-' . ( 'e' x 30 );
    my $name = guest( $k, 12 => '1' );
    my $a    = rd($k);
    my $v2   = 'v1:' . ( 'b' x 64 );
    my $nb   = { %{ $a->{basket} }, version => $v2 };
    ok( $C->can('refresh')->( $lz, key => $k, version => $v2, basket => $nb, now => $NOW ), 'refresh with a basket' );
    $fake->reset_calls;
    my $b = rd($k);
    is( $b->{basket}{version}, $v2, 'the read shows the version the payment start read' );
    is( scalar $fake->calls,   0,   'from the copy' );
    ok( $C->can('refresh')->( $lz, key => $k, version => $v2, now => $NOW ), 'refresh with no basket' );
    is( rec_of($k)->{copy},    undef, 'drops the copy' );
    is( rec_of($k)->{version}, $v2,   'and keeps the version' );
    my $c = rd($k);
    ok( !$c->{cached}, 'the next read rebuilds' );
    isnt( $c->{basket}{version}, $v2, 'from Odoo' );
};

subtest 'an account copy is not served without the session or to another one' => sub {
    my $k = 'member-one-' . ( 'm' x 30 );
    my %who = ( docroot => $docroot, key => $k, bindings => \%BIND, ctx => { odoo_session => 'sess-A' }, session => 1, now => $NOW );
    Lazysite::Odoo::Basket::Move::member_change( $lz, %who, op => 'add', variant => 12, quantity => '1' );
    my $a = rd( $k, %who );
    ok( $a->{ok}, 'read as the person' ) or diag explain $a;
    is( $a->{basket}{as}, 'account', 'an account basket' );
    $fake->reset_calls;
    my $b = rd( $k, %who );
    ok( $b->{cached}, 'served from the copy' );
    my $out = rd( $k, %who, session => 0, ctx => {} );
    is( $out->{kind},       'signin-required', 'signed out is signin-required' );
    is( rec_of($k)->{copy}, undef,             'and the copy is dropped' );
    my $in = rd( $k, %who );
    ok( !$in->{cached}, 'signing in again rebuilds' );
    $fake->reset_calls;
    my $other = rd( $k, %who, ctx => { odoo_session => 'sess-B' } );
    ok( !$other->{cached}, 'another session never gets the last copy' );
    is( scalar( () = $fake->calls_for('member_read') ), 1, 'it reads for itself' );
    is( $other->{basket}{lines}[0]{quantity} // 0, 0, 'the other person\'s basket is empty, not the first person\'s' ) if @{ $other->{basket}{lines} };
    is_deeply( $other->{basket}{lines}, [], 'no lines of the first person' ) unless @{ $other->{basket}{lines} };
};

subtest 'a gone order ends the record, an unreachable Odoo serves the last copy, an unknown shape is a miss' => sub {
    my $k    = 'guest-six-' . ( 'f' x 30 );
    my $name = guest( $k, 12 => '1' );
    rd($k);
    $fake->fail_role( read => { ok => 0, kind => 'transport-failure' } );
    my $s = rd( $k, now => $NOW + 5000 );
    ok( $s->{cached} && $s->{stale}, 'an unreachable Odoo serves the last copy marked stale' );
    is( $s->{basket}{lines}[0]{variant}, 12, 'with its lines' );
    $fake->fail_role( read => undef );
    my $k0 = 'guest-seven-' . ( 'g' x 30 );
    guest( $k0, 12 => '1' );
    $fake->fail_role( read => { ok => 0, kind => 'transport-failure' } );
    is( rd($k0)->{kind}, 'unavailable', 'with no copy it is unavailable' );
    $fake->fail_role( read => undef );
    $fake->cancel($name);
    my $g = rd( $k, now => $NOW + 5000 );
    ok( $g->{ended}, 'a cancelled order ends the basket' ) or diag explain $g;
    is( rec_of($k)->{state}, 'ended', 'in the record' );
    is( $g->{basket}{state}, 'lines', 'and shows a fresh basket' );
    my $k2 = 'guest-eight-' . ( 'h' x 30 );
    guest( $k2, 12 => '1' );
    $S->can('update')->( $lz, $S->can('id_for')->($k2), sub { $_[0]{copy} = { v => 2, at => $NOW, who => 'guest', basket => { state => 'quotation' } }; 1 }, now => $NOW );
    my $m = rd($k2);
    ok( $m->{ok} && !$m->{cached}, 'a copy of a shape not known is a miss' );
    my $k3 = 'guest-nine-' . ( 'i' x 30 );
    my $n3 = guest( $k3, 12 => '1' );
    $fake->fail_role( read => { ok => 0, kind => 'refused', code => 'not-yours' } );
    ok( rd($k3)->{ended}, 'not-yours ends the basket' );
    $fake->fail_role( read => undef );
};

# SM1480 ruling 372, A0: the shop pack's `order` is Odoo's integer id; pay.payable's is the name.
subtest 'A0: the shop operations are given the order\'s id and pay.payable its name' => sub {
    my $k    = 'guest-ten-' . ( 'j' x 30 );
    my $name = guest( $k, 12 => '1' );
    my $o    = $fake->order($name);
    my $r    = rec_of($k);
    is( $r->{order_id}, $o->{id}, 'the record keeps the id beside the name' );
    is( $r->{order},    $name,    'and the name' );
    unlike( $name, qr/\A[0-9]+\z/, 'the name is not an integer' );
    $fake->reset_calls;
    my $a = rd($k);
    ok( $a->{ok} && !$a->{ended}, 'the read finds the order (the stand-in refuses a name where the id is due)' ) or diag explain $a;
    is( ( $fake->calls_for('read') )[0]{engine}{order},    $o->{id}, 'shop.basket is given the id' );
    is( ( $fake->calls_for('payable') )[0]{engine}{order}, $name,    'pay.payable is given the name' );
    unlike( encode_json($a), qr/order_id|\b\Q$o->{id}\E\b/, 'the id is in no answer to the browser' );

    # a record made before the id was kept has none, and is given the name as it always was
    $S->can('update')->( $lz, $S->can('id_for')->($k), sub { delete $_[0]{order_id}; 1 }, now => $NOW );
    is_deeply( $S->can('shop_engine')->( rec_of($k) ), { order => $name, access_token => $o->{token} }, 'an old record reads without an id' );
};

done_testing;
