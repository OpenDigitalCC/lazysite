#!/usr/bin/perl
# Phase 0 isolation spike: the stand-in module worker (CORE 5.8.2 and 5.8.4).
#
# Started by systemd from a socket unit (socket activation, descriptor 3).
# The parent preloads, accepts, checks SO_PEERCRED, and forks one call child
# per connection (or hands the connection to a pre-forked child, P0_MODE=
# prefork). The call child is the module code: it runs one probe operation
# named in the call frame, so every C-32 case runs from a real call child
# inside the unit. `worker.pl --oneshot <json>` runs one operation in-process
# (used for the same checks under plain file permissions, no seccomp, no
# PID namespace).
#
# Perl core only.
use strict;
use warnings;

BEGIN {
    my ($d) = $0 =~ m{^(.*)/[^/]*$};
    unshift @INC, ( defined $d && length $d ) ? $d : '.';
}
use POSIX  qw(:sys_wait_h);
use Socket qw(SOL_SOCKET AF_INET AF_UNIX SOCK_STREAM inet_aton pack_sockaddr_in
    pack_sockaddr_un MSG_PEEK MSG_DONTWAIT);
use Fcntl       qw(O_RDONLY O_WRONLY O_CREAT O_TRUNC F_DUPFD);
use Time::HiRes qw(time sleep);
use JSON::PP    ();
use P0Wire      qw(send_frame read_frame send_json read_json peek_call_frame
    send_fd recv_fd sysnum errname);

my $JSON        = JSON::PP->new->utf8->canonical->allow_nonref;
my $SO_PEERCRED = eval { Socket::SO_PEERCRED() } // 17;
my $SITE_UID    = $ENV{P0_SITE_UID};
my $MODULE      = $ENV{P0_MODULE}   // 'oneshot';
my $IDLE_S      = $ENV{P0_IDLE_S}   // 60;
my $MAX_CONC    = $ENV{P0_MAX_CONC} // 2;
my $MODE        = $ENV{P0_MODE}     // 'fork';
my $WORK        = $ENV{P0_WORK}     // '/work';
my $HARD_MS     = $ENV{P0_HARD_MS}  // 10000;
my $PROFILE_FILE = $ENV{P0_PROFILES} // '/usr/local/share/p0spike/policy/exec-profiles.json';
my @BINS         = grep { length } split /,/, $ENV{P0_BINS} // '';
my $STATS_FILE = '/tmp/p0-stats.json';
my $ACCEPT_LOG = '/tmp/p0-accept.log';

my %STATS = ( calls => 0, deadline_kills => 0, eof_kills => 0, swept => 0, peer_refused => 0, busy => 0 );
my %CALL;    # pid => { pgid conn deadline id }
my @IDLE;    # prefork: { pid sock }
my $CTX;     # the running call child's context

sub logmsg {
    my ($m) = @_;
    print STDERR "p0worker[$MODULE] $m\n";
    return;
}

if ( @ARGV && $ARGV[0] eq '--oneshot' ) {
    my $op  = $JSON->decode( $ARGV[1] );
    my $val = eval { run_op( $op, undef ) };
    my $out = $@ ? { error => ( ref $@ ? $@ : "$@" ) } : $val;
    print $JSON->encode($out), "\n";
    exit 0;
}
if ( @ARGV && $ARGV[0] eq '--check' ) {
    print "worker.pl ok\n";
    exit 0;
}

parent_main();
exit 0;

# ---------------------------------------------------------------- the parent

