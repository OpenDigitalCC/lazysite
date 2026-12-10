#!/usr/bin/perl
# SM1480 decision 4, SM1514, ruling 371 (plan sections 6 and 7, test cases 18 to 22 and 27): THE BASKET'S
# JSON CALL, driven through the endpoint's own main() in-process as t/unit/odoo/271 drives it, with the
# stand-in FakeOomShop as the Odoo (nothing here reaches an Odoo or a network).
#
#   * 18 GET mints the visitor key and gives the token; a second GET with the cookie mints none; GET
#        changes no basket
#   * 19 POST without its token is `403 csrf` and no basket code ran (no record, no counter, no call)
#   * 20 each error kind and its status: csrf 403, invalid 400, too-large 413, method 405,
#        signin-required 401, stock 409, quantity 422, changed 409, busy 503, expired 410, rate 429,
#        full 503, unavailable 503 (and `busy` is the core's 503, not the plan's 409)
#   * 21 caps: per visitor, per site, the record cap; a count that cannot be read refuses
#   * 22 the access log line carries `tm` with the new phases `basket` and `copy`; the Server-Timing
#        header is absent for an anonymous visitor and present with `server_timing: on`
#   * 27 the `lazysite check` lines for the new settings
#   * the answer names no token, key or Odoo wording; the cold path loads no engine for a held basket
#
# Sabotage: answer a POST before the kit's token check (the 403 subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use Fcntl    qw(:flock);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper  qw(repo_root site_tempdir);
use OdooTest    qw(odoo_site write_conf quiet);
use FakeOomShop ();

my $root = repo_root();
require "$root/lazysite-odoo.pl";
require Lazysite::Odoo::Basket::Store;

my $d    = site_tempdir();
my %CONF = (
    basket_binding_create => 'b-create', basket_binding_member_create => 'b-mc', basket_binding_set => 'b-set', basket_binding_member_set => 'b-ms',
    basket_binding_read => 'b-read', basket_binding_member_read => 'b-mr', basket_binding_payable => 'b-pay', basket_binding_price => 'b-price', basket_binding_bands => 'b-bands',
);
odoo_site( $d, %CONF );
my $fake = FakeOomShop->new;
$fake->add_variant( 12, name => 'Rice', price => '3.20', stock => 10, uom => 'kg' );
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
            CONTENT_LENGTH => $o{length} // length $body,
            CONTENT_TYPE   => 'application/json',
            REMOTE_ADDR    => '203.0.113.5',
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
    return ( $st // 0, ( eval { decode_json( $payload // '' ) } || {} ), $head );
}

sub log_lines {
    my @lines;
    for my $f ( sort glob "$d/lazysite/logs/access-*.jsonl" ) {
        open my $fh, '<', $f or die "$f: $!";
        push @lines, map { chomp; $_ } <$fh>;
        close $fh;
    }
    return @lines;
}

# a visitor: its cookie and its token, from a GET
sub visitor {
    my ( $st, $a, $head ) = hit();
    my ($cookie) = $head =~ /Set-Cookie: (lzs_odoo_visitor=[^;]+)/;
    die "no visitor cookie: $head" unless $cookie;
    return { cookie => $cookie, token => $a->{visitor_token} };
}
# the visitor key the endpoint takes from the cookie
sub key_of {
    my ($v) = @_;
    require Lazysite::Odoo::Visitor;
    local $Lazysite::Odoo::Visitor::DOCROOT = $d;
    return Lazysite::Odoo::Visitor::key_from_cookie( $v->{cookie} );
}
sub post {
    my ( $v, $body, %o ) = @_;
    return hit( method => 'POST', cookie => $v->{cookie}, json => { %$body, visitor_token => $v->{token} }, %o );
}
sub records { my @f = glob "$lz/odoo/basket/*.json"; return scalar @f }

