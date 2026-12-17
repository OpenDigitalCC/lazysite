#!/usr/bin/perl
# SM1480 decision 5: A LINK STAFF SEND BY PHONE OPENS A PAGE, AND THE CUSTOMER PAYS ON THE SITE.
#
# The pay page the payments extension ships (extensions/payments/pages/pay.md, SM1587) is opened as
# /pay?order=<reference>&access_token=<token> (an Odoo quotation's portal link carries the two). Run
# through the real processor, served by the extension's site_pages hook with payments on, this holds:
#
#   * the page renders with the link's order named, and a form that posts to the payments start
#     route (`/cgi-bin/lazysite-pay.pl?start=1`) carrying the link's order and access token as
#     hidden fields, each escaped once; the visitor token field is empty until the script fills it
#   * the page carries NO amount, no currency and no price: the amount is Odoo's, read by the
#     endpoint (a start with no amount of its own, t/integration/835)
#   * the script asks the endpoint for the visitor token (`?csrf=1`) and posts the form's three
#     fields to the form's own action; it follows the url the endpoint answers and says what a
#     refusal means
#   * a link with no order, or no token, shows no form
#   * the route the page posts to is a route the endpoint has, and the fields it names are the
#     ones the endpoint reads (checked in the endpoint's source, not by hand)
#
# Sabotage: put an amount field in the page (the no-amount subtest is red); post to another
# route (the route subtest is red).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(run_processor repo_root);
use PayTest qw(pay_site);

my $root    = repo_root();
my $site    = pay_site();    # payments on, its hook index built: the page is the extension's, there is no pay.md in the site
my $docroot = $site->{d};
ok( !-e "$docroot/pay.md", 'the site has no pay.md of its own' );

