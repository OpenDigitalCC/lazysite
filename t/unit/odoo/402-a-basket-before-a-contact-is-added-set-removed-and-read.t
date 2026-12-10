#!/usr/bin/perl
# SM1480 decision 4, SM1514 R1, ruling 371 (plan section 7, test cases 1 and 7): THE
# LINES MODEL - what a visitor does to a basket before a contact is given.
#
#   * create, add, set, remove and read: add adds, set is absolute, 0 removes, removing
#     what is not there is no error, and looking at a basket makes no record
#   * a quantity is text and never a float: 1.5 and 1.25 make 2.75; a number the way
#     JSON sends it is taken as its text; a sign, an exponent, text, 7 decimals and a
#     reference are refused
#   * a variant is a whole number above zero; a basket holds at most 50 lines, and a
#     line already there can still be changed at the cap
#   * `rev`: a stale revision changes nothing and the answer is the basket as it now is
#   * the answer is the plan's basket object, with totals.complete 0 and no price a
#     caller did not read from Odoo; it names no token, no visitor key, no record name
#   * a record that is not in `lines` is not changed here; an ended one starts afresh;
#     a hold that ended says so in a notice (an add) or `expired` (a set or remove)
#   * a held lock is `busy` and the site's record cap is `full`
#
# Sabotage: let `add` replace the quantity instead of adding (the add subtest goes
# red); skip the rev comparison (the rev subtest goes red); drop the 50-line cap.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(site_tempdir);
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use Lazysite::Odoo::Basket::Store ();
use Lazysite::Odoo::Basket::Lines ();

my $S   = 'Lazysite::Odoo::Basket::Store';
my $L   = 'Lazysite::Odoo::Basket::Lines';
my $NOW = 1_800_000_000;
my $DAY = 86400;
my $lz  = site_tempdir() . '/lazysite';
mkdir $lz;
$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';

my $KEY = 'visitor-key-' . ( 'q' x 31 );
sub chg  { my (%o) = @_; return $L->can('change')->( $lz, key => $KEY, now => $NOW, %o ) }
sub view { return $L->can('view')->( $lz, key => $KEY, now => $NOW, @_ ) }
sub qty_of { my ( $a, $v ) = @_; my ($l) = grep { $_->{variant} == $v } @{ $a->{basket}{lines} }; return $l ? $l->{quantity} : undef }
sub record { my ($r) = $S->can('get')->( $lz, $S->can('id_for')->($KEY), now => $NOW ); return $r }

subtest 'looking at a basket makes no record' => sub {
    my $a = view();
    ok( $a->{ok}, 'ok' );
    is( $a->{rev}, 0, 'revision 0' );
    is_deeply( $a->{basket}{lines}, [], 'no lines' );
    is( $a->{basket}{state},            'lines', 'state lines' );
    is( $a->{basket}{units},            '0',     'no units' );
    is( $a->{basket}{totals}{complete}, 0,       'totals are not complete' );
    ok( !-e "$lz/odoo", 'nothing was made on disk' );
    my $nokey = $L->can('view')->( $lz, key => undef );
    is( $nokey->{kind}, 'invalid', 'no visitor key is invalid' );
};

subtest 'add adds, set is absolute, 0 removes' => sub {
    my $a = chg( op => 'add', variant => 12, quantity => '1' );
    ok( $a->{ok}, 'the first add' ) or diag explain $a;
    is( $a->{rev},        1,   'revision 1' );
    is( qty_of( $a, 12 ), '1', 'one of 12' );
    $a = chg( op => 'add', variant => 12, quantity => '2' );
    is( qty_of( $a, 12 ), '3', 'add sums: 1 + 2 = 3' );
    $a = chg( op => 'add', variant => 13, quantity => '1.5' );
    $a = chg( op => 'add', variant => 13, quantity => '1.25' );
    is( qty_of( $a, 13 ),    '2.75', 'decimal text sums exactly: 1.5 + 1.25' );
    is( $a->{basket}{units}, '5.75', 'units is the exact sum' );
    $a = chg( op => 'set', variant => 12, quantity => '7' );
    is( qty_of( $a, 12 ), '7', 'set is absolute' );
    $a = chg( op => 'set', variant => 12, quantity => '0' );
    is( qty_of( $a, 12 ), undef, 'set 0 removes' );
    $a = chg( op => 'remove', variant => 13 );
    ok( $a->{ok}, 'remove' );
    is_deeply( $a->{basket}{lines}, [], 'the basket is empty' );
    $a = chg( op => 'remove', variant => 99 );
    ok( $a->{ok}, 'removing what is not there is no error' );
    $a = chg( op => 'set', variant => 20, quantity => 4 );
    is( qty_of( $a, 20 ), '4', 'a number as JSON sends it is its text' );
    like( encode_json( $a->{basket}{lines}[0] ), qr/"quantity":"4"/, 'quoted in the JSON' );
    $a = chg( op => 'set', variant => 21, quantity => '0' );
    ok( $a->{ok}, 'set 0 of a line never held is no error' );
    is( qty_of( view(), 21 ), undef, 'and makes no line' );
    chg( op => 'remove', variant => 20 );
    my $r = record();
    is( $r->{created}, $NOW, 'the record keeps its own clock after the basket is emptied' );
};

