#!/usr/bin/perl
# n987: THE PLAN PRUNE NEVER KEEPS AN ANSWER WAITING, ON ANY TRANSPORT.
#
# Running the prune after the reply in the same process was not enough. The warm-fork
# child (lib/Lazysite/WarmFork.pm) runs the endpoint with STDOUT on an in-memory scalar
# and sends it to the front door only when the endpoint RETURNS, so a prune after
# STDOUT->flush still delayed the whole answer on every pooled production site; and
# Apache's mod_cgi and fcgiwrap end a CGI response only when every holder of the script's
# stdout has closed it. The pass now runs in a detached process: a double fork, setsid,
# stdin/stdout on /dev/null, stderr on lazysite/logs/odoo-prune.log, every other inherited
# descriptor closed but the stamp's flock.
#
# The pass is made slow ON PURPOSE through LAZYSITE_ODOO_PRUNE_TEST_DELAY, a test double
# (a sleep, not load) read by the pass; the request carries it as an environment value.
#
#   warm-fork   the answer reaches the front door's side while the prune still runs
#   plain CGI   the script's stdout pipe reaches EOF while the prune still runs
#   no zombie   the pruning process is not a child of the process that served the request
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path);
use JSON::PP    qw(encode_json decode_json);
use Fcntl       qw(:flock);
use POSIX       qw(WNOHANG dup2);
use Socket      qw(AF_UNIX SOCK_STREAM sockaddr_un);
use Time::HiRes ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root env_passthrough time_scale);
use OdooTest   qw(oom_or_skip shop_ready bind quiet);

BEGIN { oom_or_skip() }
use OdooDaemonTest qw(oomd_site oomd_env oomd_start oomd_up wait_until);
use Lazysite::Odoo                          ();
use Lazysite::WarmFork::Wire                ();
use Lazysite::Daemon::Service::Oomd         ();
use Lazysite::Daemon::Service::OdooEndpoint ();

my $root  = repo_root();
# SM1610: the hold scales by TestHelper::time_scale (4 under Devel::Cover). A fixed 5 s
# hold was shorter than a covered request, so the prune had finished before the answer
# arrived and "still running" was never true.
#
# WHAT SHOWS THE ANSWER DID NOT WAIT IS THE ORDER, NOT THE CLOCK: at the moment the
# answer is complete the prune still holds its lock and the expired plan is still there.
# An answer that waited for the pass arrives after both are gone. An elapsed-time bound
# on top of that measured the host (3.23 s against 3 s on a slow build machine, with the
# prune still running), so there is none; the time is printed.
my $SCALE = time_scale();
my $DELAY = 5 * $SCALE > 30 ? 30 : 5 * $SCALE;    # seconds the test double holds the pass (the pass accepts at most 30)

my $SCRIPT = '/cgi-bin/lazysite-odoo.pl';
my ( $PLANS, $STAMP, $LOG, $SITE );

sub old_plan {
    my $id = join '', map { ( 0 .. 9, 'a' .. 'f' )[ rand 16 ] } 1 .. 32;
    make_path("$PLANS/$id");
    open my $fh, '>', "$PLANS/$id/meta.json" or die $!;
    print {$fh} encode_json( { created => time - ( $Lazysite::Odoo::PLAN_KEEP_DAYS + 2 ) * 86400 } );
    close $fh;
    return "$PLANS/$id";
}

sub lock_held {    # the stamp's flock is held by a running pass
    open my $fh, '<', $STAMP or return 0;
    return flock( $fh, LOCK_EX | LOCK_NB ) ? ( flock( $fh, LOCK_UN ) && 0 ) : 1;
}

sub wait_free {    # the prune ends within its hold; 20 s more, scaled by wait_until
    return wait_until( sub { -e $STAMP && !lock_held() }, 5 + 20 ) ? 1 : 0;
}

sub reset_stamp { unlink $STAMP }

