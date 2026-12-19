#!/usr/bin/perl
# SM1514, ruling 371 (plan section 10, question 8): THE `odoo-basket:` PAGE SOURCE.
#
#   tt_page_var:
#     basket: odoo-basket:
#
# Called as core calls it (Lazysite::Odoo::Hooks::source_basket( $spec, \%ctx ), the ctx of a per-viewer
# source: page, docroot, cookie, identity - no query string):
#
# * a viewer with a record sees their own lines; a second viewer sees theirs, and a request with no cookie,
#   a forged one or a tampered one sees an empty basket and no token
# * a quotation is answered from its cached copy; a missing, aged-out, retired or another session's copy is
#   `unknown` (the helper script reads it live), and a `creating` record is `unknown`
# * a paid, ended basket has no lines and carries the guest-match step the endpoint would
# * NOTHING CALLS ODOO: the engine's call and the basket's send are counted, and are never reached
# * NOTHING IS WRITTEN: the store's files are byte-identical after the reads, and a held-out record is not
#   unlinked by a render
# * what comes out never holds the visitor's key, the quotation's access token or the record's own name
# * the form token is the viewer's own: it verifies for their key and for nobody else's
#
# Sabotage: make source_basket read the first record in the store, whoever the cookie names (the
# "another viewer" subtests go red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib", "$FindBin::Bin/../../../lib";
use TestHelper qw(setup_test_site site_tempdir);
use OdooTest   qw(enable_odoo);

my $d = site_tempdir();
setup_test_site($d);
enable_odoo($d);
require Lazysite::Odoo;
require Lazysite::Odoo::Hooks;
require Lazysite::Odoo::Visitor;
require Lazysite::Odoo::Basket;
require Lazysite::Odoo::Basket::Store;
require Lazysite::Odoo::Basket::Lines;
require Lazysite::Odoo::Basket::Copy;
require Lazysite::Odoo::ReadCache::Store;
{
    no warnings 'once';
    $Lazysite::Odoo::DOCROOT = $Lazysite::Odoo::Visitor::DOCROOT = $d;
}
my $lz = "$d/lazysite";

# --- the Odoo that must never be asked -------------------------------------------------------------------
my $calls = 0;
{
    no warnings 'redefine';
    for my $f (qw(Lazysite::Odoo::call Lazysite::Odoo::Basket::send_op)) {
        no strict 'refs';
        my $orig = \&{$f};
        *{$f} = sub { $calls++; return $orig->(@_) };
    }
}

sub viewer {
    my ( $key, $cookie ) = Lazysite::Odoo::Visitor::mint();
    die 'no visitor key' unless $key;
    return { key => $key, cookie => "lzs_odoo_visitor=$cookie", id => Lazysite::Odoo::Basket::Store::id_for($key) };
}

