#!/usr/bin/perl
# tools/coverage-unique.pl - rank the test files by what only they cover (SM1549).
#
#   perl tools/coverage-unique.pl [--siblings] DIR
#
# Reads DIR/sets/*.tsv, the sets tools/coverage-per-file.sh wrote (one row per covered item: `kind source
# item`, kind line or branch), and DIR/status.tsv (`file result secs`) when it is there. Prints one TSV row
# per test file, fewest unique lines first (then fewest unique branches, then name):
#
#   file  lines  branches  unique_lines  unique_branches  result  secs
#
# lines and branches are what the file covers; UNIQUE means no other test file's set holds the item. The
# file name is the set's name with __ as / (t__unit__a.t.tsv is t/unit/a.t). result and secs are `-` when
# status.tsv has no row for the file. No header row. Pure Perl; needs no Devel::Cover.
#
# --siblings adds an eighth column, `covered_by`, for a file with no unique coverage: the file in the SAME
# directory whose set holds every item of this one (the smallest such set; `-` when none, and for a file
# that covered nothing). tools/suite-prune.pl reads it to suggest a merge. A file with unique coverage
# has `-`.
# Exit 0; 2 for a usage error or a DIR with no sets.
use strict;
use warnings;

my $siblings = 0;
if ( @ARGV && $ARGV[0] eq '--siblings' ) { $siblings = 1; shift @ARGV }
my $dir = shift @ARGV;
if ( !defined $dir || @ARGV ) {
    print STDERR "usage: coverage-unique.pl [--siblings] DIR\n";
    exit 2;
}
my @sets = sort glob("$dir/sets/*.tsv");
if ( !@sets ) {
    print STDERR "coverage-unique: no sets in $dir/sets\n";
    exit 2;
}

my ( %items, %holders );    # file => { item => 1 }; item => number of files holding it
for my $s (@sets) {
    ( my $name = $s ) =~ s{.*/}{};
    $name             =~ s/\.tsv$//;
    $name             =~ s{__}{/}g;
    open my $in, '<', $s or do { print STDERR "coverage-unique: $s: $!\n"; exit 2 };
    while ( my $l = <$in> ) {
        chomp $l;
        next unless $l =~ /^(line|branch)\t[^\t]+\t[^\t]+$/;
        next if $items{$name}{$l}++;
        $holders{$l}++;
    }
    close $in;
    $items{$name} ||= {};
}

my %status;
if ( open my $st, '<', "$dir/status.tsv" ) {
    while ( my $l = <$st> ) {
        chomp $l;
        my ( $f, $r, $secs ) = split /\t/, $l;
        $status{$f} = [ $r // '-', $secs // '-' ] if defined $f;
    }
    close $st;
}

sub dir_of { my ($f) = @_; ( my $d = $f ) =~ s{[^/]*$}{}; return $d }

# The same-directory file whose set holds all of FILE's items.
sub covered_by {
    my ($f) = @_;
    my @mine = keys %{ $items{$f} };
    return '-' unless @mine;
    my $d = dir_of($f);
    my ( $best, $best_n );
    for my $g ( sort keys %items ) {
        next if $g eq $f || dir_of($g) ne $d;
        my $n = keys %{ $items{$g} };
        next if $n < @mine;
        next if defined $best && $n >= $best_n;
        next if grep { !$items{$g}{$_} } @mine;
        ( $best, $best_n ) = ( $g, $n );
    }
    return defined $best ? $best : '-';
}

my @rows;
for my $f ( keys %items ) {
    my %n = ( line => 0, branch => 0, uline => 0, ubranch => 0 );
    for my $k ( keys %{ $items{$f} } ) {
        my ($kind) = $k =~ /^(\w+)/;
        $n{$kind}++;
        $n{ 'u' . $kind }++ if $holders{$k} == 1;
    }
    my @row = ( $f, @n{qw(line branch uline ubranch)}, @{ $status{$f} // [ '-', '-' ] } );
    push @row, ( $n{uline} || $n{ubranch} ) ? '-' : covered_by($f) if $siblings;
    push @rows, \@row;
}
for my $r ( sort { $a->[3] <=> $b->[3] || $a->[4] <=> $b->[4] || $a->[0] cmp $b->[0] } @rows ) {
    print join( "\t", @{$r} ), "\n";
}
exit 0;
