#!/usr/bin/perl
# SM1361 R1 (n959; rulings 359-362): THE CONTAINER RUNS EVERY SITE THROUGH THE SPAWNER.
#
# installers/docker/lazysite-spawn is the one small root program. The supervisor (entrypoint.sh)
# starts a site's pool and runtime as root, through it, so they bind and drop to the site's
# uid; the site's own code (install.pl and the rest) runs as the site's uid, through it; nginx
# and the waker run as the web server's user, through it. No site code runs as root, and no
# pool or runtime starts for a name that has no uid.
#
# The drop (setpriv) and the chown are what a test cannot do, so both are stood in for by
# stubs that RECORD the call (t/lib/ContainerStubs.pm) and then run the command as the
# test's own user; what is tested is every call the container makes and every argument.
#
#   A. the spawner's verbs, one at a time, with what each hands setpriv;
#   B. the real entrypoint against a stub engine: two sites, each its own uid, started
#      through the spawner, nginx as the web server's user;
#   C. the waker is started the same way.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use POSIX      ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper     qw(repo_root site_tempdir);
use PreRenameSite  qw(slurp spit);
use ContainerStubs ();

my $root  = repo_root();
my $pkg   = "$root/installers/docker";
my $spawn = "$pkg/lazysite-spawn";
my $t     = site_tempdir() =~ s{/site/public_html\z}{}r;

my %STUB = ( ContainerStubs::env( $t, $spawn ), LAZYSITE_SERVING_GROUP => q() );
my $log  = $STUB{LAZYSITE_STUB_LOG};

sub calls { return ContainerStubs::calls($t) }

# ---- A. the verbs ---------------------------------------------------------------------
my $sites = "$t/sites";
make_path($sites);

sub spawn {
    my (@args) = @_;
    local %ENV = ( %ENV, %STUB, LAZYSITE_SITES => $sites );
    delete $ENV{PERL5LIB};
    my $cmd = join ' ', map { quotemeta } $^X, $spawn, @args;
    my $out = `$cmd 2>&1`;
    return ( $? >> 8, $out );
}

subtest 'run: a program as the site\'s uid, its gid, and no other group' => sub {
    spawn( 'uid', 'alpha' );
    unlink $log;
    my ( $rc, $out ) = spawn( 'run', 'alpha', '--', 'sh', '-c', 'echo home=$HOME' );
    is( $rc, 0,                      'runs' ) or diag $out;
    is( $out, "home=$sites/alpha\n", 'with the site\'s folder as HOME (no passwd entry to name one)' );
    is_deeply(
        [ calls() ],
        ['setpriv --reuid 20000 --regid 20000 --groups 20000 --inh-caps -all -- sh -c echo home=$HOME'],
        'as uid 20000, gid 20000, that group only, and no inheritable capability'
    );
};

subtest 'run, pool and daemon refuse what they cannot name' => sub {
    unlink $log;
    for my $v (qw(run pool daemon)) {
        my ( $rc, $out ) = spawn( $v, 'ghost', '--', 'true' );
        isnt( $rc, 0, "$v: a name with no uid is refused" );
        like( $out, qr/ghost has no uid/, "$v: and says so" );
        ( $rc, $out ) = spawn( $v, '../alpha', '--', 'true' );
        isnt( $rc, 0, "$v: a name that is not a site name is refused" );
        ( $rc, $out ) = spawn( $v, 'alpha', 'true' );
        isnt( $rc, 0, "$v: a command without -- is refused" );
        ( $rc, $out ) = spawn( $v, 'alpha', '--' );
        isnt( $rc, 0, "$v: no command is refused" );
    }
    is_deeply( [ calls() ], [], 'and nothing was run' );
    my ( $rc, $out ) = spawn('uid-of');
    isnt( $rc, 0, 'an unknown verb is refused' );
    ok( !-e "$sites/ghost", 'a refused name leaves no folder' );
};

