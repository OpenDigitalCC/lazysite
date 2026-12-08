#!/usr/bin/perl
# tools/coverage-extract.pl - one Devel::Cover database to the set of items it covers (SM1549).
#
#   perl tools/coverage-extract.pl DB OUT.tsv [ROOT]
#
# Writes OUT.tsv, one row per covered item, `kind source item`:
#   kind    line or branch
#   source  the production file, relative to ROOT (default: the current directory); a file outside
#           ROOT, under t/ or under tmp/ is not production code and is left out
#   item    the line number (kind line), or `line:direction` (kind branch; direction is the index of the
#           branch arm that ran, 0 for the true arm of an `if`, 1 for the false arm)
# Rows are sorted and unique. tools/coverage-per-file.sh calls this once per test file and then deletes
# the database; tools/coverage-unique.pl reads the sets. Exit 0; 2 for a usage error or an unreadable DB.
use strict;
use warnings;
use Cwd qw(abs_path getcwd);

my ( $dbdir, $out, $root ) = @ARGV;
if ( !defined $dbdir || !defined $out || @ARGV > 3 ) {
    print STDERR "usage: coverage-extract.pl DB OUT.tsv [ROOT]\n";
    exit 2;
}
if ( !-d $dbdir ) {
    print STDERR "coverage-extract: no database $dbdir\n";
    exit 2;
}
$root = abs_path( $root // getcwd() );
require Devel::Cover::DB;

my $db = Devel::Cover::DB->new( db => $dbdir );
# One run per perl process is in the database until cover merges them: do what cover(1) does first.
$db = $db->merge_runs;
my %set;
my $cover = eval { $db->cover };
if ( !$cover ) {
# An empty database (a test that ran no production code) has nothing covered: an empty set.
    $cover = undef;
}

sub production {
    my ($file) = @_;
    my $abs    = $file =~ m{^/} ? $file : "$root/$file";
    my $real   = abs_path($abs) // $abs;
    return unless index( $real, "$root/" ) == 0;
    my $rel = substr( $real, length($root) + 1 );
    return if $rel =~ m{^(?:t|tmp|cover_db)/};
    return $rel;
}

if ($cover) {
    for my $file ( $cover->items ) {
        my $rel = production($file) or next;
        my $f   = $cover->file($file);
        if ( my $s = $f->statement ) {
            for my $line ( $s->items ) {
                my $locs = $s->location($line) or next;
                for my $l (@$locs) {
                    next unless $l->covered;
                    $set{"line\t$rel\t$line"} = 1;
                    last;
                }
            }
        }
        if ( my $b = $f->branch ) {
            for my $line ( $b->items ) {
                my $locs = $b->location($line) or next;
                for my $l (@$locs) {
                    my $n = $l->total;
                    for my $i ( 0 .. $n - 1 ) {
                        $set{"branch\t$rel\t$line:$i"} = 1 if $l->covered($i);
                    }
                }
            }
        }
    }
}

open my $fh, '>', $out or do { print STDERR "coverage-extract: $out: $!\n"; exit 2 };
for my $k ( sort { _key($a) cmp _key($b) } keys %set ) { print {$fh} "$k\n" }
close $fh or exit 2;
exit 0;

# Sort by kind, file, then the line as a number.
sub _key {
    my ( $kind, $src, $item ) = split /\t/, $_[0];
    my ($n) = $item =~ /^(\d+)/;
    return sprintf( '%s %s %09d %s', $kind, $src, $n, $item );
}
