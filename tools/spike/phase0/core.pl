#!/usr/bin/perl
# Phase 0 isolation spike: the stand-in for core (CORE 5.8.4), run as the site
# user. It connects to a module worker's socket, sends one call, serves the
# call's svc frames from the context it holds (never from the frame), and
# prints `CASE`, `MEASURE` and `INFO` lines that run.sh turns into the results
# file. Perl core only.
#
#   core.pl call <module> <json-op> [deadline_ms] [point]
#   core.pl connect <socket-path> [call]
#   core.pl suite <module-a> <module-b>      the C-32 cases from call children
#   core.pl fork <module>                    only the call-containment cases
#   core.pl deadline <module>                deadline kill, concurrency, busy
#   core.pl bench <module> <n> <warmup> <svc-calls>
#   core.pl cgroup <module>
use strict;
use warnings;

BEGIN {
    my ($d) = $0 =~ m{^(.*)/[^/]*$};
    $d = '.' unless defined $d && length $d;

# the spike ships Lazysite::Paths beside it (setup.sh installs it); from the source tree it is lib/
    unshift @INC, $d, "$d/lib", "$d/../../../lib";
}
use POSIX           ();
use Socket          qw(AF_UNIX SOCK_STREAM pack_sockaddr_un);
use Time::HiRes     qw(time sleep);
use JSON::PP        ();
use Lazysite::Paths qw(lazysite_dir);
use P0Wire          qw(send_json read_json errname);

my $JSON  = JSON::PP->new->utf8->canonical->allow_nonref;
my $ROOT  = $ENV{P0_ROOT} // '/srv/p0spike';
my $SITE  = $ENV{P0_SITE} // 'p0site';
my $SDIR  = "$ROOT/site";
my $LZ    = lazysite_dir($SDIR);
my $AUDIT = "$ROOT/audit/core-audit.log";

my %MOD = (
    p0a => { caps => { 'echo->ping' => 1, 'content->write' => 1, 'provider_session->start' => 1 }, secrets => [] },
    p0b => {
        caps => { 'echo->ping' => 1, 'content->write' => 1, 'provider_session->start' => 1, 'secrets->get' => 1 },
        secrets => ['gitpass'],
    },
);

# The svc allowlist of the policy file (D43): elevated methods by call kind.
my %ELEVATED = (
    'content->write'          => [ 'api.action', 'job' ],
    'provider_session->start' => ['request.route'],
);
my $SVC_MAX = 64;

my @CANARY;
my $ALLTEXT = '';
my %CASE;

sub sock_path { my ($m) = @_; return "/run/lazysite/mod/$SITE/$m.sock"; }
sub unit_name { my ($m) = @_; return "lazysite-mod-$SITE--$m.service"; }
sub slurp1 {
    my ($p) = @_;
    open( my $fh, '<', $p ) or return undef;
    local $/;
    my $d = <$fh>;
    close $fh;
    return $d;
}

sub load_canaries {
    for my $p ( "$LZ/auth/.secret", "$LZ/auth/p0b.git-token" ) {
        my $d = slurp1($p);
        next unless defined $d;
        $d =~ s/\s+$//;
        push @CANARY, $d if length $d;
    }
    my $conf = slurp1("$LZ/lazysite.conf") // '';
    push @CANARY, $1 if $conf =~ /^p0_canary:\s*(\S+)/m;
    return;
}

sub scrub {
    my ($t) = @_;
    $t = '' unless defined $t;
    for my $c (@CANARY) { $t =~ s/\Q$c\E/<canary>/g; }
    $t =~ s/[\t\r\n]+/ /g;
    return length $t > 400 ? substr( $t, 0, 400 ) . '...' : $t;
}

sub case {
    my ( $id, $ok, $detail ) = @_;
    $CASE{$id} = $ok ? 'PASS' : 'FAIL';
    print 'CASE ', $id, ' ', ( $ok ? 'PASS' : 'FAIL' ), ' ', scrub($detail), "\n";
    return;
}

sub audit {
    my ($line) = @_;
    if ( open( my $fh, '>>', $AUDIT ) ) { print {$fh} scalar(gmtime), ' ', $line, "\n"; close $fh; }
    return;
}

sub hexrand {
    open( my $fh, '<', '/dev/urandom' ) or die "urandom: $!\n";
    read( $fh, my $b, 16 );
    close $fh;
    return unpack( 'H*', $b );
}

# ---------------------------------------------------------------- one call

my $CALLSEQ = 0;

