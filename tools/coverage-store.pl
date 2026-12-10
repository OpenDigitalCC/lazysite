#!/usr/bin/perl
# tools/coverage-store.pl - the per-file coverage store, for tools/coverage-per-file.sh (SM1558).
#
#   perl tools/coverage-store.pl list ROOT TIER...      the test files of the tiers (all measured tiers when
#                                                       none is named), one a line, without the monthly list
#   perl tools/coverage-store.pl plan STORE ROOT TODO   reads test files on stdin (one a line), writes to TODO
#                                                       the files to measure in order (never measured first,
#                                                       then changed; cheapest known first), and prints
#                                                       `CURRENT NEW STALE`: three numbers
#   perl tools/coverage-store.pl save STORE ROOT FILE PART RESULT SECS
#                                                       puts the set PART (a dot file in STORE/sets) and its
#                                                       stamp in place, atomically
#
# The store's layout and what makes a file current are in tools/lib/CoverStore.pm. Exit 0; 2 for a usage error
# or a failed save.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use CoverStore qw(test_files plan save @TIERS);

my ( $cmd, @a ) = @ARGV;
$cmd //= '';
if ( $cmd eq 'list' && @a >= 1 ) {
    my ( $root, @tiers ) = @a;
    for my $t (@tiers) {
        next if grep { $_ eq $t } @TIERS;
        print STDERR "coverage-store: '$t' is not a measured tier\n";
        exit 2;
    }
    print "$_\n" for test_files( $root, @tiers );
    exit 0;
}
if ( $cmd eq 'plan' && @a == 3 ) {
    my ( $store, $root, $todo ) = @a;
    my @files = grep { length } map { chomp; $_ } <STDIN>;
    my $p     = plan( $store, $root, @files );
    open my $out, '>', $todo or do { print STDERR "coverage-store: $todo: $!\n"; exit 2 };
    print {$out} "$_\n" for @{ $p->{todo} };
    close $out or exit 2;
    print scalar @{ $p->{current} }, " $p->{new} $p->{stale}\n";
    exit 0;
}
if ( $cmd eq 'save' && @a == 6 ) {
    my ( $store, $root, $file, $part, $result, $secs ) = @a;
    eval { save( $store, $root, $file, $part, $result, $secs ); 1 } or do { print STDERR "coverage-store: save: $@"; exit 2 };
    exit 0;
}
print STDERR "usage: coverage-store.pl list ROOT [TIER...] | plan STORE ROOT TODO | save STORE ROOT FILE PART RESULT SECS\n";
exit 2;
