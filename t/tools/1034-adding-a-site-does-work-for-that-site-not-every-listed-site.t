#!/usr/bin/perl
# SM1611: ADDING ONE SITE TO THE CONTAINER DOES WORK FOR THAT ONE SITE, NOT FOR EVERY
# SITE ALREADY LISTED.
#
# Adding a site signals the supervisor (SIGHUP), which reconciles the whole of
# sites.conf. With sites starting on demand every idle site was walked each time and its
# server block written again (a sed, a grep and a mv each), so an add cost more with every
# site listed (0.1 s a site in the 1000-site scale run of 20 December). The real
# entrypoint, waker and `lazysite-sites`, against a stub engine, as t/tools/810 runs them,
# with a small fixture of idle sites. The count is of calls, not of seconds:
#
#   - a `sed` stand-in first on PATH records each call that writes a server block (the
#     one place a block is made) and names the domains it wrote it for;
#   - after `lazysite-sites add`, no call names an existing site's domains, and each
#     existing site's block is byte-identical with the same inode and mtime, and its
#     status file is untouched;
#   - the new site's block is written, the site serves, and nginx was reloaded at most twice for the add (a constant, not a count per site);
#   - a changed line in sites.conf still rewrites that one site's block and no other;
#   - and every condition the skip rests on, when it fails (a deleted block, a missing guard,
#     a pinned site, a site waiting to wake, a lost install state, a removal and re-add, a
#     stale run/lines after a restart), takes the full path: the block is written again.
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

my $IDLE   = 600;    # seconds before an idle site stops: none does within this test
my $BUDGET = 10;     # seconds a first request may be held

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
spit( "$t/nginx", ContainerStubs::nginx_stub( reloads => "$t/nginx.reloads" ) );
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

# A sed that records each call writing a server block (it carries the server_name
# substitution), then runs the real sed.
my $REAL_SED = -x '/usr/bin/sed' ? '/usr/bin/sed' : '/bin/sed';
make_path("$t/bin");
spit( "$t/bin/sed", <<"STUB" );
#!/bin/bash
case "\$*" in *server_name*) printf '%s\\n' "\$*" >> '$t/vhost-writes.log' ;; esac
exec $REAL_SED "\$@"
STUB
chmod 0755, "$t/bin/sed";

my $sites = "$t/sites";
my $run   = "$t/run";
make_path($sites);
my @NAMES = qw(alpha beta delta epsilon zeta eta theta iota);
spit( "$sites/sites.conf", join( '', map { "$_ $_.example.test\n" } @NAMES ) );
for my $n (@NAMES) {    # installed already, as sites are when the container starts
    make_path("$sites/$n/html-lazysite");
    spit( "$sites/$n/html-lazysite/.install-state.json", qq({"version":"9.9.9"}) );
}

my %ENVS = (
    ContainerStubs::env( $t, "$pkg/lazysite-spawn" ),
    LAZYSITE_SITES => $sites, LAZYSITE_RUN_DIR => $run, LAZYSITE_NGINX_DIR => "$t/nginx.d",
    LAZYSITE_PERL  => $^X,    LAZYSITE_NGINX   => "$t/nginx", LAZYSITE_CURL => "$t/curl",
    LAZYSITE_ENGINE       => $eng, LAZYSITE_WAKER       => "$pkg/lazysite-waker",
    LAZYSITE_DAEMON_RETRY => 60,   LAZYSITE_BACKOFF     => 1, LAZYSITE_CRASH_LIMIT => 2,
    LAZYSITE_IDLE_SECONDS => $IDLE, LAZYSITE_MAX_STARTS => 2, LAZYSITE_WAKE_BUDGET => $BUDGET,
    LAZYSITE_POOL_WAIT => 20,
    PATH               => "$t/bin:$ENV{PATH}",
    LAZYSITE_ON_DEMAND => 1,
);

# ---- stopping everything, however the test ends ----
$SIG{ALRM} = sub { die "t/tools/1034: over its 400 s deadline\n" };
alarm 400;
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

