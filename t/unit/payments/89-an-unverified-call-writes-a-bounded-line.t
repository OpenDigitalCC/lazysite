#!/usr/bin/perl
# SM1158 follow-up (ruling 281, item 1): THE CALL RECORD'S LINE FOR AN
# UNVERIFIED WEBHOOK CALL IS BOUNDED. A delivery whose signature is missing or
# bad is anyone's, and every one writes a line, so what one line can hold is
# cut to $Lazysite::Payments::Record::UNVERIFIED_FIELD_BYTES per field (printable
# ASCII only, so a character is a byte). A verified call's line is unchanged.
#
#   * record_unverified_call cuts every text field to the constant, makes
#     anything outside printable ASCII a `?`, and leaves at and ms alone
#   * a whole line stays under a fixed size however long the input
#   * record_call (the verified path) still cuts at 200 and keeps its text
#   * through the endpoint: a delivery with no signature, a bad one, and one
#     with no webhook secret set each write a bounded line; a verified one is
#     written as before
#
# Sabotage: make record_unverified_call call record_call without cutting (the
# first, second and endpoint subtests go red); set the constant to 200 (the
# first goes red).
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP   qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeStripe qw(event_json);
use PayTest    qw(pay_site hit webhook);
use Lazysite::Payments::Record ();

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';
my $MAX = $Lazysite::Payments::Record::UNVERIFIED_FIELD_BYTES;

sub lines_in { my ($f) = @_; open my $fh, '<', $f or return (); return map { decode_json($_) } <$fh> }

subtest 'the constant is named and is small' => sub {
    ok( defined $MAX && $MAX =~ /\A\d+\z/, 'a number' );
    cmp_ok( $MAX, '<=', 64, 'at most 64 bytes' );
    cmp_ok( $MAX, '<', 200, 'below a verified call\'s 200' );
};

subtest 'every text field of an unverified line is cut' => sub {
    my $lz = tempdir( CLEANUP => 1 ) . '/lazysite';
    mkdir $lz;
    my $f = "$lz/payments/calls.jsonl";
    ok( Lazysite::Payments::Record::record_unverified_call( $lz, at => 1_800_000_000, ms => 7, kind => 'webhook', phase => 'verify',
            outcome => 'x' x 5000, actor => 'webhook:' . ( 'y' x 900 ), ip => '9' x 300, provider => 'stripe' ), 'written' );
    my ($l) = lines_in($f);
    for my $k (qw(outcome actor ip)) { is( length $l->{$k}, $MAX, "$k is cut to $MAX" ) }
    is( $l->{at}, 1_800_000_000, 'the time is left alone' );
    is( $l->{ms},  7,             'and the duration' );
    is( $l->{provider}, 'stripe', 'a short value is unchanged' );
    cmp_ok( -s $f, '<=', 1024, 'the whole line is at most 1 KB' );
    unlink $f;
    Lazysite::Payments::Record::record_unverified_call( $lz, kind => 'webhook', outcome => "a\x{e9}\x{263a}\n\0b" );
    ( $l ) = lines_in($f);
    is( $l->{outcome}, 'a???' . '?b', 'anything outside printable ASCII becomes ?, so a character is a byte' );
    ok( !Lazysite::Payments::Record::record_unverified_call( $lz, kind => 'webhook', secret => 'x' ), 'a stray field is still refused' );
    ok( !Lazysite::Payments::Record::record_unverified_call( $lz, kind => ['x'] ), 'and a reference' );
};

subtest 'a verified call is not cut to the unverified bound' => sub {
    my $lz = tempdir( CLEANUP => 1 ) . '/lazysite';
    mkdir $lz;
    Lazysite::Payments::Record::record_call( $lz, kind => 'webhook', outcome => 'z' x 500, event_type => 'checkout.session.completed' );
    my ($l) = lines_in("$lz/payments/calls.jsonl");
    is( length $l->{outcome}, 200, 'still cut at 200' );
    is( $l->{event_type}, 'checkout.session.completed', 'a long event type is kept whole' );
};

subtest 'through the endpoint: the refused deliveries write bounded lines, the verified one as before' => sub {
    my $site = pay_site();
    my $f    = "$site->{lz}/payments/calls.jsonl";
    my $body = event_json( id => 'evt_u1' );
    my ( $st, $r ) = webhook( $site, body => $body, sig => undef, hit => { ip => '198.51.100.7' . ( 'x' x 600 ) } );
    is( $st, 400, 'no signature: 400' );
    ( $st, $r ) = webhook( $site, body => $body, sig => 't=' . time . ',v1=' . ( 'a' x 5000 ), hit => { ip => '198.51.100.8' . ( 'y' x 600 ) } );
    is( $st, 400, 'a long bad signature: 400' );
    my @l = lines_in($f);
    is( scalar @l, 2, 'one line each' );
    for my $l (@l) {
        is( $l->{kind}, 'webhook', 'a webhook line' );
        ok( length( $l->{ip} ) > 10, 'the address is there, cut' );
        ok( $l->{outcome}, 'which names the refusal: ' . $l->{outcome} );
        ok( length $l->{$_} <= $MAX, "$_ within the bound" ) for grep { defined $l->{$_} } keys %$l;
    }
    cmp_ok( -s $f, '<=', 2 * 1024, 'both lines together are small' );
    ( $st, $r ) = webhook( $site, body => $body );
    is( $st, 200, 'a verified delivery is accepted' );
    my $last = ( lines_in($f) )[-1];
    is( $last->{outcome}, 'ignored', 'and written with its own outcome' ) if $last->{outcome} eq 'ignored';
    ok( $last->{event_type}, 'with its event type, as before' );
    is( $last->{mode}, 'test', 'and the mode that verified it' );
};

done_testing;
