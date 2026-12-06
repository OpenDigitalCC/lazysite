#!/usr/bin/perl
# SM1546 (BOOM Lab, 4 December 2026): AN ODOO BINDING CARRIES A REQUEST SECRET TO
# perform(), AND RETURNS A SECRET VALUE ONLY TO THE REQUESTER.
#
# Rulings (release manager, 6 December 2026):
#   1. A binding's `secrets:` names request fields. Their values go only to the
#      perform() of an operation whose secret_names declares them, never to the
#      plan, the journal, a log, the answer or a stored submission. A binding that
#      names a secret its operation does not declare is refused when it is saved.
#   2. Each call that carries a secret counts against the sign-in limiter's IP key
#      (5 in 5 minutes).
#   3. Each such call writes an odoo-call audit row naming the binding, the
#      operation and the outcome, with no secret value.
#   5. A value the operation marks secret in `returned` (shop.guest_basket's
#      access_token) goes back only in the answer to the immediate apply's own
#      request, and is never written to disk.
#
# Every "never" is measured the same way: the value is sent through a real call,
# then EVERY file under the test's temp tree, the captured log and the answer are
# searched for it. The search is shown to find a value that is there (the token in
# the answer it was meant for) so a clean result is not a search that sees nothing.
#
# On OOM's fake Odoo and the test packs t/lib/LazysiteTest/OdooSecret; nothing
# contacts a network. OOM 0.60's handling of a custom change's `secret` is stood in
# for on the 0.44 snapshot by t/lib/OdooSecretRunner.pm.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json);
use File::Find ();
use DB_File;
use Fcntl qw(O_RDWR);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(setup_minimal_site);
use OdooTest   qw(oom_or_skip shop_ready bind quiet odoo_site);

BEGIN { oom_or_skip() }
use OdooSecretRunner ();
use Lazysite::Odoo   ();
use Lazysite::Handlers ();
use LazysiteTest::OdooSecret::Password ();
use LazysiteTest::OdooSecret::Guest    ();

OdooSecretRunner::install();

my ( $d, $fake ) = shop_ready( conf => { odoo_packs => 'LazysiteTest::OdooSecret' } );
setup_minimal_site($d);
odoo_site( $d, odoo_packs => 'LazysiteTest::OdooSecret' );
{
    open my $fh, '>', "$d/lazysite/lazysite.conf" or die $!;
    print {$fh} "site_name: T\nextensions:\n  - extensions/odoo.pl\n  - extensions/login-rate-limit.pl\ntrusted_proxies: 127.0.0.1\n";
    close $fh;
}
my ($tree) = $d =~ m{\A(.*)/site/public_html\z};
die "no temp tree for $d\n" unless defined $tree;

my $PW    = 'Correct-Horse-Battery-Staple-9';
my $TOKEN = 'tok_9f2c1d7a5b3e48c0a6d1';
$LazysiteTest::OdooSecret::Guest::TOKEN = $TOKEN;

sub slurp { open my $fh, '<:raw', $_[0] or return ''; local $/; return scalar <$fh> }

# every file under the temp tree that holds $value
sub files_holding {
    my ($value) = @_;
    my @hit;
    File::Find::find( { no_chdir => 1, wanted => sub {
                push @hit, $File::Find::name if -f $_ && index( slurp($_), $value ) >= 0;
    } }, $tree );
    return \@hit;
}

sub save {
    my (%h) = @_;
    no warnings 'once';
    local $Lazysite::Handlers::DOCROOT = $d;
    return Lazysite::Handlers::action_handler_save( { type => 'odoo', %h }, unconstrained => 1 );
}

sub run_call {
    my ( $id, $input, %ctx ) = @_;
    my ($b) = Lazysite::Odoo::find_binding($id);
    die "no binding $id\n" unless $b;
    my ( $log, $r ) = quiet( sub { Lazysite::Odoo::call( $b, $input, mode => 'public', strict => 1, %ctx ) } );
    return ( $r, $log );
}

sub audit_rows {
    my ($binding) = @_;
    return grep { /\| odoo-call \|/ && /\Q$binding\E -> / } split /\n/, slurp("$d/lazysite/logs/audit.log");
}

