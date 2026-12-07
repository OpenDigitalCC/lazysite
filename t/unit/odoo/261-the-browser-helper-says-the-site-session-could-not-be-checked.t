#!/usr/bin/perl
# RULING 340 (SM1532), the browser half: when the token answer says the server could not CHECK
# the site session (`site_session: "unchecked"`) and so ended the Odoo session, the helper shows
# the person a message - into the page's [data-ls-odoo-site-session] node, or a role=alert
# paragraph it adds - and an ordinary answer shows nothing. t/integration/828 holds the server.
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
plan skip_all => 'node is not installed' unless length $node && -x $node;

my $out = `$node "$root/t/lib/odoo-helper-harness.js" "$asset" 2>&1`;
my $f   = eval { decode_json($out) };
ok( $f && !$f->{error}, 'the behaviour harness ran' ) or TestHelper::cannot_run("harness: $out");

my $u = $f->{site_unchecked};
like( $u->{text}, qr/site session could not be checked/, 'an unchecked site session is said, in the page\'s node' );
like( $u->{text}, qr/Sign in again, or contact the site operator/, '...with what to do' );
ok( $u->{shown}, '...and the node is shown' );
is( $u->{ordinary_text}, '', 'an ordinary answer says nothing' );
ok( $u->{ordinary_hidden}, '...and leaves the node hidden' );
is( $u->{made}, 1, 'a page with no node gets one paragraph added' );
is( $u->{made_role}, 'alert', '...as an alert' );
like( $u->{made_text}, qr/site session could not be checked/, '...with the message' );

done_testing;
