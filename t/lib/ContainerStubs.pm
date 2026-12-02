package ContainerStubs;

# SM1361 R1 (n959): the two programs the shared container's spawner (installers/docker/
# lazysite-spawn) hands its privileged steps to - setpriv(1), which becomes a site's user,
# and chown(1), which gives a site its folder - stood in for, so the entrypoint and
# `lazysite-sites` can run against fixtures as the test's own user. Each stub RECORDS the
# call, one line, in LAZYSITE_STUB_LOG; the setpriv stub then runs the command it was
# given (the drop is the one thing a test cannot do), and the chown stub changes nothing.
#
#   my %env = ContainerStubs::env($dir, $spawn_path);   # to merge into the test's environment
#   ContainerStubs::calls($dir)                           # the recorded lines
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(env calls group_start group_stop group_sweep group_members holding nginx_stub);

# n967: the stub nginx every container test runs. The supervisor sends the nginx it started
# a HUP (a reload) as soon as it has written the first server blocks, which can be before
# the stub has got to a trap: a bash with no HUP handler yet dies of the signal (exit 129)
# and the container goes down with it. So the stub's FIRST instruction is its traps, before
# the `-t` check and anything else. LAZYSITE_STUB_NGINX_DELAY (seconds, test-only) makes
# the stub sleep after its traps and before it starts, widening that window on demand
# without any load.
#
#   ContainerStubs::nginx_stub( reloads => $file )   # count each HUP: a line per reload
#   ContainerStubs::nginx_stub( started => $file )   # write the stub's pid there
#   ContainerStubs::nginx_stub( starts  => $file )   # append the pid there (per start)
# With no `reloads` the stub ignores HUP.
sub nginx_stub {
    my (%o) = @_;
    my $hup = $o{reloads} ? "'echo reload >> \"$o{reloads}\"'" : "''";
    my $s   = "#!/bin/bash\ntrap $hup HUP\ntrap 'exit 0' TERM\n";
    $s .= "[ \"\${1:-}\" = -t ] && exit 0\n";
    $s .= "[ -n \"\${LAZYSITE_STUB_NGINX_DELAY:-}\" ] && sleep \"\$LAZYSITE_STUB_NGINX_DELAY\"\n";
    # n971: nginx writes its pid file only once it can take a signal, which is after the
    # delay here; the supervisor reloads only an nginx that has written it.
    $s .= "[ -n \"\${LAZYSITE_NGINX_PIDFILE:-}\" ] && echo \$\$ > \"\$LAZYSITE_NGINX_PIDFILE\"\n";
    $s .= "echo \$\$ > '$o{started}'\n" if $o{started};
    $s .= "echo \$\$ >> '$o{starts}'\n" if $o{starts};
    $s .= "while :; do sleep 0.2; done\n";
    return $s;
}

sub _spit {
    my ( $p, $s ) = @_;
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $s;
    close $fh;
    chmod 0755, $p;
    return;
}

