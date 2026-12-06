#!/usr/bin/perl
# SM1546: THE ODOO ENDPOINT, ITS SIDE OF THE SECRET RULES. t/unit/odoo/269 proves the
# engine; this runs lazysite-odoo.pl as the CGI main() (the request, the visitor token,
# the proxy's address) and proves, from the wire:
#
#   - a binding's secret in a POST body reaches perform() and is in no file under the
#     test's temp tree, no log line and no answer;
#   - a GET that carries one is refused (405) before anything runs - a URL is logged by
#     the web server, kept by a browser and seen by a proxy;
#   - the sixth secret-carrying POST from one address in five minutes is refused as a
#     rate (the sign-in limiter's IP key), the address being the visitor's behind the
#     trusted proxy, not the proxy's;
#   - a returned secret (the guest basket's token) is in the response to that one POST
#     and in no file.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json encode_json);
use File::Find ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root setup_minimal_site);
use OdooTest   qw(oom_or_skip shop_ready quiet odoo_site);

BEGIN { oom_or_skip() }
use OdooSecretRunner ();
use Lazysite::Odoo   ();
use Lazysite::Handlers ();
use Lazysite::Odoo::Visitor ();
use LazysiteTest::OdooSecret::Password ();
use LazysiteTest::OdooSecret::Guest    ();

OdooSecretRunner::install();

my $root = repo_root();
my ( $d, $conn_fake ) = shop_ready( conf => { odoo_packs => 'LazysiteTest::OdooSecret' } );
setup_minimal_site($d);
odoo_site( $d, odoo_packs => 'LazysiteTest::OdooSecret' );
{
    open my $fh, '>', "$d/lazysite/lazysite.conf" or die $!;
    print {$fh} "site_name: T\nextensions:\n  - extensions/odoo.pl\n  - extensions/login-rate-limit.pl\ntrusted_proxies: 127.0.0.1\n";
    close $fh;
}
my ($tree) = $d =~ m{\A(.*)/site/public_html\z};
die "no temp tree for $d\n" unless defined $tree;

my $PW    = 'Another-Long-Passphrase-For-270';
my $TOKEN = 'tok_a81e44c09d2b7f6153ce';
$LazysiteTest::OdooSecret::Guest::TOKEN = $TOKEN;

sub slurp { open my $fh, '<:raw', $_[0] or return ''; local $/; return scalar <$fh> }

sub save {
    my (%h) = @_;
    no warnings 'once';
    local $Lazysite::Handlers::DOCROOT = $d;
    my $r = Lazysite::Handlers::action_handler_save( { type => 'odoo', %h }, unconstrained => 1 );
    die "binding $h{id} not saved: $r->{error}\n" unless $r->{ok};
}
save( id => 'setpw', name => 'setpw', operation => 'shopsec.password', modes => 'public',
    params => 'token=token', secrets => 'password' );
save( id => 'guest', name => 'guest', operation => 'shopsec.guest', modes => 'public',
    apply => 'immediate', params => 'name=name' );

{
    no warnings 'once';
    $Lazysite::Odoo::Visitor::DOCROOT = $d;
}
require "$root/lazysite-odoo.pl";
$Lazysite::Odoo::TRANSPORT = $conn_fake;

my $LOG = '';    # everything the endpoint logged, across the requests
my $SCRIPT = '/cgi-bin/lazysite-odoo.pl';

