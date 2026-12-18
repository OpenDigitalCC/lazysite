package Lazysite::WarmFork::Launch;

# SM1576 (step 2): STARTING, AWAITING AND STOPPING A WARM-FORK PARENT, FOR ANY ENDPOINT.
#
# Lazysite::WarmFork is a program: it compiles an endpoint once and forks a fresh
# child per request. Something has to start it. The supervisor's service for an
# endpoint did (and still does, calling this); the dev server's --pool starts the
# same program for the same reason. What starting it takes names no feature: the
# endpoint's script, the docroot, the socket, the modules to compile beside the
# endpoint, and any more arguments. So the code lives here once, and a caller says
# which endpoint (ruling 370: core names no extension).
#
# THE PROGRAM STARTS IN A FRESH PERL (exec), never as a fork of the caller, so what
# the parent holds is exactly what it loaded: code (t/lint/272), never the caller's
# configuration reads. Its standard output is a pipe the caller reads for the ready
# line, `lazysite-warm-fork ready <socket>`.
#
# No file-scope state: every value is a parameter (t/lint/269, t/lint/272).
use strict;
use warnings;
use POSIX ();
use IO::Handle;
use IO::Select;
use Time::HiRes ();

our $VERSION = '0.1';

# ( $lib, $program ): the library directory and the program file of the installed
# Lazysite::WarmFork, found from where its wire module was loaded.
sub program {
    require Lazysite::WarmFork::Wire;
    require Cwd;
    my $wf = Cwd::abs_path( $INC{'Lazysite/WarmFork/Wire.pm'} );
    $wf =~ s{/Wire\.pm\z}{.pm};
    ( my $lib = $wf ) =~ s{/Lazysite/WarmFork\.pm\z}{};
    return ( $lib, $wf );
}

# Start the parent. Named arguments: docroot, script, socket (all required),
# preload (array of module names), args (array of more program arguments).
# ( $pid, $reader ) with the reader non-blocking, or the empty list when the
# process cannot be made. A refused start in the child (an exec that fails) is a
# process that exits 127 with its reason on stderr; wait_ready sees it end.
sub start {
    my (%a) = @_;
    for my $k (qw(docroot script socket)) {
        return unless defined $a{$k} && length $a{$k};
    }
    my ( $lib, $prog ) = program();
    my @pre = map { ( '--preload', $_ ) } @{ $a{preload} || [] };
    pipe( my $r, my $w ) or return;
    my $pid = fork();
    return unless defined $pid;
    if ( $pid == 0 ) {
        close $r;
        open( STDOUT, '>&', $w ) or do { print STDERR "cannot redirect the output of the warm-fork parent: $!\n"; POSIX::_exit(127) };
        exec( $^X, '-I', $lib, $prog, '--docroot', $a{docroot}, '--script', $a{script}, '--socket', $a{socket},
            @pre, @{ $a{args} || [] } )
            or do { print STDERR "cannot run the warm-fork parent: $!\n"; POSIX::_exit(127) };
    }
    close $w;
    $r->blocking(0);
    return ( $pid, $r );
}

# 1 when the parent said it was ready within `wait` seconds (default 30); 0 when it
# ended first, closed its output, the wait ran out or `$abort->()` was true. Named
# arguments after the three: wait.
sub wait_ready {
    my ( $pid, $r, $abort, %o ) = @_;
    $abort ||= sub { 0 };
    my $sel   = IO::Select->new($r);
    my $buf   = '';
    my $until = time + ( $o{wait} // 30 );
    while ( time < $until ) {
        return 0 if $abort->();
        if ( $sel->can_read(0.2) ) {
            my $n = sysread( $r, $buf, 4096, length $buf );
            return 0 if defined $n && $n == 0;
        }
        return 1 if $buf =~ /^lazysite-warm-fork ready \S+$/m;
        return 0 if waitpid( $pid, POSIX::WNOHANG() ) == $pid;
    }
    return 0;
}

# TERM the parent and wait for it for `wait` seconds (default 10), then KILL.
# 1 when it ended on TERM, 0 when it had to be killed.
sub stop {
    my ( $pid, %o ) = @_;
    kill 'TERM', $pid;
    my $until = Time::HiRes::time() + ( $o{wait} // 10 );
    while ( Time::HiRes::time() < $until ) {
        my $w = waitpid( $pid, POSIX::WNOHANG() );
        return 1 if $w == $pid || $w == -1; # reaped here, or already reaped by its parent's own reaper
        Time::HiRes::sleep(0.05);
    }
    kill 'KILL', $pid;
    waitpid( $pid, 0 );
    return 0;
}

1;
