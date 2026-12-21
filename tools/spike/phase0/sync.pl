#!/usr/bin/perl
# Phase 0 isolation spike: the root sync step of CORE 5.8.2
# (`lazysite-modworkers --sync <site>`), reduced to what the units need.
#
#   sync.pl --sync <site> [--site-root DIR] [--force]
#   sync.pl --read-nominations <site> [--site-root DIR]    (prints what the reader returns)
#
# 1. the site user's uid comes from the root-owned pool unit lazysite@<site>;
# 2. a child drops to that uid and reads the registry and lazysite.conf as
#    untrusted nominations (O_NOFOLLOW, regular files, at most 1 MiB), and
#    returns only module ids and host strings that match their patterns;
# 3. in root, only ids with a manifest in the root-owned package tree, listed
#    in the release manifest with a matching digest, are kept; code path,
#    capabilities, egress mode, limits come from those files only;
# 4. the nominated hosts of the declared host keys are resolved, addresses in
#    the SSRF guard's refused classes are dropped unless the policy file allows
#    that host, and the units are written atomically, daemon-reloaded and the
#    changed ones restarted.
# Perl core only.
use strict;
use warnings;
use POSIX ();
use Fcntl qw(O_RDONLY O_NOFOLLOW LOCK_EX);
use Socket qw(AF_INET AF_INET6 SOCK_STREAM getaddrinfo getnameinfo NI_NUMERICHOST NI_NUMERICSERV unpack_sockaddr_in unpack_sockaddr_in6);
use Time::HiRes qw(time sleep);
BEGIN {
    my ($d) = $0 =~ m{^(.*)/[^/]*$};
    $d = '.' unless defined $d && length $d;
    unshift @INC, "$d/lib", "$d/../../../lib";
}
use Lazysite::Paths qw(lazysite_dir);
use JSON::PP        ();

my $JSON    = JSON::PP->new->utf8->canonical;
my $PKG     = $ENV{P0_PKG}     // '/usr/local/share/p0spike';
my $UNITDIR = $ENV{P0_UNITDIR} // '/etc/systemd/system';
my $STATE   = $ENV{P0_STATE}   // '/var/lib/p0spike';
my $ROOTS   = $ENV{P0_ROOTS}   // '/srv/p0spike/roots';
my $RUN     = '/run/lazysite';
my $MAXFILE = 1024 * 1024;
my $ID_RE   = qr/^[a-z][a-z0-9-]{1,39}$/;
my $HOST_RE = qr/^[A-Za-z0-9][A-Za-z0-9.:\-]{0,252}$/;
my $KEY_RE  = qr/^[a-z][a-z0-9_]{0,63}$/;

sub slog {
    my ($m) = @_;
    print STDERR "sync: $m\n";
    mkdir $STATE unless -d $STATE;
    if ( open( my $fh, '>>', "$STATE/sync.log" ) ) { print {$fh} POSIX::strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime ), " $m\n"; close $fh; }
    return;
}

sub slurp {
    my ($p) = @_;
    open( my $fh, '<', $p ) or return undef;
    local $/;
    my $d = <$fh>;
    close $fh;
    return $d;
}

sub load_json {
    my ($p) = @_;
    my $d = slurp($p);
    return undef unless defined $d;
    return eval { $JSON->decode($d) };
}

# ---------------------------------------------------------------- the reader

