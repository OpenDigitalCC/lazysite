#!/usr/bin/perl
# SM1629: THE CONTAINER LAYS A POOL CONF FOR EACH SITE.
#
# A warm-fork parent of an extension endpoint starts only where the site has a pool conf
# (Lazysite::Paths::pool_conf_for, ruling SM1226), and the container started each pool with
# environment only. Now the entrypoint lays <name>.conf (DOCROOT=, FRONT_DOOR=1, CGIBIN=)
# in $SITES/.pools before it starts the site's runtime and pool, from the same values the
# pool's environment is made of, and gives every process that asks LAZYSITE_POOLS_DIR.
#
# The real entrypoint and `lazysite-sites`, against a stub engine (as t/tools/1034 runs
# them), sites started at once (no on-demand). The pool and runtime stand-ins record the
# environment they were spawned with:
#
#   - each site's conf holds DOCROOT=, FRONT_DOOR=1 and CGIBIN= equal to the pool's own;
#   - it is mode 0644, in a directory the site's user can read, and no temp file is left;
#   - pool_conf_for and pool_front_door_for, with LAZYSITE_POOLS_DIR as the runtime was
#     given it, find the conf for that docroot and for no other;
#   - the pool and the runtime were both spawned with LAZYSITE_POOLS_DIR;
#   - a conf left for a site no longer listed is removed at start, and `lazysite-sites
#     remove` takes that site's conf with it, the other's staying;
#   - `lazysite-sites check` does not refuse the site (the SM1592 case).
#
# Every wait is bounded, the test has a deadline, and END stops everything it started.
use strict;
use warnings;
use Test::More;
use File::Copy  qw(copy);
use File::Path  qw(make_path);
use POSIX       ();
use Time::HiRes qw(time sleep);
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

delete @ENV{qw(LAZYSITE_POOLS_DIR LAZYSITE_CHECK_POOLS PERL5LIB)};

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

# A pool: records the environment it was started with, then listens and answers.
spit( "$eng/tools/lazysite-pool.pl", <<"STUB" );
use strict; use warnings; use IO::Socket::UNIX ();
\$SIG{TERM} = sub { exit 0 }; \$SIG{PIPE} = 'IGNORE';
my %a = \@ARGV; my \$i = \$a{'--instance'};
open my \$o, '>', "$t/pool-env-\$i"; print {\$o} map { "\$_=\$ENV{\$_}\\n" } grep { defined \$ENV{\$_} } qw(DOCROOT FRONT_DOOR CGIBIN LAZYSITE_POOLS_DIR); close \$o;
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

# A runtime: records the environment it was started with, and ends.
spit( "$eng/tools/lazysited.pl", <<"STUB" );
use strict; use warnings;
my %a = \@ARGV; my (\$name) = \$a{'--docroot'} =~ m{/([^/]+)/html\\z};
open my \$o, '>>', "$t/daemon-env-\$name"; print {\$o} "LAZYSITE_POOLS_DIR=\$ENV{LAZYSITE_POOLS_DIR}\\n"; close \$o;
exit 0;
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
my @NAMES = qw(alpha beta);
spit( "$sites/sites.conf", join( '', map { "$_ $_.example.test\n" } @NAMES ) );
for my $n (@NAMES) {    # installed already, as sites are when the container starts
    make_path( "$sites/$n/html/lazysite", "$sites/$n/html-lazysite" );
    spit( "$sites/$n/html/lazysite/lazysite.conf",       "site_name: T\n" );
    spit( "$sites/$n/html-lazysite/.install-state.json", qq({"version":"9.9.9"}) );
}

# A conf left by an earlier run for a site that is no longer listed.
make_path($pools);
spit( "$pools/gone.conf",    "DOCROOT=$sites/gone/html\nFRONT_DOOR=1\n" );
spit( "$pools/.x.conf.1234", "partial\n" );

my %ENVS = (
    ContainerStubs::env( $t, "$pkg/lazysite-spawn" ),
    LAZYSITE_SITES => $sites, LAZYSITE_RUN_DIR => $run, LAZYSITE_NGINX_DIR => "$t/nginx.d",
    LAZYSITE_PERL  => $^X,    LAZYSITE_NGINX   => "$t/nginx", LAZYSITE_CURL => "$t/curl",
    LAZYSITE_ENGINE       => $eng, LAZYSITE_WAKER   => "$pkg/lazysite-waker",
    LAZYSITE_DAEMON_RETRY => 60,   LAZYSITE_BACKOFF => 1, LAZYSITE_CRASH_LIMIT => 2,
    LAZYSITE_POOL_WAIT    => 20,
    LAZYSITE_ON_DEMAND    => 0,
);

$SIG{ALRM} = sub { die "t/tools/1642: over its 200 s deadline\n" };
alarm 200;
my $ENTRY;
END {
    local $?;
    ContainerStubs::group_sweep($ENTRY) if $ENTRY;
}

sub start_container {
    unlink "$t/run.log";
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
    return 0;
}

