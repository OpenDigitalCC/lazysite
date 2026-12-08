package TestHistory::Store;

# SM1548: the test history store. One append-only TSV per month under
# tmp/test-history/ (YYYY-MM.tsv), one row per test file per run:
#
#   ts  kind  host  commit  file  result  tests  secs
#
#   ts      UTC, 2026-12-07T13:54:44Z
#   kind    nightly | branch | gate | local
#   host    the machine prove ran on
#   commit  the short SHA the run tested ("unknown" when not known)
#   file    the test file as prove names it (t/unit/x/01-a.t)
#   result  pass | fail | skip | timeout
#   tests   the number of tests the file ran, "-" when not known
#   secs    wall seconds, "-" when not known
#
# Rows older than 180 days (LAZYSITE_TEST_HISTORY_DAYS) are pruned when a run writes.
# A handoff also keeps the selection it ran, selections/COMMIT.txt (SM1550; tools/precheck.sh),
# which `test-history.pl map-faults` reads.
# A writer holds a shared lock on tmp/test-history/.lock for one append; the pruner holds
# it exclusively while it rewrites a month file, so an append is never lost to a prune.
use strict;
use warnings;
use Fcntl         qw(:flock O_WRONLY O_APPEND O_CREAT);
use File::Path    qw(make_path);
use Sys::Hostname ();
use Time::Local   qw(timegm);

our $VERSION = '1';
our @RESULTS = qw(pass fail skip timeout);
our @KINDS   = qw(nightly branch gate local);

# The clock. LAZYSITE_TEST_HISTORY_NOW (an ISO time or epoch seconds) stands in for it, so a
# test can say what day it is.
sub now {
    my $n = $ENV{LAZYSITE_TEST_HISTORY_NOW};
    return time unless defined $n && length $n;
    return $n if $n =~ /^\d+$/;
    my $e = epoch($n);
    return defined $e ? $e : time;
}

sub iso {
    my ($e) = @_;
    my @t = gmtime($e);
    return sprintf( '%04d-%02d-%02dT%02d:%02d:%02dZ', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0] );
}

