#!/usr/bin/perl
# SM1480 ruling 372 (item 6) with ruling 371 (question 9), plan section 7: THE GUEST MATCH WITHOUT SCRIPT. The plain
# basket page (?basket=1&view=page) draws the match step a paid, ended order's read carries, as plain forms that
# post op=match to the basket call, and each POST answers 303 to the page. Driven through the endpoint's own
# main() in-process as t/unit/odoo/408 and 412 drive it, with FakeOomShop as the Odoo and a captured mail.
#
#   * a paid order's page offers a button that mails a code; a quotation not yet paid, and an empty basket, offer none
#   * the send form posts and is answered 303 to the page; one mail goes; the page then shows a six-digit field
#   * a wrong code is the page again, 400, in words, with the tries left, and Odoo is not asked
#   * the right code is a 303, and the page shows the fixed sentence and no form; Odoo is asked once
#   * a second send inside ten minutes is the page again, 429, in words
#   * NO GET CHANGES ANYTHING: the page, a query that names op=match, view=form or a code, a confirm view that names
#     op=match - none mails, none checks a code, none asks Odoo, none touches the record
#   * a form post with no token or a wrong one is 403 and runs nothing
#   * the page holds no script, no address, no code, no order token and no key
#
# Sabotage: let the plain match POST accept a GET (the no-GET subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper       qw(repo_root site_tempdir);
use OdooTest         qw(odoo_site quiet);
use FakeOomShop      ();
use Lazysite::Outbox ();

my $root = repo_root();
require "$root/lazysite-odoo.pl";
require Lazysite::Odoo::Basket::Store;
require Lazysite::Odoo::Basket::Copy;
require Lazysite::Odoo::Visitor;

my $d    = site_tempdir();
my %CONF = (
    basket_binding_create => 'b-create', basket_binding_set => 'b-set', basket_binding_read => 'b-read', basket_binding_payable => 'b-pay',
    basket_binding_price => 'b-price', basket_binding_bands => 'b-bands', basket_binding_match => 'b-match',
);
odoo_site( $d, %CONF );
my $fake = FakeOomShop->new;
$fake->add_variant( 12, name => 'Rice', price => '3.20', stock => 10, uom => 'kg' );
$fake->install;

my @MAIL;
$Lazysite::Outbox::MAIL_SENDER = sub { my ( $dr, $m ) = @_; push @MAIL, {%$m}; return 1 };

my $SCRIPT = '/cgi-bin/lazysite-odoo.pl';
my $lz     = "$d/lazysite";
my $EMAIL  = 'plain-match@example.org';
my %FORM = ( name => 'A. Customer', email => $EMAIL, street => '1 High St', city => 'Leeds', zip => 'LS1 1AA', country => 'GB' );

