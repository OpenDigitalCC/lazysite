#!/usr/bin/perl
# SM1480 decision 4, SM1514 R1, ruling 371 (plan section 14 step 9, test case 26): THE BROWSER HELPER'S
# BASKET. `LazysiteOdoo.basket` reads and changes the basket through GET and POST ?basket=1 and draws each
# answer into the page's [data-ls-odoo-basket] regions in place - the count, the total, the lines from a template,
# the notices, the words of a refusal - as text, with no reload; and a script that has no fetch leaves the
# form to the browser (the plain page, plan section 10).
#
# Run under node with a fake fetch and a small stand-in for the page (t/lib/odoo-basket-harness.js).
#
#   * a read is one GET, asks for no token, and fills the page as text (a name that is markup stays text)
#   * a change carries the visitor token (fetched once, for all) and the rev of the last answer, and the
#     page changes from its answer
#   * a stale token is fetched again and the change sent ONCE more, never a third time
#   * a refusal that carries the basket (basket-changed, stock) redraws it with the refusal's words; one
#     that carries none changes nothing but the words
#   * a contact sends the contact's own fields, as text, and nothing else the form held
#   * a click on a line's remove and on an add button are the calls
#   * the guest match (ruling 372): a read's `match` step is drawn in [data-ls-odoo-basket-match], one part per
#     step; the send and again buttons and the code form post op match; a refusal is one plain line; a read
#     with no match leaves the region hidden
#   * a sign-in re-reads the basket; with no fetch no form is taken over and nothing is requested; a page
#     with no region asks for nothing
#
# Sabotage: set the basket's figures as markup rather than text (the first subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root);

my $root  = repo_root();
my $asset = "$root/extensions/odoo/assets/lazysite-odoo.js";
my $node  = `sh -c 'command -v node || command -v nodejs' 2>/dev/null`;
chomp $node;
TestHelper::cannot_run('node is not installed, so the basket helper cannot be run') unless length $node && -x $node;

my $out = `$node "$root/t/lib/odoo-basket-harness.js" "$asset" 2>&1`;
my $f   = eval { decode_json($out) };
ok( $f && !$f->{error}, 'the behaviour harness ran' ) or TestHelper::cannot_run("harness: $out");

subtest 'a read fills the page as text and asks for no token' => sub {
    is_deeply( $f->{read}{requests}, ['GET /cgi-bin/lazysite-odoo.pl?basket=1'], 'one GET, at load' );
    is( $f->{read}{count}, '2',         'the count' );
    is( $f->{read}{total}, '7.68',      'the total, as Odoo gave it' );
    is( $f->{read}{state}, 'quotation', 'the state is on the region' );
    is_deeply( $f->{read}{names}, [ '<b>Rice</b>', '2' ], 'a name that is markup is the characters, not markup' );
    is_deeply( $f->{read}{variants}, ['12'], 'each row knows its variant' );
    is( $f->{read}{pay_hidden}, JSON::PP::false, 'the pay link is shown when the basket can be paid' );
    is_deeply( $f->{read}{notices}, ['This could not be added to your basket.'], 'the notices are listed' );
    is( $f->{read}{reloads}, 0, 'and the page did not reload' );
};

subtest 'a change carries the token and the last rev, and the page changes in place' => sub {
    is( $f->{add}{status}, 200,                                  'answered' );
    is( $f->{add}{url},    '/cgi-bin/lazysite-odoo.pl?basket=1', 'to the basket call' );
    is_deeply( $f->{add}{body}, { op => 'add', variant => 12, quantity => '2', rev => 4, visitor_token => 'T1' }, 'the add, as text, with the rev it last saw and the token' );
    is( $f->{add}{second_op},     'set', 'a second change' );
    is( $f->{add}{second_rev},    5,     'carries the rev of the answer to the first' );
    is( $f->{add}{token_fetches}, 1,     'the token was fetched once for both' );
    is( $f->{add}{count},         '3',   'the count follows the answer' );
    is( $f->{add}{name_text},     '<b>Rice</b>', 'a name stays text' );
    is( $f->{add}{current_units}, '3', 'and the helper knows the basket it last drew' );
    is( $f->{add}{reloads},       0,   'with no reload' );
};

subtest 'a stale token is tried once more and no more' => sub {
    is( $f->{csrf_retry}{status}, 200, 'recovered' );
    is_deeply( $f->{csrf_retry}{tokens}, [ 'T1', 'T2' ], 'the second try carries the fresh token' );
    is( $f->{csrf_twice}{posts},  2,   'refused twice: two POSTs and no more' );
    is( $f->{csrf_twice}{status}, 403, 'and the refusal is the answer' );
};

subtest 'a refusal says so in its own words, with the basket it carried' => sub {
    is( $f->{changed}{kind},  'basket-changed', 'a stale rev' );
    is( $f->{changed}{count}, '4',              'the basket as it now is is drawn' );
    is( $f->{changed}{error}, 'The basket has changed since you last saw it.', 'with the words' );
    is( $f->{unavailable}{count}, '2', 'a refusal with no basket leaves the page as it was' );
    is( $f->{unavailable}{error}, 'That could not be changed just now.', 'and says why' );
};

