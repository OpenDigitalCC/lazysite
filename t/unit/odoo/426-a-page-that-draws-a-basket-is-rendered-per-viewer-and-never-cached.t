#!/usr/bin/perl
# SM1514, ruling 371: A PAGE THAT DRAWS THE BASKET, through the real render path - the processor run as the
# CGI it is, as t/unit/odoo/30 runs it for `odoo-identity:`:
#
#   tt_page_var:
#     basket: odoo-basket:
#   ...
#   ::: odoo-basket
#   :::
#
# * two visitors rendering the same page each see only their own basket, and the page served to the second
#   is not the first one's: it is never read from or written to the shared page cache and is no-store
# * a visitor with no basket, and one with no cookie, see the empty basket and no form
# * a value Odoo gave (a product name) is escaped once: by core, not again by the component
# * the page carries the visitor's own form token and never the visitor key or a quotation's access token
# * a page that uses the source from outside its own front matter is refused, not cached
# * no Odoo is configured on this site: the render cannot have called it
#
# Sabotage: let the page cache the render (remove per_viewer from the source's declaration), or answer
# the first record in the store whoever the cookie names.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib", "$FindBin::Bin/../../../lib";
use TestHelper qw(setup_test_site site_tempdir processor_path load_processor);
use OdooTest   qw(enable_odoo);

use Lazysite::Odoo::Visitor       ();
use Lazysite::Odoo::Basket::Store ();
use Lazysite::Odoo::Basket::Lines ();
use Lazysite::Odoo::Basket::Copy  ();
use Lazysite::Odoo::Session       ();
use Digest::SHA                   qw(sha256_hex);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

sub slurp {
    my ($p) = @_;
    open my $fh, '<', $p or return '';
    local $/;
    my $t = <$fh>;
    close $fh;
    return $t;
}

my $docroot = site_tempdir();
setup_test_site($docroot);
enable_odoo($docroot);
{
    no warnings 'once';
    $Lazysite::Odoo::Visitor::DOCROOT = $docroot;
}
my $lz = "$docroot/lazysite";

# WITH A ttl:, which is the shape that leaks: a page with a ttl: is served from the cache for that long.
spit( "$docroot/basket.md",
    "---\ntitle: Basket\nttl: 300\ntt_page_var:\n  basket: odoo-basket:\n---\n::: odoo-basket\n:::\n" );
spit( "$docroot/plain.md", "---\ntitle: Plain\nttl: 300\n---\nPLAIN-PAGE\n" );

my $logfile = "$docroot/../render.log";

sub render {
    my ( $uri, %as ) = @_;
    local %ENV = %ENV;
    delete $ENV{$_}
        for grep { /\AHTTP_X_REMOTE_|\ALAZYSITE_(?!DEV_SERVER\z|EXTENSION_DIRS\z)|\AHTTP_COOKIE\z/ } keys %ENV;
    $ENV{DOCUMENT_ROOT}      = $as{docroot} // $docroot;
    $ENV{REDIRECT_URL}       = $uri;
    $ENV{REQUEST_METHOD}     = 'GET';
    $ENV{QUERY_STRING}       = '';
    $ENV{LAZYSITE_LOG_LEVEL} = 'INFO';
    $ENV{HTTP_COOKIE}        = $as{cookie} if defined $as{cookie};
    unlink $logfile;
    my $proc = processor_path();
    my $out  = qx($^X \Q$proc\E 2>\Q$logfile\E);
    return ( $out, slurp($logfile) );
}

sub viewer {
    my ( $key, $cookie ) = Lazysite::Odoo::Visitor::mint();
    die 'no visitor key' unless $key;
    return { key => $key, cookie => "lzs_odoo_visitor=$cookie", id => Lazysite::Odoo::Basket::Store::id_for($key) };
}

my $ALICE = viewer();
my $BOB   = viewer();
my $CARL  = viewer();    # a visitor with a key and no basket