subtest 'a GET mints the key and gives the token, and changes nothing' => sub {
    my ( $st, $a, $head ) = hit();
    is( $st, 200, 'answered' ) or diag explain $a;
    ok( $a->{ok}, 'ok' );
    my ($cookie) = $head =~ /Set-Cookie: (lzs_odoo_visitor=[^;]+)/;
    ok( $cookie, 'a visitor cookie was minted' );
    like( $a->{visitor_token}, qr/\S{10}/, 'with the token for it' );
    is( $a->{basket}{state}, 'lines', 'an empty basket is lines' );
    is_deeply( $a->{basket}{lines}, [], 'with none' );
    like( $head, qr/Cache-Control: no-store/i, 'never cached' );
    is( records(), 0, 'a GET made no record' );
    my ( $st2, $b, $head2 ) = hit( cookie => $cookie );
    is( $st2, 200, 'a second GET' );
    unlike( $head2, qr/Set-Cookie: lzs_odoo_visitor/, 'mints no new key' );
    ok( $b->{visitor_token}, 'and gives the token' );
    is( $b->{visitor_token}, $a->{visitor_token}, 'the same one' );
    is( records(),           0,                   'still no record' );
    unlike( encode_json($b), qr/lzs_odoo|S\d{5}|access_token/, 'nothing of a key or an order in the answer' );
};

subtest 'a POST without its token is 403 and no basket code ran' => sub {
    my ( $st, $a, $head ) = hit( method => 'POST', json => { op => 'add', variant => 12, quantity => '1' } );
    is( $st,        403,    'no cookie, no token' );
    is( $a->{kind}, 'csrf', 'csrf' );
    my $v = visitor();
    ( $st, $a ) = hit( method => 'POST', cookie => $v->{cookie}, json => { op => 'add', variant => 12, quantity => '1' } );
    is( $st, 403, 'a cookie and no token' );
    ( $st, $a ) = hit( method => 'POST', cookie => $v->{cookie}, json => { op => 'add', variant => 12, quantity => '1', visitor_token => 'x' x 40 } );
    is( $st,       403, 'a wrong token' );
    is( records(), 0,   'no record was made' );
    ok( !-e "$lz/odoo/basket/rate", 'no counter was touched' );
    is( scalar $fake->calls, 0, 'and Odoo was not asked' );
    ( $st, $a ) = post( $v, { op => 'add', variant => 12, quantity => '1' } );
    is( $st, 200, 'with the token it runs' ) or diag explain $a;
};

subtest 'a held basket is added to, changed, removed and read, with no engine and no Odoo' => sub {
    my $v = visitor();
    $fake->reset_calls;
    my ( $st, $a ) = post( $v, { op => 'add', variant => 12, quantity => '2' } );
    is( $st,                              200,     'add' );
    is( $a->{basket}{state},              'lines', 'lines' );
    is( $a->{basket}{lines}[0]{quantity}, '2',     'the quantity' );
    is( $a->{basket}{lines}[0]{name}, 'Rice', 'named by Odoo, read by the price binding' );
    is( $a->{basket}{lines}[0]{unit},   '3.20', 'with the price Odoo gave' );
    is( $a->{basket}{totals}{complete}, 0, 'and the totals say they are not complete' );
    ok( defined $a->{basket}{expires}, 'and when it is held until' );
    ( $st, $a ) = post( $v, { op => 'add', variant => 12, quantity => '1' } );
    is( $a->{basket}{lines}[0]{quantity}, '3', 'an add adds' );
    ( $st, $a ) = post( $v, { op => 'set', variant => 13, quantity => '1', rev => $a->{rev} } );
    is( scalar @{ $a->{basket}{lines} }, 2, 'a set with the current rev' );
    ( $st, $a ) = post( $v, { op => 'remove', variant => 13 } );
    is( scalar @{ $a->{basket}{lines} }, 1, 'a remove' );
    my ( $gst, $g ) = hit( cookie => $v->{cookie} );
    is( $g->{basket}{lines}[0]{quantity}, '3', 'a GET reads it' );
    is( scalar( () = $fake->calls_for('create') ), 0, 'no quotation was made' );
    is( scalar( () = $fake->calls_for('set') ),    0, 'and no Odoo line was changed' );
};

