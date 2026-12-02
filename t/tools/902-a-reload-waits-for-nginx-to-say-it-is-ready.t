#!/usr/bin/perl
# n971: A RELOAD IS ONLY SENT TO AN NGINX THAT CAN TAKE IT.
#
# The container's supervisor (installers/docker/entrypoint.sh) used to write the pid of the
# nginx it had just started and send it a HUP at once. Real nginx installs its signal
# handlers only after it has read its configuration, and writes its pid file then; a HUP
# before that kills it with the default action ("nginx exited (129); stopping every site").
# Now the supervisor signals only the pid nginx has written to its own pid file
# (LAZYSITE_NGINX_PIDFILE, the `pid` of nginx.conf).
#
# No load is used: LAZYSITE_STUB_NGINX_DELAY holds the stub, which writes its pid file after
# the delay, as nginx does. In that window
#   - a reload that was asked for is checked (nginx -t) but not signalled;
#   - the wait is said once, by name, when it passes LAZYSITE_NGINX_READY_WAIT;
#   - once the file appears the reload arrives, exactly once.
# And a pid file that names a process that is not nginx's own (not the one started here, nor
# its child) is never signalled.
use strict;
use warnings;
use Test::More;
use File::Copy qw(copy);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper    qw(repo_root site_tempdir);
use PreRenameSite qw(slurp spit);
use ContainerStubs ();

my $root = repo_root();
my $pkg  = "$root/installers/docker";
my $t    = site_tempdir() =~ s{/site/public_html\z}{}r;

my $eng = "$t/engine";
make_path( "$eng/tools", "$eng/installers/nginx" );
copy( "$root/installers/nginx/vhost-one-rule-pool.conf.example", "$eng/installers/nginx/" ) or die $!;
spit( "$eng/VERSION",               "9.9.9\n" );
spit( "$eng/release-manifest.json", qq({"version":"9.9.9"}) );
spit( "$eng/install.pl",            "exit 0;\n" );

my $reloads = "$t/nginx.reloads";
my $ready   = "$t/nginx.ready.pid";
spit( "$t/nginx", ContainerStubs::nginx_stub( reloads => $reloads, started => "$t/nginx.started" ) );
spit( "$t/curl",  "#!/bin/bash\nprintf 200\n" );
chmod 0755, "$t/nginx", "$t/curl";

my $sites = "$t/sites";
make_path($sites);

my %ENVS = (
    ContainerStubs::env( $t, "$pkg/lazysite-spawn" ),
    LAZYSITE_ENGINE => $eng, LAZYSITE_SITES => $sites, LAZYSITE_RUN_DIR => "$t/run", LAZYSITE_NGINX_DIR => "$t/nginx.d",
    LAZYSITE_PERL   => $^X,  LAZYSITE_NGINX => "$t/nginx", LAZYSITE_CURL => "$t/curl", LAZYSITE_ON_DEMAND => 0,
    LAZYSITE_STUB_NGINX_DELAY => 4, LAZYSITE_NGINX_READY_WAIT => 1,
);
is( $ENVS{LAZYSITE_NGINX_PIDFILE}, $ready, 'the stubs point nginx at the pid file this test watches' );

my @STARTED;
$SIG{ALRM} = sub { die "over the test's 120 s deadline\n" };
alarm 120;
END { for my $p (@STARTED) { ContainerStubs::group_sweep($p) if $p } }

sub lines { my $s = slurp( $_[0] ) // ''; return scalar( () = $s =~ /\n/g ) }
sub nap   { select undef, undef, undef, $_[0] }
sub wait_for {
    my ( $test, $secs ) = @_;
    for ( 1 .. $secs * 10 ) { return 1 if $test->(); nap(0.1) }
    return 0;
}

my $pid = ContainerStubs::group_start(
    sub {
        delete $ENV{PERL5LIB};
        @ENV{ keys %ENVS } = values %ENVS;
        open STDOUT, '>', "$t/run.log";
        open STDERR, '>&', \*STDOUT;
    },
    'bash', "$pkg/entrypoint.sh", 'run'
);
push @STARTED, $pid;

# The stub is in its delay: its traps are set, its pid file is not written.
ok( wait_for( sub { -s "$t/run/nginx.pid" }, 20 ), 'the supervisor has started nginx' );
ok( wait_for( sub { ( slurp("$t/run.log") // '' ) =~ /has not written its pid file/ }, 3 ),
    'the wait is logged once nginx has been silent past its bound' );
ok( !-e $ready,   'nginx has not said it is ready' );
ok( !-e $reloads, 'and the reload that was asked for has not been sent to it' );
nap(1);
ok( !-e $reloads, 'not later in the same window either' );
is( scalar( () = ( slurp("$t/run.log") // '' ) =~ /has not written its pid file \Q$ready\E/g ), 1, 'the wait is named once, with the path' );

# nginx says it is ready: the reload arrives, once.
ok( wait_for( sub { -s $ready }, 20 ), 'nginx writes its pid file' );
ok( wait_for( sub { -e $reloads }, 10 ), 'and the reload that was waiting arrives' );
nap(2);
is( lines($reloads), 1, 'exactly once' );
my ( $started, $named ) = ( slurp("$t/run/nginx.pid"), slurp($ready) );
s/\s+//g for $started, $named;
is( $named, $started, "nginx's own pid file names the nginx the supervisor started" );
unlike( slurp("$t/run.log") // '', qr/nginx exited|refused/, 'nothing died, nothing was refused' );

ContainerStubs::group_stop( $pid, 30 );
@STARTED = ();

# A pid file that names some other process is never signalled: the supervisor's own parent
# of nothing, here a sleeping process of this test.
unlink $reloads, $ready, "$t/run.log";
my $other = fork() // die "fork: $!";
if ( !$other ) { exec 'sleep', '30' or die "exec: $!" }
$ENVS{LAZYSITE_STUB_NGINX_DELAY} = 4;
$pid = ContainerStubs::group_start(
    sub {
        delete $ENV{PERL5LIB};
        @ENV{ keys %ENVS } = values %ENVS;
        open STDOUT, '>', "$t/run.log";
        open STDERR, '>&', \*STDOUT;
    },
    'bash', "$pkg/entrypoint.sh", 'run'
);
push @STARTED, $pid;
ok( wait_for( sub { -s "$t/run/nginx.pid" }, 20 ), 'a second supervisor starts its nginx' );
spit( $ready, "$other\n" );    # as a stale or foreign file would
nap(1.5);
is( kill( 0, $other ), 1, 'the process the file names is still alive' );
ok( !-e $reloads, 'and it was not sent a reload' );
ok( ( slurp("$t/run.log") // '' ) !~ /nginx exited/, 'nothing died' );
kill 'TERM', $other;
waitpid( $other, 0 );
ContainerStubs::group_stop( $pid, 30 );
@STARTED = ();

done_testing;
