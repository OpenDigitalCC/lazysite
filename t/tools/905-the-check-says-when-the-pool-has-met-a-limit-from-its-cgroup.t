#!/usr/bin/perl
# n972 / SM1512 R2, ruling 365: THE SITE SAYS WHEN IT MEETS A LIMIT.
#
# On a systemd host `lazysite check` reads the pool's cgroup (cpu.stat, memory.events, memory.peak) and
# puts what it finds on the "pool limits:" line: nothing met is an OK with the numbers; an oom_kill or a
# `max` event is a WARN naming the count and MEMORY_MAX; CPU throttling in more than 5% of periods is a
# WARN naming CPU_QUOTA; a cgroup that cannot be read says so. The counters are read and never reset.
# The cgroup is a fixture directory (LAZYSITE_POOL_CGROUP_DIR): no systemd, no root, no load.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd site_tempdir);

my $root   = repo_root();
my $script = "$root/tools/lazysite-check.pl";

my $doc = site_tempdir();
make_path("$doc/lazysite/auth");
open my $cf, '>', "$doc/lazysite/lazysite.conf" or die $!;
print {$cf} "site_name: T\n";
close $cf;

my $pools   = tempdir( CLEANUP => 1 );
my $dropins = tempdir( CLEANUP => 1 );    # empty: the drop-in is not what this test is about
my $cg      = tempdir( CLEANUP => 1 );
open my $pc, '>', "$pools/mine.example.conf" or die $!;
print {$pc} "DOCROOT=$doc\nCPU_QUOTA=100%\nMEMORY_MAX=768M\nRELAY_NICE=10\n";
close $pc;

sub put {
    my ( $name, $text ) = @_;
    open my $fh, '>', "$cg/$name" or die $!;
    print {$fh} $text;
    close $fh;
}
sub clear { unlink "$cg/$_" for qw(cpu.stat memory.events memory.peak) }
sub stat_file {
    my ( $periods, $throttled, $usec ) = @_;
    put( 'cpu.stat', "usage_usec 5000000\nuser_usec 4000000\nsystem_usec 1000000\nnr_periods $periods\nnr_throttled $throttled\nthrottled_usec $usec\nnr_bursts 0\nburst_usec 0\n" );
}
sub events_file {
    my (%e) = @_;
    my %d = ( low => 0, high => 0, max => 0, oom => 0, oom_kill => 0, oom_group_kill => 0, %e );
    put( 'memory.events', join '', map {"$_ $d{$_}\n"} qw(low high max oom oom_kill oom_group_kill) );
}
sub check {
    local $ENV{LAZYSITE_POOLS_DIR}       = $pools;
    local $ENV{LAZYSITE_DROPIN_DIR}      = "$dropins/none";    # no such directory: not compared
    local $ENV{LAZYSITE_POOL_CGROUP_DIR} = $cg;
    return run_cmd( $^X, $script, '--docroot', $doc );
}
sub snapshot { return join "\n", map { my $f = $_; open my $h, '<', "$cg/$f" or next; local $/; "$f:" . <$h> } qw(cpu.stat memory.events memory.peak) }

# --- nothing met ---------------------------------------------------------------------------
stat_file( 1000, 0, 0 );
events_file();
put( 'memory.peak', "315621376\n" );
my $out = check();
like( $out, qr/\[  ok  \] pool limits: CPUQuota=100%, MemoryMax=768M, RELAY_NICE=10;? .*the pool has met no limit \(throttled in 0 of 1000 periods, peak memory 301M\)/s, 'no event: an ok line with the values in force and the numbers' );
unlike( $out, qr/\[ warn \] pool limits/, 'and no warning' );

# --- memory.high reached: the kernel reclaimed; that is the point of it, not a warning --------
events_file( high => 7 );
$out = check();
like( $out, qr/\[  ok  \] pool limits: .*memory\.high reached 7 times/, 'memory.high events are shown, not warned' );

# --- oom_kill --------------------------------------------------------------------------------
events_file( max => 3, oom => 2, oom_kill => 2, oom_group_kill => 5 );    # the group counter is not added to the kill count
$out = check();
like( $out, qr/\[ warn \] pool limits: .*the kernel killed the pool 2 times for reaching its memory limit \(memory\.events kill counter\): raise MEMORY_MAX/, 'an oom_kill: a WARN naming the count and MEMORY_MAX' );
like( $out, qr/the pool reached its hard memory limit 3 times \(memory\.events max\): raise MEMORY_MAX/, 'with the max count' );
like( $out, qr/raise the key named above in the pool conf mine\.example\.conf and deploy the site again/, 'and what to do' );
events_file( oom_kill => 1 );
like( check(), qr/killed the pool 1 time for reaching/, 'one is singular' );

# --- max alone ----------------------------------------------------------------------------------
events_file( max => 4 );
$out = check();
like( $out, qr/\[ warn \] pool limits: .*the pool reached its hard memory limit 4 times \(memory\.events max\): raise MEMORY_MAX/, 'a max event alone is a WARN' );
unlike( $out, qr/the kernel killed/, 'with no kill claimed' );

# --- throttled ----------------------------------------------------------------------------------
events_file();
stat_file( 1000, 51, 1234567 );
$out = check();
like( $out, qr/\[ warn \] pool limits: .*the pool was CPU-throttled in 51 of 1000 periods \(5%, over the 5% threshold; throttled_usec 1234567\): raise CPU_QUOTA/, 'throttled in over 5% of periods: a WARN naming CPU_QUOTA' );
stat_file( 1000, 50, 1234567 );
$out = check();
unlike( $out, qr/\[ warn \] pool limits/, 'exactly 5% is not over it' );
like( $out, qr/throttled in 50 of 1000 periods/, 'and is shown' );
stat_file( 0, 0, 0 );
unlike( check(), qr/\[ warn \] pool limits/, 'no periods yet: no division, no warning' );

# --- the counters are read, never reset ---------------------------------------------------------
stat_file( 1000, 600, 99 );
events_file( max => 9, oom_kill => 9 );
my $before = snapshot();
check();
check();
is( snapshot(), $before, 'the cgroup files are exactly as they were after two checks' );

# --- both kinds at once --------------------------------------------------------------------------
$out = check();
like( $out, qr/kill counter\): raise MEMORY_MAX.*raise CPU_QUOTA/s, 'a kill and throttling are both named, on the one line' );

# --- unreadable ------------------------------------------------------------------------------------
clear();
$out = check();
like( $out, qr/\[  ok  \] pool limits: .*the pool's cgroup numbers were not readable \(\Q$cg\E\), so whether it has met a limit is not known/, 'no files: said not readable, not "no events"' );
unlike( $out, qr/the pool has met no limit/, 'and not claimed clean' );
{
    local $ENV{LAZYSITE_POOLS_DIR}       = $pools;
    local $ENV{LAZYSITE_DROPIN_DIR}      = "$dropins/none";
    local $ENV{LAZYSITE_POOL_CGROUP_DIR} = "$cg/absent";
    like( run_cmd( $^X, $script, '--docroot', $doc ), qr/not readable \(\Q$cg\E\/absent\)/, 'a cgroup directory that is not there: the same' );
}

# --- a partly readable cgroup (no memory.peak on an older kernel) ------------------------------------
stat_file( 100, 0, 0 );
events_file();
$out = check();
like( $out, qr/the pool has met no limit \(throttled in 0 of 100 periods\)/, 'without memory.peak the rest is still read' );

done_testing;