subtest 'a contact makes the quotation, a quotation is changed through Odoo' => sub {
    my $v = visitor();
    post( $v, { op => 'add', variant => 12, quantity => '2' } );
    my ( $st, $a ) = post( $v, { op => 'contact', %FORM } );
    is( $st,                 200,         'the contact' ) or diag explain $a;
    is( $a->{basket}{state}, 'quotation', 'a quotation' );
    my $name = $a->{basket}{order};
    like( $name, qr/\AS\d{5}\z/, 'with its order' );
    my $tok = $fake->order($name)->{token};
    unlike( encode_json($a), qr/\Q$tok\E|a\@example\.org/, 'the answer holds neither the token nor the contact' );
    ( $st, $a ) = post( $v, { op => 'add', variant => 13, quantity => '1' } );
    is( $st,                             200, 'a change' ) or diag explain $a;
    is( scalar @{ $a->{basket}{lines} }, 2,   'with both lines' );
    my ( $gst, $g, $ghead ) = hit( cookie => $v->{cookie} );
    ok( $g->{cached}, 'a GET is the copy' );
    ( $st, $a ) = post( $v, { op => 'contact', %FORM } );
    is( $st, 400, 'a second contact is invalid' );
};

subtest 'each error kind has its status' => sub {
    my $v = visitor();
    my ( $st, $a ) = post( $v, { op => 'nonsense' } );
    is( $st,        400,       'an unknown op is 400' );
    is( $a->{kind}, 'invalid', 'invalid' );
    ( $st, $a ) = post( $v, { op => 'add', variant => 'x', quantity => '1' } );
    is( $st, 400, 'a bad variant is 400' );
    ( $st, $a ) = post( $v, { op => 'add', variant => 12, quantity => '1.0000001' } );
    is( $st, 400, 'a bad quantity is 400' );
    ( $st, $a ) = hit( method => 'POST', cookie => $v->{cookie}, raw => 'not json' );
    is( $st, 400, 'a body that is not JSON is 400' );
    ( $st, $a ) = hit( method => 'POST', cookie => $v->{cookie}, raw => '{}', length => 70000 );
    is( $st,        413,         'a body over 64 KB is 413 and `too-large`' );
    is( $a->{kind}, 'too-large', 'too-large' );
    ( $st, $a ) = hit( method => 'PUT' );
    is( $st, 405, 'another method is 405' );

    ( $st, $a ) = post( $v, { op => 'add', variant => 12, quantity => '1' } );
    ( $st, $a ) = post( $v, { op => 'set', variant => 12, quantity => '1', rev => 99 } );
    is( $st,                             409,       'a stale rev is 409' );
    is( $a->{kind}, 'basket-changed', 'basket-changed (payments declares changed, for a version)' );
    is( $a->{basket}{lines}[0]{variant}, 12,        'with the basket as it is' );

    my $id = Lazysite::Odoo::Basket::Store::id_for( key_of($v) );
    ok( 1, 'busy: the record is locked' );
    {
        open my $lock, '>>', "$lz/odoo/basket/$id.lock" or die $!;
        flock( $lock, LOCK_EX );
        local $Lazysite::Odoo::Basket::Store::LOCK_WAIT = 0;
        ( $st, $a ) = post( $v, { op => 'add', variant => 12, quantity => '1' } );
        is( $a->{kind}, 'busy', 'busy' );
        is( $st,        503,    'busy is the core\'s 503' );
        close $lock;
    }

    my $w = visitor();
    ( $st, $a ) = post( $w, { op => 'add',     variant => 12, quantity => '1' } );
    ( $st, $a ) = post( $w, { op => 'contact', %FORM } );
    is( $a->{basket}{state}, 'quotation', 'a quotation to refuse on' );
    $fake->fail_role( set => { ok => 0, kind => 'refused', code => 'insufficient-stock' } );
    ( $st, $a ) = post( $w, { op => 'set', variant => 12, quantity => '99' } );
    is( $st,        409,                  'stock is 409' );
    is( $a->{kind}, 'stock',              'stock' );
    is( $a->{code}, 'insufficient-stock', 'naming which' );
    ok( ref $a->{basket} eq 'HASH', 'with the basket' );
    $fake->fail_role( set => { ok => 0, kind => 'refused', code => 'quantity' } );
    ( $st, $a ) = post( $w, { op => 'set', variant => 12, quantity => '1.5' } );
    is( $st, 422, 'quantity is 422' );
    $fake->fail_role( set => { ok => 0, kind => 'transport-failure' } );
    ( $st, $a ) = post( $w, { op => 'set', variant => 12, quantity => '1' } );
    is( $st,        503,           'unreachable is 503' );
    is( $a->{kind}, 'unavailable', 'unavailable' );
    unlike( encode_json($a), qr/transport-failure/, 'in our own words' );
    $fake->fail_role( set => undef );

    # signed out of an account basket
    my $x   = visitor();
    my $xid = Lazysite::Odoo::Basket::Store::id_for( key_of($x) );
    Lazysite::Odoo::Basket::Store::update( $lz, $xid, sub { @{ $_[0] }{qw(state order as)} = ( 'quotation', 'S77777', 'account' ); 1 }, create => { visitor => 'v' } );
    ( $st, $a ) = hit( cookie => $x->{cookie} );
    is( $st,        401,               'an account basket without its session is 401' );
    is( $a->{kind}, 'signin-required', 'signin-required' );

    # a hold that ended
    my $y   = visitor();
    my $yid = Lazysite::Odoo::Basket::Store::id_for( key_of($y) );
    Lazysite::Odoo::Basket::Store::update( $lz, $yid, sub { $_[0]{lines} = [ { variant => 12, quantity => '1' } ]; 1 }, create => { visitor => 'v' }, now => time - 8 * 86400 );
    ( $st, $a ) = post( $y, { op => 'remove', variant => 12 } );
    is( $st,        410,       'a remove on a hold that has ended is 410' );
    is( $a->{kind}, 'expired', 'expired' );
    is_deeply( $a->{basket}{lines}, [], 'with the empty basket' );
    Lazysite::Odoo::Basket::Store::update( $lz, $yid, sub { $_[0]{lines} = [ { variant => 12, quantity => '1' } ]; 1 }, create => { visitor => 'v' }, now => time - 8 * 86400 );
    ( $st, $a ) = post( $y, { op => 'add', variant => 12, quantity => '1' } );
    is( $st,                            200, 'an add on one starts a new basket' );
    is( $a->{basket}{notices}[0]{kind}, 'expired-hold', 'and says the hold ended' );
};

