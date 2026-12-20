#!/usr/bin/perl
# SM1587: THE PAY PAGE SHIPS WITH THE PAYMENTS EXTENSION, NOT WITH EVERY SITE.
#
# extensions/payments/pages/pay.md is declared in hooks.site_pages; Lazysite::Payments::Pages::pay_path
# answers where it is served, from payments_pay_page (default /pay). Through the real processor:
#
#   * pay_path: /pay with nothing set, the setting when set, nothing when the configuration is faulty
#     or unreadable (T10)
#   * a site with payments off has no pay page; with it on the page answers at /pay, and at a changed
#     path once the setting changes, the old path a 404 (T12)
#   * a site's own page at the pay path wins, and keeps serving after payments is off (T13)
#   * the shipped file carries no `provenance: lazysite-starter` and no `starter_role`, so the starter
#     tools can neither list nor remove it, and starter/pay.md is gone (T14)
#   * the copy action writes the shipped page to the site's own content at the configured path through
#     the manager's page save, does nothing when a page (a .md or a .url) is already there, and refuses
#     a faulty configuration or a path no page can be served at; it is declared mutating, gated by
#     manage_payments and instance-wide
#   * `lazysite check` names a path no page is served at and a page of the site's own that shadows the
#     extension's
#
# T11 (the page's content and rules) is t/unit/payments/103, which renders it through the hook.
#
# Sabotage: make pay_path answer a fixed '/pay' (the changed-path subtest is red); make copy overwrite
# a page that is there (the copy subtest is red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(run_processor repo_root);
use PayTest qw(pay_site);
use Lazysite::Payments::Pages ();
use Lazysite::Manager::Files ();
use Lazysite::Auth::Acl ();
use Lazysite::Payments::Check ();

