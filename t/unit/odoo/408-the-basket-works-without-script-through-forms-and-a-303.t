#!/usr/bin/perl
# SM1480 decision 4, SM1514 R2, ruling 371 (plan section 10, test case 23): THE BASKET WITHOUT SCRIPT.
# Driven through the endpoint's own main() in-process as t/unit/odoo/406 drives it, with the stand-in
# FakeOomShop as the Odoo.
#
#   * the confirm view (an Add link's page) mints the visitor key, changes nothing, and carries the
#     token and the add in a form; a bad variant is refused as a page
#   * a form post (application/x-www-form-urlencoded) runs the JSON call's own function: the same
#     sequence by form and by JSON gives the same record and the same basket, and the form answers 303
#   * `next` that is a same-site path is where the 303 goes; one that is not (another site, protocol
#     relative, a scheme, a backslash) is replaced by the page
#   * a refusal is shown on the page, as HTML with the refusal's own status, not as JSON
#   * a form post with no token is refused (403) and no basket code ran
#   * the page escapes what Odoo said and carries no script, no access token and no key
#
# Sabotage: send `next` on without sanitise_next (the same-site subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper  qw(repo_root site_tempdir);
use OdooTest    qw(odoo_site quiet);
use FakeOomShop ();

my $root = repo_root();
require "$root/lazysite-odoo.pl";
require Lazysite::Odoo::Basket::Store;
require Lazysite::Odoo::Visitor;

my $d    = site_tempdir();
my %CONF = (
    basket_binding_create => 'b-create', basket_binding_member_create => 'b-mc', basket_binding_set => 'b-set', basket_binding_member_set => 'b-ms',
    basket_binding_read => 'b-read', basket_binding_member_read => 'b-mr', basket_binding_payable => 'b-pay', basket_binding_price => 'b-price', basket_binding_bands => 'b-bands',
);
odoo_site( $d, %CONF );
my $fake = FakeOomShop->new;
$fake->add_variant( 12, name => 'Rice <b>&"', price => '3.20', stock => 10, uom => 'kg' );
$fake->add_variant( 13, name => 'Beans', price => '1.10', stock => 2 );
$fake->install;

my $SCRIPT = '/cgi-bin/lazysite-odoo.pl';
my $lz     = "$d/lazysite";
my %FORM = ( name => 'A. Customer', email => 'a@example.org', street => '1 High St', city => 'Leeds', zip => 'LS1 1AA', country => 'GB' );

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
sub key_of {
    my ($v) = @_;
    local $Lazysite::Odoo::Visitor::DOCROOT = $d;
    return Lazysite::Odoo::Visitor::key_from_cookie( $v->{cookie} );
}
sub urlenc { my ($s) = @_; $s =~ s/([^A-Za-z0-9._~-])/sprintf '%%%02X', ord $1/ge; return $s }
sub formpost {
    my ( $v, $f, %o ) = @_;
    my $raw = join '&', map { urlenc($_) . '=' . urlenc( $f->{$_} ) } sort keys %$f;
    return hit( method => 'POST', cookie => $v->{cookie}, raw => $raw, %o );
}
sub jsonpost { my ( $v, $f ) = @_; return hit( method => 'POST', cookie => $v->{cookie}, json => { %$f, visitor_token => $v->{token} } ) }
sub record_of { my ($v) = @_; my $id = Lazysite::Odoo::Basket::Store::id_for( key_of($v) ); my ($r) = Lazysite::Odoo::Basket::Store::peek( $lz, $id ); return $r }
sub basket_of { my ($v) = @_; my ( $st, $p ) = hit( cookie => $v->{cookie} ); return decode_json($p)->{basket} }
sub records { my @f = glob "$lz/odoo/basket/*.json"; return scalar @f }

