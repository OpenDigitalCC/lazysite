#!/usr/bin/perl
# SM1538 (rulings 351, 352; 0.17.11): THE ODOO CONNECTION CARRIES A SERVICE
# CREDENTIAL, FOR THE OPERATIONS THAT ACT FOR A PERSON.
#
# OOM refuses an operation that declares `acts_for` (every shop.* operation, reads
# included, pay.payable, pay.record) as `refused/no-service-credential` unless the config names an
# `act_as_conf`. The extension had no setting for one. `odoo_service_login` and
# `odoo_service_key_file` are it, one pair for the site's connection:
#
#   * both set is on, neither is off (what it was), one alone is refused at load,
#     naming the one that is missing;
#   * the login must differ from odoo_login (OOM refuses every acts-for call as
#     no-person otherwise), refused at load naming both keys;
#   * on, lazysite writes an owner-only ops config in the site's private Odoo state
#     (url, db, the service login, the PATH of its key file) and hands OOM its path as
#     `act_as_conf`, in the connection's context and a person's session context alike;
#   * no key is in that file, a log line, a refusal, or `lazysite check`.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use OdooTest qw(oom_or_skip shop_ready write_conf quiet);

BEGIN { oom_or_skip() }
use Lazysite::Odoo        ();
use Lazysite::Odoo::Check ();
use Odoo::Ops::Config     ();

