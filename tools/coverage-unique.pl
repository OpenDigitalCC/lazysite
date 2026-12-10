#!/usr/bin/perl
# tools/coverage-unique.pl - rank the test files by what only they cover, from the coverage store (SM1549, SM1558).
#
#   perl tools/coverage-unique.pl [--siblings] [--dir t/unit/manager] [--root ROOT] STORE
#
# STORE is where tools/coverage-per-file.sh keeps the sets (STORE/sets/*.tsv, one row per covered item: `kind
# source item`, kind line or branch, and a stamp beside each: tools/lib/CoverStore.pm). Only CURRENT sets are
# ranked: a set whose test file or any source in it has changed since it was measured (the hashes of ROOT, default
# the checkout this script is in), or that has no whole stamp, is never used.
#
# The first line is a header, `# ...`: how many test files are measured and current, how many are stale, and how
# many are not yet measured, in all and for each tier (unit, tools, integration, journey, smoke; lint is not
# measured). Then one TSV row per ranked test file, fewest unique lines first (then fewest unique branches, then
# name):
#
#   file  lines  branches  unique_lines  unique_branches  result  secs
#
# lines and branches are what the file covers; UNIQUE means no other ranked test file's set holds the item.
# result and secs are the stamp's. The file name is the set's name with __ as / (t__unit__a.t.tsv is t/unit/a.t).
# Pure Perl; needs no Devel::Cover.
#
# --dir D limits the ranking to the test files under D (the files of one directory, the candidates SM1558 looks
# for being siblings): unique then means no other file of D covers it. The header says whether D is COMPLETE
# (every file current, none stale or not yet measured); a ranking of a directory that is not complete is partial.
# --siblings adds an eighth column, `covered_by`, for a file with no unique coverage: the file in the SAME
# directory whose set holds every item of this one (the smallest such set; `-` when none, and for a file
# that covered nothing). tools/suite-prune.pl reads it to suggest a merge. A file with unique coverage
# has `-`.
# Exit 0; 2 for a usage error, a STORE with no sets directory, or a --dir with no test files.
use strict;
use warnings;
use Cwd qw(abs_path);
use FindBin;
use lib "$FindBin::Bin/lib";
use CoverStore qw(test_files file_state tier_of @TIERS);

my ( $siblings, $only, $root ) = ( 0, undef, abs_path("$FindBin::Bin/..") );
while ( @ARGV && $ARGV[0] =~ /^--/ ) {
    my $o = shift @ARGV;
    if    ( $o eq '--siblings' )      { $siblings = 1 }
    elsif ( $o eq '--dir' && @ARGV )  { $only     = shift @ARGV }
    elsif ( $o eq '--root' && @ARGV ) { $root     = abs_path( shift @ARGV ) }
    else                              { @ARGV     = (); $root = undef }
}
my $dir = shift @ARGV;
if ( !defined $dir || @ARGV || !defined $root ) {
    print STDERR "usage: coverage-unique.pl [--siblings] [--dir t/unit/manager] [--root ROOT] STORE\n";
    exit 2;
}
if ( !-d "$dir/sets" ) {
    print STDERR "coverage-unique: no sets in $dir/sets\n";
    exit 2;
}

# Every test file that is measured, by state.
my @universe = test_files($root);
if ( defined $only ) {
    $only =~ s{/+$}{};
    @universe = grep { index( $_, "$only/" ) == 0 } @universe;
    if ( !@universe ) {
        print STDERR "coverage-unique: no test files under $only\n";
        exit 2;
    }
}
my ( %cache, %state, %stamp, %count );
for my $f (@universe) {
    my ( $s, $st ) = file_state( $dir, $root, $f, \%cache );
    $state{$f} = $s;
    $stamp{$f} = $st;
    $count{ tier_of($f) }{$s}++;
    $count{''}{$s}++;
}

sub counts {
    my ($t) = @_;
    return sprintf '%d current, %d stale, %d not measured', map { $count{$t}{$_} // 0 } qw(current stale new);
}
my $all      = $count{''};
my $complete = ( ( $all->{stale} // 0 ) + ( $all->{new} // 0 ) ) == 0 ? 'yes' : 'no';
my $head = sprintf '# coverage store: %d of %d test files measured and current, %d stale, %d not yet measured',
    $all->{current} // 0, scalar(@universe), $all->{stale} // 0, $all->{new} // 0;
if ( defined $only ) { $head = "# $only: " . counts('') . '; complete: ' . $complete }
else {
    my @t = grep { $count{$_} } @TIERS;
    $head .= ' (' . join( '; ', map { "$_: " . counts($_) } @t ) . ')' if @t;
}
print "$head\n";

my ( %items, %holders );    # file => { item => 1 }; item => number of files holding it
for my $f ( grep { $state{$_} eq 'current' } @universe ) {
    my $s = "$dir/sets/" . CoverStore::id_of($f) . '.tsv';
    open my $in, '<', $s or do { print STDERR "coverage-unique: $s: $!\n"; exit 2 };
    while ( my $l = <$in> ) {
        chomp $l;
        next unless $l =~ /^(line|branch)\t[^\t]+\t[^\t]+$/;
        next if $items{$f}{$l}++;
        $holders{$l}++;
    }
    close $in;
    $items{$f} ||= {};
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
    my $st = $stamp{$f};
    my @row = ( $f, @n{qw(line branch uline ubranch)}, $st->{result} // '-', $st->{secs} // '-' );
    push @row, ( $n{uline} || $n{ubranch} ) ? '-' : covered_by($f) if $siblings;
    push @rows, \@row;
}
for my $r ( sort { $a->[3] <=> $b->[3] || $a->[4] <=> $b->[4] || $a->[0] cmp $b->[0] } @rows ) {
    print join( "\t", @{$r} ), "\n";
}
exit 0;
