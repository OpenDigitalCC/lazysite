#!/usr/bin/perl
# SM1530 (n917): A POOL STOPS IN BOUNDED TIME.
#
# FCGI::ProcManager's TERM handler (pm_die) waits for its workers in a loop that
# ends only when its table of them is empty. A group TERM - what `systemctl stop`
# sends to the whole control group - kills the workers and the manager together;
# the manager's own wait() can reap the first worker just before the handler runs,
# so that worker is never deleted from the table, wait() then fails with ECHILD for
# ever, and the manager spins at full CPU until the module's 60 s alarm (never, if
# SIGALRM was blocked when the pool started). About one stop in four did this with 2
# workers, so ONE stop proves nothing: this starts a real pool as the launcher does
# (t/tools/790's start_real_pool), with workers, and stops it with a group TERM
# many times, timing each. Every wait is bounded and every pool is killed on every
# path, including the END block.
#
# Against the old code about a quarter of the stops outlast the limit, so 25 runs
# fail it with a probability of 99.8 %.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path remove_tree);
use File::Copy ();
use POSIX ();
use Cwd ();
use Time::HiRes qw(time sleep);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

plan skip_all => 'the perl FCGI module is not installed, so no real pool can run'
    unless eval { require FCGI; require FCGI::ProcManager; 1 };
plan skip_all => 'no /proc: the pool\'s workers cannot be counted' unless -r "/proc/$$/stat";
plan skip_all => 'running as root - the launcher would try to drop to a user' if $> == 0;

my $root    = repo_root();
my $T       = Cwd::realpath( site_tempdir() );
my $RUNS    = 25;
my $WORKERS = 2;
my $LIMIT   = 3;    # seconds a stop may take; the unit's TimeoutStopSec is 5

my $OWNER = $$;
my %live;
sub slurp { open my $fh, '<', $_[0] or return ''; local $/; my $s = <$fh>; close $fh; return $s }

sub children_of {
    my $p = shift;
    my @k;
    for my $f ( glob '/proc/[0-9]*/stat' ) {
        my $s = slurp($f);
        push @k, $1 if $s =~ /^(\d+) \(.*\) \S (\d+) / && $2 == $p;
    }
    return @k;
}

sub start_pool {
    my ($n) = @_;
    my $dir    = "$T/r$n";
    my $doc    = "$dir/doc";
    my $engine = "$dir/engine";
    my $sock   = "$dir/p.sock";
    make_path( "$engine/tools", "$doc/lazysite" );
    File::Copy::copy( "$root/tools/lazysite-pool.pl", "$engine/tools/lazysite-pool.pl" );
    chmod 0755, "$engine/tools/lazysite-pool.pl";
    File::Copy::copy( "$root/tools/pool-limits.defaults", "$engine/tools/pool-limits.defaults" );    # the launcher's defaults go where it goes (n974)
    symlink( "$root/lib",                   "$engine/lib" );
    symlink( "$root/lazysite-processor.pl", "$engine/lazysite-processor.pl" );
    symlink( "$root/lazysite-processor",    "$engine/lazysite-processor" );
    open my $m, '>', "$engine/SHARED-ENGINE" or die "mark: $!";
    close $m;
    my $pid = fork() // TestHelper::cannot_run("fork: $!");
    if ( !$pid ) {
        local %ENV = ( PATH => $ENV{PATH}, DOCROOT => $doc, USER => scalar( getpwuid($<) ), WORKERS => $WORKERS,
            MAX_REQUESTS => 500, CGIBIN => $root, SOCKET => $sock );
        open STDOUT, '>', "$dir/pool.out" or exit 127;
        open STDERR, '>&', \*STDOUT or exit 127;
        setpgrp( 0, 0 );
        POSIX::close($_) for 3 .. 255;
        exec( $^X, "$engine/tools/lazysite-pool.pl", '--instance', 'probe', '--socket', $sock, '--run-dir', $dir ) or exit 127;
    }
    $live{$pid} = 1;
    for ( 1 .. 200 ) { last if -S $sock; sleep 0.05 }
    return ( $pid, $dir );
}

# Sweep: KILL the whole group (ours, made by setpgrp) and reap the leader, bounded.
sub kill_pool {
    my $pid = shift;
    delete $live{$pid};
    kill 'KILL', -$pid;
    for ( 1 .. 100 ) {
        my $k = waitpid( $pid, POSIX::WNOHANG() );
        last if $k == $pid || $k < 0;
        sleep 0.05;
    }
    return;
}

END { kill_pool($_) for grep { $OWNER == $$ } keys %live }

my ( @slow, @times, $not_started );
for my $n ( 1 .. $RUNS ) {
    my ( $pid, $dir ) = start_pool($n);
    my @k;
    for ( 1 .. 200 ) { @k = children_of($pid); last if @k >= $WORKERS; sleep 0.05 }
    if ( @k < $WORKERS ) {
        $not_started++;
        diag( "run $n: the pool did not start $WORKERS workers: " . slurp("$dir/pool.out") );
        kill_pool($pid);
        next;
    }
    my $t0 = time;
    kill 'TERM', -$pid;
    my $gone = 0;
    while ( time - $t0 < $LIMIT + 3 ) {
        my $k = waitpid( $pid, POSIX::WNOHANG() );
        if ( $k == $pid || $k < 0 ) { $gone = 1; last }
        sleep 0.02;
    }
    my $took = time - $t0;
    push @times, $took;
    push @slow, sprintf( 'run %d: %s after %.2f s', $n, $gone ? 'stopped' : 'still running', $took ) if !$gone || $took > $LIMIT;
    kill_pool($pid);
    remove_tree("$T/r$n") unless !$gone;
}

ok( !$not_started, "all $RUNS pools started their $WORKERS workers" );
is( scalar(@times), $RUNS, "and $RUNS stops were timed" );
is( scalar(@slow), 0, "every group TERM stopped the pool within $LIMIT s" )
    or diag( join "\n", @slow );
if (@times) {
    my ($max) = sort { $b <=> $a } @times;
    diag( sprintf( 'slowest stop: %.2f s over %d runs', $max, scalar @times ) );
}

# The units bound what is left: a stop that does not finish is killed in seconds, and the unit
# keeps Restart=always (a stop the operator asks for is not restarted by it).
for my $u ( 'installers/systemd/lazysite@.service', 'debian/lazysite@.service' ) {
    my $s = slurp("$root/$u");
    like( $s, qr/^TimeoutStopSec=([1-9]|10)$/m, "$u: TimeoutStopSec is at most 10 s" );
    like( $s, qr/^Restart=always$/m,            "$u: and Restart=always is kept" );
}

done_testing();
