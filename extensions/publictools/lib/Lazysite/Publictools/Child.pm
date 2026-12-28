package Lazysite::Publictools::Child;

# SM1662 step 3: THE SITE'S OWN ENGINE, ASKED THE REQUEST AN ANONYMOUS BROWSER WOULD MAKE.
#
# The extension holds no rule of its own about what a visitor may read. It runs
# lazysite-processor.pl as a child process and takes what that answers, so the
# page's gates, the ACL store, the drafts and `search: false` are decided in the
# one place that decides them (ADR 0001 keeps the processor free of the
# Lazysite:: tree, and this keeps the extension free of a copy of its rules).
#
# THE CHILD'S ENVIRONMENT IS BUILT, NEVER FILTERED. A fresh hash is made of the
# names listed below and nothing else, so a variable the processor learns to read
# tomorrow (an identity header, a trust flag, a session, a cookie) is absent from
# the child until somebody puts it here. The request is a GET with no cookie, no
# Authorization header and no forwarded identity, REMOTE_ADDR being the caller's
# address as the door worked it out.
#
# NO SHELL: list-form exec of the running perl on the processor the one finder
# (Lazysite::Paths::find_processor) locates. The child is held to a time limit
# and the bytes read from it to a cap; one past either is killed (its whole
# process group) and reaped.
#
# NOTHING DIES WITH A VALUE IN ITS MESSAGE. The caller's arguments are in the
# request's path and query; a failure is answered as a short reason word.
use strict;
use warnings;
use IO::Select      ();
use POSIX           ();
use Time::HiRes     qw(time sleep);
use Lazysite::Paths ();

# What the child may have of the door's own environment: where the perl and its
# time zone are, which host the request is for, and how the engine logs. None of
# these says who is asking.
my @PASS = qw(
    PATH PERL5LIB TZ TZDIR LANG LC_ALL
    HTTP_HOST SERVER_NAME SERVER_PORT HTTPS REQUEST_SCHEME
    LAZYSITE_LOG_LEVEL LAZYSITE_LOG_FORMAT LAZYSITE_SYSLOG_DUMP LAZYSITE_SYSLOG_FACILITY
    LAZYSITE_FORWARD_AUDIT LAZYSITE_FORWARD_DIAGNOSTICS
    LAZYSITE_CACHE_DIR LAZYSITE_EXTENSION_DIRS LAZYSITE_DEV_SERVER
);

