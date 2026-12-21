package P0Wire;

# Phase 0 isolation spike: the IPC framing of CORE 5.8.4 (a 4-byte big-endian
# length, a 1-byte type, then the payload; type J is UTF-8 JSON), plus the
# descriptor hand-over of the pre-forked variant written with the syscall
# builtin because Socket::MsgHdr is not in Debian's base perl.
# Perl core only.

use strict;
use warnings;
use Exporter 'import';
use POSIX       ();
use Time::HiRes qw(time);
use JSON::PP    ();
use Socket      qw(MSG_PEEK);

our @EXPORT_OK = qw(
    send_frame read_frame send_json read_json peek_call_frame
    send_fd recv_fd sysnum errname
);

my $JSON = JSON::PP->new->utf8->canonical->allow_nonref;

# Syscall numbers for the two architectures a lab VM can be.
my %SYS = (
    x86_64 => { ptrace => 101, prctl => 157, sendmsg => 46, recvmsg => 47, prlimit64 => 302, setrlimit => 160 },
    aarch64 => { ptrace => 117, prctl => 167, sendmsg => 211, recvmsg => 212, prlimit64 => 261, setrlimit => 164 },
);

sub sysnum {
    my ($name) = @_;
    my $arch = ( POSIX::uname() )[4];
    die "unsupported architecture $arch\n" unless $SYS{$arch};
    return $SYS{$arch}{$name};
}

# The name of the current errno ("EACCES"), or "E<number>".
sub errname {
    my $num = $! + 0;
    return 'none' if $num == 0;
    for my $k ( sort keys %! ) {
        return $k if $!{$k};
    }
    return "E$num";
}

sub _write_all {
    my ( $fh, $data ) = @_;
    my $off = 0;
    my $len = length $data;
    while ( $off < $len ) {
        my $n = syswrite( $fh, $data, $len - $off, $off );
        if ( !defined $n ) {
            next if $!{EINTR};
            return 0;
        }
        $off += $n;
    }
    return 1;
}

sub send_frame {
    my ( $fh, $type, $payload ) = @_;
    return _write_all( $fh, pack( 'N', length $payload ) . $type . $payload );
}

sub send_json {
    my ( $fh, $obj ) = @_;
    return send_frame( $fh, 'J', $JSON->encode($obj) );
}

# Read exactly $want octets within $timeout seconds. Returns the data, or
# undef on EOF, error or timeout ($P0Wire::why says which).
our $why = '';

sub _read_exact {
    my ( $fh, $want, $deadline ) = @_;
    my $buf = '';
    while ( length $buf < $want ) {
        my $left = $deadline - time;
        if ( $left <= 0 ) { $why = 'timeout'; return undef; }
        my $rin = '';
        vec( $rin, fileno($fh), 1 ) = 1;
        my $n = select( my $rout = $rin, undef, undef, $left );
        if ( $n < 0 ) {
            next if $!{EINTR};
            $why = 'error';
            return undef;
        }
        next if $n == 0;
        my $got = sysread( $fh, my $chunk, $want - length $buf );
        if ( !defined $got ) {
            next if $!{EINTR};
            $why = 'error';
            return undef;
        }
        if ( $got == 0 ) { $why = 'eof'; return undef; }
        $buf .= $chunk;
    }
    return $buf;
}

# One frame: returns ( $type, $payload ) or the empty list.
sub read_frame {
    my ( $fh, $timeout ) = @_;
    my $deadline = time + ( $timeout // 5 );
    my $head     = _read_exact( $fh, 5, $deadline );
    return unless defined $head;
    my ( $len, $type ) = unpack( 'N a', $head );
    return if $len > 4 * 1024 * 1024 + 1024;
    my $payload = $len ? _read_exact( $fh, $len, $deadline ) : '';
    return unless defined $payload;
    return ( $type, $payload );
}

# One JSON frame as a hash reference, or undef (see $P0Wire::why).
sub read_json {
    my ( $fh,   $timeout ) = @_;
    my ( $type, $payload ) = read_frame( $fh, $timeout );
    return undef unless defined $type;
    return undef unless $type eq 'J';
    my $obj = eval { $JSON->decode($payload) };
    return ref $obj eq 'HASH' ? $obj : undef;
}

# The worker parent learns the call's deadline without consuming the frame:
# MSG_PEEK on the accepted connection, waiting up to $wait seconds for it.
sub peek_call_frame {
    my ( $conn, $wait ) = @_;
    my $until = time + $wait;
    while (1) {
        my $left = $until - time;
        last if $left <= 0;
        my $rin = '';
        vec( $rin, fileno($conn), 1 ) = 1;
        my $n = select( my $rout = $rin, undef, undef, $left );
        next if $n < 0 && $!{EINTR};
        last if $n <= 0;
        my $buf = '';
        my $r   = recv( $conn, $buf, 65536, MSG_PEEK );
        last unless defined $r;
        next if length $buf < 5;
        my ( $len, $type ) = unpack( 'N a', $buf );
        return undef if $type ne 'J' || $len > 65531;
        if ( length $buf >= 5 + $len ) {
            my $obj = eval { $JSON->decode( substr( $buf, 5, $len ) ) };
            return ref $obj eq 'HASH' ? $obj : undef;
        }
        Time::HiRes::sleep(0.002);
    }
    return undef;
}

# SCM_RIGHTS over a unix socket with the syscall builtin (x86_64 and aarch64
# layouts of struct msghdr, iovec and cmsghdr; both are LP64).
sub send_fd {
    my ( $sock, $fd ) = @_;
    my $data = 'F';
    my $iov  = pack( 'P Q', $data, 1 );
    my $ctl  = pack( 'Q i i i x4', 20, 1, 1, $fd ); # cmsg_len, SOL_SOCKET, SCM_RIGHTS, fd
    my $msg  = pack( 'P L x4 P Q P Q i x4', undef, 0, $iov, 1, $ctl, 24, 0 );
    my $r    = syscall( sysnum('sendmsg'), fileno($sock), $msg, 0 );
    return $r >= 0 ? 1 : 0;
}

# Returns an IO handle for the received descriptor, or undef.
sub recv_fd {
    my ($sock) = @_;
    my $data   = "\0";
    my $iov    = pack( 'P Q', $data, 1 );
    my $ctl    = "\0" x 24;
    my $msg    = pack( 'P L x4 P Q P Q i x4', undef, 0, $iov, 1, $ctl, 24, 0 );
    my $r      = syscall( sysnum('recvmsg'), fileno($sock), $msg, 0 );
    return undef if $r <= 0;
    my ( $len, $level, $type, $fd ) = unpack( 'Q i i i', $ctl );
    return undef unless $len == 20 && $level == 1 && $type == 1;
    open( my $fh, '+<&=', $fd ) or return undef;
    return $fh;
}

1;
