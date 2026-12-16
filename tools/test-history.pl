#!/usr/bin/perl
# tools/test-history.pl - the test history: what each test file did in each whole-suite run (SM1548).
#
#   perl tools/test-history.pl never-failed DAYS      files that ran in the last DAYS days and never failed
#   perl tools/test-history.pl failures [DAYS]        files that failed (default 30 days): how often, which commits
#   perl tools/test-history.pl slowest [N]            the N slowest files (default 20), by mean wall seconds
#   perl tools/test-history.pl flaky [DAYS]           files that failed and then passed on the SAME commit
#   perl tools/test-history.pl file PATH              one file's own record, run by run
#   perl tools/test-history.pl map-faults [DAYS]      files that failed in a full run on a commit whose handoff selection did not include them (SM1550)
#   perl tools/test-history.pl report-faults --month YYYY-MM [--faults FILE]
#                                                     faults found per CPU-hour, per tier, for one month (SM1557)
#
#   perl tools/test-history.pl record-log --kind KIND --host HOST --commit SHA [--ts ISO] LOG
#                                                     rows from a prove log that came back from the build
#                                                     machine (build-log); LOG '-' reads standard input
#   perl tools/test-history.pl tier-evidence --repo DIR --target SHA --since REF LIST...
#                                                     the files named in the tier lists (t/tiers/NAME.list) that
#                                                     have no pass on a commit between REF and SHA (n1005)
#   perl tools/test-history.pl prune                  drop rows older than 180 days
#
# map-faults reads the selections a handoff keeps beside the rows (selections/COMMIT.txt: the branch, the
# commit, and each file it ran). A row that failed on a commit with a selection that lacks the file is a
# fault in the map (tools/precheck-areas.pl): `map fault: FILE failed on SHA (BRANCH); the selection reached
# N files and not this one`. Reading only.
#
# tier-evidence is what a stable cut asks of the nightly: for each file of the lists (one path a line,
# `#` comments, blank lines) a row with result `pass` whose commit is an ancestor-or-equal of SHA and a
# descendant-or-equal of REF in the git repository DIR. It prints `no pass: FILE (since REF)` for each file
# without one and `tier evidence: N of M files passed since REF`; exit 0 when every file has evidence, 1 when
# one lacks it, 2 for a usage error. A row whose commit git does not know is no evidence. Reading only.
# The store is one TSV a month under tmp/test-history/ of the main checkout (LAZYSITE_TEST_HISTORY, or
# --store DIR, names another); a row is `ts kind host commit file result tests secs` (see
# tools/lib/TestHistory/Store.pm). The runners write it: tools/suite.sh, the release gate, tools/precheck.sh
# and tools/handoff.sh through prove's `--formatter TestHistory`; the build machine's runs through
# `record-log`, because build-run is not lazysite's. Rows are kept 180 days (LAZYSITE_TEST_HISTORY_DAYS).
# report-faults divides the faults the suite found by the CPU-hours it spent. CPU-hours are the summed wall
# seconds of each file's rows in the month, per tier (a file's tier is its top directory under t/; a row
# that is not under t/, as a soak or deb run may be, is its own first path part). Faults are the rows of
# docs/reliability/faults.tsv (--faults names another) dated in the month with kind product and a caught_by
# that is a test file; `field` finds are counted apart. Reading only.
# A time unknown is "-". Output is plain text. Exit 0; 2 for a usage error or no store.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use TestHistory::Store;
use TestHistory::Log;

my @args = @ARGV;
my $dir;
if ( @args >= 2 && $args[0] eq '--store' ) { ( undef, $dir ) = splice @args, 0, 2 }
my $cmd = shift @args // '';

sub usage {
    print STDERR "usage: test-history.pl [--store DIR] never-failed DAYS | failures [DAYS] | slowest [N] | flaky [DAYS] | map-faults [DAYS] | file PATH\n"
        . "       test-history.pl [--store DIR] report-faults --month YYYY-MM [--faults FILE]\n"
        . "       test-history.pl [--store DIR] record-log --kind KIND --host HOST --commit SHA [--ts ISO] LOG | prune\n"
        . "       test-history.pl [--store DIR] tier-evidence --repo DIR --target SHA --since REF LIST...\n";
    exit 2;
}

