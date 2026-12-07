#!/usr/bin/perl
# SM761: THE STORE OF HELD SUBMISSIONS - single-use, expiring, one per address, bounded.
#
# Lazysite::FormVerify, directly:
#   * a token is 256 random bits and the store holds only its hash;
#   * take() uses it ONCE, and a spent, unknown or malformed token finds nothing;
#   * an expired token is reported as expired, removed, and delivers nothing;
#   * peek() changes nothing;
#   * one open hold per (form, address): a second inside the cooldown is refused, one after it
#     replaces the first and the old link stops working;
#   * the store is bounded (entries and entry size);
#   * a store that holds a line that is not a record is a fault, never an empty store.
#
# Fails against the old code: there is no Lazysite::FormVerify.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);
use lib repo_root() . '/lib';
use_ok('Lazysite::FormVerify') or TestHelper::cannot_run('no Lazysite::FormVerify');

sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

my $d = site_tempdir();
make_path("$d/lazysite/forms");
my $F   = "$d/lazysite/forms/verify.jsonl";
my $now = 1_800_000_000;
my %base = ( form => 'eval', key => 'a' x 24, fields => { email => 'ada@example.net' }, ip => '10.0.0.1', page => '/eval', sent => 'abc', now => $now );

my ($t1) = Lazysite::FormVerify::hold( $d, %base );
like( $t1, qr/\A[0-9a-f]{64}\z/, 'a hold returns a 256-bit token' );
unlike( slurp($F), qr/\Q$t1\E/, '  and the store does not hold it' );

my ( $s, $e ) = Lazysite::FormVerify::peek( $d, $t1, $now + 10 );
is( $s, 'ok', 'peek finds it' );
( $s, $e ) = Lazysite::FormVerify::peek( $d, $t1, $now + 10 );
is( $s, 'ok', '  and finds it again: it changed nothing' );

( $s, $e ) = Lazysite::FormVerify::take( $d, $t1, $now + 20 );
is( $s,                  'ok',              'take uses it' );
is( $e->{fields}{email}, 'ada@example.net', '  and returns what was held' );
is( ( Lazysite::FormVerify::take( $d, $t1, $now + 21 ) )[0], 'unknown', 'a second take finds nothing: single use' );
is( ( Lazysite::FormVerify::take( $d, 'a' x 64, $now ) )[0], 'unknown', 'a guess finds nothing' );
is( ( Lazysite::FormVerify::take( $d, 'short', $now ) )[0], 'unknown', 'a malformed token finds nothing' );

# Expiry.
my ($t2) = Lazysite::FormVerify::hold( $d, %base, hours => 1 );
is( ( Lazysite::FormVerify::peek( $d, $t2, $now + 3599 ) )[0], 'ok', 'inside its hour it is good' );
is( ( Lazysite::FormVerify::take( $d, $t2, $now + 3601 ) )[0], 'expired', 'after it, it is expired' );
is( ( Lazysite::FormVerify::take( $d, $t2, $now + 3602 ) )[0], 'unknown', '  and removed' );

# One open hold per (form, address).
my ($t3) = Lazysite::FormVerify::hold( $d, %base );
my ( $t4, $why ) = Lazysite::FormVerify::hold( $d, %base, now => $now + 60 );
is( $why, 'cooldown', 'a second hold for the same form and address inside the cooldown is refused' );
my ($t5) = Lazysite::FormVerify::hold( $d, %base, now => $now + 700 );
like( $t5, qr/\A[0-9a-f]{64}\z/, 'after the cooldown it is accepted' );
is( ( Lazysite::FormVerify::peek( $d, $t3, $now + 701 ) )[0], 'unknown', '  and the old link stops working' );
my ($t6) = Lazysite::FormVerify::hold( $d, %base, key => 'b' x 24 );
like( $t6, qr/\A[0-9a-f]{64}\z/, 'another address on the same form is its own hold' );

# Bounds.
my ( $big, $bwhy ) = Lazysite::FormVerify::hold( $d, %base, key => 'c' x 24, fields => { message => 'x' x 70000 } );
is( $bwhy, 'too-large', 'a hold over the entry bound is refused' );
{
    my $d2 = site_tempdir();
    make_path("$d2/lazysite/forms");
    open my $fh, '>', "$d2/lazysite/forms/verify.jsonl" or die $!;
    for my $i ( 1 .. Lazysite::FormVerify::max_pending() ) {
        print {$fh} qq({"exp":) . ( $now + 3600 ) . qq(,"fields":{},"form":"eval","h":") . sprintf( '%064x', $i )
            . qq(","key":") . sprintf( '%024x', $i ) . qq(","t":$now}\n);
    }
    close $fh;
    my ( $full, $fwhy ) = Lazysite::FormVerify::hold( $d2, %base, key => 'f' x 24 );
    is( $fwhy, 'full', 'the store holds at most MAX_PENDING' );
    my ($late) = Lazysite::FormVerify::hold( $d2, %base, key => 'f' x 24, now => $now + 25 * 3600 );
    like( $late, qr/\A[0-9a-f]{64}\z/, '  and expired entries make room' );
}

# A fault is not an empty store.
{
    my $d3 = site_tempdir();
    make_path("$d3/lazysite/forms");
    open my $fh, '>', "$d3/lazysite/forms/verify.jsonl" or die $!;
    print {$fh} "garbage\n";
    close $fh;
    my ( $ft, $fwhy ) = Lazysite::FormVerify::hold( $d3, %base );
    is( $fwhy, 'fault', 'a store with a line that is not a record refuses a hold' );
    is( ( Lazysite::FormVerify::take( $d3, 'a' x 64, $now ) )[0], 'fault', '  and a take says it cannot tell' );
}

# restore puts a taken entry back.
my ($t7) = Lazysite::FormVerify::hold( $d, %base, key => 'd' x 24 );
my ( undef, $taken ) = Lazysite::FormVerify::take( $d, $t7, $now + 5 );
is( ( Lazysite::FormVerify::peek( $d, $t7, $now + 6 ) )[0], 'unknown', 'a taken hold is gone' );
Lazysite::FormVerify::restore( $d, $taken );
is( ( Lazysite::FormVerify::peek( $d, $t7, $now + 7 ) )[0], 'ok', '  and restore brings the same link back' );

done_testing;
