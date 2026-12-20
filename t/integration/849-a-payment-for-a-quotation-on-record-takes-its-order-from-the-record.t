#!/usr/bin/perl
# SM1480 decision 5, SM1513 R3, ruling 371 (plan section 8, test case 24): THE PAYMENT START FOR A
# VISITOR WHOSE BASKET IS A QUOTATION ON RECORD takes the order and the access token from the record,
# reads the quotation's stock live, and keeps the version.
#
# `POST lazysite-pay.pl?start=1`, in-process as t/integration/835 drives it, with the stand-in Odoo of the
# basket (t/lib/FakeOomShop.pm) answering pay.payable and shop.basket. No Odoo, no network.
#
#   * a guest's start: pay.payable is asked for the RECORD's order and token as the engine's own
#     parameters and with no input; the request's own `order` and `access_token` are ignored; the
#     attempt keeps the record's token and order; the token is in no answer
#   * a visitor with no quotation on record is the pay link's: the request's own order and token, as before
#   * a line that cannot be had now is refused 409 `not-payable`, reason `stock`, naming the lines that fell
#     short; Stripe is not called and no attempt is made
#   * a request that carries a stale version is refused 409 `changed` with the new one; the record's
#     version follows it and its copy is dropped
#   * the version a start read replaces the record's (and drops the copy) even with no version in the request
#   * an order that is gone is the one answer a wrong order gets (404)
#   * SM1515 R3: the start only READS from Odoo (the price and the basket) and queues no mail: the write
#     and the mail come after the payment, in the hand-off and the confirm
#   * SM1515 R5: a stock refusal is made before Stripe is called (the fake Stripe never sees a request)
#
# Sabotage (SM1515): have the start call the mail or an Odoo write (the R3 subtest goes red); call Stripe
# before the stock check (the R5 case goes red).
# Sabotage: take the order from the request for a visitor with a record (the first subtest goes red);
# skip the live stock read (the stock subtest goes red).
use strict;
use warnings;
use Test::More;
use File::Find ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../extensions/odoo/lib";
use TestHelper                    ();
use FakeOomShop                   ();
use PayTest                       qw(pay_site hit visitor start);
use Lazysite::Payments::Record    ();
use Lazysite::Odoo::Visitor       ();
use Lazysite::Odoo::Basket::Store ();
use Lazysite::Odoo::Basket::Lines ();
use Lazysite::Odoo::Basket::Move  ();
use Lazysite::Odoo::Basket::Copy  ();

my %CFG = ( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
    payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record',
    payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );
my %FORM = ( name => 'A. Customer', email => 'a@example.org', street => '1 High St', city => 'Leeds', zip => 'LS1 1AA', country => 'GB' );
my %BIND = ( create => 'b-create', read => 'b-read', payable => 'b-pay', set => 'b-set' );

my $shop = FakeOomShop->new;
$shop->add_variant( 12, name => 'Rice',  price => '3.20', stock => 10 );
$shop->add_variant( 13, name => 'Beans', price => '1.10', stock => 5 );
$shop->install;
{
    no warnings 'once';
    $Lazysite::Payments::Oom::CALLER = $shop->caller_ref;
}

sub creates { my ($s) = @_; return scalar grep { $_->{path} eq '/v1/checkout/sessions' } $s->{fake}->requests }
sub mail_files {
    my ($s) = @_;
    my @f;
    File::Find::find( { no_chdir => 1, wanted => sub { push @f, $File::Find::name if -f && m{(?:notice-mail|mail-queue|/mail/|outbox|\.eml\z)} } }, $s->{lz} );
    return sort @f;
}
sub attempts { my ($s) = @_; my ($all) = Lazysite::Payments::Record::all_attempts( $s->{lz} ); return sort { $a->{created} <=> $b->{created} || $a->{id} cmp $b->{id} } @$all }

