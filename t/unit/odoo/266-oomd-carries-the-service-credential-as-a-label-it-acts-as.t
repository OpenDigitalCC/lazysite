#!/usr/bin/perl
# SM1538 (rulings 351, 352): THE DAEMON'S CONFIG NAMES THE SERVICE CREDENTIAL.
#
# With odoo_daemon on, an operation that acts for a person is answered by oomd, which
# takes its service credential from `act_as = LABEL`, a label of its own `credentials`.
# So the generated oomd.conf gains `service:<login>:<key file path>` among its
# credentials and `act_as = service`, with the label `service` unless that name is
# already taken in the generated config. Labels and paths only: no key is ever in it.
# A running daemon takes the change as it takes any other config change - the config
# save and a key set both rewrite the conf and SIGHUP the service (Daemon::refresh),
# which oomd answers by reloading its config, credentials included.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use OdooTest qw(oom_or_skip shop_ready write_conf);

BEGIN { oom_or_skip() }
use Lazysite::Odoo         ();
use Lazysite::Odoo::Daemon ();

my ( $d, undef ) = shop_ready();
my $tmp    = site_tempdir();
my $SECRET = 'SENTINEL-oomd-service-credential-9876543210';
my $keyf   = "$tmp/service-credential";
{
    open my $fh, '>', $keyf or die $!;
    print {$fh} "$SECRET\n";
    close $fh;
    chmod 0600, $keyf;
}
my %base = ( odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection', odoo_daemon => 'on' );
sub render {
    my (%extra) = @_;
    write_conf( $d, %base, %extra );
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $d;
    my ( $text, $why ) = Lazysite::Odoo::Daemon::render_conf($d);
    return ( $text // '', $why );
}

subtest 'neither set: no act_as, and the credentials as they were' => sub {
    my ($t) = render();
    unlike( $t, qr/^act_as\b/m, 'no act_as line' );
    unlike( $t, qr/\bservice:/, 'no service credential' );
    like( $t, qr/^credentials = conn:/m, 'the connection\'s own label is there as before' );
};

subtest 'both set: a credential labelled service, and act_as naming it' => sub {
    my ($t) = render( odoo_service_login => 'shop-service', odoo_service_key_file => $keyf );
    my ($cred) = $t =~ /^credentials = (.*)$/m;
    ok( defined $cred, 'a credentials line' ) or diag $t;
    like( $cred // '', qr/(?:^|, )service:shop-service:\Q$keyf\E(?:,|$)/, 'service:<login>:<key file path> among them' );
    like( $cred // '', qr/^conn:/,                          'the connection\'s label is still first' );
    like( $t, qr/^act_as = service$/m, 'act_as names it' );
    unlike( $t, qr/\Q$SECRET\E/, 'the key itself is nowhere in the config' );
    is( ( () = $t =~ /^act_as\b/mg ), 1, 'one act_as' );
};

subtest 'a key file OOM may not read is not named (oomd would refuse the whole config)' => sub {
    my $bad = "$tmp/loose-credential";
    open my $fh, '>', $bad or die $!;
    print {$fh} "$SECRET\n";
    close $fh;
    chmod 0644, $bad;
    my ($t) = render( odoo_service_login => 'shop-service', odoo_service_key_file => $bad );
    unlike( $t, qr/^act_as\b/m,    'no act_as' );
    unlike( $t, qr/\bservice:/,    'and no credential for it' );
    like( $t, qr/^credentials = conn:/m, 'the others are untouched' );
};

subtest 'only one set, or the same login: no config is written at all' => sub {
    my ( $t, $why ) = render( odoo_service_login => 'shop-service' );
    is( $t, '', 'a half-set pair has no oomd config' );
    like( $why, qr/odoo_service_key_file is required/, 'and says which' );
    ( $t, $why ) = render( odoo_service_login => 'site-connection', odoo_service_key_file => $keyf );
    is( $t, '', 'the same login has none' );
    like( $why, qr/must differ from odoo_login/, 'and says so' );
};

subtest 'a key file under the docroot is left out of the oomd config' => sub {
    my $in = "$d/served-credential";
    open my $fh, '>', $in or die $!;
    print {$fh} "$SECRET\n";
    close $fh;
    chmod 0600, $in;
    write_conf( $d, %base, odoo_service_login => 'shop-service', odoo_service_key_file => $in );
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $d;
    my ( $t, $why ) = Lazysite::Odoo::Daemon::render_conf($d);
    is( $t, undef, 'no config at all: the connection refuses it at load' );
    like( $why, qr/under the docroot/, 'saying why' );
    like( Lazysite::Odoo::service_key_problem($in), qr/under the docroot/, 'and the file is not usable as a key' );
};

subtest 'the label is service unless that name is taken' => sub {
    is( Lazysite::Odoo::Daemon::service_label(),                      'service',  'nothing taken' );
    is( Lazysite::Odoo::Daemon::service_label(qw(conn grant-ab12)),   'service',  'others taken' );
    is( Lazysite::Odoo::Daemon::service_label(qw(conn service)),      'service2', 'service taken' );
    is( Lazysite::Odoo::Daemon::service_label(qw(service service2)),  'service3', 'and service2' );
};

subtest 'written to the oomd conf 0600 and rewritten when the settings change' => sub {
    write_conf( $d, %base, odoo_service_login => 'shop-service', odoo_service_key_file => $keyf );
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $d;
    my $w = Lazysite::Odoo::Daemon::write_conf($d);
    ok( $w->{ok} && $w->{changed}, 'written' ) or diag explain $w;
    is( sprintf( '%04o', ( stat $w->{path} )[2] & 07777 ), '0600', 'owner-only' );
    my $text = do { open my $fh, '<', $w->{path} or die $!; local $/; <$fh> };
    like( $text, qr/^act_as = service$/m, 'on disk' );
    write_conf( $d, %base );
    $w = Lazysite::Odoo::Daemon::write_conf($d);
    ok( $w->{changed}, 'cleared: the conf changes' );
    $text = do { open my $fh, '<', $w->{path} or die $!; local $/; <$fh> };
    unlike( $text, qr/^act_as\b|\bservice:/m, 'and holds no service credential' );
};

done_testing();
