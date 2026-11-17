#!/usr/bin/perl
# SM1472 (ruling 273): A PERSON'S CALL READS THE FIELD-DEFINITION STAMP THROUGH THE
# CONNECTION USER, IN MEMORY.
#
# A person's own Odoo login may not read ir.model.fields, and OOM then keeps no
# field definitions for it (Client::fields_cached). OOM's answer is a second ops
# config (cache_stamp_conf) naming a login: a file path, a second credential.
# The extension hands the Context a stamp_source instead, which opens the
# connection user (the one it already holds) on first need. The Config names no
# stamp conf, the Context says where the stamp comes from, and reading it reaches
# Odoo as the connection user, never as the person's session.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use OdooTest qw(oom_or_skip shop_ready);

BEGIN { oom_or_skip() }
use Lazysite::Odoo ();
use Odoo::Ops::Config  ();
use Odoo::Ops::Context ();

my ( $d, $fake ) = shop_ready();
my ($conn) = Lazysite::Odoo::connection();
my $ctx = Lazysite::Odoo::context( $conn, session => 'abcdefgh12345678', actor => 'person' );

is( $ctx->config->cache_stamp_conf, undef, 'no cache_stamp_conf: no second config file' );
is( $ctx->stamp_via, 'connection', 'the stamp comes from the connection user' );
ok( ref $ctx->{stamp_source} eq 'CODE', 'through a code reference, in memory' );

my $before = grep { $_->[5] eq 'ir.model.fields' } @{ $fake->object_calls };
is( $before, 0, 'nothing has read the stamp yet: it is opened on first need' );
$ctx->stamp_state;
my @read = grep { $_->[5] eq 'ir.model.fields' } @{ $fake->object_calls };
ok( scalar @read, 'asking for the stamp reaches Odoo, through the injected connection transport' );

# The connection user's own call keeps working as before, with no source of its own.
my $own = Lazysite::Odoo::context( $conn, actor => 'x' );
is( $own->stamp_via, undef, 'the connection user\'s own context needs no stamp source' );
is( $own->config->cache_stamp_conf, undef, 'and names no stamp conf' );

done_testing();
