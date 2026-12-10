#!/usr/bin/perl
# SM1480 ruling 372 (item 6), plan section 7 (step C4): THE MATCH IS ONE MORE POST ACTION OF THE BASKET'S
# JSON CALL, `match`, behind the same CSRF kit and caps as add, set, remove and contact. Driven through the
# endpoint's own main() in-process as t/unit/odoo/406 drives it, with FakeOomShop as the Odoo and a captured
# mail (the transport seam $Lazysite::Outbox::MAIL_SENDER). Nothing here reaches an Odoo or a network.
#
#   * a POST of `match` with no visitor token is 403 and no basket code ran (no mail, no counter, no call)
#   * it is counted by the basket's own per-visitor cap like the other actions
#   * before payment it is 400 and nothing is mailed; a signed-in person's basket is never matched
#   * after payment: the read offers a code, the POST mails it, a wrong code is 400 and says the tries left,
#     the right code answers the one sentence for matched; the same visitor key reads `done` after
#   * a second code to the same address inside ten minutes is 429
#   * the endpoint's answers hold no address, code, token, partner or customer's name
#
# Sabotage: let a `match` POST skip the kit's token check (the 403 subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir);
use OdooTest   qw(odoo_site quiet);
use FakeOomShop ();
use Lazysite::Outbox ();

my $root = repo_root();
require "$root/lazysite-odoo.pl";
require Lazysite::Odoo::Basket::Store;
require Lazysite::Odoo::Basket::Copy;

my $d    = site_tempdir();
my %CONF = (
    basket_binding_create => 'b-create', basket_binding_set => 'b-set', basket_binding_read => 'b-read', basket_binding_payable => 'b-pay',
    basket_binding_price  => 'b-price',  basket_binding_bands => 'b-bands', basket_binding_match => 'b-match',
);
odoo_site( $d, %CONF );
my $fake = FakeOomShop->new;
$fake->add_variant( 12, name => 'Rice', price => '3.20', stock => 10, uom => 'kg' );
$fake->install;

my @MAIL;
$Lazysite::Outbox::MAIL_SENDER = sub { my ( $dr, $m ) = @_; push @MAIL, {%$m}; return 1 };

my $SCRIPT = '/cgi-bin/lazysite-odoo.pl';
my $lz     = "$d/lazysite";
my %FORM   = ( name => 'A. Customer', email => 'route@example.org', street => '1 High St', city => 'Leeds', zip => 'LS1 1AA', country => 'GB' );
my $ALL    = '';