sub writes_for {    # the recorded block writes that name DOMAIN
    my ($d) = @_;
    return scalar grep { /\Q$d\E/ } split /^/m, ( slurp("$t/vhost-writes.log") // '' );
}

sub block_state {    # bytes, inode and mtime (ns) of a site's block, and its status file's mtime
    my ($n) = @_;
    my $b = "$t/nginx.d/$n.conf";
    my @b = stat $b;
    my @s = stat "$run/status/$n";
    return join '|', ( slurp($b) // 'MISSING' ), $b[1] // '', $b[9] // '', $s[9] // '';
}

sub reloads { return scalar grep { /reload/ } split /^/m, ( slurp("$t/nginx.reloads") // '' ) }

# ===================================================================== start
start_container();
ok( wait_for( 'every site to be listed idle', 60, sub { !grep { state_of($_) ne 'idle' } @NAMES } ),
    'at container start every installed site is idle' );
ok( wait_for( 'the waker to hold the sockets', 10, sub { !grep { !-S "$run/$_.sock" } @NAMES } ),
    'and each socket is held' );
ok( wait_for( 'the first reconcile to settle', 10, sub { -e "$run/reconciled" } ), 'the first reconcile is done' );
sleep 1.5;    # more than the loop's half second: any reconcile due has run

# Nothing about the idle sites changes while the supervisor only loops.
my %before = map { $_ => block_state($_) } @NAMES;
my $writes0 = scalar grep {/server_name/} split /^/m, ( slurp("$t/vhost-writes.log") // "" );
cmp_ok( $writes0, '>=', scalar(@NAMES), 'the start wrote a block for each of the sites' );
unlink "$t/vhost-writes.log";
my $reloads0 = reloads();
sleep 1.1;    # so a block written again would carry a later mtime

# ===================================================================== the add
my ( $rc, $out ) = sites_cmd( 'add', 'newsite', 'newsite.example.test', 'www.newsite.example.test' );
is( $rc, 0, 'lazysite-sites add exits 0' ) or diag $out;
ok( wait_state( 'newsite', 'serving' ), 'the new site is serving' );
ok( wait_for( 'the supervisor to settle', 10, sub { !-e "$run/starting/newsite" } ), 'and its start is over' );
sleep 1.5;

like( slurp("$t/nginx.d/newsite.conf") // '', qr/server_name newsite\.example\.test www\.newsite\.example\.test;/, 'the new site has its block, with its alias' );
cmp_ok( writes_for('newsite.example.test'), '>=', 1, 'the new site had its block written' );
for my $n (@NAMES) {
    is( writes_for("$n.example.test"), 0, "no block was written again for the existing site $n" );
    is( block_state($n), $before{$n}, "and $n: its block (bytes, inode, mtime) and its status are unchanged" );
    is( state_of($n), 'idle', "and $n is still idle" );
}
my $dr = reloads() - $reloads0;
cmp_ok( $dr, '>=', 1, "nginx was reloaded for the add ($dr)" );
# One reconcile makes one reload, and the add makes one (the SIGHUP and the file change set the
# same flag). Two are possible, and no more: the loop may notice the appended line and begin a
# reconcile before the SIGHUP, which then arrives mid-reconcile and asks for a second.
cmp_ok( $dr, '<=', 2, 'by at most two reloads, none for each existing site' );

# ===================================================================== a changed line still takes effect
unlink "$t/vhost-writes.log";
my $conf = slurp("$sites/sites.conf");
$conf =~ s/^beta beta\.example\.test$/beta beta.example.test www.beta.example.test/m or die 'no beta line';
spit( "$sites/sites.conf", $conf );
ok( wait_for( 'beta block to carry its new alias', 20, sub { ( slurp("$t/nginx.d/beta.conf") // '' ) =~ /server_name beta\.example\.test www\.beta\.example\.test;/ } ),
    'a changed line rewrites that site block' );
sleep 1;
is( writes_for('beta.example.test'),  1, 'once' );
is( writes_for('alpha.example.test'), 0, 'and no other existing site block' );
is( block_state('alpha'), $before{alpha}, 'alpha is still byte-identical' );

# ===================================================================== what the skip must not hide
# Each of these leaves the supervisor with a site whose block, guard or start is not what
# the cache says; the block must be written again (the full path), whatever the cache holds.
sub touch_conf {    # a reconcile is asked for by the file's change, as the loop notices it
    # The change is given the SAME modification time (to the nanosecond) as the moment the
    # last reconcile began (run/reconciled): the worst a real change can do, since a file's
    # time is read from a clock that ticks no finer than a jiffy (a second on some file
    # systems) and the loop's only sight of the change is that time. The loop must see it
    # however the ticks fall; the test does not rely on the host being fast enough to put
    # a tick between them.
    sleep 0.1;
    # `touch -r` copies the time exactly; a float through Time::HiRes::utime is off in the
    # last digits and could land a hair on either side.
    system( 'touch', '-r', "$run/reconciled", "$sites/sites.conf" ) == 0 or die "touch -r: $?";
}

sub rewritten {     # the site's block was written again within 20 s
    my ($n) = @_;
    return wait_for( "$n block to be written again", 20, sub { writes_for("$n.example.test") >= 1 } );
}

for my $n (@NAMES) { ok( -e "$run/lines/$n", "run/lines/$n holds the line its block was made from" ) }

# A deleted block file.
unlink "$t/vhost-writes.log";
unlink "$t/nginx.d/alpha.conf";
touch_conf();
# The write is recorded by the sed stand-in BEFORE the real sed runs, and the block is put in
# place by a rename after that: so the file is waited for, not looked for the moment the
# record appears (on a slow host the look fell between the two).
ok( rewritten('alpha') && wait_for( 'alpha block to be in place', 20, sub { -f "$t/nginx.d/alpha.conf" } ),
    'a deleted block file is written again' );

# A missing guard.
unlink "$t/vhost-writes.log";
unlink "$run/guard/beta";
touch_conf();
ok( rewritten('beta') && wait_for( 'the guard', 10, sub { -e "$run/guard/beta" } ), 'a missing guard is made again, with the block written again' );

# A pinned site (always on).
unlink "$t/vhost-writes.log";
{
    my ( $prc, $pout ) = sites_cmd( 'always-on', 'delta', 'on' );
    is( $prc, 0, 'always-on delta on exits 0' ) or diag $pout;
}
ok( rewritten('delta') && wait_state( 'delta', 'serving' ), 'a pinned site is written again, and started' );

# A site waiting to wake. A start is already under way for it (starting/epsilon), so the
# supervisor's scan leaves the wake file where it is, and only the reconcile looks at it: no
# race between the two, and the start itself is not what this asks about.
unlink "$t/vhost-writes.log";
spit( "$run/starting/epsilon", '' );
spit( "$run/wake/epsilon",     '' );
touch_conf();
ok( rewritten('epsilon'), 'a site waiting to wake is written again' );

# An install state that has disappeared.
unlink "$t/vhost-writes.log";
unlink "$sites/zeta/html-lazysite/.install-state.json";
touch_conf();
ok( rewritten('zeta') && wait_for( 'zeta installed again', 20, sub { -f "$sites/zeta/html-lazysite/.install-state.json" } ),
    'a site whose install state is gone is written again, and installed again' );

# A removal and a re-add of the same line.
{
    my ( $rrc, $rout ) = sites_cmd( 'remove', 'eta' );
    is( $rrc, 0, 'remove eta exits 0' ) or diag $rout;
    ok( wait_for( 'eta cache gone', 10, sub { !-e "$run/lines/eta" && !-e "$t/nginx.d/eta.conf" } ), 'a removed site loses its block and its cache line' );
    unlink "$t/vhost-writes.log";
    my ( $arc, $aout ) = sites_cmd( 'add', 'eta', 'eta.example.test' );
    is( $arc, 0, 're-adding the same line exits 0' ) or diag $aout;
    ok( rewritten('eta') && -e "$run/lines/eta", 'the re-added site has its block written, and its cache line made again' );
}

# A stale run/lines from a previous run: the first reconcile after a supervisor restart
# writes every block again (the status files are gone, so no site is idle yet).
{
    my @listed = ( @NAMES, 'newsite' );
    my @cached = grep { -e "$run/lines/$_" } @listed;
    is( scalar(@cached), scalar(@listed), 'every listed site has a cache line before the restart' );
    my $e = $ENTRY;
    kill 'TERM', $e;
    my $gone = wait_for( 'the entrypoint to stop', 40, sub { waitpid( $e, POSIX::WNOHANG() ) == $e } );
    ok( $gone, 'SIGTERM stops the container' );
    $ENTRY = undef if $gone;
    unlink "$t/vhost-writes.log";
    start_container();
    ok( wait_for( 'every block written again', 60, sub { !grep { writes_for("$_.example.test") < 1 } @listed } ),
        'the first reconcile after a restart writes every block again, though run/lines is still there' );
}

done_testing;
