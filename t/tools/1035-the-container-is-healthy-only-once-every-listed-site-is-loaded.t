#!/usr/bin/perl
# SM1623: THE CONTAINER IS HEALTHY ONLY ONCE EVERY LISTED SITE IS LOADED.
#
# The health location used to answer 204 as soon as nginx had read the default server block,
# which is before `reconcile` has written a block for each listed site and before nginx has
# been told to load them: a listed site answered 404 for as long as that walk took (0.05 s a
# site; 22 s at 387 sites). Now the default block answers 503 on /lazysite-health until
# $RUN/ready exists, and the supervisor writes that file only when nginx itself reports (in
# an X-Lazysite-Generation header) a configuration written after every block.
#
# The real entrypoint runs with stubs for what needs a container: an nginx that holds each
# reload while a gate file exists (a slow reload), and a curl that answers the health probe as
# the default block would (the generation of the configuration nginx last loaded, 204 only
# with the ready file). A real nginx runs the same block in t/tools/396: that is where nginx's own `-f` on
# the ready file is covered; the stubs here only stand in for it.
#   - the health location is the conditional one, and the generation is in the block;
#   - with the reload held, every listed site's block is written and the container is still
#     not ready; when the reload runs it is ready;
#   - a ready file left by an earlier run is not this run's word, and goes at the start;
#   - a site that is refused does not hold the others back, and the log names it.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use POSIX      ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper    qw(repo_root site_tempdir);
use PreRenameSite qw(slurp spit);
use ContainerStubs ();
use File::Copy qw(copy);

$SIG{ALRM} = sub { die "t/tools/1035: over its 300 s deadline\n" };
alarm 300;

my $root = repo_root();
my $pkg  = "$root/installers/docker";
my $t    = site_tempdir() =~ s{/site/public_html\z}{}r;
my $run  = "$t/run";
my $conf = "$t/nginx.d";
my $gate = "$t/gate";
make_path( $run, $conf );

# nginx: loads the default block's generation at its start and at each reload; while the gate
# file exists a reload is held (it has been asked for and has not run).
spit( "$t/nginx", <<"SH" );
#!/bin/bash
trap 'while [ -e "$gate" ]; do sleep 0.1; done; cp "$conf/00-default.conf" "$t/loaded.conf"; echo reload >> "$t/nginx.reloads"' HUP
trap 'exit 0' TERM
[ "\${1:-}" = -t ] && exit 0
cp "$conf/00-default.conf" "$t/loaded.conf"
echo \$\$ > "\$LAZYSITE_NGINX_PIDFILE"
while :; do sleep 0.2; done
SH
# curl: the health answer the default block would give, from the configuration nginx has loaded.
spit( "$t/curl", <<"SH" );
#!/bin/bash
case "\$*" in
    *lazysite-health*) ;;
    *) printf 200; exit 0 ;;
esac
gen=\$(sed -n 's/^ *add_header X-Lazysite-Generation \\([0-9]*\\) always;.*/\\1/p' "$t/loaded.conf")
code=503
[ -e "$run/ready" ] && code=204
printf 'HTTP/1.1 %s\\r\\nX-Lazysite-Generation: %s\\r\\n\\r\\n' "\$code" "\$gen"
SH
chmod 0755, "$t/nginx", "$t/curl";

my $eng = "$t/engine";
make_path( "$eng/tools", "$eng/installers/nginx" );
copy( "$root/installers/nginx/vhost-one-rule-pool.conf.example", "$eng/installers/nginx/" ) or die $!;
spit( "$eng/VERSION",               "9.9.9\n" );
spit( "$eng/release-manifest.json", qq({"version":"9.9.9"}) );
spit( "$eng/install.pl",            "exit 0;\n" );
spit( "$eng/tools/lazysite-pool.pl", <<"STUB" );
use IO::Socket::UNIX ();
\$SIG{TERM} = sub { exit 0 };
my %a = \@ARGV; my \$i = \$a{'--instance'}; my \$sock = "\$a{'--run-dir'}/\$i.sock";
unlink \$sock;
my \$l = IO::Socket::UNIX->new( Local => \$sock, Listen => 5 ) or die "listen \$sock: \$!";
while (1) { my \$c = \$l->accept or next; close \$c }
STUB
spit( "$eng/tools/lazysited.pl", "\$SIG{TERM} = sub { exit 0 }; sleep 1 while 1;\n" );

my $sites = "$t/sites";
make_path($sites);
spit( "$sites/sites.conf", "alpha alpha.example.test\nbeta beta.example.test\ngamma gamma.example.test\n" );

