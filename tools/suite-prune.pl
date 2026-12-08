#!/usr/bin/perl
# tools/suite-prune.pl - the release manager's list of test files that may go (SM1549). Reading only.
#
#   perl tools/suite-prune.pl [--days 60] [--unique FILE] [--store DIR]
#
# Joins the newest unique-coverage TSV (tools/coverage-remote.sh keeps them as tmp/coverage-unique/COMMIT12.tsv
# in the main checkout; LAZYSITE_COVERAGE_UNIQUE names another directory; --unique names one file) with the
# test history (tools/test-history.pl: failures within DAYS, mean seconds). The unique-coverage rows are
# tools/coverage-unique.pl's: `file lines branches unique_lines unique_branches result secs [covered_by]`.
# NOTHING IS REMOVED BY THIS: the list goes to the release manager, who rules on each file.
#
# Four sections:
#   candidates       no unique line and no unique branch, no fail or timeout in DAYS days, not a lint, and not
#                    a timing, load, concurrency or integration file. Each has a suggested action and why:
#                      merge    a file in the same directory covers every item of this one (covered_by)
#                      monthly  it costs MONTHLY_SECS seconds or more (or its time is unknown): run it once
#                               a month (t/tiers/monthly.list) rather than every night
#                      delete   it is cheap and covers nothing the others do not, or covers no production code
#   kept on risk     the same zero unique coverage, but a file by path or name of t/integration/, bench, load,
#                    concurr, race, lock, timing, timeout or parallel: it can guard an ordering or a
#                    concurrency path that line coverage cannot see. NEVER proposed for deletion.
#   lints            every t/lint/ file, with its mean seconds and last failure: the question is "does the
#                    fact it pins still matter", not coverage.
#   no history       files with zero unique coverage and no row in the test history, so their case cannot
#                    be judged until the history has them.
# A file with zero unique coverage that failed in DAYS days, or whose own coverage run did not pass, is
# not listed; the header counts them.
# Exit 0; 2 for a usage error or no unique-coverage file.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use TestHistory::Store;

my $MONTHLY_SECS = 10;
my $RISK = qr{(^t/integration/|bench|load|concurr|race|lock|timing|timeout|parallel)}ix;

my ( $days, $unique, $store ) = (60);
my @args = @ARGV;
while (@args) {
    my $o = shift @args;
    if    ( $o eq '--days' )   { $days = shift @args }
    elsif ( $o eq '--unique' ) { $unique = shift @args }
    elsif ( $o eq '--store' )  { $store = shift @args }
    else                       { usage() }
}
usage() unless defined $days && $days =~ /^[1-9]\d*$/;

sub usage {
    print STDERR "usage: suite-prune.pl [--days 60] [--unique FILE] [--store DIR]\n";
    exit 2;
}

# The newest unique-coverage file.
if ( !defined $unique ) {
    my $d = $ENV{LAZYSITE_COVERAGE_UNIQUE};
    if ( !defined $d || !length $d ) {
        my $common = `git -C "$FindBin::Bin" rev-parse --path-format=absolute --git-common-dir 2>/dev/null`;
        if ( !$? && defined $common ) {
            chomp $common;
            $common =~ s{/[^/]+/?$}{};
            $d = "$common/tmp/coverage-unique";
        }
    }
    my @all = defined $d ? sort { ( stat $b )[9] <=> ( stat $a )[9] || $b cmp $a } glob("$d/*.tsv") : ();
    $unique = $all[0];
    if ( !defined $unique ) {
        print STDERR 'suite-prune: no unique-coverage file' . ( defined $d ? " in $d" : '' ) . " (tools/coverage-remote.sh makes one)\n";
        exit 2;
    }
}
open my $in, '<', $unique or do { print STDERR "suite-prune: $unique: $!\n"; exit 2 };
my @rows;
while ( my $l = <$in> ) {
    chomp $l;
    my @f = split /\t/, $l, -1;
    next unless @f >= 7 && $f[3] =~ /^\d+$/ && $f[4] =~ /^\d+$/;
    push @rows,
        {
        file   => $f[0], lines => $f[1], branches   => $f[2], ul => $f[3], ub => $f[4],
        result => $f[5], secs  => $f[6], covered_by => $f[7] // '-'
        };
}
close $in;