my $root = repo_root();
$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $c = <$fh>; close $fh; return $c }
sub status_of { my ($o) = @_; my ($s) = $o =~ /Status:\s*(\d+)/; return $s // 200 }
sub page { my ( $s, $path ) = @_; return run_processor( $s->{d}, $path, QUERY_STRING => 'order=S1&access_token=T1' ) // '' }
sub conf_on  { my ($s) = @_; spit( "$s->{lz}/lazysite.conf", "site_name: Shop\nsite_url: https://shop.example.test\ncontrol_api_enabled: true\nextensions:\n  - extensions/payments.pl\n" ) }
sub conf_off { my ($s) = @_; spit( "$s->{lz}/lazysite.conf", "site_name: Shop\nsite_url: https://shop.example.test\ncontrol_api_enabled: true\n" ) }

# The control API runs the handler in the manager process, whose page-save modules hold this request's
# docroot and lock directory; a test sets the same two for the one call.
sub copy_for {
    my ($s) = @_;
    no warnings 'once';
    local $Lazysite::Auth::Acl::DOCROOT      = $s->{d};
    local $Lazysite::Manager::Files::LOCK_DIR = "$s->{d}/lazysite/locks";
    return Lazysite::Payments::Pages::copy( {}, { docroot => $s->{d}, user => 'staff' } );
}

subtest 'T10 pay_path answers the setting, /pay by default, and nothing for a faulty configuration' => sub {
    my $s = pay_site();
    is( Lazysite::Payments::Pages::pay_path( { lazysite_dir => $s->{lz} } ), '/pay', 'nothing set: /pay' );
    my $t = pay_site( payments_pay_page => '/shop/pay' );
    is( Lazysite::Payments::Pages::pay_path( { lazysite_dir => $t->{lz} } ), '/shop/pay', 'a setting: the setting' );
    spit( "$t->{lz}/payments.conf", "payments_mode: sideways\n" );
    is( Lazysite::Payments::Pages::pay_path( { lazysite_dir => $t->{lz} } ), undef, 'a faulty configuration: no page' );
    unlink "$t->{lz}/payments.conf";
    is( Lazysite::Payments::Pages::pay_path( { lazysite_dir => $t->{lz} } ), '/pay', 'no file at all: the default' );
    is( Lazysite::Payments::Pages::pay_path(), undef, 'no context: nothing' );
    is( Lazysite::Payments::Pages::pay_path( {} ), undef, 'no site: nothing' );
    ok( Lazysite::Payments::Pages::servable($_), "$_ can be served" ) for qw(/pay /shop/pay /a-b_c);
    ok( !Lazysite::Payments::Pages::servable($_), "$_ cannot" ) for ( '/', '/a.b', '/pay/', '/a//b', 'pay', '/Pay me', '/login/../x' );
};

subtest 'T12 off: no pay page; on: /pay; a changed setting: the changed path' => sub {
    my $s = pay_site();
    conf_off($s);
    my $out = page( $s, '/pay' );
    is( status_of($out), 404, 'payments off: /pay is a 404' );
    unlike( $out, qr/data-ls-pay-link/, '...and shows no pay form' );
    conf_on($s);
    $out = page( $s, '/pay' );
    is( status_of($out), 200, 'payments on: /pay answers' );
    like( $out, qr/data-ls-pay-link/, '...with the pay form' );
    ok( !-e "$s->{d}/pay.md", 'and no pay.md is written into the site' );

    spit( "$s->{lz}/payments.conf", slurp("$s->{lz}/payments.conf") . "payments_pay_page: /shop/pay\n" );
    $out = page( $s, '/shop/pay' );
    is( status_of($out), 200, 'the setting changed: the new path answers' );
    like( $out, qr/data-ls-pay-link/, '...with the pay form' );
    is( status_of( page( $s, '/pay' ) ), 404, 'and the old path is a 404' );
};

subtest 'T13 a site\'s own page at the pay path wins, and is served after payments is off' => sub {
    my $s = pay_site();
    spit( "$s->{d}/pay.md", "---\ntitle: Our pay page\nauth: none\nsearch: false\n---\n\nSITE-OWN-PAY-PAGE\n" );
    my $out = page( $s, '/pay' );
    like( $out, qr/SITE-OWN-PAY-PAGE/, 'payments on: the site\'s page' );
    unlike( $out, qr/data-ls-pay-link/, '...and not the extension\'s' );
    conf_off($s);
    like( page( $s, '/pay' ), qr/SITE-OWN-PAY-PAGE/, 'payments off: the site\'s own page still serves' );
};

subtest 'T14 the shipped page is no starter page' => sub {
    ok( !-e "$root/starter/pay.md", 'starter/pay.md is gone' );
    my $src = slurp("$root/extensions/payments/pages/pay.md");
    ok( length $src, 'extensions/payments/pages/pay.md is there' );
    my ($fm) = $src =~ /\A---\n(.*?)\n---\n/s;
    ok( defined $fm, 'with front matter' );
    unlike( $fm // '', qr/provenance|starter_role|lazysite-starter/, 'with no starter stamp: the starter tools cannot list or remove it' );
    like( $fm // '', qr/^auth:\s*none\s*$/m, 'and it is public by its own front matter' );
    my $mf = slurp("$root/dist/config/classification.json");
    like( $mf, qr{extensions/\(\[a-z\]\[a-z0-9-\]\*/\(\?:assets\|templates\|manager\|pages\)}, 'the build classifies a payload page' );
};

subtest 'the copy action writes the page to the site, once' => sub {
    my $s   = pay_site();
        my $r   = copy_for($s);
    ok( $r->{ok} && $r->{copied}, 'copied' ) or diag explain $r;
    is( $r->{path}, '/pay.md', 'to pay.md' );
    is( slurp("$s->{d}/pay.md"), slurp("$root/extensions/payments/pages/pay.md"), 'the shipped bytes' );
    like( page( $s, '/pay' ), qr/data-ls-pay-link/, 'and the copy is served (it is the site\'s page now)' );

    spit( "$s->{d}/pay.md", "---\ntitle: Edited\n---\n\nEDITED-COPY\n" );
    $r = copy_for($s);
    ok( $r->{ok} && !$r->{copied}, 'a page already there: nothing is done' ) or diag explain $r;
    is( slurp("$s->{d}/pay.md"), "---\ntitle: Edited\n---\n\nEDITED-COPY\n", '...and it is untouched' );

    my $u = pay_site();
    spit( "$u->{d}/pay.url", "https://example.invalid/elsewhere\n" );
    $r = copy_for($u);
    ok( $r->{ok} && !$r->{copied}, 'a .url page already there: nothing is done' ) or diag explain $r;
    ok( !-e "$u->{d}/pay.md", '...and no pay.md is written' );

    my $f = pay_site( payments_pay_page => '/shop/pay' );
    $r = copy_for($f);
    ok( $r->{ok} && $r->{copied}, 'a folder in the path: copied' ) or diag explain $r;
    ok( -f "$f->{d}/shop/pay.md", '...to shop/pay.md, the folder made' );
};

subtest 'the copy action refuses what it cannot do' => sub {
    my $bad = pay_site( payments_pay_page => '/a.b' );
    my $r = copy_for($bad);
    ok( !$r->{ok}, 'a path no page is served at: refused' );
    like( $r->{error} // '', qr/not a path a page can be served at/, '...naming why' );
    ok( !-e "$bad->{d}/a.b.md", '...and nothing written' );
    my $f = pay_site();
    spit( "$f->{lz}/payments.conf", "payments_mode: sideways\n" );
    $r = copy_for($f);
    ok( !$r->{ok}, 'a faulty configuration: refused' );
    is( $r->{kind}, 'payments-config', '...as the extension\'s own kind' );
};

subtest 'the action is declared, gated and mutating' => sub {
    my $x = eval { decode_json( scalar TestHelper::run_cmd( $^X, "$root/extensions/payments.pl", '--describe' ) ) };
    ok( ref $x eq 'HASH', '--describe answers JSON' ) or return;
    my $h = $x->{owns}{hooks};
    my ($a) = grep { $_->{name} eq 'payments-pay-page-copy' } @{ $h->{api_actions} };
    ok( $a, 'declared' ) or return;
    is_deeply( $a->{gate}, ['manage_payments'], 'gated by manage_payments' );
    ok( $a->{mutates} && $a->{instance_wide}, 'mutating and instance-wide' );
    is( $a->{cookie_cap}, 'manage_payments', 'and the browser door asks the same capability' );
    is( $a->{handler}, 'Lazysite::Payments::Pages::copy', 'its handler' );
    is_deeply( $h->{site_pages}, [ { page => 'pay.md', path => 'Lazysite::Payments::Pages::pay_path', depends => ['payments.conf'] } ], 'the page is declared as a site page' );
};

subtest '`lazysite check` names an unservable path and a page that shadows the extension\'s' => sub {
    my $s  = pay_site();
    my $rs = Lazysite::Payments::Check::run( $s->{d}, $s->{lz} );
    ok( !( grep { $_->{text} =~ /pay page/ } @$rs ), 'a healthy site: no line about the page' ) or diag explain $rs;
    spit( "$s->{d}/pay.md", "---\ntitle: Ours\n---\n\nOURS\n" );
    $rs = Lazysite::Payments::Check::run( $s->{d}, $s->{lz} );
    my ($i) = grep { $_->{text} =~ /site's own page at \/pay/ } @$rs;
    ok( $i && $i->{level} eq 'INFO', 'a page of the site\'s own: INFO' ) or diag explain $rs;
    my $b = pay_site( payments_pay_page => '/a.b' );
    $rs = Lazysite::Payments::Check::run( $b->{d}, $b->{lz} );
    my ($w) = grep { $_->{text} =~ /not a path the extension's pay page can be served at/ } @$rs;
    ok( $w && $w->{level} eq 'WARN', 'an unservable path: WARN' ) or diag explain $rs;
};

done_testing;
