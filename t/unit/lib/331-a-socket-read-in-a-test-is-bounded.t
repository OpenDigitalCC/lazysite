#!/usr/bin/perl
# n980: a test's read of a server's answer has an overall deadline. A server
# that accepts and never answers made `local $/; <$s>` wait for ever and hung
# the 0.17.13 release gate for 2.5 hours. SocketRead::read_all must return
# undef and a reason within the deadline, and must still return a real answer.
use strict;
use warnings;
use Test::More;
use IO::Socket::INET;
use Time::HiRes qw(time);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use SocketRead qw(read_all);

my $listener = IO::Socket::INET->new( Listen => 5, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp' )
    or plan skip_all => "no loopback listener: $!";
my $port = $listener->sockport;

# The listener accepts (the kernel does it) and never reads or writes.
my $silent = IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $port, Proto => 'tcp' ) or die "connect: $!";
print {$silent} "GET /stuck HTTP/1.0\r\n\r\n";
my $held = $listener->accept;    # accepted, then never read or answered
my $t0   = time;
my ( $raw, $why ) = read_all( $silent, deadline => 2, what => 'GET /stuck' );
my $took = time - $t0;
close $silent;
close $held;

ok( !defined $raw, 'a server that never answers gives no response' );
like( $why // '', qr/timed out after 2s reading GET \/stuck/, 'and the reason names the deadline and the request' );
cmp_ok( $took, '<', 5, "it returned within the deadline (took $took s)" );
cmp_ok( $took, '>=', 1.9, 'and not before it' );

# A server that sends some and then stalls: the deadline is overall, not per read.
my $pid = fork() // die "fork: $!";
if ( !$pid ) {
    my $c = $listener->accept or exit 1;
    syswrite( $c, "HTTP/1.0 200 OK\r\n\r\npartial" );
    sleep 10;
    exit 0;
}
my $trickle = IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $port, Proto => 'tcp' ) or die "connect: $!";
$t0 = time;
( $raw, $why ) = read_all( $trickle, deadline => 2, what => 'GET /partial' );
$took = time - $t0;
ok( !defined $raw && ( $why // '' ) =~ /timed out/, 'a partial answer that stalls is a timeout, not the partial bytes' );
cmp_ok( $took, '<', 5, "within the deadline (took $took s)" );
close $trickle;
kill 'TERM', $pid;
waitpid $pid, 0;

# A server that answers and closes still gives the whole answer.
$pid = fork() // die "fork: $!";
if ( !$pid ) {
    my $c = $listener->accept or exit 1;
    syswrite( $c, "HTTP/1.0 200 OK\r\n\r\n" . ( 'x' x 200_000 ) );
    close $c;
    exit 0;
}
my $good = IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $port, Proto => 'tcp' ) or die "connect: $!";
( $raw, $why ) = read_all( $good, deadline => 10, what => 'GET /ok' );
waitpid $pid, 0;
is( length( $raw // '' ), 19 + 200_000, 'an answered request returns every byte' );
ok( !defined $why, 'with no reason' );

done_testing;
