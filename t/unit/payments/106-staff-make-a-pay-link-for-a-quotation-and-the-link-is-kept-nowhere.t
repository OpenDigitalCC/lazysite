#!/usr/bin/perl
# SM1480 decision 5, ruling 372 (plan D1 to D4): STAFF MAKE A PAY LINK FOR A QUOTATION.
#
# The `payments-link` action runs pay.link through payments_link_binding (a binding with credential: service) and
# answers the url ONCE, in the answer to that request. The audit line, the call record and the log hold the order's
# name and the outcome, never the url or the token.
#
#   * the link is the site's pay page (payments_pay_page, default /pay) with the order's name and token
#   * an order with no token is given one; one that holds it is answered the same token again
#   * each refusal is a named kind with words for the operator (cancelled, already-paid, not-a-quotation, expired,
#     nothing-to-pay, not-found, no-domain, service-only)
#   * the settings: payments_pay_page is a path with no query, fragment, space or control character
#   * no binding: a named refusal; a bad order name or website: refused before Odoo is asked
#   * the url and the token are in no log line and no call record
#   * the link opened as the pay page starts a payment for that order
#
# Sabotage: log the url in Actions::pay_link (the scan subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeOomPay ();
use PayTest    qw(pay_site hit visitor start);
use Lazysite::Payments::Actions ();
use Lazysite::Payments::Config  ();
use Lazysite::Payments::Record  ();