subtest 'the answer is the basket object and holds nothing it should not' => sub {
    chg( op => 'set', variant => 5, quantity => '2' );
    my $a = view();
    my $b = $a->{basket};
    is_deeply( [ sort keys %$b ], [ sort qw(state order as currency lines units totals version expires notices can_pay) ], 'the plan\'s fields' );
    is( $b->{totals}{complete}, 0,       'complete is 0 before a quotation' );
    is( $b->{can_pay},          0,       'cannot pay before a quotation' );
    is( $b->{order},            undef,   'no order' );
    is( $b->{as},               'guest', 'as a guest' );
    like( $b->{expires}, qr/\A2027-01-\d\dT\d\d:\d\d:\d\dZ\z/, 'held until an ISO time, 7 days on' );
    is_deeply( [ sort keys %{ $b->{lines}[0] } ], [ sort qw(variant name quantity uom unit subtotal total band orderable reason) ], 'a line\'s fields' );
    is( $b->{lines}[0]{unit}, undef, 'no price a caller did not read from Odoo' );
    my $json = encode_json($a);
    my $id   = $S->can('id_for')->($KEY);
    my $vid  = $S->can('visitor_for')->($KEY);
    unlike( $json, qr/\Q$KEY\E/, 'the visitor key is not in it' );
    unlike( $json, qr/\Q$id\E/,  'nor the record\'s name' );
    unlike( $json, qr/\Q$vid\E/, 'nor the visitor tag' );
    unlike( $json, qr/token/i,   'nor a token' );
    my $p = $L->can('view')->( $lz, key => $KEY, now => $NOW,
        priced => { 5 => { name => 'Rice', uom => 'kg', unit => '3.20', subtotal => '6.40', total => '7.68', band => 'available', orderable => 1, reason => '' } }, currency => 'GBP' );
    is( $p->{basket}{lines}[0]{name},   'Rice', 'a price read from Odoo is shown' );
    is( $p->{basket}{lines}[0]{total},  '7.68', 'as Odoo gave it' );
    is( $p->{basket}{currency},         'GBP',  'with its currency' );
    is( $p->{basket}{totals}{complete}, 0,      'and the totals are still not complete' );
    chg( op => 'remove', variant => 5 );
};

