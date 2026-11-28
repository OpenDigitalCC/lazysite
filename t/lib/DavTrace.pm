package DavTrace;
# Loaded into lazysite-dav.pl via PERL5OPT by t/integration/262. Appends one
# line when the script starts and one when it ends, with the .tmp.<pid> names
# in the content directory at that moment, so the test can say whether the
# engine ran at all and whether it ended by exit (an END block ran) or was
# killed (no end line). Active only when LAZYSITE_TEST_TRACE names a file.
use strict;
use warnings;

sub _note {
    my ($what) = @_;
    my $f = $ENV{LAZYSITE_TEST_TRACE} or return;
    my @t;
    if ( my $d = $ENV{LAZYSITE_TEST_TRACE_DIR} ) {
        if ( opendir my $dh, $d ) { @t = grep { /\.tmp\.\d+\z/ } readdir $dh; closedir $dh }
    }
    open my $fh, '>>', $f or return;
    print {$fh} "$what pid=$$ tmps=" . join( ',', @t ) . "\n";
    close $fh;
    return;
}

# A slow start, made on demand: while the file named by LAZYSITE_TEST_TRACE with
# ".hold" added holds a number of seconds, the script waits that long after its
# start line, as a loaded host's perl does before the engine's own signal handlers
# are in place.
BEGIN {
    _note('begin');
    my $f = ($ENV{LAZYSITE_TEST_TRACE} // '') . '.hold';
    if ( -f $f && open my $h, '<', $f ) {
        my $s = <$h>;
        chomp $s if defined $s;
        close $h;
        select undef, undef, undef, $s if defined $s && $s =~ /\A[0-9.]+\z/;    ## no critic (ProhibitSleepViaSelect)
    }
}
END   { local $?; _note('end') }
1;
