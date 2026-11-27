package Lazysite::Json;

# n879 (SM1497): ONE JSON helper for the doors (the manager and control API, MCP).
#
# The manager API's whoami encodes 58 KB, and JSON::PP spends about 18 ms of CPU
# per 47 KB doing it. Cpanel::JSON::XS does it in well under a millisecond, and
# is installed on the hosts that matter. The doors must not answer differently
# for it, so this is NOT a swap of one encoder for the other. Measured against
# JSON::PP 4.16 (t/unit/lib: the battery in the test beside this module):
#
#   - the same bytes for strings, escapes, UTF-8, booleans, null, integers,
#     numbers used as strings and strings used as numbers, nested data;
#   - JSON::XS is NOT used: it types a number that was ever interpolated into a
#     string as a string ("5" for 5), which JSON::PP and Cpanel do not;
#   - Cpanel prints a whole-number float as "3.0" where JSON::PP prints 3, so a
#     result carrying one is encoded again by JSON::PP (the check is a regex that
#     may over-trigger on a string like "v1.0," and then costs only the slow
#     path, never a different answer);
#   - Cpanel dies on a lone surrogate or a code point past U+10FFFF where JSON::PP
#     writes bytes: the die falls through to JSON::PP;
#   - infinity and not-a-number: Cpanel writes inf and nan, JSON::PP writes Inf and
#     NaN (neither is JSON); a result that carries one is encoded again by JSON::PP.
#
# DECODING STAYS JSON::PP. A request body is small, and the backends disagree on
# exactly the inputs a door answers a refusal for: a lone surrogate in a body
# (SM1031 refuses it by name), a duplicated key (last wins), a byte-order mark.
# A different decoder would change which refusal a caller meets.
#
# LAZYSITE_JSON_PP=1 forces JSON::PP for encoding as well (an operator's escape
# hatch, and what the tests use to compare the two). LAZYSITE_JSON_CANONICAL=1
# sorts keys, for the tests that compare bytes across the two.

use strict;
use warnings;
use Exporter 'import';
use JSON::PP ();

our @EXPORT_OK = qw(encode_json decode_json backend);

# No file-scope state: a warm-fork parent compiles this file once and every request inherits
# whatever it computed (t/lint/272, t/lint/269), so the two encoders are built where they are used.
# Building one is a few microseconds; the loaded backend is Perl's own `require` cache.
sub _xs {
    return undef if $ENV{LAZYSITE_JSON_PP};
    return undef unless eval { require Cpanel::JSON::XS; Cpanel::JSON::XS->VERSION(4.0); 1 };
    my $x = Cpanel::JSON::XS->new->utf8->allow_nonref;
    $x->stringify_infnan(2);
    $x->canonical(1) if $ENV{LAZYSITE_JSON_CANONICAL};
    return $x;
}

sub _pp {
    my $p = JSON::PP->new->utf8;
    $p->canonical(1) if $ENV{LAZYSITE_JSON_CANONICAL};
    return $p;
}

sub backend { return _xs() ? 'Cpanel::JSON::XS' : 'JSON::PP' }

sub encode_json {
    my ($data) = @_;
    my $xs = _xs();
    if ($xs) {
        my $out = eval { $xs->encode($data) };
        return $out if defined $out && $out !~ /\d\.0(?=[,\]\x7deE])|[:,\[]-?(?:inf|nan)\b/i;
    }
    return _pp()->encode($data);
}

sub decode_json { return JSON::PP::decode_json( $_[0] ) }

1;