sub request {
    my ( $method, $query, $body, %env ) = @_;
    my $out  = '';
    my $json = defined $body ? encode_json($body) : '';
    {
        local %ENV = (
            PATH => $ENV{PATH}, DOCUMENT_ROOT => $d, REQUEST_METHOD => $method, QUERY_STRING => $query // '',
            REMOTE_ADDR => '127.0.0.1', SCRIPT_NAME => $SCRIPT, CONTENT_LENGTH => length $json,
            CONTENT_TYPE => 'application/json', HTTP_HOST => 'localhost', %env,
        );
        local *STDOUT;
        open STDOUT, '>', \$out or die $!;
        local *STDIN;
        open STDIN, '<', \$json or die $!;
        my ($log) = quiet( sub { main::main() } );
        $LOG .= $log;
    }
    my ( $head, $payload ) = split /\r\n\r\n/, $out, 2;
    my ($status) = $head =~ /Status:\s*(\d+)/;
    my @cookies = $head =~ /^Set-Cookie:\s*(.*?)\r?$/mg;
    return ( $status // 0, \@cookies, ( eval { decode_json( $payload // '' ) } || {} ), $out );
}

sub cookie_value {
    my ( $cookies, $name ) = @_;
    for my $c (@$cookies) { return $1 if $c =~ /\A\Q$name\E=([^;]*)/ }
    return undef;
}

my ( undef, $vc, $tok ) = request( 'GET', 'csrf=1' );
my $VISITOR = 'lzs_odoo_visitor=' . cookie_value( $vc, 'lzs_odoo_visitor' );
my $VT      = $tok->{visitor_token};

sub post_call {
    my ( $from, $binding, $params ) = @_;
    return request( 'POST', '', { binding => $binding, params => $params, visitor_token => $VT },
        HTTP_COOKIE => $VISITOR, HTTP_X_FORWARDED_FOR => $from );
}

sub files_holding {
    my ($value) = @_;
    my @hit;
    File::Find::find( { no_chdir => 1, wanted => sub {
                push @hit, $File::Find::name if -f $_ && index( slurp($_), $value ) >= 0;
    } }, $tree );
    return \@hit;
}

subtest 'a secret in a POST body reaches perform and is in no file, log or answer' => sub {
    @LazysiteTest::OdooSecret::Password::SEEN = ();
    my ( $st, undef, $j, $raw ) = post_call( '203.0.113.5', 'setpw', { token => 'mailed', password => $PW } );
    is( $st, 200, 'answered' ) or diag $raw;
    ok( $j->{ok} && $j->{applied}, 'applied at once' ) or diag encode_json($j);
    is( $LazysiteTest::OdooSecret::Password::SEEN[0]{password}, $PW, 'perform was given the password' );
    unlike( $raw, qr/\Q$PW\E/, 'the response does not carry it' );
    unlike( $LOG, qr/\Q$PW\E/, 'no log line does' );
    is_deeply( files_holding($PW), [], 'no file under the temp tree does' );
    ok( scalar @{ files_holding('shopsec.password') }, 'the search sees what is there' );
};

subtest 'a GET that carries a secret is refused before anything runs' => sub {
    @LazysiteTest::OdooSecret::Password::SEEN = ();
    my ( $st, undef, $j ) = request( 'GET', "binding=setpw&token=t&password=$PW", undef,
        HTTP_COOKIE => $VISITOR, HTTP_X_FORWARDED_FOR => '203.0.113.6' );
    is( $st, 405, 'method not allowed' );
    is( $j->{kind}, 'method', 'as a method refusal' );
    like( $j->{error} // '', qr/password/, 'naming the field' );
    unlike( encode_json($j), qr/\Q$PW\E/, 'and not the value' );
    is( scalar @LazysiteTest::OdooSecret::Password::SEEN, 0, 'nothing ran' );
};

subtest 'the sixth secret-carrying POST from one address is refused as rate' => sub {
    my $from = '203.0.113.50';
    my @got;
    for my $n ( 1 .. 6 ) {
        my ( $st, undef, $j ) = post_call( $from, 'setpw', { token => "t$n", password => $PW } );
        push @got, ( $j->{ok} ? 'ok' : ( $j->{kind} // "status$st" ) );
    }
    is_deeply( \@got, [ ('ok') x 5, 'rate' ], 'five answered, the sixth refused' ) or diag explain \@got;
    my ( undef, undef, $other ) = post_call( '203.0.113.51', 'setpw', { token => 'x', password => $PW } );
    ok( $other->{ok}, 'another visitor address, behind the same proxy, is not limited' ) or diag encode_json($other);
};

subtest 'a returned secret is in the response to the one POST and in no file' => sub {
    my ( $st, undef, $j, $raw ) = post_call( '203.0.113.60', 'guest', { name => 'Tove' } );
    is( $st, 200, 'answered' ) or diag $raw;
    my ($c) = grep { ( $_->{action} // '' ) eq 'custom' } @{ $j->{result}{changes} || [] };
    is( $c->{returned}{access_token}, $TOKEN, 'the response carries the token' ) or diag $raw;
    is( $c->{returned}{order}, 7, 'with the rest of what was returned' );
    unlike( $LOG, qr/\Q$TOKEN\E/, 'no log line carries it' );
    my $held = files_holding($TOKEN);
    is_deeply( $held, [], 'no file under the temp tree holds it' ) or diag explain $held;
};

done_testing;