sub reader_child {
    my ($root) = @_;
    my $lz     = lazysite_dir($root);
    my %out = ( uid => $< + 0, euid => $> + 0, ids => [], hosts => {}, dropped => { ids => 0, hosts => 0, files => 0 } );
    my $reg      = read_untrusted( "$lz/modules.registry.json", \%out );
    my $reg_data = defined $reg ? eval { $JSON->decode($reg) } : undef;
    if ( ref $reg_data eq 'HASH' && ref $reg_data->{modules} eq 'ARRAY' ) {
        for my $e ( @{ $reg_data->{modules} } ) {
            next unless ref $e eq 'HASH' && $e->{enabled};
            my $id = $e->{id};
            if ( defined $id && !ref $id && $id =~ $ID_RE ) { push @{ $out{ids} }, $id; }
            else                                            { $out{dropped}{ids}++; }
        }
    }
    my $conf = read_untrusted( "$lz/lazysite.conf", \%out );
    if ( defined $conf ) {
        for my $line ( split /\n/, $conf ) {
            next unless $line =~ /^([^:\s]+):\s*(.*)$/;
            my ( $k, $v ) = ( $1, $2 );
            next unless $k =~ /_hosts$/;
            if ( $k !~ $KEY_RE ) { $out{dropped}{hosts}++; next; }
            for my $h ( grep { length } split /[\s,]+/, $v ) {
                if ( length $h <= 253 && $h =~ $HOST_RE ) { push @{ $out{hosts}{$k} }, $h; }
                else                                      { $out{dropped}{hosts}++; }
            }
        }
    }
    return \%out;
}

sub read_untrusted {
    my ( $path, $out ) = @_;
    my $fh;
    if ( !sysopen( $fh, $path, O_RDONLY | O_NOFOLLOW ) ) { $out->{dropped}{files}++; return undef; }
    if ( !-f $fh ) { $out->{dropped}{files}++; return undef; }
    my $n = sysread( $fh, my $buf, $MAXFILE + 1 );
    if ( !defined $n || $n > $MAXFILE ) { $out->{dropped}{files}++; return undef; }
    return $buf;
}

sub read_nominations {
    my ( $uid, $gid, $root ) = @_;
    pipe( my $r, my $w ) or die "pipe: $!\n";
    my $pid = fork();
    die "fork: $!\n" unless defined $pid;
    if ( !$pid ) {
        close $r;
        $( = $gid;
        $) = "$gid $gid";
        POSIX::setuid($uid);
        my $ok = ( $< == $uid && $> == $uid && $) =~ /^\Q$gid\E( \Q$gid\E)*$/ );
        if ( $ok && $uid != 0 ) {
            eval { $> = 0; };
            $ok = 0 if $> == 0;
        }
        POSIX::_exit(3) unless $ok && $uid != 0;
        my $o = reader_child($root);
        print {$w} $JSON->encode($o);
        close $w;
        POSIX::_exit(0);
    }
    close $w;
    local $/;
    my $raw = <$r>;
    close $r;
    waitpid( $pid, 0 );
    my $st = $? >> 8;
    die "reader child failed (status $st)\n" if $st != 0 || !defined $raw;
    die "reader output over 1 MiB\n"         if length $raw > $MAXFILE;
    my $o = eval { $JSON->decode($raw) };
    die "reader output is not JSON\n" unless ref $o eq 'HASH';

    # the pipe is untrusted input too: validate again in root
    my @ids = grep { defined $_ && !ref $_ && /$ID_RE/ } @{ $o->{ids} || [] };
    my %hosts;
    for my $k ( grep { /$KEY_RE/ } keys %{ $o->{hosts} || {} } ) {
        $hosts{$k} = [ grep { defined $_ && !ref $_ && length $_ <= 253 && /$HOST_RE/ } @{ $o->{hosts}{$k} } ];
    }
    return { ids => \@ids, hosts => \%hosts, dropped => $o->{dropped}, uid => $o->{uid}, euid => $o->{euid} };
}

# ---------------------------------------------------------------- the SSRF guard