sub fetch {
    my ($qs) = @_;
    my $out = run_processor( $docroot, '/pay', QUERY_STRING => $qs ) // '';
    my ( $head, $body ) = split /\r?\n\r?\n/, $out, 2;
    return ( $head // '', $body // '' );
}
sub unesc {
    my $s = shift;
    $s =~ s/&#(\d+);/chr $1/ge;
    $s =~ s/&lt;/</g;
    $s =~ s/&gt;/>/g;
    $s =~ s/&quot;/"/g;
    $s =~ s/&amp;/&/g;
    return $s;
}

# The link as staff send it: Odoo's portal token is hex-ish, and a reference is letters and digits.
my ( $ORDER, $TOKEN ) = ( 'S00042', 'a1b2c3d4-e5f6-7890-abcd-ef1234567890' );

subtest 'the page names the order and posts it with its token to the start route' => sub {
    my ( $head, $html ) = fetch("order=$ORDER&access_token=$TOKEN");
    ok( length $html && $head !~ m{\AStatus: [45]}, 'it rendered' );
    like( $html, qr{<strong>\Q$ORDER\E</strong>}, 'the order is named' );
    my ($form) = $html =~ m{(<form\b[^>]*data-ls-pay-link[^>]*>.*?</form>)}s;
    ok( $form, 'the pay form is there' ) or diag $html;
    like( $form, qr{method="POST"}i,                              'it posts' );
    like( $form, qr{action="/cgi-bin/lazysite-pay\.pl\?start=1"}, 'to the payments start route' );
    like( $form, qr{<input type="hidden" name="order" value="\Q$ORDER\E">}, 'carrying the link\'s order' );
    like( $form, qr{<input type="hidden" name="access_token" value="\Q$TOKEN\E">}, 'and its access token' );
    like( $form, qr{<input type="hidden" name="visitor_token" value="">}, 'with the visitor token left for the script to fill' );
    is( scalar( () = $form =~ /<input\b/g ), 3, 'and no other field' );
    like( $form, qr{<button type="submit" disabled>}, 'the button waits for that token' );
};

subtest 'the page carries no amount, no currency and no price' => sub {
    my ( undef, $html ) = fetch("order=$ORDER&access_token=$TOKEN&amount=1&currency=USD&price=1");
    my ($form) = $html =~ m{(<form\b[^>]*data-ls-pay-link[^>]*>.*?</form>)}s;
    unlike( $form, qr/name="(?:amount|currency|price|total)"/i, 'no such field in the form' );
    unlike( $html, qr/(?:^|\W)(?:amount|currency|price)\s*[:=]\s*['"]?\d/i, 'no figure in the page' );
    unlike( $html, qr/[\$\x{20ac}\x{a3}]\s*\d/, 'no money in the text' );
    my ($script) = $html =~ m{<script>(.*?)</script>}s;
    ok( $script, 'the script is there, whole' ) or diag $html;
    unlike( $script, qr/amount|currency|price/i, 'and it says nothing of an amount: the body it posts is the three fields' );
    unlike( $html, qr/USD/, 'a figure in the link is not echoed' );
};

subtest 'the script gets the visitor token and posts the form\'s fields to the form\'s own action' => sub {
    my ( undef, $html ) = fetch("order=$ORDER&access_token=$TOKEN");
    my ($script) = $html =~ m{<script>(.*?)</script>}s;
    like( $script, qr{fetch\('/cgi-bin/lazysite-pay\.pl\?csrf=1', \{ credentials: 'same-origin' \}\)}, 'it asks the endpoint for the visitor token, with its cookie' );
    like( $script, qr/form\.elements\.visitor_token\.value\s*=\s*d\.visitor_token/, 'and puts it in the form' );
    like( $script, qr/fetch\(form\.action, \{ method: 'POST'/, 'then posts to the form\'s own action' );
    like( $script, qr/order: form\.elements\.order\.value, access_token: form\.elements\.access_token\.value, visitor_token: form\.elements\.visitor_token\.value/,
        'the link\'s order and token and the visitor token' );
    like( $script, qr/d\.ok && d\.url\) \{ window\.location\.href = d\.url/, 'it follows the url the endpoint answers' );
    for my $said (qw(not-found changed rate already-paid cancelled expired nothing-to-pay)) {
        like( $script, qr/'\Q$said\E':/, "a refusal of kind or reason $said is said in words" );
    }
    unlike( $script, qr/\Q$TOKEN\E|\Q$ORDER\E/, 'the script holds neither value: it reads them from the form' );
};

subtest 'the link\'s values reach the page escaped once, whatever they hold' => sub {
    my $order = q(S"<b>&'1);
    my $tok   = q(t"><img src=x onerror=alert(1)>);
    my $enc = sub { my $s = shift; $s =~ s/([^A-Za-z0-9\-_.~])/sprintf('%%%02X', ord $1)/ge; $s };
    my ( undef, $html ) = fetch( 'order=' . $enc->($order) . '&access_token=' . $enc->($tok) );
    my ($o) = $html =~ m{name="order" value="([^"]*)"};
    my ($t) = $html =~ m{name="access_token" value="([^"]*)"};
    is( unesc($o), $order, 'the order, as sent' );
    is( unesc($t), $tok,   'the token, as sent' );
    unlike( $html, qr/<img src=x/, 'and no tag of the link\'s opens' );
};

subtest 'a link with no order, or no token, shows no form' => sub {
    for my $qs ( '', "order=$ORDER", "access_token=$TOKEN", 'order=&access_token=' ) {
        my ( undef, $html ) = fetch($qs);
        unlike( $html, qr/data-ls-pay-link/, "no pay form for '$qs'" );
        like( $html, qr/missing the order or its\s+key/, 'and it says what to do' );
    }
};

subtest 'the route and fields the page uses are the endpoint\'s own' => sub {
    open my $fh, '<', "$root/lazysite-pay.pl" or die $!;
    my $src = do { local $/; <$fh> };
    close $fh;
    like( $src, qr/\$q->\{start\}\s*\/\/\s*''\s*\)\s*eq\s*'1'/, 'the endpoint has the start route the form names' );
    like( $src, qr/\$q->\{csrf\}\s*\/\/\s*''\s*\)\s*eq\s*'1'/, 'and the visitor-token route the script asks' );
    like( $src, qr/for my \$f \(qw\(order access_token\)\)/, 'it reads the order and the access token of a request' );
    like( $src, qr/visitor_token/, 'and the visitor token' );
    like( $src, qr{JSON::PP->new->decode\(\$raw\)}, 'a JSON body is what the script sends, and the endpoint decodes it' );
};

done_testing();