subtest 'pool: root, with the identity the pool drops to' => sub {
    unlink $log;
    local $ENV{USER} = 'root';    # whatever the caller held is not what the pool gets
    my ( $rc, $out ) = spawn( 'pool', 'alpha', '--', 'sh', '-c', 'echo "$USER $GROUP $KEEP_SOCKET_GROUP"' );
    is( $out, "20000:20000 19000 0\n", 'USER is uid:gid, GROUP the web server\'s, and the socket group is not kept' );
    is_deeply( [ calls() ], [], 'started as itself - root in the container - with no drop here: the pool binds, then drops' );
};

subtest 'daemon: root, told the identity it drops to' => sub {
    unlink $log;
    my ( $rc, $out ) = spawn( 'daemon', 'alpha', '--', 'echo', '--docroot', 'D' );
    is( $out, "--docroot D --user 20000:20000\n", '--user uid:gid is the last argument' );
    is_deeply( [ calls() ], [], 'started as itself, and drops itself' );
};

subtest 'front: the web server\'s user, a group-writable umask' => sub {
    unlink $log;
    my ( $rc, $out ) = spawn( 'front', '--', 'sh', '-c', 'umask' );
    is( $out, "0007\n", 'files it makes are the group\'s and the world\'s none' );
    is_deeply( [ calls() ], ['setpriv --reuid 19000 --regid 19000 --groups 19000 --inh-caps -all -- sh -c umask'],
        'as uid 19000, gid 19000, that group only' );
    ( $rc, $out ) = spawn('front');
    isnt( $rc, 0, 'a front with no command is refused' );
};

