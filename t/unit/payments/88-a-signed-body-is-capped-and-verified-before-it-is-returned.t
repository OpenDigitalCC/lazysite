#!/usr/bin/perl
# SM1158 S4 (decision 4): Lazysite::Endpoint::read_signed_body, THE BODY OF A
# SIGNED DELIVERY. The webhook has no session and no visitor token; what it
# answers to is a signature over its own bytes, checked by the provider module
# (the kit makes no HMAC). So the kit's read hands the raw body to a verifier
# before it returns it:
#
#   * a declared length over the cap is refused 413 and the verifier is never
#     asked and not a byte is read
#   * a body shorter than it said is refused 400, verifier not asked
#   * the verifier gets the whole body, byte for byte
#   * a refusal from the verifier is the refusal, and the body is NOT returned
#   * a verifier that dies, answers something that is not a refusal, or is not
#     given is refused 500: it fails closed
#   * it writes nothing (the endpoint's own refusal lines are the endpoint's)
#
# Sabotage: return the body when the verifier refuses (the refusal subtest goes
# red); treat a dying verifier as an acceptance (the fails-closed subtest).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use Lazysite::Endpoint ();

sub with_stdin {
    my ( $body, $code ) = @_;
    local *STDIN;
    open STDIN, '<', \$body or die $!;
    return $code->();
}

my $RAW = "{\"id\":\"evt_1\"}\r\n\0\xff binary tail";

subtest 'a verified body is returned whole' => sub {
    my $seen;
    my ( $raw, $ref ) = with_stdin( $RAW, sub { Lazysite::Endpoint::read_signed_body( length $RAW, 4096, sub { $seen = $_[0]; undef } ) } );
    is( $raw, $RAW, 'the body, byte for byte' );
    is( $ref, undef, 'no refusal' );
    is( $seen, $RAW, 'and the verifier was given exactly those bytes' );
};

subtest 'a body the verifier refuses is not returned' => sub {
    my $nope = [ '400 Bad Request', { ok => 0, kind => 'invalid', reason => 'bad-signature' } ];
    my ( $raw, $ref ) = with_stdin( $RAW, sub { Lazysite::Endpoint::read_signed_body( length $RAW, 4096, sub { $nope } ) } );
    is( $raw, undef, 'no body' );
    is_deeply( $ref, $nope, 'the verifier\'s own refusal' );
};

subtest 'over the cap: 413, nothing read, the verifier not asked' => sub {
    my $asked = 0;
    my ( $raw, $ref ) = with_stdin( $RAW, sub { Lazysite::Endpoint::read_signed_body( length $RAW, 10, sub { $asked++; undef } ) } );
    is( $raw, undef, 'no body' );
    like( $ref->[0], qr/\A413/, 'refused as too large' );
    is( $asked, 0, 'the verifier was not asked' );
    my $left = with_stdin( $RAW, sub { my ( $r, $x ) = Lazysite::Endpoint::read_signed_body( length $RAW, 10, sub { undef } ); local $/; return scalar <STDIN> } );
    is( $left, $RAW, 'and not a byte of the body was read' );
};

subtest 'a body shorter than it said: 400, the verifier not asked' => sub {
    my $asked = 0;
    my ( $raw, $ref ) = with_stdin( 'short', sub { Lazysite::Endpoint::read_signed_body( 50, 4096, sub { $asked++; undef } ) } );
    is( $raw, undef, 'no body' );
    like( $ref->[0], qr/\A400/, 'refused as short' );
    is( $asked, 0, 'the verifier was not asked' );
};

subtest 'it fails closed' => sub {
    for my $case (
        [ 'a verifier that dies',                  sub { die "boom\n" } ],
        [ 'a verifier that answers a plain true',  sub { 1 } ],
        [ 'a verifier that answers a string',      sub { 'ok' } ],
        [ 'a verifier that answers a hash',        sub { { ok => 1 } } ],
        [ 'no verifier',                           undef ],
        [ 'a verifier that is not code',           'verify' ],
        )
    {
        my ( $raw, $ref ) = with_stdin( $RAW, sub { Lazysite::Endpoint::read_signed_body( length $RAW, 4096, $case->[1] ) } );
        ok( !defined $raw && ref $ref eq 'ARRAY' && $ref->[0] =~ /\A500/, "$case->[0]: refused 500" );
    }
};

subtest 'an empty body is verified too' => sub {
    my $seen;
    my ( $raw, $ref ) = with_stdin( '', sub { Lazysite::Endpoint::read_signed_body( 0, 4096, sub { $seen = $_[0]; [ '400 Bad Request', { ok => 0 } ] } ) } );
    is( $seen, '', 'the verifier is asked about the empty body' );
    ok( !defined $raw && $ref, 'and its refusal stands' );
};

done_testing();
