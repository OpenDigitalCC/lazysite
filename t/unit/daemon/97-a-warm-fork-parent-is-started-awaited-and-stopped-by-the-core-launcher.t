#!/usr/bin/perl
# SM1576 (step 2): THE LAUNCHER OF A WARM-FORK PARENT IS CORE'S, AND NAMES NO ENDPOINT.
#
# Lazysite::WarmFork::Launch holds what starting the program takes - the endpoint's
# script, the docroot, the socket, the modules to preload and more arguments - so
# the supervisor's service and the dev server's --pool start a parent the same way.
# Held here against the REAL program (lib/Lazysite/WarmFork.pm, in a fresh perl)
# and a probe endpoint in a temporary tree, on a local socket only:
#   - start returns a pid and a reader; the parent says it is ready; a call is
#     answered by a fresh child of it; stop ends it and reports a clean end
#   - a start with a missing argument returns nothing and starts no process
#   - a script that is not there ends the program at once: wait_ready is 0 and
#     reaps it (no process is left), and an abort that is true ends the wait early
#   - the service that uses it (Lazysite::Daemon::Service::OdooEndpoint) calls it
#     and no longer carries a copy of the start, the wait or the stop
# Every process started is stopped by pid, on every path, the END block included.
# SM1610: every bound on a wait is scaled by TestHelper::time_scale() (4 under
# Devel::Cover, where a perl starts several times slower); each wait ends on the
# event it asserts, never on a pause.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use POSIX      ();
use Time::HiRes ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root site_tempdir time_scale);
use Lazysite::WarmFork::Wire   ();
use Lazysite::WarmFork::Launch ();

my $root = repo_root();
( my $base = site_tempdir() ) =~ s{/public_html\z}{};
make_path("$base/docroot");
make_path("$base/run");
my $sock = "$base/run/probe.sock";

my @STARTED;
END { for (@STARTED) { kill 'KILL', $_ if kill 0, $_ } }

sub spit {
    my ( $p, $t ) = @_;
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $t;
    close $fh;
    return;
}

my $probe = "$base/lazysite-probe.pl";
spit( $probe, <<'PERL' );
#!/usr/bin/perl
use strict;
use warnings;
exit main() if !caller;
sub main {
    binmode STDOUT;
    print "Status: 200 OK\r\nContent-Type: text/plain\r\n\r\n";
    print "pid=$$ ppid=" . getppid() . "\n";
    return 0;
}
1;
PERL

sub answers {
    my $r = Lazysite::WarmFork::Wire::request( $sock, { REQUEST_METHOD => 'GET' }, '', timeout => 5 * time_scale() );
    return $r;
}

# --- a start with a missing argument starts nothing -----------------------------
for my $missing (qw(docroot script socket)) {
    my %a = ( docroot => "$base/docroot", script => $probe, socket => $sock );
    delete $a{$missing};
    my @r = Lazysite::WarmFork::Launch::start(%a);
    is( scalar @r, 0, "no $missing: start returns nothing" );
}

# --- the real program, started, awaited, asked and stopped ------------------------
my ( $pid, $rd ) = Lazysite::WarmFork::Launch::start( docroot => "$base/docroot", script => $probe, socket => $sock,
    args => [ '--check-every', 1, '--settle', 1 ] );
ok( $pid, 'start returns the parent\'s pid' ) or TestHelper::cannot_run('the launcher did not start a process');
push @STARTED, $pid;
ok( $rd, '...and a reader on its output' );
ok( Lazysite::WarmFork::Launch::wait_ready( $pid, $rd, undef, wait => 30 * time_scale() ), 'the parent says it is ready' )
    or TestHelper::cannot_run('the warm-fork parent did not say it was ready');
ok( -S $sock, 'its socket exists' );
{
    my $r = answers();
    ok( $r->{complete}, 'a call is answered' ) or diag explain $r;
    my ( $cpid, $cppid ) = ( $r->{out} // '' ) =~ /pid=(\d+) ppid=(\d+)/;
    is( $cppid, $pid, 'by a child of the parent the launcher started' );
    isnt( $cpid, $pid, '...which is not the parent itself' );
}
is( Lazysite::WarmFork::Launch::stop( $pid, wait => 10 * time_scale() ), 1, 'stop ends the parent on TERM and says so' );
ok( !kill( 0, $pid ), '...and the process is gone' );

# --- a script that is not there ----------------------------------------------------
{
    my ( $p, $r ) = Lazysite::WarmFork::Launch::start( docroot => "$base/docroot", script => "$base/lazysite-absent.pl", socket => "$base/run/absent.sock" );
    ok( $p, 'a start for a missing script still makes the process' );
    push @STARTED, $p if $p;
    my $t0 = Time::HiRes::time();
    is( Lazysite::WarmFork::Launch::wait_ready( $p, $r, undef, wait => 20 * time_scale() ), 0, 'wait_ready is 0 for a program that ends before it is ready' );
    cmp_ok( Time::HiRes::time() - $t0, '<', 15 * time_scale(), '...promptly, not at the end of the wait' );
    waitpid( $p, 0 );    # the caller reaps what ended on its own
    ok( !kill( 0, $p ), '...and no process is left' );
}

# --- an abort that is true ends the wait ----------------------------------------------
{
    my ( $p, $r ) = Lazysite::WarmFork::Launch::start( docroot => "$base/docroot", script => $probe, socket => "$base/run/abort.sock",
        args => [ '--check-every', 1, '--settle', 1 ] );
    push @STARTED, $p if $p;
    is( Lazysite::WarmFork::Launch::wait_ready( $p, $r, sub { 1 }, wait => 20 * time_scale() ), 0, 'an abort that is true ends the wait with 0' );
    Lazysite::WarmFork::Launch::stop($p);
    ok( !kill( 0, $p ), '...and the parent is stopped by its pid' );
}

# --- the service that used to carry the code now calls it ----------------------------------
{
    my $svc = "$root/extensions/odoo/lib/Lazysite/Daemon/Service/OdooEndpoint.pm";
    open my $fh, '<', $svc or die "$svc: $!";
    my $src = do { local $/; <$fh> };
    close $fh;
    like( $src, qr/Lazysite::WarmFork::Launch::start\(/,      'the service starts the parent through the launcher' );
    like( $src, qr/Lazysite::WarmFork::Launch::wait_ready\(/, '...awaits it through the launcher' );
    like( $src, qr/Lazysite::WarmFork::Launch::stop\(/,       '...and stops it through the launcher' );
    unlike( $src, qr/^sub (?:_start|_wait_ready|_stop|_program)\b/m, 'and holds no copy of the start, the wait or the stop' );
}

done_testing;
