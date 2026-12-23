#!/usr/bin/perl
# SM1643 (review F7): THE BY_ACCOUNT FAST READER ACCEPTS NOTHING THE DECODER REFUSES.
#
# The by_account summary reads a flat, plain-ASCII line of the visitor log by member name
# (_account_fast in extensions/stats.pl) instead of decoding it, which saved 13 s on a log of
# 2,000,000 lines. Every other line goes to JSON::PP::decode_json. The two must agree on every
# line, or the summary counts a visit the decoder (and so the ingest, and the old code) would
# have left out. The review found two shapes the fast reader took and the decoder refuses: a
# number with a leading zero (`"s":0200`) and a raw carriage return inside a string. The writer
# never produces either; a log can still hold them.
#
# Here the reader is taken out of the extension's source (it is a sub of a script that runs on
# load, so it cannot be required) and compared with the decoder on a fixed set of lines and on
# 600 lines made from a valid one by small seeded mutations. What the summary reads of a line
# is t, ch, u, h and ua, so those five are compared: the same five values, or both refused.
use strict;
use warnings;
use Test::More;
use JSON::PP ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root);

my $ext   = repo_root() . '/extensions/stats.pl';
my $src   = do { local $/; open my $f, '<', $ext or die "$ext: $!"; <$f> };
my ($sub) = $src =~ /(sub _account_fast \{.*?\n\}\n)/s;
ok( $sub, 'the fast reader is in the extension' ) or die 'no _account_fast';
eval "package StatsFast; $sub; 1" or die "cannot compile the reader: $@"; ## no critic (BuiltinFunctions::ProhibitStringyEval)

sub decoded {
    my ($line) = @_;
    return eval { JSON::PP::decode_json($line) };
}

# what the by_account loop does with a record
sub view {
    my ($r) = @_;
    return 'SKIP' unless ref $r eq 'HASH';
    return join '|', map { my $v = $r->{$_}; defined $v ? ( ref $v ? 'REF' : "$_=$v" ) : "$_=undef" } qw(t ch u h ua);
}

my @lines = (
    '{"t":100,"p":"/a","s":200,"ch":"page","u":"bob"}' . "\n",
    '{"t":100,"u":"bob","u":"eve"}' . "\n",
    '{"t":100,"u" : "bob"}' . "\n",
    '{"t":100,"u":"bob" }' . "\n",
    '{"t":100,"u":5}' . "\n",
    '{"t":100,"u":null}' . "\n",
    '{"t":100,"u":""}' . "\n",
    '{"t":100,"u":{"x":"y"}}' . "\n",
    '{"t":100,"u":["a"]}' . "\n",
    '{"t":100,"u":"bob"' . "\n",
    '{"t":100,"u":"b' . "\n",
    '{"t":100,"u":"bAob"}' . "\n",
    '{"t":100,"u":"b\\"ob"}' . "\n",
    '{"t":100,"p":"x\\",\\"u\\":\\"eve","u":"bob"}' . "\n",
    '{"t":100,"p":"{\\"u\\":\\"eve\\"}","u":"bob"}' . "\n",
    '{"t":007,"u":"bob"}' . "\n",
    '{"t":100,"s":0200,"u":"bob"}' . "\n",
    '{"t":100,"s":-007,"u":"bob"}' . "\n",
    '{"t":100,"s":00,"u":"bob"}' . "\n",
    '{"t":100,"s":0,"u":"bob"}' . "\n",
    '{"t":100,"s":-0,"u":"bob"}' . "\n",
    '{"t":100,"s":0.5,"u":"bob"}' . "\n",
    '{"t":1e2,"u":"bob"}' . "\n",
    '{"t":"100","u":"bob"}' . "\n",
    '{"t":-5,"u":"bob"}' . "\n",
    '{"t":100.5,"u":"bob"}' . "\n",
    '{"t":100,"u":"bob","ua":"lazysite-agent/x"}' . "\n",
    '{"t":100,"u":"bob","ch":null}' . "\n",
    '{"t":100,"u":"bob","ch":"app"}' . "\n",
    '{"t":100,"u":"bo' . "\r" . 'b"}' . "\n",
    '{"t":100,"p":"/a' . "\r" . 'b","u":"bob"}' . "\n",
    '{"t":100,"u":"bob"}' . "\r\n",
    '{"t":100,"u":"bob"}' . "\r" . "\n",
    '{"t":100,"u":"bob"' . "\r" . '}' . "\n",
    '{"t":100,"u":"bo' . "\0" . 'b"}' . "\n",
    '{"t":100,"u":"bo' . "\t" . 'b"}' . "\n",
    '{"t":100,"u":"b' . "\xC3\xA9" . '"}' . "\n",
    '{"t":100,"u":"b' . "\xE9" . '"}' . "\n",
    '{"t":100,"u":"bob"}garbage' . "\n",
    '{"t":100,"u":"bob"}{"t":1}' . "\n",
    '{"t":100,"u":"bob",}' . "\n",
    '{,"t":100,"u":"bob"}' . "\n",
    '{"t":100,"u":"bob" "x":1}' . "\n",
    '{"t":100,"u":bob}' . "\n",
    '{"t":100,"u":true}' . "\n",
    '{"t":100,"u":"bob","h":"a.b","ua":"x y"}' . "\n",
    '{"t":100,"u":"bob","ua":"has { brace"}' . "\n",
    '{"t":1,"u":"bob"}   ' . "\n",
    '{"t":1,"u":"bob"}' . "\r\n",
    '  {"t":1,"u":"bob"}' . "\n",
    '{"t":1,"u":"b\\\\"}' . "\n",
    '{"t":1,"": 1,"u":"bob"}' . "\n",
    '{"t":1,"u":"bob","p":"/\\u0022u\\u0022:"}' . "\n",
    '{"t":1,"\\u0075":"bob"}' . "\n",
    '{"t":18446744073709551616,"u":"bob"}' . "\n",
    '{"t":1,"u":"bob","ua":-}' . "\n",
    '{"t":1,"u":"bob","x":1.}' . "\n",
    '{"t":1,"u":"bob","x":.5}' . "\n",
    '{"t":1,"u":"bob","x":+1}' . "\n",
    '{"t":1,"u":"bob","x":TRUE}' . "\n",
    '{"t":1,"u":"bob","x":"a"b"}' . "\n",
);

