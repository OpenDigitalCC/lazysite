#!/usr/bin/perl
# SM1662: A LOG LINE IS ONE LINE, WHATEVER ITS VALUES CARRY.
#
# log_event writes `key=value` extras after the message. A value can hold what a
# caller sent (a handler's death text, a name, a path), and a newline in it began
# a line of its own, one a reader of the log or of the syslog copy takes for the
# engine's. Every control character in an extra's value (the C0 range and DEL)
# is now a space, and a value is held to 1000 characters, cut and ended with
# three dots. The key and the message are the engine's own words and are left.
#
# Run as a subprocess in each format, with the syslog test seam
# (LAZYSITE_SYSLOG_DUMP), so the error stream and the second sink are both read.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
my $tmp  = tempdir( CLEANUP => 1 );

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

# Log one event with the extras in a script, in the format asked; return what
# reached the error stream and the syslog dump.
sub logged {
    my ( $format, $code ) = @_;
    my $script = "$tmp/probe-$format.pl";
    my $dump   = "$tmp/dump-$format";
    unlink $dump;
    spit( $script, "use strict; use warnings; use lib '$root/lib'; use Lazysite::Util;\n$code\n" );
    local $ENV{LAZYSITE_LOG_FORMAT}          = $format;
    local $ENV{LAZYSITE_LOG_LEVEL}           = 'DEBUG';
    local $ENV{LAZYSITE_SYSLOG_DUMP}         = $dump;
    local $ENV{LAZYSITE_FORWARD_DIAGNOSTICS} = 1;
    my $err = "$tmp/err-$format";
    system("$^X $script 2>$err");
    return ( slurp($err), slurp($dump) );
}

subtest 'a newline or any control character in a value becomes a space; the line stays one line' => sub {
    my $code = q{Lazysite::Util::log_event( 'WARN', 'ctx', 'a thing happened', why => "first\nERROR [x] forged\r\nthird\x00\x01\x1b[31m\x7f end", other => "tab\there" );};
    for my $format (qw(text json)) {
        my ( $err, $dump ) = logged( $format, $code );
        my @lines = grep { length } split /\n/, $err;
        is( scalar(@lines), 1, "$format: one line in the error stream" ) or diag $err;
        unlike( $err, qr/[\x00-\x09\x0b-\x1f\x7f]/, "$format: no control character in it but the line's own newline" );
        like( $err, qr/forged/, "$format: the words of the value are kept" );
        my @dl = grep { length } split /\n/, $dump;
        is( scalar(@dl), 1, "$format: one line in the syslog copy" ) or diag $dump;
        unlike( $dump, qr/[\x00-\x09\x0b-\x1f\x7f]/, "$format: no control character in that either" );
    }
    my ($err) = logged( 'text', $code );
    like( $err, qr/why=first ERROR \[x\] forged {2}third {3}\[31m {2}end other=tab here|other=tab here why=first ERROR \[x\] forged {2}third {3}\[31m {2}end/, 'text: each control character is one space' );
};

subtest 'a value is held to 1000 characters, and says so' => sub {
    my $code = q{Lazysite::Util::log_event( 'WARN', 'ctx', 'long', why => ( 'a' x 5000 ), short => ( 'b' x 1000 ), edge => ( 'c' x 1001 ) );};
    my ($err)   = logged( 'text', $code );
    my ($why)   = $err =~ /why=(a+\.*)/;
    my ($short) = $err =~ /short=(b+\.*)/;
    my ($edge)  = $err =~ /edge=(c+\.*)/;
    is( length $why,   1003, 'a value of 5000 characters is 1000 and three dots' );
    is( length $short, 1000, 'a value of exactly 1000 is as it was' );
    is( length $edge,  1003, 'and 1001 is cut' );
    my ($jerr) = logged( 'json', $code );
    my ($jwhy) = $jerr =~ /"why":"(a+\.*)"/;
    is( length $jwhy, 1003, 'json: the same bound' );
};

subtest 'an undefined value, a number and a short value are as they were' => sub {
    my $code = q{Lazysite::Util::log_event( 'INFO', 'ctx', 'plain', n => 42, u => undef, w => 'two words', p => '/a/b.pl' );};
    my ($err) = logged( 'text', $code );
    like( $err, qr/\bn=42\b/,        'a number' );
    like( $err, qr/\bw=two words\b/, 'a value with a space' );
    like( $err, qr{\bp=/a/b\.pl\b},  'a path' );
    like( $err, qr/\bu=(?:\s|$)/,    'an undefined value is empty' );
};

done_testing();
