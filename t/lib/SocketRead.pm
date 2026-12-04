package SocketRead;
# n980: a test's read of a server's answer is bounded. A bare `local $/; <$s>`
# waits for EOF for ever, so one stuck request child hung a whole release gate
# for 2.5 hours. read_all() reads under an overall deadline (a select loop over
# sysread, so a slow trickle cannot extend it) and says why it gave up.
use strict;
use warnings;
use Exporter 'import';
use Time::HiRes qw(time);

our @EXPORT_OK = qw(read_all fail_timeout DEFAULT_DEADLINE);

use constant DEFAULT_DEADLINE => 60;

# read_all( $sock, %o ) -> ( $bytes ) on EOF (or on `min` bytes when given),
# ( undef, $reason ) on timeout or a read error. Options: deadline (seconds,
# default 60), what (named in the reason: the path or purpose), min (stop once
# this many bytes are in; default read to EOF).
sub read_all {
    my ( $s, %o ) = @_;
    my $deadline = $o{deadline} // DEFAULT_DEADLINE;
    my $what     = $o{what}     // 'the answer';
    my $end      = time + $deadline;
    my $buf      = '';
    $s->blocking(0);
    while (1) {
        return $buf if defined $o{min} && length $buf >= $o{min};

        # A TLS socket may hold decrypted bytes select cannot see.
        my $pending = $s->can('pending') ? $s->pending : 0;
        if ( !$pending ) {
            my $left = $end - time;
            return ( undef, "timed out after ${deadline}s reading $what" ) if $left <= 0;
            my $rin = '';
            vec( $rin, fileno($s), 1 ) = 1;
            select( my $rout = $rin, undef, undef, $left > 1 ? 1 : $left );
            next unless vec( $rout, fileno($s), 1 ) || ( $s->can('pending') && $s->pending );
        }
        my $n = sysread( $s, my $chunk, 65536 );
        if ( !defined $n ) {
            next if $!{EAGAIN} || $!{EWOULDBLOCK} || $!{EINTR};
            return ( undef, "read error on $what: $!" );
        }
        return $buf if $n == 0;
        $buf .= $chunk;
    }
}

# A timeout is a failed assertion, never an empty answer taken for a real one.
sub fail_timeout {
    my ($reason) = @_;
    require Test::Builder;
    my $tb = Test::Builder->new;
    local $Test::Builder::Level = $Test::Builder::Level + 2;
    $tb->ok( 0, $reason );
    return;
}

1;
