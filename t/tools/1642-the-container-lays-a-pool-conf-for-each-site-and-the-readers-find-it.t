#!/usr/bin/perl
# SM1629: THE CONTAINER LAYS A POOL CONF FOR EACH SITE.
#
# A warm-fork parent of an extension endpoint starts only where the site has a pool conf
# (Lazysite::Paths::pool_conf_for, ruling SM1226), and the container started each pool with
# environment only. Now the entrypoint lays NAME.conf in $SITES/.pools/NAME (a directory of the
# site's group, 0750; the conf 0640) before it starts the site's runtime and pool, from the same
# values the pool's environment is made of, and gives every process started for the site
# LAZYSITE_POOLS_DIR naming that directory and no other.
#
# The real entrypoint and `lazysite-sites`, against a stub engine (as t/tools/1034 runs them).
# The pool and runtime stand-ins record the environment they were spawned with and whether the
# conf already existed when they ran. Two containers run: sites started at once (A), and sites
# started on demand (B).
#
#   A: the conf holds CONTAINER=1, DOCROOT, FRONT_DOOR=1, CGIBIN, SOCKET and WORKERS equal to
#      the pool's; the modes and groups; the conf is there before the runtime and before the pool;
#      each process names its own site's directory; the readers find it; `lazysite-sites check`
#      shows none of the Hestia-host pool lines, still FAILs a bad LAZYSITE_RELAY_NICE and still
#      WARNs LAZYSITE_CPU_QUOTA; an operator's LAZYSITE_POOLS_DIR is left alone and unread; a
#      removed site's conf goes, and a stale one at start.
#   B: a woken site has its conf, idle and wake keep it, the --wanted probe is given the site's
#      directory, `lazysite-sites restart` lays it, and a removed idle site's conf goes.
#
# Every wait is bounded, the test has a deadline, and END stops everything it started.
use strict;
use warnings;
use Test::More;
use File::Copy       qw(copy);
use File::Path       qw(make_path);
use IO::Socket::UNIX ();
use POSIX            ();
use Time::HiRes      qw(time sleep);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper      qw(repo_root site_tempdir);
use PreRenameSite   qw(slurp spit);
use ContainerStubs  ();
use Lazysite::Paths ();

my $root = repo_root();
my $pkg  = "$root/installers/docker";
my $t    = site_tempdir() =~ s{/site/public_html\z}{}r;

delete @ENV{qw(LAZYSITE_POOLS_DIR LAZYSITE_CHECK_POOLS PERL5LIB LAZYSITE_CONTAINER_POOLS)};

# ---- the stub engine: a marked shared engine, as the image lays it ----
my $eng = "$t/engine";
make_path( "$eng/tools", "$eng/installers/nginx" );
spit( "$eng/installers/nginx/vhost-one-rule-pool.conf.example", slurp("$root/installers/nginx/vhost-one-rule-pool.conf.example") );
spit( "$eng/VERSION",               "9.9.9\n" );
spit( "$eng/release-manifest.json", qq({"version":"9.9.9"}) );
spit( "$eng/SHARED-ENGINE",         "this engine is shared and read-only (SM1361)\n" );
spit( "$eng/lazysite-processor.pl", "#!/usr/bin/perl\n" );
symlink( "$root/lib", "$eng/lib" ) or die "symlink lib: $!";
copy( "$root/tools/lazysite-check.pl", "$eng/tools/lazysite-check.pl" ) or die "copy: $!";
copy( "$root/tools/pool-limits.defaults", "$eng/tools/pool-limits.defaults" ) or die "copy: $!";
spit( "$eng/install.pl", <<"STUB" );
use strict; use warnings;
my (\$d) = grep { \$ARGV[\$_] eq '--docroot' } 0 .. \$#ARGV;
my \$docroot = \$ARGV[ \$d + 1 ];
open my \$s, '>', "\$docroot-lazysite/.install-state.json" or die; print {\$s} qq({"version":"9.9.9"}); close \$s;
STUB

# A pool: records the environment it was started with and whether its conf existed, then listens.
spit( "$eng/tools/lazysite-pool.pl", <<"STUB" );
use strict; use warnings; use IO::Socket::UNIX ();
\$SIG{TERM} = sub { exit 0 }; \$SIG{PIPE} = 'IGNORE';
my %a = \@ARGV; my \$i = \$a{'--instance'};
my \$pd = \$ENV{LAZYSITE_POOLS_DIR} // '';
open my \$o, '>', "$t/pool-env-\$i" or die; print {\$o} map { "\$_=\$ENV{\$_}\\n" } grep { defined \$ENV{\$_} } qw(DOCROOT FRONT_DOOR CGIBIN WORKERS LAZYSITE_POOLS_DIR LAZYSITE_CHECK_POOLS);
print {\$o} "RUNDIR=\$a{'--run-dir'}\\nEXISTED=", ( -f "\$pd/\$i.conf" ? 1 : 0 ), "\\n"; close \$o;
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