sub call_records {
    my ($binding) = @_;
    open my $fh, '<', Lazysite::Odoo::calls_file() or return ();
    my @r = grep { ( $_->{binding} // '' ) eq $binding } map { JSON::PP::decode_json($_) } <$fh>;
    close $fh;
    return @r;
}

# --- a binding that names a secret its operation does not declare is refused at save

subtest 'save: a secret the operation does not declare is refused, by name' => sub {
    my $r = save( id => 'badpin', name => 'badpin', operation => 'shopsec.password', modes => 'public',
        params => 'token=token', secrets => 'pin' );
    ok( !$r->{ok}, 'refused' ) or diag explain $r;
    like( $r->{error} // '', qr/\bpin\b/, 'the message names the secret' );
    like( $r->{error} // '', qr/password/, 'and says what the operation does declare' );

    $r = save( id => 'badop', name => 'badop', operation => 'shopsec.guest', modes => 'public',
        apply => 'immediate', params => 'name=name', secrets => 'password' );
    ok( !$r->{ok}, 'a secret on an operation that is not applied at once is refused' ) or diag explain $r;
    like( $r->{error} // '', qr/\bpassword\b/, 'naming it' );

    $r = save( id => 'clash', name => 'clash', operation => 'shopsec.password', modes => 'public',
        params => 'token=token,password=token', secrets => 'password' );
    ok( !$r->{ok}, 'a field that is both a parameter source and a secret is refused' ) or diag explain $r;

    $r = save( id => 'timer', name => 'timer', operation => 'shopsec.password', modes => 'scheduled',
        params => 'token=token', secrets => 'password' );
    ok( !$r->{ok}, 'a scheduled run carries no request, so it cannot carry a secret' ) or diag explain $r;

    $r = save( id => 'setpw', name => 'setpw', operation => 'shopsec.password', modes => 'public',
        params => 'token=token', secrets => 'password' );
    ok( $r->{ok}, 'the binding that names what the operation declares is saved' ) or diag explain $r;
    my ($stored) = Lazysite::Odoo::find_binding('badpin');
    ok( !$stored, 'and the refused one was not stored' );
};

# --- the secret reaches perform, and nowhere else ------------------------------------

subtest 'the secret reaches perform() and is in no file, log or answer' => sub {
    @LazysiteTest::OdooSecret::Password::SEEN = ();
    my ( $r, $log ) = run_call( 'setpw', { token => 'mailed-link-token', password => $PW }, ip => '198.51.100.1' );
    ok( $r->{ok} && $r->{applied}, 'applied at once' ) or diag explain $r;
    is( scalar @LazysiteTest::OdooSecret::Password::SEEN, 1, 'perform ran once' );
    is( $LazysiteTest::OdooSecret::Password::SEEN[0]{password}, $PW, 'and was given the secret' );
    is( $LazysiteTest::OdooSecret::Password::SEEN[0]{token}, 'mailed-link-token', 'with the plain parameter beside it' );
    is( $r->{report}{verified}, 1, 'the operation\'s own answer is the requester\'s' );
    unlike( encode_json($r), qr/\Q$PW\E/, 'the answer does not carry it' );
    unlike( $log, qr/\Q$PW\E/, 'no log line carries it' );
    is_deeply( files_holding($PW), [], 'no file under the temp tree holds it (plan, journal, call record, audit, store)' );
    ok( scalar @{ files_holding('shopsec.password') }, 'the search sees what is there (the binding\'s own operation name)' );

    # a fault whose own text repeats the secret
    @LazysiteTest::OdooSecret::Password::SEEN = ();
    my ( $f, $flog ) = run_call( 'setpw', { token => 'leak', password => $PW }, ip => '198.51.100.1' );
    ok( !$f->{ok}, 'a refusal from the operation' ) or diag explain $f;
    is( $LazysiteTest::OdooSecret::Password::SEEN[0]{password}, $PW, 'it did get the secret' );
    unlike( $flog, qr/\Q$PW\E/, 'the log of the fault does not repeat it' );
    unlike( encode_json($f), qr/\Q$PW\E/, 'nor does the answer' );
    is_deeply( files_holding($PW), [], 'and still no file holds it' );
};

subtest 'an agent\'s call (control API, MCP) is not a door for a secret' => sub {
    @LazysiteTest::OdooSecret::Password::SEEN = ();
    my $r = Lazysite::Odoo::action_odoo_run( 'setpw', { token => 't', password => $PW }, user => 'sam', groups => ['staff'] );
    ok( !$r->{ok}, 'refused' ) or diag explain $r;
    is( $r->{kind}, 'mode', 'as a mode refusal' );
    unlike( encode_json($r), qr/\Q$PW\E/, 'without the value' );
    is( scalar @LazysiteTest::OdooSecret::Password::SEEN, 0, 'and nothing reached perform' );
};

subtest 'a field the binding does not name as a secret is not one' => sub {
    @LazysiteTest::OdooSecret::Password::SEEN = ();
    my ( $r ) = run_call( 'setpw', { token => 't', password => $PW, other => 'x' }, ip => '198.51.100.2' );
    ok( !$r->{ok}, 'an unmapped field is refused as ever' ) or diag explain $r;
    is( scalar @LazysiteTest::OdooSecret::Password::SEEN, 0, 'and nothing reached perform' );
    my ($r2) = run_call( 'setpw', { token => 't', password => [ 'a', 'b' ] }, ip => '198.51.100.2' );
    ok( !$r2->{ok}, 'a secret that is not one plain value is refused' ) or diag explain $r2;
    like( $r2->{error} // '', qr/password/, 'naming the field, not a value' );
    is( scalar @LazysiteTest::OdooSecret::Password::SEEN, 0, 'and nothing reached perform' );
};

# --- the audit row -----------------------------------------------------------------

subtest 'each call writes an odoo-call audit row with no secret value' => sub {
    my @rows = audit_rows('setpw');
    cmp_ok( scalar @rows, '>=', 2, 'a row for each call made above' );
    my @ok = grep { /\| answered \|/ } @rows;
    ok( scalar @ok, 'one names the outcome: answered' ) or diag explain \@rows;
    like( $ok[0], qr/setpw -> shopsec\.password/, 'and the binding and the operation' );
    ok( !grep( { /\Q$PW\E/ } @rows ), 'no row carries the secret' );
    my @recs = call_records('setpw');
    ok( scalar( grep { ( $_->{secrets} // 0 ) == 1 } @recs ), 'the call record says one secret was carried' ) or diag explain \@recs;
    ok( !grep( { JSON::PP::encode_json($_) =~ /\Q$PW\E/ } @recs ), 'and holds no value' );
    ok( scalar( grep { /secrets=1/ } @rows ), 'the audit row says how many, never which value' );
};

# --- a secret the operation returns goes back to the requester only ------------------

subtest 'a returned secret is in the answer to its own request and in no file' => sub {
    my $s = save( id => 'guest', name => 'guest', operation => 'shopsec.guest', modes => 'public',
        apply => 'immediate', params => 'name=name' );
    ok( $s->{ok}, 'the guest binding is saved' ) or diag explain $s;

    require Lazysite::Odoo::Visitor;
    no warnings 'once';
    local $Lazysite::Odoo::Visitor::DOCROOT = $d;
    my ($vk) = Lazysite::Odoo::Visitor::mint();
    my ( $r, $log ) = run_call( 'guest', { name => 'Tove' }, ip => '198.51.100.3', idem_key => 'guest-open-0001', visitor_key => $vk );
    ok( $r->{ok} && $r->{applied}, 'applied' ) or diag explain $r;
    my ($c) = grep { ( $_->{action} // '' ) eq 'custom' } @{ $r->{result}{changes} || [] };
    ok( $c, 'the answer has the custom change' ) or diag explain $r;
    is( $c->{returned}{access_token}, $TOKEN, 'and it carries the token to the requester' );
    is( $c->{returned}{order}, 7, 'with the rest of what the operation returned' );
    is( $c->{returned}{name}, 'Tove', '(its name too)' );

    my $held = files_holding($TOKEN);
    is_deeply( $held, [], 'no file under the temp tree holds the token' ) or diag explain $held;
    unlike( $log, qr/\Q$TOKEN\E/, 'no log line carries it' );
    my @journal;
    File::Find::find( { no_chdir => 1, wanted => sub { push @journal, $_ if /journal\.jsonl\z/ } }, $tree );
    ok( scalar( grep { slurp($_) =~ /guest:1/ } @journal ), 'the journal of the apply exists and names the change (the search saw it)' )
        or diag explain \@journal;
    ok( !grep( { JSON::PP::encode_json($_) =~ /\Q$TOKEN\E/ } call_records('guest') ), 'the call record has none' );
    ok( !grep( { /\Q$TOKEN\E/ } audit_rows('guest') ), 'nor the audit row' );
    ok( scalar( grep { /guest -> shopsec\.guest/ && /\| answered \|/ } audit_rows('guest') ), 'which names the call and its outcome' );

    # the same call again with the same key answers its first outcome, from disk
    my ($again) = run_call( 'guest', { name => 'Tove' }, ip => '198.51.100.3', idem_key => 'guest-open-0001', visitor_key => $vk );
    ok( $again->{ok} && $again->{repeat}, 'a repeat with the key is answered as a repeat' ) or diag explain $again;
    unlike( encode_json($again), qr/\Q$TOKEN\E/, 'and does not hand the token to a second request' );
    is_deeply( files_holding($TOKEN), [], 'still no file holds it' );
};

# --- the sign-in limiter's IP key --------------------------------------------------

subtest 'a secret-carrying call counts on the sign-in limiter\'s IP key; the sixth is refused' => sub {
    my $IP = '198.51.100.77';
    @LazysiteTest::OdooSecret::Password::SEEN = ();
    my @kinds;
    for my $n ( 1 .. 6 ) {
        my ($r) = run_call( 'setpw', { token => "t$n", password => $PW }, ip => $IP );
        push @kinds, $r->{ok} ? 'ok' : ( $r->{kind} // 'refused' );
    }
    is_deeply( \@kinds, [ ('ok') x 5, 'rate' ], 'five answered, the sixth refused as rate' ) or diag explain \@kinds;
    is( scalar @LazysiteTest::OdooSecret::Password::SEEN, 5, 'and the sixth never reached perform' );

    sub counted {
        my ($ip) = @_;
        my %db;
        tie %db, 'DB_File', "$d/lazysite/auth/.login-rate.db", O_RDWR, 0o600 or return 0;
        my $v = $db{ "odoo-ip=$ip:" . int( time() / 300 ) } // 0;
        untie %db;
        return $v;
    }
    is( counted($IP), 6, 'it is the limiter\'s own counter (odoo-ip=ADDRESS), six attempts counted' );

    my ($other) = run_call( 'setpw', { token => 'x', password => $PW }, ip => '198.51.100.78' );
    ok( $other->{ok}, 'another address is not limited' ) or diag explain $other;

    my ($bare) = run_call( 'setpw', { token => 'x' }, ip => $IP );
    isnt( $bare->{kind} // '', 'rate', 'a call that carries no secret is not held to the limiter' );
    is( counted($IP), 6, 'and does not count' );
    ok( scalar( grep { /\| refused \|/ } audit_rows('setpw') ), 'the refused sixth is in the audit too' );
    is_deeply( files_holding($PW), [], 'no file holds the secret after all of it' );
};

# --- odoo_daemon: required -----------------------------------------------------------

subtest 'with odoo_daemon: required a call that carries a secret is refused, naming the setting' => sub {
    my %conf = ( odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection',
        odoo_allow_writes => 'true', odoo_packs => 'LazysiteTest::OdooSecret' );
    OdooTest::write_conf( $d, %conf, odoo_daemon => 'required' );
    @LazysiteTest::OdooSecret::Password::SEEN = ();
    my ( $r, $log ) = run_call( 'setpw', { token => 'x', password => $PW }, ip => '198.51.100.90' );
    ok( !$r->{ok}, 'refused' ) or diag explain $r;
    is( $r->{kind}, 'config', 'as a configuration refusal' );
    like( $r->{error} // '', qr/odoo_daemon/, 'the reason names the setting' );
    is( scalar @LazysiteTest::OdooSecret::Password::SEEN, 0, 'and perform never ran (not in-process either)' );
    unlike( encode_json($r) . $log, qr/\Q$PW\E/, 'the secret is in neither the answer nor the log' );
    ok( scalar( grep { /\| refused \|/ } audit_rows('setpw') ), 'the refusal is audited' );

    OdooTest::write_conf( $d, %conf );
    my ($ok) = run_call( 'setpw', { token => 'x', password => $PW }, ip => '198.51.100.91' );
    ok( $ok->{ok}, 'with the setting back to its default the same call runs' ) or diag explain $ok;
};

done_testing;