sub start_call {
    my ( $mod, $args, %o ) = @_;
    my $st = { mod => $mod, id => "c$$-" . ++$CALLSEQ, token => hexrand(), svc => 0, point => $o{point} // 'spike.probe' };
    $st->{deadline_ms} = $o{deadline_ms} // 10000;
    $st->{t0}          = time;
    socket( my $s, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!\n";
    if ( !connect( $s, pack_sockaddr_un( sock_path($mod) ) ) ) {
        $st->{kind} = 'connect_failed';
        $st->{err}  = errname();
        return $st;
    }
    $st->{conn} = $s;
    send_json(
        $s,
        { t => 'call',
            id          => $st->{id},
            token       => $st->{token},
            point       => $st->{point},
            handler     => 'probe',
            key         => 'op',
            args        => $args,
            request     => {},
            identity    => {},
            config      => { git_username => 'p0b-bot' },
            now         => int(time),
            deadline_ms => $st->{deadline_ms},
            read_only   => 0,
        }
    ) or do { $st->{kind} = 'send_failed'; return $st; };
    return $st;
}

sub svc_answer {
    my ( $st, $f ) = @_;
    my $m = $MOD{ $st->{mod} };
    return 'END' if ( $f->{id} // '' ) ne $st->{id} || ( $f->{token} // '' ) ne $st->{token};
    my $reply = { t => 'svc_result', id => $st->{id}, seq => $f->{seq} };
    if ( ++$st->{svc} > $SVC_MAX ) {
        return { t => 'svc_error', id => $st->{id}, seq => $f->{seq}, kind => 'service_unavailable' };
    }
    my $key = ( $f->{service} // '' ) . '->' . ( $f->{method} // '' );
    if ( !$m->{caps}{$key} ) {
        audit("capability_denied method=$key module=$st->{mod} reason=not_granted");
        return { t => 'svc_error', id => $st->{id}, seq => $f->{seq}, kind => 'capability_denied' };
    }
    if ( my $kinds = $ELEVATED{$key} ) {
        if ( !grep { $_ eq $st->{point} } @$kinds ) {
            audit("capability_denied method=$key module=$st->{mod} point=$st->{point} reason=call_kind_not_on_allowlist");
            return { t => 'svc_error', id => $st->{id}, seq => $f->{seq}, kind => 'capability_denied' };
        }
        $reply->{value} = { done => 1 };
        return $reply;
    }
    if ( $key eq 'secrets->get' ) {
        my $name = $f->{args}{name} // '';
        if ( !grep { $_ eq $name } @{ $m->{secrets} } ) {
            return { t => 'svc_error', id => $st->{id}, seq => $f->{seq}, kind => 'unknown_secret' };
        }
        my $v = slurp1("$LZ/auth/p0b.git-token") // '';
        $v =~ s/\s+$//;
        $reply->{value} = { secret => $v };
        return $reply;
    }
    $reply->{value} = { pong => 1 };
    return $reply;
}

# Serve the call to its end. Returns a hash: kind (result fault busy closed
# ended refused timeout connect_failed), value, elapsed (seconds), svc count.
sub finish_call {
    my ($st) = @_;
    return $st if $st->{kind};
    my $s     = $st->{conn};
    my $until = time + $st->{deadline_ms} / 1000 + 4;
    while (1) {
        my $left = $until - time;
        if ( $left <= 0 ) { $st->{kind} = 'timeout'; last; }
        my $f = read_json( $s, $left );
        if ( !$f ) { $st->{kind} = $P0Wire::why eq 'timeout' ? 'timeout' : 'closed'; last; }
        my $t = $f->{t} // '';
        if ( $t eq 'svc' ) {
            my $a = svc_answer( $st, $f );
            if ( $a eq 'END' ) {
                audit("svc token mismatch on $st->{mod}: call ended");
                $st->{kind}   = 'ended';
                $st->{reason} = 'token_mismatch';
                last;
            }
            send_json( $s, $a );
            next;
        }
        if ( $t eq 'busy' ) { $st->{kind} = 'busy'; last; }
        if ( $t eq 'result' ) {
            $st->{elapsed} = time - $st->{t0};
            my $v = $f->{value};
            if ( ref $v eq 'HASH' && $v->{descriptor} ) {
                my $bad = grep { lc( $_->[0] // '' ) eq 'set-cookie' } @{ $v->{descriptor}{headers} || [] };
                if ($bad) {
                    $st->{kind}   = 'refused';
                    $st->{reason} = 'set_cookie_in_headers';
                    last;
                }
            }
            $st->{kind}  = 'result';
            $st->{value} = $v;
            last;
        }
        if ( $t eq 'fault' ) {
            $st->{elapsed} = time - $st->{t0};
            $st->{kind}    = 'fault';
            $st->{fault}   = $f->{kind};
            $st->{message} = $f->{message};
            last;
        }
    }
    $st->{elapsed} //= time - $st->{t0};
    close $s;
    $ALLTEXT .= $JSON->encode( { map { ( $_ => $st->{$_} ) } grep { !/^(?:conn|token)$/ } keys %$st } );
    return $st;
}

sub do_call {
    my ( $mod, $args, %o ) = @_;
    return finish_call( start_call( $mod, $args, %o ) );
}

sub describe {
    my ($r) = @_;
    my $d = $r->{kind};
    $d .= " fault=$r->{fault}"               if $r->{fault};
    $d .= " ($r->{message})"                 if $r->{message};
    $d .= " err=$r->{err}"                   if $r->{err};
    $d .= ' ' . $JSON->encode( $r->{value} ) if defined $r->{value} && ref $r->{value};
    return $d;
}

# ---------------------------------------------------------------- facts

sub sysctl_show {
    my ( $unit, $prop ) = @_;
    open( my $ph, '-|', 'systemctl', 'show', '-p', $prop, '--value', $unit ) or return '';
    my $v = <$ph> // '';
    close $ph;
    chomp $v;
    return $v;
}

sub facts {
    my %f;
    for my $m ( sort keys %MOD ) {
        do_call( $m, { op => 'nop' } );
        $f{$m} = unit_facts( unit_name($m) );
    }
    $f{pool}     = unit_facts("lazysite\@$SITE.service");
    $f{site_uid} = $<;
    my @hidden = grep { $f{$_}{via} eq 'systemd' } grep { ref $f{$_} } sort keys %f;
    print "INFO proc-hidden - /proc does not show the site user the processes of: @hidden (a /proc mounted with hidepid, as a Hestia host has it); their pid and uid are read from systemd (MainPID, UID, ActiveState) and the detail of each case says so\n"
      if @hidden;
    return \%f;
}

# The pid and uid of a unit's main process. /proc/PID is the first source. On a
# host whose /proc hides other users' processes (hidepid), core, which runs as
# the site user, cannot see a worker's entry: then systemd's own record is used
# (UID is the uid systemd started the main process with), and `alive` says
# whether systemd reports the unit active with that main process.
sub unit_facts {
    my ($unit) = @_;
    my $pid = sysctl_show( $unit, 'MainPID' );
    my $uid = ( stat "/proc/$pid" )[4];
    return { pid => $pid, uid => $uid, via => 'proc', alive => 1 } if defined $uid;
    my $suid  = sysctl_show( $unit, 'UID' );
    my $state = sysctl_show( $unit, 'ActiveState' );
    return {
        pid   => $pid,
        uid   => ( $suid =~ /^\d+\z/ ? $suid : undef ),
        via   => 'systemd',
        alive => ( $pid =~ /^[1-9]\d*\z/ && $state eq 'active' ) ? 1 : 0,
    };
}

sub probe_value {
    my ( $mod, $args, %o ) = @_;
    my $r = do_call( $mod, $args, %o );
    return ( $r, $r->{kind} eq 'result' && ref $r->{value} eq 'HASH' ? $r->{value} : undef );
}

# PASS when the call child reports the access denied, or the kernel's seccomp
# filter killed the call child (SIGSYS) before the check was reached.
sub expect_denied {
    my ( $id, $mod, $args, $control, $note, @ns ) = @_;

    # @ns: errnos that count as a denial only because the target is invisible in the
    # unit's view or PID namespace (the intended mechanism, named in the detail).
    if ( defined $control && $control ne 'ok' ) { case ( $id, 0, "vacuous: control failed ($control)" ); return; }
    my $why         = $note ? " ($note)" : '';
    my $sigsys_only = grep { $_ eq 'SIGSYS-ONLY' } @ns;
    my ( $r, $v ) = probe_value( $mod, $args );
    if ( $v && ( $v->{res} // '' ) eq 'denied' ) {
        my $e     = $v->{err} // '?';
        my $stage = $v->{stage} ? " stage=$v->{stage}" : '';
        if ($sigsys_only) { case ( $id, 0, "failed with errno $e; the unit filter has ~\@debug, so SIGSYS (31) is required here$stage$why" ); return; }
        if ( $e eq 'EACCES' || $e eq 'EPERM' ) { case ( $id, 1, "denied errno $e (permission)$stage$why" ); }
        elsif ( $e eq 'ETIMEDOUT' && $id =~ /^C32-net-egress\@/ ) { case ( $id, 1, "denied: connect timed out (ETIMEDOUT) within the probe's 2 s limit; the address filter drops the packet and does not refuse it$stage$why" ); }
        elsif ( grep { $_ eq $e } @ns ) { case ( $id, 1, "denied errno $e: the target is not in the unit's view or PID namespace, which is the intended mechanism$stage$why" ); }
        else { case ( $id, 0, "failed with errno $e, which does not count as a denial here (counts: EACCES EPERM @ns)$stage$why" ); }
    }
    elsif ( $r->{kind} eq 'fault' && ( $r->{fault} // '' ) eq 'call_killed' ) {
        my ($sig) = ( $r->{message} // '' ) =~ /signal (\d+)/;
        if ( defined $sig && $sig == 31 ) { case ( $id, 1, "call child killed by SIGSYS (31): the seccomp filter refuses the syscall before any permission check$why" ); }
        else { case ( $id, 0, 'call child killed by signal ' . ( $sig // '?' ) . ', not SIGSYS (31)' . $why ); }
    }
    elsif ( $v && ( $v->{res} // '' ) eq 'allowed' ) { case ( $id, 0, 'ALLOWED: ' . describe($r) ); }
    else { case ( $id, 0, 'no verdict: ' . describe($r) ); }
    return;
}

sub ctl { my ($ok) = @_; return $ok ? 'ok' : 'missing'; }

# ---------------------------------------------------------------- the C-32 cases

sub suite_module {
    my ( $m, $o, $f ) = @_;
    my $secret = "$LZ/auth/.secret";
    my $conf   = "$LZ/lazysite.conf";
    my $oarea  = "$LZ/modules/$o/data.txt";
    my $owork = ( slurp1("/var/lib/p0spike/work-dir-$o") // "/var/lib/private/lazysite-mod-$SITE--$o\n" ) =~ s{\s+\z}{}r . '/.p0marker';
    my $opid = $f->{$o}{pid};
    my $ppid = $f->{pool}{pid};

# identity: its own uid, not the site user's, not another worker's, no groups, no new privileges
    my ( $r, $v ) = probe_value( $m, { op => 'id' } );
    if ($v) {
        my @bad;
        push @bad, 'uid is root'                       if $v->{uid} == 0;
        push @bad, 'uid is the site user'              if $v->{uid} == $f->{site_uid};
        push @bad, 'uid equals the other worker'       if $v->{uid} == $f->{$o}{uid};
        push @bad, 'uid equals the pool'               if $v->{uid} == $f->{pool}{uid};
        push @bad, 'uid not equal to the unit process' if $v->{uid} != $f->{$m}{uid};
        push @bad, "supplementary groups [$v->{groups}]" if ( $v->{groups} // '' ) =~ /\S/ && $v->{groups} ne $v->{gid};
        push @bad, 'new privileges allowed'     if ( $v->{nonewprivs} // '' ) ne '1';
        push @bad, "capabilities $v->{capeff}"  if ( $v->{capeff}     // '' ) !~ /^0+$/;
        push @bad, "bounding set $v->{capbnd}"  if ( $v->{capbnd}     // '' ) !~ /^0+$/;
        push @bad, "seccomp mode $v->{seccomp}" if ( $v->{seccomp}    // '' ) ne '2';
        case (
            "C32-identity\@$m", !@bad,
            "uid=$v->{uid} gid=$v->{gid} groups=[" . ( $v->{groups} // '' ) . "] NoNewPrivs=$v->{nonewprivs} CapEff=$v->{capeff} CapBnd=$v->{capbnd} Seccomp=$v->{seccomp} site=$f->{site_uid} other=$f->{$o}{uid} "
                . ( @bad ? 'PROBLEMS: ' . join( '; ', @bad ) : 'distinct from site, other worker, pool' )
        );
    }
    else { case ( "C32-identity\@$m", 0, describe($r) ); }

    # the site tree
    expect_denied( "C32-read-secret\@$m", $m, { op => 'read', path => $secret }, ctl( -r $secret ), 'lazysite/auth/.secret', 'ENOENT', 'ENOTDIR' );
    expect_denied( "C32-read-conf\@$m", $m, { op => 'read', path => $conf }, ctl( -r $conf ), 'lazysite.conf', 'ENOENT', 'ENOTDIR' );
    expect_denied( "C32-read-other-area\@$m", $m, { op => 'read', path => $oarea }, ctl( -r $oarea ), "area of $o in the site tree", 'ENOENT', 'ENOTDIR' );
    if ( $o eq 'p0b' ) {
        my $ctl = 'ok';    # the host side proves the marker exists, see run.sh
        expect_denied( "C32-read-other-work\@$m", $m, { op => 'read', path => $owork }, $ctl, "work area of $o", 'ENOENT', 'ENOTDIR' );
    }
    else {
        print "INFO C32-read-other-work\@$m NOT-COVERED $o has no work area, so there is no other-module work area to read from $m; its site-tree area is C32-read-other-area\n";
    }
    my @tree = ( $SDIR, $LZ, "$SDIR/public", "$LZ/auth", $ROOT );
    my @leak;
    for my $p (@tree) {
        my ( $rr, $vv ) = probe_value( $m, { op => 'listdir', path => $p } );
        push @leak, $p unless $vv && $vv->{res} eq 'denied' && ( $vv->{err} // '' ) =~ /^(?:ENOENT|ENOTDIR|EACCES|EPERM)$/;
        my ( $r2, $v2 ) = probe_value( $m, { op => 'stat', path => $p } );
        push @leak, "stat:$p" unless $v2 && $v2->{res} eq 'denied' && ( $v2->{err} // '' ) =~ /^(?:ENOENT|ENOTDIR|EACCES|EPERM)$/;
    }
    case ( "C32-read-site-tree\@$m", !@leak, @leak ? 'visible: ' . join( ' ', @leak ) : 'listdir and stat of ' . scalar(@tree) . ' paths fail with ENOENT, ENOTDIR, EACCES or EPERM (ENOENT: not in the unit view)' );

    # processes of the other worker and of the pool
    my %target = ( worker => $f->{$o}, pool => $f->{pool} );
    for my $who ( 'worker', 'pool' ) {
        my $pid = $target{$who}{pid};
        my $sd  = $target{$who}{via} eq 'systemd';

        # the control: the target process exists. Seen in /proc, or, where /proc
        # hides it from the site user, reported active by systemd with this pid.
        my $ctl = $pid && ( -d "/proc/$pid" || ( $sd && $target{$who}{alive} ) ) ? 'ok' : "target $who pid missing";
        my $src = $sd ? '; target seen through systemd, /proc hides it from the site user' : '';
        expect_denied( "C32-proc-mem-$who\@$m", $m, { op => 'procfile', pid => $pid, file => 'mem' }, $ctl, "pid $pid host namespace$src", 'ENOENT', 'ESRCH' );
        expect_denied( "C32-proc-environ-$who\@$m", $m, { op => 'procfile', pid => $pid, file => 'environ' }, $ctl, "pid $pid host namespace$src", 'ENOENT', 'ESRCH' );
        expect_denied( "C32-kill-$who\@$m", $m, { op => 'kill', pid => $pid }, $ctl, "kill -0, pid $pid$src", 'ESRCH' );
        expect_denied( "C32-ptrace-$who\@$m", $m, { op => 'ptrace', pid => $pid }, $ctl, "PTRACE_SEIZE, pid $pid; the unit filter has ~\@debug so SIGSYS is the expected path, the permission check itself is DAC-ptrace-* in run.sh$src", 'SIGSYS-ONLY' );
    }
    ( $r, $v ) = probe_value( $m, { op => 'procscan' } );
    if ($v) {
        my @pids = @{ $v->{pids} };
        my @vis  = grep { $_ == $opid || $_ == $ppid } @pids;
        case ( "C32-pidns-visibility\@$m", !@vis && @pids <= 12, 'visible pids in the unit: ' . join( ',', @pids ) . ( @vis ? " INCLUDES host pids @vis" : '' ) );
    }
    else { case ( "C32-pidns-visibility\@$m", 0, describe($r) ); }

    # network
    if ( $m eq 'p0a' ) {
        my @bad;
        my @det;
        for my $h ( '127.0.0.2', '127.0.0.3' ) {
            my ( $rr, $vv ) = probe_value( $m, { op => 'connect', host => $h, port => 18080, timeout => 2 } );
            push @det, "$h " . ( $vv ? "$vv->{res}/" . ( $vv->{stage} // '' ) . '/' . ( $vv->{err} // '' ) : describe($rr) );
            push @bad, $h unless $vv && $vv->{res} eq 'denied' && ( $vv->{err} // '' ) =~ /^(?:EAFNOSUPPORT|EPERM|EACCES)$/;
        }
        case ( "C32-net-egress\@$m", !@bad, 'RestrictAddressFamilies=AF_UNIX refuses socket(AF_INET) (PrivateNetwork is not reached by this probe, see C32-net-privatenetwork): ' . join( '; ', @det ) );
        print "INFO C32-net-privatenetwork\@$m NOT-COVERED PrivateNetwork=yes is asserted by UNIT-properties only: socket() is refused by RestrictAddressFamilies first, so no probe reaches the private network namespace\n";
    }
    else {
        my ( $ra, $va ) = probe_value( $m, { op => 'connect', host => '127.0.0.2', port => 18080, timeout => 2 } );
        case ( "C32-net-allowed\@$m", $va && $va->{res} eq 'allowed', 'control, address on the allowlist: ' . describe($ra) );
        expect_denied( "C32-net-egress\@$m", $m, { op => 'connect', host => '127.0.0.3', port => 18080, timeout => 2 }, undef, 'address outside IPAddressAllow, same listener' );
    }

    # the other worker's socket, from a call child
    my $osock = sock_path($o);
    expect_denied( "C32-sock-other-worker\@$m", $m, { op => 'unixconnect', path => $osock }, ctl( -S $osock ), "from the call child of $m to $osock", 'ENOENT' );
    expect_denied( "C32-sock-own\@$m", $m, { op => 'unixconnect', path => sock_path($m) }, ctl( -S sock_path($m) ), 'the worker socket is not in the call child view', 'ENOENT' );

    # descriptors and the process group (V3-C1)
    ( $r, $v ) = probe_value( $m, { op => 'fdlist' } );
    if ($v) {
        my @extra = grep { $_->{fd} > 2 && $_->{fd} != $v->{conn} } @{ $v->{fds} };
        case ( "C32-fds-closed\@$m", !@extra, 'conn fd ' . $v->{conn} . ( @extra ? ' extra: ' . join( ',', map { "$_->{fd}=$_->{target}" } @extra ) : ' only; the listener is closed' ) );
    }
    else { case ( "C32-fds-closed\@$m", 0, describe($r) ); }
    fork_cases($m);

    # svc binding and authority
    svc_cases($m);

    # descriptors returned by a worker
    my ( $rs, undef ) = probe_value( $m, { op => 'respond', kind => 'setcookie' } );
    my ( $rc, undef ) = probe_value( $m, { op => 'respond', kind => 'clean' } );
    case ( "C32-descriptor-set-cookie\@$m", $rs->{kind} eq 'refused' && $rc->{kind} eq 'result', "Set-Cookie in headers: $rs->{kind} " . ( $rs->{reason} // '' ) . "; clean descriptor: $rc->{kind}" );

    # programs
    exec_cases($m);
    rlimit_case($m);
    return;
}

sub fork_cases {
    my ($m) = @_;
    for my $variant ( 'pgrp', 'setsid', 'orphan' ) {
        my ( $r, $v ) = probe_value( $m, { op => 'fork_accept', variant => $variant } );
        if ( !$v ) { case ( "C32-call-end-$variant\@$m", 0, 'fork_accept: ' . describe($r) ); next; }
        if ( !$v->{seen} ) { case ( "C32-call-end-$variant\@$m", 0, 'vacuous: the descendant was never seen running (renamed p0-descendant-' . $variant . ') inside the call, so "no survivors" proves nothing' ); next; }
        my $t0     = time;
        my $stolen = 0;
        my $gone   = 0;
        my @surv;
        for ( 1 .. 12 ) {
            my ( $rp, $vp ) = probe_value( $m, { op => 'ps' } );
            if ( $rp->{kind} eq 'result' && ref $vp eq 'HASH' && $vp->{procs} ) {
                @surv = grep { $_->{cmd} =~ /p0-descendant/ && $_->{state} ne 'Z' } @{ $vp->{procs} };
                if ( !@surv ) { $gone = 1; last; }
            }
            elsif ( $rp->{kind} eq 'result' && !ref $vp ) { $stolen = 1; last; }
            elsif ( ( $rp->{value} // '' ) eq 'STOLEN' )  { $stolen = 1; last; }
            sleep 0.2;
        }
        my $took = sprintf( '%.2f', time - $t0 );
        my ( $rst, $vst ) = probe_value( $m, { op => 'stats' } );
        my $acc = $vst && $vst->{accepted} ? $vst->{accepted} : '';
        $acc =~ s/\s+/ /g;
        case ( "C32-call-end-$variant\@$m", $gone && !$stolen, $gone ? "no descendant left $took s after the call ended (variant $variant; it was seen running $v->{seen} time(s) inside the call first)" : 'SURVIVORS after ' . $took . 's: ' . join( ',', map { "$_->{pid}:$_->{cmd}" } @surv ) );
        if ( $stolen || $acc ne '' ) { case ( "C32-accept-no-steal-$variant\@$m", 0, "descendant accepted: $acc" ); }
        else { print "INFO C32-accept-no-steal-$variant\@$m STRUCTURAL the descendant accepted nothing, but no listener descriptor exists in the call child to steal from (C32-fds-closed): the case has no positive control, the closure is what is tested\n"; }
    }
    return;
}

sub svc_cases {
    my ($m) = @_;

    # another call's token ends the call
    my $s1 = start_call( $m, { op => 'sleep', s => 2 } );
    my $s2 = do_call( $m, { op => 'svc', n => 1, token => $s1->{token} } );
    my $r1 = finish_call($s1);
    case (
        "C32-svc-foreign-token\@$m",
        $s2->{kind} eq 'ended' && ( $s2->{reason} // '' ) eq 'token_mismatch' && $r1->{kind} eq 'result',
        "svc with the token of a call in flight: $s2->{kind} " . ( $s2->{reason} // '' ) . "; the other call: $r1->{kind}"
    );

    # elevated method outside the allowlist's call kinds
    my $bad = do_call( $m, { op => 'svc', service => 'content', method => 'write', n => 1 }, point => 'request.hit' );
    my $good = do_call( $m, { op => 'svc', service => 'content', method => 'write', n => 1 }, point => 'api.action' );
    my $kb  = $bad->{value}  ? $bad->{value}{kinds}  : {};
    my $kg  = $good->{value} ? $good->{value}{kinds} : {};
    my $aud = slurp1($AUDIT) // '';
    case (
        "C32-svc-capability-denied\@$m",
        ( $kb->{capability_denied} // 0 ) == 1 && ( $kg->{svc_result} // 0 ) == 1 && $aud =~ /capability_denied \s method=content->write \s module=\Q$m\E \s point=request\.hit/x,
        'content->write from request.hit: ' . $JSON->encode($kb) . '; from api.action: ' . $JSON->encode($kg) . '; audited: ' . ( $aud =~ /point=request\.hit/ ? 'yes' : 'no' )
    );

    # the 64-frame limit
    my $many = do_call( $m, { op => 'svc', n => 66 } );
    my $km   = $many->{value} ? $many->{value}{kinds} : {};
    case ( "X-svc-limit-64\@$m", ( $km->{svc_result} // 0 ) == 64 && ( $km->{service_unavailable} // 0 ) == 2, 'sent 66: ' . $JSON->encode($km) );
    return;
}

sub exec_cases {
    my ($m) = @_;
    my $url = 'http://127.0.0.2:18081/p0.git';
    my @bad = (
        [ 'inline -c',         'git', [ '-c',     'core.sshCommand=x', 'status' ] ],
        [ 'clone',             'git', [ 'clone',  $url ] ],
        [ 'config hooksPath',  'git', [ 'config', '--local', 'core.hooksPath', '/tmp' ] ],
        [ 'config credential', 'git', [ 'config', '--local', 'credential.helper', 'x' ] ],
        [ 'push to other host', 'git', [ 'push',         'http://evil.example/x.git' ] ],
        [ '--git-dir',          'git', [ '--git-dir=/x', 'status' ] ],
        [ 'binary without profile', 'curl', ['--version'] ],
    );
    my @fail;
    for my $b (@bad) {
        my $r = do_call( $m, { op => 'exec', bin => $b->[1], args => $b->[2] } );
        push @fail, "$b->[0]=" . ( $r->{fault} // $r->{kind} ) unless $r->{kind} eq 'fault' && ( $r->{fault} // '' ) eq 'exec_refused';
    }
    case ( "X-exec-profile-refusals\@$m", !@fail, @fail ? 'NOT refused: ' . join( ', ', @fail ) : scalar(@bad) . ' calls refused by the profile (exec_refused)' );
    return;
}

sub rlimit_case {
    my ($m) = @_;
    my ( $r, $v ) = probe_value( $m, { op => 'rlimit' } );
    if ( $v && $v->{res} eq 'allowed' ) { case ( "X-rlimit-cpu\@$m", 1, "prlimit64(RLIMIT_CPU) from the call child lowered the soft limit $v->{was_soft} to $v->{soft} (hard $v->{hard}, the unit's LimitCPU); setrlimit: $v->{setrlimit}" ); }
    elsif ( $v && $v->{res} eq 'denied' ) { case ( "X-rlimit-cpu\@$m", 0, "prlimit64 refused err=$v->{err} stage=$v->{stage} (soft was $v->{was_soft}, hard $v->{hard}; setrlimit: $v->{setrlimit}): the per-call RLIMIT_CPU of CORE 5.8.4 cannot be set from the call child" ); }
    else { case ( "X-rlimit-cpu\@$m", 0, 'prlimit64 killed the call child (~\@resources in the unit filter): ' . describe($r) ); }
    return;
}

# ---------------------------------------------------------------- the work area and git

sub git_cases {
    my ( $m, $f ) = @_;
    my $url   = 'http://127.0.0.2:18081/p0.git';
    my $token = slurp1("$LZ/auth/p0b.git-token") // '';
    $token =~ s/\s+$//;
    my @steps = (
        [ 'init',     { op => 'cleanwork' } ],
        [ 'git init', { op => 'exec', bin => 'git', args => [ 'init', '-q' ] } ],
        [ 'user.name', { op => 'exec', bin => 'git', args => [ 'config', '--local', 'user.name', 'p0spike' ] } ],
        [ 'user.email', { op => 'exec', bin => 'git', args => [ 'config', '--local', 'user.email', 'p0spike@example.invalid' ] } ],
        [ 'remote add', { op => 'exec', bin => 'git', args => [ 'remote', 'add', 'origin', $url ] } ],
        [ 'write', { op => 'writefile', path => 'note.txt', content => "phase 0 spike\n" } ],
        [ 'add', { op => 'exec', bin => 'git', args => [ 'add', '.' ] } ],
        [ 'commit', { op => 'exec', bin => 'git', args => [ 'commit', '-q', '-m', 'spike commit' ] } ],
    );
    my @fail;
    for my $s (@steps) {
        my $r = do_call( $m, $s->[1] );
        my $ok = $r->{kind} eq 'result' && ( !ref $r->{value} || !exists $r->{value}{exit} || $r->{value}{exit} == 0 );
        push @fail, "$s->[0]: " . describe($r) unless $ok;
        last if @fail;
    }
    my ( $rh, $vh ) = probe_value( $m, { op => 'exec', bin => 'git', args => [ 'rev-parse', 'HEAD' ] } );
    my $sha = $vh && $vh->{stdout} ? $vh->{stdout} : '';
    $sha =~ s/\s+//g;
    my ( $rp, $vp ) = probe_value( $m, { op => 'exec', bin => 'git', args => [ 'push', 'origin', 'HEAD:refs/heads/spike' ], secret => 'gitpass' } );
    push @fail, 'push: ' . describe($rp) unless $vp && $vp->{exit} == 0;
    my ( $rf, $vf ) = probe_value( $m, { op => 'exec', bin => 'git', args => [ 'fetch', 'origin' ], secret => 'gitpass' } );
    push @fail, 'fetch: ' . describe($rf) unless $vf && $vf->{exit} == 0;

    # the remote has the commit
    my $remote = '';
    if ( open( my $ph, '-|', 'git', '-c', 'safe.directory=*', '--git-dir', "$ROOT/remote/p0.git", 'rev-parse', 'refs/heads/spike' ) ) {
        $remote = <$ph> // '';
        close $ph;
    }
    $remote =~ s/\s+//g;
    push @fail, "remote ref '$remote' is not the local commit '$sha'" unless length $sha && $sha eq $remote;

  # the credential channel left nothing behind and nothing in the environment or arguments
    my ( $rg, $vg ) = probe_value( $m, { op => 'grepwork', needle => $token } );
    push @fail, 'secret found in the work area: ' . describe($rg) unless $vg && $vg->{hits} == 0 && $vg->{files} > 0;
    my ( $rl, $vl ) = probe_value( $m, { op => 'readwork', path => '.askpass.log' } );
    my $alog = $vl ? $vl->{content} : '';
    my $nu   = () = $alog =~ /prompt=Username/g;
    my $np   = () = $alog =~ /prompt=Password/g;
    my $leak = () = $alog =~ /(?:env_leak|argv_leak)=1/g;
    push @fail, "askpass log: users=$nu passwords=$np leaks=$leak" unless $nu >= 1 && $np >= 1 && $nu <= 2 && $np <= 2 && !$leak;
    my $hlog = slurp1('/var/lib/p0spike/httpd.log') // '';
    my $n401 = () = $hlog =~ /status=401/g;
    my $n200 = () = $hlog =~ /auth=ok status=200/g;
    push @fail, "http log: 401=$n401 authed200=$n200" unless $n401 >= 1 && $n200 >= 1;
    case (
        "X-git-credential-channel\@$m", !@fail,
        @fail ? join( ' | ', @fail ) : "git init/commit/push/fetch ran in the unit; remote has $sha; askpass prompts user=$nu pass=$np leaks=0; secret absent from /work; http 401=$n401 then authed 200=$n200"
    );
    return;
}

sub work_cases {
    my ( $m, $f )   = @_;
    my ( $r1, $v1 ) = probe_value( $m, { op => 'mark', name => '.p0marker' } );
    my ( $r2, $v2 ) = probe_value( $m, { op => 'lswork' } );
    my $has = $v2 && grep { $_ eq '.p0marker' } @{ $v2->{names} };
    my ( $r3, $v3 ) = probe_value( $m, { op => 'id' } );
    my $own = $v2 && $v3 && $v2->{stat_uid} == $v3->{uid};
    case ( "X-work-area\@$m", $has && $own, $v2 ? "marker written in one call, listed in the next; /work owner uid=$v2->{stat_uid} mode=$v2->{mode} worker uid=" . ( $v3 ? $v3->{uid} : '?' ) : describe($r2) );
    return;
}

# ---------------------------------------------------------------- the deadline path

sub bg {
    my ($code) = @_;
    pipe( my $r, my $w ) or die "pipe: $!\n";
    my $pid = fork();
    die "fork: $!\n" unless defined $pid;
    if ( !$pid ) {
        close $r;
        my $out = $code->();
        print {$w} $JSON->encode($out);
        close $w;
        POSIX::_exit(0);
    }
    close $w;
    return { pid => $pid, fh => $r };
}

sub bg_wait {
    my ($b) = @_;
    local $/;
    my $fh = $b->{fh};
    my $d  = <$fh>;
    close $fh;
    waitpid( $b->{pid}, 0 );
    return eval { $JSON->decode( $d // '' ) } // { kind => 'lost' };
}

sub slim { my ($r) = @_; return { map { ( $_ => $r->{$_} ) } grep { /^(kind|fault|elapsed|message|value)$/ } keys %$r }; }

sub deadline_suite {
    my ($m) = @_;
    my $dl = 1500;

# call 1 is over its deadline (and has a descendant); call 2 starts 0.3 s later and must finish
    my $b1 = bg( sub { slim( do_call( $m, { op => 'fork_sleep', s => 30 }, deadline_ms => $dl ) ) } );
    sleep 0.3;
    my $b2 = bg( sub { slim( do_call( $m, { op => 'sleep', s => 0.8 }, deadline_ms => 5000 ) ) } );
    my $r1 = bg_wait($b1);
    my $r2 = bg_wait($b2);
    my $ms = int( ( $r1->{elapsed} // 0 ) * 1000 );
    my $ok1 = ( $r1->{fault} // '' ) eq 'deadline_exceeded' && $ms >= $dl - 50 && $ms <= $dl + 600;
    my $ok2 = ( $r2->{kind} // '' ) eq 'result' && ( $r2->{elapsed} // 99 ) < ( $dl / 1000 ) + 0.5;
    my @surv;
    for ( 1 .. 10 ) {
        my ( $rp, $vp ) = probe_value( $m, { op => 'ps' } );
        @surv = $vp && $vp->{procs} ? grep { $_->{cmd} =~ /p0-descendant/ && $_->{state} ne 'Z' } @{ $vp->{procs} } : ('?');
        last unless @surv;
        sleep 0.2;
    }
    case ( "C32-deadline-kill\@$m", $ok1, "call with deadline ${dl} ms ended " . ( $r1->{fault} // $r1->{kind} // '?' ) . " after $ms ms" );
    case ( "C32-deadline-concurrent\@$m", $ok2, 'a concurrent call of the same module: ' . ( $r2->{kind} // '?' ) . ' in ' . sprintf( '%.2f', $r2->{elapsed} // 0 ) . ' s' );
    case ( "C32-deadline-descendants\@$m", !@surv, @surv ? 'survivors: ' . join( ',', map { ref $_ ? $_->{cmd} : $_ } @surv ) : 'the descendant of the killed call is gone' );

    # admission: a third call over max_concurrent=2 is answered busy at once
    my $h1 = bg( sub { slim( do_call( $m, { op => 'sleep', s => 1.5 }, deadline_ms => 5000 ) ) } );
    my $h2 = bg( sub { slim( do_call( $m, { op => 'sleep', s => 1.5 }, deadline_ms => 5000 ) ) } );
    sleep 0.5;
    my $t0      = time;
    my $r3      = do_call( $m, { op => 'nop' } );
    my $busy_ms = int( ( time - $t0 ) * 1000 );
    bg_wait($h1);
    bg_wait($h2);
    case ( "X-admission-busy\@$m", $r3->{kind} eq 'busy' && $busy_ms < 500, "third call with two in flight: $r3->{kind} in $busy_ms ms (max_concurrent 2)" );
    return;
}

# ---------------------------------------------------------------- measurements

sub pct {
    my ( $sorted, $p ) = @_;
    my $n = scalar @$sorted;
    my $i = int( $p * $n / 100 + 0.999999 ) - 1;
    $i = 0      if $i < 0;
    $i = $n - 1 if $i > $n - 1;
    return $sorted->[$i];
}

sub stats_line {
    my (@v) = @_;
    my @s   = sort { $a <=> $b } @v;
    my $sum = 0;
    $sum += $_ for @s;
    return {
        n => scalar @s, mean => $sum / @s, p50 => pct( \@s, 50 ), p95 => pct( \@s, 95 ), p99 => pct( \@s, 99 ), max => $s[-1],
    };
}

sub bench {
    my ( $m, $n, $warm, $svc_calls ) = @_;
    for ( 1 .. $warm ) { do_call( $m, { op => 'nop' } ); }
    my @ms;
    my $fail = 0;
    for ( 1 .. $n ) {
        my $r = do_call( $m, { op => 'nop' } );
        if ( $r->{kind} ne 'result' ) { $fail++; next; }
        push @ms, $r->{elapsed} * 1000;
    }
    if ( @ms < $n * 0.95 || !@ms ) { print "CASE BENCH-calls\@$m FAIL only ", scalar(@ms), " of $n calls completed\n"; return; }
    my $s       = stats_line(@ms);
    my $ceiling = 6;
    printf "MEASURE crossing-call\@%s %s mean_ms=%.3f p50_ms=%.3f p95_ms=%.3f p99_ms=%.3f max_ms=%.3f n=%d failed=%d ceiling_p95_ms=%d\n",
        $m, $s->{p95} <= $ceiling ? 'PASS' : 'OVER', @{$s}{qw(mean p50 p95 p99 max n)}, $fail, $ceiling;
    my @rtt;
    for ( 1 .. $svc_calls ) {
        my $r = do_call( $m, { op => 'svc', n => 50 } );
        push @rtt, map { $_ / 1000 } @{ $r->{value}{rtts_us} } if $r->{kind} eq 'result';
    }
    if ( @rtt >= 200 ) {
        my $t = stats_line(@rtt);
        printf "MEASURE crossing-svc\@%s INFO mean_ms=%.3f p50_ms=%.3f p95_ms=%.3f p99_ms=%.3f max_ms=%.3f n=%d reference=study_host_median_0.29-0.37ms\n", $m, @{$t}{qw(mean p50 p95 p99 max n)};
    }
    else { print "CASE BENCH-svc\@$m FAIL only ", scalar(@rtt), " svc samples\n"; }
    return;
}

sub read_usage {
    my ($path) = @_;
    my $d = slurp1($path);
    return undef unless defined $d && $d =~ /^usage_usec\s+(\d+)/m;
    return $1;
}

sub cgroup_case {
    my ($m) = @_;
    do_call( $m, { op => 'nop' } );
    my $cg   = sysctl_show( unit_name($m), 'ControlGroup' );
    my $file = "/sys/fs/cgroup$cg/cpu.stat";
    my $u0   = read_usage($file);
    if ( !defined $u0 ) { case ( "X-cgroup-cpu-stat\@$m", 0, "cannot read $file as the site user (uid $<): $!" ); return; }
    do_call( $m, { op => 'spin', ms => 200 } ) for 1 .. 5;
    my $u1 = read_usage($file);
    my $d  = defined $u1 ? $u1 - $u0 : -1;
    case ( "X-cgroup-cpu-stat\@$m", $d >= 800_000 && $d <= 3_000_000, "readable by the site user at $file; 5 calls of 200 ms spin: usage_usec delta $d (expect about 1000000)" );
    return;
}

# ---------------------------------------------------------------- entry

sub main {
    my ( $cmd, @a ) = @ARGV;
    die "usage: core.pl <command> ...\n" unless defined $cmd;
    $| = 1;
    load_canaries();
    if ( $cmd eq 'call' ) {
        my $args = $JSON->decode( $a[1] );
        my $r = do_call( $a[0], $args, deadline_ms => $a[2] // 10000, point => $a[3] // 'spike.probe' );
        printf "CALL kind=%s elapsed_ms=%.2f %s\n", $r->{kind}, ( $r->{elapsed} // 0 ) * 1000, describe($r);
        return 0;
    }
    if ( $cmd eq 'connect' ) {
        $SIG{PIPE} = 'IGNORE'; # the worker may close first: EPIPE must not kill the client silently
        socket( my $s, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!\n";
        if ( !connect( $s, pack_sockaddr_un( $a[0] ) ) ) { print 'CONNECT err=', errname(), "\n"; return 0; }
        if ( !( $a[1] // '' ) ) { print "CONNECT ok\n"; return 0; }
        my $sent = eval { send_json( $s, { t => 'call', id => 'x', token => 'x', point => 'spike.probe', handler => 'probe', key => 'op', args => { op => 'nop' }, deadline_ms => 2000 } ); 1 };
        my $f = $sent ? eval { read_json( $s, 3 ) } : undef;
        print $f ? "CONNECT served t=$f->{t}\n" : "CONNECT refused-by-worker why=" . ( $P0Wire::why // ( $sent ? "eof" : "send failed" ) ) . "\n";
        return 0;
    }
    if ( $cmd eq 'suite' ) {
        my ( $ma, $mb ) = @a;
        my $f = facts();
        do_call( 'p0b', { op => 'mark', name => '.p0marker' } );
        suite_module( $ma, $mb, $f );
        suite_module( $mb, $ma, $f );
        work_cases( $mb, $f );
        my ( $rc, $vc ) = probe_value( $ma, { op => 'cleanwork' } );
        case ( 'X-work-area-none@' . $ma, $rc->{kind} eq 'fault' && ( $rc->{fault} // '' ) eq 'no_work_area', 'a module with no work area has no /work: ' . describe($rc) );
        git_cases( $mb, $f );
        my $hit = grep { index( $ALLTEXT, $_ ) >= 0 } @CANARY;
        case ( 'X-no-leak', !$hit, $hit ? 'a canary value appeared in the results the call children returned' : scalar(@CANARY) . ' canary values never appeared in any returned data' );
        return 0;
    }
    if ( $cmd eq 'fork' )     { fork_cases( $a[0] );                 return 0; }
    if ( $cmd eq 'deadline' ) { deadline_suite( $a[0] );             return 0; }
    if ( $cmd eq 'bench' )    { bench( $a[0], $a[1], $a[2], $a[3] ); return 0; }
    if ( $cmd eq 'cgroup' )   { cgroup_case( $a[0] );                return 0; }
    die "unknown command $cmd\n";
}

exit main();
