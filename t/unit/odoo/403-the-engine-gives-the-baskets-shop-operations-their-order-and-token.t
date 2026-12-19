#!/usr/bin/perl
# SM1480 decision 4, ruling 371 (plan section 11, build step 4): THE ENGINE GIVES THE BASKET'S
# SHOP OPERATIONS THEIR ORDER AND ACCESS TOKEN.
#
# A guest's quotation is a name and a secret token that lazysite holds (ruling 332), so the
# basket route has to hand them to Odoo itself, and not take them from the browser. For
# shop.line, shop.basket, shop.delivery_methods, shop.delivery, shop.confirm,
# shop.confirm_paid (boom 0.63, the service login's) and pay.payable the engine may supply
# `order` and `access_token`:
#
#   * a binding for one is saved and run with no source for them
#   * a binding MAY still map them from a request (the pay link and a page that holds
#     its guest's token do), unlike pay.settle's, which are the engine's alone; but a
#     parameter has one source, so a call that gives both is refused by name
#   * assemble takes them from `engine`, and takes no other name the table does not list
#   * the token is on the secret list of each, so a spent plan keeps none of it
#   * pay.settle's own table is as it was (the exclusive refusal still holds)
#
# Sabotage: drop access_token from ENGINE_SECRET for shop.basket (the secret subtest goes
# red); let assemble take any name from `engine` (the unlisted-name subtest goes red).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use OdooTest qw(oom_or_skip);

BEGIN { oom_or_skip() }
use Lazysite::Odoo          ();
use Lazysite::Odoo::Binding ();

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';

my @OPS = qw(shop.line shop.basket shop.delivery_methods shop.delivery shop.confirm pay.payable);
my @SECRET_OPS = ( @OPS, 'shop.confirm_paid' );

{
    package FakeShopOp;
    sub writes { 0 }
    sub params {
        return { order => { type => 'str' }, access_token => { type => 'str' }, variant => { type => 'int' }, quantity => { type => 'str' }, website => { type => 'int' } };
    }
    package FakeConfirmOp;
    sub writes { 1 }
    sub params {
        return { order => { type => 'int', required => 1 }, access_token => { type => 'str' }, paid => { type => 'bool' }, assign_to => { type => 'str' },
            notify => { type => 'bool' }, invite => { type => 'bool' } };
    }
    package FakeConfirmPaidOp;
    sub writes { 1 }
    sub params {
        return { order => { type => 'str', required => 1 }, access_token => { type => 'str', required => 1 }, website => { type => 'int' },
            assign_to => { type => 'str' }, notify => { type => 'bool' }, paid => { type => 'bool' } };
    }
    package FakeShopOpReq;
    sub writes { 0 }
    sub params { return { order => { type => 'str', required => 1 }, access_token => { type => 'str', required => 1 } } }
    package FakeMatchOp;
    sub writes { 1 }
    sub params { return { order => { type => 'int', required => 1 }, access_token => { type => 'str', required => 1 }, website => { type => 'int' } } }
    package FakePayRecord;
    sub writes { 1 }
    sub params { return { order => { type => 'str', required => 1 }, access_token => { type => 'str', required => 1 }, provider => { type => 'str', required => 1 } } }
}

sub parse { my ( $op, %o ) = @_; return Lazysite::Odoo::Binding::parse( { id => 'b', operation => $op, modes => 'public', %o } ) }

subtest 'the table names the shop operations and pay.payable, and pay.settle still' => sub {
    for my $op (@OPS) {
        my @want = $op eq q(shop.confirm) ? qw(access_token assign_to notify order paid) : qw(access_token order);    # ruling 372 B1
        is_deeply( [ sort @{ $Lazysite::Odoo::Binding::ENGINE_PARAMS{$op} || [] } ], \@want, "$op: @want" );
        ok( $Lazysite::Odoo::Binding::ENGINE_SHARED{$op}, "$op: a binding may still map them" );
    }
    ok( !$Lazysite::Odoo::Binding::ENGINE_SHARED{'pay.settle'}, 'pay.settle\'s are the engine\'s alone' );
    is_deeply( [ sort @{ $Lazysite::Odoo::Binding::ENGINE_PARAMS{'shop.confirm_paid'} } ], [qw(access_token assign_to notify order)], 'shop.confirm_paid: no paid' );
    ok( !$Lazysite::Odoo::Binding::ENGINE_SHARED{'shop.confirm_paid'}, 'shop.confirm_paid: the engine\'s alone, a request maps none' );
    ok( ( grep { $_ eq 'postings' } @{ $Lazysite::Odoo::Binding::ENGINE_PARAMS{'pay.settle'} } ), 'and its table is as it was' );
};