sub source {
    my ( $cookie, %o ) = @_;
    return Lazysite::Odoo::Hooks::source_basket( '', { page => '/shop/basket', key => '', prefix => 'odoo-basket', mode => 'render',
            docroot => $d, address => '203.0.113.5', host => 'shop.example', cookie => $cookie // '', identity => { user => '', groups => [] }, %o } );
}

sub put {   # a record, made as the basket's own store makes one, then changed by the test
    my ( $v, $cb, %o ) = @_;
    my ($r) = Lazysite::Odoo::Basket::Store::update( $lz, $v->{id}, $cb, create => { visitor => Lazysite::Odoo::Basket::Store::visitor_for( $v->{key} ) }, %o );
    die "no record for $v->{id}" unless $r;
    return $r;
}

sub quotation {
    my ( $v, %o ) = @_;
    my $now = $o{at} // time;
    return put(
        $v,
        sub {
            my ($x) = @_;
            my $b = Lazysite::Odoo::Basket::Lines::from_report(
                { %$x, order => $o{order} // 'S0042', as => $o{as} // 'guest' },
                { currency => 'GBP', lines => [ { variant => 12, name => $o{name} // 'Rice', quantity => '2', unit => '3.20', total => '6.40', orderable => 1 } ],
                    totals => { untaxed => '6.40', tax => '1.28', delivery => '0.00', total => '7.68' } },
                version => 'v1:abc'
            );
            @$x{qw(state order as token version)} = ( 'quotation', $o{order} // 'S0042', $o{as} // 'guest', 'ACCESS-TOKEN-SECRET', 'v1:abc' );
            $x->{lines} = [];
            $x->{copy} = $o{nocopy} ? undef : { v => 1, at => $now, gen => ( Lazysite::Odoo::ReadCache::Store::gen( $lz, "orders" ) // 0 ), who => $o{as} // 'guest', version => 'v1:abc', basket => $b, ( $o{sess} ? ( sess => $o{sess} ) : () ) };
            return 1;
        }
    );
}

sub slurp_all {
    my %h;
    for my $f ( glob "$lz/odoo/basket/*.json" ) { open my $fh, '<:raw', $f or die "$f: $!"; local $/; $h{$f} = <$fh>; close $fh }
    return \%h;
}

my $ALICE  = viewer();
my $BOB    = viewer();
my $NOBODY = viewer();    # a key the store has never seen

# Alice: two held lines. Bob: a quotation with a cached copy.
for my $l ( [ 12, '2' ], [ 13, '1' ] ) {
    my $r = Lazysite::Odoo::Basket::Lines::change( $lz, key => $ALICE->{key}, op => 'add', variant => $l->[0], quantity => $l->[1] );
    die 'could not add a line' unless $r->{ok};
}
quotation( $BOB, name => 'Bobs Beans' );
my $before = slurp_all();

subtest 'a viewer sees their own held lines, and a second viewer their own quotation' => sub {
    my $a = source( $ALICE->{cookie} );
    is( $a->{state}, 'lines', 'alice: held lines' );
    is_deeply( [ map { $_->{variant} } @{ $a->{lines} } ], [ 12, 13 ], 'her two lines' );
    is( $a->{units}, '3', 'three units' );
    ok( !defined $a->{lines}[0]{name}, 'unpriced: a render never asks Odoo for a name or a price' );
    my $b = source( $BOB->{cookie} );
    is( $b->{state},          'quotation',  'bob: a quotation' );
    is( $b->{lines}[0]{name}, 'Bobs Beans', 'his line, from the cached copy' );
    is( $b->{totals}{total},  '7.68',       'his total' );
    is( $b->{currency},       'GBP',        'his currency' );
    is( $b->{order},          'S0042',      'his order name' );
    is( $b->{can_pay},        1,            'and that it can be paid' );
    isnt( $a->{lines}[0]{variant}, undef, 'alice has lines' );
    unlike( encode_json($a), qr/Bobs Beans|S0042/, 'alice is shown nothing of bob\'s' );
    unlike( encode_json($b), qr/"variant":13/,     'bob is shown nothing of alice\'s' );
};

subtest 'no cookie, a forged one, a tampered one, a key nobody has a basket for: empty, and no token' => sub {
    my @none = (
        [ 'no cookie',     '' ],
        [ 'unknown key',   $NOBODY->{cookie} ],
        [ 'a made-up key', 'lzs_odoo_visitor=' . ( 'a' x 64 ) . '.' . ( 'b' x 64 ) ],
        [ 'a bare key (the record\'s own)', 'lzs_odoo_visitor=' . $BOB->{key} ],
        [ 'bob\'s key, alice\'s signature', do { my ($bk) = $BOB->{cookie} =~ /=([0-9a-f]{64})/; my ($as) = $ALICE->{cookie} =~ /\.([0-9a-f]{64})\z/; "lzs_odoo_visitor=$bk.$as" } ],
        [ 'other cookies only', 'a=1; b=2' ],
    );
    for my $c (@none) {
        my $r = source( $c->[1] );
        is( $r->{state},             'empty', "$c->[0]: empty" );
        is( scalar @{ $r->{lines} }, 0,       "$c->[0]: no lines" );
        is( $r->{visitor_token}, ( $c->[0] eq 'unknown key' ? Lazysite::Odoo::Visitor::csrf_token( $NOBODY->{key} ) : '' ), "$c->[0]: " . ( $c->[0] eq 'unknown key' ? 'a real viewer with no basket has their own token' : 'no token' ) );
    }
};

subtest 'the form token is the viewer\'s own, and the form target is a same-site path' => sub {
    my $a = source( $ALICE->{cookie} );
    ok( Lazysite::Odoo::Visitor::verify_csrf( $a->{visitor_token}, $ALICE->{key} ), 'alice\'s token verifies for her key' );
    ok( !Lazysite::Odoo::Visitor::verify_csrf( $a->{visitor_token}, $BOB->{key} ), '...and not for bob\'s' );
    is( $a->{post_url}, '/cgi-bin/lazysite-odoo.pl?basket=1', 'it posts to the basket call' );
    is( $a->{next},     '/shop/basket', 'and comes back to the page' );
    is( source( $ALICE->{cookie}, page => '//evil.example/x' )->{next}, '/', 'a page path that is not a same-site path returns to /' );
    is( source( $ALICE->{cookie}, page => '-' )->{next}, '/', 'so does no page' );
};

subtest 'a quotation with no usable copy is unknown, never read live' => sub {
    my %case = (
        'no copy'          => sub { my $x = viewer(); quotation( $x, nocopy => 1 ); $x },
        'an aged-out copy' => sub { my $x = viewer(); quotation( $x, at => time - 5000 ); $x },
        'a retired copy (an orders purge since)' => sub {
            my $x = viewer();
            quotation($x);
            require Lazysite::Odoo::ReadCache::Store;
            Lazysite::Odoo::ReadCache::Store::bump( $lz, 'orders' );
            $x;
        },
        'an account copy and no signed-in session' => sub { my $x = viewer(); quotation( $x, as => 'account', sess => 'abcdabcdabcdabcd' ); $x },
        'a basket being made (creating)' => sub { my $x = viewer(); put( $x, sub { $_[0]{state} = 'creating'; 1 } ); $x },
    );
    for my $name ( sort keys %case ) {
        my $x = $case{$name}->();
        my $r = source( $x->{cookie} );
        is( $r->{state},             'unknown', "$name: unknown" );
        is( scalar @{ $r->{lines} }, 0,         "$name: nothing is drawn from it" );
        ok( length $r->{visitor_token}, "$name: and the helper has a token to read it live" );
    }
};

subtest 'a paid, ended basket has no lines and the match step the endpoint offers' => sub {
    my $x = viewer();
    quotation($x);
    put(
        $x,
        sub {
            my ($r) = @_;
            $r->{email} = 'a@example.org'; # the address the guest gave; a paid end keeps it for the match
            Lazysite::Odoo::Basket::Copy::_end( $r, 1 );
            return 1;
        }
    );
    my $r = source( $x->{cookie} );
    is( $r->{state},             'ended', 'ended' );
    is( scalar @{ $r->{lines} }, 0,       'no lines' );
    is( $r->{match}{step},       'send',  'and the guest-match step' );
    unlike( encode_json($r), qr/a\@example\.org/, 'never the address itself' );
    my $y = viewer();
    put( $y, sub { 1 } );
    put( $y, sub { $_[0]{state} = 'ended'; 1 } );
    is_deeply( source( $y->{cookie} )->{match}, {}, 'an ended basket with no match offered carries an empty match' );
};

subtest 'a held-out record is empty to a render and is not unlinked by it' => sub {
    my $x = viewer();
    Lazysite::Odoo::Basket::Lines::change( $lz, key => $x->{key}, op => 'add', variant => 12, quantity => '1' );
    put( $x, sub { $_[0]{expires} = time - 10; 1 } );
    my $file = "$lz/odoo/basket/$x->{id}.json";
    ok( -f $file, 'the record is there' );
    is( source( $x->{cookie} )->{state}, 'empty', 'a basket held 7 days is empty to the page' );
    ok( -f $file, 'and the render did not remove it (a render writes nothing)' );
};

subtest 'nothing leaves the store but the viewer\'s own lines and figures' => sub {
    for my $v ( $ALICE, $BOB ) {
        my $j = encode_json( source( $v->{cookie} ) );
        unlike( $j, qr/\Q$v->{key}\E/,       'the visitor key is not in the answer' );
        unlike( $j, qr/\Q$v->{id}\E/,        'nor is the record\'s name' );
        unlike( $j, qr/ACCESS-TOKEN-SECRET/, 'nor is a quotation\'s access token' );
    }
};

subtest 'Odoo was never called, and nothing was written' => sub {
    is( $calls, 0, 'the engine\'s call and the basket\'s send were never reached' );
    my $after = slurp_all();
    for my $f ( keys %$before ) { is( $after->{$f}, $before->{$f}, 'unchanged: ' . ( $f =~ s{.*/}{}r ) ) }
};

subtest 'the extension declares the source per viewer, live and read-only' => sub {
    open my $fh, '<', "$FindBin::Bin/../../../extensions/odoo.pl" or die "odoo.pl: $!";
    local $/;
    my $t = <$fh>;
    close $fh;
    like( $t, qr/prefix\s*=>\s*'odoo-basket'.*?source_basket.*?per_viewer\s*=>\s*1.*?live\s*=>\s*1.*?read_only\s*=>\s*1/s, 'declared per viewer, live and read only, resolved by the extension\'s own function' );
};

subtest 'a record that cannot be read as a basket is unknown, not a dead source' => sub {
    my $bad = sub {
        my ( $name, $edit ) = @_;
        my $x = viewer();
        Lazysite::Odoo::Basket::Lines::change( $lz, key => $x->{key}, op => 'add', variant => 12, quantity => '1' )->{ok} or die 'line';
        my $file = "$lz/odoo/basket/$x->{id}.json";
        my $rec  = do {
            open my $in, '<:raw', $file or die "$file: $!";
            local $/; # scoped to this block: the secret file is read with the usual line end
            my $raw = <$in>;
            close $in;
            JSON::PP->new->decode($raw);
        };
        $edit->($rec);
        open my $out, '>:raw', $file or die "$file: $!";
        print {$out} JSON::PP->new->canonical->encode($rec);
        close $out;
        my $r = eval { source( $x->{cookie} ) };
        ok( !$@ && ref $r eq 'HASH', "$name: the source answers" ) or diag $@;
        is( $r->{state},             'unknown', "$name: unknown" );
        is( scalar @{ $r->{lines} }, 0,         "$name: nothing is drawn from it" );
        ok( length $r->{visitor_token}, "$name: the script has a token to read it live" );
    };
    $bad->( 'a line that is not a mapping', sub { $_[0]{lines} = [ 'junk', 5 ] } );
    $bad->( 'lines that are not a list',    sub { $_[0]{lines} = 'junk' } );
    $bad->( 'a line with no quantity', sub { $_[0]{lines} = [ { variant => 12 } ] } );
    $bad->( 'no revision',                     sub { delete $_[0]{rev} } );
    $bad->( 'a revision that is not a number', sub { $_[0]{rev} = {} } );
    my $q = viewer();
    quotation($q);
    put( $q, sub { $_[0]{copy}{basket}{lines} = 'junk'; $_[0]{copy}{basket}{notices} = { a => 1 }; 1 } );
    my $r = source( $q->{cookie} );
    is( $r->{state}, 'quotation', 'a copy whose lists are not lists still answers' );
    is_deeply( [ $r->{lines}, $r->{notices} ], [ [], [] ], '...with nothing drawn from them' );
    is( $calls, 0, 'and Odoo was not called' );
};

subtest 'a render writes nothing: no visitor secret on disk means an empty answer and no secret made' => sub {
    my $d2 = site_tempdir();
    setup_test_site($d2);
    my $secret = "$d2/lazysite/odoo/visitor.secret";
    ok( !-e $secret, 'there is no secret on this site' );
    my $forged = 'lzs_odoo_visitor=' . ( 'a' x 64 ) . '.' . ( 'b' x 64 );
    my $r = Lazysite::Odoo::Hooks::source_basket( '', { page => '/basket', docroot => $d2, cookie => $forged, identity => { user => '', groups => [] } } );
    is( $r->{state},         'empty', 'a well-formed cookie, no secret: empty' );
    is( $r->{visitor_token}, '',      'and no token' );
    ok( !-e $secret,             'no secret was made by the render' );
    ok( !-e "$d2/lazysite/odoo", 'and no folder for it' );
    my $s = Lazysite::Odoo::Hooks::source_basket( '', { page => '/basket', docroot => $d2, cookie => "$forged; lzs_odoo_session=" . ( 'c' x 20 ) . '.1.' . ( 'd' x 64 ), identity => {} } );
    is( $s->{state}, 'empty', 'with a session cookie too: empty' );
    ok( !-e "$d2/lazysite/odoo", 'and still nothing written' );
};

subtest 'the pay page path is a same-site path from odoo.conf, else /pay' => sub {
    is( source( $BOB->{cookie} )->{pay_url}, '/pay', 'default' );
    my %want = ( '/checkout/pay' => '/checkout/pay', '//evil.example/x' => '/pay', 'https://evil.example/' => '/pay', '/' => '/pay', '' => '/pay' );
    for my $v ( sort keys %want ) {
        open my $fh, '>', "$lz/odoo.conf" or die "odoo.conf: $!";
        print {$fh} "basket_pay_url: $v\n";
        close $fh;
        is( source( $BOB->{cookie} )->{pay_url}, $want{$v}, "'$v' gives $want{$v}" );
    }
    unlink "$lz/odoo.conf";
};

done_testing();