my $oom;
my $N = 0;
sub fresh { $oom = FakeOomPay->new(@_); no warnings 'once'; $Lazysite::Payments::Oom::CALLER = $oom->caller_sub; return $oom }
sub order { return $oom->add_order( sprintf( 'S8%04d', ++$N ), @_ ) }
sub make {
    my ( $s, %p ) = @_;
    my $log = '';
    open my $fh, '>', \$log or die;
    my $r;
    {
        local *STDERR = $fh;
        local $ENV{LAZYSITE_LOG_LEVEL} = 'DEBUG';
        $r = Lazysite::Payments::Actions::pay_link( {%p}, { docroot => $s->{d}, user => 'staff' } );
    }
    return ( $r, $log );
}
my %CFG = ( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
    payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record', payments_link_binding => 'shop-link' );

subtest 'the link is the pay page with the order\'s name and token' => sub {
    fresh();
    my $s = pay_site(%CFG);
    my $o = order();
    my ( $r, $log ) = make( $s, order => $o->{name} );
    ok( $r->{ok}, 'made' ) or diag explain $r;
    is( $r->{url}, "https://shop.example.test/pay?order=$o->{name}&access_token=$o->{token}", 'the default page /pay on the website\'s domain' );
    my ($c) = $oom->calls_of('link');
    is_deeply( $c->{input}, { order => $o->{name}, path => '/pay' }, 'Odoo is sent the name and the path, no website' );

    my $s2 = pay_site( %CFG, payments_pay_page => '/shop/pay' );
    ( $r, $log ) = make( $s2, order => $o->{name}, website => 2 );
    like( $r->{url}, qr{\Ahttps://shop\.example\.test/shop/pay\?order=}, 'the setting is the path' );
    my ($c2) = $oom->calls_of('link');
    is( ( $oom->calls_of('link') )[-1]{input}{website}, 2, 'a website is passed as a number' );
};

subtest 'a token is made once and answered again' => sub {
    fresh();
    my $s = pay_site(%CFG);
    my $o = order();
    delete $o->{token};
    my ($a) = make( $s, order => $o->{name} );
    ok( $a->{ok}, 'made' ) or diag explain $a;
    ok( defined $o->{token} && length $o->{token}, 'the order was given a token' );
    my ($b) = make( $s, order => $o->{name} );
    is( $b->{url}, $a->{url}, 'the same link again' );
};

subtest 'each refusal is named, with words for the operator' => sub {
    my %state = ( cancelled => { state => 'cancel' }, 'already-paid' => { paid => 1 }, 'not-a-quotation' => { state => 'sale' },
        expired => { validity => 'expired' }, 'nothing-to-pay' => { amount => '0.00' } );
    for my $why ( sort keys %state ) {
        fresh();
        my $s = pay_site(%CFG);
        my $o = order();
        @$o{ keys %{ $state{$why} } } = values %{ $state{$why} };
        my ($r) = make( $s, order => $o->{name} );
        is_deeply( [ @$r{qw(ok kind reason)} ], [ 0, 'refused', $why ], $why );
        like( $r->{error}, qr/\S{4}/, "$why: with words" );
    }
    fresh();
    my $s = pay_site(%CFG);
    my ($r) = make( $s, order => 'S99999' );
    is( $r->{reason}, 'not-found', 'not-found' );
    my $o = order();
    $oom->website_domain(undef);
    ($r) = make( $s, order => $o->{name} );
    is( $r->{reason}, 'no-domain', 'no-domain' );
    like( $r->{error}, qr/domain/, 'saying what to set' );
    $oom->website_domain('shop.example.test')->link_login('connection');
    ($r) = make( $s, order => $o->{name} );
    is( $r->{reason}, 'service-only', 'service-only' );
    like( $r->{error}, qr/credential: service/, 'saying what the binding needs' );
};

subtest 'the settings, and what is refused before Odoo is asked' => sub {
    for my $ok (qw(/pay /shop/pay /a-b_c.d)) { is( Lazysite::Payments::Config::validate_pay_page($ok), '', "$ok is a pay page" ) }
    for my $bad ( 'pay', '/pay?x=1', '/pay#f', '/pa y', "/pa\ny", '/' . ( 'a' x 512 ) ) {
        isnt( Lazysite::Payments::Config::validate_pay_page($bad), '', 'refused: ' . ( length $bad > 20 ? 'too long' : $bad =~ s/\n/\\n/r ) );
    }
    fresh();
    my $s = pay_site(%CFG);
    my $n = scalar( () = $oom->calls );
    for my $bad ( [ order => 'S 1' ], [ order => '' ], [ order => 'S1', website => 'x' ] ) {
        my ($r) = make( $s, @$bad );
        is( $r->{kind}, 'invalid', "refused: $bad->[1]" );
    }
    is( scalar( () = $oom->calls ), $n, 'Odoo was not asked' );
    my $none = pay_site( %CFG, payments_link_binding => undef );
    my ($r) = make( $none, order => 'S1' );
    is( $r->{kind}, 'payments-config', 'no binding: a named refusal' );
    like( $r->{error}, qr/payments_link_binding/, 'naming the setting' );
};

subtest 'the url and the token are in no log line and no call record' => sub {
    fresh();
    my $s = pay_site(%CFG);
    my $o = order();
    my ( $r, $log ) = make( $s, order => $o->{name} );
    ok( $r->{ok}, 'made' );
    unlike( $log, qr/\Q$o->{token}\E/, 'not in the log' );
    unlike( $log, qr{https://shop\.example\.test}, 'nor the url' );
    like( $log, qr/\Q$o->{name}\E/, 'the order\'s name is' );
    my ($rows) = Lazysite::Payments::Record::read_calls( $s->{lz} );
    unlike( encode_json( $rows // [] ), qr/\Q$o->{token}\E/, 'not in the call record' );
};

subtest 'the link opened as the pay page starts a payment for the order' => sub {
    fresh();
    my $s = pay_site( %CFG, payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );
    my $o = order();
    my ($r) = make( $s, order => $o->{name} );
    my ( $name, $tok ) = $r->{url} =~ /order=([^&]+)&access_token=([^&]+)\z/ or fail('the url has the two values');
    is( $name, $o->{name}, 'the url names the order' );
    my ( $c, $t ) = visitor($s);
    my ( $st, $d ) = start( $s, $c, $t, body => { order => $name, access_token => $tok } );
    is( $st, 200, 'the start takes what the link carries' ) or diag explain $d;
};

done_testing();
