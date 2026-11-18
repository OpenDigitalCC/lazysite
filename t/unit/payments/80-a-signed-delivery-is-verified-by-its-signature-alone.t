#!/usr/bin/perl
# SM1158 S2 / T3-T6: THE WEBHOOK SIGNATURE CHECK, which needs no network. The
# header is t=<epoch>,v1=<hex>[,v1=<hex>...]; each v1 is hex HMAC-SHA256 of
# "<t>.<raw body>" under the endpoint's signing secret. Signed here with
# Digest::SHA, exactly as the provider does.
#
#   T3  one byte of the body changed after signing   -> refused
#   T4  signed with another secret; no header; a malformed header -> each named
#   T5  t 301 s old, and 301 s ahead; tolerance 600 then passes
#   T6  two v1 values, only the second valid (a secret being rolled) -> verified
#   and: the answer names the MODE whose secret verified it, which is what lets
#   the endpoint refuse a delivery whose livemode disagrees (T7).
#
# Sabotage: drop the tolerance test; check only the first v1; compare the
# timestamp one way only; take the body out of the signed text.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeStripe qw(signed_header event_json);
use Lazysite::Payments::Provider ();

my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my $NOW  = 1_800_000_000;
my %SEC  = ( test => 'whsec_testSecretOne', live => 'whsec_liveSecretTwo' );
my $body = event_json( attempt => 'a' x 32 );
sub check {
    my (%o) = @_;
    return [ $P->verify_webhook( header => $o{header}, body => $o{body} // $body, secrets => $o{secrets} // \%SEC,
        tolerance => $o{tolerance} // 300, now => $NOW ) ];
}

# the good delivery, and the mode that verified it
is_deeply( check( header => signed_header( $body, $NOW, $SEC{test} ) ), [ 1, '', 'test' ], 'signed under the test secret: verified, mode test' );
is_deeply( check( header => signed_header( $body, $NOW, $SEC{live} ) ), [ 1, '', 'live' ], 'signed under the live secret: verified, mode live' );
is_deeply( check( header => signed_header( $body, $NOW, $SEC{live} ), secrets => { test => $SEC{test} } ), [ 0, 'bad-signature' ],
    'a live-signed delivery against a site holding only the test secret: refused' );

# T3: one byte changed after signing
my $h = signed_header( $body, $NOW, $SEC{test} );
( my $tampered = $body ) =~ s/1999/1998/;
isnt( $tampered, $body, 'the body was changed' );
is_deeply( check( header => $h, body => $tampered ), [ 0, 'bad-signature' ], 'T3: refused as bad-signature' );
is_deeply( check( header => $h, body => $body . ' ' ), [ 0, 'bad-signature' ], 'T3: an appended byte too' );

# T4: another secret, no header, malformed
is_deeply( check( header => signed_header( $body, $NOW, 'whsec_someoneElse' ) ), [ 0, 'bad-signature' ], 'T4: signed with another secret' );
is_deeply( check( header => undef ), [ 0, 'missing-header' ], 'T4: no header' );
is_deeply( check( header => '' ),    [ 0, 'missing-header' ], 'T4: an empty header' );
my $sig = Digest::SHA::hmac_sha256_hex( "$NOW.$body", $SEC{test} );
for my $bad ( 'garbage', "t=$NOW", "v1=$sig", "t=soon,v1=$sig", "t=$NOW,v1=nothex", "t=$NOW,v1=" . substr( $sig, 0, 63 ), "t=$NOW,t=$NOW,v1=$sig",
    "t=$NOW,v1=$sig,v1=short", ",,,", "t=-5,v1=$sig" ) {
    is_deeply( check( header => $bad ), [ 0, 'malformed-header' ], "T4: malformed: $bad" );
}
is_deeply( check( header => signed_header( $body, $NOW, $SEC{test} ), secrets => {} ), [ 0, 'no-secret' ], 'no webhook secret held: refused, named' );
is_deeply( check( header => signed_header( $body, $NOW, $SEC{test} ), secrets => { test => '' } ), [ 0, 'no-secret' ], 'an empty secret is none' );

# T5: the tolerance, both ways
is_deeply( check( header => signed_header( $body, $NOW - 300, $SEC{test} ) ), [ 1, '', 'test' ], 'T5: 300 s old is inside the tolerance' );
is_deeply( check( header => signed_header( $body, $NOW - 301, $SEC{test} ) ), [ 0, 'outside-tolerance' ], 'T5: 301 s old: refused' );
is_deeply( check( header => signed_header( $body, $NOW + 301, $SEC{test} ) ), [ 0, 'outside-tolerance' ], 'T5: 301 s in the future: refused' );
is_deeply( check( header => signed_header( $body, $NOW + 300, $SEC{test} ) ), [ 1, '', 'test' ], 'T5: 300 s ahead is inside' );
is_deeply( check( header => signed_header( $body, $NOW - 301, $SEC{test} ), tolerance => 600 ), [ 1, '', 'test' ], 'T5: tolerance 600 then passes' );
is_deeply( check( header => signed_header( $body, $NOW + 301, $SEC{test} ), tolerance => 600 ), [ 1, '', 'test' ], 'T5: and 301 s ahead' );
is_deeply( check( header => signed_header( $body, $NOW - 601, $SEC{test} ), tolerance => 600 ), [ 0, 'outside-tolerance' ], 'T5: 601 s is outside 600' );

# T6: a secret being rolled: two v1, only the second valid
is_deeply( check( header => signed_header( $body, $NOW, 'whsec_oldRolledOut', $SEC{test} ) ), [ 1, '', 'test' ], 'T6: the second v1 is the valid one' );
is_deeply( check( header => signed_header( $body, $NOW, $SEC{test}, 'whsec_newRolledIn' ) ), [ 1, '', 'test' ], 'T6: the first v1 is the valid one' );
is_deeply( check( header => signed_header( $body, $NOW, 'whsec_a', 'whsec_b' ) ), [ 0, 'bad-signature' ], 'T6: neither valid: refused' );

# the signed text is "<t>.<body>": a signature over the body alone, or with another t, is not one
my $over_body = 't=' . $NOW . ',v1=' . Digest::SHA::hmac_sha256_hex( $body, $SEC{test} );
is_deeply( check( header => $over_body ), [ 0, 'bad-signature' ], 'a signature over the body without the timestamp is refused' );
my $other_t = 't=' . ( $NOW - 5 ) . ',v1=' . Digest::SHA::hmac_sha256_hex( "$NOW.$body", $SEC{test} );
is_deeply( check( header => $other_t ), [ 0, 'bad-signature' ], 'a valid signature carried with another timestamp is refused' );

# a body of bytes, not characters: a multi-byte body signs and verifies as bytes
my $utf = "{\"x\":\"\xc3\xa9\xe2\x82\xac\"}";
is_deeply( check( header => signed_header( $utf, $NOW, $SEC{test} ), body => $utf ), [ 1, '', 'test' ], 'a body with multi-byte characters, as bytes' );

done_testing();