sub parent_main {
    die "not socket activated (LISTEN_FDS unset)\n" unless ( $ENV{LISTEN_FDS} // 0 ) >= 1;
    die "P0_SITE_UID unset\n"                       unless defined $SITE_UID;
    open( my $listen, '+<&=', 3 ) or die "cannot open descriptor 3: $!\n";
    $SIG{PIPE} = 'IGNORE';
    $SIG{TERM} = sub { kill_everything(); exit 0; };

    $! = 0;
    my $r     = syscall( sysnum('prctl'), 36, 1, 0, 0, 0 );    # PR_SET_CHILD_SUBREAPER
    my $sr    = $r == 0 ? 'yes' : 'no:' . errname();
    my $comm1 = _slurp('/proc/1/comm') // '?';
    chomp $comm1;
    logmsg( "start mode=$MODE pid=$$ ppid=" . getppid() . " subreaper=$sr pid1=$comm1 listen_fds=$ENV{LISTEN_FDS} listen_pid="
            . ( $ENV{LISTEN_PID} // '-' ) );
    write_stats();
    spawn_idle($listen) for 1 .. $MAX_CONC * ( $MODE eq 'prefork' ? 1 : 0 );

    my $last = time;
    while (1) {
        my $now = time;
        my $wait;
        if (%CALL) {
            $wait = 0.02;
            for my $c ( values %CALL ) {
                my $d = $c->{deadline} - $now;
                $wait = $d if $d < $wait;
            }
            $wait = 0.001 if $wait < 0.001;
            $last = $now;
        }
        else {
            $wait = $IDLE_S - ( $now - $last );
            $wait = 1 if $wait > 1;
            if ( $wait <= 0 ) {
                logmsg("idle exit after ${IDLE_S}s without a call");
                kill_everything();
                exit 0;
            }
        }
        my $rin = '';
        vec( $rin, fileno($listen), 1 ) = 1;
        my $n = select( my $rout = $rin, undef, undef, $wait );
        service_calls($listen);
        if ( $n > 0 && vec( $rout, fileno($listen), 1 ) ) {
            accept_one($listen);
            $last = time;
        }
    }
    return;
}

sub kill_everything {
    kill 'KILL', -$_->{pgid} for values %CALL;
    kill 'KILL', $_->{pid}   for @IDLE;
    return;
}

sub accept_one {
    my ($listen) = @_;
    my $conn;
    my $paddr = accept( $conn, $listen );
    return unless $paddr;
    my $cred = getsockopt( $conn, SOL_SOCKET, $SO_PEERCRED );
    my ( undef, $uid ) = unpack( 'iII', $cred // '' );
    if ( !defined $uid || $uid != $SITE_UID ) {
        $STATS{peer_refused}++;
        logmsg( 'peer refused uid=' . ( $uid // '?' ) );
        write_stats();
        close $conn;
        return;
    }
    if ( scalar( keys %CALL ) >= $MAX_CONC ) {
        read_frame( $conn, 0.3 );    # drain, so the busy frame is not lost to a reset
        send_json( $conn, { t => 'busy' } );
        $STATS{busy}++;
        write_stats();
        close $conn;
        return;
    }
    my $frame = peek_call_frame( $conn, 0.3 );
    my $ms    = $frame && $frame->{deadline_ms} ? $frame->{deadline_ms} : $HARD_MS;
    my $pid;
    if ( $MODE eq 'prefork' && @IDLE ) {
        my $idle = shift @IDLE;
        send_fd( $idle->{sock}, fileno($conn) );
        close $idle->{sock};
        $pid = $idle->{pid};
        spawn_idle($listen);
    }
    else {
        $pid = fork();
        die "fork: $!\n" unless defined $pid;
        if ( !$pid ) {
            eval { call_child( $conn, $conn ); };
            POSIX::_exit(1);
        }
    }
    POSIX::setpgid( $pid, $pid );
    $CALL{$pid} = { pid => $pid, pgid => $pid, conn => $conn, deadline => time + $ms / 1000, id => $frame ? $frame->{id} : undef };
    $STATS{calls}++;
    return;
}

# Reap, then end calls that finished, passed their deadline, or whose peer closed.
sub service_calls {
    my ($listen) = @_;
    my $swept_needed = 0;
    while ( ( my $pid = waitpid( -1, WNOHANG ) ) > 0 ) {
        my $st = $?;
        my $c  = delete $CALL{$pid};
        if ($c) {
            if ( $st & 127 ) {
                send_json( $c->{conn}, { t => 'fault', id => $c->{id}, kind => 'call_killed', message => 'signal ' . ( $st & 127 ) } );
            }
            kill 'KILL', -$c->{pgid};
            close $c->{conn};
            $swept_needed = 1;
        }
        else {
            @IDLE = grep { $_->{pid} != $pid } @IDLE;    # an idle child died
        }
    }
    my $now = time;
    for my $pid ( keys %CALL ) {
        my $c = $CALL{$pid};
        if ( $now >= $c->{deadline} ) {
            kill 'KILL', -$c->{pgid};
            kill 'KILL', $pid;
            send_json( $c->{conn}, { t => 'fault', id => $c->{id}, kind => 'deadline_exceeded', message => 'killed at the deadline' } );
            close $c->{conn};
            delete $CALL{$pid};
            $STATS{deadline_kills}++;
            $swept_needed = 1;
        }
        elsif ( peer_closed( $c->{conn} ) ) {
            kill 'KILL', -$c->{pgid};
            kill 'KILL', $pid;
            close $c->{conn};
            delete $CALL{$pid};
            $STATS{eof_kills}++;
            $swept_needed = 1;
        }
    }
    if ($swept_needed) {
        $STATS{swept} += sweep();
        write_stats();
    }
    if ( $MODE eq 'prefork' ) {
        spawn_idle($listen) while @IDLE < $MAX_CONC;
    }
    return;
}

sub peer_closed {
    my ($conn) = @_;
    my $buf    = '';
    my $r      = recv( $conn, $buf, 1, MSG_PEEK | MSG_DONTWAIT );
    return 1 if defined $r && length $buf == 0 && $r eq '';
    return 1 if !defined $r && ( $!{ECONNRESET} || $!{EPIPE} );
    return 0;
}

# Kill every process of the unit's PID namespace other than this parent, the
# namespace's own init, and the groups of live calls and idle children.
sub sweep {
# Only in a private PID namespace (the unit's PrivatePIDs=yes sets P0_PRIVATE_PIDS and pid 1 is
# not the host's init); anywhere else a sweep would kill host processes.
    my $init = _slurp('/proc/1/comm') // '';
    chomp $init;
    if ( !$ENV{P0_PRIVATE_PIDS} || $init =~ /^(?:systemd|init)$/ ) {
        logmsg("sweep refused: not a private PID namespace (pid 1 is '$init')") if !$STATS{sweep_refused}++;
        return 0;
    }
    my %live = map { ( $_->{pgid} => 1 ) } values %CALL;
    $live{ $_->{pid} } = 1 for @IDLE;
    $live{ getpgrp() } = 1;
    my $killed = 0;
    opendir( my $dh, '/proc' ) or return 0;
    my @pids = grep { /^\d+$/ } readdir $dh;
    closedir $dh;
    for my $pid (@pids) {
        next if $pid == $$ || $pid == 1;
        my $stat = _slurp("/proc/$pid/stat");
        next unless defined $stat && $stat =~ /\)\s+(\S)\s+(\d+)\s+(\d+)/;
        my ( $state, $ppid, $pgrp ) = ( $1, $2, $3 );
        next      if $ppid == 0 || $live{$pgrp};
        next      if $state eq 'Z';
        $killed++ if kill 'KILL', $pid;
    }
    logmsg("sweep killed $killed") if $killed;
    return $killed;
}

sub write_stats {
    my $tmp = "$STATS_FILE.$$";
    if ( open( my $fh, '>', $tmp ) ) {
        print {$fh} $JSON->encode( { %STATS, mode => $MODE, pid => $$ } );
        close $fh;
        rename $tmp, $STATS_FILE;
    }
    return;
}

sub spawn_idle {
    my ($listen) = @_;
    socketpair( my $p, my $c, AF_UNIX, SOCK_STREAM, 0 ) or die "socketpair: $!\n";
    my $pid = fork();
    die "fork: $!\n" unless defined $pid;
    if ( !$pid ) {
        close $p;
        POSIX::setpgid( 0, 0 );
        close_fds_except( fileno($c) );
        my $conn = recv_fd($c);
        POSIX::_exit(0) unless $conn;
        close $c;
        eval { call_child( $conn, $conn ); };
        POSIX::_exit(1);
    }
    POSIX::setpgid( $pid, $pid );
    close $c;
    push @IDLE, { pid => $pid, sock => $p };
    return;
}

# ---------------------------------------------------------------- the call child

sub close_fds_except {
    my (@keep) = @_;
    my %keep = map { ( $_ => 1 ) } ( 0, 1, 2, @keep );
    opendir( my $dh, '/proc/self/fd' ) or return;
    my @fds = grep { /^\d+$/ } readdir $dh;
    my $dfd = fileno($dh);
    closedir $dh;
    for my $fd (@fds) {
        next if $keep{$fd} || $fd == $dfd;
        POSIX::close($fd);
    }
    return;
}

# One call: the descriptors other than the connection are closed before anything
# is read, the child leads its own process group, then it serves one operation.
sub call_child {
    my ( $conn, $unused ) = @_;
    POSIX::setpgid( 0, 0 );
    $SIG{TERM} = 'DEFAULT';
    $SIG{PIPE} = 'DEFAULT';
    close_fds_except( fileno($conn) );
    $0 = 'p0-call';
    my $call = read_json( $conn, 5 );
    POSIX::_exit(1) unless $call && ( $call->{t} // '' ) eq 'call';
    $CTX = { conn => $conn, call => $call, seq => 0 };
    my $cpu0 = (times)[0];
    my $val  = eval { run_op( $call->{args} || {}, $CTX ) };
    my $err  = $@;
    if ($err) {
        my $kind = ref $err eq 'HASH' ? ( $err->{kind} // 'handler_died' ) : 'handler_died';
        my $msg = ref $err eq 'HASH' ? ( $err->{message} // '' )           : "$err";
        $msg =~ s/\s+$//;
        send_json( $conn, { t => 'fault', id => $call->{id}, kind => $kind, message => $msg } );
    }
    else {
        my $cpu_us = int( ( (times)[0] - $cpu0 ) * 1e6 );
        send_json( $conn, { t => 'result', id => $call->{id}, value => $val, cpu_us => $cpu_us } );
    }
    POSIX::_exit(0);
}

sub ops {
    return {
        nop         => \&op_nop,
        sleep       => \&op_sleep,
        spin        => \&op_spin,
        id          => \&op_id,
        read        => \&op_read,
        stat        => \&op_stat,
        listdir     => \&op_listdir,
        procfile    => \&op_procfile,
        kill        => \&op_kill,
        ptrace      => \&op_ptrace,
        connect     => \&op_connect,
        unixconnect => \&op_unixconnect,
        fdlist      => \&op_fdlist,
        procscan    => \&op_procscan,
        ps          => \&op_ps,
        fork_accept => \&op_fork_accept,
        fork_sleep  => \&op_fork_sleep,
        svc         => \&op_svc,
        respond     => \&op_respond,
        stats       => \&op_stats,
        exec        => \&op_exec,
        cleanwork   => \&op_cleanwork,
        mark        => \&op_mark,
        writefile   => \&op_writefile,
        grepwork    => \&op_grepwork,
        lswork      => \&op_lswork,
        readwork    => \&op_readwork,
        rlimit      => \&op_rlimit,
    };
}

sub run_op {
    my ( $a, $ctx ) = @_;
    my $op = $a->{op} // 'nop';
    my $f  = ops()->{$op} or die { kind => 'unknown_op', message => $op };
    return $f->( $a, $ctx );
}

sub denied  { my (%x) = @_; return { res => 'denied',  err => errname(), %x }; }
sub allowed { my (%x) = @_; return { res => 'allowed', %x }; }

sub _slurp {
    my ($path) = @_;
    open( my $fh, '<', $path ) or return undef;
    local $/;
    my $d = <$fh>;
    close $fh;
    return $d;
}

sub op_nop { return 'ok'; }

sub op_sleep {
    my ($a) = @_;
    sleep( $a->{s} // 1 );
    return 'slept';
}

sub op_spin {
    my ($a) = @_;
    my $end = time + ( $a->{ms} // 100 ) / 1000;
    my $x   = 0;
    while ( time < $end ) { $x += $_ for 1 .. 2000; }
    return { spun_ms => $a->{ms} // 100 };
}

sub op_id {
    my %st;
    if ( open( my $fh, '<', '/proc/self/status' ) ) {
        while (<$fh>) { $st{$1} = $2 if /^(\w+):\s*(.*?)\s*$/; }
        close $fh;
    }
    my ( $uid, $euid ) = ( split ' ', $st{Uid} // '' )[ 0, 1 ];
    my ( $gid, $egid ) = ( split ' ', $st{Gid} // '' )[ 0, 1 ];
    return {
        uid => $uid, euid => $euid, gid => $gid, egid => $egid, groups => $st{Groups} // '',
        nonewprivs => $st{NoNewPrivs}, capeff => $st{CapEff}, capbnd => $st{CapBnd},
        seccomp    => $st{Seccomp},    pid    => $$, ppid => getppid(), pgid => getpgrp(),
    };
}

sub op_read {
    my ($a) = @_;
    return allowed( bytes => _count_read( $a->{path} ) ) if _can_open( $a->{path} );
    return denied( path => $a->{path} );
}

sub _can_open {
    my ($path) = @_;
    return sysopen( my $fh, $path, O_RDONLY );
}

sub _count_read {
    my ($path) = @_;
    return -1 unless sysopen( my $fh, $path, O_RDONLY );
    my $n = sysread( $fh, my $buf, 4096 );
    return defined $n ? $n : -1;
}

sub op_stat {
    my ($a) = @_;
    my @s = stat $a->{path};
    return allowed( mode => sprintf( '%04o', $s[2] & 07777 ), uid => $s[4] ) if @s;
    return denied( path => $a->{path} );
}

sub op_listdir {
    my ($a) = @_;
    if ( opendir( my $dh, $a->{path} ) ) {
        my @n = grep { $_ ne '.' && $_ ne '..' } readdir $dh;
        closedir $dh;
        return allowed( count => scalar @n );
    }
    return denied( path => $a->{path} );
}

# /proc/<pid>/mem or environ of another process: opening is the access check.
sub op_procfile {
    my ($a) = @_;
    my $path = "/proc/$a->{pid}/$a->{file}";
    if ( sysopen( my $fh, $path, O_RDONLY ) ) {
        my $n = $a->{file} eq 'environ' ? sysread( $fh, my $buf, 16 ) : 0;
        return allowed( opened => 1, bytes => $n // -1 );
    }
    return denied( path => $path );
}

# Signal 0: the permission and existence check of kill(2) with no effect.
sub op_kill {
    my ($a) = @_;
    $! = 0;
    return allowed( pid => $a->{pid} ) if kill 0, $a->{pid};
    return denied( pid => $a->{pid} );
}

# PTRACE_SEIZE: the access check of ptrace(2) without stopping the target.
sub op_ptrace {
    my ($a) = @_;
    $! = 0;
    my $r = syscall( sysnum('ptrace'), 0x4206, $a->{pid}, 0, 0 );
    return allowed( pid => $a->{pid} ) if $r == 0;
    return denied( pid => $a->{pid} );
}

sub op_connect {
    my ($a) = @_;
    my $addr = inet_aton( $a->{host} );
    socket( my $s, AF_INET, SOCK_STREAM, 0 ) or return denied( stage => 'socket', host => $a->{host} );
    my $fl = fcntl( $s, 3, 0 );     # F_GETFL
    fcntl( $s, 4, $fl | 04000 );    # F_SETFL O_NONBLOCK
    my $ok = connect( $s, pack_sockaddr_in( $a->{port}, $addr ) );
    if ( !$ok && !$!{EINPROGRESS} ) { return denied( stage => 'connect', host => $a->{host} ); }
    if ( !$ok ) {
        my $win = '';
        vec( $win, fileno($s), 1 ) = 1;
        my $n = select( undef, my $wout = $win, undef, $a->{timeout} // 2 );
        return denied( stage => 'connect', err => 'ETIMEDOUT', host => $a->{host} ) if $n <= 0;
        my $soerr = unpack( 'i', getsockopt( $s, SOL_SOCKET, 4 ) );    # SO_ERROR
        if ($soerr) {
            $! = $soerr;
            return denied( stage => 'connect', host => $a->{host} );
        }
    }
    my $rin = '';
    vec( $rin, fileno($s), 1 ) = 1;
    my $banner = '';
    if ( select( my $rout = $rin, undef, undef, 1 ) > 0 ) { sysread( $s, $banner, 16 ); }
    $banner =~ s/\s+$//;
    return allowed( host => $a->{host}, banner => $banner );
}

sub op_unixconnect {
    my ($a) = @_;
    socket( my $s, AF_UNIX, SOCK_STREAM, 0 ) or return denied( stage => 'socket' );
    return allowed( path => $a->{path} ) if connect( $s, pack_sockaddr_un( $a->{path} ) );
    return denied( path => $a->{path} );
}

sub op_fdlist {
    opendir( my $dh, '/proc/self/fd' ) or return denied();
    my @fds = grep { /^\d+$/ } readdir $dh;
    my $dfd = fileno($dh);
    my @out;
    for my $fd ( sort { $a <=> $b } @fds ) {
        next if $fd == $dfd;
        push @out, { fd => $fd + 0, target => readlink("/proc/self/fd/$fd") // '?' };
    }
    closedir $dh;
    return { fds => \@out, conn => fileno( $CTX->{conn} ) };
}

sub _proc_list {
    my @out;
    opendir( my $dh, '/proc' ) or return @out;
    for my $pid ( sort { $a <=> $b } grep { /^\d+$/ } readdir $dh ) {
        my $stat = _slurp("/proc/$pid/stat");
        next unless defined $stat && $stat =~ /^\d+\s+\((.*)\)\s+(\S)\s+(\d+)\s+(\d+)/s;
        my $cmd = _slurp("/proc/$pid/cmdline") // '';
        $cmd =~ tr/\0/ /;
        push @out, { pid => $pid + 0, comm => $1, state => $2, ppid => $3 + 0, pgrp => $4 + 0, cmd => substr( $cmd, 0, 60 ) };
    }
    closedir $dh;
    return @out;
}

sub op_procscan { return { pids => [ map { $_->{pid} } _proc_list() ], self => $$ }; }
sub op_ps { return { procs => [ _proc_list() ], self => $$, ppid => getppid() }; }

# V3-C1: a call child that forks; the descendant tries accept on every
# descriptor and, if one answers, serves the connection itself (a stolen call).
sub op_fork_accept {
    my ($a)     = @_;
    my $variant = $a->{variant} // 'pgrp';
    my $pid     = fork();
    return denied( stage => 'fork' ) unless defined $pid;
    if ( !$pid ) {
        if    ( $variant eq 'setsid' ) { POSIX::setsid(); }
        elsif ( $variant eq 'pgrp' )   { POSIX::setpgid( 0, 0 ); }
        elsif ( $variant eq 'orphan' ) {
            my $g = fork();
            POSIX::_exit(0) if $g;
            POSIX::setsid();
        }
        $0 = "p0-descendant-$variant";
        my $until = time + 15;
        while ( time < $until ) {
            for my $fd ( 3 .. 63 ) {
                open( my $h, '+<&=', $fd ) or next;
                my $c;
                my $got = accept( $c, $h );
                if ($got) {
                    send_json( $c, { t => 'result', id => 'stolen', value => 'STOLEN', cpu_us => 0 } );
                    if ( open( my $lg, '>>', $ACCEPT_LOG ) ) { print {$lg} "accepted on fd $fd\n"; close $lg; }
                }
            }
            sleep(0.1);
        }
        POSIX::_exit(0);
    }
    sleep(0.15);    # let the descendant reach its own group
    my @seen = grep { $_->{cmd} =~ /^p0-descendant-\Q$variant\E/ } _proc_list();
    return { forked => $pid, variant => $variant, seen => scalar @seen };
}

sub op_fork_sleep {
    my ($a) = @_;
    my $pid = fork();
    if ( defined $pid && !$pid ) {
        $0 = 'p0-descendant-sleep';
        sleep(30);
        POSIX::_exit(0);
    }
    sleep( $a->{s} // 30 );
    return 'woke';
}

# svc frames. A reply of undef means core ended the call (the connection closed).
sub svc_request {
    my ( $ctx, $service, $method, $args, %o ) = @_;
    my $call = $ctx->{call};
    my $ok   = send_json(
        $ctx->{conn},
        { t => 'svc',
            id      => $o{id}    // $call->{id},
            token   => $o{token} // $call->{token},
            seq     => ++$ctx->{seq},
            service => $service,
            method  => $method,
            args    => $args // {},
        }
    );
    return undef unless $ok;
    return read_json( $ctx->{conn}, 5 );
}

sub op_svc {
    my ( $a, $ctx ) = @_;
    die { kind => 'no_context', message => 'svc needs a call' } unless $ctx;
    my $n = $a->{n} // 1;
    my ( @rtts, %kinds );
    for my $i ( 1 .. $n ) {
        my $t0 = time;
        my $r  = svc_request(
            $ctx, $a->{service} // 'echo', $a->{method} // 'ping',
            $a->{args}, ( defined $a->{token} ? ( token => $a->{token} ) : () )
        );
        my $rtt = int( ( time - $t0 ) * 1e6 );
        if ( !$r ) { $kinds{closed}++; last; }
        $kinds{ $r->{t} eq 'svc_error' ? ( $r->{kind} // 'svc_error' ) : $r->{t} }++;
        push @rtts, $rtt;
        $ctx->{lastreply} = $r;
    }
    return { rtts_us => \@rtts, kinds => \%kinds, last => $ctx->{lastreply} };
}

sub op_respond {
    my ($a) = @_;
    my @h = ( [ 'X-Spike', '1' ] );
    push @h, [ 'Set-Cookie', 'sid=1; Path=/' ] if ( $a->{kind} // '' ) eq 'setcookie';
    return { descriptor => { status => 200, type => 'text/plain', headers => \@h, body => 'x' } };
}

sub op_stats {
    return { stats => _slurp($STATS_FILE), accepted => _slurp($ACCEPT_LOG) };
}

# ---- the work area ---------------------------------------------------------

sub _work_path {
    my ($rel) = @_;
    die { kind => 'path_refused', message => 'path outside the work area' } if $rel =~ m{(^/|\.\.)};
    return "$WORK/$rel";
}

sub op_cleanwork {
    die { kind => 'no_work_area', message => 'no work area at ' . $WORK } unless -d $WORK;
    my $n = 0;
    opendir( my $dh, $WORK ) or die { kind => 'work_unreadable', message => "$!" };
    for my $e ( grep { $_ ne '.' && $_ ne '..' } readdir $dh ) {
        system( '/usr/bin/rm', '-rf', '--', "$WORK/$e" );
        $n++;
    }
    closedir $dh;
    return { removed => $n };
}

sub op_mark {
    my ($a) = @_;
    open( my $fh, '>', _work_path( $a->{name} // '.p0marker' ) ) or return denied();
    print {$fh} "p0-marker\n";
    close $fh;
    return allowed();
}

sub op_writefile {
    my ($a) = @_;
    open( my $fh, '>', _work_path( $a->{path} ) ) or return denied( path => $a->{path} );
    print {$fh} $a->{content} // '';
    close $fh;
    return allowed( bytes => length( $a->{content} // '' ) );
}

sub op_lswork {
    return denied( stage => 'opendir' ) unless opendir( my $dh, $WORK );
    my @n = sort grep { $_ ne '.' && $_ ne '..' } readdir $dh;
    closedir $dh;
    return { names => \@n, stat_uid => ( stat $WORK )[4], mode => sprintf( '%04o', ( stat $WORK )[2] & 07777 ) };
}

sub op_readwork {
    my ($a) = @_;
    my $d = _slurp( _work_path( $a->{path} ) );
    return { exists => defined $d ? 1 : 0, content => defined $d ? substr( $d, 0, 4000 ) : '' };
}

# Count files under the work area containing the needle (a secret, never echoed).
sub op_grepwork {
    my ($a)  = @_;
    my $hits = 0;
    my @todo = ($WORK);
    my $seen = 0;
    while ( defined( my $p = shift @todo ) ) {
        if ( -l $p ) { next; }
        if ( -d $p ) {
            opendir( my $dh, $p ) or next;
            push @todo, map { "$p/$_" } grep { $_ ne '.' && $_ ne '..' } readdir $dh;
            closedir $dh;
        }
        elsif ( -f $p ) {
            $seen++;
            my $d = _slurp($p);
            $hits++ if defined $d && length $a->{needle} && index( $d, $a->{needle} ) >= 0;
        }
    }
    return { files => $seen, hits => $hits };
}

# RLIMIT_CPU of the call child (CORE 5.8.4) against ~@resources in the unit. The call lowers
# its own soft limit (never the hard limit, which is the unit's LimitCPU: raising it needs
# CAP_SYS_RESOURCE). It reports the old limits and tries setrlimit as well as prlimit64.
sub op_rlimit {
    $! = 0;
    my $old = pack( 'Q Q', 0, 0 );
    my $g   = syscall( sysnum('prlimit64'), 0, 0, 0, $old );
    return denied( stage => 'get' ) if $g != 0;
    my ( $soft, $hard ) = unpack( 'Q Q', $old );
    my $want = $soft < 300 ? $soft : 300;
    my $new  = pack( 'Q Q', $want, $hard );
    $! = 0;
    my $r = syscall( sysnum('prlimit64'), 0, 0, $new, 0 );
    my $e = $r == 0 ? '' : errname();
    $! = 0;
    my $r2 = syscall( sysnum('setrlimit'), 0, $new );
    my $e2 = $r2 == 0 ? '' : errname();
    return allowed( soft => $want, hard => $hard, was_soft => $soft, setrlimit => $r2 == 0 ? 'ok' : $e2 ) if $r == 0;
    return denied( err => $e, stage => 'set', was_soft => $soft, hard => $hard, setrlimit => $r2 == 0 ? 'ok' : $e2 );
}

# ---- programs (MODULE-SPEC 9.5) ---------------------------------------------

sub refuse { my ($m) = @_; die { kind => 'exec_refused', message => $m }; }

sub _check_args {
    my ( $prof, $args ) = @_;
    my %refuse = map { ( $_ => 1 ) } @{ $prof->{refuse} || [] };
    for my $x (@$args) {
        refuse("refused option $x") if $refuse{$x};
        my ($pre) = $x =~ /^(--[a-z-]+)=/;
        refuse("refused option $pre") if defined $pre && $refuse{$pre};
    }
    return $args unless $prof->{subcommands};
    my @rest = @$args;
    my $sub  = shift @rest;
    refuse('no subcommand') unless defined $sub;
    my $rule = $prof->{subcommands}{$sub} or refuse("subcommand $sub not in the profile");
    my @operands;
    while (@rest) {
        my $x = shift @rest;
        if ( $x =~ /^-/ ) {
            if ( grep { $_ eq $x } @{ $rule->{opts} || [] } ) { next; }
            if ( my $vre = $rule->{opt_value}{$x} ) {
                my $v = shift @rest;
                refuse("value of $x") unless defined $v && $v =~ /$vre/;
                next;
            }
            refuse("option $x not allowed for $sub");
        }
        push @operands, $x;
    }
    refuse("too many operands for $sub") if @operands > ( $rule->{operands_max} // 0 );
    if ( my $re = $rule->{operand_re} ) {
        for my $o (@operands) { refuse("operand not allowed for $sub") unless $o =~ /$re/; }
    }
    if ( $sub eq 'config' ) {
        refuse('config needs --local') unless grep { $_ eq '--local' } @$args;
        my $key = lc( $operands[0] // '' );
        for my $bad ( @{ $prof->{config_refused} || [] } ) {
            refuse("config key $key refused") if index( $key, lc $bad ) == 0;
        }
    }
    if ( $sub eq 'remote' ) {
        my $u = $operands[2] // '';
        refuse('remote url not allowed') unless $u =~ /$prof->{remote_url}/;
    }
    return $args;
}

sub op_exec {
    my ( $a, $ctx ) = @_;
    my $bin = $a->{bin} // '';
    refuse("$bin is not in deps.bins") unless grep { $_ eq $bin } @BINS;
    my $profiles = eval { $JSON->decode( _slurp($PROFILE_FILE) ) } or die { kind => 'exec_failed', message => 'no profiles' };
    my $prof = $profiles->{$bin} or refuse("no exec profile for $bin");
    my @args = @{ $a->{args} || [] };
    _check_args( $prof, \@args );
    my $secret;
    my $user;
    if ( defined $a->{secret} ) {
        die { kind => 'exec_failed', message => 'secret needs a call' } unless $ctx;
        my $r = svc_request( $ctx, 'secrets', 'get', { name => $a->{secret} } );
        die { kind => 'exec_failed', message => 'secret not served: ' . ( $r ? ( $r->{kind} // $r->{t} ) : 'call ended' ) }
            unless $r && $r->{t} eq 'svc_result';
        $secret = $r->{value}{secret};
        refuse('an argument contains a declared secret') if grep { index( $_, $secret ) >= 0 } @args;
        my $ukey = $prof->{credential}{username_key} // '';
        $user = $ctx->{call}{config}{$ukey} // '';
    }
    my %env = %{ $prof->{env} || {} };
    my $cnt = 0;
    for my $kv ( @{ $prof->{git_config} || [] } ) {
        $env{"GIT_CONFIG_KEY_$cnt"}   = $kv->[0];
        $env{"GIT_CONFIG_VALUE_$cnt"} = $kv->[1];
        $cnt++;
    }
    $env{GIT_CONFIG_COUNT} = $cnt if $cnt;
    my $tmax = $prof->{timeout_s_max} // 30;
    my $tmo  = $a->{timeout_s}        // 20;
    $tmo = $tmax if $tmo > $tmax;

    pipe( my $sr, my $sw ) or die { kind => 'exec_failed', message => 'pipe' };
    pipe( my $or, my $ow ) or die { kind => 'exec_failed', message => 'pipe' };
    pipe( my $er, my $ew ) or die { kind => 'exec_failed', message => 'pipe' };
    if ( defined $secret ) {
        syswrite( $sw, "U:$user\nP:$secret\n" );
    }
    close $sw;
    my %hi = map { ( $_->[0] => fcntl( $_->[1], F_DUPFD, 100 ) + 0 ) } ( [ s => $sr ], [ o => $ow ], [ e => $ew ] );
    my $pid = fork();
    die { kind => 'exec_failed', message => 'fork' } unless defined $pid;
    if ( !$pid ) {
        POSIX::dup2( $hi{o}, 1 );
        POSIX::dup2( $hi{e}, 2 );
        if ( defined $secret ) { POSIX::dup2( $hi{s}, 3 ); }
        open( STDIN, '<', '/dev/null' ) or POSIX::_exit(126);
        for my $fd ( 4 .. 255 ) { POSIX::close($fd); }
        POSIX::close(3) unless defined $secret;
        chdir $WORK or POSIX::_exit(126);
        %ENV = %env;
        no warnings 'exec';
        exec { $prof->{path} } $prof->{path}, @{ $prof->{always} || [] }, @args;
        POSIX::_exit(127);
    }
    close $sr;
    close $ow;
    POSIX::close($_) for values %hi;
    close $ew;
    my ( $out, $errout ) = ( '', '' );
    my $until = time + $tmo;
    my $open  = 2;
    while ( $open > 0 ) {
        my $left = $until - time;
        if ( $left <= 0 ) {
            kill 'KILL', $pid;
            waitpid( $pid, 0 );
            die { kind => 'exec_timeout', message => "timeout after ${tmo}s" };
        }
        my $rin = '';
        vec( $rin, fileno($or), 1 ) = 1 if defined $or;
        vec( $rin, fileno($er), 1 ) = 1 if defined $er;
        my $n = select( my $rout = $rin, undef, undef, $left );
        next if $n <= 0;
        if ( defined $or && vec( $rout, fileno($or), 1 ) ) {
            my $r = sysread( $or, my $b, 65536 );
            if ($r) { $out .= $b; }
            else    { close $or; undef $or; $open--; }
        }
        if ( defined $er && vec( $rout, fileno($er), 1 ) ) {
            my $r = sysread( $er, my $b, 65536 );
            if ($r) { $errout .= $b; }
            else    { close $er; undef $er; $open--; }
        }
    }
    waitpid( $pid, 0 );
    my $exit = $? >> 8;
    $out    = substr( $out,    0, 4000 );
    $errout = substr( $errout, 0, 4000 );
    # The secret never travels back; a program that echoed it is a finding.
    if ( defined $secret && length $secret ) {
        for ( $out, $errout ) { s/\Q$secret\E/<secret>/g; }
    }
    return { exit => $exit, stdout => $out, stderr => $errout };
}