# Alice holds two lines; Bob holds a quotation with a cached copy whose product name carries markup.
Lazysite::Odoo::Basket::Lines::change( $lz, key => $ALICE->{key}, op => 'add', variant => 12, quantity => '2' )->{ok} or die 'alice';
Lazysite::Odoo::Basket::Lines::change( $lz, key => $ALICE->{key}, op => 'add', variant => 13, quantity => '1' )->{ok} or die 'alice';
{
    my ($r) = Lazysite::Odoo::Basket::Store::update(
        $lz, $BOB->{id},
        sub {
            my ($x) = @_;
            my $b = Lazysite::Odoo::Basket::Lines::from_report(
                { %$x, order => 'S0042', as => 'guest' },
                { currency => 'GBP', lines => [ { variant => 77, name => 'Bobs <b>Beans</b> & Rice', quantity => '4', unit => '1.10', total => '4.40', orderable => 1 } ],
                    totals => { untaxed => '4.40', tax => '0.88', delivery => '0.00', total => '5.28' } },
                version => 'v1:x'
            );
            @$x{qw(state order as token version lines)} = ( 'quotation', 'S0042', 'guest', 'ACCESS-TOKEN-SECRET', 'v1:x', [] );
            $x->{copy} = { v => 1, at => time, gen => 0, who => 'guest', version => 'v1:x', basket => $b };
            return 1;
        },
        create => { visitor => Lazysite::Odoo::Basket::Store::visitor_for( $BOB->{key} ) }
    );
    die 'bob' unless $r;
}

# --- THE CANARY ----------------------------------------------------------------
{
    my ($out) = render('/plain');
    like( $out, qr/PLAIN-PAGE/, 'canary: an ordinary page renders' );
    ok( -f "$docroot/plain.html", 'canary: and is written to the page cache' );
}

subtest 'two visitors, one page: each sees only their own basket' => sub {
    my ($a) = render( '/basket', cookie => $ALICE->{cookie} );
    like( $a, qr/data-ls-odoo-basket-variant="12"/,  'alice: her first line' );
    like( $a, qr/data-ls-odoo-basket-variant="13"/,  'alice: her second line' );
    like( $a, qr/data-ls-odoo-basket-state="lines"/, 'alice: held lines' );
    like( $a, qr/Product 12/, 'alice: an unpriced line is named by its number' );
    unlike( $a, qr/Beans|S0042|variant="77"/, 'alice is shown nothing of bob\'s' );
    my ($b) = render( '/basket', cookie => $BOB->{cookie} );
    like( $b, qr/data-ls-odoo-basket-state="quotation"/, 'bob: a quotation' );
    like( $b, qr/data-ls-odoo-basket-variant="77"/,      'bob: his line' );
    like( $b, qr/>5\.28</, 'bob: his total, from the cached copy' );
    unlike( $b, qr/variant="1[23]"|Product 1[23]/, 'bob is shown nothing of alice\'s' );
    like( $b, qr{data-ls-odoo-basket-order>S0042<}, 'bob: the order name' );
    like( $b, qr{<a data-ls-odoo-basket-pay href="/pay">Pay</a>}, 'bob: a Pay link, as the basket can be paid' );
    like( $a, qr{<a data-ls-odoo-basket-pay href="/pay" hidden>Pay</a>}, 'alice: a Pay link that is hidden, as lines cannot be paid yet' );
    unlike( $a . $b, qr/^Set-Cookie:/mi, 'a render sets no cookie' );
    my ($a2) = render( '/basket', cookie => $ALICE->{cookie} );
    like( $a2, qr/data-ls-odoo-basket-variant="12"/, 'and alice, again, still gets hers' );
    unlike( $a2, qr/variant="77"/, '...and not the page rendered for bob in between' );
};

