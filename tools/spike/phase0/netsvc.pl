#!/usr/bin/perl
# Phase 0 isolation spike: the two listeners the egress cases need, bound to
# loopback addresses only: a ping listener on 127.0.0.2:18080 and
# 127.0.0.3:18080 (the second is outside the allowlist), and a git smart-HTTP
# remote on 127.0.0.2:18081 (HTTP Basic, git http-backend as CGI) so git runs
# through its profile and credential channel against a local bare repository.
# Runs as its own user. Perl core only.
use strict;
use warnings;
use IO::Socket::INET;
use IO::Select;
use MIME::Base64 ();
use POSIX        ();

my $repos = $ENV{P0_REPOS}   // '/srv/p0spike/remote';
my $cred  = $ENV{P0_CRED}    // '/etc/p0spike/httpd.cred';
my $log   = $ENV{P0_HTTPLOG} // '/var/lib/p0spike/httpd.log';
$SIG{CHLD} = 'IGNORE';
$SIG{PIPE} = 'IGNORE';

my @ping = map { IO::Socket::INET->new( LocalAddr => $_, LocalPort => 18080, Listen => 16, ReuseAddr => 1, Proto => 'tcp' ) or die "bind $_:18080: $!\n" } ( '127.0.0.2', '127.0.0.3' );
my $http = IO::Socket::INET->new( LocalAddr => '127.0.0.2', LocalPort => 18081, Listen => 16, ReuseAddr => 1, Proto => 'tcp' ) or die "bind 127.0.0.2:18081: $!\n";
my $sel = IO::Select->new( @ping, $http );
print STDERR "netsvc listening\n";
while (1) {
    for my $s ( $sel->can_read(1) ) {
        my $c = $s->accept or next;
        if ( $s == $http ) {
            my $pid = fork();
            if ( defined $pid && !$pid ) { serve_http($c); POSIX::_exit(0); }
            close $c;
        }
        else {
            syswrite( $c, "pong\n" );
            close $c;
        }
    }
}

sub logline {
    my ($l) = @_;
    if ( open( my $fh, '>>', $log ) ) { print {$fh} "$l\n"; close $fh; }
    return;
}

sub respond {
    my ( $c, $status, $headers, $body ) = @_;
    my $out = "HTTP/1.1 $status\r\nConnection: close\r\nContent-Length: " . length($body) . "\r\n";
    $out .= "$_\r\n" for @$headers;
    print {$c} $out, "\r\n", $body;
    return;
}

sub serve_http {
    my ($c) = @_;
    $SIG{CHLD} = 'DEFAULT';  # the parent's IGNORE would make waitpid fail in git (ECHILD)
    my $buf = '';
    while ( $buf !~ /\r\n\r\n/ && length $buf < 65536 ) {
        my $n = sysread( $c, my $chunk, 4096 );
        last unless $n;
        $buf .= $chunk;
    }
    my ( $head, $rest ) = split /\r\n\r\n/, $buf, 2;
    $rest //= '';
    my @lines = split /\r\n/, $head // '';
    my ( $method, $uri ) = ( shift(@lines) // '' ) =~ /^(\w+)\s+(\S+)/;
    return unless $method;
    my %h    = map { /^([^:]+):\s*(.*)$/ ? ( lc $1 => $2 ) : () } @lines;
    my $want = do { open( my $fh, '<', $cred ) or return; my $l = <$fh>; chomp $l; $l };
    my $auth = '';
    $auth = MIME::Base64::decode_base64($1) if ( $h{authorization} // '' ) =~ /^Basic\s+(\S+)/i;
    if ( $auth ne $want ) {
        logline("method=$method uri=$uri auth=none status=401");
        respond( $c, '401 Unauthorized', ['WWW-Authenticate: Basic realm="p0spike"'], "authentication required\n" );
        return;
    }
    my ($user) = split /:/, $auth, 2;
    my $body   = $rest;
    if ( ( $h{'transfer-encoding'} // '' ) =~ /chunked/i ) {
        my $raw = $rest;
        while ( $raw !~ /(?:^|\r\n)0\r\n\r\n\z/ ) {
            my $n = sysread( $c, my $chunk, 65536 );
            last unless $n;
            $raw .= $chunk;
        }
        $body = '';
        while ( $raw =~ s/^([0-9a-fA-F]+)[^\r\n]*\r\n//s ) {
            my $len = hex $1;
            last if $len == 0;
            $body .= substr( $raw, 0, $len, '' );
            $raw =~ s/^\r\n//;
        }
    }
    else {
        my $len = $h{'content-length'} // 0;
        while ( length $body < $len ) {
            my $n = sysread( $c, my $chunk, 65536 );
            last unless $n;
            $body .= $chunk;
        }
    }
    my ( $path, $qs ) = split /\?/, $uri, 2;
    pipe( my $inr,  my $inw )  or return;
    pipe( my $outr, my $outw ) or return;
    my $pid = fork();
    return unless defined $pid;
    if ( !$pid ) {
        $SIG{CHLD} = 'DEFAULT'; # IGNORE is inherited across exec: git's waitpid would fail with ECHILD
        close $inw;
        close $outr;
        open( STDIN,  '<&', $inr )  or POSIX::_exit(1);
        open( STDOUT, '>&', $outw ) or POSIX::_exit(1);
        %ENV = (
            PATH => '/usr/bin:/bin', GIT_PROJECT_ROOT => $repos, GIT_HTTP_EXPORT_ALL => '1', REQUEST_METHOD => $method,
            PATH_INFO => $path, QUERY_STRING => $qs // '', CONTENT_TYPE => $h{'content-type'} // '', CONTENT_LENGTH => length($body),
            REMOTE_USER => $user, REMOTE_ADDR => '127.0.0.2', HOME => '/nonexistent', GIT_COMMITTER_NAME => 'p0spike', GIT_COMMITTER_EMAIL => 'p0spike@example.invalid',
        );
        $ENV{HTTP_CONTENT_ENCODING} = $h{'content-encoding'} if $h{'content-encoding'};
        { no warnings 'exec'; exec 'git', 'http-backend'; }
        POSIX::_exit(127);
    }
    close $inr;
    close $outw;
    syswrite( $inw, $body );
    close $inw;
    local $/;
    my $cgi = <$outr>;
    close $outr;
    waitpid( $pid, 0 );
    $cgi //= '';
    my ( $ch, $cb ) = split /\r?\n\r?\n/, $cgi, 2;
    $cb //= '';
    my $status = '200 OK';
    my @hdr;
    for my $l ( split /\r?\n/, $ch // '' ) {
        if ( $l =~ /^Status:\s*(.*)$/i ) { $status = $1; next; }
        push @hdr, $l unless $l =~ /^Content-Length:/i;
    }
    my ($code) = $status =~ /^(\d+)/;
    logline( "method=$method uri=$path user=$user auth=ok status=" . ( $code // '?' ) );
    respond( $c, $status, \@hdr, $cb );
    return;
}