sub epoch {
    my ($s) = @_;
    return unless defined $s && $s =~ /^(\d{4})-(\d\d)-(\d\d)(?:[T ](\d\d):(\d\d):(\d\d))?Z?$/;
    my $e = eval { timegm( $6 // 0, $5 // 0, $4 // 0, $3, $2 - 1, $1 ) };
    return $e;
}

sub keep_days {
    my $d = $ENV{LAZYSITE_TEST_HISTORY_DAYS};
    return ( defined $d && $d =~ /^[1-9]\d*$/ ) ? $d : 180;
}

# The store a runner names: LAZYSITE_TEST_HISTORY (empty or "off": no record). A recorder
# writes nowhere unless a runner named the store.
sub store_dir {
    my $d = $ENV{LAZYSITE_TEST_HISTORY};
    return unless defined $d && length $d && $d ne 'off';
    return $d;
}

# The store a query reads: the named one, else tmp/test-history in the main checkout (the git
# common dir's parent, so a worktree reads the one store).
sub default_dir {
    my $d = store_dir();
    return $d if defined $d;
    return    if defined $ENV{LAZYSITE_TEST_HISTORY};
    my $common = `git rev-parse --path-format=absolute --git-common-dir 2>/dev/null`;
    return if $? || !defined $common;
    chomp $common;
    return unless length $common;
    $common =~ s{/[^/]+/?$}{};
    return "$common/tmp/test-history";
}

sub host {
    my $h = $ENV{LAZYSITE_TEST_RUN_HOST};
    $h = Sys::Hostname::hostname() unless defined $h && length $h;
    $h =~ s/\..*//;
    return $h;
}

sub commit {
    my $c = $ENV{LAZYSITE_TEST_RUN_COMMIT};
    return substr( $c, 0, 12 ) if defined $c && $c =~ /^[0-9a-f]{7,40}$/;
    $c = `git rev-parse --short=12 HEAD 2>/dev/null`;
    chomp $c if defined $c;
    return ( $? == 0 && defined $c && length $c ) ? $c : 'unknown';
}

sub kind {
    my $k = $ENV{LAZYSITE_TEST_RUN_KIND};
    return ( defined $k && grep { $_ eq $k } @KINDS ) ? $k : 'local';
}

# What a recorder writes with: undef when no store is named.
sub run_context {
    my $dir = store_dir() or return;
    return { dir => $dir, kind => kind(), host => host(), commit => commit() };
}

sub _clean {
    my ($v) = @_;
    $v = '-' unless defined $v && length $v;
    $v =~ s/[\t\r\n]+/ /g;
    return $v;
}

# append DIR, ROW...: a row is [ts, kind, host, commit, file, result, tests, secs].
sub append {
    my ( $dir, @rows ) = @_;
    make_path($dir) unless -d $dir;
    open my $lk, '>>', "$dir/.lock" or die "$dir/.lock: $!\n";
    flock( $lk, LOCK_SH ) or die "cannot lock $dir: $!\n";
    my %fh;
    for my $r (@rows) {
        my @f = map { _clean($_) } @$r;
        die "a history row has 8 fields, not " . scalar(@f) . "\n" unless @f == 8;
        my $month = substr( $f[0], 0, 7 );
        die "bad time '$f[0]'\n" unless $month =~ /^\d{4}-\d\d$/;
        unless ( $fh{$month} ) {
            sysopen( $fh{$month}, "$dir/$month.tsv", O_WRONLY | O_APPEND | O_CREAT, 0644 )
                or die "$dir/$month.tsv: $!\n";
        }
        my $line = join( "\t", @f ) . "\n";
        syswrite( $fh{$month}, $line ) == length $line or die "$dir/$month.tsv: short write\n";
    }
    close $_ for values %fh;
    close $lk;
    return scalar @rows;
}

# prune DIR: drop what is older than keep_days() before now(). A whole old month goes; the
# month the cutoff falls in is rewritten without its older rows. Returns rows dropped.
sub prune {
    my ($dir) = @_;
    return 0 unless -d $dir;
    my $cut       = iso( now() - keep_days() * 86400 );
    my $cut_month = substr( $cut, 0, 7 );
    my $dropped   = 0;
    open my $lk, '>>', "$dir/.lock" or return 0;
    flock( $lk, LOCK_EX )   or return 0;
    opendir( my $dh, $dir ) or return 0;
    my @months = sort grep { /^\d{4}-\d\d\.tsv$/ } readdir $dh;
    closedir $dh;
    for my $m (@months) {
        ( my $month = $m ) =~ s/\.tsv$//;
        if ( $month lt $cut_month ) {
            $dropped += _lines("$dir/$m");
            unlink "$dir/$m";
        }
        elsif ( $month eq $cut_month ) {
            open my $in, '<', "$dir/$m" or next;
            my @keep;
            my $gone = 0;
            while ( my $l = <$in> ) {
                my ($ts) = split /\t/, $l, 2;
                if ( defined $ts && $ts ge $cut ) { push @keep, $l }
                else                              { $gone++ }
            }
            close $in;
            $dropped += $gone;
            next unless $gone;
            open my $out, '>', "$dir/$m.new" or next;
            print {$out} @keep;
            close $out or next;
            if (@keep) { rename "$dir/$m.new", "$dir/$m" }
            else       { unlink "$dir/$m.new", "$dir/$m" }
        }
    }
    # SM1550: a handoff's selection records (selections/COMMIT.txt) age out with the rows.
    for my $sel ( glob("$dir/selections/*.txt") ) {
        my $mtime = ( stat $sel )[9];
        next unless defined $mtime && $mtime < now() - keep_days() * 86400;
        unlink $sel;
    }
    close $lk;
    return $dropped;
}

sub _lines {
    my ($f) = @_;
    open my $in, '<', $f or return 0;
    my $n = 0;
    $n++ while <$in>;
    close $in;
    return $n;
}

# each_row DIR, SINCE_EPOCH, CODE: calls CODE with a hash of each row at or after SINCE, in
# time order (month files in order; rows within a month in the order written). A line that is
# not 8 tab-separated fields is skipped.
sub each_row {
    my ( $dir, $since, $code ) = @_;
    return unless -d $dir;
    my $from = defined $since ? iso($since) : '';
    opendir( my $dh, $dir ) or return;
    my @months = sort grep { /^\d{4}-\d\d\.tsv$/ } readdir $dh;
    closedir $dh;
    for my $m (@months) {
        next if length $from && substr( $m, 0, 7 ) lt substr( $from, 0, 7 );
        open my $in, '<', "$dir/$m" or next;
        while ( my $l = <$in> ) {
            chomp $l;
            my @f = split /\t/, $l, -1;
            next unless @f == 8;
            next if length $from && $f[0] lt $from;
            $code->( { ts => $f[0], kind => $f[1], host => $f[2], commit => $f[3], file => $f[4], result => $f[5], tests => $f[6], secs => $f[7] } );
        }
        close $in;
    }
    return;
}

1;
