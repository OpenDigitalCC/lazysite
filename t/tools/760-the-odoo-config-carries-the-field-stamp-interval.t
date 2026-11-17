#!/usr/bin/perl
# SM1472 (ruling 273, option c): THE FIELD-DEFINITION STAMP'S INTERVAL IS A SITE
# SETTING, DEFAULT 60 SECONDS.
#
# OOM re-reads the state of ir.model.fields (three calls) every
# cache_ttl_fields_stamp seconds, 5 unless told. The extension told it nothing,
# so a page a person waits for paid it every few seconds. `odoo_fields_stamp_ttl`
# is passed to OOM's Config in both in-process contexts (the connection user's
# and a person's own session) and to oomd's own conf. Empty is 60; a site's own
# value reaches all three; a value that is not whole seconds is refused by name.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use OdooTest qw(oom_or_skip shop_ready write_conf);

BEGIN { oom_or_skip() }
use Lazysite::Odoo ();
use Odoo::Ops::Config  ();
use Odoo::Ops::Context ();
use Lazysite::Odoo::Daemon ();

my ( $d, $fake ) = shop_ready();

sub conn_with {
    my (%kv) = @_;
    write_conf( $d,
        odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection',
        odoo_packs => OdooTest::shop_namespace(), %kv );
    my ( $c, $why ) = Lazysite::Odoo::connection();
    return ( $c, $why );
}

subtest 'unset: 60 seconds, not OOM\'s 5' => sub {
    my ($c) = conn_with();
    is( $c->{fields_stamp_ttl}, 60, 'the connection carries 60' );
    is( Lazysite::Odoo::context($c)->config->cache_ttl_fields_stamp, 60, 'the connection user\'s Config' );
    is( Lazysite::Odoo::context( $c, session => 'abcdefgh12345678' )->config->cache_ttl_fields_stamp,
        60, 'a person\'s session Config' );
    my ( $text, $why ) = Lazysite::Odoo::Daemon::render_conf($d);
    like( $text // '', qr/^cache_ttl_fields_stamp = 60$/m, 'and oomd\'s own conf' ) or diag $why;
};

subtest 'a site\'s own value reaches all three' => sub {
    my ($c) = conn_with( odoo_fields_stamp_ttl => 300 );
    is( $c->{fields_stamp_ttl}, 300, 'the connection carries it' );
    is( Lazysite::Odoo::context($c)->config->cache_ttl_fields_stamp, 300, 'the connection user\'s Config' );
    is( Lazysite::Odoo::context( $c, session => 'abcdefgh12345678' )->config->cache_ttl_fields_stamp,
        300, 'a person\'s session Config' );
    my ($text) = Lazysite::Odoo::Daemon::render_conf($d);
    like( $text // '', qr/^cache_ttl_fields_stamp = 300$/m, 'oomd\'s conf' );
    my ($z) = conn_with( odoo_fields_stamp_ttl => 0 );
    is( Lazysite::Odoo::context($z)->config->cache_ttl_fields_stamp, 0, '0 (ask every call) is a value, not "unset"' );
};

subtest 'not whole seconds is refused by name' => sub {
    for my $bad ( '5s', '-1', '1.5', '86401', 'soon' ) {
        my ( $c, $why ) = conn_with( odoo_fields_stamp_ttl => $bad );
        ok( !$c, "'$bad' is refused" );
        like( $why // '', qr/odoo_fields_stamp_ttl must be a whole number of seconds/, '...naming the setting' );
    }
};

done_testing();
