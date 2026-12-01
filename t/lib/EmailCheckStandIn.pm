package EmailCheckStandIn;

# SM1535: THE STAND-INS FOR WHAT AN EMAIL-ADDRESS CHECK ASKS - no real network.
#
#   a DNS server on a UDP port of 127.0.0.1 answering from a table (so the real
#   Net::DNS runs against it, timeouts and all), and
#   an SMTP server on a TCP port of every loopback address, answering by the
#   recipient it is asked about.
#
# Each runs in a child of the test, and each is stopped by its guard object when
# that goes out of scope, so a test that dies still leaves nothing running. Each
# writes one line per query / command to a log file the test reads back, which is
# how a test says "no lookup was made" and "DATA was never sent".
#
# Loaded into a CHILD process (the form handler, the check tool) with
# PERL5OPT=-MEmailCheckStandIn::Inject, which reads its two ports from the
# environment and sets Lazysite::EmailCheck's two seams, the manner OdooInject is.
use strict;
use warnings;
use IO::Socket::INET;
use IO::Select;
use POSIX ();
use IO::Socket::SSL ();
use Time::HiRes ();

# start_dns( \%zone ) -> a guard with ->port, ->log (the file) and ->queries.
#
# %zone: name => { MX => [ [pref, host], ... ], A => [ip,...], AAAA => [ip,...],
#                  rcode => 'NXDOMAIN'|'SERVFAIL'|'NOERROR', stall => 1 }.
# A name that is not in the table is NXDOMAIN. `stall` never answers.
sub start_dns {
    my ($zone) = @_;
    require Net::DNS;
    my $sock = IO::Socket::INET->new( Proto => 'udp', LocalAddr => '127.0.0.1', LocalPort => 0 )
        or die "stand-in DNS: $!";
    my $port = $sock->sockport;
    my $log  = _tmp("dns-$port.log");
    my $pid  = fork;
    die "fork: $!" unless defined $pid;
    if ( !$pid ) {
        $SIG{TERM} = sub { POSIX::_exit(0) };
        while (1) {
            my $data;
            my $peer = $sock->recv( $data, 4096 ) or next;
            my $q = Net::DNS::Packet->new( \$data ) or next;
            my ($qq) = $q->question or next;
            my ( $name, $type ) = ( lc $qq->qname, $qq->qtype );
            $name =~ s/\.\z//;
            _append( $log, "$type $name\n" );
            my $z = $zone->{$name};
            next if $z && $z->{stall};
            my $r = $q->reply;
            $r->header->aa(1);
            $r->header->rcode('NOERROR');
            if ( !$z ) { $r->header->rcode('NXDOMAIN') }
            elsif ( ( $z->{rcode} // 'NOERROR' ) ne 'NOERROR' ) { $r->header->rcode( $z->{rcode} ) }
            else {
                if ( $type eq 'MX' ) {
                    $r->push( answer => Net::DNS::RR->new("$name. 300 IN MX $_->[0] $_->[1].") )
                        for map { [ $_->[0], $_->[1] eq '.' ? '' : $_->[1] ] } @{ $z->{MX} || [] };
                }
                elsif ( $type eq 'A' || $type eq 'AAAA' ) {
                    $r->push( answer => Net::DNS::RR->new("$name. 300 IN $type $_") ) for @{ $z->{$type} || [] };
                }
            }
            $sock->send( $r->data, 0, $peer );
        }
        POSIX::_exit(0);
    }
    close $sock;
    return bless { pid => $pid, port => $port, log => $log }, 'EmailCheckStandIn::Guard';
}

# start_smtp( \&rule ) -> a guard with ->port, ->log and ->lines.
#
# The server greets with 220, then for every command line calls
# rule->( $verb, $argument, $conn ) and sends what it returns: a string (one or
# more reply lines joined with "\r\n"), or undef to say nothing at all (a server
# that stalls). `close` in a returned string "221 bye\0close" ends the connection.
# $conn->{local} is the loopback address the client reached, which is how a test
# tells one MX host from another.
sub start_smtp {
    my ( $rule, %o ) = @_;
    my $lsn = IO::Socket::INET->new( Listen => 5, LocalAddr => '0.0.0.0', LocalPort => 0, ReuseAddr => 1 )
        or die "stand-in SMTP: $!";
    my $port = $lsn->sockport;
    my $log  = _tmp("smtp-$port.log");
    my $pid  = fork;
    die "fork: $!" unless defined $pid;
    if ( !$pid ) {
        $SIG{TERM} = sub { POSIX::_exit(0) };
        my $sel = IO::Select->new($lsn);
        my %c;
        while (1) {
            for my $fh ( $sel->can_read(0.2) ) {
                if ( $fh == $lsn ) {
                    my $n = $lsn->accept or next;
                    $n->blocking(0);
                    $sel->add($n);
                    $c{ fileno $n } = { fh => $n, buf => '', local => $n->sockhost };
                    _append( $log, "CONNECT " . $n->sockhost . "\n" );
                    _send( $n, "220 stand-in ESMTP" );
                    next;
                }
                my $conn = $c{ fileno $fh };
                my $got  = sysread( $fh, my $chunk, 4096 );
                if ( !defined $got && ( $!{EAGAIN} || $!{EWOULDBLOCK} ) ) { next }
                if ( !$got ) { $sel->remove($fh); delete $c{ fileno $fh }; close $fh; next }
                $conn->{buf} .= $chunk;
                # What TLS has already taken off the wire is not seen by select.
                while ( $conn->{tls} && $fh->pending ) {
                    my $more = sysread( $fh, my $c2, 4096 );
                    last unless $more;
                    $conn->{buf} .= $c2;
                }
                while ( $conn->{buf} =~ s/\A([^\n]*)\n// ) {
                    ( my $line = $1 ) =~ s/\r\z//;
                    my ( $verb, $arg ) = $line =~ /\A(\S+)\s*(.*)\z/ ? ( uc $1, $2 ) : ( '', '' );
                    _append( $log, "$conn->{local} $line\n" );
                    if ( $verb eq 'STARTTLS' && $o{tls} && !$conn->{tls} ) {
                        _send( $fh, '220 go ahead' );
                        $fh->blocking(1);
                        my $up = IO::Socket::SSL->start_SSL( $fh, SSL_server => 1, SSL_verify_mode => 0,
                            SSL_cert_file => $o{tls}{cert}, SSL_key_file => $o{tls}{key}, Timeout => 5 );
                        $fh->blocking(0) if $up;
                        $conn->{tls} = 1 if $up;
                        $conn->{buf} = '';
                        _append( $log, "$conn->{local} TLS-" . ( $up ? 'STARTED' : 'FAILED' ) . "\n" );
                        last;
                    }
                    my $reply = $rule->( $verb, $arg, $conn );
                    next unless defined $reply;
                    my $close = $reply =~ s/\0close\z//;
                    _send( $fh, $reply );
                    if ($close) { $sel->remove($fh); delete $c{ fileno $fh }; close $fh; last }
                }
            }
        }
        POSIX::_exit(0);
    }
    close $lsn;
    return bless { pid => $pid, port => $port, log => $log }, 'EmailCheckStandIn::Guard';
}

# The usual mail server: by the local part it is asked to deliver to.
#   alice, bob      accepted (250); starttls => 1 offers STARTTLS
#   nobody          550 (551 gone, 553 elsewhere)
#   greylist        450
#   stallrcpt       says nothing to RCPT
#   anything else   550, unless the domain is catchall.test, which accepts every one
sub default_rule {
    my (%o) = @_;
    return sub {
        my ( $verb, $arg, $conn ) = @_;
        return "250-stand-in\r\n" . ( $o{starttls} && !$conn->{tls} ? "250-STARTTLS\r\n" : '' ) . '250 PIPELINING'
            if $verb eq 'EHLO';
        return '250 ok'                         if $verb eq 'MAIL' || $verb eq 'RSET';
        return "221 bye\0close"                 if $verb eq 'QUIT';
        return '354 no'                         if $verb eq 'DATA';
        if ( $verb eq 'RCPT' ) {
            my ( $l, $d ) = $arg =~ /<([^@>]*)\@([^>]*)>/ ? ( $1, lc $2 ) : ( '', '' );
            return undef if $l eq 'stallrcpt';
            return '550 no such user'      if $l eq 'nobody';
            return '551 user not local'    if $l eq 'gone';
            return '553 bad mailbox name'  if $l eq 'elsewhere';
            return '450 try again later'   if $l eq 'greylist';
            return '554 transaction failed' if $l eq 'blocked';
            return '250 ok'                if $d eq 'catchall.test' || $l eq 'alice' || $l eq 'bob';
            return '550 no such user';
        }
        return '502 not implemented';
    };
}

sub _send { my ( $fh, $text ) = @_; syswrite( $fh, "$text\r\n" ) }

sub _append {
    my ( $path, $text ) = @_;
    open my $fh, '>>', $path or return;
    print {$fh} $text;
    close $fh;
}

sub _tmp {
    my ($name) = @_;
    require File::Temp;
    our $DIR ||= File::Temp::tempdir( 'emailcheck-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    return "$DIR/$name";
}

package EmailCheckStandIn::Guard;

sub port { $_[0]{port} }
sub log  { $_[0]{log} }

# Every line the stand-in logged, or none.
sub lines {
    my ($self) = @_;
    open my $fh, '<', $self->{log} or return ();
    my @l = <$fh>;
    close $fh;
    chomp @l;
    return @l;
}

# How many times it was asked: every line, or only those matching.
sub count {
    my ( $self, $re ) = @_;
    return scalar grep { !defined $re || $_ =~ $re } $self->lines;
}

sub forget { unlink $_[0]{log} }

sub stop {
    my ($self) = @_;
    return unless $self->{pid};
    kill 'TERM', $self->{pid};
    waitpid $self->{pid}, 0;
    $self->{pid} = 0;
    return;
}

sub DESTROY { $_[0]->stop }

1;