# A runtime: one line a start (or --wanted probe): the pools directory it was given and whether the
# conf existed. --wanted says yes for a site with $t/daemon-on-NAME; run, it stays up for such a site.
spit( "$eng/tools/lazysited.pl", <<"STUB" );
use strict; use warnings;
my %a = \@ARGV; my (\$name) = \$a{'--docroot'} =~ m{/([^/]+)/html\\z};
my \$pd = \$ENV{LAZYSITE_POOLS_DIR} // '';
my \$w = grep { \$_ eq '--wanted' } \@ARGV;
my \$on = -e "$t/daemon-on-\$name";
open my \$o, '>>', "$t/daemon-env-\$name" or die;
print {\$o} "wanted=\$w pools=\$pd check=", \$ENV{LAZYSITE_CHECK_POOLS} // '', " existed=", ( -f "\$pd/\$name.conf" ? 1 : 0 ), "\\n"; close \$o;
exit( \$on ? 0 : 1 ) if \$w;
exit 0 unless \$on;
\$SIG{TERM} = sub { exit 0 };
while (1) { sleep 1 }
STUB
spit( "$t/nginx", ContainerStubs::nginx_stub( reloads => "$t/nginx.reloads" ) );
chmod 0755, "$t/nginx";
spit( "$t/curl", <<"STUB" );
#!$^X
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
chmod 0755, "$t/curl";

my $sites = "$t/sites";
my $run   = "$t/run";
my $pools = "$sites/.pools";
make_path($sites);
my @NAMES = qw(alpha beta gamma);
spit( "$sites/sites.conf", join( '', map { "$_ $_.example.test\n" } qw(alpha beta) ) );
for my $n (@NAMES) {    # installed already, as sites are when the container starts
    make_path( "$sites/$n/html/lazysite", "$sites/$n/html-lazysite" );
    spit( "$sites/$n/html/lazysite/lazysite.conf",       "site_name: T\n" );
    spit( "$sites/$n/html-lazysite/.install-state.json", qq({"version":"9.9.9"}) );
}

# What the container laid in an earlier run, for a site no longer listed; and what it did not lay.
make_path( "$pools/gone", "$pools/not_a_site" );
spit( "$pools/gone/gone.conf",       "DOCROOT=$sites/gone/html\n" );
spit( "$pools/gone/.gone.conf.1234", "partial\n" );
spit( "$pools/not_a_site/keep.conf", "operator's\n" );

# An operator's own LAZYSITE_POOLS_DIR: a conf for alpha's docroot, in a directory of mode 0700.
my $oper = "$t/operator";
make_path($oper);
spit( "$oper/x.conf", "DOCROOT=$sites/alpha/html\nFRONT_DOOR=1\nRELAY_NICE=99\n" );
chmod 0700, $oper;
my $oper_x = slurp("$oper/x.conf");

