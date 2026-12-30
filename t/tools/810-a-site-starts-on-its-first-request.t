#!/usr/bin/perl
# SM1477 (rulings 332, 333; reviews D1 F1.5, D4): A SITE INSTANCE STARTS ON ITS FIRST
# REQUEST, AND STOPS WHEN IT IS IDLE.
#
# The real entrypoint (installers/docker/entrypoint.sh), the real waker
# (installers/docker/lazysite-waker) and the real `lazysite-sites`, against a stub
# engine. Only what needs a container is stood in for: nginx (a process), install.pl
# (it writes the install state and records the site), each site's pool (it listens on
# its socket after a delay the test sets, and answers a FastCGI request with a page),
# its runtime (it heartbeats), and curl. The test itself speaks FastCGI to a site's
# socket, as nginx does.
#
#   - at container start nothing is installed or started: every site is `idle`, and
#     its socket is held;
#   - a cold first request is answered within the budget, and leaves one running pool;
#   - eight concurrent first requests start ONE instance, once installed;
#   - no more than LAZYSITE_MAX_STARTS sites start at once, and every request is answered;
#   - a request held longer than the budget is answered 503 with Retry-After;
#   - a site with no request for the idle time stops (and is not installed again when it
#     starts again), and a site with requests stays up;
#   - an always-on site is started with the container and never stops;
#   - a site whose daemon extension is on keeps its runtime when its pool stops, so a
#     scheduled job on an idle site still runs; one whose extension is off keeps nothing.
#
# Every wait is bounded, the test has a deadline, and END stops everything it started.
use strict;
use warnings;
use Test::More;
use File::Path       qw(make_path);
use IO::Socket::UNIX ();
use IO::Select       ();
use POSIX            ();
use Time::HiRes      qw(time sleep);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper    qw(repo_root site_tempdir);
use PreRenameSite qw(slurp spit);
use ContainerStubs ();

my $root = repo_root();
my $pkg  = "$root/installers/docker";
my $t    = site_tempdir() =~ s{/site/public_html\z}{}r;

my $IDLE   = 4;     # seconds before an idle site stops
# Seconds a first request may be held: the product's own default. It was 10, and the queued
# pair of 'bounded concurrent starts' (two starts at a time, four sites) was answered 503 on
# a slow build machine: the wait for a turn counts against the budget, so a budget close to
# what two rounds of starts take measures the host. Nothing here asserts a small value: what
# the budget does is held by the site that never listens (503 at the budget, whatever it is).
my $BUDGET = 60;

# ---- the stub engine ----
my $eng = "$t/engine";
make_path( "$eng/tools", "$eng/installers/nginx" );
spit( "$eng/installers/nginx/vhost-one-rule-pool.conf.example", slurp("$root/installers/nginx/vhost-one-rule-pool.conf.example") );
spit( "$eng/VERSION",               "9.9.9\n" );
spit( "$eng/release-manifest.json", qq({"version":"9.9.9"}) );
spit( "$eng/install.pl",            <<"STUB" );
use strict; use warnings;
my (\$d) = grep { \$ARGV[\$_] eq '--docroot' } 0 .. \$#ARGV;
my \$docroot = \$ARGV[ \$d + 1 ];
my (\$name) = \$docroot =~ m{/([^/]+)/html\\z};
open my \$l, '>>', '$t/install.log'; print {\$l} "\$name\\n"; close \$l;
open my \$s, '>', "\$docroot-lazysite/.install-state.json" or die; print {\$s} qq({"version":"9.9.9"}); close \$s;
STUB