sub refused_class {
    my ( $fam, $ip ) = @_;
    if ( $fam == AF_INET ) {
        my @o = unpack( 'C4', $ip );
        return 'unspecified' if $o[0] == 0;
        return 'loopback'    if $o[0] == 127;
        return 'link-local'  if $o[0] == 169 && $o[1] == 254;
        return 'private' if $o[0] == 10 || ( $o[0] == 172 && $o[1] >= 16 && $o[1] <= 31 ) || ( $o[0] == 192 && $o[1] == 168 ) || ( $o[0] == 100 && $o[1] >= 64 && $o[1] <= 127 );
        return 'multicast' if $o[0] >= 224 && $o[0] <= 239;
        return undef;
    }
    my @b = unpack( 'C16', $ip );
    return 'unspecified'  if !grep { $_ } @b;
    return 'loopback'     if ( !grep { $_ } @b[ 0 .. 14 ] ) && $b[15] == 1;
    return 'link-local'   if $b[0] == 0xfe                  && ( $b[1] & 0xc0 ) == 0x80;
    return 'unique-local' if ( $b[0] & 0xfe ) == 0xfc;
    return 'multicast'    if $b[0] == 0xff;
    return refused_class( AF_INET, pack( 'C4', @b[ 12 .. 15 ] ) ) if ( !grep { $_ } @b[ 0 .. 9 ] ) && $b[10] == 0xff && $b[11] == 0xff;
    return undef;
}

# Returns ( \@allowed_addresses, \@dropped_descriptions ).
sub resolve_host {
    my ( $host, $policy ) = @_;
    my $allow_host = grep { $_ eq $host } @{ $policy->{ssrf_allow_hosts} || [] };
    my ( $err, @res ) = getaddrinfo( $host, '', { socktype => SOCK_STREAM } );
    return ( [], ["$host: unresolved"] ) if $err;
    my ( %seen, @ok, @dropped );
    for my $r (@res) {
        my ( $e, $addr ) = getnameinfo( $r->{addr}, NI_NUMERICHOST | NI_NUMERICSERV );
        next if $e || $seen{$addr}++;
        my $ip = $r->{family} == AF_INET ? ( unpack_sockaddr_in( $r->{addr} ) )[1] : ( unpack_sockaddr_in6( $r->{addr} ) )[1];
        my $class = refused_class( $r->{family}, $ip );
        if ( $class && !$allow_host ) { push @dropped, "$addr($class)"; next; }
        push @ok, $addr;
    }
    return ( \@ok, \@dropped );
}

# ---------------------------------------------------------------- units

sub unit_base { my ( $site, $id ) = @_; return "lazysite-mod-$site--$id"; }

# The work-area forms, tried in this order by setup.sh. Lab finding (systemd 257.13): StateDirectory=
# itself makes systemd want a user namespace, which fails with EPERM; DynamicUser and RootDirectory
# are not the trigger. state = the CORE 5.8.2 form; nsopen = state without RestrictNamespaces=yes
# (tests whether our own restriction refuses systemd's user namespace); bound = a static system user,
# no StateDirectory, and a work directory made and chowned by setup, bound at /work.
sub work_variant {
    my $v = $ENV{P0_WORK_VARIANT} // slurp("$STATE/work-variant") // 'state';
    chomp $v;
    return $v =~ /^(?:nsopen|bound)$/ ? $v : 'state';
}