sub prune_log { open my $fh, '<', $LOG or return ''; local $/; return scalar <$fh> // '' }

# ---- the plain-CGI and no-zombie site, in-process ------------------------------------
my ($d) = shop_ready();
bind( $d, id => 'list', operation => 'shop.products', modes => 'public', params => 'n=limit' );
$SITE  = $d;
$PLANS = Lazysite::Odoo::plans_dir();
$STAMP = Lazysite::Odoo::prune_stamp();
$LOG   = "$d/lazysite/logs/odoo-prune.log";
make_path($PLANS);

# CGI contract env for a request to the endpoint
sub cgi_env {
    my (%x) = @_;
    my %oom = map { $_ => $ENV{$_} } grep { defined $ENV{$_} }
        qw(PERL5LIB ODOO_OOM_PACK_DIRS ODOO_OOM_SHARE XDG_RUNTIME_DIR XDG_STATE_HOME XDG_CACHE_HOME);
    return (
        env_passthrough(), PATH => $ENV{PATH}, %oom,
        DOCUMENT_ROOT  => $SITE,
        REQUEST_METHOD => 'GET',
        QUERY_STRING   => 'binding=list',
        REQUEST_URI    => "$SCRIPT?binding=list",
        SCRIPT_NAME    => $SCRIPT,
        HTTP_HOST      => 'shop.example',
        REMOTE_ADDR    => '203.0.113.5',
        CONTENT_LENGTH => 0,
        %x,
    );
}

subtest 'plain CGI: the script\'s stdout reaches EOF while the prune still runs' => sub {
    reset_stamp();
    my $plan = old_plan();
    pipe( my $r, my $w ) or die $!;
    my $t0  = Time::HiRes::time();
    my $pid = fork() // die $!;
    if ( $pid == 0 ) {
        close $r;
        dup2( fileno $w, 1 ) or POSIX::_exit(126);
        open STDIN, '<', '/dev/null';
        %ENV = cgi_env( LAZYSITE_ODOO_PRUNE_TEST_DELAY => $DELAY );
        exec( $^X, "$root/lazysite-odoo.pl" ) or POSIX::_exit(127);
    }
    close $w;
    my $out = do { local $/; <$r> };    # EOF only when every holder has closed it
    my $took = Time::HiRes::time() - $t0;
    waitpid $pid, 0;
    like( $out, qr/\AStatus: \d{3}/, 'the endpoint answered (a binding call, which loads the engine; the pack is not on this CGI path, so the status is not the point)' ) or diag $out;
    note("the pipe reached EOF in ${took}s; the prune holds for ${DELAY}s");
    ok( -d $plan, 'the expired plan is still there when the answer is complete' );
    ok( lock_held(), 'and the prune is still running (it holds the stamp\'s lock)' );
    ok( wait_free(), 'the prune completes afterwards' );
    ok( !-d $plan, 'and removed the expired plan' );
    like( prune_log(), qr/the plan prune ran(?=.*removed=\d+)(?=.*ms=\d+)/, 'logging one line of its own, in its own file' );
};

# ---- no zombie: the pruning process is not this process's child ----------------------
require "$root/lazysite-odoo.pl";
sub hit {
    my (%o) = @_;
    my $out = '';
    {
        local %ENV = cgi_env(%o);
        local *STDIN;
        open STDIN, '<', \'' or die $!;
        local *STDOUT;
        open STDOUT, '>', \$out or die $!;
        quiet( sub { main::main() } );
    }
    return $out;
}

subtest 'no zombie: the pruning process is not a child of the one that served the request' => sub {
    reset_stamp();
    my $plan = old_plan();
    my $out  = hit( LAZYSITE_ODOO_PRUNE_TEST_DELAY => $DELAY );
    like( $out, qr/\AStatus: 200/, 'the request was answered' );
    ok( lock_held(), 'the prune is running as the request returns' );
    is( waitpid( -1, WNOHANG ), -1, 'and this process has no child, running or left to be reaped' );
    ok( wait_free(), 'it completes on its own' );
    is( waitpid( -1, WNOHANG ), -1, 'and still none after it' );
    ok( !-d $plan, 'having removed the plan' );
};

# ---- the warm-fork path, as the pool serves it ----------------------------------------
subtest 'warm-fork: the answer arrives while the prune is still running' => sub {
    oomd_env();
    my $wd = oomd_site();
    local $Lazysite::Odoo::DOCROOT = $wd;
    my $wplans = Lazysite::Odoo::plans_dir();
    my $wstamp = Lazysite::Odoo::prune_stamp();
    make_path($wplans);
    my $oomd = oomd_start( sub { Lazysite::Daemon::Service::Oomd::run( docroot => $wd ) } );
    ok( wait_until( sub { oomd_up($wd) }, 30, $oomd ), 'oomd is up' ) or return;
    no warnings 'once';
    local $Lazysite::Daemon::Service::OdooEndpoint::SCRIPT = "$root/lazysite-odoo.pl";
    my ($sock) = Lazysite::WarmFork::Wire::socket_for( "$wd/lazysite", 'lazysite-odoo.pl' );
    my $up = sub {
        return 0 unless -S $sock;
        socket( my $s, AF_UNIX, SOCK_STREAM, 0 ) or return 0;
        return connect( $s, sockaddr_un($sock) ) ? 1 : 0;
    };
    my $warm = oomd_start( sub { Lazysite::Daemon::Service::OdooEndpoint::run( docroot => $wd ) } );
    ok( wait_until( $up, 30 ), 'the warm-fork parent is up' ) or return;

    my $id = join '', map { ( 0 .. 9, 'a' .. 'f' )[ rand 16 ] } 1 .. 32;
    make_path("$wplans/$id");
    open my $mf, '>', "$wplans/$id/meta.json" or die $!;
    print {$mf} encode_json( { created => time - ( $Lazysite::Odoo::PLAN_KEEP_DAYS + 2 ) * 86400 } );
    close $mf;
    unlink $wstamp;

    my %oom = map { $_ => $ENV{$_} } grep { defined $ENV{$_} }
        qw(PERL5LIB ODOO_OOM_PACK_DIRS ODOO_OOM_SHARE XDG_RUNTIME_DIR XDG_STATE_HOME XDG_CACHE_HOME);
    my %params = ( %oom,
        REQUEST_METHOD => 'GET', CONTENT_LENGTH => 0, CONTENT_TYPE => 'application/json',
        REMOTE_ADDR => '198.51.100.1', HTTP_HOST => 'site.test', DOCUMENT_ROOT => $wd,
        SCRIPT_NAME => $SCRIPT, REDIRECT_URL => $SCRIPT, REQUEST_URI => "$SCRIPT?csrf=1",
        QUERY_STRING => 'csrf=1', LAZYSITE_ODOO_PRUNE_TEST_DELAY => $DELAY );
    my $t0  = Time::HiRes::time();
    my $res = Lazysite::WarmFork::Wire::request( $sock, \%params, undef, timeout => 30 * $SCALE );
    my $took = Time::HiRes::time() - $t0;
    like( $res->{out} // '', qr/\AStatus: 200/, 'the warm-fork child answered' ) or diag $res->{out};
    note("the answer took ${took}s; the prune holds for ${DELAY}s");
    ok( -d "$wplans/$id", 'the expired plan is still there when the answer is in' );
    my $held = do { open my $fh, '<', $wstamp or die "no stamp: $!"; flock( $fh, LOCK_EX | LOCK_NB ) ? 0 : 1 };
    ok( $held, 'and the prune is still running' );
    my $free = wait_until(
        sub {
            open my $fh, '<', $wstamp or return 0;
            return flock( $fh, LOCK_EX | LOCK_NB ) ? 1 : 0;
        },
        5 + 20
    );
    ok( $free, 'the prune completes afterwards' );
    ok( !-d "$wplans/$id", 'and removed the expired plan' );
    my $log = do { open my $lf, '<', "$wd/lazysite/logs/odoo-prune.log" or die "no prune log: $!"; local $/; <$lf> };
    like( $log, qr/the plan prune ran(?=.*removed=\d+)(?=.*ms=\d+)/, 'in its own log, with its duration' );
};

done_testing;