# A pool: listens after $t/delay-NAME seconds (never, for a delay of 999), and answers
# each FastCGI request with a page naming the site.
spit( "$eng/tools/lazysite-pool.pl", <<"STUB" );
use strict; use warnings; use IO::Socket::UNIX ();
\$SIG{TERM} = sub { exit 0 }; \$SIG{PIPE} = 'IGNORE';
my %a = \@ARGV; my \$i = \$a{'--instance'};
open my \$o, '>>', "$t/pool-\$i.pids"; print {\$o} "\$\$\\n"; close \$o;
my \$delay = 0;
if ( open my \$d, '<', "$t/delay-\$i" ) { \$delay = ( <\$d> // 0 ) + 0 }
select undef, undef, undef, \$delay if \$delay;
my \$sock = "\$a{'--run-dir'}/\$i.sock"; unlink \$sock;
my \$l = IO::Socket::UNIX->new( Local => \$sock, Listen => 20 ) or die "listen \$sock: \$!";
sub rec { my (\$ty, \$c) = \@_; pack( 'CCnnCC', 1, \$ty, 1, length \$c, 0, 0 ) . \$c }
while (1) {
    my \$c = \$l->accept or next;
    my \$full = 0;
    while ( read( \$c, my \$h, 8 ) == 8 ) {
        my ( undef, \$ty, undef, \$len, \$pad ) = unpack 'CCnnC', \$h;
        read( \$c, my \$b, \$len + \$pad ) if \$len + \$pad;
        if ( \$ty == 5 && \$len == 0 ) { \$full = 1; last }
    }
    do { close \$c; next } unless \$full;
    my \$body = "Status: 200 OK\\r\\nContent-Type: text/plain\\r\\n\\r\\nhello \$i\\n";
    print {\$c} rec( 6, \$body ), rec( 6, '' ), rec( 3, pack( 'NCx3', 0, 0 ) );
    close \$c;
}
STUB

# A runtime: --wanted says yes for a site with $t/daemon-on-NAME; run, it records a
# heartbeat a second (the scheduled job), or ends at once when it is not wanted.
spit( "$eng/tools/lazysited.pl", <<"STUB" );
use strict; use warnings;
my %a = \@ARGV; my (\$name) = \$a{'--docroot'} =~ m{/([^/]+)/html\\z};
my \$on = -e "$t/daemon-on-\$name";
exit( \$on ? 0 : 1 ) if grep { \$_ eq '--wanted' } \@ARGV;
exit 0 unless \$on;
\$SIG{TERM} = sub { exit 0 };
open my \$o, '>>', "$t/daemon-\$name.starts"; print {\$o} "\$\$\\n"; close \$o;
while (1) { open my \$h, '>>', "$t/heartbeat-\$name"; print {\$h} time, "\\n"; close \$h; sleep 1 }
STUB
spit( "$t/nginx", ContainerStubs::nginx_stub() );
# curl stands in for nginx: it asks the site's socket, so a probe through it is a real request.
spit( "$t/curl", <<"STUB" );
use strict; use warnings; use IO::Socket::UNIX ();
my \@a = \@ARGV; my \$host = ( map { /^Host: (\\S+)/ ? \$1 : () } \@a )[0] // '';
my \$name; if ( open my \$c, '<', "$t/sites/sites.conf" ) { while (<\$c>) { my (\$n, \@h) = split; \$name = \$n if grep { \$_ eq \$host } \@h } }
my \$ok = 0;
if ( defined \$name ) {
    my \$s = IO::Socket::UNIX->new( Peer => "$t/run/\$name.sock", Timeout => 5 );
    if (\$s) {
        print {\$s} pack( 'CCnnCC', 1, 1, 1, 8, 0, 0 ), pack( 'nCx5', 1, 0 ), pack( 'CCnnCC', 1, 4, 1, 0, 0, 0 ), pack( 'CCnnCC', 1, 5, 1, 0, 0, 0 );
        local \$SIG{ALRM} = sub { die "t\\n" }; alarm 100;
        my \$r = do { local \$/; eval { <\$s> } } // '';
        \$ok = \$r =~ /hello/;
    }
}
print( ( grep { \$_ eq '-D' } \@a ) ? ( \$ok ? "HTTP/1.1 200 OK\\r\\n\\r\\n" : '' ) : ( \$ok ? '200' : '000' ) );
STUB
chmod 0755, "$t/nginx";
# curl is run as a program: give it a shebang to the test's perl.
spit( "$t/curl", "#!$^X\n" . slurp("$t/curl") );
chmod 0755, "$t/curl";

my $sites = "$t/sites";
my $run   = "$t/run";
make_path($sites);
my @NAMES = qw(alpha beta delta epsilon zeta s1 s2 s3 s4 slow);
spit( "$sites/sites.conf", join( '', map { "$_ $_.example.test\n" } @NAMES ) );
for my $n (@NAMES) {    # installed already, as sites are when the container starts
    make_path("$sites/$n/html-lazysite");
    spit( "$sites/$n/html-lazysite/.install-state.json", qq({"version":"9.9.9"}) );
}
spit( "$t/daemon-on-zeta", '1' );
spit( "$t/delay-beta",     '1.2' );
spit( "$t/delay-$_",       '1' ) for qw(s1 s2 s3 s4);
spit( "$t/delay-slow",     '999' );

my %ENVS = (
    ContainerStubs::env( $t, "$pkg/lazysite-spawn" ),
    LAZYSITE_SITES => $sites, LAZYSITE_RUN_DIR => $run, LAZYSITE_NGINX_DIR => "$t/nginx.d",
    LAZYSITE_PERL  => $^X,    LAZYSITE_NGINX   => "$t/nginx", LAZYSITE_CURL => "$t/curl",
    LAZYSITE_ENGINE       => $eng, LAZYSITE_WAKER       => "$pkg/lazysite-waker",
    LAZYSITE_DAEMON_RETRY => 60,   LAZYSITE_BACKOFF     => 1, LAZYSITE_CRASH_LIMIT => 2,
    LAZYSITE_IDLE_SECONDS => $IDLE, LAZYSITE_MAX_STARTS => 2, LAZYSITE_WAKE_BUDGET => $BUDGET,
    LAZYSITE_POOL_WAIT => 20,
);

# ---- stopping everything, however the test ends ----
$SIG{ALRM} = sub { die "t/tools/810: over its 500 s deadline\n" };
alarm 500;    # the held request above takes $BUDGET to be refused
my $ENTRY;
sub pids_of { my ($f) = @_; return map { chomp; $_ } grep { /\d/ } split /^/, ( slurp($f) // '' ) }
END {
    local $?;
    ContainerStubs::group_sweep($ENTRY) if $ENTRY;    # n966: the container's whole process group
    for my $f ( glob("$t/pool-*.pids"), glob("$t/daemon-*.starts") ) {
        for my $p ( pids_of($f) ) { kill 'KILL', $p if kill 0, $p }
    }
}

sub start_container {
    unlink "$t/run.log";
    my $pid = ContainerStubs::group_start(
        sub {
            delete $ENV{PERL5LIB};
            @ENV{ keys %ENVS } = values %ENVS;
            open STDOUT, '>',  "$t/run.log";
            open STDERR, '>&', \*STDOUT;
        },
        'bash', "$pkg/entrypoint.sh", 'run'
    );
    return $ENTRY = $pid;
}

sub sites_cmd {
    my (@args) = @_;
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    local @ENV{ keys %ENVS } = values %ENVS;
    my $cmd = join ' ', map { quotemeta } 'bash', "$pkg/lazysite-sites", @args;
    my $out = `$cmd 2>&1`;
    return ( $? >> 8, $out );
}

sub state_of { my ($n) = @_; return ( split /\t/, slurp("$run/status/$n") // '' )[0] // '' }

sub wait_for {    # bounded
    my ( $what, $secs, $code ) = @_;
    my $end = time + $secs;
    while ( time < $end ) { return 1 if $code->(); sleep 0.1 }
    diag "timed out waiting for $what; the log:\n" . ( slurp("$t/run.log") // '' );
    if ($ENTRY) {
        diag( "the entrypoint $ENTRY: " . join( ' ', map { s/\s+/ /gr } grep {/^(State|SigPnd|ShdPnd|SigBlk|SigIgn|SigCgt)/} split /^/m, slurp("/proc/$ENTRY/status") // '' ) . ' wchan ' . ( slurp("/proc/$ENTRY/wchan") // '' ) );
        diag( "files: " . join ' ', map { s{^\Q$run\E/}{}r } glob("$run/{wake,idle,guard,pinned,starting}/*") );
    }
    return 0;
}

sub wait_state { my ( $n, $want, $secs ) = @_; return wait_for( "$n to be $want (is '" . state_of($n) . "')", $secs // 30, sub { state_of($n) eq $want } ) }

# A FastCGI request to a site's socket, as nginx makes one. Returns the handle.
sub request {
    my ($n) = @_;
    my $c = IO::Socket::UNIX->new( Peer => "$run/$n.sock", Timeout => 5 ) or return;
    print {$c} pack( 'CCnnCC', 1, 1, 1, 8, 0, 0 ), pack( 'nCx5', 1, 0 ), pack( 'CCnnCC', 1, 4, 1, 0, 0, 0 ), pack( 'CCnnCC', 1, 5, 1, 0, 0, 0 );
    return $c;
}

sub answer {    # the whole answer, within $secs
    my ( $c,   $secs ) = @_;
    my ( $buf, $sel )  = ( '', IO::Select->new($c) );
    my $end = time + $secs;
    while ( time < $end ) {
        next unless $sel->can_read(0.2);
        my $n = sysread( $c, my $b, 65536 );
        last unless $n;
        $buf .= $b;
    }
    close $c;
    return $buf;
}

sub count_lines { my ($f) = @_; my $s = slurp($f) // ''; return $s =~ tr/\n// }
sub starts_of   { my ($n) = @_; return count_lines("$t/pool-$n.pids") }
sub installs_of { my ($n) = @_; return scalar grep { $_ eq "$n\n" } split /^/m, ( slurp("$t/install.log") // '' ) }
sub alive { my ($p) = @_; return $p && kill( 0, $p ) && ( slurp("/proc/$p/stat") // '' ) !~ /\) Z / }
sub supervisor_pid { my ($n) = @_; my ($p) = pids_of("$run/sites/$n.pid"); return $p }

# ===================================================================== start
start_container();
ok( wait_for( 'every site to be listed idle', 60, sub { !grep { state_of($_) ne 'idle' } @NAMES } ),
    'at container start every installed site is idle, and none was started' );
is( scalar( () = glob("$t/pool-*.pids") ), 0, 'no pool was started' );
is( installs_of('alpha'), 0, 'and no site was installed or reinstalled at the start' );
# The supervisor says `idle` when it asks the waker to hold the socket (guard/NAME); the
# waker binds on its next sync, 0.2 s at most. So wait for it, bounded: the nightly suite
# (2026-12-02, -j 8) asked in that gap and failed. A socket never held still fails here.
ok( wait_for( 'the waker to hold the socket', 10, sub { -S "$run/alpha.sock" } ),
    "its socket is held (nginx has somewhere to connect)" );

my ( $rc, $out ) = sites_cmd('status');
is( $rc, 0, 'status exits 0 with every site idle (an idle site is not a fault)' );
like( $out, qr/^alpha\s+idle\s+-\s/m, 'and says idle, without asking the site (which would start it)' );
is( starts_of('alpha'), 0, 'asking status did not start one' );

# ===================================================================== cold start
my $t0   = time;
my $c    = request('alpha') or TestHelper::cannot_run('cannot connect to the held socket');
my $ans  = answer( $c, $BUDGET + 5 );
my $took = time - $t0;
like( $ans, qr/hello alpha/, 'a cold first request is answered' );
cmp_ok( $took, '<', $BUDGET, sprintf( 'within the first-request budget (%.1f s of %d)', $took, $BUDGET ) );
ok( wait_state( 'alpha', 'serving' ), 'the site is serving afterwards' );
is( starts_of('alpha'),   1, 'with one pool' );
is( installs_of('alpha'), 1, 'installed once, at this first start' );
is( answer( request('alpha'), 5 ) =~ /hello alpha/ ? 1 : 0, 1, 'a second request goes straight to the pool' );

# ===================================================================== concurrent first requests
my @c = map { request('beta') } 1 .. 8;
is( scalar( grep { defined } @c ), 8, 'eight connections to a stopped site' );
my @answers = map { answer( $_, $BUDGET + 5 ) } @c;
is( scalar( grep { /hello beta/ } @answers ), 8, 'all eight are answered' );
is( starts_of('beta'),                        1, 'by ONE instance' );
is( installs_of('beta'),                      1, 'installed once' );

# ===================================================================== bounded concurrent starts
{
    my @conn = map { [ $_, request($_) ] } qw(s1 s2 s3 s4);
    my $max  = 0;
    my $end  = time + $BUDGET + 15;
    my %got;
    while ( time < $end && keys %got < 4 ) {
        my $n = () = glob("$run/starting/*");
        $max = $n if $n > $max;
        for my $p (@conn) {
            my ( $name, $h ) = @$p;
            next if $got{$name} || !IO::Select->new($h)->can_read(0.05);
            my $b = '';
            while ( IO::Select->new($h)->can_read(0.2) ) {
                my $k = sysread( $h, my $chunk, 65536 );
                last unless $k;
                $b .= $chunk;
            }
            $got{$name} = $b;
        }
    }
    cmp_ok( $max, '<=', 2, "never more than LAZYSITE_MAX_STARTS (2) sites starting at once (saw $max)" );
    cmp_ok( $max, '>=', 1, 'and the starts were seen (the sampling works)' );
    is( scalar( grep { ( $got{$_} // '' ) =~ /hello \Q$_\E/ } qw(s1 s2 s3 s4) ), 4, 'all four are answered: none was refused for waiting its turn' );
    is( scalar( grep { starts_of($_) == 1 } qw(s1 s2 s3 s4) ), 4, 'each started once' );
    close $_->[1] for @conn;
}

# ===================================================================== the budget
{
    my $t1 = time;
    my $h  = request('slow');
    my $r  = answer( $h, $BUDGET + 8 );
    my $dt = time - $t1;
    like( $r, qr/Status: 503/,    'a request held past the budget is answered 503' );
    like( $r, qr/Retry-After: 5/, 'with a Retry-After' );
    cmp_ok( $dt, '<', $BUDGET + 5, sprintf( 'at the budget (%.1f s), not left hanging', $dt ) );
}

# ===================================================================== idle stop, and activity
{
    # alpha, beta and the s-sites idle out. delta is kept alive by activity for a while.
    my $d = request('delta');
    like( answer( $d, $BUDGET + 5 ), qr/hello delta/, 'delta is started' );
    wait_state( 'delta', 'serving' );
    my $until = time + $IDLE + 4;
    while ( time < $until ) {    # what nginx would record for a request
        utime undef, undef, "$run/activity/delta.log";
        sleep 0.4;
    }
    is( state_of('delta'), 'serving', "a site with a request every few seconds stays up past the idle time ($IDLE s)" );

    my ($pool) = pids_of("$t/pool-alpha.pids");
    ok( wait_state( 'alpha', 'idle', 30 ), "alpha, with no request, goes idle" );
    ok( !alive($pool),                     'its pool process is gone' );
    ok( !alive( supervisor_pid('alpha') ), 'and with the daemon extension off, nothing of it is left running' );
    ok( -S "$run/alpha.sock", 'its socket is held again' );
    my $again = answer( request('alpha'), $BUDGET + 5 );
    like( $again, qr/hello alpha/, 'its next request starts it again and is answered' );
    is( starts_of('alpha'),   2, 'a second pool' );
    is( installs_of('alpha'), 1, 'but it was not installed again' );
    ok( wait_state( 'delta', 'idle', 30 ), 'delta idles once the requests stop' );
}

# ===================================================================== a scheduled job on an idle site
{
    my $z = request('zeta');
    like( answer( $z, $BUDGET + 5 ), qr/hello zeta/, 'zeta (daemon extension on) is started' );
    wait_state( 'zeta', 'serving' );
    ok( wait_for( 'its runtime', 10, sub { count_lines("$t/heartbeat-zeta") >= 1 } ), 'its runtime is running' );
    ok( wait_state( 'zeta', 'idle', 30 ), 'zeta goes idle' );
    my ($pool) = pids_of("$t/pool-zeta.pids");
    ok( !alive($pool), 'its pool is stopped' );
    my $n0 = count_lines("$t/heartbeat-zeta");
    ok( wait_for( 'a job after it went idle', 10, sub { count_lines("$t/heartbeat-zeta") >= $n0 + 2 } ),
        'a scheduled job on the idle site still runs (its runtime was kept)' );
    is( count_lines("$t/daemon-zeta.starts"), 1, 'the same runtime, not a restarted one' );
    my $back = answer( request('zeta'), $BUDGET + 5 );
    like( $back, qr/hello zeta/, 'a request to it starts its pool again' );
    is( count_lines("$t/daemon-zeta.starts"), 1, 'without restarting the runtime' );
}

# ===================================================================== always on
{
    my ( $rc2, $o2 ) = sites_cmd( 'always-on', 'epsilon', 'on' );
    is( $rc2, 0, 'always-on epsilon on' ) or diag $o2;
    ok( wait_state( 'epsilon', 'serving', 60 ), 'the always-on site is started with no request' );
    is( starts_of('epsilon'), 1, 'one pool' );
    sleep $IDLE + 5;
    is( state_of('epsilon'), 'serving', "and with no request for longer than the idle time ($IDLE s) it is still running" );
    is( starts_of('epsilon'), 1, 'never restarted' );
    my ( $rc3, $list ) = sites_cmd('always-on');
    like( $list, qr/^epsilon$/m, 'always-on lists it' );
    my ( undef, $st ) = sites_cmd('status');
    like( $st, qr/^epsilon\s+serving.*always on/m, 'and status says so' );
    my ( $rc4, $bad ) = sites_cmd( 'always-on', 'nosuch', 'on' );
    isnt( $rc4, 0, 'a site that is not listed cannot be made always on' );
}

# ===================================================================== a restart brings back an always-on site's pin, and the stop is clean
{
    my $e = $ENTRY;
    kill 'TERM', $e;
    my $gone = wait_for( 'the entrypoint to stop', 40, sub { waitpid( $e, POSIX::WNOHANG() ) == $e } );
    diag( 'still running:\n' . join '', grep { /\Q$run\E|\Q$t\E|entrypoint/ } `ps -eo pid,ppid,stat,args` ) unless $gone;
    diag( 'the log:\n' . ( slurp("$t/run.log") // '' ) ) unless $gone;
    ok( $gone, 'SIGTERM stops the container' );
    $ENTRY = undef if $gone;
    my @left = grep { alive($_) } map { pids_of($_) } glob("$t/pool-*.pids");
    is( scalar(@left), 0, 'and no pool is left' );
    my @daemon = grep { alive($_) } map { pids_of($_) } glob("$t/daemon-*.starts");
    is( scalar(@daemon), 0, 'or runtime' );
    my $ps = `ps -eo args`;
    unlike( $ps, qr/lazysite-waker --run-dir \Q$run\E/, 'or waker' );

    # A new container: the always-on site starts with it, the others do not.
    unlink "$t/pool-$_.pids" for @NAMES;
    start_container();
    ok( wait_state( 'epsilon', 'serving', 60 ), 'a new container starts the always-on site at once' );
    is( state_of('alpha'),  'idle', 'and leaves the others idle' );
    is( starts_of('alpha'), 0,      'with no pool' );
}

done_testing;