# ---- B. the entrypoint ------------------------------------------------------------------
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
open my \$l, '>>', '$t/install.args'; print {\$l} "\$name: \@ARGV\\n"; close \$l;
open my \$s, '>', "\$docroot-lazysite/.install-state.json" or die "state: \$!"; print {\$s} qq({"version":"9.9.9"}); close \$s;
STUB
spit( "$eng/tools/lazysite-pool.pl", <<"STUB" );
use strict; use warnings; use IO::Socket::UNIX ();
\$SIG{TERM} = sub { exit 0 };
my %a = \@ARGV; my \$i = \$a{'--instance'};
open my \$o, '>', "$t/pool-\$i.out" or die;
print {\$o} join( ' ', map { "\$_=" . ( \$ENV{\$_} // '' ) } qw(USER GROUP KEEP_SOCKET_GROUP DOCROOT FRONT_DOOR) ), "\\n";
close \$o;
my \$sock = "\$a{'--run-dir'}/\$i.sock"; unlink \$sock;
my \$l = IO::Socket::UNIX->new( Local => \$sock, Listen => 5 ) or die "listen \$sock: \$!";
while (1) { my \$c = \$l->accept or next; close \$c }
STUB
spit( "$eng/tools/lazysited.pl", <<"STUB" );
use strict; use warnings;
my %a = \@ARGV; my (\$name) = \$a{'--docroot'} =~ m{/([^/]+)/html\\z};
open my \$o, '>>', "$t/daemon-\$name.args"; print {\$o} "\@ARGV\\n"; close \$o;
exit 1 if grep { \$_ eq '--wanted' } \@ARGV;
\$SIG{TERM} = sub { exit 0 };
sleep 1 while 1;
STUB
spit( "$t/nginx", "#!/bin/bash\n[ \"\${1:-}\" = -t ] && exit 0\ntrap 'exit 0' TERM\ntrap '' HUP\nwhile :; do sleep 0.2; done\n" );
spit( "$t/curl", "#!/bin/bash\nprintf 200\n" );
spit( "$t/waker", "use strict; use warnings; \$SIG{TERM} = sub { exit 0 }; sleep 1 while 1;\n" );
chmod 0755, "$t/nginx", "$t/curl";

my $run  = "$t/run";
my %ENVS = (
    %STUB,
    LAZYSITE_SITES => $sites, LAZYSITE_RUN_DIR => $run, LAZYSITE_NGINX_DIR => "$t/nginx.d", LAZYSITE_ENGINE => $eng,
    LAZYSITE_PERL => $^X, LAZYSITE_NGINX => "$t/nginx", LAZYSITE_CURL => "$t/curl", LAZYSITE_WAKER => "$t/waker",
    LAZYSITE_DAEMON_RETRY => 60, LAZYSITE_BACKOFF => 1, LAZYSITE_POOL_WAIT => 20,
);

my $ENTRY;
$SIG{ALRM} = sub { die "t/tools/861: over its 300 s deadline\n" };
alarm 300;
# n966: the container is its own process group, and whatever the test leaves is swept by it
# (TERM, a bounded wait, KILL), here and in END: a supervisor that ended and left a pool or a
# runtime behind used to leave it running for ever.
my $LEAKED = 0;
END {
    local $?;
    ContainerStubs::group_sweep($ENTRY) if $ENTRY;
}

sub start_container {
    my (%extra) = @_;
    unlink "$t/run.log";
    return $ENTRY = ContainerStubs::group_start(
        sub {
            delete $ENV{PERL5LIB};
            @ENV{ keys %ENVS }  = values %ENVS;
            @ENV{ keys %extra } = values %extra;
            open STDOUT, '>',  "$t/run.log";
            open STDERR, '>&', \*STDOUT;
        },
        'bash', "$pkg/entrypoint.sh", 'run'
    );
}

# The supervisor's exit status; $LEAKED is how many of its processes outlived it.
sub stop_container {
    my ( $exit, $leaked ) = ContainerStubs::group_stop( $ENTRY, 30 );
    $LEAKED = $leaked;
    ContainerStubs::group_sweep($ENTRY);
    undef $ENTRY;
    return $exit;
}

sub state_of { my ($n) = @_; return ( split /\t/, slurp("$run/status/$n") // '' )[0] // '' }

sub wait_for {
    my ( $what, $code ) = @_;
    for ( 1 .. 600 ) { return 1 if $code->(); select undef, undef, undef, 0.1 }
    diag "timed out waiting for $what; the log:\n" . ( slurp("$t/run.log") // '' );
    return 0;
}

subtest 'two sites: two uids, each started through the spawner' => sub {
    my $s2 = "$t/sites2";
    make_path($s2);
    spit( "$s2/sites.conf", "alpha alpha.example.test\nbeta beta.example.test\n" );
    unlink $log, "$t/install.args";
    local $ENVS{LAZYSITE_SITES}     = $s2;
    local $ENVS{LAZYSITE_ON_DEMAND} = 0;
    start_container();
    ok( wait_for( 'both sites to serve', sub { state_of('alpha') eq 'serving' && state_of('beta') eq 'serving' } ), 'both serve' );
    is( slurp("$s2/uids.conf"), "alpha 20000\nbeta 20001\n", 'each has its own uid, recorded' );

    like( slurp("$t/pool-alpha.out"), qr{\AUSER=20000:20000 GROUP=19000 KEEP_SOCKET_GROUP=0 DOCROOT=\Q$s2\E/alpha/html FRONT_DOOR=1$},
        'alpha\'s pool is told its uid:gid and the web server\'s group' );
    like( slurp("$t/pool-beta.out"), qr{\AUSER=20001:20001 }, 'beta\'s, its own' );
    like( slurp("$t/daemon-alpha.args"), qr{--docroot \Q$s2\E/alpha/html --user 20000:20000\n}, 'alpha\'s runtime drops to 20000:20000' );
    like( slurp("$t/daemon-beta.args"), qr{--user 20001:20001\n}, 'beta\'s to 20001:20001' );

    my @c = calls();
    ok( ( grep { m{^setpriv --reuid 20000 --regid 20000 --groups 20000 --inh-caps -all -- \S+ \Q$eng\E/install\.pl } } @c ),
        'alpha\'s install.pl runs as uid 20000' );
    ok( ( grep { m{^setpriv --reuid 20001 --regid 20001 --groups 20001 --inh-caps -all -- \S+ \Q$eng\E/install\.pl } } @c ),
        'beta\'s as uid 20001' );
    is_deeply( [ grep { /install\.pl/ && !/^setpriv --reuid 2000[01] / } @c ], [], 'and install.pl never runs any other way' );
    like( slurp("$t/install.args"), qr/--serving-group 20000/, 'alpha\'s serving group is its own gid' );
    ok( ( grep { $_ eq "chown 20000:20000 $s2/alpha" } @c ), 'alpha\'s folder is given to 20000' );
    ok( ( grep { $_ eq "chown 20001:20001 $s2/beta" } @c ), 'beta\'s to 20001' );

    my @nginx = grep { index( $_, "$t/nginx" ) >= 0 } @c;
    ok( scalar @nginx, 'nginx is run through the spawner' );
    is_deeply( [ grep { !/^setpriv --reuid 19000 --regid 19000 --groups 19000 --inh-caps -all -- \Q$t\E\/nginx / } @nginx ], [],
        'every time as the web server\'s user (its tests too)' );
    ok( ( grep { / -g daemon off;$/ } @nginx ), 'nginx itself' );
    ok( ( grep { / -t -q$/ } @nginx ), 'and `nginx -t`, which makes its temp directories' );

    is_deeply( [ grep { m{lazysite-pool\.pl|lazysited\.pl} } @c ], [], 'the pool and the runtime are not started under a drop: they bind, then drop themselves' );
    is( stop_container(), 0, 'SIGTERM ends the container cleanly' );
    is( $LEAKED, 0, 'and with nothing of it left running' );
};

subtest 'the waker is started as the web server\'s user' => sub {
    my $s3 = "$t/sites3";
    make_path($s3);
    spit( "$s3/sites.conf", "gamma gamma.example.test\n" );
    unlink $log;
    local $ENVS{LAZYSITE_SITES}     = $s3;
    local $ENVS{LAZYSITE_ON_DEMAND} = 1;
    local $ENVS{LAZYSITE_RUN_DIR}   = "$t/run3";
    $run = "$t/run3";
    start_container();
    ok( wait_for( 'the waker to be started', sub { grep { index( $_, "$t/waker" ) >= 0 } calls() } ), 'it is started' );
    my ($w) = grep { index( $_, "$t/waker" ) >= 0 } calls();
    like( $w, qr{^setpriv --reuid 19000 --regid 19000 --groups 19000 --inh-caps -all -- \S+ \Q$t\E/waker --run-dir \Q$t\E/run3 }, 'as uid 19000' );
    is( stop_container(), 0, 'stopped' ) or diag slurp("$t/run.log");
    is( $LEAKED, 0, 'and with nothing of it left running' );
};

# n966: a TERM that arrives while a site is being started on demand stops that site too. The
# stop lands at a different moment each time (the supervisor's `&` and the pid it records are
# not one step), and none of what the supervisor started may outlive it.
subtest 'a TERM at any moment of an on-demand start leaves nothing running' => sub {
    my $s4 = "$t/sites4";
    make_path($s4);
    spit( "$s4/sites.conf", "delta delta.example.test\nepsilon epsilon.example.test\n" );
    local $ENVS{LAZYSITE_SITES}     = $s4;
    local $ENVS{LAZYSITE_ON_DEMAND} = 1;
    local $ENVS{LAZYSITE_RUN_DIR}   = "$t/run4";
    $run = "$t/run4";
    my @leaks;
    for my $delay ( 0, 0.02, 0.05, 0.1, 0.2, 0.35 ) {
        start_container();
        wait_for( 'the waker to be started', sub { grep { index( $_, "$t/waker" ) >= 0 } calls() } );
        select undef, undef, undef, $delay;
        my $e = stop_container();
        push @leaks, "after ${delay}s: exit $e, $LEAKED left\n" . ( slurp("$t/run.log") // '' ) if $LEAKED || $e != 0;
        unlink $log;
    }
    is_deeply( \@leaks, [], 'six stops, each at its own moment: no process left behind' );
};

# Whatever the container started, none of it is left: nothing holds this test's directory.
my @held = ContainerStubs::holding($t);
is_deeply( \@held, [], 'no process is left holding the test\'s directory' )
    or diag "left running: @held";

done_testing();
