#!/usr/bin/perl
# n981: AN API.batch OF TWO CALLS IS ACCEPTED WHEN lazysite-odoo.pl IS THE PROGRAM.
#
# BOOM Lab reported every API.batch refused with "a batch holds 1 to  calls" on a
# dev server. The cap, `our $MAX_BATCH = 10;`, sat below the line that runs
# main() (`exit main() if !caller;`), so when the file ran as a script the
# assignment never ran and the cap was undef. Every other test of this endpoint
# loads it with `require` and calls main() in-process (t/integration/170), where
# the whole file has been read first and the cap is 10 - so none could see it.
# This one runs the file as the CGI does, in a child, and reads what it answers.
#
# No call reaches Odoo: the calls name a binding the site does not have, so each
# is refused on its own with its own status, and the batch itself answers 200.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root run_child env_passthrough);
use OdooTest   qw(oom_or_skip shop_ready);

BEGIN { oom_or_skip() }

my $root = repo_root();
my ($d) = shop_ready();

# One request through the script, as a child. Returns ( status, decoded body, head ).
sub hit {
    my (%o) = @_;
    my $body = defined $o{json} ? encode_json( $o{json} ) : '';
    local %ENV = (
        PATH           => $ENV{PATH},
        env_passthrough(),
        DOCUMENT_ROOT  => $d,
        REQUEST_METHOD => $o{method} // 'GET',
        QUERY_STRING   => $o{qs}     // '',
        CONTENT_LENGTH => length $body,
        CONTENT_TYPE   => 'application/json',
        REMOTE_ADDR    => '203.0.113.5',
        ( defined $o{cookie} ? ( HTTP_COOKIE => $o{cookie} ) : () ),
    );
    my $r = run_child( [ $^X, "$root/lazysite-odoo.pl" ], stdin => $body, stderr => 'discard' );
    my ( $head, $json ) = split /\r\n\r\n/, $r->{out}, 2;
    my ($st) = ( $head // '' ) =~ /Status:\s*(\d+)/;
    return ( $st // 0, ( eval { decode_json( $json // '' ) } || {} ), $head // '' );
}

my ( $st0, $v, $head ) = hit( qs => 'csrf=1' );
my ($cookie) = $head =~ /Set-Cookie: (lzs_odoo_visitor=[^;]+)/;
ok( $cookie && $v->{visitor_token}, 'the script, run as the program, gives a visitor a cookie and a token' )
    or diag $head;

my @two = ( { binding => 'no-such-a', params => {} }, { binding => 'no-such-b', params => {} } );
my ( $st, $r ) = hit( method => 'POST', cookie => $cookie,
    json => { calls => \@two, visitor_token => $v->{visitor_token} } );
is( $st, 200, 'a batch of two calls is answered 200 by the script' ) or diag explain $r;
ok( $r->{ok}, 'as a batch' ) or diag explain $r;
is( scalar @{ $r->{results} // [] }, 2, 'with one result per call' );
unlike( $r->{error} // '', qr/holds 1 to/, 'and no refusal of the batch size' );

# And the cap is a number the refusal can say.
my @many = map { { binding => "no-such-$_", params => {} } } 1 .. 11;
( $st, $r ) = hit( method => 'POST', cookie => $cookie,
    json => { calls => \@many, visitor_token => $v->{visitor_token} } );
is( $st, 400, 'eleven calls are refused' );
like( $r->{error} // '', qr/\Aa batch holds 1 to 10 calls\z/, 'saying the cap, a number' ) or diag explain $r;

done_testing;