sub hit {
    my (%o)  = @_;
    my $body = defined $o{json} ? encode_json( $o{json} ) : ( $o{raw} // '' );
    my $out  = '';
    {
        local %ENV = (
            PATH           => $ENV{PATH},
            DOCUMENT_ROOT  => $d,
            REQUEST_METHOD => $o{method} // 'GET',
            QUERY_STRING   => $o{qs}     // 'basket=1',
            REQUEST_URI    => "$SCRIPT?" . ( $o{qs} // 'basket=1' ),
            SCRIPT_NAME    => $SCRIPT,
            HTTP_HOST      => 'shop.example',
            CONTENT_LENGTH => length $body,
            CONTENT_TYPE => defined $o{json} ? 'application/json' : 'application/x-www-form-urlencoded',
            REMOTE_ADDR => '203.0.113.5',
            ( defined $o{cookie} ? ( HTTP_COOKIE => $o{cookie} ) : () ),
        );
        local *STDIN;
        open STDIN, '<', \$body or die $!;
        local *STDOUT;
        open STDOUT, '>', \$out or die $!;
        quiet( sub { main::main() } );
    }
    my ( $head, $payload ) = split /\r\n\r\n/, $out, 2;
    my ($st) = $head =~ /Status:\s*(\d+)/;
    return ( $st // 0, $payload // '', $head );
}
sub visitor {
    my ( $st, $p, $head ) = hit();
    my ($cookie) = $head =~ /Set-Cookie: (lzs_odoo_visitor=[^;]+)/;
    die "no visitor cookie: $head" unless $cookie;
    return { cookie => $cookie, token => decode_json($p)->{visitor_token} };
}
sub key_of { my ($v) = @_; local $Lazysite::Odoo::Visitor::DOCROOT = $d; return Lazysite::Odoo::Visitor::key_from_cookie( $v->{cookie} ) }
sub urlenc { my ($s) = @_; $s =~ s/([^A-Za-z0-9._~-])/sprintf '%%%02X', ord $1/ge; return $s }
sub formpost {
    my ( $v, $f, %o ) = @_;
    my $raw = join '&', map { urlenc($_) . '=' . urlenc( $f->{$_} ) } sort keys %$f;
    return hit( method => 'POST', cookie => $v->{cookie}, raw => $raw, %o );
}
sub jsonpost { my ( $v, $f ) = @_; return hit( method => 'POST', cookie => $v->{cookie}, json => { %$f, visitor_token => $v->{token} } ) }
sub matchpost { my ( $v, %f ) = @_; return formpost( $v, { op => 'match', visitor_token => $v->{token}, %f } ) }
sub page { my ($v) = @_; return hit( qs => 'basket=1&view=page', cookie => $v->{cookie} ) }
sub rec_of { my ($v) = @_; my ($r) = Lazysite::Odoo::Basket::Store::peek( $lz, Lazysite::Odoo::Basket::Store::id_for( key_of($v) ) ); return $r }
sub last_code { my ($m) = reverse @MAIL; return undef unless $m; my ($c) = $m->{text} =~ /code is (\d{6})\./; return $c }

# a guest with a quotation, and (when asked) paid
sub shopper {
    my (%o) = @_;
    my $v = visitor();
    jsonpost( $v, { op => 'add', variant => 12, quantity => '2' } );
    my ( $st, $p ) = jsonpost( $v, { op => 'contact', %FORM, ( defined $o{email} ? ( email => $o{email} ) : () ) } );
    my $a = decode_json($p);
    die 'no quotation' unless $a->{basket}{state} eq 'quotation';
    my $name = $a->{basket}{order};
    if ( $o{paid} ) { $fake->pay($name); Lazysite::Odoo::Basket::Copy::order_event( $lz, $name, 'paid' ) }
    return ( $v, $name );
}

subtest 'a paid order\'s page offers the code by mail, and an order not paid offers nothing' => sub {
    my ( $v, $name ) = shopper( paid => 1 );
    my ( $st, $p, $head ) = page($v);
    is( $st, 200, 'the page' );
    like( $head, qr{Content-Type: text/html}i, 'html' );
    like( $p, qr/Your order is paid/, 'it says the order is paid (the basket is no longer lines)' );
    like( $p, qr{<form method="post" action="/cgi-bin/lazysite-odoo\.pl\?basket=1">}, 'a post form' );
    like( $p, qr/name="op" value="match"/,                'for the match' );
    like( $p, qr/name="visitor_token" value="[^"]{10,}"/, 'with the token' );
    like( $p, qr/Email me a code/, 'a button that mails the code' );
    unlike( $p, qr/name="code"/, 'and no code field yet' );
    my ( $u,   $uname ) = shopper();
    my ( $ust, $up )    = page($u);
    unlike( $up, qr/name="op" value="match"|Link this order/, 'an order not paid offers no match' );
    my $e = visitor();
    my ( $est, $ep ) = page($e);
    unlike( $ep, qr/value="match"|Link this order/, 'an empty basket offers none' );
    like( $ep, qr/Your basket is empty/, 'and says it is empty' );
};

subtest 'the send form posts, answers 303 to the page, and mails one code; the page then asks for it' => sub {
    my ( $v, $name ) = shopper( paid => 1 );
    @MAIL = ();
    my ( $st, $p, $head ) = matchpost($v);
    is( $st, 303, 'a 303 See Other' );
    like( $head, qr{Location: /cgi-bin/lazysite-odoo\.pl\?basket=1&view=page\r\n}, 'to the page' );
    is( scalar @MAIL, 1,      'one mail' );
    is( $MAIL[0]{to}, $EMAIL, 'to the address the guest gave' );
    ok( defined last_code(), 'with a six-digit code' );
    my ( $pst, $pp ) = page($v);
    like( $pp, qr/name="code"/,             'the page shows the code field' );
    like( $pp, qr/pattern="\[0-9\]\{6\}"/,  'for six digits' );
    like( $pp, qr/name="op" value="match"/, 'in a match form' );
    like( $pp, qr/3 tries left/,            'and the tries left' );
    unlike( $pp, qr/Email me a code/, 'the send button is gone' );
    unlike( $pp, qr/\Q$EMAIL\E|\Q@{[ last_code() ]}\E|access_token|<script|\Q@{[ key_of($v) ]}\E|lzs_odoo/, 'no address, code, order token, script or key on the page' );
};

subtest 'a wrong code is the page again in words, and the right code is a 303 and the fixed sentence' => sub {
    my $mail3 = 'wrong-code@example.org';
    $fake->customers( $mail3 => 1 );
    my ( $v, $name ) = shopper( paid => 1, email => $mail3 );
    @MAIL = ();
    matchpost($v);
    my $code = last_code();
    my $bad  = $code eq '000000' ? '111111' : '000000';
    $fake->reset_calls;
    my ( $st, $p, $head ) = matchpost( $v, code => $bad );
    is( $st, 400, 'a wrong code is refused 400' );
    like( $head, qr{Content-Type: text/html}i, 'as a page' );
    unlike( $head, qr/^Location:/mi, 'not a redirect' );
    like( $p, qr/role="alert">That code is not right\./, 'in words' );
    like( $p, qr/2 tries left/,                          'with the tries left' );
    like( $p, qr/name="code"/,                           'and the field again' );
    is( scalar $fake->calls_for('match'), 0, 'Odoo was not asked' );
    my ( $s2, $p2, $h2 ) = matchpost( $v, code => 'abc' );
    is( $s2, 400, 'a code that is not six digits is refused' );
    like( $p2, qr/role="alert"/, 'in words' );
    ( $st, $p, $head ) = matchpost( $v, code => $code );
    is( $st, 303, 'the right code is a 303' );
    like( $head, qr{Location: /cgi-bin/lazysite-odoo\.pl\?basket=1&view=page\r\n}, 'to the page' );
    is( scalar $fake->calls_for('match'), 1, 'Odoo was asked once' );
    my ( $pst, $pp ) = page($v);
    like( $pp, qr/Your email address is confirmed and this order is now linked to your account\./, 'the page says the fixed sentence' );
    unlike( $pp, qr/name="op" value="match"|name="code"/,       'and offers no form' );
    unlike( $pp, qr/\Q$mail3\E|\Q$code\E|access_token|partner/, 'naming no one' );
};

subtest 'a second send inside ten minutes is the page again, 429, in words' => sub {
    my ( $v, $name ) = shopper( paid => 1, email => 'second-send@example.org' );
    @MAIL = ();
    matchpost($v);
    my ( $st, $p, $head ) = matchpost($v);
    is( $st, 429, 'rate' );
    like( $p, qr/role="alert">A code was sent to that address a moment ago/, 'one plain line' );
    is( scalar @MAIL, 1, 'and no second mail' );
    like( $p, qr/name="code"/, 'the code step is still there' );
};

subtest 'a retry is offered when Odoo was not reached, and asks again' => sub {
    my ( $v, $name ) = shopper( paid => 1 );
    my $id = Lazysite::Odoo::Basket::Store::id_for( key_of($v) );
    Lazysite::Odoo::Basket::Store::update( $lz, $id, sub { $_[0]{email_confirmed} = 1; 1 } );
    my ( $st, $p ) = page($v);
    like( $p, qr/did not finish/, 'the page says it did not finish' );
    like( $p, qr/Try again/,      'with a button that asks again' );
    unlike( $p, qr/name="code"/, 'and no code field' );
    $fake->customers( $EMAIL => 1 );
    $fake->reset_calls;
    my ( $s2, $p2, $h2 ) = matchpost($v);
    is( $s2,                              303, 'asking again is a 303' );
    is( scalar $fake->calls_for('match'), 1,   'and asks Odoo' );
};

subtest 'NO GET CHANGES ANYTHING' => sub {
    my ( $v, $name ) = shopper( paid => 1, email => 'no-get@example.org' );
    @MAIL = ();
    $fake->reset_calls;
    my $before = JSON::PP->new->canonical->encode( rec_of($v) );
    my @gets   = (
        'basket=1&view=page',
        'basket=1&view=page&op=match',
        'basket=1&view=page&op=match&code=123456',
        'basket=1&view=form&op=match',
        'basket=1&view=form&op=match&visitor_token=x',
        'basket=1&view=confirm&op=match',
        'basket=1&op=match&code=123456',
    );
    for my $qs (@gets) {
        my ( $st, $p, $head ) = hit( qs => $qs, cookie => $v->{cookie} );
        ok( $st >= 200 && $st < 500 && $st != 303, "GET ?$qs is not an action ($st)" );
    }
    is( scalar @MAIL,                                   0, 'no mail went' );
    is( scalar $fake->calls_for('match'),               0, 'Odoo was not asked' );
    is( JSON::PP->new->canonical->encode( rec_of($v) ), $before, 'and the record is as it was' );
    my ( $st, $p ) = page($v);
    like( $p, qr/Email me a code/, 'the page still offers the code' );
    my ( $est, $ep, $eh ) = hit( qs => 'basket=1&view=page&op=match' );
    is( $est,         200, 'a first visit by GET gets the page' );
    is( scalar @MAIL, 0,   'and no mail' );
};

subtest 'a form post with no token, or a wrong one, is 403 and runs nothing' => sub {
    my ( $v, $name ) = shopper( paid => 1 );
    @MAIL = ();
    $fake->reset_calls;
    my ( $s1, $p1, $h1 ) = formpost( $v, { op => 'match' } );
    is( $s1, 403, 'no token' );
    like( $h1, qr{Content-Type: text/html}i, 'as a page' );
    my ($s2) = formpost( $v, { op => 'match', visitor_token => 'x' x 40 } );
    is( $s2,                              403, 'a wrong token' );
    is( scalar @MAIL,                     0,   'no mail' );
    is( scalar $fake->calls_for('match'), 0,   'no call to Odoo' );
    ok( !defined rec_of($v)->{confirm}, 'and no code was made' );
};

subtest 'before payment a match form post is refused as a page, and mails nothing' => sub {
    my ( $v, $name ) = shopper();
    @MAIL = ();
    my ( $st, $p, $head ) = matchpost($v);
    is( $st, 400, 'refused' );
    like( $head, qr{Content-Type: text/html}i, 'as a page' );
    like( $p,    qr/role="alert"/,             'in words' );
    is( scalar @MAIL, 0, 'nothing mailed' );
};

done_testing;
