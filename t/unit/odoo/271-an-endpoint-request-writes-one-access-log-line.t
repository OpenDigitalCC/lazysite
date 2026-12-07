#!/usr/bin/perl
# n986: AN ODOO ENDPOINT REQUEST IS ONE LINE IN THE ACCESS LOG, WITH ITS PHASES AND NO SECRET.
#
# Reported from odoo/boomlab on 7 December 2026: about 2.2 seconds passed inside
# lazysite-odoo.pl between oomd's plan answer and the approve request of a first
# write after sign-in, and the endpoint's own records could not show where. Nothing
# wrote an access-log line for an endpoint request; only the processor does, with
# its `tm` phases. The endpoint now writes one line per request to the same
# lazysite/logs/access-YYYYMMDD.jsonl, through Lazysite::AccessLog, under the same
# switches (stats.conf: first_party: off writes none).
#
# THE LINE'S FIELDS, and only these: t, p (the path, query cut off), s, ch (`odoo`),
# h (the host), ms and tm. This test sends a cookie, a bearer header, a query
# parameter and a body field that each carry a marker, and requires that none of the
# markers is in the log.
#
# Driven in-process as t/integration/170 is: the transport is OOM's fake Odoo.
use strict;
use warnings;
use Test::More;
use JSON::PP   qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root);
use OdooTest   qw(oom_or_skip shop_ready bind quiet);

BEGIN { oom_or_skip() }

my $root = repo_root();
require "$root/lazysite-odoo.pl";

my ( $d, $fake ) = shop_ready();
bind( $d, id => 'add', operation => 'shop.add', modes => 'public', apply => 'immediate',
    params => 'product=product, qty=qty', visitor_param => 'basket_key' );
bind( $d, id => 'list', operation => 'shop.products', modes => 'public', params => 'n=limit' );

my $SCRIPT = '/cgi-bin/lazysite-odoo.pl';
my $QSECRET = 'QUERY-SECRET-n986-aaaa';
my $BEARER  = 'BEARER-SECRET-n986-bbbb';
my $BODYSEC = 'BODY-SECRET-n986-cccc';

sub log_lines {
    my @lines;
    for my $f ( sort glob "$d/lazysite/logs/access-*.jsonl" ) {
        open my $fh, '<', $f or die "$f: $!";
        push @lines, map { chomp; $_ } <$fh>;
        close $fh;
    }
    return @lines;
}

sub hit {
    my (%o)  = @_;
    my $body = defined $o{json} ? encode_json( $o{json} ) : '';
    my $out  = '';
    {
        local %ENV = (
            PATH           => $ENV{PATH},
            DOCUMENT_ROOT  => $d,
            REQUEST_METHOD => $o{method} // 'GET',
            QUERY_STRING   => $o{qs}     // '',
            REQUEST_URI    => $SCRIPT . ( length( $o{qs} // '' ) ? "?$o{qs}" : '' ),
            SCRIPT_NAME    => $SCRIPT,
            HTTP_HOST      => 'shop.example',
            CONTENT_LENGTH => length $body,
            CONTENT_TYPE   => 'application/json',
            REMOTE_ADDR    => '203.0.113.5',
            HTTP_AUTHORIZATION => "Bearer $BEARER",
            ( defined $o{cookie} ? ( HTTP_COOKIE => $o{cookie} ) : () ),
        );
        local *STDIN;
        open STDIN, '<', \$body or die $!;
        local *STDOUT;
        open STDOUT, '>', \$out or die $!;
        quiet( sub { main::main() } );
    }
    my ( $head, $payload ) = split /\r\n\r\n/, $out, 2;
    my ($st) = $head =~ /Status:\s*(\d+)/;
    return ( $st // 0, ( eval { decode_json( $payload // '' ) } || {} ), $head );
}

my ( undef, $tok, $head ) = hit( qs => 'csrf=1' );
my ($cookie) = $head =~ /Set-Cookie: (lzs_odoo_visitor=[^;]+)/;
ok( $cookie, 'a visitor cookie was minted' );
my $before = () = log_lines();
is( $before, 1, 'the token request, an endpoint request, wrote one line' );

subtest 'a write is one line with its phases' => sub {
    my $n = () = log_lines();
    my ( $st, $r ) = hit( method => 'POST', cookie => $cookie, qs => "binding=add&token=$QSECRET",
        json => { binding => 'add', params => { product => 1, qty => 2 }, visitor_token => $tok->{visitor_token}, note => $BODYSEC } );
    is( $st, 200, 'answered' ) or diag explain $r;
    ok( $r->{applied}, 'applied in the request' );
    my @l = log_lines();
    is( scalar @l, $n + 1, 'exactly one line was added' );
    my $line = decode_json( $l[-1] );
    is_deeply( [ sort keys %$line ], [qw(ch h ms p s t tm)], 'the line carries exactly these fields' )
        or diag $l[-1];
    is( $line->{p},  $SCRIPT,       'the path, with the query cut off' );
    is( $line->{s},  200,           'the status' );
    is( $line->{ch}, 'odoo',        'on the odoo channel, which the stats extension does not count as a visit' );
    is( $line->{h},  'shop.example', 'the host' );
    like( $line->{ms}, qr/\A\d+(?:\.\d+)?\z/, 'the request\'s milliseconds' );
    for my $ph (qw(config identity render call plan plan-store prune approve apply)) {
        ok( defined $line->{tm}{$ph}, "tm names the $ph phase" ) or diag $l[-1];
    }
    diag "an example line: $l[-1]";
};

subtest 'no secret reaches the log' => sub {
    my $all = join "\n", log_lines();
    my ($vc) = $cookie =~ /=(.*)\z/;
    for my $secret ( $QSECRET, $BEARER, $BODYSEC, $vc, $tok->{visitor_token}, '203.0.113.5' ) {
        unlike( $all, qr/\Q$secret\E/, 'the log does not hold ' . substr( $secret, 0, 14 ) . '...' );
    }
    unlike( $all, qr/"(?:v|ua|r|u|c)":/, 'no visitor key, agent, referrer or account field' );
};

subtest 'a refused request is one line too' => sub {
    my $n = () = log_lines();
    my ($st) = hit( method => 'PUT' );
    is( $st, 405, 'refused' );
    my @l = log_lines();
    is( scalar @l, $n + 1, 'one line' );
    is( decode_json( $l[-1] )->{s}, 405, 'with its status' );
};

subtest 'a read is one line' => sub {
    my $n = () = log_lines();
    my ($st) = hit( qs => 'binding=list', cookie => $cookie );
    is( $st, 200, 'answered' );
    my @l = log_lines();
    is( scalar @l, $n + 1, 'one line' );
    my $tm = decode_json( $l[-1] )->{tm};
    ok( defined $tm->{call}, 'with a call phase' );
    ok( !defined $tm->{plan} && !defined $tm->{apply}, 'and no plan or apply, which a read does not do' );
};

subtest 'a site with the access log off has no line' => sub {
    open my $fh, '>', "$d/lazysite/stats.conf" or die $!;
    print {$fh} "first_party: off\n";
    close $fh;
    my $n = () = log_lines();
    my ($st) = hit( qs => 'binding=list', cookie => $cookie );
    is( $st, 200, 'the request is answered as before' );
    is( scalar( () = log_lines() ), $n, 'and nothing was written' );
    unlink "$d/lazysite/stats.conf";
};

done_testing;