sub service_text {
    my ( $site, $id, $mf, $uid, $ips ) = @_;
    my $base = unit_base( $site, $id );
    my $lim  = $mf->{limits};
    my $maxc = $lim->{max_concurrent};
# CORE 5.8.2: four per max_concurrent slot plus two. A manifest may raise it (tasks_max) for
# a module that runs programs: one git push is the call child, git, git-remote-http, the
# askpass helper and pack-objects or index-pack, and a spike must not fail on a count the
# spec only estimates. run.sh reports the value it finds.
    my $tasks = $lim->{tasks_max} // ( 4 * $maxc + 2 );
    my $code  = "$PKG/modules/$id/$mf->{version}";
    my @bind  = ( '/usr', '-/etc/ssl/certs', "$code:/code" );
    for my $d ( '/lib', '/lib64' ) { push @bind, $d if -d $d && !-l $d; }
    my $wv = $mf->{work} ? work_variant() : 'state';
    my @env = ( "P0_SITE_UID=$uid", "P0_MODULE=$id", 'P0_IDLE_S=60', "P0_MAX_CONC=$maxc", 'P0_MODE=fork', 'P0_WORK=' . '/work', 'P0_PRIVATE_PIDS=1', 'P0_BINS=' . join( ',', @{ $mf->{bins} || [] } ) );
    my $t = "[Unit]\nDescription=lazysite phase 0 spike worker $id of $site\n\n[Service]\nType=simple\n";
    $t .= 'ExecStart=/usr/bin/perl ' . '/code/worker.pl' . "\n";
    $t .= "Restart=on-failure\nRestartSec=1s\nRestartSteps=3\nRestartMaxDelaySec=10s\nSyslogIdentifier=p0worker-$id\n";
    $t .= $wv eq 'bound' ? "User=$base\nGroup=$base\n" : "DynamicUser=yes\n";
    $t .= 'Environment="' . join( '" "', @env ) . "\"\n";
    $t .= "RootDirectory=$ROOTS/$id\n";
    $t .= 'BindReadOnlyPaths=' . join( ' ', @bind ) . "\n";
    if ( $mf->{work} ) {
        if ( $wv eq 'bound' ) {
            # a static User= does not imply what DynamicUser=yes does; set it explicitly
            $t .= "BindPaths=$STATE/work/$id:/work\nReadWritePaths=/work\nProtectSystem=strict\nRemoveIPC=yes\n";
        }
        else {
            $t .= "StateDirectory=$base\nStateDirectoryMode=0700\n";
            $t .= "BindPaths=/var/lib/private/$base:/work\n";
        }
    }
    $t .= <<'HARDEN';
NoNewPrivileges=yes
CapabilityBoundingSet=
PrivatePIDs=yes
ProtectProc=invisible
ProcSubset=pid
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
RestrictSUIDSGID=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
RestrictNamespaces=yes
SystemCallFilter=@system-service
SystemCallFilter=~@privileged @resources @mount @debug @module @raw-io @reboot @swap @cpu-emulation @obsolete
SystemCallFilter=setrlimit prlimit64
SystemCallArchitectures=native
KillMode=control-group
HARDEN
    $t =~ s{^RestrictNamespaces=yes\n}{}m if $wv eq 'nsopen';
    $t .= "LimitCPU=$lim->{cpu_s}\nLimitAS=$lim->{as_mb}M\nLimitNOFILE=$lim->{nofile}\nTasksMax=$tasks\n";
    if ( $mf->{egress} eq 'direct' ) {
        $t .= "RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6\nIPAddressDeny=any\n";
        $t .= 'IPAddressAllow=' . join( ' ', @$ips ) . "\n" if @$ips;
    }
    else {
        $t .= "PrivateNetwork=yes\nRestrictAddressFamilies=AF_UNIX\n";
    }
    return $t;
}

sub socket_text {
    my ( $site, $id ) = @_;
    return "[Unit]\nDescription=lazysite phase 0 spike socket $id of $site\n\n[Socket]\nListenStream=$RUN/mod/$site/$id.sock\n"
        . "SocketUser=$_[2]\nSocketGroup=$_[3]\nSocketMode=0600\nDirectoryMode=0711\nAccept=no\n\n[Install]\nWantedBy=sockets.target\n";
}

sub write_atomic {
    my ( $path, $text ) = @_;
    my $old = slurp($path);
    return 0 if defined $old && $old eq $text;
    my $tmp = "$path.tmp$$";
    open( my $fh, '>', $tmp ) or die "write $tmp: $!\n";
    print {$fh} $text;
    close $fh or die "close $tmp: $!\n";
    chmod 0644, $tmp;
    rename $tmp, $path or die "rename $tmp: $!\n";
    return 1;
}

