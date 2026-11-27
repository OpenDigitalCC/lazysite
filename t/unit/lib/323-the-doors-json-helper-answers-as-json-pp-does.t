#!/usr/bin/perl
# n879 (SM1497): the doors' JSON helper (Lazysite::Json) encodes with
# Cpanel::JSON::XS when it is installed, and must answer exactly as JSON::PP
# does. Held here: the bytes for a battery that includes the cases where the two
# backends differ (a whole-number float, a code point JSON::XS cannot write, an
# infinity), the fallback that keeps them identical, and that DECODING is still
# JSON::PP's (a duplicated key, a lone surrogate, a byte-order mark).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../../lib";

BEGIN { $ENV{LAZYSITE_JSON_CANONICAL} = 1 }
use JSON::PP ();
use Lazysite::Json qw(encode_json decode_json backend);

my $pp = JSON::PP->new->utf8->canonical;

my $used_as_string = 5;
my $stringified    = "$used_as_string";
my $numified       = "7";
my $sum            = $numified + 1;
my @battery        = (
    [ 'strings and escapes', { s => "caf\x{e9} \x{20ac} \x{1F600} \x7f \x01 / \" \\ \n \t </script>" } ],
    [ 'integers',            { a => 5, b => -3, c => 0, d => 1_000_000, e => 9007199254740993 } ],
    [ 'an integer that was interpolated into a string', { a => $used_as_string } ],
    [ 'a string that was used as a number', { a => $numified } ],
    [ 'numbers as strings', { a => "5", b => "007", c => "1.50" } ],
    [ 'floats', { a => 1.5, b => 0.1 + 0.2, c => 0.5, d => 1e-7, e => 7 / 2 } ],
    [ 'a whole-number float (the backends differ)', { a => 6 / 2, b => 2**40, c => 1e3, d => 50.0, e => [ 3.0 ] } ],
    [ 'a negative zero', { a => -0.0 } ],
    [ 'booleans and null', { t => JSON::PP::true(), f => JSON::PP::false(), n => undef, y => \1, z => \0 } ],
    [ 'nested', { a => [ 1, "2", [], {}, [ { b => [ undef ] } ] ] } ],
    [ 'a nul and a wide key', { "k\x{20ac}" => "a\0b", '' => 1, 1 => 2 } ],
    [ 'a text that looks like a float', { v => 'version 1.0, release', w => '2.0]' } ],
    [ 'infinity', { a => 9**9**9 } ],
    [ 'a lone surrogate (JSON::XS refuses; JSON::PP writes bytes)', { a => "x\x{D800}y" } ],
    [ 'past U+10FFFF', { a => "x\x{110000}y" } ],
    [ 'a scalar', "just text" ],
    [ 'a big list', [ map { { id => $_, name => "n$_", ok => JSON::PP::true(), v => $_ * 1.5 } } 1 .. 300 ] ],
);
for my $c (@battery) {
    my ( $name, $data ) = @$c;
    is( encode_json($data), $pp->encode($data), "encoding: $name" );
}

# Whatever the backend, what JSON::PP refuses is refused.
for my $bad ( [ 'a code reference', { a => sub { 1 } } ], [ 'an object', { a => bless( {}, 'Foo' ) } ] ) {
    ok( !eval { encode_json( $bad->[1] ); 1 }, "encoding refuses $bad->[0]" );
}

# Decoding is JSON::PP's own, so a door's refusals do not move with the backend.
is_deeply( decode_json('{"a":1,"a":2}'), { a => 2 }, 'a duplicated key: the last wins, as before' );
{
    my $d = eval { decode_json( "{\"a\":\"\xed\xa0\x80\"}" ) };
    ok( ref $d eq 'HASH' && utf8::is_utf8( $d->{a} ), 'a lone surrogate in a body still decodes (SM1031 refuses it by name)' );
}
ok( !eval { decode_json( "\xef\xbb\xbf{}" ); 1 }, 'a byte-order mark is still refused' );
is( ref( decode_json('{"a":true}')->{a} ), 'JSON::PP::Boolean', 'a decoded true is the class the doors test for' );

# The escape hatch: LAZYSITE_JSON_PP names JSON::PP for encoding too.
{
    my $out = `$^X -I$FindBin::Bin/../../../lib -MLazysite::Json=backend -e 'print backend()'`;
    local $ENV{LAZYSITE_JSON_PP} = 1;
    my $forced = `$^X -I$FindBin::Bin/../../../lib -MLazysite::Json=backend -e 'print backend()'`;
    is( $forced, 'JSON::PP', 'LAZYSITE_JSON_PP=1 selects JSON::PP' );
    like( $out, qr/\A(?:Cpanel::JSON::XS|JSON::PP)\z/, 'the default backend is Cpanel::JSON::XS when installed, else JSON::PP' );
}
diag( 'backend in this run: ' . backend() );

done_testing;
