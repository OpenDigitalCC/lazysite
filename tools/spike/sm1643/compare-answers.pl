#!/usr/bin/perl
# SM1643: compare the answers two bench runs saved (DIR/answers/*.json, each already stripped
# of the clock and the work counters by bench.pl).
#
#   compare-answers.pl DIR_A DIR_B
#
# For each answer both runs hold: SAME, or DIFFERENT with the first path where they differ.
# What is allowed to differ is the order of trails within a day and the log size a partial
# answer reports (neither of which a bench answer carries once it is whole).
use strict;
use warnings;
use JSON::PP ();

my ( $dir_a, $dir_b ) = @ARGV;
defined $dir_b or die "usage: compare-answers.pl DIR_A DIR_B\n";
my $json = JSON::PP->new->canonical;

sub load {
    my ($p) = @_;
    open my $fh, '<', $p or die "$p: $!\n";
    local $/;
    my $v = JSON::PP::decode_json(<$fh>);
    close $fh;
    return norm($v);
}

sub norm {
    my ($v) = @_;
    if ( ref $v eq 'HASH' ) {
        $v->{trails} = [ sort { $json->encode($a) cmp $json->encode($b) } @{ $v->{trails} } ] if ref $v->{trails} eq 'ARRAY';
        norm($_) for values %$v;
    }
    elsif ( ref $v eq 'ARRAY' ) { norm($_) for @$v }
    return $v;
}

sub first_diff {
    my ( $x, $y, $path ) = @_;
    if ( ref $x ne ref $y ) { return "$path (type)" }
    if ( ref $x eq 'HASH' ) {
        for my $k ( sort { $a cmp $b } keys %{ { %$x, %$y } } ) {
            return "$path/$k (missing on one side)" unless exists $x->{$k} && exists $y->{$k};
            my $d = first_diff( $x->{$k}, $y->{$k}, "$path/$k" );
            return $d if defined $d;
        }
        return undef;
    }
    if ( ref $x eq 'ARRAY' ) {
        return "$path (length " . @$x . ' vs ' . @$y . ')' if @$x != @$y;
        for my $i ( 0 .. $#$x ) {
            my $d = first_diff( $x->[$i], $y->[$i], "$path\[$i]" );
            return $d if defined $d;
        }
        return undef;
    }
    return ( ( $x // 'null' ) eq ( $y // 'null' ) ) ? undef : "$path ($x vs $y)";
}

my %names;
for my $d ( $dir_a, $dir_b ) { $names{$_}++ for map { ( $_ =~ m{([^/]+)\.json\z} )[0] } glob("$d/answers/*.json") }
my ( $same, $diff, $only ) = ( 0, 0, 0 );
for my $n ( sort keys %names ) {
    if ( $names{$n} < 2 ) { print "ONLY ONE RUN HAS  $n\n"; $only++; next }
    my $d = first_diff( load("$dir_a/answers/$n.json"), load("$dir_b/answers/$n.json"), '' );
    if   ( defined $d ) { print "DIFFERENT         $n   first at $d\n"; $diff++ }
    else                { print "SAME              $n\n";               $same++ }
}
print "same $same, different $diff, in one run only $only\n";
exit( $diff || $only ? 1 : 0 );