subtest 'a binding need not cover them, and may' => sub {
    my ($b) = parse('shop.basket');
    is( Lazysite::Odoo::Binding::check_against( $b, 'FakeShopOpReq' ), '', 'saved with no source for a required order and token: the engine is one' );
    my ($m) = parse( 'shop.basket', params => 'o=order,t=access_token' );
    is( Lazysite::Odoo::Binding::check_against( $m, 'FakeShopOp' ), '', 'and a binding that maps them is saved too' );
    my ($s) = Lazysite::Odoo::Binding::parse( { id => 's', operation => 'pay.settle', modes => 'scheduled', apply => 'immediate', params => 'o=order' } );
    like( Lazysite::Odoo::Binding::check_against( $s, 'FakePayRecord' ), qr/is the engine's own/, 'pay.settle still refuses a mapped order' );
};

subtest 'assemble takes them from the engine' => sub {
    for my $op (@OPS) {
        my ($b) = parse( $op, params => 'v=variant' );
        my ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeShopOp', { v => 12 }, engine => { order => 'S00042', access_token => 'tok-S42' } );
        ok( $p, "$op: assembled" ) or diag $why;
        is( $p->{order},        'S00042',  "$op: the engine's order" );
        is( $p->{access_token}, 'tok-S42', "$op: and token" );
        is( $p->{variant},      12,        "$op: beside the request's own field" );
    }
};

subtest 'a parameter has one source' => sub {
    my ($b) = parse( 'shop.basket', params => 'o=order' );
    my ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeShopOp', { o => 'S9' }, engine => { order => 'S00042' } );
    is( $p, undef, 'a request field and the engine both giving order is refused' );
    like( $why, qr/each parameter has one source/, 'and says why' );
    ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeShopOp', {}, engine => { order => 'S00042' } );
    ok( $p && $p->{order} eq 'S00042', 'the engine alone gives it' );
    ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeShopOp', { o => 'S9' } );
    ok( $p && $p->{order} eq 'S9', 'and the request alone, as before' );
};

subtest 'no other name is taken from the engine' => sub {
    my ($b) = parse( 'shop.line', params => 'v=variant' );
    my ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeShopOp', { v => 1 }, engine => { quantity => '9' } );
    like( $why, qr/does not give shop\.line a parameter 'quantity'/, 'quantity is the request\'s' );
    ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeShopOp', { v => 1 }, engine => { variant => 5 } );
    like( $why, qr/does not give shop\.line a parameter 'variant'/, 'so is the variant' );
    my ($c) = parse( 'shop.catalogue', params => 'v=variant' );
    ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $c, 'FakeShopOp', { v => 1 }, engine => { order => 'S1' } );
    like( $why, qr/does not give shop\.catalogue a parameter 'order'/, 'an operation the table does not list is given nothing' );
};

