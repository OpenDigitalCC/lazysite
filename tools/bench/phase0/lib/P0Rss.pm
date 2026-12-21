package P0Rss;

# Loaded into a CGI request's perl through PERL5OPT (-MP0Rss): when the process ends it appends
# one line "pid cpu_seconds vmhwm_kb vmrss_kb inc_count" to the file named by P0_RSS_OUT. cpu_seconds is the
# process CPU clock (user plus system, nanosecond resolution, from the process's start); vmhwm_kb
# is the peak resident size. A request that runs several perl processes (the auth wrapper, a
# relay) writes one line each, because PERL5OPT travels with the environment; the caller sums
# the CPU and takes the largest peak. A process that ends by POSIX::_exit or a signal writes none.
use strict;
use warnings;
use Time::HiRes qw(clock_gettime CLOCK_PROCESS_CPUTIME_ID);

END {
    my $out = $ENV{P0_RSS_OUT};
    if ( defined $out && length $out ) {
        my $cpu = eval { clock_gettime(CLOCK_PROCESS_CPUTIME_ID) } // -1;
        my ( $hwm, $rss ) = ( -1, -1 );
        if ( open my $st, '<', '/proc/self/status' ) {
            while (<$st>) {
                $hwm = $1 if /^VmHWM:\s+(\d+)/;
                $rss = $1 if /^VmRSS:\s+(\d+)/;
            }
            close $st;
        }
        if ( open my $fh, '>>', $out ) {
            print {$fh} "$$ $cpu $hwm $rss " . scalar( keys %INC ) . "\n";
            close $fh;
        }
    }
}

1;
