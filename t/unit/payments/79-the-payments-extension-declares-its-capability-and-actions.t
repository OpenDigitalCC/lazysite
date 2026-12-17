#!/usr/bin/perl
# SM1158 S1: THE PAYMENTS EXTENSION, as shipped, declares what core carries from
# its index: the capability manage_payments, three control-API actions gated by
# it (status, secret-set, secret-clear) with no MCP twin, and the refusal kind
# its answers carry. It is a contract extension, born off, with no storage.
# Through the real control API as a subprocess: off, every action answers "this
# extension is off" and runs nothing; on, the holder of manage_payments sets a
# secret, reads the status (1/0, never the value), clears it; an account
# without the capability is refused naming it; setting and clearing are POST-only.
#
# Sabotage: take the capability off an action's gate and the refused-account
# subtest is let in; take the prefix check out of Stripe::key_ok and the
# set refuses nothing (t/unit/payments/78).
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json encode_json);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir repo_root run_child run_cmd link_engine_extensions build_site_index);
use Lazysite::Extensions::Owns     qw(validate_owns);
use Lazysite::Extensions::Hooks    ();
use Lazysite::Extensions::Declared qw(mirror unmirror);
use Lazysite::Manager::Extensions  ();
use Lazysite::ControlApi::Actions  ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
my $root = repo_root();

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

subtest 'the descriptor is sound' => sub {
    my $x = eval { decode_json( scalar run_cmd( $^X, "$root/extensions/payments.pl", '--describe' ) ) };
    ok( ref $x eq 'HASH', '--describe answers JSON' ) or TestHelper::cannot_run('no descriptor');
    is( $x->{id}, 'payments', 'id' );
    ok( $x->{contract}, 'a contract extension: born disabled, executes only while listed' );
    is_deeply( [ validate_owns( $x->{id}, $x->{owns} ) ], [], 'owns validates' );
    is_deeply( [ sort @{ $x->{owns}{config_keys} } ], [ sort map { $_->{key} } @{ $x->{config_schema} } ],
        'config_keys names exactly what config_schema offers' );
    ok( !exists $x->{owns}{storage}, 'no storage: the store holds secrets and money records a site package must not carry' );
    is_deeply( $x->{owns}{capabilities}, ['manage_payments'], 'one capability' );
    is_deeply( [ Lazysite::Extensions::Hooks::validate_hooks( 'payments', $x->{owns}{hooks} ) ], [], 'the hooks validate' );
    my @rows = @{ $x->{owns}{hooks}{api_actions} };
# SM1480 added payments-link (staff make a pay link; it mutates the order's token, so it is POST).
# SM1587 added payments-pay-page-copy (copies the extension's pay page into the site; it writes a page, so it is POST).
# SM1158 S6 added three: the hand-off's run, what the settings offer, and the selection; S7 two reads: the list and the calls.
    is_deeply( [ map { $_->{name} } @rows ],
        [qw(payments-status payments-secret-set payments-handoff-run payments-list payments-calls payments-link payments-pay-page-copy payments-choices payments-postings-set payments-secret-clear)], 'the ten actions' );
    ok( !( grep { exists $_->{mcp} } @rows ), 'none has an MCP twin: setting a credential is an operator act' );
    ok( !( grep { !$_->{cookie_cap} || $_->{gate}[0] ne 'manage_payments' } @rows ), 'each is gated by manage_payments on both doors' );
    for my $k ( map { $_->{key} } @{ $x->{config_schema} } ) {
        my ($f) = grep { $_->{key} eq $k } @{ $x->{config_schema} };
        next unless $f->{validate};
        ok( Lazysite::Payments::Config->can( $f->{validate} =~ /::(validate_\w+)\z/ ) ? 1 : 0, "$k names a validator that exists" )
            if eval { require Lazysite::Payments::Config; 1 };
    }
    my $st = eval { decode_json( scalar run_cmd( $^X, "$root/extensions/payments.pl", '--action', 'status', '--docroot', site_tempdir() ) ) };
    like( $st->{message}, qr/\APayments: mode test, provider stripe, 0 of 4 secrets set/, 'the Status button says where it stands' );
};