sub hit {
    my (%o)  = @_;
    my $body = defined $o{json} ? encode_json( $o{json} ) : ( $o{raw} // '' );
    my $out  = '';
    my $log;
    {
        local %ENV = (
            PATH           => $ENV{PATH},
            DOCUMENT_ROOT  => $d,
            REQUEST_METHOD => $o{method} // 'GET',
            QUERY_STRING   => 'basket=1',
            REQUEST_URI    => "$SCRIPT?basket=1",
            SCRIPT_NAME    => $SCRIPT,
            HTTP_HOST      => 'shop.example',
            CONTENT_LENGTH => length $body,
            CONTENT_TYPE   => 'application/json',
            REMOTE_ADDR    => '203.0.113.5',
            ( defined $o{cookie} ? ( HTTP_COOKIE => $o{cookie} ) : () ),
        );
        local *STDIN;
        open STDIN, '<', \$body or die $!;
        local *STDOUT;
        open STDOUT, '>', \$out or die $!;
        ($log) = quiet( sub { main::main() } );
    }
    $ALL .= $log . $out;
    my ( $head, $payload ) = split /\r\n\r\n/, $out, 2;
    my ($st) = $head =~ /Status:\s*(\d+)/;
    return ( $st // 0, ( eval { decode_json( $payload // '' ) } || {} ), $head );
}
sub visitor {
    my ( $st, $a, $head ) = hit();
    my ($cookie) = $head =~ /Set-Cookie: (lzs_odoo_visitor=[^;]+)/;
    die "no visitor cookie: $head" unless $cookie;
    return { cookie => $cookie, token => $a->{visitor_token} };
}
sub key_of { my ($v) = @_; require Lazysite::Odoo::Visitor; local $Lazysite::Odoo::Visitor::DOCROOT = $d; return Lazysite::Odoo::Visitor::key_from_cookie( $v->{cookie} ) }
sub post { my ( $v, $body ) = @_; return hit( method => 'POST', cookie => $v->{cookie}, json => { %$body, visitor_token => $v->{token} } ) }
sub rec_of { my ($v) = @_; my ($r) = Lazysite::Odoo::Basket::Store::peek( $lz, Lazysite::Odoo::Basket::Store::id_for( key_of($v) ) ); return $r }

# a visitor with a quotation, and (when asked) paid
sub shopper {
    my (%o) = @_;
    my $v = visitor();
    post( $v, { op => 'add', variant => 12, quantity => '2' } );
    my ( $st, $a ) = post( $v, { op => 'contact', %FORM, ( defined $o{email} ? ( email => $o{email} ) : () ) } );
    die 'no quotation' unless $a->{basket}{state} eq 'quotation';
    my $name = $a->{basket}{order};
    if ( $o{paid} ) { $fake->pay($name); Lazysite::Odoo::Basket::Copy::order_event( $lz, $name, 'paid' ) }
    return ( $v, $name );
}
sub rate_lines { my @f = glob "$lz/odoo/basket/rate/*"; my $n = 0; for my $f (@f) { open my $fh, '<', $f or next; $n++ while <$fh> } return $n }

subtest 'a match POST without its token is 403 and no basket code ran' => sub {
    my ( $v, $name ) = shopper( paid => 1 );
    @MAIL = ();
    $fake->reset_calls;
    my $before = rate_lines();
    my ( $st, $a ) = hit( method => 'POST', json => { op => 'match' } );
    is( $st, 403, 'no cookie, no token' );
    ( $st, $a ) = hit( method => 'POST', cookie => $v->{cookie}, json => { op => 'match' } );
    is( $st, 403, 'a cookie and no token' );
    ( $st, $a ) = hit( method => 'POST', cookie => $v->{cookie}, json => { op => 'match', visitor_token => 'x' x 40 } );
    is( $st, 403, 'a wrong token' );
    is( scalar @MAIL, 0, 'no mail' );
    is( scalar $fake->calls_for('match'), 0, 'no call to Odoo' );
    is( rate_lines(), $before, 'and no counter was touched' );
};

subtest 'the match is counted by the basket\'s own cap' => sub {
    my ( $v, $name ) = shopper( paid => 1, email => 'cap@example.org' );
    my $before = rate_lines();
    my ( $st, $a ) = post( $v, { op => 'match' } );
    is( $st, 200, 'a code was asked for' ) or diag explain $a;
    is( rate_lines(), $before + 1, 'one store operation was counted' );
};

subtest 'before payment it is refused, and a signed-in basket is never matched' => sub {
    my ( $v, $name ) = shopper( email => 'pre@example.org' );
    @MAIL = ();
    $fake->reset_calls;
    for my $b ( { op => 'match' }, { op => 'match', code => '123456' } ) {
        my ( $st, $a ) = post( $v, $b );
        is( $st, 400, 'refused' ) or diag explain $a;
        is( $a->{kind}, 'invalid', 'as not valid' );
        ok( !$a->{match}, 'and no step is offered' );
    }
    is( scalar @MAIL, 0, 'nothing mailed' );
    is( scalar $fake->calls_for('match'), 0, 'nothing asked of Odoo' );
    my ( $gst, $g ) = hit( cookie => $v->{cookie} );
    ok( !$g->{match}, 'a read offers no match' );
    my $w = visitor();
    my $id = Lazysite::Odoo::Basket::Store::id_for( key_of($w) );
    Lazysite::Odoo::Basket::Store::update( $lz, $id, sub { @{ $_[0] }{qw(state order as paid)} = ( 'ended', 'S1', 'account', 1 ); 1 }, create => { visitor => 'v' } );
    my ( $st, $a ) = post( $w, { op => 'match' } );
    is( $st, 400, 'an account basket is refused' );
};

subtest 'after payment: a code, a wrong code, the right code, and the sentence' => sub {
    $fake->customers( 'route@example.org' => 1 );
    my ( $v, $name ) = shopper( paid => 1 );
    @MAIL = ();
    $fake->reset_calls;
    my ( $gst, $g ) = hit( cookie => $v->{cookie} );
    is( $g->{match}{step}, 'send', 'the read offers a code, on the return page after payment' );
    my ( $st, $a ) = post( $v, { op => 'match' } );
    is( $st, 200, 'the code is mailed' ) or diag explain $a;
    is( $a->{match}{step}, 'code', 'type it' );
    is( scalar @MAIL, 1, 'one mail' );
    my ($code) = $MAIL[0]{text} =~ /code is (\d{6})\./;
    ok( $code, 'with a six-digit code' );
    my $bad = $code eq '000000' ? '111111' : '000000';
    ( $st, $a ) = post( $v, { op => 'match', code => $bad } );
    is( $st, 400, 'a wrong code is 400' );
    is( $a->{match}{left}, 2, 'with two tries left' );
    is( scalar $fake->calls_for('match'), 0, 'and Odoo is not asked' );
    ( $st, $a ) = post( $v, { op => 'match' } );
    is( $st,        429,    'a second code to the same address within ten minutes is 429' );
    is( $a->{kind}, 'rate', 'a rate' );
    ( $st, $a ) = post( $v, { op => 'match', code => $code } );
    is( $st, 200, 'the right code' ) or diag explain $a;
    is( $a->{match}{outcome}, 'matched', 'matched' );
    like( $a->{match}{message}, qr/linked to your account/, 'one plain sentence' );
    is( scalar $fake->calls_for('match'), 1, 'Odoo was asked once, after the code' );
    my $json = encode_json($a);
    unlike( $json, qr/route\@example|\Q$code\E|\Q$fake->{orders}{$name}{token}\E|\b7\d{4}\b|partner/, 'the answer holds no address, code, token or partner' );
    my $r = rec_of($v);
    is( $r->{email}, undef, 'the address is wiped from the record' );
    ( $gst, $g ) = hit( cookie => $v->{cookie} );
    is( $g->{match}{step}, 'done', 'a read says it is done' );
    ( $st, $a ) = post( $v, { op => 'match' } );
    is( $st, 200, 'a second match is done again' );
    is( scalar $fake->calls_for('match'), 1, 'and asks Odoo nothing' );
};

subtest 'none and ambiguous are answered in their own sentence' => sub {
    my %say;
    for my $c ( [ none => 0 ], [ ambiguous => 2 ] ) {
        my ( $o, $n ) = @$c;
        my $email = "$o\@example.org";
        $fake->customers( $email => $n );
        my ( $v, $name ) = shopper( paid => 1, email => $email );
        @MAIL = ();
        post( $v, { op => 'match' } );
        my ($code) = $MAIL[0]{text} =~ /code is (\d{6})\./;
        my ( $st, $a ) = post( $v, { op => 'match', code => $code } );
        is( $st, 200, "$o: answered" ) or diag explain $a;
        is( $a->{match}{outcome}, $o, "$o: the outcome" );
        $say{$o} = $a->{match}{message};
        unlike( encode_json($a), qr/\Q$email\E|\Q$code\E|partner|\b7\d{4}\b/, "$o: the answer names no one" );
        is( $fake->order($name)->{owner}, 'guest', "$o: the guest stays a guest" );
    }
    isnt( $say{none}, $say{ambiguous}, 'two sentences' );
};

subtest 'nothing in any answer or log line holds an address, a code or a token' => sub {
    unlike( $ALL, qr/(?:route|cap|pre|none|ambiguous)\@example/, 'no address' );
    unlike( $ALL, qr/tok-S\d+-secret/, 'no token' );
    unlike( $ALL, qr/code is \d{6}/, 'no code' );
};

subtest 'the check reads the match role' => sub {
    require Lazysite::Odoo::Check;
    ok( ( grep { $_ eq 'match' } @Lazysite::Odoo::Check::BASKET_ROLES ), 'match is a role the check reads' );
};

done_testing;