subtest 'the cache: never read, never written, no-store - one visitor\'s basket is not the next\'s' => sub {
    unlink "$docroot/basket.html";
    my ($a) = render( '/basket', cookie => $ALICE->{cookie} );
    ok( !-f "$docroot/basket.html", 'the basket page is not written to the page cache' );
    like( $a, qr/^Cache-Control:[^\n]*no-store/mi, 'and is no-store on output' );
    my ($b) = render( '/basket', cookie => $BOB->{cookie} );
    unlike( $b, qr/variant="1[23]"/, 'the next visitor is not served the first one\'s page' );
    like( $b, qr/variant="77"/, '...they get their own render' );
    my ($n) = render('/basket');
    unlike( $n, qr/variant="(?:12|13|77)"/, 'and one with no cookie is served neither' );
    ok( !-f "$docroot/basket.html", 'still nothing in the page cache' );
# a page cache file for this page, planted as if it had been written, is not served to a viewer either
    spit( "$docroot/basket.html", "<html>STALE-SHARED-COPY variant=\"12\"</html>" );
    my ($c) = render( '/basket', cookie => $BOB->{cookie} );
    unlike( $c, qr/STALE-SHARED-COPY/, 'a shared copy that was on disk is not served in place of the viewer\'s own render' );
    like( $c, qr/variant="77"/, 'the viewer\'s own render is what they get' );
    unlink "$docroot/basket.html";
};

subtest 'an empty basket: no lines, no form, no token' => sub {
    for my $who ( [ 'no cookie', undef ], [ 'a key with no basket', $CARL->{cookie} ], [ 'a made-up cookie', 'lzs_odoo_visitor=' . ( 'a' x 64 ) . '.' . ( 'b' x 64 ) ] ) {
        my ($o) = render( '/basket', ( defined $who->[1] ? ( cookie => $who->[1] ) : () ) );
        like( $o, qr/data-ls-odoo-basket-state="empty"/, "$who->[0]: empty" );
        like( $o, qr/Your basket is empty\./,            "$who->[0]: says so" );
        unlike( $o, qr/name="op" value="(?:set|remove)"/, "$who->[0]: no form to change a line" );
        unlike( $o, qr/<li data-ls-odoo-basket-line data-ls-odoo-basket-variant/, "$who->[0]: no line" );
    }
    my ($c) = render( '/basket', cookie => $CARL->{cookie} );
    my ($n) = render('/basket');
    unlike( $n, qr/name="visitor_token" value="[^"]/, 'with no key no form carries a token' );
    like( $c, qr/data-ls-odoo-basket-match hidden/, 'and the match part is hidden: only a paid basket offers it' );
};

subtest 'the forms carry the viewer\'s own token, the page\'s own return path, and no secret' => sub {
    my ($a) = render( '/basket', cookie => $ALICE->{cookie} );
    my $tok = Lazysite::Odoo::Visitor::csrf_token( $ALICE->{key} );
    like( $a, qr/name="visitor_token" value="\Q$tok\E"/, 'alice\'s own token' );
    like( $a, qr{<form method="post" action="/cgi-bin/lazysite-odoo\.pl\?basket=1"}, 'posting to the basket call' );
    like( $a, qr{name="next" value="/basket"}, 'and back to this page' );
    like( $a, qr/name="op" value="remove"/,    'a remove form' );
    like( $a, qr/<template>.*?data-ls-odoo-basket-remove/s, 'the helper\'s row template is there to redraw in place' );
    unlike( $a, qr/\Q$ALICE->{key}\E|\Q$ALICE->{id}\E/, 'the visitor key and record name are not in the page' );
    my ($b) = render( '/basket', cookie => $BOB->{cookie} );
    unlike( $b, qr/ACCESS-TOKEN-SECRET/, 'a quotation\'s access token is not in the page' );
    unlike( $b, qr/\Q$tok\E/,            'and alice\'s token is not in bob\'s page' );
};

subtest 'a value Odoo gave is escaped once, by core' => sub {
    my ($b) = render( '/basket', cookie => $BOB->{cookie} );
    like( $b, qr/Bobs &lt;b&gt;Beans&lt;\/b&gt; &amp; Rice/, 'escaped' );
    unlike( $b, qr/<b>Beans|&amp;lt;|&amp;amp;/, 'and not again, and no markup from Odoo survives' );
};