subtest 'a contact, a click and a sign-in' => sub {
    ok( $f->{prevented}, 'a form is taken over where fetch exists' );
    is_deeply(
        $f->{contact}{body},
        { op => 'contact', name => 'A. Customer', email => 'a@example.org', street => '1 High St', city => 'Leeds', zip => 'LS1 1AA', country => 'GB', rev => 1, visitor_token => 'T' },
        'the contact\'s own fields and nothing else the form held'
    );
    is_deeply( $f->{clicks}{ops}, [ 'remove', 'add' ], 'a click on remove and on add are the calls' );
    is_deeply( $f->{clicks}{variants}, [ 12, 12 ], 'with the variant of the row, and of the button' );
    is( $f->{clicks}{quantities}[1], '2', 'and the button\'s quantity' );
    is_deeply( $f->{signed_in}{reads_after}, ['GET /cgi-bin/lazysite-odoo.pl?basket=1'], 'a sign-in re-reads the basket' );
};

subtest 'the guest match is drawn in its own region, one step at a time (ruling 372)' => sub {
    my $t = JSON::PP::true;
    my $x = JSON::PP::false;
    is_deeply( $f->{match_send}{shown}, { box => $t, send => $t, code => $x, retry => $x, done => $x }, 'a read that carries step send shows the send button only' );
    is( $f->{match_send}{step}, 'send', 'and the region says the step' );
    is_deeply( $f->{match_ask}{body}, { op => 'match', rev => 7, visitor_token => 'T' }, 'the button posts op match with the token and rev, and no code' );
    is( $f->{match_ask}{url}, '/cgi-bin/lazysite-odoo.pl?basket=1', 'to the basket call' );
    is_deeply( $f->{match_ask}{shown}, { box => $t, send => $x, code => $t, retry => $x, done => $x }, 'the answer moves the page to the code step' );
    is( $f->{match_ask}{left}, '3', 'with the tries left' );
    is_deeply( $f->{match_code}{body}, { op => 'match', code => '123456', rev => 7, visitor_token => 'T' }, 'the code form sends the code, spaces taken out, and nothing else it held' );
    is( $f->{match_code}{error},      'That code is not right.', 'a wrong code is the server\'s one line, in the match region' );
    is( $f->{match_code}{page_error}, '',                        'and not also on the page\'s own error line' );
    is( $f->{match_code}{left}, '2', 'the tries left follow the answer' );
    ok( $f->{match_code}{shown}{code}, 'and the code step stays' );
    like( $f->{match_refusals}{rate},        qr/a moment ago/,         'rate is one plain line' );
    like( $f->{match_refusals}{unavailable}, qr/could not be done/,    'unavailable is one plain line' );
    like( $f->{match_refusals}{invalid},     qr/did not work/,         'invalid is one plain line' );
    is_deeply( $f->{match_retry}{shown}, { box => $t, send => $x, code => $x, retry => $t, done => $x }, 'retry shows its one line and button' );
    is_deeply( $f->{match_again}{body}, { op => 'match', rev => 7, visitor_token => 'T' }, 'the button asks again with no code' );
    is_deeply( $f->{match_done}{shown}, { box => $t, send => $x, code => $x, retry => $x, done => $t }, 'done shows the sentence only' );
    is( $f->{match_done}{text},  '<b>Linked.</b>', 'the server\'s sentence is text, never markup' );
    is( $f->{match_done}{error}, '',               'with no refusal left on the page' );
    is_deeply( $f->{match_none}{shown}, { box => $x, send => $x, code => $x, retry => $x, done => $x }, 'a read with no match leaves the region hidden' );
    ok( !$f->{match_none}{has_step_attr}, 'and adds no step to it' );
    is( $f->{match_no_box}{error}, 'That code is not right.', 'a page with no match region shows a refusal on its own error line' );
};

subtest 'without fetch the form is the browser\'s, and a page with no basket asks for nothing' => sub {
    is( $f->{nofetch}{submit_handlers}, 0, 'no form is taken over' );
    is( $f->{nofetch}{requests},        0, 'and nothing is requested' );
    is( $f->{no_region}{requests},      0, 'a page with no region asks for nothing' );
};

subtest 'a page with only a basket region still gets the helper (the engine adds it for the data-ls-odoo attribute)' => sub {
    like( 'data-ls-odoo-basket', qr{\bdata-ls-odoo\b}, 'the region attribute is one the injection matches' );
    open my $fh, '<', $asset or die "$asset: $!";
    local $/;
    my $src_all = <$fh>;
    close $fh;
    like( $src_all, qr{\[data-ls-odoo-basket\]}, 'and the helper looks for it' );
};

subtest 'the helper holds no token of a quotation and builds no markup from what it is given' => sub {
    open my $fh, '<', $asset or die "$asset: $!";
    local $/;
    my $src = <$fh>;
    close $fh;
    my ($basket) = $src =~ /(var BASKET = .*?\n  function basketWire.*?\n  \}\n)/s;
    ok( $basket, 'the basket part of the helper was found' );
    unlike( $basket, qr/access_token|\.innerHTML|insertAdjacentHTML|document\.write/, 'no token, no markup built from text' );
};

done_testing;