my %ENVS = (
    ContainerStubs::env( $t, "$pkg/lazysite-spawn" ),
    LAZYSITE_ENGINE => $eng, LAZYSITE_SITES => $sites, LAZYSITE_RUN_DIR => $run,
    LAZYSITE_NGINX_PIDFILE => "$t/nginx.ready.pid", LAZYSITE_NGINX_DIR => $conf,
    LAZYSITE_PERL => $^X, LAZYSITE_NGINX => "$t/nginx", LAZYSITE_CURL => "$t/curl",
    LAZYSITE_POOL_WAIT => 10, LAZYSITE_DAEMON_RETRY => 60, LAZYSITE_ON_DEMAND => 0,
);

my @STARTED;
END { ContainerStubs::group_sweep($_) for grep {defined} @STARTED }

sub start {
    unlink "$t/run.log", "$t/loaded.conf", "$t/nginx.reloads";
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
    return $pid;
}

sub until_true {
    my ( $code, $secs ) = @_;
    for ( 1 .. ( $secs // 60 ) * 10 ) { return 1 if $code->(); select undef, undef, undef, 0.1 }
    return 0;
}

sub gen_of { my ($f) = @_; return ( slurp($f) // '' ) =~ /X-Lazysite-Generation (\d+) always;/ ? $1 : -1 }

sub blocks_written {
    return -f "$conf/alpha.conf" && -f "$conf/beta.conf" && -f "$conf/gamma.conf" && gen_of("$conf/00-default.conf") >= 1;
}

sub settle { select undef, undef, undef, 2.0 }    # several passes of the supervisor's loop

# ---- 1: the reload is held; every block is written; the container is not ready ----------------
spit( $gate, '' );
my $ep = start();
ok( until_true( \&blocks_written ), 'every listed site has its server block, and the default block names a generation' )
    or diag( slurp("$t/run.log") );
my $dflt = slurp("$conf/00-default.conf");
like( $dflt, qr{location = /lazysite-health \{ if \(!-f \Q$run\E/ready\) \{ return 503; \} return 204; \}},
    'the health location answers 503 until the ready file exists' );
settle();
is( gen_of("$t/loaded.conf"), 0, 'the reload is held: nginx has loaded none of the blocks' );
ok( !-e "$run/ready", 'every block is written and the reload has not run: not ready' );
like( `"$t/curl" http://127.0.0.1:8080/lazysite-health`, qr/^HTTP\/1\.1 503/, 'so the health answer is 503' );
unlink $gate;
ok( until_true( sub { -e "$run/ready" } ), 'the reload runs and the container is ready' ) or diag( slurp("$t/run.log") );
cmp_ok( gen_of("$t/loaded.conf"), '>=', 1, 'nginx loaded the blocks first' );
like( `"$t/curl" http://127.0.0.1:8080/lazysite-health`, qr/^HTTP\/1\.1 204/, 'and the health answer is 204' );
like( slurp("$t/run.log"), qr/lazysite: ready: every listed site's server block is written and loaded/, 'the log says so' );
ok( kill( 0, $ep ), 'the container runs on' );
my ( $exit ) = ContainerStubs::group_stop( $ep, 30 );
is( $exit, 0, 'SIGTERM stops it cleanly' );
ok( -e "$run/ready", 'the ready file is left behind by the stopped run' );

# ---- 2: a restart: the left-over ready file is not this run's word; a refused site is named ----
make_path("$sites/beta/html-lazysite");
spit( "$sites/beta/html-lazysite/.install-state.json", qq({"version":"10.0.0"}) );    # newer than the image
spit( $gate, '' );
$ep = start();
ok( until_true( \&blocks_written ), 'restart: every listed site has its block again' ) or diag( slurp("$t/run.log") );
settle();
ok( !-e "$run/ready", 'restart: the file the previous run left is not taken as ready before this run is loaded' );
is( gen_of("$t/loaded.conf"), 0, 'restart: and nginx has not loaded this run\'s blocks' );
unlink $gate;
ok( until_true( sub { -e "$run/ready" } ), 'restart: ready once the reload has run, though a site is refused' )
    or diag( slurp("$t/run.log") );
like( slurp("$conf/beta.conf"), qr/return 503/, 'the refused site has its own 503 block' );
my $log = slurp("$t/run.log");
like( $log, qr/lazysite: site beta: refused - /, 'the log names the site that failed' );
unlike( $log, qr/lazysite: site (?:alpha|gamma): refused/, 'and no other' );
ContainerStubs::group_stop( $ep, 30 );

done_testing;