sub put_record {
    my ( $v, $cb ) = @_;
    my ($r) = Lazysite::Odoo::Basket::Store::update( $lz, $v->{id}, $cb, create => { visitor => Lazysite::Odoo::Basket::Store::visitor_for( $v->{key} ) } );
    die 'record' unless $r;
    return $r;
}

sub quotation_for {
    my ( $v, %o ) = @_;
    return put_record(
        $v,
        sub {
            my ($x) = @_;
            my $b = Lazysite::Odoo::Basket::Lines::from_report(
                { %$x, order => $o{order}, as => $o{as} // 'guest' },
                { currency => 'GBP', lines => [ { variant => 5, name => 'Tea', quantity => '1', unit => '2.00', total => '2.00', orderable => 1 } ],
                    totals => { untaxed => '2.00', tax => '0.40', delivery => '0.00', total => '2.40' } },
                version => 'v1:q'
            );
            @$x{qw(state order as token version lines)} = ( 'quotation', $o{order}, $o{as} // 'guest', 'ACCESS-TOKEN-SECRET', 'v1:q', [] );
            $x->{copy} = $o{nocopy} ? undef : { v => 1, at => time, gen => 0, who => $o{as} // 'guest', version => 'v1:q', basket => $b, ( $o{sess} ? ( sess => $o{sess} ) : () ) };
            return 1;
        }
    );
}

subtest 'an account\'s quotation is drawn for its own session, and is unknown without it' => sub {
    my $sid  = 'session-id-for-the-test';
    my $cv   = Lazysite::Odoo::Session::mint_cookie($sid) // die 'no session cookie';
    my $acct = viewer();
    quotation_for( $acct, order => 'S0077', as => 'account', sess => substr( sha256_hex($sid), 0, 16 ) );
    my ($with) = render( '/basket', cookie => "$acct->{cookie}; lzs_odoo_session=$cv" );
    like( $with, qr/data-ls-odoo-basket-state="quotation"/, 'with the session: the quotation' );
    like( $with, qr{data-ls-odoo-basket-order>S0077<},               'its order name' );
    like( $with, qr/>2\.40</,                                        'its total' );
    like( $with, qr{<a data-ls-odoo-basket-pay href="/pay">Pay</a>}, 'and a Pay link that is shown' );
    unlike( $with, qr/^Set-Cookie:/mi, 'no cookie set' );
    my ($without) = render( '/basket', cookie => $acct->{cookie} );
    like( $without, qr/data-ls-odoo-basket-state="unknown"/, 'without the session: unknown' );
    unlike( $without, qr/S0077|Tea|variant="5"/, '...and nothing of the account\'s basket is drawn' );
    my $other   = Lazysite::Odoo::Session::mint_cookie('another-session-id') // die;
    my ($wrong) = render( '/basket', cookie => "$acct->{cookie}; lzs_odoo_session=$other" );
    like( $wrong, qr/data-ls-odoo-basket-state="unknown"/, 'with another person\'s session: unknown' );
    unlike( $wrong, qr/S0077|Tea/, '...and nothing drawn' );
};

subtest 'unknown draws no lines and points a visitor without script at the page' => sub {
    my $v = viewer();
    quotation_for( $v, order => 'S0099', nocopy => 1 );
    my ($o) = render( '/basket', cookie => $v->{cookie} );
    like( $o, qr/data-ls-odoo-basket-state="unknown"/, 'unknown' );
    unlike( $o, qr/S0099|<li data-ls-odoo-basket-line data-ls-odoo-basket-variant/, 'no order and no line' );
    like( $o, qr{<noscript><p><a href="/cgi-bin/lazysite-odoo\.pl\?basket=1&amp;view=page">See your basket</a>}, 'a link to the plain page' );
    unlike( $o, qr/name="op" value="(?:set|remove)"/, 'and no form to change a line is drawn' );
    like( $o, qr/data-ls-odoo-basket-match hidden/, 'nor a match step' );
};

subtest 'an ended basket is empty, and offers the guest match when the record does' => sub {
    my $v = viewer();
    quotation_for( $v, order => 'S0123' );
    put_record(
        $v,
        sub {
            my ($r) = @_;
            $r->{email} = 'guest@example.org';
            Lazysite::Odoo::Basket::Copy::_end( $r, 1 );
            return 1;
        }
    );
    my ($o) = render( '/basket', cookie => $v->{cookie} );
    like( $o, qr/data-ls-odoo-basket-state="ended"/, 'ended' );
    like( $o, qr/Your basket is empty\./,            'empty' );
    unlike( $o, qr/S0123|<li data-ls-odoo-basket-line data-ls-odoo-basket-variant/, 'no order, no line' );
    like( $o, qr/data-ls-odoo-basket-match data-ls-odoo-basket-match-step="send"/, 'the match box is shown at step send' );
    like( $o, qr/<div data-ls-odoo-basket-match-send><p>We can email a code/, 'the send part is shown' );
    like( $o, qr/<form [^>]*data-ls-odoo-basket-match-code hidden>/, '...and the code part is hidden' );
    my $tok = Lazysite::Odoo::Visitor::csrf_token( $v->{key} );
    like( $o, qr/name="visitor_token" value="\Q$tok\E"><input type="hidden" name="op" value="match">/, 'a match form carries the viewer\'s token and op=match' );
    unlike( $o, qr/guest\@example\.org|ACCESS-TOKEN-SECRET/, 'never the address or the access token' );
    my $none = viewer();
    quotation_for( $none, order => 'S0124' );
    put_record( $none, sub { Lazysite::Odoo::Basket::Copy::_end( $_[0], 0 ); 1 } );
    my ($n) = render( '/basket', cookie => $none->{cookie} );
    like( $n, qr/data-ls-odoo-basket-state="ended"/, 'an ended basket that was not paid: ended' );
    like( $n, qr/<div data-ls-odoo-basket-match hidden>/, '...and no match is offered' );
};

subtest 'a render writes nothing: a well-formed cookie on a site with no visitor secret renders empty and makes no file' => sub {
    my $d2 = site_tempdir();
    setup_test_site($d2);
    enable_odoo($d2);
    spit( "$d2/basket.md", "---\ntitle: Basket\nttl: 300\ntt_page_var:\n  basket: odoo-basket:\n---\n::: odoo-basket\n:::\n" );
    my $secret = "$d2/lazysite/odoo/visitor.secret";
    ok( !-e $secret, 'no secret on this site' );
    my $forged = 'lzs_odoo_visitor=' . ( 'a' x 64 ) . '.' . ( 'b' x 64 );
    my ($o) = render( '/basket', cookie => $forged, docroot => $d2 );
    like( $o, qr/data-ls-odoo-basket-state="empty"/, 'empty' );
    like( $o, qr/Your basket is empty\./,            'says so' );
    unlike( $o, qr/^Set-Cookie:/mi, 'sets no cookie' );
    ok( !-e $secret,             'the render made no secret' );
    ok( !-e "$d2/lazysite/odoo", 'and no folder for the basket or the secret' );
};

subtest 'a use of the source outside the page\'s own front matter is refused, not cached' => sub {
    load_processor($docroot);
    no warnings 'once';
    local %main::RENDER_QUERY = ();
    local $ENV{HTTP_COOKIE} = $ALICE->{cookie};
    my ( %v, $log );
    {
        open my $fh, '>', \$log or die $!;
        local *STDERR = $fh;
        %v = main::resolve_tt_vars( { basket => 'odoo-basket:' } );
    }
    is( $v{basket}, '', 'it renders as nobody' );
    like( $log, qr/odoo-basket: binding refused.*cached and served to another viewer/, 'and the log says why' );
};

done_testing();