# ---- the doors -------------------------------------------------------------
my %TOKEN;
sub users {
    my ( $d, @args ) = @_;
    my $r = run_child( [ $^X, "-I$root/lib", "$root/tools/lazysite-users.pl", '--docroot', $d, @args ], stderr => 'merge' );
    return $r->{out};
}
sub users_api {
    my ( $d, $p ) = @_;
    my $r = run_child( [ $^X, "-I$root/lib", "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ], stdin => encode_json($p), stderr => 'inherit' );
    return eval { decode_json( $r->{out} ) } // {};
}
sub api {
    my ( $d, $who, $action, $body, $query ) = @_;
    my $json = defined $body ? encode_json($body) : undef;
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_X_CSRF_TOKEN LAZYSITE_USERS_TOOL)};
    $ENV{DOCUMENT_ROOT}      = $d;
    $ENV{HTTP_AUTHORIZATION} = 'Basic ' . encode_base64( "$who:$TOKEN{$who}", '' );
    $ENV{QUERY_STRING}       = $query // "action=$action";
    $ENV{REQUEST_METHOD}     = defined $json ? 'POST'       : 'GET';
    $ENV{CONTENT_LENGTH}     = defined $json ? length $json : 0;
    my $r = run_child( [ $^X, "-I$root/lib", "$root/lazysite-manager-api.pl" ], stdin => ( $json // '' ) );
    my ($jb)     = $r->{out} =~ /\r?\n\r?\n(.*)/s;
    my ($status) = $r->{out} =~ /^Status: (\d+)/m;
    my $data = eval { decode_json( $jb // '' ) } // { _raw => $r->{out}, _err => $r->{err} };
    $data->{_status} = $status // 200;
    return $data;
}

my $d = site_tempdir();
link_engine_extensions($d);
make_path("$d/lazysite/auth");
my $ON = "site_name: T\ncontrol_api_enabled: true\nextensions:\n  - extensions/payments.pl\n";
spit( "$d/lazysite/lazysite.conf", $ON );
$Lazysite::Manager::Extensions::DOCROOT = $d;
unmirror();
spit( "$d/lazysite/auth/.secret", 'c' x 64 );
chmod 0600, "$d/lazysite/auth/.secret";
for my $u (qw(op tk)) {
    users( $d, 'add',       $u,     'pw123456789-long-enough' );
    users( $d, 'group-add', $u,     "g-$u" );
    users( $d, 'group-set', "g-$u", 'api', 'on' );
}

# the extension is not yet enabled: it is born off
subtest 'born off: the extension is installed and off, so no action runs' => sub {
    build_site_index($d);
    my $idx = decode_json( do { local $/; open my $f, '<', "$d/lazysite/extensions.index.json" or die $!; <$f> } );
    ok( $idx->{declared}{payments} && $idx->{extensions}{payments}, 'its declaration is indexed, and its hooks (it is on)' );
    is_deeply( $idx->{declared}{payments}{capabilities}, ['manage_payments'], 'with its capability' );
    my $out = users( $d, 'group-set', 'g-op', 'manage_payments', 'on' );
    like( $out, qr/manage_payments/, 'the users tool grants the declared capability by name' );
    $TOKEN{$_} = users_api( $d, { action => 'token', username => $_ } )->{token} // '' for qw(op tk);
    ok( length $TOKEN{op} && length $TOKEN{tk}, 'tokens minted' );
    # off in lazysite.conf while the index still lists it
    spit( "$d/lazysite/lazysite.conf", "site_name: T\ncontrol_api_enabled: true\n" );
    my $off = api( $d, 'op', 'payments-status' );
    ok( !$off->{ok}, 'refused' );
    is( $off->{kind}, 'disabled', 'as disabled' );
    like( $off->{error}, qr/is off/, 'saying so' );
    ok( !-e "$d/lazysite/payments/keys", 'and nothing was written' );
    spit( "$d/lazysite/lazysite.conf", $ON );
};

subtest 'on: the holder sets, reads the state of, and clears a secret' => sub {
    my $KEY = 'sk_test_DoorSetKey0042';
    my $s   = api( $d, 'op', 'payments-status' );
    ok( $s->{ok}, 'status' ) or diag explain $s;
    is( $s->{provider},                 'stripe', 'provider' );
    is( $s->{has_secret}{test}{secret}, 0,        'no secret yet' );

    my $set = api( $d, 'op', 'payments-secret-set', { mode => 'test', kind => 'secret', secret => $KEY } );
    ok( $set->{ok}, 'set' ) or diag explain $set;
    unlike( encode_json($set), qr/\Q$KEY\E/, 'the answer does not carry the key' );
    $s = api( $d, 'op', 'payments-status' );
    is( $s->{has_secret}{test}{secret}, 1, 'the status says 1' );
    unlike( encode_json($s), qr/\Q$KEY\E/, 'and never the key' );

    my $bad = api( $d, 'op', 'payments-secret-set', { mode => 'live', kind => 'secret', secret => $KEY } );
    ok( !$bad->{ok}, 'a test key in the live slot is refused through the door' );
    like( $bad->{error}, qr/live secret key must start sk_live_ or rk_live_/, 'by name' );
    is( api( $d, 'op', 'payments-status' )->{has_secret}{live}{secret}, 0, 'and nothing was set' );

    my $miss = api( $d, 'op', 'payments-secret-set', { mode => 'test', kind => 'secret' } );
    ok( !$miss->{ok}, 'a set with no secret is refused' );

    my $clr = api( $d, 'op', 'payments-secret-clear', { mode => 'test', kind => 'secret' } );
    ok( $clr->{ok}, 'cleared' ) or diag explain $clr;
    is( api( $d, 'op', 'payments-status' )->{has_secret}{test}{secret}, 0, 'the status says 0 again' );
};

subtest 'an account without manage_payments is refused, naming it; set and clear are POST-only' => sub {
    my $r = api( $d, 'tk', 'payments-status' );
    ok( !$r->{ok}, 'refused' );
    like( $r->{error}, qr/manage_payments/, 'naming the capability' );
    $r = api( $d, 'tk', 'payments-secret-set', { mode => 'test', kind => 'secret', secret => 'sk_test_NoCap' } );
    ok( !$r->{ok},                                              'a set is refused too' );
    ok( !-e "$d/lazysite/payments/keys/stripe-test-secret.key", 'and nothing was written' );

    my $get = api( $d, 'op', 'payments-secret-set', undef, 'action=payments-secret-set&mode=test&kind=secret&secret=sk_test_ViaGet' );
    ok( !$get->{ok}, 'a set by GET is refused' );
    ok( !-e "$d/lazysite/payments/keys/stripe-test-secret.key", 'and nothing was written' );
    mirror("$d/lazysite");
    my %mut = Lazysite::ControlApi::Actions::mutating();
    ok( $mut{'payments-secret-set'} && $mut{'payments-secret-clear'}, 'setting and clearing are in the mutating set' );
    ok( !$mut{'payments-status'}, 'the status is a read' );
    unmirror();
};

# SM1158 S7: the operator's reads, through the real control API.
subtest 'the operator reads the attempts and the calls through the door; the holder only, and reads only' => sub {
    require Lazysite::Payments::Record;
    my $lz = "$d/lazysite";
    my ($a) = Lazysite::Payments::Record::new_attempt( $lz, provider => 'stripe', mode => 'test', order_ref => 'SO-DOOR', amount => 1999, currency => 'EUR',
        actor => 'visitor:0123456789abcdef', access_token => 'tok-door-secret' );
    Lazysite::Payments::Record::opened( $lz, $a->{id}, session => 'cs_test_door', url => 'https://checkout.stripe.com/c/pay/d' );
    Lazysite::Payments::Record::record_call( $lz, kind => 'handoff', phase => 'record', attempt => $a->{id}, mode => 'test', outcome => 'done', ms => 4 );
    spit( "$d/lazysite/lazysite.conf", $ON );

    my $l = api( $d, 'op', 'payments-list' );
    ok( $l->{ok}, 'the list answers' ) or diag explain $l;
    is_deeply( [ $l->{counts}{total}, $l->{counts}{state}, $l->{attempts}[0]{order_ref} ], [ 1, { open => 1 }, 'SO-DOOR' ], 'with the attempt' );
    unlike( encode_json($l), qr/tok-door-secret|access_token|visitor:/, 'and no token and no actor' );
    my $q = api( $d, 'op', 'payments-list', undef, 'action=payments-list&state=paid' );
    is_deeply( [ $q->{ok} ? 1 : 0, $q->{matched} ], [ 1, 0 ], 'a filter in the query is read' );
    my $bad = api( $d, 'op', 'payments-list', undef, 'action=payments-list&state=nonsense' );
    is_deeply( [ $bad->{ok}, $bad->{kind}, $bad->{field} ], [ JSON::PP::false(), 'invalid', 'state' ], 'a state that is not one is refused naming it' ) or diag explain $bad;

    my $c = api( $d, 'op', 'payments-calls', undef, 'action=payments-calls&kind=handoff' );
    ok( $c->{ok}, 'the calls answer' ) or diag explain $c;
    is_deeply( [ map { "$_->{kind}:$_->{outcome}" } @{ $c->{calls} } ], ['handoff:done'], 'with the hand-off\'s line' );

    for my $act (qw(payments-list payments-calls)) {
        my $r = api( $d, 'tk', $act );
        ok( !$r->{ok}, "$act: an account without the capability is refused" );
        like( $r->{error}, qr/manage_payments/, 'naming it' );
    }
    mirror("$d/lazysite");
    my %mut = Lazysite::ControlApi::Actions::mutating();
    ok( !$mut{'payments-list'} && !$mut{'payments-calls'}, 'both are reads' );
    unmirror();
};

done_testing();