subtest 'the confirm view mints the key, changes nothing and carries the token' => sub {
    my ( $st, $p, $head ) = hit( qs => 'basket=1&view=confirm&op=add&variant=12&quantity=2&next=/shop/rice' );
    is( $st, 200, 'answered' );
    like( $head, qr{Content-Type: text/html}i,                    'as a page' );
    like( $head, qr/Cache-Control: no-store/i,                    'never cached' );
    like( $head, qr/Content-Security-Policy: default-src 'none'/, 'nothing may run on it' );
    my ($cookie) = $head =~ /Set-Cookie: (lzs_odoo_visitor=[^;]+)/;
    ok( $cookie, 'a visitor key was minted' );
    like( $p, qr{<form method="post" action="/cgi-bin/lazysite-odoo\.pl\?basket=1">}, 'a post form' );
    like( $p, qr/name="visitor_token" value="[^"]{10,}"/, 'with the token' );
    like( $p, qr/name="op" value="add"/,                  'the add' );
    like( $p, qr/name="variant" value="12"/,              'the variant' );
    like( $p, qr/name="quantity" value="2"/,              'the quantity' );
    like( $p, qr{name="next" value="/shop/rice"},         'and where to go after' );
    unlike( $p, qr/<script/i, 'no script' );
    is( records(), 0, 'and no basket was made by a GET' );
    my ( $st2, $p2 ) = hit( qs => 'basket=1&view=confirm&op=add&variant=0&quantity=1', cookie => $cookie );
    is( $st2, 400, 'a bad variant is refused' );
    like( $p2, qr/not a product that can be added/, 'in words, on a page' );
    unlike( $p2, qr/visitor_token" value="[^"]+"><input type="hidden" name="op" value="add"/, 'with no add form' );
};

subtest 'the same sequence by form and by JSON gives the same record and basket, and the form answers 303' => sub {
    my $j = visitor();
    my $f = visitor();
    my @seq = ( { op => 'add', variant => 12, quantity => '2' }, { op => 'add', variant => 13, quantity => '1' }, { op => 'set', variant => 12, quantity => '3' }, { op => 'remove', variant => 13 } );
    for my $s (@seq) {
        my ($js) = jsonpost( $j, $s );
        my ( $fs, $fp, $fh ) = formpost( $f, { %$s, visitor_token => $f->{token} } );
        is( $js, 200, "json $s->{op}" );
        is( $fs, 303, "form $s->{op} answers 303 See Other" );
        like( $fh, qr{Location: /cgi-bin/lazysite-odoo\.pl\?basket=1&view=page\r\n}, 'to the page' );
    }
    my ( $rj, $rf ) = ( record_of($j), record_of($f) );
    ok( $rj && $rf, 'both made a record' );
    is_deeply( $rf->{lines}, $rj->{lines}, 'the same lines on the record' );
    is( $rf->{state}, $rj->{state}, 'the same state' );
    my ( $bj, $bf ) = ( basket_of($j), basket_of($f) );
    is_deeply( $bf->{lines}, $bj->{lines}, 'the same basket' );
    is( $bf->{units}, $bj->{units}, 'the same units' );
    is_deeply( [ map { $_->{variant} . 'x' . $_->{quantity} } @{ $bf->{lines} } ], ['12x3'], 'and it is what was done' );
    my ( $js, $jp ) = jsonpost( $j, { op => 'contact', %FORM } );
    my ($fs) = formpost( $f, { op => 'contact', %FORM, visitor_token => $f->{token} } );
    is( $js,                    200,                    'a json contact' );
    is( $fs,                    303,                    'a form contact' );
    is( record_of($f)->{state}, record_of($j)->{state}, 'both are quotations now' );
    is_deeply( basket_of($f)->{lines}, basket_of($j)->{lines}, 'with the same lines' );
};

subtest 'next goes only to a same-site path' => sub {
    my $v    = visitor();
    my $page = '/cgi-bin/lazysite-odoo.pl?basket=1&view=page';
    for my $c ( [ '/shop/rice' => '/shop/rice' ], [ '/' => '/' ], [ 'https://evil.example/x' => $page ], [ '//evil.example' => $page ], [ '/a//b' => $page ],
        [ '\\evil' => $page ], [ 'javascript:alert(1)' => $page ], [ "/ok\r\nSet-Cookie: x=1" => $page ], [ '' => $page ] ) {
        my ( $next, $want ) = @$c;
        my ( $st, $p, $head ) = formpost( $v, { op => 'add', variant => 12, quantity => '1', next => $next, visitor_token => $v->{token} } );
        is( $st, 303, 'a 303' );
        my ($loc) = $head =~ /Location: ([^\r\n]*)/;
        is( $loc, $want, "next " . encode_json( [$next] ) . " goes to $want" );
        unlike( $head, qr/Set-Cookie: x=1/, 'no header was made from it' );
    }
};

subtest 'a refusal is a page with its status, and a post with no token is refused unrun' => sub {
    my $v = visitor();
    my ( $st, $p, $head ) = formpost( $v, { op => 'add', variant => 12, quantity => 'many', visitor_token => $v->{token} } );
    ok( $st >= 400 && $st < 500, "refused with a 4xx ($st)" );
    like( $head, qr{Content-Type: text/html}i, 'as a page' );
    like( $p,    qr/role="alert"/,             'with the words' );
    unlike( $p, qr/\A\s*\{/, 'not JSON' );
    my $w      = visitor();
    my $before = records();
    my ( $s2, $p2, $h2 ) = formpost( $w, { op => 'add', variant => 12, quantity => '1' } );
    is( $s2, 403, 'no token is 403' );
    like( $h2, qr{Content-Type: text/html}i, 'as a page' );
    is( records(), $before, 'no record was made' );
    my ($s3) = formpost( $w, { op => 'add', variant => 12, quantity => '1', visitor_token => 'x' x 40 } );
    is( $s3,       403,     'a wrong token is 403' );
    is( records(), $before, 'and made none' );
};

subtest 'the page shows the basket, escapes what Odoo said, and holds no script, token of an order or key' => sub {
    my $v = visitor();
    formpost( $v, { op => 'add', variant => 12, quantity => '2', visitor_token => $v->{token} } );
    my ( $st, $p, $head ) = hit( qs => 'basket=1&view=page', cookie => $v->{cookie} );
    is( $st, 200, 'the page' );
    like( $head, qr{Content-Type: text/html}i,  'html' );
    like( $p,    qr/Rice &lt;b&gt;&amp;&quot;/, 'the name is text' );
    unlike( $p, qr/<b>/, 'no markup of it' );
    like( $p, qr/name="op" value="set"/,     'a form to change a line' );
    like( $p, qr/name="op" value="remove"/,  'a form to remove it' );
    like( $p, qr/name="op" value="contact"/, 'and a contact form' );
    like( $p, qr/name="quantity" value="2"/, 'the quantity is in its box' );
    my $key = key_of($v);
    unlike( $p, qr/\Q$key\E|lzs_odoo|access_token|<script/, 'no key, no cookie, no order token, no script' );
    my ( $es, $ep ) = hit( qs => 'basket=1&view=page' );
    is( $es, 200, 'a first visit with no cookie gets the page' );
    like( $ep, qr/Your basket is empty/, 'an empty basket' );
};

done_testing;
