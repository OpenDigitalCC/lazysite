#!/usr/bin/perl
# SM1604: A HEALTHY CONTAINER LOGS NO "lazysited: no usable docroot".
#
# The supervisor (installers/docker/entrypoint.sh) starts each site's runtime through the
# spawner's `daemon` verb, as root. lazysited.pl tests its docroot BEFORE it drops to the
# site's uid, and the container's root holds no DAC_OVERRIDE (compose.yaml): a site's
# folder is the site's, mode 2770, so root reaches it only through the site's group. Started
# with the container's group alone, the test failed, lazysited printed
# "no usable docroot" and exited 2, and the supervisor's loop tried again every 5 seconds.
#
# The drop (setpriv) is what a test cannot do, so the setpriv stub here models the one thing
# that matters: the runtime stub reaches its docroot only when it was started in the site's
# group (the stub setpriv hands the group it was given on), and otherwise prints lazysited's
# own message and exits 2, as the real program does.
#
#   A. the spawner's `daemon` verb starts the runtime in the site's group, still root;
#   B. a container with a site: its first seconds log no "no usable docroot", and the
#      runtime was started once, with its docroot;
#   C. a container with no site starts no runtime and logs no such line.
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path);
use Time::HiRes ();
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

# The stub setpriv: record the call, say which group it was given, run the command.
spit( "$t/setpriv", <<'SH' );
#!/bin/bash
args=()
group=
while [ $# -gt 0 ]; do
    if [ "$1" = -- ]; then shift; break; fi
    [ "$1" = --regid ] && group=$2
    args+=("$1")
    shift
done
printf 'setpriv %s -- %s\n' "${args[*]}" "$*" >> "${LAZYSITE_STUB_LOG:-/dev/null}"
LAZYSITE_STUB_GROUP=$group exec "$@"
SH
chmod 0755, "$t/setpriv";
$STUB{LAZYSITE_SETPRIV} = "$t/setpriv";

sub calls { return ContainerStubs::calls($t) }

# ---- A. the verb -----------------------------------------------------------------------
my $sites = "$t/sites";
make_path($sites);
{
    local %ENV = ( %ENV, %STUB, LAZYSITE_SITES => $sites );
    delete $ENV{PERL5LIB};
    my $cmd = join ' ', map { quotemeta } $^X, $spawn, 'uid', 'alpha';
    `$cmd 2>&1`;
    unlink $log;
    $cmd = join ' ', map { quotemeta } $^X, $spawn, 'daemon', 'alpha', '--', 'echo', '--docroot', 'D';
    my $out = `$cmd 2>&1`;
    is( $out, "--docroot D --user 20000:20000\n", 'daemon: the command, with --user uid:gid last' );
    is_deeply( [ calls() ], ['setpriv --regid 20000 --groups 20000 -- echo --docroot D --user 20000:20000'],
        'daemon: in the site\'s group and no other, with no change of user (root binds, then lazysited drops)' );
}

# ---- B and C. the entrypoint ------------------------------------------------------------
my $eng = "$t/engine";
make_path( "$eng/tools", "$eng/installers/nginx" );
spit( "$eng/installers/nginx/vhost-one-rule-pool.conf.example", slurp("$root/installers/nginx/vhost-one-rule-pool.conf.example") );
spit( "$eng/VERSION",               "9.9.9\n" );
spit( "$eng/release-manifest.json", qq({"version":"9.9.9"}) );
spit( "$eng/install.pl",            <<"STUB" );
use strict; use warnings;
my (\$d) = grep { \$ARGV[\$_] eq '--docroot' } 0 .. \$#ARGV;
my \$docroot = \$ARGV[ \$d + 1 ];
open my \$s, '>', "\$docroot-lazysite/.install-state.json" or die "state: \$!"; print {\$s} qq({"version":"9.9.9"}); close \$s;
STUB
spit( "$eng/tools/lazysite-pool.pl", <<"STUB" );
use strict; use warnings; use IO::Socket::UNIX ();
\$SIG{TERM} = sub { exit 0 };
my %a = \@ARGV; my \$i = \$a{'--instance'};
my \$sock = "\$a{'--run-dir'}/\$i.sock"; unlink \$sock;
my \$l = IO::Socket::UNIX->new( Local => \$sock, Listen => 5 ) or die "listen \$sock: \$!";
while (1) { my \$c = \$l->accept or next; close \$c }
STUB

# The runtime: it reaches its docroot only through the site's group (the stub setpriv says
# which group it was started in); otherwise lazysited's own message, exit 2.
spit( "$eng/tools/lazysited.pl", <<"STUB" );
use strict; use warnings;
my %a = \@ARGV; my (\$name) = \$a{'--docroot'} =~ m{/([^/]+)/html\\z};
my (\$uid) = ( \$a{'--user'} // '' ) =~ /^(\\d+):/;
open my \$o, '>>', "$t/daemon-\$name.args"; print {\$o} "\@ARGV\\n"; close \$o;
use Time::HiRes ();
open my \$tm, '>>', "$t/daemon-\$name.times"; print {\$tm} Time::HiRes::time(), "\\n"; close \$tm;
unless ( !\$ENV{LAZYSITE_TEST_FAIL} && defined \$uid && ( \$ENV{LAZYSITE_STUB_GROUP} // '' ) eq \$uid ) {
    select undef, undef, undef, \$ENV{LAZYSITE_TEST_RUNFOR} if \$ENV{LAZYSITE_TEST_RUNFOR};
    print STDERR "lazysited: no usable docroot (--docroot DIR)\\n";
    exit 2;
}
exit 1 if grep { \$_ eq '--wanted' } \@ARGV;
\$SIG{TERM} = sub { exit 0 };
sleep 1 while 1;
STUB
spit( "$t/nginx", ContainerStubs::nginx_stub() );
spit( "$t/curl",  "#!/bin/bash\nprintf 200\n" );
spit( "$t/waker", "use strict; use warnings; \$SIG{TERM} = sub { exit 0 }; sleep 1 while 1;\n" );
chmod 0755, "$t/nginx", "$t/curl";

my %ENVS = (
    %STUB,
    LAZYSITE_RUN_DIR => "$t/run", LAZYSITE_NGINX_DIR => "$t/nginx.d", LAZYSITE_ENGINE => $eng,
    LAZYSITE_PERL => $^X, LAZYSITE_NGINX => "$t/nginx", LAZYSITE_CURL => "$t/curl", LAZYSITE_WAKER => "$t/waker",
    LAZYSITE_DAEMON_RETRY => 60, LAZYSITE_BACKOFF => 1, LAZYSITE_POOL_WAIT => 20, LAZYSITE_ON_DEMAND => 0,
);

my $ENTRY;
$SIG{ALRM} = sub { die "t/tools/1014: over its 300 s deadline\n" };
alarm 300;
END {
    local $?;
    ContainerStubs::group_sweep($ENTRY) if $ENTRY;
}

sub start_container {
    my ( $s, $run ) = @_;
    unlink "$t/run.log";
    return $ENTRY = ContainerStubs::group_start(
        sub {
            delete $ENV{PERL5LIB};
            @ENV{ keys %ENVS }     = values %ENVS;
            $ENV{LAZYSITE_SITES}   = $s;
            $ENV{LAZYSITE_RUN_DIR} = $run;
            open STDOUT, '>',  "$t/run.log";
            open STDERR, '>&', \*STDOUT;
        },
        'bash', "$pkg/entrypoint.sh", 'run'
    );
}

sub stop_container {
    my ($exit) = ContainerStubs::group_stop( $ENTRY, 30 );
    ContainerStubs::group_sweep($ENTRY);
    undef $ENTRY;
    return $exit;
}

sub wait_for {
    my ( $what, $code ) = @_;
    for ( 1 .. 600 ) { return 1 if $code->(); select undef, undef, undef, 0.1 }
    diag "timed out waiting for $what; the log:\n" . ( slurp("$t/run.log") // '' );
    return 0;
}

subtest 'a container with a site: no "no usable docroot", and the runtime is started with its docroot' => sub {
    my $s2 = "$t/sites2";
    make_path($s2);
    spit( "$s2/sites.conf", "alpha alpha.example.test\n" );
    unlink "$t/daemon-alpha.args";
    start_container( $s2, "$t/run2" );
    ok( wait_for( 'alpha to serve', sub { ( split /\t/, slurp("$t/run2/status/alpha") // '' )[0] // '' eq 'serving' } ), 'alpha serves' );
    ok( wait_for( 'the runtime to be started', sub { -s "$t/daemon-alpha.args" } ), 'its runtime was started' );

    # The loop retries a failed start after 5 s: the window is long enough to see one.
    select undef, undef, undef, 6;
    unlike( slurp("$t/run.log") // '', qr/no usable docroot/, 'the log has no "no usable docroot"' );
    my @starts = split /\n/, slurp("$t/daemon-alpha.args");
    is( scalar @starts, 1, 'the runtime was started once, and not started again' ) or diag join "\n", @starts;
    like( $starts[0] // '', qr{--docroot \Q$s2\E/alpha/html --user 20000:20000\z}, 'with the site\'s docroot, dropping to its uid' );
    is( stop_container(), 0, 'SIGTERM ends the container cleanly' );
};

subtest 'a container with no site starts no runtime and logs no such line' => sub {
    my $s3 = "$t/sites3";
    make_path($s3);
    unlink "$t/daemon-alpha.args";
    start_container( $s3, "$t/run3" );
    ok( wait_for( 'nginx to be started', sub { -s "$t/run3/nginx.pid" } ), 'the container is up' );
    select undef, undef, undef, 6;
    my $l = slurp("$t/run.log") // '';
    unlike( $l, qr/no usable docroot/, 'the log has no "no usable docroot"' );
    unlike( $l, qr/lazysited/,         'and does not name a runtime at all' );
    ok( !-e "$t/daemon-alpha.args", 'no runtime was started' );
    is( stop_container(), 0, 'stopped' );
};

# A runtime that keeps failing is not tried again at a fixed interval (SM1604).
#
# THE DELAY IS READ, NOT TIMED. The gap between two starts is the delay plus whatever the
# host takes to start a runtime (5.9 s for a 2 s delay on a slow build machine), so the
# supervisor's `sleep` is a stand-in that writes what it was asked for and then sleeps it.
# The delays are the only whole-number sleeps in the supervisor while a runtime fails (its
# own loop sleeps 0.5 and its waits 0.1).
sub times_of { my ($n) = @_; return map { $_ + 0 } split /\n/, slurp("$t/daemon-$n.times") // '' }
my ($real_sleep) = grep { -x $_ } map { "$_/sleep" } split /:/, $ENV{PATH};
make_path("$t/sleepbin");
spit( "$t/sleepbin/sleep", qq(#!/bin/bash\nprintf '%s\\n' "\$1" >> "\$LAZYSITE_STUB_SLEEPS"\nexec $real_sleep "\$@"\n) );
chmod 0755, "$t/sleepbin/sleep";
sub delays_of { return grep {/\A\d+\z/} split /\n/, slurp("$t/sleeps.log") // '' }

sub failing_container {
    my ( $tag, %env ) = @_;
    my $sd = "$t/sites-$tag";
    make_path($sd);
    spit( "$sd/sites.conf", "alpha alpha.example.test\n" );
    unlink "$t/daemon-alpha.args", "$t/daemon-alpha.times", "$t/sleeps.log";
    local $ENVS{PATH}                = "$t/sleepbin:" . ( $ENVS{PATH} // $ENV{PATH} );
    local $ENVS{LAZYSITE_STUB_SLEEPS} = "$t/sleeps.log";
    @ENVS{ keys %env } = values %env;
    $ENVS{LAZYSITE_TEST_FAIL} = 1;
    start_container( $sd, "$t/run-$tag" );
    delete $ENVS{LAZYSITE_TEST_FAIL};
    delete @ENVS{ keys %env };
    return $sd;
}

subtest 'a runtime that fails at once: the delay doubles, up to the cap' => sub {
    failing_container( 'g', LAZYSITE_DAEMON_FAIL_WAIT => 1, LAZYSITE_DAEMON_RETRY => 4 );
    ok( wait_for( 'five starts', sub { scalar( () = times_of('alpha') ) >= 5 } ), 'it is tried again, five times' );
    my @d = ( delays_of() )[ 0 .. 3 ];
    is_deeply( \@d, [ 1, 2, 4, 4 ], 'the delay is 1 s, then 2 and 4, and is capped by LAZYSITE_DAEMON_RETRY (4 s, not 8)' );
    is( stop_container(), 0, 'stopped' );
};

subtest 'a runtime that ran for the long-run time starts the delay again' => sub {
    failing_container(
        'r',
        LAZYSITE_DAEMON_FAIL_WAIT => 1,
        LAZYSITE_DAEMON_RETRY     => 8,
        LAZYSITE_DAEMON_LONG_RUN  => 2,
        LAZYSITE_TEST_RUNFOR      => 3
    );
    ok( wait_for( 'four starts', sub { scalar( () = times_of('alpha') ) >= 4 } ), 'it is tried again, four times' );
    my @d = ( delays_of() )[ 0 .. 2 ];
    is_deeply( \@d, [ 1, 1, 1 ], 'after each run of 3 s the delay is the first delay (1 s) again: it did not grow' );
    is( stop_container(), 0, 'stopped' );
};

subtest 'lazysite-sites restart NAME starts the delay again' => sub {
    my $sd = failing_container( 'x', LAZYSITE_DAEMON_FAIL_WAIT => 1, LAZYSITE_DAEMON_RETRY => 16 );
    ok( wait_for( 'four starts and four delays', sub { scalar( () = times_of('alpha') ) >= 4 && scalar( () = delays_of() ) >= 4 } ), 'it is tried again (delays 1, 2, 4, 8 s)' );
    my $before = scalar( () = delays_of() );
    my $at     = Time::HiRes::time();
    my $rc     = do {
        local %ENV = ( %ENV, %ENVS, LAZYSITE_SITES => $sd, LAZYSITE_RUN_DIR => "$t/run-x" );
        delete $ENV{PERL5LIB};
        system("bash \Q$pkg\E/lazysite-sites restart alpha > \Q$t\E/restart.out 2>&1") >> 8;
    };
    is( $rc, 0, 'restart exits 0' ) or diag slurp("$t/restart.out");
    ok( wait_for( 'two starts after the restart', sub { scalar( grep { $_ > $at } times_of('alpha') ) >= 2 } ), 'it is started again' );
    my @after = delays_of();
    is( $after[$before], 1, 'and the next try is after the first delay (1 s), not the grown one (8 s)' ) or diag "delays: @after";
    is( stop_container(), 0, 'stopped' );
};

subtest 'the retry settings are positive whole numbers, or the default is used and said' => sub {
    failing_container( 'v', LAZYSITE_DAEMON_FAIL_WAIT => 0, LAZYSITE_DAEMON_RETRY => 'soon' );
    ok( wait_for( 'the first start', sub { -s "$t/daemon-alpha.times" } ), 'the runtime is started' );
    select undef, undef, undef, 3;
    like( slurp("$t/run.log"), qr/LAZYSITE_DAEMON_FAIL_WAIT='0' is not a positive whole number of seconds; using 5/, 'a delay of 0 is refused, in the log' );
    like( slurp("$t/run.log"), qr/LAZYSITE_DAEMON_RETRY='soon' is not a positive whole number of seconds; using 300/, 'and so is a word' );
    is( scalar( () = times_of('alpha') ), 1, 'and the default delay is used: no tight loop' );
    is( stop_container(),                 0, 'stopped' );
    failing_container( 'c', LAZYSITE_DAEMON_FAIL_WAIT => 9, LAZYSITE_DAEMON_RETRY => 2 );
    ok( wait_for( 'three starts', sub { scalar( () = times_of('alpha') ) >= 3 } ), 'a first delay over the cap is capped: three starts' );
    my @d = ( delays_of() )[ 0 .. 1 ];
    is_deeply( \@d, [ 2, 2 ], 'the delay is the cap (2 s), not 9' );
    is( stop_container(), 0, 'stopped' );
};

done_testing();