sub sh {
    my (@cmd) = @_;
    my $rc = system(@cmd);
    return $rc == 0;
}

sub digest_ok {
    my ( $id, $mf, $rel ) = @_;
    my $entry = $rel->{modules}{$id} or return ( 0, 'not in the release manifest' );
    return ( 0, 'version differs from the release manifest' ) if ( $entry->{version} // '' ) ne $mf->{version};
    my $dir = "$PKG/modules/$id/$mf->{version}";
    for my $f ( sort keys %{ $entry->{files_sha256} || {} } ) {
        open( my $ph, '-|', 'sha256sum', "$dir/$f" ) or return ( 0, 'sha256sum unavailable' );
        my $line = <$ph> // '';
        close $ph;
        my ($sum) = $line =~ /^([0-9a-f]{64})/;
        return ( 0, 'digest_mismatch' ) unless defined $sum && $sum eq $entry->{files_sha256}{$f};
    }
    return ( 1, 'ok' );
}

sub site_uid {
    my ($site) = @_;
    my $unit = slurp("$UNITDIR/lazysite\@$site.service") // die "no pool unit lazysite\@$site.service\n";
    my ($user) = $unit =~ /^User=(\S+)$/m;
    die "pool unit has no User=\n" unless defined $user;
    my ( undef, undef, $uid, $gid ) = getpwnam($user);
    die "unknown user $user\n" unless defined $uid;
    return ( $user, $uid, $gid );
}

sub do_sync {
    my ( $site, $root, $force ) = @_;
    mkdir $RUN, 0711 unless -d $RUN;
    chmod 0711, $RUN;
    open( my $lk, '>>', "$RUN/sync-$site.lock" ) or die "lock: $!\n";
    flock( $lk, LOCK_EX );

    # coalesce: at most one run per site per 10 s
    my $stamp = "$RUN/sync-$site.stamp";
    if ( !$force && -e $stamp ) {
        my $age = time - ( stat $stamp )[9];
        if ( $age < 10 ) { sleep( 10 - $age ); slog( sprintf( 'coalesced: waited %.1f s', 10 - $age ) ); }
    }
    my ( $user, $uid, $gid ) = site_uid($site);
    my $nom = read_nominations( $uid, $gid, $root );
    slog( "READER site=$site site_uid=$uid reader_uid=$nom->{uid} reader_euid=$nom->{euid} ids=" . scalar @{ $nom->{ids} } . " dropped_ids=$nom->{dropped}{ids} dropped_hosts=$nom->{dropped}{hosts} dropped_files=$nom->{dropped}{files}" );

    my $policy = load_json("$PKG/policy/modules.json")  or die "no policy file\n";
    my $rel    = load_json("$PKG/release/modules.json") or die "no release manifest\n";
    my ( %wanted, $changed );
    for my $id ( @{ $nom->{ids} } ) {
        my $mf = load_json("$PKG/manifests/$id.json");
        if ( !$mf ) { slog("DROP id=$id: no manifest in the package tree"); next; }
        if ( ( $mf->{tier} // '' ) ne 'isolated' || !$mf->{version} || !$mf->{limits} || !$mf->{egress} ) { slog("DROP id=$id: manifest invalid or not isolated"); next; }
        my ( $ok, $why ) = digest_ok( $id, $mf, $rel );
        if ( !$ok ) { slog("DROP id=$id: $why"); next; }
        my @ips;
        for my $key ( @{ $mf->{host_keys} || [] } ) {
            for my $h ( @{ $nom->{hosts}{$key} || [] } ) {
                my ( $good, $bad ) = resolve_host( $h, $policy );
                push @ips, @$good;
                slog( "HOSTS id=$id host=$h allow=" . join( ',', @$good ) . ' dropped=' . join( ',', @$bad ) );
            }
        }
        my $base = unit_base( $site, $id );
        if ( $mf->{work} ) {
            my $wv = work_variant();
            if ( open( my $wf, '>', "$STATE/work-dir-$id" ) ) { print {$wf} $wv eq 'bound' ? "$STATE/work/$id\n" : "/var/lib/private/$base\n"; close $wf; }
            if ( open( my $of, '>', "$STATE/work-owner-$id" ) ) { print {$of} $wv eq 'bound' ? "static user $base\n" : "dynamic user\n"; close $of; }
            if ( defined $ENV{P0_WORK_VARIANT} && open( my $vf, '>', "$STATE/work-variant" ) ) { print {$vf} "$ENV{P0_WORK_VARIANT}\n"; close $vf; }
            slog( 'WORK id=' . $id . ' variant=' . work_variant() );
        }
        mkdir "$ROOTS/$id" unless -d "$ROOTS/$id";
        my $c1 = write_atomic( "$UNITDIR/$base.service", service_text( $site, $id, $mf, $uid, \@ips ) );
        my $c2 = write_atomic( "$UNITDIR/$base.socket", socket_text( $site, $id, $user, ( getgrgid($gid) )[0] ) );
        $wanted{$base} = { svc => $c1, sock => $c2 };
        $changed ||= $c1 || $c2;
        slog( "UNITS id=$id service_written=$c1 socket_written=$c2 allow=" . join( ',', @ips ) );
    }

    # a module no longer nominated loses its units
    opendir( my $dh, $UNITDIR ) or die "opendir $UNITDIR: $!\n";
    for my $f ( grep { /^lazysite-mod-\Q$site\E--[a-z0-9-]+\.(?:service|socket)$/ } readdir $dh ) {
        my ($base) = $f =~ /^(.*)\.(?:service|socket)$/;
        next if $wanted{$base};
        sh( 'systemctl', 'stop', $f );
        unlink "$UNITDIR/$f";
        slog("REMOVED $f (no longer nominated)");
        $changed = 1;
    }
    closedir $dh;
    sh( 'systemctl', 'daemon-reload' ) if $changed;
    for my $base ( sort keys %wanted ) {
        sh( 'systemctl', 'restart', "$base.service" ) if $wanted{$base}{svc} && system( 'systemctl', 'is-active', '--quiet', "$base.service" ) == 0;
        if ( $wanted{$base}{sock} && system( 'systemctl', 'is-active', '--quiet', "$base.socket" ) == 0 ) { sh( 'systemctl', 'restart', "$base.socket" ); }
        sh( 'systemctl', 'start', "$base.socket" );
    }
    if ( open( my $sfh, ">", $stamp ) ) { close $sfh; }
    slog( 'DONE site=' . $site . ' modules=' . join( ',', sort keys %wanted ) );
    return 0;
}

# ---------------------------------------------------------------- entry

sub main {
    my @a = @ARGV;
    my ( $mode, $site, $root, $force );
    while (@a) {
        my $x = shift @a;
        if    ( $x eq '--sync' )             { $mode  = 'sync'; $site = shift @a; }
        elsif ( $x eq '--read-nominations' ) { $mode  = 'read'; $site = shift @a; }
        elsif ( $x eq '--site-root' )        { $root  = shift @a; }
        elsif ( $x eq '--force' )            { $force = 1; }
        elsif ( $x eq '--check' )            { print "sync.pl ok\n"; return 0; }
        else                                 { die "unknown argument $x\n"; }
    }
    die "usage: sync.pl --sync <site> | --read-nominations <site> [--site-root DIR] [--force]\n" unless $mode && defined $site;
    die "sync.pl must run as root\n" if $> != 0;
    $root //= '/srv/p0spike/site';
    if ( $mode eq 'read' ) {
        my ( undef, $uid, $gid ) = site_uid($site);
        print $JSON->encode( read_nominations( $uid, $gid, $root ) ), "\n";
        return 0;
    }
    return do_sync( $site, $root, $force );
}

exit main();