# A visitor of the pay extension who has also a basket: the cookie header carries both visitors' cookies.
sub shopper {
    my ($s) = @_;
    my ( $pc, $tok ) = visitor($s);
    local $Lazysite::Odoo::Visitor::DOCROOT = $s->{d};
    my ( $okey, $ocookie ) = Lazysite::Odoo::Visitor::mint();
    die 'no odoo visitor' unless $okey;
    my $lz = $s->{lz};
    for my $v ( 12, 13 ) {
        my $a = Lazysite::Odoo::Basket::Lines::change( $lz, key => $okey, op => 'add', variant => $v, quantity => '1' );
        die 'no line' unless $a->{ok};
    }
    my $q = Lazysite::Odoo::Basket::Move::contact( $lz, docroot => $s->{d}, key => $okey, contact => {%FORM}, bindings => \%BIND );
    die 'no quotation' unless $q->{ok} && $q->{basket}{state} eq 'quotation';
    return { cookie => "$pc; lzs_odoo_visitor=$ocookie", token => $tok, key => $okey, order => $q->{basket}{order} };
}

subtest 'a guest quotation on record is paid for by the record\'s order and token' => sub {
    my $s   = pay_site(%CFG);
    my $v   = shopper($s);
    my $tok = $shop->order( $v->{order} )->{token};
    $shop->reset_calls;
    my ( $st, $r ) = start( $s, $v->{cookie}, $v->{token}, body => { order => 'S99999', access_token => 'evil-token', amount => 1 } );
    is( $st, 200, 'started' ) or diag explain $r;
    like( $r->{url}, qr{\Ahttps://checkout\.stripe\.com/}, 'the hosted page' );
    my ($call) = $shop->calls_for('payable');
    is_deeply( $call->{input}, {}, 'pay.payable was given no input from the request' );
    is_deeply( $call->{engine}, { order => $v->{order}, access_token => $tok }, 'but the record\'s order and token as the engine\'s own' );
    my ($a) = attempts($s);
    is( $a->{order_ref},    $v->{order}, 'the attempt is for the record\'s order' );
    is( $a->{access_token}, $tok,        'and keeps its token' );
    is( $a->{order_id}, $shop->order( $v->{order} )->{id}, 'and the order\'s integer id, for the shop operations of the hand-off (ruling 372 A0)' );
    unlike( JSON::PP::encode_json($r), qr/\Q$tok\E|evil-token/, 'no token is in the answer' );
    is( scalar( () = $shop->calls_for('read') ), 1, 'the quotation was read live once' );
    is( $s->{fake}->last_request->{form}{'metadata[lazysite_order]'}, $v->{order}, 'the provider is told the record\'s order' );
};

subtest 'SM1515 R3: the start only reads from Odoo, and queues no mail' => sub {
    my $s = pay_site(%CFG);
    my $v = shopper($s);
    $shop->reset_calls;
    my @mail0  = mail_files($s);
    my $mailed = 0;
    require Lazysite::Notify;
    no warnings qw(redefine once);
    local *Lazysite::Notify::notify    = sub { $mailed++; return };
    local *Lazysite::Notify::send_mail = sub { $mailed++; return };
    my ( $st, $r ) = start( $s, $v->{cookie}, $v->{token}, body => {} );
    is( $st,         200, 'started' ) or diag explain $r;
    is( creates($s), 1,   'Stripe was called once' );
    my %role;
    $role{ $_->{role} }++ for $shop->calls;
    is_deeply( [ sort keys %role ], [qw(payable read)], 'the only Odoo operations were the two reads: payable and read (no settle, no confirm, no write)' )
        or diag explain \%role;
    is( $mailed, 0, 'Lazysite::Notify was not asked to notify or send' );
    is_deeply( [ mail_files($s) ], [@mail0], 'and no mail was queued or sent (no mail record or queue file appeared)' );
    my ($a) = attempts($s);
    is( $a->{state}, 'open', 'the attempt is open: nothing after the redirect ran in the start' );
    ok( !$a->{handoff} || !defined $a->{handoff}{state} || $a->{handoff}{state} ne 'done', 'and no hand-off has happened' );
};

subtest 'a visitor with no quotation is the pay link\'s' => sub {
    my $s = pay_site(%CFG);
    my ( $c, $t ) = visitor($s);
    my $o = $shop->_new_order( owner => 'guest', lines => [ { variant => 12, quantity => '1' } ] );
    $shop->reset_calls;
    my ( $st, $r ) = start( $s, $c, $t, body => { order => $o->{name}, access_token => $o->{token} } );
    is( $st, 200, 'started' ) or diag explain $r;
    my ($call) = $shop->calls_for('payable');
    is_deeply( $call->{input}, { order => $o->{name}, access_token => $o->{token} }, 'the request\'s own order and token, as before' );
    is_deeply( $call->{engine}, {}, 'and none of the engine\'s' );
    is( scalar( () = $shop->calls_for('read') ), 0, 'and no basket was read' );
};

subtest 'a line that cannot be had now is refused by name' => sub {
    my $s = pay_site(%CFG);
    my $v = shopper($s);
    $shop->variant(13)->{stock} = 0;
    my ( $st, $r ) = start( $s, $v->{cookie}, $v->{token}, body => {} );
    is( $st,          409,           'refused 409' );
    is( $r->{kind},   'not-payable', 'not-payable' );
    is( $r->{reason}, 'stock',       'naming stock' );
    is_deeply( $r->{lines}, [ { variant => 13, reason => 'out-of-stock' } ], 'and the lines that fell short' );
    is( creates($s), 0, 'Stripe was not called' );
    is( scalar( () = $s->{fake}->requests ), 0, 'the fake Stripe received no request at all (R5: the stock is read before the provider is asked)' );
    is( scalar( () = attempts($s) ), 0, 'and no attempt was made' );
    $shop->variant(13)->{stock} = 5;
    ( $st, $r ) = start( $s, $v->{cookie}, $v->{token}, body => {} );
    is( $st, 200, 'with stock again it starts' );
};

subtest 'the version a start read is the record\'s, and a stale one is refused with the new one' => sub {
    my $s  = pay_site(%CFG);
    my $v  = shopper($s);
    my $lz = $s->{lz};
    my $first = Lazysite::Odoo::Basket::Copy::view( $lz, docroot => $s->{d}, key => $v->{key}, bindings => \%BIND );
    ok( $first->{basket}{version}, 'a view made a copy with its version' );
    my $id = Lazysite::Odoo::Basket::Store::id_for( $v->{key} );
    ok( ( Lazysite::Odoo::Basket::Store::peek( $lz, $id ) )[0]{copy}, 'the record holds the copy' );
    $shop->staff_edit( $v->{order}, 12, '4' );
    my $new = $shop->version_of( $shop->order( $v->{order} ) );
    my ( $st, $r ) = start( $s, $v->{cookie}, $v->{token}, body => { version => $first->{basket}{version} } );
    is( $st,           409,       'a stale version is refused 409' );
    is( $r->{kind},    'changed', 'changed' );
    is( $r->{version}, $new,      'with the new version' );
    my ($rec) = Lazysite::Odoo::Basket::Store::peek( $lz, $id );
    is( $rec->{version}, $new,  'the record\'s version follows' );
    is( $rec->{copy},    undef, 'and its copy is dropped' );
    is( creates($s),     0,     'Stripe was not called' );
    ( $st, $r ) = start( $s, $v->{cookie}, $v->{token}, body => { version => $new } );
    is( $st, 200, 'with the version it is shown, it starts' ) or diag explain $r;
    my ($a) = attempts($s);
    is( $a->{order_version}, $new, 'on that version' );
};

subtest 'an order that is gone is one answer' => sub {
    my $s = pay_site(%CFG);
    my $v = shopper($s);
    $shop->cancel( $v->{order} );
    my ( $st, $r ) = start( $s, $v->{cookie}, $v->{token}, body => {} );
    is( $st,          409,         'a cancelled order is not payable' );
    is( $r->{reason}, 'cancelled', 'by name' );
    is( creates($s),  0,           'Stripe was not called' );
};

done_testing;