subtest 'the caps refuse, and a count that cannot be read refuses' => sub {
    write_conf( $d, odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection', %CONF, basket_rate_per_visitor_hour => 2 );
    my $v = visitor();
    my ( $st, $a ) = post( $v, { op => 'add', variant => 12, quantity => '1' } );
    is( $st, 200, 'the first' );
    ( $st, $a ) = post( $v, { op => 'add', variant => 12, quantity => '1' } );
    is( $st, 200, 'the second' );
    ( $st, $a ) = post( $v, { op => 'add', variant => 12, quantity => '1' } );
    is( $st,        429,    'the third is over the visitor cap' );
    is( $a->{kind}, 'rate', 'rate' );
    my $w = visitor();
    ( $st, $a ) = post( $w, { op => 'add', variant => 12, quantity => '1' } );
    is( $st, 200, 'another visitor is not held back' );

    write_conf( $d, odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection', %CONF, basket_rate_per_visitor_hour => 1000, basket_rate_per_hour => 1 );
    ( $st, $a ) = post( $w, { op => 'add', variant => 12, quantity => '1' } );
    is( $st, 429, 'the site cap' );

    write_conf( $d, odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection', %CONF, basket_max_records => 1 );
    my $n = visitor();
    ( $st, $a ) = post( $n, { op => 'add', variant => 12, quantity => '1' } );
    is( $st,        503,    'a new record past the record cap is refused' );
    is( $a->{kind}, 'full', 'full' );

    write_conf( $d, odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection', %CONF );
    my $hour = int( time / 3600 );
    for my $h ( $hour, $hour + 1 ) { unlink "$lz/odoo/basket/rate/$h"; mkdir "$lz/odoo/basket/rate/$h" }
    ( $st, $a ) = post( $n, { op => 'add', variant => 12, quantity => '1' } );
    is( $st, 429, 'a counter that cannot be read refuses' );
    rmdir "$lz/odoo/basket/rate/$_" for $hour, $hour + 1;
};

subtest 'the access log line has the basket phases, and the header is the site\'s to show' => sub {
    my $v = visitor();
    my $n = () = log_lines();
    my ( $st, $a, $head ) = post( $v, { op => 'add', variant => 12, quantity => '1' } );
    is( $st, 200, 'a change' );
    my @l = log_lines();
    is( scalar @l, $n + 1, 'one line' );
    my $line = decode_json( $l[-1] );
    is( $line->{ch}, 'odoo', 'on the odoo channel' );
    ok( defined $line->{tm}{basket}, 'tm names the basket phase' ) or diag $l[-1];
    ok( defined $line->{tm}{call},   'and the call phase (the price read)' );
    ( $st, $a, $head ) = hit( cookie => $v->{cookie} );
    @l = log_lines();
    ok( defined decode_json( $l[-1] )->{tm}{copy}, 'a read names the copy phase' );
    unlike( $head, qr/^Server-Timing:/mi, 'no header for an anonymous visitor' );
    open my $fh, '>>', "$lz/lazysite.conf" or die;
    print {$fh} "server_timing: on\n";
    close $fh;
    ( $st, $a, $head ) = hit( cookie => $v->{cookie} );
    like( $head, qr/^Server-Timing: .*basket;dur=/mi, 'with server_timing: on the header has the phases' );
    like( $head, qr/copy;dur=/,                       'including the copy' );
};

subtest 'lazysite check says what the basket settings mean' => sub {
    require Lazysite::Odoo::Check;
    my $run = sub {
        write_conf( $d, odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection', @_ );
        my @out;
        quiet( sub { Lazysite::Odoo::Check::basket( $d, sub { my ( $level, $text ) = @_; push @out, "$level: $text" } ) } );
        return join "\n", @out;
    };
    is( $run->(), '', 'a site with no basket setting hears nothing' );
    like( $run->( basket_hold_days => 9 ), qr/FAIL: basket_hold_days is 9.*never longer/, 'a hold over 7 days is refused by name' );
    like( $run->( basket_hold_days => 0 ), qr/FAIL: basket_hold_days is 0/, 'and 0' );
    like( $run->( basket_hold_days => 5 ), qr/OK: basket_hold_days is 5/,   '5 is said' );
    like( $run->( basket_cache_ceiling => 'soon' ), qr/FAIL: basket_cache_ceiling is 'soon'/, 'a ceiling that is not a number' );
    like( $run->( basket_max_records => 10 ), qr/WARN: the basket has settings but no basket_binding_create/, 'no create binding is a warning' );
    like( $run->( basket_binding_create => 'no-such-binding' ), qr/WARN: basket_binding_create names 'no-such-binding'/, 'a binding the engine does not know' );
};

done_testing;