sub number {
    my ( $v, $default ) = @_;
    return $default unless defined $v;
    usage()         unless $v =~ /^[1-9]\d*$/;
    return $v;
}

$dir //= TestHistory::Store::default_dir();
if ( !defined $dir ) {
    print STDERR "test-history: no store: not in a git checkout and LAZYSITE_TEST_HISTORY is not set\n";
    exit 2;
}

if ( $cmd eq 'record-log' ) {
    record_log();
}
elsif ( $cmd eq 'prune' ) {
    my $n = TestHistory::Store::prune($dir);
    print "pruned $n rows older than " . TestHistory::Store::keep_days() . " days from $dir\n";
}
elsif ( $cmd eq 'never-failed' ) { usage() unless @args == 1; never_failed( number( $args[0] ) ) }
elsif ( $cmd eq 'failures' ) { failures( number( $args[0], 30 ) ) }
elsif ( $cmd eq 'slowest' )  { slowest( number( $args[0], 20 ) ) }
elsif ( $cmd eq 'flaky' ) { flaky( number( $args[0], TestHistory::Store::keep_days() ) ) }
elsif ( $cmd eq 'map-faults' )    { map_faults( number( $args[0], 30 ) ) }
elsif ( $cmd eq 'file' )          { usage() unless @args == 1; one_file( $args[0] ) }
elsif ( $cmd eq 'report-faults' ) { report_faults() }
elsif ( $cmd eq 'tier-evidence' ) { tier_evidence() }
else                              { usage() }
exit 0;