# made: small seeded mutations of a valid line
srand 1643;
my @alpha = ( '"', ':', ',', '{', '}', ' ', '\\', 'u', '1', '0', 'e', '-', '.', "\t", "\r", '[', ']', 'n', 't', 'a' );
my $base = '{"t":100,"p":"/a","s":200,"ch":"page","u":"bob","h":"x.y","ua":"agent"}';
for ( 1 .. 600 ) {
    my $l = $base;
    for ( 1 .. 1 + int rand 3 ) {
        my $pos = int rand length $l;
        my $op  = int rand 3;
        if    ( $op == 0 ) { substr( $l, $pos, 1 ) = $alpha[ rand @alpha ] }
        elsif ( $op == 1 ) { substr( $l, $pos, 0 ) = $alpha[ rand @alpha ] }
        else               { substr( $l, $pos, 1 ) = '' }
    }
    push @lines, "$l\n";
}

my ( $tested, @differ ) = (0);
for my $line (@lines) {
    next unless $line =~ /"u"\s*:/;    # the prefilter the summary applies first
    $tested++;
    my $fast = StatsFast::_account_fast($line);
    my $mine = $fast || decoded($line);           # what the summary reads
    my ( $got, $want ) = ( view($mine), view( decoded($line) ) );
    next if $got eq $want;
    ( my $show = $line ) =~ s/([^\x20-\x7E])/sprintf '\\x%02X', ord $1/ge;
    push @differ, "$show: reads as $got, the decoder says $want";
}
cmp_ok( $tested, '>', 400, "$tested lines passed the prefilter and were compared" );
is_deeply( \@differ, [], 'the summary reads every line as the decoder does' ) or diag join "\n", @differ;

# the two shapes the review named, by name
for my $case (
    [ 'a number with a leading zero', '{"t":100,"s":0200,"ch":"page","u":"bob"}' . "\n" ],
    [ 'a raw carriage return in a string', '{"t":100,"p":"/a' . "\r" . 'b","ch":"page","u":"bob"}' . "\n" ],
    )
{
    my ( $what, $line ) = @$case;
    ok( !defined decoded($line),                  "$what: the decoder refuses the line" );
    ok( !defined StatsFast::_account_fast($line), "$what: and the fast reader leaves it to the decoder" );
}
for my $line ( '{"t":100,"s":200,"ch":"page","u":"bob"}' . "\n", '{"t":100,"s":0,"ch":"page","u":"bob"}' . "\r\n" ) {
    ok( defined StatsFast::_account_fast($line), 'a plain line (a lone 0 and a CRLF end) is still read by name' );
}

done_testing();