my $GROUP = scalar( getgrgid( ( split ' ', $( )[0] ) );
my %ENVS  = (
    ContainerStubs::env( $t, "$pkg/lazysite-spawn" ),
    LAZYSITE_SITES => $sites, LAZYSITE_RUN_DIR => $run, LAZYSITE_NGINX_DIR => "$t/nginx.d",
    LAZYSITE_PERL  => $^X,    LAZYSITE_NGINX   => "$t/nginx", LAZYSITE_CURL => "$t/curl",
    LAZYSITE_ENGINE       => $eng, LAZYSITE_WAKER      => "$pkg/lazysite-waker",
    LAZYSITE_DAEMON_RETRY => 60, LAZYSITE_BACKOFF      => 1,   LAZYSITE_CRASH_LIMIT => 2,
    LAZYSITE_POOL_WAIT    => 20, LAZYSITE_IDLE_SECONDS => 600, LAZYSITE_MAX_STARTS  => 2,
    LAZYSITE_WAKE_BUDGET  => 10,
    LAZYSITE_POOLS_DIR    => $oper,
);

$SIG{ALRM} = sub { die "t/tools/1642: over its 300 s deadline\n" };
alarm 300;
my $ENTRY;
END {
    local $?;
    ContainerStubs::group_sweep($ENTRY) if $ENTRY;
}

sub start_container {
    my ($on_demand) = @_;
    unlink "$t/run.log";
    local $ENVS{LAZYSITE_ON_DEMAND} = $on_demand;
    return $ENTRY = ContainerStubs::group_start(
        sub {
            delete $ENV{PERL5LIB};
            @ENV{ keys %ENVS } = values %ENVS;
            open STDOUT, '>',  "$t/run.log" or die "stdout: $!";
            open STDERR, '>&', \*STDOUT     or die "stderr: $!";
        },
        'bash', "$pkg/entrypoint.sh", 'run'
    );
}

sub stop_container {
    my $e = $ENTRY;
    kill 'TERM', $e;
    my $gone = wait_for( 'the entrypoint to stop', 40, sub { waitpid( $e, POSIX::WNOHANG() ) == $e } );
    $ENTRY = undef if $gone;
    return $gone;
}

sub sites_cmd {
    my ( $extra, @args ) = @_;
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    local @ENV{ keys %ENVS }   = values %ENVS;
    local @ENV{ keys %$extra } = values %$extra;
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
    return 0;
}

sub wait_state { my ( $n, $want, $secs ) = @_; return wait_for( "$n to be $want (is '" . state_of($n) . "')", $secs // 40, sub { state_of($n) eq $want } ) }

sub kv {    # a recorded environment, as a hash
    my ($file) = @_;
    return map { chomp; /\A([^=]+)=(.*)\z/ ? ( $1 => $2 ) : () } split /^/m, ( slurp($file) // '' );
}

sub mode_of { return sprintf '%04o', ( stat $_[0] )[2] & 07777 }

sub group_of { return scalar getgrgid( ( stat $_[0] )[5] ) }

sub runtime_lines { my ($n) = @_; return map { s/\n\z//r } grep { /\S/ } split /^/m, ( slurp("$t/daemon-env-$n") // '' ) }

sub wake {    # a request to the held socket, as nginx makes one
    my ($n) = @_;
    my $c = IO::Socket::UNIX->new( Peer => "$run/$n.sock", Timeout => 5 ) or return 0;
    print {$c} pack( 'CCnnCC', 1, 1, 1, 8, 0, 0 ), pack( 'nCx5', 1, 0 ), pack( 'CCnnCC', 1, 4, 1, 0, 0, 0 ), pack( 'CCnnCC', 1, 5, 1, 0, 0, 0 );
    return $c;
}

# ===================================================================== A: sites start at once
start_container(0);
ok( wait_for( 'both sites to serve', 60, sub { !grep { state_of($_) ne 'serving' } qw(alpha beta) } ), 'A: both sites are serving' );

is( mode_of($pools), '0711', 'the pools directory is 0711: nobody lists the sites' );
for my $n (qw(alpha beta)) {
    my $d = "$pools/$n";
    is( mode_of($d),  '0750', "$n: its directory is 0750" );
    is( group_of($d), $GROUP, "$n: its directory is the site's group's" );
    ok( -f "$d/$n.conf", "$n: its pool conf is laid" );
    is( mode_of("$d/$n.conf"),    '0640', "$n: the conf is mode 0640" );
    is( group_of("$d/$n.conf"),   $GROUP, "$n: and the site's group's" );
    is( ( stat "$d/$n.conf" )[4], $<, "$n: and its owner is the container's (root's)" );
    is( join( ' ', sort glob("$d/.*.conf.*") ), '', "$n: no temp file is left" );

    my %env  = kv("$t/pool-env-$n");
    my %conf = kv("$d/$n.conf");
    is( $conf{CONTAINER},  '1',           "$n: CONTAINER=1 says it is the container's" );
    is( $conf{DOCROOT},    $env{DOCROOT}, "$n: DOCROOT= is the pool's DOCROOT" );
    is( $conf{DOCROOT},    "$sites/$n/html", "$n: and is the site's docroot" );
    is( $conf{FRONT_DOOR}, $env{FRONT_DOOR}, "$n: FRONT_DOOR= is the pool's FRONT_DOOR" );
    is( $conf{FRONT_DOOR}, '1',              "$n: and is 1" );
    is( $conf{CGIBIN},     $env{CGIBIN},     "$n: CGIBIN= is the pool's CGIBIN" );
    is( $conf{CGIBIN},     $eng,             "$n: and is the engine" );
    is( $conf{WORKERS},    $env{WORKERS},    "$n: WORKERS= is the pool's WORKERS" );
    is( $conf{SOCKET}, "$run/$n.sock", "$n: SOCKET= is the socket the serving site has" );
    ok( -S $conf{SOCKET}, "$n: and the socket is there" );

    is( $env{EXISTED},            1, "$n: the conf existed before the pool started" );
    is( $env{LAZYSITE_POOLS_DIR}, $d, "$n: the pool was spawned with its own site's directory" );
    is( $env{LAZYSITE_CHECK_POOLS}, $d, "$n: and LAZYSITE_CHECK_POOLS the same" );
    ok( wait_for( "$n runtime to record", 20, sub { -s "$t/daemon-env-$n" } ), "$n: the runtime was started" );
    my ($first) = runtime_lines($n);
    like( $first, qr/\Awanted=0 pools=\Q$d\E check=\Q$d\E existed=1\z/, "$n: the runtime was given its own site's directory, and the conf existed before it started" );
}
is( join( ',', map { s/^.*pools=(\S+).*$/$1/r } runtime_lines('alpha') ), "$pools/alpha", 'alpha\'s processes name alpha\'s directory only' );
ok( !-e "$pools/gone", 'what the container laid for a site no longer listed is removed at start' );
ok( -f "$pools/not_a_site/keep.conf", 'a directory whose name is not a site name is not the container\'s and is left' );

# An operator's LAZYSITE_POOLS_DIR is neither read nor changed.
is( slurp("$oper/x.conf"), $oper_x, 'an operator\'s LAZYSITE_POOLS_DIR is left untouched' );
is( mode_of($oper),        '0700', 'and its directory is not chmoded' );
{ my %pe = kv("$t/pool-env-alpha");
    isnt( $pe{LAZYSITE_POOLS_DIR}, $oper, 'and no site process was given it' ); }

# ---- the readers
{
    local $ENV{LAZYSITE_POOLS_DIR} = "$pools/alpha";
    is( Lazysite::Paths::pool_conf_for("$sites/alpha/html"), "$pools/alpha/alpha.conf", 'pool_conf_for finds alpha\'s conf for alpha\'s docroot' );
    is( Lazysite::Paths::pool_conf_for("$sites/beta/html"), undef, 'and none for beta\'s: the directory holds only alpha\'s conf' );
    is( Lazysite::Paths::pool_front_door_for("$sites/alpha/html"), 1, 'pool_front_door_for is 1 for alpha' );
    is( Lazysite::Paths::pool_front_door_for("$sites/beta/html"), 0, 'and 0 for beta' );
}

# ---- the check, as the container runs it: none of the Hestia-host lines
{
    my ( $rc, $out ) = sites_cmd( {}, 'check', 'alpha' );
    like( $out, qr/\[\s*ok\s*\] pool engine: the shared engine \(\Q$eng\E\)/, 'the check says the pool runs the shared engine' ) or diag $out;
    unlike( $out, qr/pool engine: the site's own engine is missing/, 'and does not refuse the site for want of its own engine' );
    like( $out, qr/pool: yes, 2 workers \(alpha\.conf\)/, 'the pool status line reads the conf and the pool\'s socket' ) or diag $out;
    unlike( $out, qr/systemctl|is not there|no such user|x\.conf/, 'no systemctl advice, no missing-socket WARN, no USER= WARN, and the operator\'s conf is not read' ) or diag $out;
    like( $out, qr/pool limits: RELAY_NICE=\S+ \(default\)/, 'the limits line takes the container branch' ) or diag $out;
    unlike( $out, qr/drop-in/, 'and compares no drop-in' );

    ( undef, $out ) = sites_cmd( { LAZYSITE_RELAY_NICE => '99' }, 'check', 'alpha' );
    like( $out, qr/\[ FAIL \] pool limits: .*RELAY_NICE/, 'a bad LAZYSITE_RELAY_NICE is still a FAIL' ) or diag $out;
    ( undef, $out ) = sites_cmd( { LAZYSITE_CPU_QUOTA => '50%' }, 'check', 'alpha' );
    like( $out, qr/\[ warn \] pool limits: CPUQuota=50%/, 'LAZYSITE_CPU_QUOTA set is still a WARN: ignored, no systemd' ) or diag $out;
}

# ---- a removed site
{
    my ( $rc, $out ) = sites_cmd( {}, 'remove', 'beta' );
    is( $rc, 0, 'lazysite-sites remove beta exits 0' ) or diag $out;
    ok( wait_for( 'beta conf to go', 20, sub { !-e "$pools/beta" } ), 'a removed site\'s pool conf and directory are removed with it' );
    ok( -f "$pools/alpha/alpha.conf", 'and the other site\'s conf stays' );
}

# ---- a stale conf at the next start
ok( stop_container(), 'A: SIGTERM stops the container' );
make_path("$pools/beta");
spit( "$pools/beta/beta.conf", "DOCROOT=$sites/beta/html\nFRONT_DOOR=1\n" ); # beta is no longer listed
unlink "$run/status/alpha";    # the old run's word is not this run's
unlink "$t/daemon-env-alpha";

# ===================================================================== B: sites start on demand
spit( "$sites/sites.conf",  join( '', map { "$_ $_.example.test\n" } qw(alpha gamma) ) );
spit( "$t/daemon-on-gamma", '' );
start_container(1);
ok( wait_state( 'alpha', 'idle' ) && wait_state( 'gamma', 'idle' ), 'B: both sites are idle at start' );
ok( !-e "$pools/beta", 'a stale conf for a site no longer listed is removed at start' );
ok( !-e "$pools/alpha" && !-e "$pools/gamma", 'and a site that has not started has no conf yet' );

# a woken site has its conf
ok( wait_for( 'the waker to hold the sockets', 10, sub { -S "$run/alpha.sock" && -S "$run/gamma.sock" } ), 'the waker holds the sockets' );
ok( wake('alpha'),                    'a request is sent to alpha\'s held socket' );
ok( wait_state( 'alpha', 'serving' ), 'alpha is woken and serves' );
ok( -f "$pools/alpha/alpha.conf",     'a woken site has its conf' );
{
    my %env = kv("$t/pool-env-alpha");
    is( $env{EXISTED},            1, 'the conf existed before the woken pool started' );
    is( $env{LAZYSITE_POOLS_DIR}, "$pools/alpha", 'and the pool was given alpha\'s directory' );
    my %ac = kv("$pools/alpha/alpha.conf");
    is( $env{DOCROOT}, $ac{DOCROOT}, 'and the conf names the docroot the pool has' );
    is( $ac{SOCKET}, "$run/alpha.sock", 'SOCKET= names the socket the woken site serves on (not the one it binds first)' );
    isnt( $env{RUNDIR}, $run, 'the woken pool was given another directory to bind in' );
    my ($l) = runtime_lines('alpha');
    like( $l, qr/\Awanted=0 pools=\Q$pools\E\/alpha check=\Q$pools\E\/alpha existed=1\z/, 'the runtime of the woken site had the conf before it started' );
}

# a site with the runtime on: wake, idle (the --wanted probe), and the conf is kept
ok( wake('gamma'),                    'a request is sent to gamma\'s held socket' );
ok( wait_state( 'gamma', 'serving' ), 'gamma is woken and serves' );
my $gpid = ( split ' ', slurp("$run/sites/gamma.pid") // '' )[0];
ok( $gpid && kill( 'USR1', $gpid ), 'gamma is told it is idle' );
ok( wait_state( 'gamma', 'idle' ), 'gamma is idle, its runtime kept (the daemon extension is on)' );
ok( -f "$pools/gamma/gamma.conf", 'idle keeps the conf' );
{
    my @probe = grep { /\Awanted=1/ } runtime_lines('gamma');
    ok( scalar(@probe), 'the --wanted probe ran' );
    like( $probe[-1] // '', qr/\Awanted=1 pools=\Q$pools\E\/gamma check=\Q$pools\E\/gamma existed=1\z/, 'and was given gamma\'s directory, with the conf there' );
}

# restart lays it again
unlink "$pools/gamma/gamma.conf";
{
    my ( $rc, $out ) = sites_cmd( {}, 'restart', 'gamma' );
    is( $rc, 0, 'lazysite-sites restart gamma exits 0' ) or diag $out;
    ok( wait_for( 'gamma conf to be laid again', 30, sub { -f "$pools/gamma/gamma.conf" } ), 'lazysite-sites restart lays the conf' );
    ok( wait_state( 'gamma', 'serving' ), 'and gamma serves again' );
}

# an idle site that has no supervisor left: its removal goes through the status-file loop
{
    my $apid = ( split ' ', slurp("$run/sites/alpha.pid") // '' )[0];
    ok( $apid && kill( 'USR1', $apid ), 'alpha is told it is idle' );
    ok( wait_state( 'alpha', 'idle' ),  'alpha is idle' );
    ok( -f "$pools/alpha/alpha.conf",   'idle keeps alpha\'s conf' );
    my ( $rc, $out ) = sites_cmd( {}, 'remove', 'alpha' );
    is( $rc, 0, 'lazysite-sites remove alpha exits 0' ) or diag $out;
    ok( wait_for( 'alpha conf to go', 20, sub { !-e "$pools/alpha" } ), 'a removed idle site\'s conf and directory are gone' );
    ok( -f "$pools/gamma/gamma.conf", 'and gamma\'s stays' );
}
stop_container();

done_testing;