my ( $d, undef ) = shop_ready();
ok( ( Lazysite::Odoo::oom_check() )[0], 'OOM is here' );    # loads Config and Context
my $tmp    = site_tempdir();
my $SECRET = 'SENTINEL-service-credential-value-0123456789';
my $keyf   = "$tmp/service-credential";
{
    open my $fh, '>', $keyf or die $!;
    print {$fh} "$SECRET\n";
    close $fh;
    chmod 0600, $keyf;
}
my %base = ( odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection' );
my %both = ( odoo_service_login => 'shop-service', odoo_service_key_file => $keyf );

sub conn_with {
    my (%extra) = @_;
    write_conf( $d, %base, %extra );
    return Lazysite::Odoo::connection();
}
sub slurp { open my $fh, '<', $_[0] or return undef; local $/; return scalar <$fh> }
sub lines { my ( $d2, $lz2 ) = @_; no warnings 'once'; local $Lazysite::Odoo::DOCROOT = $d2; return @{ Lazysite::Odoo::Check::run( $d2, $lz2 ) } }
sub svc   { return grep { $_->{text} =~ /service credential|odoo_service_login|odoo_service_key_file|service user/ } lines(@_) }

subtest 'neither set is off, and nothing is written' => sub {
    my ($c) = conn_with();
    ok( $c, 'a connection' );
    ok( !exists $c->{service}, 'with no service credential' );
    ok( !defined Lazysite::Odoo::service_conf($c), 'no act_as_conf to give OOM' );
    ok( !-e Lazysite::Odoo::service_conf_path(), 'and no file' );
    ok( !defined Lazysite::Odoo::context($c)->config->act_as_conf, 'the context names none' );
    ($c) = conn_with( odoo_service_login => '', odoo_service_key_file => '' );
    ok( $c && !exists $c->{service}, 'blank values are the same as neither' );
};

subtest 'one alone is refused at load, naming the one that is missing' => sub {
    my ( $c, $why ) = conn_with( odoo_service_login => 'shop-service' );
    ok( !$c, 'a login without a key file: refused' );
    like( $why, qr/odoo_service_key_file is required/, 'naming the key file' );
    ( $c, $why ) = conn_with( odoo_service_key_file => $keyf );
    ok( !$c, 'a key file without a login: refused' );
    like( $why, qr/odoo_service_login is required/, 'naming the login' );
    unlike( $why, qr/\Q$SECRET\E/, 'no key in the refusal' );
};

subtest 'the service login must differ from odoo_login, and both keys are named' => sub {
    my ( $c, $why ) = conn_with( odoo_service_login => 'site-connection', odoo_service_key_file => $keyf );
    ok( !$c, 'the same login: refused' );
    like( $why, qr/odoo_service_login must differ from odoo_login/, 'naming both keys' );
};

subtest 'the values are checked at load' => sub {
    my ( $c, $why ) = conn_with( odoo_service_login => 'shop-service', odoo_service_key_file => 'relative.key' );
    ok( !$c, 'a relative path: refused' );
    like( $why, qr/odoo_service_key_file must be .*full path/, 'by name' );
    ( $c, $why ) = conn_with( odoo_service_login => 'a:b', odoo_service_key_file => $keyf );
    ok( !$c, 'a login with a colon (it is a field of oomd\'s credentials line): refused' );
    like( $why, qr/odoo_service_login must be one line/, 'by name' );
};

subtest 'both set: an owner-only ops config in the private state, naming the key file by path' => sub {
    my ($c) = conn_with(%both);
    is_deeply( $c->{service}, { login => 'shop-service', key_file => $keyf }, 'the connection carries them' );
    my $path = Lazysite::Odoo::service_conf($c);
    is( $path, Lazysite::Odoo::store_dir() . '/service.conf', 'in the site\'s Odoo state' );
    like( $path, qr{/lazysite/odoo/service\.conf\z}, 'under lazysite/odoo, which is private state' );
    is( sprintf( '%04o', ( stat $path )[2] & 07777 ), '0600', 'mode 0600' );
    my $text = slurp($path);
    like( $text, qr/^url = https:\/\/odoo\.example$/m, 'the connection\'s url' );
    like( $text, qr/^db = shopdb$/m,                   'the same db' );
    like( $text, qr/^login = shop-service$/m,          'the service login' );
    like( $text, qr/^api_key_file = \Q$keyf\E$/m,      'the service key file\'s path' );
    unlike( $text, qr/\Q$SECRET\E/, 'the key itself is nowhere in it' );
    my $loaded = eval { Odoo::Ops::Config->load($path) };
    ok( $loaded, 'OOM loads it as an ops config' ) or diag $@;
    is( $loaded->get('login'), 'shop-service', 'as the service login' );
};

subtest 'OOM is handed it as act_as_conf, as the connection and as a person' => sub {
    my ($c) = conn_with(%both);
    my $want = Lazysite::Odoo::service_conf_path();
    is( Lazysite::Odoo::context($c)->config->act_as_conf, $want, 'the connection user\'s context' );
    is( Lazysite::Odoo::context( $c, session => 'abcdefgh12345678' )->config->act_as_conf, $want,
        'a person\'s session context' );
    my ($off) = conn_with();
    ok( !defined Lazysite::Odoo::context($off)->config->act_as_conf, 'cleared: none again' );
    ok( !-e $want, 'and the file is gone' );
};

subtest 'OOM itself finds the service credential in a call with the settings on, and refuses one without them' => sub {
    require Odoo::Ops::Acting;
    my ($off) = conn_with();
    my $e = do { local $@; eval { Odoo::Ops::Acting->require_service( Lazysite::Odoo::context($off), 'shop.line' ); 1 } ? undef : $@ };
    is( ref $e && $e->code, 'no-service-credential', 'off: an acts-for operation is refused before anything is sent' );
    is( ref $e && $e->kind, 'refused', 'as a refusal' );

    my ($c) = conn_with(%both);
    for my $ctx ( Lazysite::Odoo::context($c), Lazysite::Odoo::context( $c, session => 'abcdefgh12345678' ) ) {
        my $src = eval { Odoo::Ops::Acting->require_service( $ctx, 'shop.line' ) };
        ok( $src, 'on: OOM finds a service credential' ) or diag $@;
        is( $src && $src->{kind}, 'act_as_conf', 'by act_as_conf' );
        is( $src && $src->{via},  'shop-service', 'signing in as the service login' );
    }
};

subtest 'a key file under the docroot is refused, by every route' => sub {
    my $in = "$d/served-credential";
    open my $fh, '>', $in or die $!;
    print {$fh} "$SECRET\n";
    close $fh;
    chmod 0600, $in;
    my $link = "$tmp/link-to-served";
    symlink $in, $link or die $!;
    for my $p ( $in, $link, "$d/not-yet-there" ) {
        my ( $c, $why ) = conn_with( odoo_service_login => 'shop-service', odoo_service_key_file => $p );
        ok( !$c, "load refuses $p" );
        like( $why, qr/odoo_service_key_file '\Q$p\E' is under the docroot '[^']+'/, 'naming the key setting and the docroot' );
        unlike( $why, qr/\Q$SECRET\E/, 'never the content' );
    }
    conn_with( odoo_service_login => 'shop-service', odoo_service_key_file => $in );
    my @l = svc( $d, "$d/lazysite" );
    ok( ( grep { $_->{level} eq 'FAIL' && $_->{text} =~ /under the docroot/ } @l ), 'check says FAIL' ) or diag explain \@l;
    like( Lazysite::Odoo::service_key_problem($in), qr/under the docroot/, 'and it is not a usable key file' );
    my ($ok) = conn_with(%both);
    ok( $ok, 'a key outside the docroot still loads' );
};

subtest 'inside the lazysite directory is allowed, and a symlink out of it is not' => sub {
    require File::Path;
    my $kd = "$d/lazysite/odoo/keys";
    File::Path::make_path($kd);
    my $in = "$kd/service.key";
    open my $fh, '>', $in or die $!;
    print {$fh} "$SECRET\n";
    close $fh;
    chmod 0600, $in;
    my ($c) = conn_with( odoo_service_login => 'shop-service', odoo_service_key_file => $in );
    ok( $c, 'a key in lazysite/odoo/keys loads' );
    is( Lazysite::Odoo::service_key_problem($in), '', 'and is usable' );
    my $else = "$d/elsewhere-credential";
    open $fh, '>', $else or die $!;
    print {$fh} "$SECRET\n";
    close $fh;
    chmod 0600, $else;
    my ( $bad, $why ) = conn_with( odoo_service_login => 'shop-service', odoo_service_key_file => $else );
    ok( !$bad, 'a key elsewhere in the docroot is refused' );
    like( $why, qr/under the docroot/, 'by name' );
    my $link = "$kd/link-out";
    symlink $else, $link or die $!;
    ( $bad, $why ) = conn_with( odoo_service_login => 'shop-service', odoo_service_key_file => $link );
    ok( !$bad, 'a symlink from inside lazysite/ to elsewhere in the docroot is refused' );
    like( $why, qr/under the docroot/, 'by name' );
};

subtest 'rewritten when the settings change' => sub {
    my ($c) = conn_with(%both);
    my $path = Lazysite::Odoo::service_conf($c);
    like( slurp($path), qr/^login = shop-service$/m, 'first login' );
    ($c) = conn_with( %both, odoo_service_login => 'other-service' );
    Lazysite::Odoo::service_conf($c);
    like( slurp($path), qr/^login = other-service$/m, 'the new login' );
    unlike( slurp($path), qr/shop-service/, 'and not the old' );
};

subtest 'a key file OOM may not use is not handed over, and says why without the key' => sub {
    my $bad = "$tmp/loose-credential";
    open my $fh, '>', $bad or die $!;
    print {$fh} "$SECRET\n";
    close $fh;
    chmod 0644, $bad;
    my ($c) = conn_with( %both, odoo_service_key_file => $bad );
    ok( $c, 'the connection loads (the mode is OOM\'s to refuse at use, and check\'s to report)' );
    my ( $log, $got ) = quiet( sub { Lazysite::Odoo::service_conf($c) } );
    ok( !defined $got, 'no act_as_conf' );
    like( $log, qr/service credential is not used/, 'logged' );
    like( $log, qr/is mode 0644; it must deny group and other/, 'with the mode' );
    unlike( $log, qr/\Q$SECRET\E/, 'and no key in the log' );
    like( Lazysite::Odoo::service_key_problem("$tmp/nowhere"), qr/is not there/, 'a missing file is said' );
    like( Lazysite::Odoo::service_key_problem($tmp), qr/is not a file/, 'a directory is said' );
};

subtest 'lazysite check reports it, and never signs in or shows a key' => sub {
    my $lz = "$d/lazysite";

    conn_with();
    is( scalar( svc( $d, $lz ) ), 0, 'off: check says nothing of it' );

    conn_with(%both);
    my @l = svc( $d, $lz );
    is( scalar( grep { $_->{level} eq 'OK' } @l ), 3, 'on: three findings, all OK (both set, a different login, a key file only its owner reads)' )
        or diag explain \@l;
    is( scalar( grep { $_->{level} eq 'FAIL' } @l ), 0, 'and none fails' );

    conn_with( odoo_service_login => 'shop-service' );
    @l = svc( $d, $lz );
    is( $l[0]{level}, 'FAIL', 'one alone fails' );
    like( $l[0]{text}, qr/odoo_service_key_file is missing/, 'naming the missing one' );

    conn_with( odoo_service_login => 'site-connection', odoo_service_key_file => $keyf );
    @l = svc( $d, $lz );
    ok( ( grep { $_->{level} eq 'FAIL' && $_->{text} =~ /same login as odoo_login/ } @l ), 'the same login fails' );

    my $loose = "$tmp/loose-credential";
    conn_with( odoo_service_login => 'shop-service', odoo_service_key_file => $loose );
    @l = svc( $d, $lz );
    ok( ( grep { $_->{level} eq 'FAIL' && $_->{text} =~ /mode 0644/ } @l ), 'a key file other users can read fails, with its mode' );
    unlike( join( "\n", map { "$_->{text} " . ( $_->{fix} // "" ) } @l ), qr/\Q$SECRET\E/, 'no key in any finding' );
};

done_testing();
