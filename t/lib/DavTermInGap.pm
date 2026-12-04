package DavTermInGap;
# n979. Loaded into the CHILD lazysite-dav.pl via PERL5OPT by t/unit/dav/40.
#
# Perl defers a signal: the C handler sets a flag and the interpreter runs the
# Perl handler at its next check, between ops. A signal that lands AFTER the
# last check and BEFORE the next blocking read() on a pipe sets its flag and
# then blocks with nobody looking at it, until a second signal comes - the
# TERM a timing-out front sends once is lost. The window is a few instructions
# wide, so it is met rarely and only under load; this hook makes it certain.
#
# The first time the child waits on STDIN (a buffered read, or the select a
# poll makes) TERM is blocked, sent to self (pending), and unblocked inside
# the same expression that makes the call: the kernel delivers it on the
# unblock, the C handler sets the flag, and no op runs before the blocking
# call. That is the signal landing in the window, on demand.
use strict;
use warnings;
use POSIX ();

my $armed = 0;

# Blocks TERM and sends it to self; returns the set to unblock, once only.
sub _gap {
    return if $armed++;
    my $set = POSIX::SigSet->new( POSIX::SIGTERM() );
    POSIX::sigprocmask( POSIX::SIG_BLOCK(), $set );
    kill 'TERM', $$;
    return $set;
}

sub _unblock {
    my ($set) = @_;
    return 0 * POSIX::sigprocmask( POSIX::SIG_UNBLOCK(), $set );
}

BEGIN {
    if ( $ENV{LAZYSITE_TEST_TERM_IN_GAP} ) {
        no warnings 'redefine';
        *CORE::GLOBAL::read = sub (*\$$;$) {
            my ( $fh, $ref, $len, $off ) = @_;
            my $fd  = eval { fileno($fh) };
            my $set = ( defined $fd && $fd == 0 ) ? _gap() : undef;
            if ($set) {
                return defined $off
                    ? CORE::read( $fh, $$ref, $len + _unblock($set), $off )
                    : CORE::read( $fh, $$ref, $len + _unblock($set) );
            }
            return defined $off ? CORE::read( $fh, $$ref, $len, $off ) : CORE::read( $fh, $$ref, $len );
        };
        *CORE::GLOBAL::select = sub {
            if ( @_ == 4 ) {
                my $set = ( defined $_[0] && vec( $_[0], 0, 1 ) ) ? _gap() : undef;
                return CORE::select( $_[0], $_[1], $_[2], $_[3] + _unblock($set) ) if $set;
                return CORE::select( $_[0], $_[1], $_[2], $_[3] );
            }
            return @_ ? CORE::select( $_[0] ) : CORE::select();
        };
    }
}

1;