# The child's environment for one request: { docroot, path, query, addr } and, for a
# POST (step 4), { method, content_type, length, accept }. Nothing else is added: the
# body is the child's STDIN, never a variable.
sub child_env {
    my (%o) = @_;
    my %env;
    for my $k (@PASS) {
        $env{$k} = $ENV{$k} if defined $ENV{$k} && !ref $ENV{$k};
    }
    my $query = defined $o{query}                 ? $o{query} : '';
    my $post  = ( $o{method} // 'GET' ) eq 'POST' ? 1         : 0;
    %env = (
        %env,
        DOCUMENT_ROOT     => $o{docroot},
        GATEWAY_INTERFACE => 'CGI/1.1',
        REQUEST_METHOD    => ( $post ? 'POST' : 'GET' ),
        REDIRECT_URL      => $o{path},
        REQUEST_URI       => $o{path} . ( length $query ? "?$query" : '' ),
        QUERY_STRING      => $query,
        ( $post
            ? ( CONTENT_TYPE => $o{content_type}, CONTENT_LENGTH => $o{length}, ( defined $o{accept} ? ( HTTP_ACCEPT => $o{accept} ) : () ) )
            : ()
        ),
        # The address the door worked out, as the peer. Never a forwarding header.
        ( defined $o{addr} && $o{addr} =~ /\A[0-9A-Fa-f:.]{2,45}\z/ ? ( REMOTE_ADDR => $o{addr} ) : () ),
    );
    return \%env;
}

# Ask the engine, or (step 4) the form handler. %o: docroot, path (an absolute request
# path), query (already encoded), addr, seconds, max_bytes; for a POST also method,
# body (bytes: the child's STDIN), content_type and accept; and script, the file run in
# place of the processor (a real file the caller located). Answers
#   { ok => 1, status, headers => { lc-name => value }, body, oversize => 0|1 }
# or { ok => 0, why => 'timeout' | 'fault' }. The why is a word, never a value.
sub request {
    my (%o) = @_;
    my $proc = defined $o{script} ? $o{script} : Lazysite::Paths::find_processor( $o{docroot} );
    return { ok => 0, why => 'fault' } unless defined $proc && -f $proc;
    my $post = ( $o{method} // 'GET' ) eq 'POST' ? 1        : 0;
    my $sent = $post && defined $o{body}         ? $o{body} : '';
    my $env  = child_env( %o, ( $post ? ( length => length $sent ) : () ) );

    # The body is the child's STDIN: an unnamed temporary file, so a body larger than a
    # pipe holds is never a deadlock between this process and the child.
    my $in;
    if ($post) {
        open $in, '+>', undef or return { ok => 0, why => 'fault' };
        binmode $in;
        print {$in} $sent or return { ok => 0, why => 'fault' };
        seek $in, 0, 0 or return { ok => 0, why => 'fault' };
    }

    pipe( my $rd, my $wr ) or return { ok => 0, why => 'fault' };
    local $SIG{CHLD} = 'DEFAULT';
    local $SIG{PIPE} = 'IGNORE';
    my $pid = fork;
    return { ok => 0, why => 'fault' } unless defined $pid;
    if ( !$pid ) {
        close $rd;
        setpgrp( 0, 0 );
        if   ($post) { open STDIN, '<&', $in         or POSIX::_exit(126) }
        else         { open STDIN, '<',  '/dev/null' or POSIX::_exit(126) }
        open STDOUT, '>&', $wr or POSIX::_exit(126);
        %ENV = %{$env};
        { exec {$^X} $^X, $proc }
        POSIX::_exit(127);
    }
    close $wr;
    close $in if $in;

    my $deadline = time() + $o{seconds};
    my ( $buf, $oversize, $timed_out ) = ( '', 0, 0 );
    my $sel = IO::Select->new($rd);
    while (1) {
        my $left = $deadline - time();
        if ( $left <= 0 ) { $timed_out = 1; last }
        my @ready = $sel->can_read( $left > 0.5 ? 0.5 : $left );
        next unless @ready;
        my $got = sysread( $rd, my $chunk, 65536 );
        next if !defined $got && $!{EINTR};
        last if !defined $got || $got == 0;
        $buf .= $chunk;
        if ( length $buf > $o{max_bytes} ) {
            $oversize = 1;
            $buf      = substr( $buf, 0, $o{max_bytes} );
            last;
        }
    }
    close $rd;

    # A child that closed its output and runs on is given what is left of its time.
    my $reaped = 0;
    if ( !$timed_out && !$oversize ) {
        while (1) {
            my $w = waitpid( $pid, POSIX::WNOHANG() );
            if ( $w == $pid || $w == -1 ) { $reaped    = 1; last }
            if ( time() >= $deadline )    { $timed_out = 1; last }
            sleep(0.02);
        }
    }
    if ( !$reaped ) {
        kill 'KILL', -$pid;
        kill 'KILL', $pid;
        waitpid( $pid, 0 );
    }
    return { ok => 0, why => 'timeout' } if $timed_out;

    my ( $head, $body ) = split /\r?\n\r?\n/, $buf, 2;
    return { ok => 0, why => 'fault' } unless defined $head && length $head;
    my %h;
    for my $line ( split /\r?\n/, $head ) {
        next unless $line =~ /\A([A-Za-z][A-Za-z0-9-]*):[ \t]*(.*)\z/;
        $h{ lc $1 } //= $2;
    }
    my $status = 200;
    if ( defined $h{status} ) {
        $h{status} =~ /\A(\d{3})\b/ or return { ok => 0, why => 'fault' };
        $status = 0 + $1;
    }
    elsif ( defined $h{location} ) {
        $status = 302;
    }
    return { ok => 1, status => $status, headers => \%h, body => ( $body // '' ), oversize => $oversize };
}

1;