sub env {
    my ( $dir, $spawn ) = @_;
    _spit( "$dir/setpriv", <<'SH' );
#!/bin/bash
# stub setpriv: record the options, then run the command after --
args=()
while [ $# -gt 0 ]; do
    if [ "$1" = -- ]; then shift; break; fi
    args+=("$1")
    shift
done
printf 'setpriv %s -- %s\n' "${args[*]}" "$*" >> "${LAZYSITE_STUB_LOG:-/dev/null}"
exec "$@"
SH
    _spit( "$dir/chown", <<'SH' );
#!/bin/bash
# stub chown: record, change nothing
printf 'chown %s\n' "$*" >> "${LAZYSITE_STUB_LOG:-/dev/null}"
exit 0
SH
    return (
        LAZYSITE_SETPRIV  => "$dir/setpriv",
        LAZYSITE_CHOWN    => "$dir/chown",
        LAZYSITE_STUB_LOG => "$dir/priv.log",

        # n971: where the stub nginx says it is ready (the supervisor's `pid` file of nginx).
        LAZYSITE_NGINX_PIDFILE => "$dir/nginx.ready.pid",
        LAZYSITE_SPAWN    => $spawn,

     # The group a test's files really have: the stubs cannot give a file another one, and
     # install.pl's own health check reads the group the files are in. (t/tools/861 says
     # '' and sees what the container passes: the site's own gid.)
        LAZYSITE_SERVING_GROUP => scalar( getgrgid( ( split ' ', $( )[0] ) ),

        # The chown stub changes no owner, so a folder the spawner made is still the test
        # user's the next time it is looked at: the test user stands in for the previous
        # owner (www-data), whose folders are given to the site's uid.
        LAZYSITE_LEGACY_UID => $<,
        LAZYSITE_LEGACY_GID => ( split ' ', $( )[0],
    );
}

sub calls {
    my ($dir) = @_;
    open my $fh, '<', "$dir/priv.log" or return ();
    chomp( my @l = <$fh> );
    close $fh;
    return @l;
}

# ---- n966: a container a test starts is its own process group, and never outlives the test ----
#
# The entrypoint is started as the leader of its own group, so that the whole of what it
# starts (pools, runtimes, nginx, the waker, the sites' supervisors) can be told to stop, and
# counted, by the group. A supervisor that leaves a child behind when it ends used to leave
# it running for ever, holding every descriptor it had inherited (the heavy-job lock).
#
#   my $pid = ContainerStubs::group_start( sub { ...set up env and stdio... }, @command );
#   my ( $exit, $leaked ) = ContainerStubs::group_stop($pid);  # TERM the leader, wait, sweep
#   ContainerStubs::group_sweep($pid);                         # END: the group, TERM then KILL
#   ContainerStubs::holding($dir)                              # pids whose command line or
#                                                              #   environment names $dir

# Pids of the live (not zombie) members of process group PGID.
sub group_members {
    my ($pgid) = @_;
    my @m;
    opendir my $dh, '/proc' or return @m;
    for my $p ( grep { /\A\d+\z/ } readdir $dh ) {
        open my $fh, '<', "/proc/$p/stat" or next;
        my $s = <$fh>;
        close $fh;
        next unless defined $s && $s =~ /\A.*\) (\S) (-?\d+) (-?\d+) /s;
        push @m, $p if $3 == $pgid && $1 ne 'Z';
    }
    closedir $dh;
    return @m;
}

sub group_start {
    my ( $setup, @cmd ) = @_;
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        setpgrp( 0, 0 );
        $setup->();
        exec @cmd;
        exit 127;
    }
    setpgrp( $pid, $pid );    # whichever of us gets there first; the group exists before a signal
    return $pid;
}

# TERM the leader (it stops its own children), wait up to SECS for it, then count what it
# left and clear the group: TERM, a bounded wait, KILL. Returns ( exit status or -1, number
# of group members that outlived the leader ).
sub group_stop {
    my ( $pid, $secs ) = @_;
    $secs //= 30;
    require POSIX;
    my $exit = -1;
    kill 'TERM', $pid;
    for ( 1 .. $secs * 10 ) {
        if ( waitpid( $pid, POSIX::WNOHANG() ) == $pid ) { $exit = $? >> 8; last }
        select undef, undef, undef, 0.1;
    }
    my $leaked = scalar( () = group_members($pid) );
    group_sweep($pid);
    return ( $exit, $leaked );
}

sub group_sweep {
    my ($pgid) = @_;
    local $?;    # waitpid sets it, and an END block that calls this must not change the exit status
    require POSIX;
    return unless $pgid;
    for my $sig ( 'TERM', 'KILL' ) {
        last unless group_members($pgid);
        kill $sig, -$pgid;
        for ( 1 .. 30 ) {
            last unless group_members($pgid);
            select undef, undef, undef, 0.1;
        }
    }
    waitpid( $pgid, POSIX::WNOHANG() );
    return;
}

sub holding {
    my ($dir) = @_;
    my @h;
    opendir my $dh, '/proc' or return @h;
    for my $p ( grep { /\A\d+\z/ && $_ != $$ } readdir $dh ) {
        for my $f ( 'cmdline', 'environ' ) {
            open my $fh, '<', "/proc/$p/$f" or next;
            local $/;
            my $s = <$fh>;
            close $fh;
            if ( defined $s && index( $s, $dir ) >= 0 ) { push @h, $p; last }
        }
    }
    closedir $dh;
    return @h;
}

1;
