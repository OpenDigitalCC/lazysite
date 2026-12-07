#!/usr/bin/perl
# SM1542 (n964, from the BOOM Lab demo shop): a page with work of its own at
# sign-in has a hook. Once a sign-in has succeeded the helper dispatches a
# CustomEvent `lazysite-odoo:signed-in` on document, driven under node with a
# stand-in DOM and a fake fetch (t/lib/odoo-signin-event-harness.js). Held:
#
#   * a page's own LazysiteOdoo.prompt() that succeeds fires it, once;
#   * `detail` is the display name the helper shows and nothing more: not the
#     login, the uid, the password or a token;
#   * a refused or cancelled sign-in, and the password step of a two-factor
#     sign-in, fire nothing; the code step that succeeds fires once;
#   * through the sign-in button the page's regions are read again BEFORE the event;
#   * a listener that throws does not undo the sign-in.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root);

my $root  = repo_root();
my $asset = "$root/extensions/odoo/assets/lazysite-odoo.js";
chomp( my $node = `sh -c 'command -v node || command -v nodejs' 2>/dev/null` );
plan skip_all => 'node is not installed' unless length $node && -x $node;

my $out = `$node "$root/t/lib/odoo-signin-event-harness.js" "$asset" 2>&1`;
my $f   = eval { decode_json($out) };
ok( $f && !$f->{error}, 'the harness ran' ) or TestHelper::cannot_run("harness: $out");

subtest 'a page\'s own prompt() fires it once, with the name' => sub {
    my $p = $f->{page_prompt};
    ok( $p->{result},           'the prompt resolved true' );
    is( $p->{events}, 1,        'one event' );
    is( $p->{type}, 'lazysite-odoo:signed-in', 'named so' );
    is_deeply( $p->{detail}, { name => 'Tove' }, 'its detail is the name the helper shows' );
    unlike( $p->{json}, qr/Sup3r|secret|password|token|tove\@example|uid/i, 'no credential, login or id in it' );
};

subtest 'a refused or cancelled sign-in fires nothing' => sub {
    is( $f->{refused}{before_cancel}, 0, 'a refused password' );
    is( $f->{refused}{after_cancel},  0, 'then a cancel' );
    ok( !$f->{refused}{result},          'the prompt resolved false' );
    is( $f->{totp_cancel}{events},    0, 'a cancel at the code step' );
};

subtest 'a two-factor sign-in fires once, at the code' => sub {
    is( $f->{totp}{after_password}, 0, 'not at the password' );
    is( $f->{totp}{after_code},     1, 'once at the code' );
    unlike( $f->{totp}{json}, qr/123456/, 'and the code is not in it' );
};

subtest 'through the sign-in button the regions come first' => sub {
    my $b = $f->{button};
    is( $b->{events}, 1,                     'one event' );
    is_deeply( $b->{detail}, { name => 'Tove' }, 'with the name' );
    is( $b->{region_reads}, 1,               'the region was read again' );
    cmp_ok( $b->{region_read_index}, '>=', 0, 'it was' );
    cmp_ok( $b->{requests_at_event}, '>', $b->{region_read_index}, 'and the read was sent before the event fired' );
    is( $f->{button_refused}{events},       0, 'a refused sign-in through the button fires nothing' );
    is( $f->{button_refused}{region_reads}, 0, 'and reads nothing again' );
};

subtest 'once per sign-in, heard by a document listener' => sub {
    is( $f->{twice}{events}, 2, 'two sign-ins, two events' );
    is_deeply( $f->{twice}{heard}, [ 'Tove', 'Tove' ], 'an addEventListener listener hears each' );
};

subtest 'a listener that throws leaves the sign-in standing' => sub {
    ok( $f->{thrown}{result}, 'the prompt still resolved true' );
};

done_testing();
