#!/usr/bin/perl
# SM1614: THE THROTTLE WARNING DOES NOT FIRE JUST AFTER THE POOL STARTS.
#
# The cgroup counters start with the pool, and every rollout restarts it and clears the rendered
# pages, so its first minutes are busy; the check read them as a throttled pool and warned "raise
# CPU_QUOTA" after every rollout. Now the CPU-throttle finding waits for THROTTLE_MIN_SECONDS (one
# setting, in tools/pool-limits.defaults, default 300): a pool up for less says it is too new to
# judge, as information and not a warning; one up long enough with the same counters warns. The
# pool's age is the uptime less systemd's ActiveEnterTimestampMonotonic. systemctl is a stub and the
# uptime and cgroup are fixtures: no systemd, no root.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd site_tempdir);

my $root   = repo_root();
my $script = "$root/tools/lazysite-check.pl";

sub spew {
    my ( $path, $text ) = @_;
    make_path( $path =~ m{\A(.*)/[^/]+\z} ? $1 : '.' );
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh or die "$path: $!";
}

my $doc = site_tempdir();
make_path("$doc/lazysite");
spew( "$doc/lazysite/lazysite.conf", "site_name: T\n" );
my $pools = tempdir( CLEANUP => 1 );
spew( "$pools/mine.example.conf", "DOCROOT=$doc\nCPU_QUOTA=100%\nMEMORY_MAX=768M\nRELAY_NICE=10\n" );
my $dropins = tempdir( CLEANUP => 1 );
my $bin     = tempdir( CLEANUP => 1 );
my $cg      = tempdir( CLEANUP => 1 );

spew( "$bin/systemctl", "#!/bin/sh\n[ -f \"\$LZ_STUB_SHOW\" ] && cat \"\$LZ_STUB_SHOW\"\nexit 0\n" );
chmod 0755, "$bin/systemctl";
my $show   = "$bin/show.txt";
my $uptime = "$bin/uptime";

