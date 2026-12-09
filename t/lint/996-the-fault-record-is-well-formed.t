#!/usr/bin/perl
# SM1557: docs/reliability/faults.tsv is the record `test-history.pl report-faults` reads. It is
# tab-separated with the header `id date kind caught_by note`; every row has those five columns, an
# id that is an n-number, an SM number or an r-number (optionally with a lower-case suffix) and is
# unique, a date YYYY-MM-DD, a kind of product, test or host, a note, and a caught_by that is
# `field` or a test file that exists. A host fault has no test to name and is not recorded here
# with one that does not exist: it is left out.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
my $path = "$root/docs/reliability/faults.tsv";
open my $in, '<', $path or do { fail("$path: $!"); done_testing(); exit 1 };
my @lines = <$in>;
close $in;
chomp @lines;

is( $lines[0], join( "\t", qw(id date kind caught_by note) ), 'the header names the five columns' );
my ( %seen, @bad );
for my $i ( 1 .. $#lines ) {
    next unless length $lines[$i];
    my @f = split /\t/, $lines[$i], -1;
    my $n = $i + 1;
    if ( @f != 5 ) { push @bad, "line $n: " . scalar(@f) . " columns, not 5"; next }
    my ( $id, $date, $kind, $by, $note ) = @f;
    push @bad, "line $n: id '$id' is not an n-number, SM number or r-number" unless $id =~ /^(?:n\d+|SM\d+|r\d+)(?:-[a-z]+)?$/;
    push @bad, "line $n: id '$id' is repeated" if $seen{$id}++;
    push @bad, "line $n: date '$date' is not YYYY-MM-DD" unless $date =~ /^\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])$/;
    push @bad, "line $n: kind '$kind' is not product, test or host" unless $kind =~ /^(?:product|test|host)$/;
    push @bad, "line $n: the note is empty" unless length $note;
    if ( $by ne 'field' && !( $by =~ m{^t/[^\s]+\.t$} && -f "$root/$by" ) ) {
        push @bad, "line $n: caught_by '$by' is neither 'field' nor a test file that exists";
    }
}
is_deeply( \@bad, [], 'every row has five columns, a unique id, a date, a kind, a note and a caught_by that is field or an existing test' )
    or diag( join "\n", @bad );
cmp_ok( scalar( keys %seen ), '>', 0, 'the record holds at least one fault' );

done_testing();
