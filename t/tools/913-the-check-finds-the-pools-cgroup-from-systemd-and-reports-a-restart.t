#!/usr/bin/perl
# n976 / SM1512 R2, from the Hestia lab of 3 December 2026: THE CHECK READS THE POOL'S REAL CGROUP
# AND SEES A KILL THAT A RESTART HID.
#
# systemd puts a template's instances in system.slice/system-lazysite.slice/, not system.slice/, so
# the old fixed path was never readable; and a memory kill restarts the unit into a new cgroup whose
# memory.events starts again from 0. Now: the cgroup is where `systemctl show` says (ControlGroup),
# else system-lazysite.slice, else the old path; LAZYSITE_POOL_CGROUP_DIR overrides all; and
# NRestarts > 0 or Result=oom-kill is a WARN. systemctl is a stub on PATH; the cgroup root is a
# fixture directory (LAZYSITE_CGROUP_ROOT): no systemd, no root, no load.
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
my $dropins = tempdir( CLEANUP => 1 );
my $cgroot  = tempdir( CLEANUP => 1 );
my $bin     = tempdir( CLEANUP => 1 );
my $nosys   = tempdir( CLEANUP => 1 );    # a PATH directory with no systemctl
open my $pc, '>', "$pools/mine.example.conf" or die $!;
print {$pc} "DOCROOT=$doc\nCPU_QUOTA=100%\nMEMORY_MAX=768M\nRELAY_NICE=10\n";
close $pc;

# The stub: prints the file named by LZ_STUB_SHOW (nothing when it is absent) and logs its arguments.
open my $sh, '>', "$bin/systemctl" or die $!;
print {$sh} <<'STUB';
#!/bin/sh
echo "$*" >> "$LZ_STUB_LOG"
[ -f "$LZ_STUB_SHOW" ] && cat "$LZ_STUB_SHOW"
exit 0
STUB
close $sh;
chmod 0755, "$bin/systemctl";

my $show = "$bin/show.txt";
my $log  = "$bin/calls.log";

sub put_file {
    my ( $file, $text ) = @_;
    make_path( $file =~ m{\A(.*)/[^/]+\z} ? $1 : '.' );
    open my $fh, '>', $file or die $!;
    print {$fh} $text;
    close $fh;
}
sub cgroup_at {    # a pool cgroup with the given kill count, under the fixture root
    my ( $rel, $kill ) = @_;
    put_file( "$cgroot$rel/cpu.stat",      "nr_periods 1000\nnr_throttled 0\nthrottled_usec 0\n" );
    put_file( "$cgroot$rel/memory.events", "low 0\nhigh 0\nmax 0\noom 0\noom_kill $kill\noom_group_kill 0\n" );
    put_file( "$cgroot$rel/memory.peak",   "315621376\n" );
}
sub unit_says {
    my (%v) = @_;
    my %d = ( LoadState => 'loaded', ControlGroup => '/system.slice/system-lazysite.slice/lazysite@mine.example.service', NRestarts => 0, Result => 'success', ExecMainStatus => 0, %v );
    put_file( $show, join '', map {"$_=$d{$_}\n"} qw(LoadState ControlGroup NRestarts Result ExecMainStatus) );
}
sub clear_cgroups { system( 'rm', '-rf', "$cgroot/system.slice", "$cgroot/elsewhere" ) }
sub check {
    my (%env) = @_;
    local $ENV{LAZYSITE_POOLS_DIR}  = $pools;
    local $ENV{LAZYSITE_DROPIN_DIR} = "$dropins/none";
    local $ENV{LAZYSITE_CGROUP_ROOT} = $cgroot;
    local $ENV{PATH}                 = "$bin:$ENV{PATH}";
    local $ENV{LZ_STUB_SHOW}         = $show;
    local $ENV{LZ_STUB_LOG}          = $log;
    delete local $ENV{LAZYSITE_POOL_CGROUP_DIR};
    local @ENV{ keys %env } = values %env if %env;
    unlink $log;
    return run_cmd( $^X, $script, '--docroot', $doc );
}

# --- the template slice: the path systemd names ---------------------------------------------------
my $slice = '/system.slice/system-lazysite.slice/lazysite@mine.example.service';
cgroup_at( $slice, 3 );
unit_says();
my $out = check();
like( $out, qr/\[ warn \] pool limits: .*the kernel killed the pool 3 times/, 'the cgroup at the template slice path is read (its kill counter is reported)' );
unlike( $out, qr/not readable/, 'and is readable' );
open my $lg, '<', $log or die "no stub log: $!";
my $calls = do { local $/; <$lg> };
close $lg;
like( $calls, qr/show .*lazysite\@mine\.example\.service/, 'systemctl was asked about the instance' );