# The system has been up 10000 s; the pool entered the active state $age seconds ago ($age undef: no stamp).
sub pool_age {
    my ($age) = @_;
    spew( $uptime, "10000.00 40000.00\n" );
    my $mono = defined $age ? ( 10000 - $age ) * 1_000_000 : 0;
    spew( $show, "LoadState=loaded\nControlGroup=/system.slice/system-lazysite.slice/lazysite\@mine.example.service\nNRestarts=0\nResult=success\nExecMainStatus=0\nActiveEnterTimestampMonotonic=$mono\n" );
}
sub counters {    # 17 of 70 periods throttled (24%), as on edge; $kill memory kills
    my ($kill) = @_;
    spew( "$cg/cpu.stat",      "nr_periods 70\nnr_throttled 17\nthrottled_usec 900000\n" );
    spew( "$cg/memory.events", "low 0\nhigh 0\nmax 0\noom 0\noom_kill " . ( $kill // 0 ) . "\noom_group_kill 0\n" );
    spew( "$cg/memory.peak",   "315621376\n" );
}
sub check {
    my ( $tool, %env ) = @_;
    local $ENV{LAZYSITE_POOLS_DIR}       = $pools;
    local $ENV{LAZYSITE_DROPIN_DIR}      = "$dropins/none";
    local $ENV{LAZYSITE_POOL_CGROUP_DIR} = $cg;
    local $ENV{LAZYSITE_PROC_UPTIME}     = $uptime;
    local $ENV{PATH}                     = "$bin:$ENV{PATH}";
    local $ENV{LZ_STUB_SHOW}             = $show;
    local $ENV{PERL5LIB}                 = "$root/lib";
    local @ENV{ keys %env } = values %env if %env;
    return run_cmd( $^X, $tool // $script, '--docroot', $doc );
}

counters(0);

# --- a pool started seconds ago, throttled counters: no warning, said to be too new -------------------
pool_age(40);
my $out = check();
unlike( $out, qr/\[ warn \] pool limits/, 'a pool up 40 s with 17 of 70 periods throttled: no warning' );
unlike( $out, qr/raise CPU_QUOTA/, 'and no "raise CPU_QUOTA"' );
like( $out, qr/\[  ok  \] pool limits: .*; no memory limit met; CPU throttling not judged yet: the pool is too new to judge it \(up 40s, judged after THROTTLE_MIN_SECONDS=300; so far throttled in 17 of 70 periods\)/, 'the line says no memory limit met and CPU throttling is not judged yet, with the age, the setting and the counters' );
unlike( $out, qr/pool has met no limit/, 'and does not say the pool has met no limit' );

# --- the same counters on a pool up long enough: the warning -------------------------------------------
pool_age(400);
$out = check();
like( $out, qr/\[ warn \] pool limits: .*the pool was CPU-throttled in 17 of 70 periods \(24%, over the 5% threshold; throttled_usec 900000\): raise CPU_QUOTA/, 'a pool up 400 s with the same counters: the throttle WARN' );
unlike( $out, qr/too new to judge/, 'and no too-new note' );

# --- the edge of the default ---------------------------------------------------------------------------------
pool_age(299);
like( check(), qr/too new to judge it \(up 299s/, '299 s is under the default 300' );
pool_age(300);
like( check(), qr/\[ warn \] pool limits: .*CPU-throttled/, '300 s is judged' );

# --- no stamp from systemd: judged as before ----------------------------------------------------------
pool_age(undef);
like( check(), qr/\[ warn \] pool limits: .*CPU-throttled/, 'systemd gives no start time: the finding is not withheld' );

# --- a memory kill is not made to wait -------------------------------------------------------------------------
counters(2);
pool_age(10);
$out = check();
like( $out, qr/\[ warn \] pool limits: .*the kernel killed the pool 2 times/, 'a kill on a pool up 10 s is still a WARN' );
unlike( $out, qr/CPU-throttled/, 'while the throttle finding waits' );
counters(0);

# --- the setting: one, named, in tools/pool-limits.defaults -----------------------------------------------------
open my $df, '<', "$root/tools/pool-limits.defaults" or die $!;
my $defaults = do { local $/; <$df> };
close $df;
like( $defaults, qr/^THROTTLE_MIN_SECONDS=300$/m, 'the default is 300 seconds in the defaults file' );

my $t = tempdir( CLEANUP => 1 );
make_path("$t/tools");
spew( "$t/tools/lazysite-check.pl", do { open my $in, '<', $script or die $!; local $/; <$in> } );
( my $d60 = $defaults ) =~ s/^THROTTLE_MIN_SECONDS=300$/THROTTLE_MIN_SECONDS=60/m;
spew( "$t/tools/pool-limits.defaults", $d60 );
symlink( "$root/lib", "$t/lib" ) or die $!;
pool_age(100);
like( check("$t/tools/lazysite-check.pl"), qr/\[ warn \] pool limits: .*CPU-throttled/, 'THROTTLE_MIN_SECONDS=60: a pool up 100 s is judged' );
pool_age(30);
like( check("$t/tools/lazysite-check.pl"), qr/too new to judge it \(up 30s, judged after THROTTLE_MIN_SECONDS=60/, 'and one up 30 s is not' );
( my $nokey = $defaults ) =~ s/^THROTTLE_MIN_SECONDS=300\n//m;
spew( "$t/tools/pool-limits.defaults", $nokey );
pool_age(100);
like( check("$t/tools/lazysite-check.pl"), qr/too new to judge it \(up 100s, judged after THROTTLE_MIN_SECONDS=300/, 'the key absent from the defaults file: the built-in 300' );

# --- the docs ---------------------------------------------------------------------------------------------------
open my $op, '<', "$root/docs/OPERATOR.md" or die $!;
my $operator = do { local $/; <$op> };
close $op;
like( $operator, qr/systemctl show -p ControlGroup lazysite\@DOMAIN\.service/, 'OPERATOR.md says how to find the unit\'s cgroup' );
unlike( $operator, qr{/sys/fs/cgroup/system\.slice/lazysite\@}, 'and names no fixed cgroup path' );
like( $operator, qr/THROTTLE_MIN_SECONDS/, 'and documents the setting' );

done_testing();