# The history: per file, any row, failures within DAYS, the last failure at all, mean seconds.
$store //= TestHistory::Store::default_dir();
my ( %seen, %bad, %last_bad, %sum, %timed, %runs );
if ( defined $store ) {
    my $cut = TestHistory::Store::now() - $days * 86400;
    TestHistory::Store::each_row(
        $store, undef,
        sub {
            my ($r) = @_;
            my $f = $r->{file};
            $seen{$f}++;
            $runs{$f}++;
            my $bad = $r->{result} eq 'fail' || $r->{result} eq 'timeout';
            if ($bad) {
                $last_bad{$f} = $r->{ts} if !defined $last_bad{$f} || $r->{ts} gt $last_bad{$f};
                my $e = TestHistory::Store::epoch( $r->{ts} );
                $bad{$f}++ if defined $e && $e >= $cut;
            }
            if ( $r->{result} ne 'skip' && $r->{secs} =~ /^\d+(?:\.\d+)?$/ ) { $sum{$f} += $r->{secs}; $timed{$f}++ }
        }
    );
}
sub mean      { my ($f) = @_; return $timed{$f} ? $sum{$f} / $timed{$f}   : undef }
sub secs_text { my ($m) = @_; return defined $m ? sprintf( '%.1f s', $m ) : 'time unknown' }

my ( @cand, @risk, @lint, @nohist, $failed, $notpassed );
for my $r ( sort { $a->{file} cmp $b->{file} } @rows ) {
    my $f = $r->{file};
    if ( $f =~ m{^t/lint/} ) { push @lint, $r; next }
    next if $r->{ul} || $r->{ub};
    if ( $f =~ $RISK )                    { push @risk, $r;   next }
    if ( !$seen{$f} )                     { push @nohist, $r; next }
    if ( $bad{$f} )                       { $failed++;        next }
    if ( $r->{result} !~ /^(?:pass|-)$/ ) { $notpassed++;     next }
    push @cand, $r;
}

print "suite-prune: unique coverage $unique ($days-day failure window; history " . ( defined $store ? $store : 'none' ) . ")\n";
printf "%d test files in the unique-coverage run; %d with no unique coverage outside t/lint/\n", scalar @rows,
    scalar( grep { !( $_->{ul} || $_->{ub} ) && $_->{file} !~ m{^t/lint/} } @rows );
printf "not listed: %d failed in the window, %d whose own coverage run did not pass\n", $failed // 0, $notpassed // 0;

printf "\n== candidates (%d): no unique coverage, no failure in %d days ==\n", scalar @cand, $days;
for my $r (@cand) {
    my $f = $r->{file};
    my $m = mean($f);
    my ( $act, $why );
    if ( $r->{covered_by} ne '-' && dir_of( $r->{covered_by} ) eq dir_of($f) ) {
        ( $act, $why ) = ( 'merge', "$r->{covered_by} in the same directory covers every line and branch of it" );
    }
    elsif ( $r->{lines} + $r->{branches} == 0 ) {
        ( $act, $why ) = ( 'delete', 'it covers no production code' );
    }
    elsif ( !defined $m || $m >= $MONTHLY_SECS ) {
        ( $act, $why ) = ( 'monthly', defined $m ? sprintf( 'it costs %.1f s a run and the other files reach all its code', $m ) : 'its time is unknown, so it is not deleted' );
    }
    else {
        ( $act, $why ) = ( 'delete', sprintf( 'cheap (%.1f s) and the other files reach all its code', $m ) );
    }
    printf "%-70s %-8s %s  [%s, %d runs]\n", $f, $act, $why, secs_text($m), $runs{$f} // 0;
}

printf "\n== kept on risk (%d): no unique coverage, but a timing, load, concurrency or integration file; never deleted on coverage ==\n", scalar @risk;
for my $r (@risk) {
    my $f     = $r->{file};
    my ($why) = $f =~ $RISK;
    $why = 'integration' if $f =~ m{^t/integration/};
    printf "%-70s kept     matches '%s'  [%s, %d runs, %s]\n", $f, lc( $why // '' ), secs_text( mean($f) ), $runs{$f} // 0, $bad{$f} ? "$bad{$f} failures in $days days" : 'no failure in the window';
}

printf "\n== lints (%d): judge each on whether the fact it pins still matters ==\n", scalar @lint;
for my $r (@lint) {
    my $f = $r->{file};
    my $last = defined $last_bad{$f} ? 'last failure ' . substr( $last_bad{$f}, 0, 10 ) : ( $seen{$f} ? 'no failure recorded' : 'no history' );
    printf "%-70s %-11s %s  [unique lines %d, branches %d]\n", $f, secs_text( mean($f) ), $last, $r->{ul}, $r->{ub};
}

printf "\n== no history (%d): no unique coverage and no row in the test history, so the case cannot be judged ==\n", scalar @nohist;
printf "%s\n", $_->{file} for @nohist;
exit 0;

sub dir_of { my ($f) = @_; ( my $d = $f ) =~ s{[^/]*$}{}; return $d }