subtest 'a quantity is text of a number; a variant a whole number above zero' => sub {
    for my $q ( 'abc', '-1', '+1', '1e3', '1,5', '', ' 1', '1 ', '1.1234567', '1234567890', '0x10', undef, [1], { a => 1 } ) {
        my $a = chg( op => 'set', variant => 30, quantity => $q );
        is( $a->{kind}, 'invalid', 'refused: ' . ( !defined $q ? 'undef' : ref $q ? ref $q : "'$q'" ) );
    }
    my $zero = chg( op => 'add', variant => 30, quantity => '0' );
    is( $zero->{kind}, 'invalid', 'adding nothing is refused' );
    my $dec = chg( op => 'add', variant => 30, quantity => '0.000001' );
    ok( $dec->{ok}, 'a millionth is a quantity' );
    is( qty_of( $dec, 30 ), '0.000001', 'kept as text' );
    chg( op => 'remove', variant => 30 );
    for my $v ( 'x', '1.5', '0', '-3', '', undef, '99999999999', '2147483648', [1] ) {
        my $a = chg( op => 'add', variant => $v, quantity => '1' );
        is( $a->{kind}, 'invalid', 'bad variant: ' . ( !defined $v ? 'undef' : ref $v ? ref $v : "'$v'" ) );
    }
    for my $op ( undef, '', 'delete', 'ADD', [] ) {
        is( chg( op => $op, variant => 1, quantity => '1' )->{kind}, 'invalid', 'bad operation: ' . ( $op // 'undef' ) );
    }
    ok( !$S->can('count')->($lz) || scalar @{ record()->{lines} } == 0, 'and none of it reached the record' );
    my $big = chg( op => 'set', variant => 31, quantity => '999999999' );
    ok( $big->{ok}, 'the largest quantity' );
    my $over = chg( op => 'add', variant => 31, quantity => '1' );
    is( $over->{kind},        'invalid',   'adding past it is refused' );
    is( qty_of( view(), 31 ), '999999999', 'and the line is as it was' );
    chg( op => 'remove', variant => 31 );
};

subtest 'a basket holds at most 50 lines' => sub {
    my $a;
    for my $v ( 1 .. 50 ) { $a = chg( op => 'add', variant => $v, quantity => '1' ) }
    ok( $a->{ok}, 'the 50th line' );
    is( scalar @{ $a->{basket}{lines} }, 50, '50 lines' );
    $a = chg( op => 'add', variant => 51, quantity => '1' );
    is( $a->{kind}, 'invalid', 'the 51st is refused' );
    like( $a->{error}, qr/at most 50/, 'and says why' );
    is( scalar @{ $a->{basket}{lines} }, 50, 'the answer carries the basket as it is' );
    $a = chg( op => 'add', variant => 7, quantity => '2' );
    ok( $a->{ok}, 'a line already there can still change at the cap' );
    is( qty_of( $a, 7 ), '3', 'to 3' );
    $a = chg( op => 'remove', variant => 1 );
    $a = chg( op => 'add',    variant => 51, quantity => '1' );
    ok( $a->{ok}, 'room again after a removal' );
    chg( op => 'remove', variant => $_ ) for 2 .. 51;
    is_deeply( view()->{basket}{lines}, [], 'emptied' );
};

subtest 'rev: a stale one changes nothing and the answer is the basket as it is' => sub {
    my $a   = chg( op => 'set', variant => 40, quantity => '1' );
    my $rev = $a->{rev};
    my $b   = chg( op => 'set', variant => 40, quantity => '2', rev => $rev );
    ok( $b->{ok}, 'the current rev is taken' );
    is( $b->{rev}, $rev + 1, 'and moves it on' );
    my $c = chg( op => 'set', variant => 40, quantity => '9', rev => $rev );
    is( $c->{kind},           'changed', 'the old rev is changed' );
    is( qty_of( $c, 40 ),     '2',       'the answer carries the basket as it now is' );
    is( $c->{rev},            $b->{rev}, 'and its rev' );
    is( qty_of( view(), 40 ), '2',       'nothing was written' );
    my $d = chg( op => 'remove', variant => 40, rev => 0 );
    is( $d->{kind}, 'changed', 'a remove with a stale rev is changed too' );
    my $e = chg( op => 'set', variant => 40, quantity => '3', rev => 'x' );
    is( $e->{kind}, 'invalid', 'a rev that is not a number is invalid' );
    $e = chg( op => 'set', variant => 40, quantity => '3', rev => '-1' );
    is( $e->{kind}, 'invalid', 'a negative one too' );
    chg( op => 'remove', variant => 40 );
    unlink "$lz/odoo/basket/" . $S->can('id_for')->($KEY) . '.json';
    my $new = chg( op => 'add', variant => 41, quantity => '1', rev => 0 );
    ok( $new->{ok}, 'rev 0 is a basket that does not exist yet' );
    unlink "$lz/odoo/basket/" . $S->can('id_for')->($KEY) . '.json';
    my $gone = chg( op => 'add', variant => 41, quantity => '1', rev => 4 );
    is( $gone->{kind}, 'changed', 'a rev of a basket that is gone is changed' );
    is_deeply( $gone->{basket}{lines}, [], 'with the empty basket' );
    my ($made) = $S->can('get')->( $lz, $S->can('id_for')->($KEY), now => $NOW );
    ok( !$made, 'and no record was made' );
};

subtest 'a record that is not in lines is not changed here' => sub {
    chg( op => 'set', variant => 50, quantity => '1' );
    my $id = $S->can('id_for')->($KEY);
    $S->can('update')->( $lz, $id, sub { $_[0]{state} = 'creating'; $_[0]{contact} = { email => 'a@example.org' }; 1 }, now => $NOW );
    my $a = chg( op => 'add', variant => 51, quantity => '1' );
    is( $a->{kind},  'not-lines', 'creating is not a pre-contact basket' );
    is( $a->{state}, 'creating',  'and says which state' );
    $S->can('update')->( $lz, $id, sub { $_[0]{state} = 'quotation'; $_[0]{lines} = []; $_[0]{contact} = undef; $_[0]{order} = 'S1'; 1 }, now => $NOW );
    is( chg( op => 'set', variant => 51, quantity => '1' )->{kind}, 'not-lines', 'a quotation is not either' );
    is( chg( op => 'remove', variant => 51 )->{kind}, 'not-lines', 'nor to remove from' );
    $S->can('update')->( $lz, $id, sub { $_[0]{state} = 'ended'; 1 }, now => $NOW );
    my $e = view();
    is( $e->{basket}{state}, 'ended', 'an ended one can be read as ended' );
    $a = chg( op => 'add', variant => 52, quantity => '2', now => $NOW + 100 );
    ok( $a->{ok}, 'an add to an ended one starts a fresh cycle' );
    is( $a->{basket}{state}, 'lines', 'in lines' );
    is_deeply( [ map { $_->{variant} } @{ $a->{basket}{lines} } ], [52], 'with only the new line' );
    is( record()->{created}, $NOW + 100, 'its clock starts then' );
    chg( op => 'remove', variant => 52, now => $NOW + 100 );
};

subtest 'a hold that ended says so' => sub {
    unlink "$lz/odoo/basket/" . $S->can('id_for')->($KEY) . '.json';
    chg( op => 'set', variant => 60, quantity => '1' );
    my $late = $NOW + 7 * $DAY + 5;
    my $v    = view( now => $late );
    ok( $v->{ok}, 'a read after day 7 is ok' );
    is_deeply( $v->{basket}{lines}, [], 'with an empty basket' );
    is( $v->{basket}{notices}[0]{kind}, 'expired-hold', 'and says the hold ended' );
    like( $v->{basket}{notices}[0]{text}, qr/7 days/, 'in plain words' );
    my $again = view( now => $late );
    is_deeply( $again->{basket}{notices}, [], 'once' );

    chg( op => 'set', variant => 60, quantity => '1', now => $NOW );
    my $set = chg( op => 'set', variant => 61, quantity => '1', now => $late );
    ok( $set->{ok}, 'an add after day 7 makes a fresh basket' );
    is( $set->{basket}{notices}[0]{kind}, 'expired-hold', 'and says the old one was cleared' );
    is_deeply( [ map { $_->{variant} } @{ $set->{basket}{lines} } ], [61], 'holding only the new line' );

    unlink "$lz/odoo/basket/" . $S->can('id_for')->($KEY) . '.json';
    chg( op => 'set', variant => 60, quantity => '1', now => $NOW );
    my $rm = chg( op => 'remove', variant => 60, now => $late );
    is( $rm->{kind}, 'expired', 'a remove of what the hold lost is expired' );
    is_deeply( $rm->{basket}{lines}, [], 'the answer carries the empty basket' );
};

subtest 'a held lock is busy and the record cap is full' => sub {
    unlink "$lz/odoo/basket/" . $S->can('id_for')->($KEY) . '.json';
    chg( op => 'set', variant => 70, quantity => '1' );
    my ($held) = $S->can('_lock')->( $lz, $S->can('id_for')->($KEY), 1 );
    my $a = chg( op => 'set', variant => 71, quantity => '1', wait => 0.2 );
    is( $a->{kind}, 'busy', 'busy' );
    close $held;
    my $n = $S->can('count')->($lz);
    my $other = $L->can('change')->( $lz, key => 'another visitor key ' . ( 'z' x 30 ), now => $NOW, op => 'add', variant => 1, quantity => '1', max_records => $n );
    is( $other->{kind}, 'full', 'a new basket at the cap is full' );
    my $mine = chg( op => 'set', variant => 71, quantity => '1', max_records => $n );
    ok( $mine->{ok}, 'a basket that exists changes at the cap' );
    my $dh = chg( op => 'set', variant => 72, quantity => '1', hold_days => 2 );
    is( record()->{expires} - record()->{created}, 7 * $DAY, 'a later change does not move the clock the hold set' );
};

subtest 'the site\'s days lower the hold' => sub {
    unlink "$lz/odoo/basket/" . $S->can('id_for')->($KEY) . '.json';
    chg( op => 'set', variant => 80, quantity => '1', hold_days => 2 );
    is( record()->{expires} - record()->{created}, 2 * $DAY, 'two days' );
    my $late = view( now => $NOW + 3 * $DAY );
    is( $late->{basket}{notices}[0]{kind}, 'expired-hold', 'gone after them' );
};

done_testing;
