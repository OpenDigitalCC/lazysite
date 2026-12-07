#!/usr/bin/perl
# n987: A REQUEST THE GUARD WOULD REFUSE NEVER RUNS THE EXTENSION'S HOUSEKEEPING.
#
# The plan prune is the extension's code (Lazysite::Odoo::prune_claim), and it runs
# after the reply. reply() also answers every refusal that comes BEFORE the guard of
# lazysite-odoo.pl's main() (no document root, a method that is not GET or POST, a body
# that is too large or is not JSON, a POST whose token the kit refuses), and t/lint/351
# holds that nothing of the extension runs on such a request. So the housekeeping is not
# in reply(): main() runs it only for a request that has passed the guard.
#
# With a prune DUE (no stamp), each refusal below leaves prune_claim uncalled and the
# stamp unmade; a request that passes the guard claims it (the positive control, which
# shows the probe can see a claim).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root);
use OdooTest   qw(oom_or_skip shop_ready bind quiet);

BEGIN { oom_or_skip() }

my $root = repo_root();
require "$root/lazysite-odoo.pl";
use Lazysite::Odoo ();

my ( $d, $fake ) = shop_ready();
bind( $d, id => 'add', operation => 'shop.add', modes => 'public', apply => 'immediate',
    params => 'product=product, qty=qty', visitor_param => 'basket_key' );

my $SCRIPT = '/cgi-bin/lazysite-odoo.pl';
my $STAMP  = Lazysite::Odoo::prune_stamp();

our $CLAIMS;

sub hit {
    my (%o)  = @_;
    my $body = defined $o{body} ? $o{body} : defined $o{json} ? encode_json( $o{json} ) : '';
    my $out  = '';
    $CLAIMS = 0;
    {
        local %ENV = (
            PATH           => $ENV{PATH},
            DOCUMENT_ROOT  => $o{docroot} // $d,
            REQUEST_METHOD => $o{method} // 'GET',
            QUERY_STRING   => $o{qs}     // '',
            REQUEST_URI    => $SCRIPT . ( length( $o{qs} // '' ) ? "?$o{qs}" : '' ),
            SCRIPT_NAME    => $SCRIPT,
            HTTP_HOST      => 'shop.example',
            CONTENT_LENGTH => $o{len} // length $body,
            CONTENT_TYPE   => 'application/json',
            REMOTE_ADDR    => '203.0.113.5',
            ( defined $o{cookie} ? ( HTTP_COOKIE => $o{cookie} ) : () ),
        );
        local *STDIN;
        open STDIN, '<', \$body or die $!;
        local *STDOUT;
        open STDOUT, '>', \$out or die $!;
        no warnings 'redefine';
        my $orig = \&Lazysite::Odoo::prune_claim;
        local *Lazysite::Odoo::prune_claim = sub { $CLAIMS++; return $orig->(@_) };
        quiet( sub { main::main() } );
    }
    my ( $head, $payload ) = split /\r\n\r\n/, $out, 2;
    my ($st) = $head =~ /Status:\s*(\d+)/;
    return ( $st // 0, ( eval { decode_json( $payload // '' ) } || {} ), $head );
}

# a visitor cookie and its token, so a POST can be made that reaches the kit's check
my ( $st0, $tok, $head0 ) = hit( qs => 'csrf=1' );
is( $st0, 200, 'the token request is answered' );
my ($cookie) = $head0 =~ /Set-Cookie: (lzs_odoo_visitor=[^;]+)/;
ok( $cookie, 'a visitor cookie was minted' );
unlink $STAMP;    # a prune is due again, whatever the setup above did

sub due { ok( !-e $STAMP, 'a prune is due (no stamp)' ) }

sub refused_leaves_it_due {
    my ( $name, $want, %o ) = @_;
    due();
    my ($st) = hit(%o);
    is( $st, $want, "$name: refused with $want" );
    is( $CLAIMS, 0, "$name: the prune was never claimed" );
    ok( !-e $STAMP, "$name: the stamp was not made" );
}

refused_leaves_it_due( 'a method that is neither GET nor POST', 405, method => 'DELETE' );
refused_leaves_it_due( 'no document root', 500, docroot => '/nonexistent-n987' );
refused_leaves_it_due( 'a body that is not JSON', 400,
    method => 'POST', cookie => $cookie, qs => 'binding=add', body => 'not json' );
refused_leaves_it_due( 'a body over the cap', 413,
    method => 'POST', cookie => $cookie, qs => 'binding=add', body => '{}', len => 70 * 1024 );
my ( $stx, $rx ) = hit( method => 'POST', cookie => $cookie, qs => 'binding=add',
    json => { binding => 'add', params => { product => 1, qty => 2 }, visitor_token => 'not-the-token' } );
ok( !-e $STAMP && $CLAIMS == 0, 'a POST the kit\'s token check refuses (status ' . $stx . '): no claim, no stamp' )
    or diag explain $rx;
cmp_ok( $stx, '>=', 400, 'and it was refused' );

# the positive control: the same write with the right token passes the guard and claims
my ( $st, $r ) = hit( method => 'POST', cookie => $cookie, qs => 'binding=add',
    json => { binding => 'add', params => { product => 1, qty => 2 }, visitor_token => $tok->{visitor_token} } );
is( $st, 200, 'a request that passes the guard is answered' ) or diag explain $r;
is( $CLAIMS, 1, 'and it claims the prune' );
ok( -e $STAMP, 'the stamp is made' );

done_testing;
