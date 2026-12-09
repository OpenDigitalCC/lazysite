package TestHistory::Log;

# SM1548: rows from a prove log that came back from the build machine. build-run's prove writes
# the log; nothing here runs prove. What the log carries:
#
#   t/unit/x/01-a.t ....... ok                 pass; with `prove --timer`, `ok   1234 ms`
#                                              (and a `[00:30:07]` stamp before the name)
#   t/unit/x/02-b.t ....... skipped: no nginx  skip
#   t/unit/x/03-c.t ....... Dubious, test ...  fail (the name, then dots, then the first
#                                              words prove prints for a failed file)
#   soak/soak .. ok   1200000 ms              the soak (tools/soak.pl, SM1555): one row, named soak/soak,
#                                              pass or fail, with its seconds
#   Test Summary Report
#   t/unit/x/03-c.t (Wstat: 256 (exited 1) Tests: 3 Failed: 2)
#                                              a fail, and the file's test count; exit 124
#                                              (tools/test-file-limit.sh) is a timeout
#
# A passing file's test count is not in a plain prove log (prove prints only `Files=, Tests=`
# for the whole run), and its seconds are there only under --timer: both come back as "-".
use strict;
use warnings;

our $VERSION = '1';

# parse TEXT: returns a list of { file, result, tests, secs } in the order the files first
# appear. A file is listed once; its last progress line and its summary row decide.
sub parse {
    my ($text) = @_;
    my ( @order, %row );
    my $summary = 0;
    for my $l ( split /\n/, $text ) {
        $l =~ s/\r$//;
        if ( $l =~ m{^(?:\[\d\d:\d\d:\d\d\]\s+)?(\S+\.t|soak/soak) \.{2,} ?(.*)$} ) {
            my ( $f, $s ) = ( $1, $2 );
            push @order, $f unless $row{$f};
            my $r = $row{$f} = { file => $f, result => 'fail', tests => '-', secs => '-' };
            if ( $s =~ /^ok\b\s*(?:(\d+)\s+ms\b|(\d+(?:\.\d+)?)\s+s\b)?/ ) {
                $r->{result} = 'pass';
                $r->{secs}   = sprintf( '%.3f', $1 / 1000 ) if defined $1;
                $r->{secs}   = sprintf( '%.3f', $2 )        if defined $2;
            }
            elsif ( $s =~ /^skipped\b/ ) { $r->{result} = 'skip' }
            next;
        }
        if ( $l =~ /^Test Summary Report/ ) { $summary = 1; next }
        if ( $summary && $l =~ m{^(\S+\.t)\s+\(Wstat: (\d+)(?: \(([^)]*)\))? Tests: (\d+) Failed: (\d+)\)} ) {
            my ( $f, $how, $n ) = ( $1, $3 // '', $4 );
            push @order, $f unless $row{$f};
            my $r = $row{$f} //= { file => $f, result => 'fail', tests => '-', secs => '-' };
            $r->{result} = 'fail' if $r->{result} eq 'pass' || $r->{result} eq 'skip';
            if    ( $how =~ /\bexited 124\b/ )  { $r->{result} = 'timeout' }
            elsif ( $r->{result} ne 'timeout' ) { $r->{tests}  = $n }
            next;
        }

        # tools/test-file-limit.sh says it on stderr, and as a failed test.
        if ( $l =~ m{(\S+\.t) (?:timed out after \d+ s|ran past its \d+ s limit)} ) {
            my $f = $1;
            $f =~ s{^['"-]+}{};
            push @order, $f unless $row{$f};
            my $r = $row{$f} //= { file => $f, result => 'timeout', tests => '-', secs => '-' };
            $r->{result} = 'timeout';
            $r->{tests}  = '-';
        }
    }
    return map { $row{$_} } @order;
}

1;