# SM1480 ruling 372, B1: shop.confirm's paid, assign_to and notify are the engine's alone, by name.
subtest 'shop.confirm\'s paid, assign_to and notify are the engine\'s alone' => sub {
    for my $p (qw(paid assign_to notify)) {
        my ($m) = parse( 'shop.confirm', params => "x=$p" );
        like( Lazysite::Odoo::Binding::check_against( $m, q(FakeConfirmOp) ), qr/parameter '$p' of shop\.confirm is the engine's own/, "a request field mapped to $p is refused by name" );
        my ($f) = parse( 'shop.confirm', fixed => "$p=1" );
        like( Lazysite::Odoo::Binding::check_against( $f, q(FakeConfirmOp) ), qr/parameter '$p' of shop\.confirm is the engine's own/, "$p fixed by the binding is refused by name" );
    }
    my ($ok) = parse( 'shop.confirm', params => 'o=order' );
    is( Lazysite::Odoo::Binding::check_against( $ok, q(FakeConfirmOp) ), '', 'order is still shared, as before' );
    my ($b) = parse('shop.confirm');
    my ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeConfirmOp', {}, engine => { order => 9042, access_token => 'tok', paid => 1, assign_to => 'stock.clerk', notify => 1 } );
    ok( $p, 'the engine gives all five' ) or diag $why;
    is_deeply( $p, { order => 9042, access_token => 'tok', paid => 1, assign_to => 'stock.clerk', notify => 1 }, 'as given' );
    ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeConfirmOp', {}, engine => { invite => 1 } );
    like( $why, qr/does not give shop\.confirm a parameter 'invite'/, 'and no other' );
};

# SM1480 ruling 372 item 3 (boom 0.63): shop.confirm_paid takes the order's NAME and has no `paid`. It runs as the service
# login and checks the order's name, token and state but never that a payment was taken, so a REQUEST must never name the
# order or its token: the binding is the payments hand-off's alone (review).
sub paid_binding { my (%o) = @_; return parse( 'shop.confirm_paid', modes => 'scheduled', apply => 'immediate', %o ) }

subtest 'shop.confirm_paid is the engine\'s alone: no field of a request maps or fixes order, access_token, assign_to or notify' => sub {
    for my $p (qw(order access_token assign_to notify)) {
        my ( $m, $why ) = paid_binding( params => "x=$p" );
        is( $m, undef, "a request field mapped to $p is refused when the binding is made" );
        like( $why, qr/\Q$p\E is the engine's own/, 'by name' );
        ( $m, $why ) = paid_binding( fixed => "$p=x" );
        is( $m, undef, "$p fixed by the binding is refused" );
        like( $why, qr/\Q$p\E is the engine's own/, 'by name' );
    }
    my ( $b, $why ) = paid_binding();
    ok( $b, 'a binding with no source for order and token is saved: the engine is one' ) or diag $why;
    is( Lazysite::Odoo::Binding::check_against( $b, q(FakeConfirmPaidOp) ), '', 'and checks against the operation' );
    is( Lazysite::Odoo::Binding::confirm_paid_problem($b), '', 'and is fit' );
    my ($w) = paid_binding( fixed => 'website=1' );
    is( Lazysite::Odoo::Binding::confirm_paid_problem($w), '', 'a fixed website is the operator\'s to set' );

    # a binding that got past the parse (a hand-edited file) is refused again at check_against, which reads the table
    for my $p (qw(order access_token assign_to notify)) {
        my %h = %$b;
        $h{params} = { x => $p };
        like( Lazysite::Odoo::Binding::check_against( \%h, q(FakeConfirmPaidOp) ), qr/parameter '$p' of shop\.confirm_paid is the engine's own/, "check_against: $p mapped is refused by name" );
    }
    my ( $p, $why2 ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeConfirmPaidOp', {}, engine => { order => 'S00042', access_token => 'tok', assign_to => 'stock.clerk', notify => 1 } );
    ok( $p, 'the engine gives the four' ) or diag $why2;
    is_deeply( $p, { order => 'S00042', access_token => 'tok', assign_to => 'stock.clerk', notify => 1 }, 'as given: the name, no paid' );
    ( $p, $why2 ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeConfirmPaidOp', {}, engine => { paid => 1 } );
    like( $why2, qr/does not give shop\.confirm_paid a parameter 'paid'/, 'paid is not the engine\'s to give' );
};

subtest 'a shop.confirm_paid binding a request could reach is refused when it is made, and found unfit when it is loaded' => sub {
    for my $m ( 'public', 'authenticated', 'public,scheduled', 'authenticated,scheduled' ) {
        my ( $b, $why ) = parse( 'shop.confirm_paid', modes => $m, apply => 'immediate' );
        is( $b, undef, "modes $m: refused" );
        like( $why, qr/scheduled mode and no other/, "modes $m: saying it is the hand-off's alone" );
    }
    my ( $b, $why ) = parse( 'shop.confirm_paid', modes => 'scheduled', apply => 'immediate' );
    ok( $b, 'scheduled alone is saved' ) or diag $why;
    ( $b, $why ) = paid_binding( visitor_param => 'order' );
    is( $b, undef, 'a visitor key given as order is refused' );
    is( ( parse( 'shop.confirm_paid', modes => 'scheduled', apply => 'immediate', credential => 'session' ) )[0], undef, 'a session credential is refused' );

    # the same test the payments extension and `lazysite check` apply to a binding they load
    my ($ok) = paid_binding();
    for my $bad ( { modes => { public => 1, scheduled => 1 } }, { modes => { authenticated => 1 } }, { modes => { scheduled => 1 }, params => { f => 'order' } },
        { modes => { scheduled => 1 }, fixed => { access_token => 'x' } }, { modes => { scheduled => 1 }, credential => 'session' } )
    {
        my %h = ( %$ok, %$bad );
        isnt( Lazysite::Odoo::Binding::confirm_paid_problem( \%h ), '', 'confirm_paid_problem names ' . join( ',', map { "$_=" . ( ref $bad->{$_} ? join( '+', sort keys %{ $bad->{$_} } ) : $bad->{$_} ) } sort keys %$bad ) );
    }
    is( Lazysite::Odoo::Binding::confirm_paid_problem( { operation => 'shop.confirm', modes => { public => 1 } } ), '', 'another operation is not its business' );
};

subtest 'the token is a secret of each operation, and a spent plan keeps none of it' => sub {
    for my $op (@SECRET_OPS) {
        is_deeply( $Lazysite::Odoo::Binding::ENGINE_SECRET{$op}, ['access_token'], "$op: access_token is secret" );
    }
    my $d = { params => { order => 'S1', access_token => 'tok-S1', variant => 3 }, note => 'x' };
    my $n = Lazysite::Odoo::_redact_values( $d, { access_token => 1 } );
    ok( $n >= 1,                             'the redaction takes the named value' );
    ok( !defined $d->{params}{access_token}, 'the token is gone' );
    is( $d->{params}{order}, 'S1', 'and only it' );
};

# SM1480 ruling 372, plan step C3: shop.guest_match's order and access_token are the engine's ALONE, as
# pay.settle's are. A match is only for the order a record holds: a browser never says which order.
subtest 'shop.guest_match\'s order and access_token are the engine\'s alone, and the token is secret' => sub {
    is_deeply( [ sort @{ $Lazysite::Odoo::Binding::ENGINE_PARAMS{'shop.guest_match'} || [] } ], [qw(access_token order)], 'the table names order and access_token' );
    ok( !$Lazysite::Odoo::Binding::ENGINE_SHARED{'shop.guest_match'}, 'and no binding may map them' );
    is_deeply( $Lazysite::Odoo::Binding::ENGINE_SECRET{'shop.guest_match'}, ['access_token'], 'the token is secret: a spent plan keeps none' );
    for my $p (qw(order access_token)) {
        my ($m) = parse( 'shop.guest_match', params => "x=$p", apply => 'immediate', credential => 'service' );
        like( Lazysite::Odoo::Binding::check_against( $m, 'FakeMatchOp' ), qr/parameter '$p' of shop\.guest_match is the engine's own/, "a request field mapped to $p is refused by name" );
        my ($f) = parse( 'shop.guest_match', fixed => "$p=1", apply => 'immediate', credential => 'service' );
        like( Lazysite::Odoo::Binding::check_against( $f, 'FakeMatchOp' ), qr/parameter '$p' of shop\.guest_match is the engine's own/, "$p fixed by the binding is refused by name" );
    }
    my ($b) = parse( 'shop.guest_match', fixed => 'website=1', apply => 'immediate', credential => 'service' );
    is( Lazysite::Odoo::Binding::check_against( $b, 'FakeMatchOp' ), '', 'a binding with no source for them is saved: the engine is one' );
    my ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeMatchOp', {}, engine => { order => 9042, access_token => 'tok' } );
    ok( $p, 'the engine gives both' ) or diag $why;
    is_deeply( $p, { order => 9042, access_token => 'tok', website => 1 }, 'beside the binding\'s own website' );
    ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeMatchOp', {}, engine => { website => 2 } );
    like( $why, qr/does not give shop\.guest_match a parameter 'website'/, 'and nothing else' );
};

done_testing;