sub kv {    # a recorded environment, as a hash
    my ($file) = @_;
    return map { chomp; /\A([^=]+)=(.*)\z/ ? ( $1 => $2 ) : () } split /^/m, ( slurp($file) // '' );
}

# ===================================================================== start
start_container();
ok( wait_for( 'both sites to serve', 60, sub { !grep { state_of($_) ne 'serving' } @NAMES } ), 'both sites are serving' );

my $dir_mode = ( stat $pools )[2] & 07777;
is( sprintf( '%04o', $dir_mode ), '0755', 'the pools directory is readable by every site user' );

for my $n (@NAMES) {
    my %env  = kv("$t/pool-env-$n");
    my %conf = kv("$pools/$n.conf");
    ok( -f "$pools/$n.conf", "$n: its pool conf is laid" );
    is( sprintf( '%04o', ( stat "$pools/$n.conf" )[2] & 07777 ), '0644', "$n: the conf is mode 0644" );
    is( $conf{DOCROOT},    $env{DOCROOT},    "$n: DOCROOT= is the pool's DOCROOT" );
    is( $conf{DOCROOT},    "$sites/$n/html", "$n: and is the site's docroot" );
    is( $conf{FRONT_DOOR}, $env{FRONT_DOOR}, "$n: FRONT_DOOR= is the pool's FRONT_DOOR" );
    is( $conf{FRONT_DOOR}, '1',              "$n: and is 1" );
    is( $conf{CGIBIN},     $env{CGIBIN},     "$n: CGIBIN= is the pool's CGIBIN" );
    is( $conf{CGIBIN},     $eng,             "$n: and is the engine" );
    is( $env{LAZYSITE_POOLS_DIR}, $pools, "$n: the pool was spawned with LAZYSITE_POOLS_DIR" );
    ok( wait_for( "$n runtime to record", 20, sub { -s "$t/daemon-env-$n" } ), "$n: the runtime was started" );
    my %d = kv("$t/daemon-env-$n");
    is( $d{LAZYSITE_POOLS_DIR}, $pools, "$n: the runtime was spawned with LAZYSITE_POOLS_DIR" );
}
is( join( ' ', sort glob("$pools/.*.conf.*") ), '', 'no temp file is left in the pools directory' );
ok( !-e "$pools/gone.conf", 'a conf left for a site no longer listed is removed at start' );

# ===================================================================== the readers
{
    my %d = kv("$t/daemon-env-alpha");
    local $ENV{LAZYSITE_POOLS_DIR} = $d{LAZYSITE_POOLS_DIR};
    is( Lazysite::Paths::pool_conf_for("$sites/alpha/html"), "$pools/alpha.conf", 'pool_conf_for finds alpha\'s conf for alpha\'s docroot' );
    is( Lazysite::Paths::pool_conf_for("$sites/beta/html"), "$pools/beta.conf", 'and beta\'s for beta\'s' );
    is( Lazysite::Paths::pool_conf_for("$sites/other/html"), undef, 'and none for another docroot' );
    is( Lazysite::Paths::pool_front_door_for("$sites/alpha/html"), 1, 'pool_front_door_for is 1 for alpha' );
    is( Lazysite::Paths::pool_front_door_for("$sites/other/html"), 0, 'and 0 for another docroot' );
}

# ===================================================================== the check
{
    my ( $rc, $out ) = sites_cmd( 'check', 'alpha' );
    unlike( $out, qr/pool engine: the site's own engine is missing/, 'lazysite-sites check does not refuse the site for want of its own engine' ) or diag $out;
    like( $out, qr/\[\s*ok\s*\] pool engine: the shared engine \(\Q$eng\E\)/, 'the check says the pool runs the shared engine' ) or diag $out;
}

# ===================================================================== a removed site
{
    my ( $rc, $out ) = sites_cmd( 'remove', 'beta' );
    is( $rc, 0, 'lazysite-sites remove beta exits 0' ) or diag $out;
    ok( wait_for( 'beta conf to go', 20, sub { !-e "$pools/beta.conf" } ), 'a removed site\'s pool conf is removed with it' );
    ok( -f "$pools/alpha.conf", 'and the other site\'s conf stays' );
}

# ===================================================================== a stale conf at the next start
{
    my $e = $ENTRY;
    kill 'TERM', $e;
    ok( wait_for( 'the entrypoint to stop', 40, sub { waitpid( $e, POSIX::WNOHANG() ) == $e } ), 'SIGTERM stops the container' );
    $ENTRY = undef;
    spit( "$pools/beta.conf", "DOCROOT=$sites/beta/html\nFRONT_DOOR=1\n" ); # beta is no longer listed
    unlink "$run/status/alpha";    # the old run's word is not this run's
    start_container();
    ok( wait_for( 'alpha to serve again', 60, sub { state_of('alpha') eq 'serving' } ), 'the container starts again' );
    ok( !-e "$pools/beta.conf", 'a stale conf for a site no longer listed is removed at start' );
    ok( -f "$pools/alpha.conf", 'and the listed site\'s conf is laid again' );
}

done_testing;