# --- the cgroup systemd names is used, wherever it is ----------------------------------------------
clear_cgroups();
cgroup_at( '/elsewhere/named/by/systemd', 2 );
unit_says( ControlGroup => '/elsewhere/named/by/systemd' );
like( check(), qr/killed the pool 2 times/, 'ControlGroup from systemctl is followed, not a fixed path' );

# --- the fallback order -----------------------------------------------------------------------------
clear_cgroups();
cgroup_at( '/system.slice/lazysite@mine.example.service',                                    5 );    # the old path
cgroup_at( '/system.slice/system-lazysite.slice/lazysite@mine.example.service', 7 );    # the template slice
unlink $show;                                                                                         # systemctl answers nothing
like( check(), qr/killed the pool 7 times/, 'systemctl answering nothing: the template slice comes before the old path' );
clear_cgroups();
cgroup_at( '/system.slice/lazysite@mine.example.service', 5 );
like( check(), qr/killed the pool 5 times/, 'and with only the old path there, that is read' );
unit_says( ControlGroup => '/not/there' );
like( check(), qr/killed the pool 5 times/, 'a ControlGroup that is not there falls back the same way' );
{
    # no systemctl on PATH at all
    local $ENV{PATH} = "$nosys";    # the check itself needs no PATH to run perl
    local $ENV{LAZYSITE_POOLS_DIR}   = $pools;
    local $ENV{LAZYSITE_DROPIN_DIR}  = "$dropins/none";
    local $ENV{LAZYSITE_CGROUP_ROOT} = $cgroot;
    delete local $ENV{LAZYSITE_POOL_CGROUP_DIR};
    like( run_cmd( $^X, $script, '--docroot', $doc ), qr/killed the pool 5 times/, 'no systemctl on PATH: the fallbacks are read' );
}

# --- the override -----------------------------------------------------------------------------------
clear_cgroups();
cgroup_at( $slice, 3 );
cgroup_at( '/overridden', 9 );
unit_says();
like( check( LAZYSITE_POOL_CGROUP_DIR => "$cgroot/overridden" ), qr/killed the pool 9 times/, 'LAZYSITE_POOL_CGROUP_DIR overrides systemd and the fallbacks' );

# --- neither systemd nor the cgroup: said in one line, not a FAIL --------------------------------------
clear_cgroups();
unlink $show;
$out = check();
like( $out, qr/\[  ok  \] pool limits: .*the pool's cgroup numbers were not readable \(/, 'nothing readable: one line saying so' );
unlike( $out, qr/\[ (?:fail|warn) \] pool limits/, 'not a FAIL or a WARN' );
unlike( $out, qr/the pool has met no limit/, 'and not claimed clean' );

# --- a unit that was restarted: the cgroup is new, the kill is gone ----------------------------------------
cgroup_at( $slice, 0 );
unit_says( NRestarts => 2, Result => 'oom-kill', ExecMainStatus => 9 );
$out = check();
like( $out, qr/\[ warn \] pool limits: .*the kernel killed the pool for reaching its memory limit \(systemd Result=oom-kill, restarted 2 times; a restart clears the cgroup counters\): raise MEMORY_MAX/, 'NRestarts=2 and Result=oom-kill: a WARN with the count and MEMORY_MAX, though the new cgroup shows 0 kills' );
like( $out, qr/raise the key named above in the pool conf mine\.example\.conf/, 'and what to do' );

unit_says( NRestarts => 1, Result => 'success' );
$out = check();
like( $out, qr/\[ warn \] pool limits: .*systemd restarted the pool 1 time \(last Result=success\).*: raise MEMORY_MAX/, 'a restart alone is a WARN, singular' );

unit_says( NRestarts => 0, Result => 'oom-kill' );
like( check(), qr/\[ warn \] pool limits: .*Result=oom-kill; a restart clears/, 'Result=oom-kill with no counted restart is a WARN' );

# --- a clean unit -------------------------------------------------------------------------------------------
unit_says();
$out = check();
like( $out, qr/\[  ok  \] pool limits: .*the pool has met no limit \(throttled in 0 of 1000 periods, peak memory 301M\)/, 'NRestarts=0, Result=success, no events: ok' );
unlike( $out, qr/\[ warn \] pool limits/, 'and no warning' );

# --- a unit systemd does not know is not read as a restart ------------------------------------------------------
unit_says( LoadState => 'not-found', NRestarts => 4, Result => 'oom-kill' );
unlike( check(), qr/\[ warn \] pool limits/, 'a not-found unit is ignored, whatever else it prints' );

done_testing;