sub record_log {
    my %o;
    while ( @args >= 2 && $args[0] =~ /^--(kind|host|commit|ts)$/ ) {
        my ( $k, $v ) = splice @args, 0, 2;
        $k =~ s/^--//;
        $o{$k} = $v;
    }
    usage() unless @args == 1;
    my $kind = $o{kind} // 'local';
    usage() unless grep { $_ eq $kind } @TestHistory::Store::KINDS;
    my $ts = defined $o{ts} ? $o{ts} : TestHistory::Store::iso( TestHistory::Store::now() );
    usage() unless defined TestHistory::Store::epoch($ts);
    my $text;
    {
        local $/;
        if ( $args[0] eq '-' ) { $text = <STDIN> }
        else {
            open my $f, '<', $args[0] or do { print STDERR "test-history: $args[0]: $!\n"; exit 2 };
            $text = <$f>;
            close $f;
        }
    }
    my @rows = TestHistory::Log::parse( $text // '' );
    TestHistory::Store::prune($dir);
    TestHistory::Store::append( $dir, map { [ $ts, $kind, $o{host} // TestHistory::Store::host(), $o{commit} // 'unknown', @{$_}{qw(file result tests secs)} ] } @rows );
    my %n;
    $n{ $_->{result} }++ for @rows;
    printf "recorded %d files from %s (%s)\n", scalar @rows, $args[0], join( ', ', map { "$n{$_} $_" } grep { $n{$_} } @TestHistory::Store::RESULTS ) || 'none';
    return;
}

sub since { return TestHistory::Store::now() - $_[0] * 86400 }
sub bad   { return $_[0] eq 'fail' || $_[0] eq 'timeout' }
sub day   { return substr( $_[0], 0, 10 ) }

sub never_failed {
    my ($days) = @_;
    my ( %runs, %last, %bad );
    TestHistory::Store::each_row(
        $dir,
        since($days),
        sub {
            my ($r) = @_;
            $runs{ $r->{file} }++;
            $last{ $r->{file} } = $r->{ts};
            $bad{ $r->{file} }++ if bad( $r->{result} );
        }
    );
    my @ok = sort grep { !$bad{$_} } keys %runs;
    printf "%d of %d files that ran in the last %d days never failed\n", scalar @ok, scalar keys %runs, $days;
    printf "%-70s %5d runs  last %s\n", $_, $runs{$_}, day( $last{$_} ) for @ok;
    return;
}

sub failures {
    my ($days) = @_;
    my ( %runs, %n, %commits, %last );
    TestHistory::Store::each_row(
        $dir,
        since($days),
        sub {
            my ($r) = @_;
            $runs{ $r->{file} }++;
            return unless bad( $r->{result} );
            $n{ $r->{file} }++;
            $commits{ $r->{file} }{ $r->{commit} }++;
            $last{ $r->{file} } = $r->{ts};
        }
    );
    my @f = sort { $n{$b} <=> $n{$a} || $a cmp $b } keys %n;
    printf "%d files failed in the last %d days (of %d that ran)\n", scalar @f, $days, scalar keys %runs;
    for my $f (@f) {
        my @c = sort { $commits{$f}{$b} <=> $commits{$f}{$a} || $a cmp $b } keys %{ $commits{$f} };
        my $more = @c > 8 ? sprintf( ' +%d more', @c - 8 ) : '';
        @c = @c[ 0 .. 7 ] if @c > 8;
        printf "%-70s %3d failures in %d runs  last %s  commits: %s%s\n", $f, $n{$f}, $runs{$f}, day( $last{$f} ),
            join( ', ', map { "$_ ($commits{$f}{$_})" } @c ), $more;
    }
    return;
}

sub slowest {
    my ($top) = @_;
    my ( %sum, %n, %max );
    TestHistory::Store::each_row(
        $dir, undef,
        sub {
            my ($r) = @_;
            return unless $r->{secs} =~ /^\d+(?:\.\d+)?$/ && $r->{result} ne 'skip';
            $sum{ $r->{file} } += $r->{secs};
            $n{ $r->{file} }++;
            $max{ $r->{file} } = $r->{secs} if !defined $max{ $r->{file} } || $r->{secs} > $max{ $r->{file} };
        }
    );
    my %mean = map  { $_ => $sum{$_} / $n{$_} } keys %sum;
    my @f    = sort { $mean{$b} <=> $mean{$a} || $a cmp $b } keys %mean;
    @f = @f[ 0 .. $top - 1 ] if @f > $top;
    printf "the %d slowest of %d files with a time, by mean wall seconds\n", scalar @f, scalar keys %mean;
    printf "%-70s mean %8.2f s  max %8.2f s  %4d runs\n", $_, $mean{$_}, $max{$_}, $n{$_} for @f;
    return;
}

sub flaky {
    my ($days) = @_;
    my %seq;    # file => commit => [rows in time order]
    TestHistory::Store::each_row( $dir, since($days), sub { push @{ $seq{ $_[0]{file} }{ $_[0]{commit} } }, $_[0] } );
    my @out;
    for my $f ( sort keys %seq ) {
        for my $c ( sort keys %{ $seq{$f} } ) {
            next if $c eq 'unknown';
            my ( $failed, $came_back ) = ( 0, 0 );
            for my $r ( @{ $seq{$f}{$c} } ) {
                $failed    = 1 if bad( $r->{result} );
                $came_back = 1 if $failed && $r->{result} eq 'pass';
            }
            next unless $came_back;
            push @out, [ $f, $c, $seq{$f}{$c} ];
        }
    }
    printf "%d file/commit pairs failed and then passed on the same commit in the last %d days\n", scalar @out, $days;
    for my $o (@out) {
        my ( $f, $c, $rows ) = @$o;
        printf "%-70s commit %s  %s\n", $f, $c, join( ' ', map { "$_->{result}\@$_->{kind}/$_->{host}" } @$rows );
    }
    return;
}

# SM1550: the handoff selections in the store: [ { commit, branch, files => {file => 1} } ... ].
sub selections {
    my @sel;
    for my $f ( sort glob("$dir/selections/*.txt") ) {
        open my $in, '<', $f or next;
        my ( %h, %files );
        while ( my $l = <$in> ) {
            chomp $l;
            next if $l =~ /^#/;
            if    ( $l =~ /^(branch|commit): (.*)$/ ) { $h{$1}     = $2 }
            elsif ( $l =~ /^([^\t]+)\t/ )             { $files{$1} = 1 }
        }
        close $in;
        next unless defined $h{commit} && length $h{commit};
        push @sel, { commit => $h{commit}, branch => $h{branch} // 'unknown', files => \%files };
    }
    return @sel;
}

sub map_faults {
    my ($days) = @_;
    my @sel = selections();
    my ( %seen, @out, $bad );
    TestHistory::Store::each_row(
        $dir,
        since($days),
        sub {
            my ($r) = @_;
            return unless bad( $r->{result} );
            $bad++;
            my $c = $r->{commit};
            return unless length($c) >= 7;
            # A row's commit and a selection's may be short forms of one SHA.
            my ($s) = grep { index( $_->{commit}, $c ) == 0 || index( $c, $_->{commit} ) == 0 } reverse @sel;
            return unless $s;
            return if $s->{files}{ $r->{file} } || $seen{ $r->{file} }{$c}++;
            push @out, sprintf( "map fault: %s failed on %s (%s); the selection reached %d files and not this one", $r->{file}, $c, $s->{branch}, scalar keys %{ $s->{files} } );
        }
    );
    printf "%d failing rows in the last %d days checked against %d recorded handoff selections\n", $bad // 0, $days, scalar @sel;
    print "$_\n" for @out;
    return;
}

sub one_file {
    my ($path) = @_;
    $path =~ s{^\./}{};
    my ( %n, $sum, $timed, $count );
    TestHistory::Store::each_row(
        $dir, undef,
        sub {
            my ($r) = @_;
            return unless $r->{file} eq $path;
            printf "%s  %-7s %-22s %-12s %-7s %6s tests %9s s\n", @{$r}{qw(ts kind host commit result tests secs)};
            $n{ $r->{result} }++;
            $count++;
            if ( $r->{secs} =~ /^\d+(?:\.\d+)?$/ ) { $sum += $r->{secs}; $timed++ }
        }
    );
    if ( !$count ) { print "$path: no rows\n"; return }
    printf "%s: %d runs (%s)%s\n", $path, $count, join( ', ', map { "$n{$_} $_" } grep { $n{$_} } @TestHistory::Store::RESULTS ),
        $timed ? sprintf( ', mean %.2f s', $sum / $timed ) : '';
    return;
}

# SM1557: the tier of a test file is its top directory under t/ (unit, integration, smoke, lint, tools,
# journey...). A row that is not under t/ (a soak or deb run) is its own first path part.
sub tier {
    my ($file) = @_;
    return $1 if $file =~ m{^(?:\./)?t/([^/]+)/};
    return $1 if $file =~ m{^(?:\./)?(?!t/)([^/\s]+)};
    return 'other';
}

# The fault record: rows of id, date, kind, caught_by, note (docs/reliability/faults.tsv).
sub read_faults {
    my ($path) = @_;
    open my $in, '<', $path or do { print STDERR "test-history: $path: $!\n"; exit 2 };
    my @faults;
    my $first = 1;
    while ( my $l = <$in> ) {
        chomp $l;
        next unless length $l;
        if ($first) { $first = 0; next }    # the header
        my @f = split /\t/, $l, -1;
        next unless @f >= 4;
        push @faults, { id => $f[0], date => $f[1], kind => $f[2], caught_by => $f[3], note => $f[4] // '' };
    }
    close $in;
    return @faults;
}

sub report_faults {
    my ( $month, $faults );
    while ( @args >= 2 && $args[0] =~ /^--(month|faults)$/ ) {
        my ( $k, $v ) = splice @args, 0, 2;
        if   ( $k eq '--month' ) { $month  = $v }
        else                     { $faults = $v }
    }
    usage() if @args || !defined $month || $month !~ /^\d{4}-(?:0[1-9]|1[0-2])$/;
    $faults //= "$FindBin::Bin/../docs/reliability/faults.tsv";

    my ( %secs, %files );
    TestHistory::Store::each_row(
        $dir, TestHistory::Store::epoch("$month-01"),
        sub {
            my ($r) = @_;
            return unless substr( $r->{ts}, 0, 7 ) eq $month;
            my $t = tier( $r->{file} );
            $files{$t}++;
            $secs{$t} += $r->{secs} if $r->{secs} =~ /^\d+(?:\.\d+)?$/;
        }
    );

    my ( %found, @caught, @field );
    for my $f ( read_faults($faults) ) {
        next unless substr( $f->{date}, 0, 7 ) eq $month && $f->{kind} eq 'product';
        if ( $f->{caught_by} eq 'field' ) { push @field, $f; next }
        $found{ tier( $f->{caught_by} ) }++;
        push @caught, $f;
    }

    printf "faults found per CPU-hour, %s (CPU-hours: wall seconds of each test file's run, summed)\n", $month;
    my %all_tiers = ( %secs, %found, %files );
    printf "%-14s %10s %7s %18s\n", 'tier', 'CPU-hours', 'faults', 'faults per CPU-hour';
    my ( $tsum, $tfound ) = ( 0, 0 );
    for my $t ( sort { ( $secs{$b} // 0 ) <=> ( $secs{$a} // 0 ) || $a cmp $b } keys %all_tiers ) {
        my $h = ( $secs{$t} // 0 ) / 3600;
        my $n = $found{$t} // 0;
        printf "%-14s %10.3f %7d %18s\n", $t, $h, $n, $h > 0 ? sprintf( '%.3f', $n / $h ) : '-';
        $tsum   += $h;
        $tfound += $n;
    }
    printf "%-14s %10.3f %7d %18s\n", 'all', $tsum, $tfound, $tsum > 0 ? sprintf( '%.3f', $tfound / $tsum ) : '-';
    print "no history rows for this month in $dir: CPU-hours are 0\n" unless %files;
    printf "found in the field, not by a test: %d\n", scalar @field;
    print "\nfaults the suite found:\n";
    print "  none\n" unless @caught;
    printf "  %s  %s  %s  %s\n", $_->{date}, $_->{id}, $_->{caught_by}, $_->{note} for sort { $a->{date} cmp $b->{date} || $a->{id} cmp $b->{id} } @caught;
    return;
}

# n1005: A STABLE CUT TAKES THE NIGHTLY'S TIER PASSES. See the header.
sub tier_evidence {
    my %o;
    while ( @args && $args[0] =~ /^--(repo|target|since)$/ ) {
        my $k = $1;
        usage() unless @args >= 2;
        ( undef, $o{$k} ) = splice @args, 0, 2;
    }
    usage() unless defined $o{repo} && defined $o{target} && defined $o{since} && @args;
    my $target = git_commit( $o{repo}, $o{target} );
    my $since  = git_commit( $o{repo}, $o{since} );
    if ( !defined $target || !defined $since ) {
        print STDERR "test-history: tier-evidence: '$o{target}' and '$o{since}' must both name a commit in $o{repo}\n";
        exit 2;
    }
    my @files;
    my %want;
    for my $list (@args) {
        open my $in, '<', $list or do { print STDERR "test-history: $list: $!\n"; exit 2 };
        while ( my $l = <$in> ) {
            $l =~ s/#.*//;
            $l =~ s/^\s+|\s+$//g;
            $l =~ s{^\./}{};
            next unless length $l;
            push @files, $l unless $want{$l}++;
        }
        close $in;
    }
    my ( %ok, %passed );
    TestHistory::Store::each_row(
        $dir, undef,
        sub {
            my ($r) = @_;
            return if $r->{result} ne 'pass' || !$want{ $r->{file} } || $passed{ $r->{file} };
            my $c = $r->{commit};
            $ok{$c} //= between( $o{repo}, $c, $since, $target );
            $passed{ $r->{file} } = 1 if $ok{$c};
        }
    );
    my @lacking = grep { !$passed{$_} } @files;
    print "no pass: $_ (since $o{since})\n" for @lacking;
    printf "tier evidence: %d of %d files passed since %s\n", scalar(@files) - scalar(@lacking), scalar @files, $o{since};
    exit( @lacking ? 1 : 0 );
}

# The full SHA of a commit-ish in a repository, or undef: nothing printed for an unknown one.
sub git_commit {
    my ( $repo, $ref ) = @_;
    return undef unless defined $ref && $ref =~ /^[0-9A-Za-z][-\w.\/^~]*$/;
    open my $p, '-|', 'git', '-C', $repo, 'rev-parse', '--verify', '--quiet', "$ref^{commit}" or return undef;
    my $sha = <$p>;
    close $p;
    return undef unless defined $sha && $sha =~ /^([0-9a-f]{40})\s*$/;
    return $1;
}

# Is COMMIT a descendant-or-equal of SINCE and an ancestor-or-equal of TARGET? A commit git does not know is not.
sub between {
    my ( $repo, $commit, $since, $target ) = @_;
    my $sha = git_commit( $repo, $commit );
    return 0 unless defined $sha;
    return 0 unless system( 'git', '-C', $repo, 'merge-base', '--is-ancestor', $since, $sha ) == 0;
    return system( 'git', '-C', $repo, 'merge-base', '--is-ancestor', $sha, $target ) == 0 ? 1 : 0;
}
